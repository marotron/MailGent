import Foundation
import OSLog

enum MailGentLog {
    static let index = Logger(subsystem: "app.mailgent.MailGent", category: "index")
    static let store = Logger(subsystem: "app.mailgent.MailGent", category: "store")
    static let grants = Logger(subsystem: "app.mailgent.MailGent", category: "grants")

    static var verbose: Bool {
        ProcessInfo.processInfo.environment["MAILGENT_VERBOSE"] == "1"
    }

    static func trace(_ message: String) {
        index.info("\(message, privacy: .private)")
    }

    static func grantsEvent(_ message: String) {
        grants.info("\(message, privacy: .private)")
    }
}
