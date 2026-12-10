import Foundation
import MailStore
import Testing
@testable import MailGent

@Test func accessDeniedWhenNeitherProbeNorBookmark() {
    let snapshot = MailLibraryAccessSnapshot(
        canListMailDirectory: false,
        hasReadableFolderBookmark: false
    )
    #expect(snapshot.access == .denied)
}

@Test func accessGrantedWhenMailDirectoryListable() {
    let snapshot = MailLibraryAccessSnapshot(
        canListMailDirectory: true,
        hasReadableFolderBookmark: false
    )
    #expect(snapshot.access == .granted)
}

@Test func accessGrantedWhenFolderBookmarkReadable() {
    let snapshot = MailLibraryAccessSnapshot(
        canListMailDirectory: false,
        hasReadableFolderBookmark: true
    )
    #expect(snapshot.access == .granted)
}

@Test func grantedCopyDoesNotClaimFullDiskAccessToggle() {
    let listed = MailLibraryAccessSnapshot(
        canListMailDirectory: true,
        hasReadableFolderBookmark: false
    )
    #expect(listed.headline == "Mail folder readable")
    #expect(listed.explanation.contains("~/Library/Mail"))
    #expect(!listed.explanation.contains("Full Disk Access granted"))

    let bookmark = MailLibraryAccessSnapshot(
        canListMailDirectory: false,
        hasReadableFolderBookmark: true
    )
    #expect(bookmark.headline == "Mail folder readable")
    #expect(bookmark.explanation.contains("folder you chose"))
}

@Test func deniedCopyOffersFolderOrFullDiskAccess() {
    let snapshot = MailLibraryAccessSnapshot(
        canListMailDirectory: false,
        hasReadableFolderBookmark: false
    )
    #expect(snapshot.headline == "Grant access to Mail")
    #expect(snapshot.explanation.contains("Choose Mail Folder"))
    #expect(snapshot.explanation.contains("Full Disk Access"))
}

@Test func attachmentAccessDefaultsToNoFoldersOrAgents() throws {
    let suite = "AttachmentAccessTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = AttachmentAccessPreferences(defaults: defaults)

    #expect(try preferences.allowedRoots().isEmpty)
    #expect(preferences.allowedAgentIDs(pairedAgentIDs: ["agent-a"]).isEmpty)
}

@Test func attachmentAgentPermissionsPersistAndRevocationRemovesStaleIDs() throws {
    let suite = "AttachmentAccessTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = AttachmentAccessPreferences(defaults: defaults)
    try preferences.setAgentAllowed(true, agentID: "agent-a", pairedAgentIDs: ["agent-a", "agent-b"])

    let reloaded = AttachmentAccessPreferences(defaults: defaults)
    #expect(reloaded.allowedAgentIDs(pairedAgentIDs: ["agent-a", "agent-b"]) == ["agent-a"])
    #expect(reloaded.allowedAgentIDs(pairedAgentIDs: ["agent-b"]).isEmpty)
    #expect(reloaded.allowedAgentIDs(pairedAgentIDs: ["agent-a", "agent-b"]).isEmpty)
    #expect(throws: (any Error).self) {
        try reloaded.setAgentAllowed(true, agentID: "agent-a", pairedAgentIDs: ["agent-b"])
    }
}

@Test func attachmentFoldersPersistReloadAndRemove() throws {
    let suite = "AttachmentAccessTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }

    let preferences = AttachmentAccessPreferences(defaults: defaults)
    try preferences.addFolder(folder)
    try preferences.addFolder(folder)
    let reloaded = AttachmentAccessPreferences(defaults: defaults)
    let rows = try reloaded.folders()
    #expect(rows.count == 1)
    #expect(try reloaded.allowedRoots().map { $0.resolvingSymlinksInPath() } == [folder.resolvingSymlinksInPath()])
    try reloaded.removeFolder(id: try #require(rows.first).id)
    #expect(try preferences.allowedRoots().isEmpty)
}

@Test func selectingAttachmentFolderReplacesPreviousApproval() throws {
    let suite = "AttachmentAccessTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let first = parent.appendingPathComponent("Attachments")
    let second = parent.appendingPathComponent("Other")
    try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: parent) }

    let preferences = AttachmentAccessPreferences(defaults: defaults)
    try preferences.addFolder(first)
    try preferences.addFolder(second)
    let reloaded = AttachmentAccessPreferences(defaults: defaults)
    let rows = try reloaded.folders()
    #expect(rows.count == 1)
    #expect(try reloaded.allowedRoots().map { $0.resolvingSymlinksInPath() } == [second.resolvingSymlinksInPath()])
    #expect(FileManager.default.fileExists(atPath: first.path))
}

@Test func multipleLegacyAttachmentFoldersFailClosedUntilChosen() throws {
    let suite = "AttachmentAccessTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let first = parent.appendingPathComponent("First")
    let second = parent.appendingPathComponent("Second")
    try FileManager.default.createDirectory(at: first, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: second, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: parent) }
    let preferences = AttachmentAccessPreferences(defaults: defaults)
    let key = "attachmentAccessFolderBookmarks"
    try preferences.addFolder(first)
    let firstData = try #require(defaults.data(forKey: key))
    let firstRows = try #require(JSONSerialization.jsonObject(with: firstData) as? [[String: Any]])
    try preferences.addFolder(second)
    let secondData = try #require(defaults.data(forKey: key))
    let secondRows = try #require(JSONSerialization.jsonObject(with: secondData) as? [[String: Any]])
    defaults.set(try JSONSerialization.data(withJSONObject: firstRows + secondRows), forKey: key)
    #expect(try preferences.folders().count == 2)
    #expect(throws: (any Error).self) { try preferences.allowedRoots() }
    try preferences.addFolder(first)
    #expect(try preferences.allowedRoots().map { $0.resolvingSymlinksInPath() } == [first.resolvingSymlinksInPath()])
    #expect(FileManager.default.fileExists(atPath: second.path))
}

@Test func unavailableAttachmentFolderFailsClosedAndCanBeRemoved() throws {
    let suite = "AttachmentAccessTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let preferences = AttachmentAccessPreferences(defaults: defaults)
    try preferences.addFolder(folder)
    try FileManager.default.removeItem(at: folder)

    #expect(throws: (any Error).self) { try preferences.allowedRoots() }
    let row = try #require(try preferences.folders().first)
    #expect(row.url == nil)
    try preferences.removeFolder(id: row.id)
    #expect(try preferences.allowedRoots().isEmpty)
}

@Test func attachmentAgentPermissionCanBeDisabled() throws {
    let suite = "AttachmentAccessTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = AttachmentAccessPreferences(defaults: defaults)
    try preferences.setAgentAllowed(true, agentID: "agent-a", pairedAgentIDs: ["agent-a"])
    try preferences.setAgentAllowed(false, agentID: "agent-a", pairedAgentIDs: ["agent-a"])
    #expect(AttachmentAccessPreferences(defaults: defaults).allowedAgentIDs(pairedAgentIDs: ["agent-a"]).isEmpty)
}

@Test func attachmentFoldersRejectFiles() throws {
    let suite = "AttachmentAccessTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let preferences = AttachmentAccessPreferences(defaults: defaults)
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data().write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    #expect(throws: (any Error).self) { try preferences.addFolder(file) }
    #expect(try preferences.allowedRoots().isEmpty)
}

@Test func attachmentPermissionsReachHostAndRevocationClearsThem() throws {
    let suite = "AttachmentAccessTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let preferences = AttachmentAccessPreferences(defaults: defaults)
    let agent = PairedAgent(id: "agent-a", name: "Agent", trustClass: .machineLocal)
    try preferences.addFolder(folder)
    try preferences.setAgentAllowed(true, agentID: agent.id, pairedAgentIDs: [agent.id])
    let host = LoopbackHost(pairing: Pairing(), grants: GrantGate())
    let access = AttachmentAccessController()

    try access.refresh(preferences: preferences, pairedAgentIDs: [agent.id], setPermissions: host.setAttachmentPermissions)
    #expect(host.attachmentRoots(for: agent) == [folder.standardizedFileURL.resolvingSymlinksInPath().path])
    #expect(host.permitsAttachmentPaths([folder.appendingPathComponent("first.txt").path], for: agent))
    #expect(!host.permitsAttachmentPaths([folder.path + "-other/first.txt"], for: agent))
    host.setAttachmentPermissions(agentIDs: [agent.id], allowedRoots: [folder.path, folder.path + "-other"])
    #expect(host.attachmentRoots(for: agent) == nil)
    #expect(!host.permitsAttachmentPaths([folder.appendingPathComponent("first.txt").path], for: agent))
    try access.refresh(preferences: preferences, pairedAgentIDs: [], setPermissions: host.setAttachmentPermissions)
    #expect(host.attachmentRoots(for: agent) == nil)
    try access.refresh(preferences: preferences, pairedAgentIDs: [agent.id], setPermissions: host.setAttachmentPermissions)
    #expect(host.attachmentRoots(for: agent) == nil)
    access.clear(setPermissions: host.setAttachmentPermissions)
}

@Test func invalidAttachmentFolderClearsExistingHostPermission() throws {
    let suite = "AttachmentAccessTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let preferences = AttachmentAccessPreferences(defaults: defaults)
    let agent = PairedAgent(id: "agent-a", name: "Agent", trustClass: .machineLocal)
    try preferences.addFolder(folder)
    try preferences.setAgentAllowed(true, agentID: agent.id, pairedAgentIDs: [agent.id])
    let host = LoopbackHost(pairing: Pairing(), grants: GrantGate())
    let access = AttachmentAccessController()
    try access.refresh(preferences: preferences, pairedAgentIDs: [agent.id], setPermissions: host.setAttachmentPermissions)
    #expect(host.attachmentRoots(for: agent) != nil)

    try FileManager.default.removeItem(at: folder)
    #expect(throws: (any Error).self) {
        try access.refresh(preferences: preferences, pairedAgentIDs: [agent.id], setPermissions: host.setAttachmentPermissions)
    }
    #expect(host.attachmentRoots(for: agent) == nil)
}
