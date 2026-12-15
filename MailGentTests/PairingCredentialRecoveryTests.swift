import Foundation
import Testing
@testable import MailGent

struct PairingCredentialRecoveryTests {
    @Test func restoresKeychainCredentialForExistingIdentity() throws {
        let credential = try PairingKeychain.resolveCredential("", agentID: "existing") { id in
            #expect(id == "existing")
            return "keychain-value"
        }
        #expect(credential == "keychain-value")
    }

    @Test func missingKeychainCredentialFailsClosed() {
        #expect(throws: (any Error).self) {
            try PairingKeychain.resolveCredential("", agentID: "existing") { _ in nil }
        }
    }

    @Test func legacyCredentialDoesNotNeedKeychain() throws {
        let credential = try PairingKeychain.resolveCredential("legacy", agentID: "existing") { _ in
            Issue.record("Keychain should not be queried for a legacy credential")
            return nil
        }
        #expect(credential == "legacy")
    }
}
