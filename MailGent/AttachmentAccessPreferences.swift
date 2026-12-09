import Darwin
import Foundation

struct AttachmentAccessPreferences {
    private static let agentIDsKey = "attachmentAccessAllowedAgentIDs"
    private static let foldersKey = "attachmentAccessFolderBookmarks"

    private let defaults: UserDefaults
    private let homeURL: URL

    init(defaults: UserDefaults = .standard, homeURL: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.defaults = defaults
        self.homeURL = homeURL.standardizedFileURL
    }

    var managedFolderURL: URL {
        homeURL.appendingPathComponent("Library/Application Support/MailGent/Attachments", isDirectory: true)
    }

    /// Create and validate each component without following symbolic links.
    func allowedRoots() throws -> [URL] {
        // Old selections must never grant access or cause files to be moved or removed.
        defaults.removeObject(forKey: Self.foldersKey)
        let folder = managedFolderURL
        guard homeURL.isFileURL, homeURL.path.hasPrefix("/"), homeURL.path != "/" else {
            throw AttachmentAccessError.folderUnavailable(folder.path)
        }
        var fd = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { throw AttachmentAccessError.folderUnavailable(folder.path) }
        defer { close(fd) }
        for component in homeURL.path.split(separator: "/").map(String.init) {
            let next = openat(fd, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { throw AttachmentAccessError.folderUnavailable(folder.path) }
            close(fd)
            fd = next
        }
        for component in ["Library", "Application Support", "MailGent", "Attachments"] {
            if mkdirat(fd, component, 0o700) != 0 && errno != EEXIST {
                throw AttachmentAccessError.folderUnavailable(folder.path)
            }
            let next = openat(fd, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard next >= 0 else { throw AttachmentAccessError.folderUnavailable(folder.path) }
            close(fd)
            fd = next
        }
        return [folder]
    }

    /// Supply the complete current pairing set on every read, including at revocation.
    func allowedAgentIDs(pairedAgentIDs: Set<String>) -> Set<String> {
        let saved = Set(defaults.stringArray(forKey: Self.agentIDsKey) ?? [])
        let allowed = saved.intersection(pairedAgentIDs)
        if allowed != saved {
            defaults.set(allowed.sorted(), forKey: Self.agentIDsKey)
        }
        return allowed
    }

    func setAgentAllowed(_ allowed: Bool, agentID: String, pairedAgentIDs: Set<String>) throws {
        guard !allowed || pairedAgentIDs.contains(agentID) else {
            throw AttachmentAccessError.agentNotPaired
        }
        var ids = allowedAgentIDs(pairedAgentIDs: pairedAgentIDs)
        if allowed {
            ids.insert(agentID)
        } else {
            ids.remove(agentID)
        }
        defaults.set(ids.sorted(), forKey: Self.agentIDsKey)
    }
}

final class AttachmentAccessController {
    func refresh(
        preferences: AttachmentAccessPreferences,
        pairedAgentIDs: Set<String>,
        setPermissions: (Set<String>, [String]) -> Void
    ) throws {
        clear(setPermissions: setPermissions)
        let allowedIDs = preferences.allowedAgentIDs(pairedAgentIDs: pairedAgentIDs)
        let roots = try preferences.allowedRoots()
        guard !allowedIDs.isEmpty else { return }
        setPermissions(allowedIDs, roots.map(\.path))
    }

    func clear(setPermissions: (Set<String>, [String]) -> Void) {
        setPermissions([], [])
    }
}

private enum AttachmentAccessError: LocalizedError {
    case agentNotPaired
    case folderUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .agentNotPaired:
            "This agent is no longer paired. Refresh Settings and try again."
        case .folderUnavailable(let path):
            "Attachment folder is unavailable: \(path)"
        }
    }
}
