import Foundation

struct AttachmentAccessPreferences {
    private static let agentIDsKey = "attachmentAccessAllowedAgentIDs"
    private static let foldersKey = "attachmentAccessFolderBookmarks"

    struct Folder: Identifiable {
        let id: String
        let path: String
        let url: URL?
        let error: String?
    }

    private struct Bookmark: Codable {
        let id: String
        let path: String
        let data: Data
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func folders() throws -> [Folder] {
        try bookmarks().map { bookmark in
            do {
                let url = try resolve(bookmark)
                return Folder(id: bookmark.id, path: url.path, url: url, error: nil)
            } catch {
                return Folder(id: bookmark.id, path: bookmark.path, url: nil, error: error.localizedDescription)
            }
        }
    }

    /// Fails closed if any saved bookmark is stale, missing, or no longer a directory.
    /// Callers must balance security-scoped access when using a returned URL.
    func allowedRoots() throws -> [URL] {
        let saved = try folders()
        guard saved.count <= 1 else { throw AttachmentAccessError.multipleFolders }
        return try saved.map { folder in
            guard let url = folder.url else {
                throw AttachmentAccessError.folderUnavailable(folder.path)
            }
            return url
        }
    }

    func addFolder(_ url: URL) throws {
        guard url.isFileURL, try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw AttachmentAccessError.notFolder
        }
        let canonicalURL = url.standardizedFileURL.resolvingSymlinksInPath()
        let saved = try bookmarks()
        if saved.count == 1, try folders().contains(where: { $0.url?.standardizedFileURL.resolvingSymlinksInPath() == canonicalURL }) {
            return
        }
        let data: Data
        do {
            data = try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
        } catch {
            data = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        }
        try save([Bookmark(id: UUID().uuidString, path: url.path, data: data)])
    }

    func removeFolder(id: String) throws {
        var saved = try bookmarks()
        saved.removeAll { $0.id == id }
        try save(saved)
    }

    func clearFolders() {
        defaults.removeObject(forKey: Self.foldersKey)
    }

    private func bookmarks() throws -> [Bookmark] {
        guard let value = defaults.object(forKey: Self.foldersKey) else { return [] }
        guard let data = value as? Data else { throw AttachmentAccessError.invalidSavedFolders }
        do {
            return try JSONDecoder().decode([Bookmark].self, from: data)
        } catch {
            throw AttachmentAccessError.invalidSavedFolders
        }
    }

    private func save(_ bookmarks: [Bookmark]) throws {
        defaults.set(try JSONEncoder().encode(bookmarks), forKey: Self.foldersKey)
    }

    private func resolve(_ bookmark: Bookmark) throws -> URL {
        var stale = false
        let url: URL
        do {
            url = try URL(resolvingBookmarkData: bookmark.data, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale)
        } catch {
            stale = false
            url = try URL(resolvingBookmarkData: bookmark.data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        guard !stale, url.isFileURL,
              try url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw AttachmentAccessError.folderUnavailable(bookmark.path)
        }
        return url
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

/// Owns the security scopes for the currently published host policy.
final class AttachmentAccessController {
    private var lease: AttachmentRootLease?

    func refresh(
        preferences: AttachmentAccessPreferences,
        pairedAgentIDs: Set<String>,
        setPermissions: (Set<String>, [String]) -> Void
    ) throws {
        clear(setPermissions: setPermissions)
        let allowedIDs = preferences.allowedAgentIDs(pairedAgentIDs: pairedAgentIDs)
        let roots = try preferences.allowedRoots()
        guard !allowedIDs.isEmpty, !roots.isEmpty else { return }
        let newLease = try AttachmentRootLease(roots: roots)
        lease = newLease
        setPermissions(allowedIDs, newLease.paths)
    }

    func clear(setPermissions: (Set<String>, [String]) -> Void) {
        setPermissions([], [])
        lease = nil
    }
}

private final class AttachmentRootLease {
    private let scopedURLs: [URL]
    let paths: [String]

    init(roots: [URL]) throws {
        var acquired: [URL] = []
        var paths: [String] = []
        var success = false
        defer {
            if !success {
                for url in acquired { url.stopAccessingSecurityScopedResource() }
            }
        }
        for root in roots {
            guard root.startAccessingSecurityScopedResource() else {
                throw AttachmentAccessError.folderUnavailable(root.path)
            }
            acquired.append(root)
            let path = root.standardizedFileURL.resolvingSymlinksInPath().path
            guard path.hasPrefix("/"), path != "/" else {
                throw AttachmentAccessError.folderUnavailable(root.path)
            }
            paths.append(path)
        }
        scopedURLs = acquired
        self.paths = paths
        success = true
    }

    deinit {
        for url in scopedURLs { url.stopAccessingSecurityScopedResource() }
    }
}

private enum AttachmentAccessError: LocalizedError {
    case agentNotPaired
    case notFolder
    case invalidSavedFolders
    case multipleFolders
    case folderUnavailable(String)

    var errorDescription: String? {
        switch self {
        case .agentNotPaired:
            "This agent is no longer paired. Refresh Settings and try again."
        case .notFolder:
            "Choose a folder for attachment access."
        case .invalidSavedFolders:
            "Saved attachment folders could not be read. Clear the list and add them again."
        case .multipleFolders:
            "Choose one attachment folder. Attachment access is disabled until then."
        case .folderUnavailable(let path):
            "Attachment folder is unavailable or needs to be selected again: \(path)"
        }
    }
}
