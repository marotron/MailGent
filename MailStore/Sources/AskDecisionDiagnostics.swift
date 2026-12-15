import CryptoKit
import Foundation

/// Bounded local history for comparing user decisions with later field lookups.
public final class AskDecisionDiagnostics: Sendable {
    private let log: AuditLog
    private let key: SymmetricKey

    public init(fileURL: URL) throws {
        let keyURL = fileURL.appendingPathExtension("key")
        let data: Data
        if FileManager.default.fileExists(atPath: keyURL.path) {
            data = try Data(contentsOf: keyURL)
            guard data.count == 32 else { throw CocoaError(.fileReadCorruptFile) }
        } else {
            data = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            try OwnerOnlyFile.write(data, to: keyURL)
        }
        key = SymmetricKey(data: data)
        log = AuditLog(fileURL: fileURL, policy: AuditRetention(maxAge: 7 * 86_400, maxCount: 5_000))
    }

    public func record(
        source: String, agentID: String, accountID: String, placement: String,
        messageID: String, fields: [String], askID: String? = nil, at: Date = Date(),
        remembered: Bool? = nil, expiresAt: Date? = nil, scope: AskDecisionCacheShareScope? = nil,
        attachmentRequest: Bool = false
    ) {
        guard !fields.isEmpty else { return }
        var details: [String: Any] = [
            "resource": token(["resource", accountID, placement, messageID]),
            "fields": fields.sorted(),
        ]
        if let askID { details["ask"] = token(["ask", askID]) }
        if let remembered { details["remembered"] = remembered }
        if let expiresAt { details["expiresAt"] = ISO8601DateFormatter().string(from: expiresAt) }
        if let scope { details["scope"] = scope.rawValue }
        log.append(AuditEntry(
            kind: remembered != nil ? .awaitAsk : attachmentRequest ? .getAttachment : .get,
            agentID: token(["agent", agentID]), agentName: "", detail: source, at: at,
            responseSummary: AuditJSON.json(details)
        ))
    }

    public func removeAll() { log.removeAll() }

    public func removeOlderThan(_ date: Date) { log.removeOlderThan(date) }

    public func hasEntries(olderThan date: Date) -> Bool {
        log.entries().contains { $0.at < date }
    }

    private func token(_ parts: [String]) -> String {
        // Length-prefix components so distinct message identities cannot alias.
        let data = Data(parts.map { "\($0.utf8.count):\($0)" }.joined().utf8)
        return HMAC<SHA256>.authenticationCode(for: data, using: key)
            .map { String(format: "%02x", $0) }.joined()
    }
}
