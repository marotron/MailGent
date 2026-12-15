import CryptoKit
import Darwin
import Foundation

public struct MailAttachmentInput: Equatable, Sendable {
    public let path: String
    public let filename: String?
    public let mimeType: String?

    public init(path: String, filename: String? = nil, mimeType: String? = nil) {
        self.path = path
        self.filename = filename
        self.mimeType = mimeType
    }
}

/// A private copy of one attachment. Instances can only be created by the stager.
public struct StagedMailAttachment: Equatable, Sendable {
    public let displayName: String
    /// Path submitted for this attachment, for human-facing review and audit.
    public let originalPath: String
    /// Private implementation detail; never include this path in agent responses.
    public let stagedPath: String
    public let byteCount: Int64
    public let sha256: String
}

/// The caller owns this batch and must explicitly clean it up when Mail no longer needs it.
public struct StagedMailAttachments: Equatable, Sendable {
    public let directory: String
    public let attachments: [StagedMailAttachment]

    /// Re-read the staged files immediately before handing the proposal to Mail.
    public func verify() throws {
        for attachment in attachments {
            try MailAttachmentStager.verify(attachment)
        }
    }

    public func cleanup() throws {
        try FileManager.default.removeItem(atPath: directory)
    }
}

public enum MailAttachmentStagingError: Error, Equatable, Sendable {
    case invalidPath
    case outsideAllowedRoots
    case unsupportedFile
    case tooManyFiles
    case tooLarge
    case executableContent
    case ioFailure
    case verificationFailed
}

/// Copies explicitly allowed local files into a unique private staging directory.
public struct MailAttachmentStager: Sendable {
    public static let maxFiles = 10
    public static let maxBytes: Int64 = 25 * 1024 * 1024
    private let allowedRoots: [String]
    private let managedFolder: String

    public init(allowedRoots: [String]) {
        self.allowedRoots = allowedRoots
        self.managedFolder = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MailGent/Attachments", isDirectory: true).path
    }

    // Internal injection permits isolated tests without writing into the user's outbox.
    init(allowedRoots: [String], managedFolder: String) {
        self.allowedRoots = allowedRoots
        self.managedFolder = managedFolder
    }

    /// Remove only our old temporary batches; recent copies may still be in use by Mail.
    public static func sweepStaleBatches(now: Date = Date()) {
        let temporary = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: temporary, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        ) else { return }
        let cutoff = now.addingTimeInterval(-86_400)
        for entry in entries where entry.lastPathComponent.hasPrefix("MailGent-attachments-") {
            guard let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]),
                  values.isDirectory == true, values.isSymbolicLink != true,
                  let modified = values.contentModificationDate, modified < cutoff else { continue }
            try? FileManager.default.removeItem(at: entry)
        }
    }

    public func stage(paths: [String]) throws -> StagedMailAttachments {
        try stage(files: paths.map { MailAttachmentInput(path: $0) })
    }

    public func stage(files: [MailAttachmentInput]) throws -> StagedMailAttachments {
        guard files.count <= Self.maxFiles else { throw MailAttachmentStagingError.tooManyFiles }
        guard allowedRoots.count == 1, let root = allowedRoots.first else {
            throw MailAttachmentStagingError.outsideAllowedRoots
        }
        var managedComponents = managedFolder.split(separator: "/").map(String.init)
        if managedComponents.first == "var" || managedComponents.first == "tmp" {
            managedComponents.insert("private", at: 0)
        }
        let parsedRoot = try Self.validatedComponents(root, managedComponents: managedComponents)
        let resolvedPaths = files.map { file in
            file.path.hasPrefix("/") ? file.path : root + "/" + file.path
        }
        let parsedPaths = try files.enumerated().map { index, file -> [String] in
            let components = try Self.validatedComponents(resolvedPaths[index], managedComponents: managedComponents)
            guard components.count > parsedRoot.count,
                  Array(components.prefix(parsedRoot.count)) == parsedRoot
            else { throw MailAttachmentStagingError.outsideAllowedRoots }
            guard let name = components.last,
                  Self.allowedExtensions.contains((name as NSString).pathExtension.lowercased())
            else { throw MailAttachmentStagingError.unsupportedFile }
            if let filename = file.filename {
                guard !filename.isEmpty, !filename.hasPrefix("."), !filename.contains("/"),
                      !filename.unicodeScalars.contains(where: {
                          CharacterSet.controlCharacters.contains($0) || $0.properties.generalCategory == .format
                      }),
                      Self.allowedExtensions.contains((filename as NSString).pathExtension.lowercased())
                else { throw MailAttachmentStagingError.invalidPath }
            }
            return components
        }

        let temporaryPath = FileManager.default.temporaryDirectory.path
        guard let resolved = realpath(temporaryPath, nil) else { throw MailAttachmentStagingError.ioFailure }
        let temporaryRoot = String(cString: resolved)
        free(resolved)
        var template = Array("\(temporaryRoot)/MailGent-attachments-XXXXXX".utf8CString)
        guard let created = mkdtemp(&template) else { throw MailAttachmentStagingError.ioFailure }
        let directory = String(cString: created)
        var succeeded = false
        defer { if !succeeded { try? FileManager.default.removeItem(atPath: directory) } }
        let directoryFD = try Self.openAbsoluteDirectory(directory)
        defer { close(directoryFD) }
        guard fchmod(directoryFD, 0o700) == 0 else { throw MailAttachmentStagingError.ioFailure }

        var total: Int64 = 0
        var staged: [StagedMailAttachment] = []
        for (index, components) in parsedPaths.enumerated() {
            let name = files[index].filename ?? components.last!
            let sourceFD = try Self.openAbsoluteFile(components)
            defer { close(sourceFD) }
            try Self.requireRegularFile(sourceFD)
            let child = String(index)
            guard mkdirat(directoryFD, child, 0o700) == 0 else {
                throw MailAttachmentStagingError.ioFailure
            }
            let childFD = openat(directoryFD, child, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard childFD >= 0 else { throw MailAttachmentStagingError.ioFailure }
            defer { close(childFD) }
            guard fchmod(childFD, 0o700) == 0 else { throw MailAttachmentStagingError.ioFailure }
            let destinationFD = openat(childFD, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard destinationFD >= 0 else { throw MailAttachmentStagingError.ioFailure }
            defer { close(destinationFD) }
            guard fchmod(destinationFD, 0o600) == 0 else { throw MailAttachmentStagingError.ioFailure }
            let result = try Self.copyAndHash(sourceFD, to: destinationFD, remaining: Self.maxBytes - total)
            total += result.size
            staged.append(StagedMailAttachment(
                displayName: name,
                originalPath: resolvedPaths[index],
                stagedPath: "\(directory)/\(child)/\(name)",
                byteCount: result.size,
                sha256: result.digest
            ))
        }
        succeeded = true
        return StagedMailAttachments(directory: directory, attachments: staged)
    }

    private static let allowedExtensions: Set<String> = [
        "txt", "md", "csv", "pdf", "png", "jpg", "jpeg", "gif", "webp", "heic", "tif", "tiff",
        "doc", "docx", "odt", "rtf", "pages", "xls", "xlsx", "ppt", "pptx", "zip"
    ]

    private static func validatedComponents(_ path: String, managedComponents: [String]) throws -> [String] {
        guard path.hasPrefix("/"), !path.hasSuffix("/"),
              !path.unicodeScalars.contains(where: {
                  CharacterSet.controlCharacters.contains($0) || $0.properties.generalCategory == .format
              })
        else { throw MailAttachmentStagingError.invalidPath }
        var components = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !components.isEmpty, components.allSatisfy({ !$0.isEmpty && !$0.hasPrefix(".") }) else {
            throw MailAttachmentStagingError.invalidPath
        }
        // These are fixed macOS system aliases, not caller-controlled symlink resolution.
        // All other components are still opened with O_NOFOLLOW.
        if components[0] == "var" || components[0] == "tmp" {
            components.insert("private", at: 0)
        }
        let lowered = components.map { $0.lowercased() }
        let forbidden: Set<String> = ["keychains", "secrets", "credentials"]
        let baseName = (lowered.last! as NSString).deletingPathExtension
        let sensitiveNames: Set<String> = ["credentials", "credential", "password", "passwords", "secret", "secrets", "private_key", "private-key", "token", "tokens"]
        let managedLibraryIndex = managedComponents.count - 4
        let inManagedFolder = managedLibraryIndex >= 0
            && components.starts(with: managedComponents)
            && managedComponents.suffix(4).elementsEqual(["Library", "Application Support", "MailGent", "Attachments"])
        guard !lowered.contains(where: { forbidden.contains($0) }),
              !lowered.enumerated().contains(where: { index, component in
                  component == "library" && !(inManagedFolder && index == managedLibraryIndex)
              }),
              !sensitiveNames.contains(baseName), !baseName.hasPrefix("id_rsa"),
              !baseName.hasPrefix("id_ed25519"), !baseName.hasPrefix("id_ecdsa"),
              !baseName.hasPrefix("id_dsa"),
              !["etc", "system", "dev", "proc"].contains(lowered[0]),
              !lowered.starts(with: ["private", "etc"]),
              !lowered.starts(with: ["private", "var", "db"]),
              !lowered.starts(with: ["private", "var", "root"])
        else { throw MailAttachmentStagingError.invalidPath }
        return components
    }

    private static func openAbsoluteDirectory(_ path: String) throws -> Int32 {
        let parts = path.split(separator: "/").map(String.init)
        var fd = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw MailAttachmentStagingError.ioFailure }
        for part in parts {
            let next = openat(fd, part, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(fd)
            guard next >= 0 else { throw MailAttachmentStagingError.ioFailure }
            fd = next
        }
        return fd
    }

    private static func openAbsoluteFile(_ components: [String]) throws -> Int32 {
        let directory = "/" + components.dropLast().joined(separator: "/")
        let parent = try openAbsoluteDirectory(directory)
        defer { close(parent) }
        let fd = openat(parent, components.last!, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw MailAttachmentStagingError.ioFailure }
        return fd
    }

    private static func requireRegularFile(_ fd: Int32) throws {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw MailAttachmentStagingError.ioFailure }
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1 else {
            throw MailAttachmentStagingError.unsupportedFile
        }
    }

    private static func copyAndHash(_ source: Int32, to destination: Int32?, remaining: Int64) throws -> (size: Int64, digest: String) {
        var hash = SHA256()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var size: Int64 = 0
        var header: [UInt8] = []
        while true {
            let count = read(source, &buffer, buffer.count)
            if count < 0 {
                if errno == EINTR { continue }
                throw MailAttachmentStagingError.ioFailure
            }
            if count == 0 { break }
            size += Int64(count)
            guard size <= remaining else { throw MailAttachmentStagingError.tooLarge }
            if header.count < 5 {
                header.append(contentsOf: buffer.prefix(min(count, 5 - header.count)))
                guard !isExecutable(header) else { throw MailAttachmentStagingError.executableContent }
            }
            let data = Data(buffer.prefix(count))
            hash.update(data: data)
            if let destination {
                try data.withUnsafeBytes { bytes in
                    var written = 0
                    while written < count {
                        let n = write(destination, bytes.baseAddress!.advanced(by: written), count - written)
                        if n < 0 && errno == EINTR { continue }
                        guard n > 0 else { throw MailAttachmentStagingError.ioFailure }
                        written += n
                    }
                }
            }
        }
        return (size, hash.finalize().map { String(format: "%02x", $0) }.joined())
    }

    private static func isExecutable(_ bytes: [UInt8]) -> Bool {
        let signatures: [[UInt8]] = [
            [0x23, 0x21], [0x7f, 0x45, 0x4c, 0x46], [0x4d, 0x5a],
            [0xfe, 0xed, 0xfa, 0xce], [0xce, 0xfa, 0xed, 0xfe],
            [0xfe, 0xed, 0xfa, 0xcf], [0xcf, 0xfa, 0xed, 0xfe],
            [0xca, 0xfe, 0xba, 0xbe], [0xbe, 0xba, 0xfe, 0xca],
            [0xca, 0xfe, 0xba, 0xbf], [0xbf, 0xba, 0xfe, 0xca],
            [0xef, 0xbb, 0xbf, 0x23, 0x21]
        ]
        return signatures.contains(where: { bytes.starts(with: $0) })
    }

    static func verify(_ attachment: StagedMailAttachment) throws {
        do {
            let components = attachment.stagedPath.split(separator: "/").map(String.init)
            let fd = try openAbsoluteFile(components)
            defer { close(fd) }
            try requireRegularFile(fd)
            let actual = try copyAndHash(fd, to: nil, remaining: maxBytes)
            guard actual.size == attachment.byteCount, actual.digest == attachment.sha256 else {
                throw MailAttachmentStagingError.verificationFailed
            }
        } catch {
            throw MailAttachmentStagingError.verificationFailed
        }
    }
}
