import Foundation

public struct DraftVersion: Equatable, Sendable, Identifiable {
    public let id: String
    public let draftID: String
    public let label: String
    public let body: String
    public let savedAt: Date
    /// Private snapshots, never serialized as paths in MCP responses.
    let stagedAttachments: StagedMailAttachments?

    public var attachments: [StagedMailAttachment] {
        stagedAttachments?.attachments ?? []
    }

    public init(
        id: String = UUID().uuidString,
        draftID: String,
        label: String,
        body: String,
        savedAt: Date = Date()
    ) {
        self.id = id
        self.draftID = draftID
        self.label = label
        self.body = body
        self.savedAt = savedAt
        self.stagedAttachments = nil
    }

    init(draftID: String, label: String, body: String, stagedAttachments: StagedMailAttachments?) {
        self.id = UUID().uuidString
        self.draftID = draftID
        self.label = label
        self.body = body
        self.savedAt = Date()
        self.stagedAttachments = stagedAttachments
    }
}

public enum DraftLedgerError: Error, Equatable, Sendable {
    case notFound
}

/// In-memory versioned outbound drafts. No Mail-store writes.
public final class DraftLedger: @unchecked Sendable {
    private var versionsByDraft: [String: [DraftVersion]] = [:]
    private var ownersByDraft: [String: String] = [:]
    private let lock = NSLock()

    public init() {}

    deinit {
        var directories: Set<String> = []
        for versions in versionsByDraft.values {
            for version in versions {
                if let batch = version.stagedAttachments, directories.insert(batch.directory).inserted {
                    try? batch.cleanup()
                }
            }
        }
    }

    public func create(
        body: String, agentID: String? = nil, stagedAttachments: StagedMailAttachments? = nil
    ) -> DraftVersion {
        let draftID = UUID().uuidString
        let version = DraftVersion(draftID: draftID, label: "v1", body: body, stagedAttachments: stagedAttachments)
        lock.lock()
        versionsByDraft[draftID] = [version]
        ownersByDraft[draftID] = agentID
        lock.unlock()
        return version
    }

    /// Appends a new version (newest-first in `list`).
    /// Omitted attachments preserve the preceding snapshot; an explicit empty batch clears it.
    public func update(
        draftID: String, body: String, agentID: String? = nil,
        stagedAttachments: StagedMailAttachments? = nil, replaceAttachments: Bool = false
    ) throws -> DraftVersion {
        lock.lock()
        defer { lock.unlock() }
        guard var versions = versionsByDraft[draftID],
              agentID == nil || ownersByDraft[draftID] == agentID else {
            throw DraftLedgerError.notFound
        }
        let version = DraftVersion(
            draftID: draftID,
            label: "v\(versions.count + 1)",
            body: body,
            stagedAttachments: replaceAttachments ? stagedAttachments : versions.first?.stagedAttachments
        )
        versions.insert(version, at: 0)
        versionsByDraft[draftID] = versions
        return version
    }

    public func isOwned(draftID: String, by agentID: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return versionsByDraft[draftID] != nil && ownersByDraft[draftID] == agentID
    }

    public func list(draftID: String) throws -> [DraftVersion] {
        lock.lock()
        defer { lock.unlock() }
        guard let versions = versionsByDraft[draftID] else {
            throw DraftLedgerError.notFound
        }
        return versions
    }

    /// Returns body for clipboard / agent paste. No pasteboard side effects here.
    public func copy(versionID: String) throws -> String {
        lock.lock()
        defer { lock.unlock() }
        for versions in versionsByDraft.values {
            if let match = versions.first(where: { $0.id == versionID }) {
                return match.body
            }
        }
        throw DraftLedgerError.notFound
    }
}
