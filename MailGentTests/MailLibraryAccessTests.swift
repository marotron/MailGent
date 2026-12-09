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

@Test func attachmentAccessCreatesManagedFolderAndDefaultsToNoAgents() throws {
    let suite = "AttachmentAccessTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("MailGentAttachmentTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let preferences = AttachmentAccessPreferences(defaults: defaults, homeURL: home)

    let expected = home.appendingPathComponent("Library/Application Support/MailGent/Attachments", isDirectory: true)
    #expect(preferences.managedFolderURL == expected)
    #expect(try preferences.allowedRoots() == [expected])
    #expect(try preferences.allowedRoots() == [expected])
    #expect(try expected.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true)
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

@Test func oldAttachmentBookmarksAreDiscardedWithoutTouchingFilesOrAgentPermissions() throws {
    let suite = "AttachmentAccessTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("MailGentAttachmentTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let file = home.appendingPathComponent("old-file.txt")
    try Data("unchanged".utf8).write(to: file)
    defaults.set(Data("invalid legacy bookmarks".utf8), forKey: "attachmentAccessFolderBookmarks")
    defaults.set(["agent-a"], forKey: "attachmentAccessAllowedAgentIDs")

    let preferences = AttachmentAccessPreferences(defaults: defaults, homeURL: home)
    #expect(try preferences.allowedRoots() == [preferences.managedFolderURL])
    #expect(defaults.object(forKey: "attachmentAccessFolderBookmarks") == nil)
    #expect(preferences.allowedAgentIDs(pairedAgentIDs: ["agent-a"]) == ["agent-a"])
    #expect(try Data(contentsOf: file) == Data("unchanged".utf8))
}

@Test func managedAttachmentFolderRejectsSymbolicLinks() throws {
    let suite = "AttachmentAccessTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("MailGentAttachmentTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let outside = home.appendingPathComponent("outside")
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    let preferences = AttachmentAccessPreferences(defaults: defaults, homeURL: home)
    let parent = preferences.managedFolderURL.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: preferences.managedFolderURL, withDestinationURL: outside)
    #expect(throws: (any Error).self) { try preferences.allowedRoots() }
    #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
    try FileManager.default.removeItem(at: preferences.managedFolderURL)
    try FileManager.default.removeItem(at: parent)
    try FileManager.default.createSymbolicLink(at: parent, withDestinationURL: outside)
    #expect(throws: (any Error).self) { try preferences.allowedRoots() }
    #expect(try FileManager.default.contentsOfDirectory(atPath: outside.path).isEmpty)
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

@Test func managedAttachmentFolderRejectsFiles() throws {
    let suite = "AttachmentAccessTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("MailGentAttachmentTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let preferences = AttachmentAccessPreferences(defaults: defaults, homeURL: home)
    try FileManager.default.createDirectory(at: preferences.managedFolderURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data().write(to: preferences.managedFolderURL)
    #expect(throws: (any Error).self) { try preferences.allowedRoots() }
}

@Test func attachmentPermissionsReachHostAndRevocationClearsThem() throws {
    let suite = "AttachmentAccessTests.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("MailGentAttachmentTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let preferences = AttachmentAccessPreferences(defaults: defaults, homeURL: home)
    let agent = PairedAgent(id: "agent-a", name: "Agent", trustClass: .machineLocal)
    try preferences.setAgentAllowed(true, agentID: agent.id, pairedAgentIDs: [agent.id])
    let host = LoopbackHost(pairing: Pairing(), grants: GrantGate())
    let access = AttachmentAccessController()

    try access.refresh(preferences: preferences, pairedAgentIDs: [agent.id], setPermissions: host.setAttachmentPermissions)
    #expect(host.attachmentRoots(for: agent) == [preferences.managedFolderURL.path])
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
    let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("MailGentAttachmentTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    let preferences = AttachmentAccessPreferences(defaults: defaults, homeURL: home)
    let agent = PairedAgent(id: "agent-a", name: "Agent", trustClass: .machineLocal)
    try preferences.setAgentAllowed(true, agentID: agent.id, pairedAgentIDs: [agent.id])
    let host = LoopbackHost(pairing: Pairing(), grants: GrantGate())
    let access = AttachmentAccessController()
    try access.refresh(preferences: preferences, pairedAgentIDs: [agent.id], setPermissions: host.setAttachmentPermissions)
    #expect(host.attachmentRoots(for: agent) != nil)

    try FileManager.default.removeItem(at: preferences.managedFolderURL)
    try Data().write(to: preferences.managedFolderURL)
    #expect(throws: (any Error).self) {
        try access.refresh(preferences: preferences, pairedAgentIDs: [agent.id], setPermissions: host.setAttachmentPermissions)
    }
    #expect(host.attachmentRoots(for: agent) == nil)
}
