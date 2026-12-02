import Foundation
import Testing
@testable import MailStore

struct MailIndexStalenessTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func missingNewestIsStale() {
        #expect(MailIndexStaleness.isMailIndexStale(newestMessageDate: nil, now: now))
    }

    @Test func emptyNewestIsStale() {
        #expect(MailIndexStaleness.isMailIndexStale(newestMessageDate: "   ", now: now))
    }

    @Test func unparseableNewestIsStale() {
        #expect(MailIndexStaleness.isMailIndexStale(newestMessageDate: "not-a-date", now: now))
    }

    @Test func recentNewestIsNotStale() {
        let recent = now.addingTimeInterval(-5 * 60)
        #expect(!MailIndexStaleness.isMailIndexStale(newestMessageDate: rfc2822(recent), now: now))
    }

    @Test func olderThanThresholdIsStale() {
        let old = now.addingTimeInterval(-16 * 60)
        #expect(MailIndexStaleness.isMailIndexStale(newestMessageDate: rfc2822(old), now: now))
    }

    @Test func exactlyAtThresholdIsNotStale() {
        let edge = now.addingTimeInterval(-MailIndexStaleness.defaultThreshold)
        #expect(!MailIndexStaleness.isMailIndexStale(newestMessageDate: rfc2822(edge), now: now))
    }

    @Test func iso8601NewestIsParsed() {
        let recent = now.addingTimeInterval(-60)
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let raw = formatter.string(from: recent)
        #expect(!MailIndexStaleness.isMailIndexStale(newestMessageDate: raw, now: now))
    }

    private func rfc2822(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "EEE, d MMM yyyy HH:mm:ss Z"
        return formatter.string(from: date)
    }
}
