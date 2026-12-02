import Foundation

/// Whether the indexed newest message date is old enough that Update may poke Apple Mail.
public enum MailIndexStaleness {
    /// Fixed window: newer than this age is considered fresh (not a Settings picker).
    public static let defaultThreshold: TimeInterval = 15 * 60

    /// Missing or unparseable `newestMessageDate` counts as stale.
    public static func isMailIndexStale(
        newestMessageDate: String?,
        now: Date = Date(),
        threshold: TimeInterval = defaultThreshold
    ) -> Bool {
        guard let raw = newestMessageDate,
              let newest = Grant.parseDate(raw)
        else {
            return true
        }
        return now.timeIntervalSince(newest) > threshold
    }
}
