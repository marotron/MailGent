import Foundation
import Security

enum PairingKeychain {
    private struct Failure: Error {
        let status: OSStatus
    }

    private static func query(_ agentID: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.mailgent.MailGent.pairing",
            kSecAttrAccount as String: agentID,
        ]
    }

    static func resolveCredential(_ storedCredential: String, agentID: String, lookup: (String) throws -> String?) throws -> String {
        if !storedCredential.isEmpty { return storedCredential }
        guard let credential = try lookup(agentID), !credential.isEmpty else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        return credential
    }

    static func read(_ agentID: String) throws -> String? {
        var lookup = query(agentID)
        lookup[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure(status: status) }
        guard let data = item as? Data, let value = String(data: data, encoding: .utf8),
              !value.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        return value
    }

    static func store(_ credential: String, for agentID: String) throws {
        let lookup = query(agentID)
        let value = Data(credential.utf8)
        let attributes = [kSecValueData as String: value]
        var status = SecItemUpdate(lookup as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            var item = lookup
            item[kSecValueData as String] = value
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    static func remove(_ agentID: String) throws {
        let status = SecItemDelete(query(agentID) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound
        else { throw Failure(status: status) }
    }
}
