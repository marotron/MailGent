import AppKit
import Foundation

/// Background Apple Mail fetch poke used before Update / MCP `update` when mail looks stale.
enum AppleMailFetchHelper {
    static let mailBundleIdentifier = "com.apple.mail"
    private static let checkForNewMailScript = "tell application \"Mail\" to check for new mail"

    static func isMailRunning() -> Bool {
        NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier == mailBundleIdentifier
        }
    }

    /// Launch Mail without focus (optional), then `check for new mail`. Errors are logged by the caller path.
    static func pokeCheckForNewMail(openIfNeeded: Bool) async {
        if openIfNeeded, !isMailRunning() {
            do {
                try await openMailWithoutActivating()
            } catch {
                MailGentLog.trace("mail background launch failed: \(error)")
            }
        }
        do {
            try checkForNewMail()
        } catch {
            MailGentLog.trace("mail check for new mail failed: \(error)")
        }
    }

    private static func openMailWithoutActivating() async throws {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: mailBundleIdentifier)
        else {
            throw AppleMailFetchError.mailAppNotFound
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = false
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    private static func checkForNewMail() throws {
        if Thread.isMainThread {
            try executeCheckForNewMail()
        } else {
            var caught: Error?
            DispatchQueue.main.sync {
                do {
                    try executeCheckForNewMail()
                } catch {
                    caught = error
                }
            }
            if let caught { throw caught }
        }
    }

    private static func executeCheckForNewMail() throws {
        var errorInfo: NSDictionary?
        guard let script = NSAppleScript(source: checkForNewMailScript) else {
            throw AppleMailFetchError.scriptCompileFailed
        }
        _ = script.executeAndReturnError(&errorInfo)
        if let errorInfo {
            let message = (errorInfo[NSAppleScript.errorMessage] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw AppleMailFetchError.scriptFailed(message ?? "Apple Mail scripting failed.")
        }
    }
}

private enum AppleMailFetchError: LocalizedError {
    case mailAppNotFound
    case scriptCompileFailed
    case scriptFailed(String)

    var errorDescription: String? {
        switch self {
        case .mailAppNotFound:
            return "Apple Mail app was not found."
        case .scriptCompileFailed:
            return "Could not compile AppleScript for Mail fetch."
        case .scriptFailed(let message):
            return message
        }
    }
}
