import Darwin
import Foundation
@testable import MailStore
import Testing

@Suite(.serialized) struct MailAttachmentStagerTests {
    @Test func resolvesRelativePathsInsideExactlyOneApprovedFolder() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("MailGent-relative-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("nested"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("nested/first.txt")
        try Data("synthetic".utf8).write(to: file)
        let stager = MailAttachmentStager(allowedRoots: [root.path])
        let batch = try stager.stage(paths: ["nested/first.txt"])
        defer { try? batch.cleanup() }
        #expect(batch.attachments.first?.originalPath == file.path)
        #expect(try Data(contentsOf: URL(fileURLWithPath: #require(batch.attachments.first).stagedPath)) == Data("synthetic".utf8))
        for path in ["../first.txt", "nested/../first.txt", "/tmp/first.txt", ".hidden.txt", "nested//first.txt"] {
            #expect(throws: (any Error).self) { try stager.stage(paths: [path]) }
        }
        #expect(throws: MailAttachmentStagingError.outsideAllowedRoots) {
            try MailAttachmentStager(allowedRoots: [root.path, "/tmp"]).stage(paths: ["nested/first.txt"])
        }
        let link = root.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(throws: (any Error).self) { try stager.stage(paths: ["link.txt"]) }
    }

    @Test func managedFolderAllowsOnlyItsOwnLibrarySubtree() throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("MailGent-managed-test-\(UUID().uuidString)")
        let managed = home.appendingPathComponent("Library/Application Support/MailGent/Attachments")
        try FileManager.default.createDirectory(at: managed, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = managed.appendingPathComponent("report.txt")
        try Data("safe".utf8).write(to: file)
        let stager = MailAttachmentStager(allowedRoots: [managed.path], managedFolder: managed.path)
        let batch = try stager.stage(paths: [file.path])
        defer { try? batch.cleanup() }
        #expect(try Data(contentsOf: URL(fileURLWithPath: batch.attachments[0].stagedPath)) == Data("safe".utf8))

        for path in [
            home.appendingPathComponent("Library/Application Support/MailGent/Attachments-other/report.txt").path,
            home.appendingPathComponent("Library/Application Support/MailGent/pairing.json").path,
            managed.appendingPathComponent("../pairing.txt").path,
            managed.appendingPathComponent("Library/report.txt").path,
            managed.appendingPathComponent("credentials.txt").path
        ] {
            #expect(throws: (any Error).self) { try stager.stage(paths: [path]) }
        }
        let nested = managed.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: nested, withDestinationURL: home)
        #expect(throws: (any Error).self) { try stager.stage(paths: [nested.appendingPathComponent("report.txt").path]) }

        let displaced = managed.deletingLastPathComponent().appendingPathComponent("displaced")
        try FileManager.default.moveItem(at: managed, to: displaced)
        try FileManager.default.createSymbolicLink(at: managed, withDestinationURL: displaced)
        #expect(throws: (any Error).self) { try stager.stage(paths: [file.path]) }
    }

    @Test func libraryExceptionCannotBeGrantedByAnArbitraryAllowedRoot() throws {
        let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("MailGent-managed-test-\(UUID().uuidString)")
        let unrelated = home.appendingPathComponent("Library/Other")
        let managed = home.appendingPathComponent("Library/Application Support/MailGent/Attachments")
        let stager = MailAttachmentStager(allowedRoots: [unrelated.path], managedFolder: managed.path)
        #expect(throws: MailAttachmentStagingError.invalidPath) {
            try stager.stage(paths: [unrelated.appendingPathComponent("file.txt").path])
        }
    }

    @Test func stagesPrivateCopyWithDigestAndExplicitCleanup() throws {
        let resolved = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        let rootPath = String(cString: resolved) + "/MailGent-attachment-test-\(UUID().uuidString)"
        free(resolved)
        let root = URL(fileURLWithPath: rootPath)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("résumé.txt")
        try Data("hello".utf8).write(to: source)

        let batch = try MailAttachmentStager(allowedRoots: [rootPath]).stage(paths: [rootPath + "/résumé.txt"])
        defer { try? batch.cleanup() }
        let attachment = try #require(batch.attachments.first)
        #expect(attachment.displayName == "résumé.txt")
        #expect(attachment.byteCount == 5)
        #expect(attachment.sha256 == "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824")
        #expect(try Data(contentsOf: URL(fileURLWithPath: attachment.stagedPath)) == Data("hello".utf8))
        #expect((try FileManager.default.attributesOfItem(atPath: batch.directory)[.posixPermissions] as? Int) == 0o700)
        #expect((try FileManager.default.attributesOfItem(atPath: attachment.stagedPath)[.posixPermissions] as? Int) == 0o600)
        try batch.verify()
        try batch.cleanup()
        #expect(!FileManager.default.fileExists(atPath: batch.directory))
    }

    @Test func proposalGeneratesEscapedAttachmentsBeforeSendingAndRejectsTampering() throws {
        let resolved = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        let root = String(cString: resolved) + "/MailGent-attachment-test-\(UUID().uuidString)"
        free(resolved)
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let name = "résumé \"test\"\\file.txt"
        let path = root + "/" + name
        try Data("hello".utf8).write(to: URL(fileURLWithPath: path))
        let batch = try MailAttachmentStager(allowedRoots: [root]).stage(paths: [path])
        defer { try? batch.cleanup() }
        let proposal = SendProposal(agentName: "Agent", to: [], subject: "", body: "", attachments: batch.attachments)
        let attachment = try #require(proposal.attachments.first)
        let line = "make new attachment with properties {file name:POSIX file \"\(MailOutgoingAppleScript.escape(attachment.stagedPath))\"} at after the last paragraph"
        let send = MailOutgoingAppleScript.script(for: proposal, mode: .send)
        let attachRange = try #require(send.range(of: line))
        let sendRange = try #require(send.range(of: "send newMessage"))
        #expect(attachRange.lowerBound < sendRange.lowerBound)
        let visible = MailOutgoingAppleScript.script(for: proposal, mode: .visibleCompose)
        #expect(visible.contains(line))
        #expect(!visible.contains("send newMessage"))

        try Data("changed".utf8).write(to: URL(fileURLWithPath: attachment.stagedPath))
        #expect(throws: MailAttachmentStagingError.verificationFailed) { try batch.verify() }
        let failed = MailOutgoingAppleScript.script(for: proposal, mode: .send)
        #expect(failed.contains("error"))
        #expect(!failed.contains("send newMessage"))
    }

    @Test func rejectsSensitiveNamesAndUnsafePaths() throws {
        let resolved = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        let root = String(cString: resolved) + "/MailGent-attachment-test-\(UUID().uuidString)"
        free(resolved)
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let stager = MailAttachmentStager(allowedRoots: [root])
        for name in ["credentials.txt", "id_rsa.txt"] {
            try Data("sensitive".utf8).write(to: URL(fileURLWithPath: root + "/" + name))
        }
        for path in ["credentials.txt", "id_rsa.txt", ".hidden.txt", "../escape.txt", "safe\u{202E}txt.pdf"] {
            #expect(throws: (any Error).self) { try stager.stage(paths: [root + "/" + path]) }
        }
        let valid = root + "/safe.txt"
        try Data("safe".utf8).write(to: URL(fileURLWithPath: valid))
        #expect(throws: MailAttachmentStagingError.outsideAllowedRoots) {
            try MailAttachmentStager(allowedRoots: []).stage(paths: [valid])
        }
    }

    @Test func acceptsMacOSTemporaryPathAliasWithoutFollowingSymlinks() throws {
        let resolved = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        let canonical = String(cString: resolved) + "/MailGent-attachment-test-\(UUID().uuidString)"
        free(resolved)
        try #require(canonical.hasPrefix("/private/var/"))
        let alias = "/var/" + canonical.dropFirst("/private/var/".count)
        try FileManager.default.createDirectory(atPath: canonical, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(atPath: canonical) }
        try Data("safe".utf8).write(to: URL(fileURLWithPath: canonical + "/safe.txt"))
        let batch = try MailAttachmentStager(allowedRoots: [alias]).stage(paths: [alias + "/safe.txt"])
        defer { try? batch.cleanup() }
        let attachment = try #require(batch.attachments.first)
        #expect(attachment.displayName == "safe.txt")
        #expect(attachment.originalPath == alias + "/safe.txt")
        try Data("changed".utf8).write(to: URL(fileURLWithPath: canonical + "/safe.txt"))
        try FileManager.default.removeItem(atPath: canonical + "/safe.txt")
        #expect(try Data(contentsOf: URL(fileURLWithPath: attachment.stagedPath)) == Data("safe".utf8))
        try batch.verify()
    }

    @Test func rejectsSymlinksHardLinksNonFilesAndExecutableDisguises() throws {
        let resolved = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        let root = String(cString: resolved) + "/MailGent-attachment-test-\(UUID().uuidString)"
        free(resolved)
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let valid = root + "/valid.txt"
        try Data("safe".utf8).write(to: URL(fileURLWithPath: valid))
        let stager = MailAttachmentStager(allowedRoots: [root])
        try FileManager.default.createSymbolicLink(atPath: root + "/link.txt", withDestinationPath: valid)
        try FileManager.default.createSymbolicLink(atPath: root + "/dir", withDestinationPath: root)
        #expect(throws: (any Error).self) { try stager.stage(paths: [root + "/link.txt"]) }
        #expect(throws: (any Error).self) { try stager.stage(paths: [root + "/dir/valid.txt"]) }
        try FileManager.default.createDirectory(atPath: root + "/folder.txt", withIntermediateDirectories: false)
        #expect(throws: MailAttachmentStagingError.unsupportedFile) { try stager.stage(paths: [root + "/folder.txt"]) }
        try FileManager.default.linkItem(atPath: valid, toPath: root + "/hard.txt")
        #expect(throws: MailAttachmentStagingError.unsupportedFile) { try stager.stage(paths: [valid]) }
        for (index, bytes) in [
            [UInt8(0x7f), 0x45, 0x4c, 0x46], [0x4d, 0x5a], [0xcf, 0xfa, 0xed, 0xfe],
            [0xca, 0xfe, 0xba, 0xbe], [0x23, 0x21], [0xef, 0xbb, 0xbf, 0x23, 0x21]
        ].enumerated() {
            for ext in ["pdf", "zip", "docx"] {
                let path = root + "/executable\(index).\(ext)"
                try Data(bytes).write(to: URL(fileURLWithPath: path))
                #expect(throws: MailAttachmentStagingError.executableContent) { try stager.stage(paths: [path]) }
            }
        }
        let unsupported = root + "/installer.exe"
        #expect(throws: MailAttachmentStagingError.unsupportedFile) { try stager.stage(paths: [unsupported]) }
    }

    @Test func composeAddsRecipientsAfterAttachmentsAndSenderVerification() throws {
        let resolved = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        let root = String(cString: resolved) + "/MailGent-attachment-test-\(UUID().uuidString)"
        free(resolved)
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let path = root + "/safe.txt"
        try Data("safe".utf8).write(to: URL(fileURLWithPath: path))
        let batch = try MailAttachmentStager(allowedRoots: [root]).stage(paths: [path])
        defer { try? batch.cleanup() }
        let proposal = SendProposal(
            agentName: "Agent", to: ["a@example.com"], subject: "", body: "", sender: "me@example.com", attachments: batch.attachments
        )
        let visible = MailOutgoingAppleScript.script(for: proposal, mode: .visibleCompose)
        let attachment = try #require(visible.range(of: "make new attachment"))
        let senderCheck = try #require(visible.range(of: "From address after compose"))
        let recipient = try #require(visible.range(of: "make new to recipient"))
        #expect(visible.contains("visible:true"))
        #expect(attachment.upperBound < recipient.lowerBound)
        #expect(senderCheck.upperBound < recipient.lowerBound)
        let send = MailOutgoingAppleScript.script(for: proposal, mode: .send)
        #expect(send.contains("send newMessage\n  if result is not true then error"))
        #expect(send.contains("visible:false"))
    }

    @Test func enforcesBatchLimitsAndRemovesPartialCopies() throws {
        let resolved = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        let temporary = String(cString: resolved)
        free(resolved)
        let root = temporary + "/MailGent-attachment-test-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let small = root + "/small.txt"
        let large = root + "/large.txt"
        try Data("safe".utf8).write(to: URL(fileURLWithPath: small))
        #expect(FileManager.default.createFile(atPath: large, contents: nil))
        let handle = try FileHandle(forWritingTo: URL(fileURLWithPath: large))
        try handle.truncate(atOffset: UInt64(MailAttachmentStager.maxBytes))
        try handle.close()
        let stager = MailAttachmentStager(allowedRoots: [root])
        #expect(throws: MailAttachmentStagingError.tooManyFiles) {
            try stager.stage(paths: Array(repeating: small, count: 11))
        }
        let before = try Set(FileManager.default.contentsOfDirectory(atPath: temporary).filter { $0.hasPrefix("MailGent-attachments-") })
        #expect(throws: MailAttachmentStagingError.tooLarge) { try stager.stage(paths: [small, large]) }
        let after = try Set(FileManager.default.contentsOfDirectory(atPath: temporary).filter { $0.hasPrefix("MailGent-attachments-") })
        #expect(after == before)
    }

    @Test func repeatedNamesRemainSeparateAndTenFilesAreAllowed() throws {
        let resolved = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        let root = String(cString: resolved) + "/MailGent-attachment-test-\(UUID().uuidString)"
        free(resolved)
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(atPath: root) }
        let path = root + "/same.txt"
        try Data("safe".utf8).write(to: URL(fileURLWithPath: path))
        let batch = try MailAttachmentStager(allowedRoots: [root]).stage(paths: Array(repeating: path, count: 10))
        defer { try? batch.cleanup() }
        #expect(batch.attachments.count == 10)
        #expect(Set(batch.attachments.map(\.stagedPath)).count == 10)
        #expect(batch.attachments.allSatisfy { $0.displayName == "same.txt" })
        try batch.verify()
    }

    @Test func filenameOverrideCannotEscapeOrChangeBlockedSourceType() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("MailGent-filename-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("source.txt")
        try Data("synthetic".utf8).write(to: file)
        let stager = MailAttachmentStager(allowedRoots: [root.path])
        let batch = try stager.stage(files: [MailAttachmentInput(path: file.path, filename: "żółć.txt")])
        defer { try? batch.cleanup() }
        #expect(batch.attachments.first?.displayName == "żółć.txt")
        for name in ["../escape.txt", ".hidden.txt", "script.sh", "bad\u{202e}.txt"] {
            #expect(throws: (any Error).self) {
                try stager.stage(files: [MailAttachmentInput(path: file.path, filename: name)])
            }
        }
        let blocked = root.appendingPathComponent("script.sh")
        try Data("echo no".utf8).write(to: blocked)
        #expect(throws: MailAttachmentStagingError.unsupportedFile) {
            try stager.stage(files: [MailAttachmentInput(path: blocked.path, filename: "safe.txt")])
        }
    }

    @Test func proposalDeduplicationIncludesAttachmentBytes() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("MailGent-dedupe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("file.txt")
        try Data("one".utf8).write(to: path)
        let stager = MailAttachmentStager(allowedRoots: [root.path])
        let first = try stager.stage(paths: [path.path])
        defer { try? first.cleanup() }
        try Data("two".utf8).write(to: path)
        let second = try stager.stage(paths: [path.path])
        defer { try? second.cleanup() }
        let registry = PendingProposalRegistry()
        func proposal(_ attachments: [StagedMailAttachment]) -> SendProposal {
            SendProposal(agentName: "Agent", to: ["a@example.com"], subject: "Subject", body: "Body", attachments: attachments)
        }
        guard case .created = registry.submit(agentID: "agent", proposal: proposal([])),
              case .created = registry.submit(agentID: "agent", proposal: proposal(first.attachments)),
              case .created = registry.submit(agentID: "agent", proposal: proposal(second.attachments)),
              case .deduped = registry.submit(agentID: "agent", proposal: proposal(first.attachments)) else {
            Issue.record("Deduplication must distinguish different attachment bytes")
            return
        }
    }

    @Test func preparationAtomicallyPublishesAttachmentSnapshot() async throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("MailGent-preparation-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("file.txt")
        try Data("synthetic".utf8).write(to: path)
        let registry = PendingProposalRegistry()
        let proposal = SendProposal(agentName: "Agent", to: ["a@example.com"], subject: "Subject", body: "Body")
        guard case .created = registry.submit(agentID: "agent", proposal: proposal, preparationKey: "test") else {
            Issue.record("Expected a preparing proposal")
            return
        }
        #expect(registry.attachmentPreparationState(id: proposal.id).preparing)
        #expect(await registry.awaitDecision(id: proposal.id, softTimeout: 1) == .stillAwaiting)
        #expect(!registry.claimDelivery(id: proposal.id))
        let batch = try MailAttachmentStager(allowedRoots: [root.path]).stage(paths: [path.path])
        defer { try? batch.cleanup() }
        let prepared = proposal.replacingAttachments(batch.attachments)
        #expect(registry.finishAttachmentPreparation(id: proposal.id, proposal: prepared, batch: batch))
        #expect(!registry.attachmentPreparationState(id: proposal.id).preparing)
        #expect(registry.proposal(id: proposal.id) == prepared)
        guard case .deduped = registry.submit(agentID: "agent", proposal: prepared) else {
            Issue.record("Prepared snapshot must own its final envelope")
            return
        }
        let duplicate = SendProposal(agentName: "Agent", to: proposal.to, subject: proposal.subject, body: "Other")
        guard case .created = registry.submit(agentID: "agent", proposal: duplicate, preparationKey: "other") else {
            Issue.record("Expected a second preparation")
            return
        }
        #expect(!registry.finishAttachmentPreparation(
            id: duplicate.id, proposal: duplicate.replacingAttachments(batch.attachments), batch: batch
        ))
        let state = registry.attachmentPreparationState(id: duplicate.id)
        #expect(state.status == "deduped")
        #expect(state.reference == proposal.id)
        #expect(!registry.claimDelivery(id: duplicate.id))
    }

    @Test func cancelledProposalCleansPreparedBatch() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("MailGent-cancel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let path = root.appendingPathComponent("file.txt")
        try Data("synthetic".utf8).write(to: path)
        let batch = try MailAttachmentStager(allowedRoots: [root.path]).stage(paths: [path.path])
        defer { try? batch.cleanup() }
        let registry = PendingProposalRegistry()
        let proposal = SendProposal(agentName: "Agent", to: ["a@example.com"], subject: "Subject", body: "Body")
        _ = registry.submit(agentID: "agent", proposal: proposal, preparationKey: "test")
        #expect(registry.finishAttachmentPreparation(
            id: proposal.id, proposal: proposal.replacingAttachments(batch.attachments), batch: batch
        ))
        #expect(registry.resolve(id: proposal.id, decision: .cancel))
        #expect(!FileManager.default.fileExists(atPath: batch.directory))
    }

    @Test func replacingSourceWithSymlinkCannotStageOutsideBytes() throws {
        let resolved = try #require(realpath(FileManager.default.temporaryDirectory.path, nil))
        let base = String(cString: resolved) + "/MailGent-attachment-race-\(UUID().uuidString)"
        free(resolved)
        let root = base + "/allowed"
        try FileManager.default.createDirectory(atPath: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: base) }
        let outside = base + "/outside.txt"
        let selected = root + "/selected.txt"
        let replacement = root + "/replacement.txt"
        try Data("outside-secret".utf8).write(to: URL(fileURLWithPath: outside))
        try Data("safe".utf8).write(to: URL(fileURLWithPath: selected))
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            defer { group.leave() }
            for _ in 0..<500 {
                try? FileManager.default.removeItem(atPath: replacement)
                try? FileManager.default.createSymbolicLink(atPath: replacement, withDestinationPath: outside)
                _ = rename(replacement, selected)
                try? Data("safe".utf8).write(to: URL(fileURLWithPath: replacement))
                _ = rename(replacement, selected)
            }
        }
        let stager = MailAttachmentStager(allowedRoots: [root])
        for _ in 0..<100 {
            if let batch = try? stager.stage(paths: [selected]) {
                defer { try? batch.cleanup() }
                let attachment = try #require(batch.attachments.first)
                #expect(try Data(contentsOf: URL(fileURLWithPath: attachment.stagedPath)) == Data("safe".utf8))
            }
        }
        group.wait()
    }
}
