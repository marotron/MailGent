import Foundation
import Testing
@testable import MailGent

struct PendingAskStateTests {
    @Test func registeringConcurrentRequestsPreservesOrderAndSummaries() {
        var state = PendingAskState()

        state.register(id: "first", agent: "Cursor", subject: "Payslip April")
        state.register(id: "second", agent: "Grok", subject: "")

        #expect(state.count == 2)
        #expect(
            state.summaries == [
                PendingAskSummary(id: "first", agent: "Cursor", subject: "Payslip April", kind: .ask),
                PendingAskSummary(id: "second", agent: "Grok", subject: "(no subject)", kind: .ask),
            ]
        )
        #expect(state.selectedID == "first")
    }

    @Test func selectingARowChangesSelectionWithoutADecision() {
        var state = PendingAskState()
        state.register(id: "first", agent: "Cursor", subject: "Payslip April")
        state.register(id: "second", agent: "Grok", subject: "Contract")

        let decision = state.select(id: "second")

        #expect(decision == nil)
        #expect(state.selectedID == "second")
        #expect(state.count == 2)
    }

    @Test func resolvingByIDRemovesOnlyThatRequest() {
        var state = PendingAskState()
        state.register(id: "first", agent: "Cursor", subject: "Payslip April")
        state.register(id: "second", agent: "Grok", subject: "Contract")

        let decision = state.resolve(id: "first", with: .allow)

        #expect(decision == .allow)
        #expect(state.summaries.map(\.id) == ["second"])
        #expect(state.selectedID == "second")
        #expect(state.resolve(id: "first", with: .block) == nil)
        #expect(state.count == 1)
    }

    @Test func removeDropsRequestWithoutAllowOrBlock() {
        var state = PendingAskState()
        state.register(id: "first", agent: "Cursor", subject: "Payslip April")
        state.register(id: "second", agent: "Grok", subject: "Contract")

        let removed = state.remove(id: "first")
        #expect(removed)
        #expect(state.summaries.map(\.id) == ["second"])
        #expect(state.selectedID == "second")
        let again = state.remove(id: "first")
        #expect(!again)
    }

    @Test func closingAWindowBlocksOnlyThatRequest() {
        var state = PendingAskState()
        state.register(id: "first", agent: "Cursor", subject: "Payslip April")
        state.register(id: "second", agent: "Grok", subject: "Contract")
        _ = state.select(id: "second")

        let decision = state.close(id: "second")

        #expect(decision == .block)
        #expect(state.summaries.map(\.id) == ["first"])
        #expect(state.selectedID == "first")
    }

    @Test func accessRequestMenuIsHiddenWhenNothingIsPending() {
        let menu = AccessRequestMenu.project(PendingAskState())

        #expect(menu.isVisible == false)
        #expect(menu.count == 0)
        #expect(menu.rows.isEmpty)
        #expect(menu.accessibilityPhrase == nil)
    }

    @Test func accessRequestMenuListsStableRowsAndSelection() {
        var state = PendingAskState()
        state.register(id: "first", agent: "Cursor", subject: "Payslip April")
        state.register(id: "second", agent: "Grok", subject: "Contract draft for Project Marigold")
        _ = state.select(id: "second")

        let menu = AccessRequestMenu.project(state)

        #expect(menu.isVisible)
        #expect(menu.count == 2)
        #expect(
            menu.rows == [
                AccessRequestMenu.Row(
                    id: "first",
                    label: "Cursor · Payslip April",
                    kind: .ask,
                    isSelected: false
                ),
                AccessRequestMenu.Row(
                    id: "second",
                    label: "Grok · Contract draft for Project Marigold",
                    kind: .ask,
                    isSelected: true
                ),
            ]
        )
        #expect(menu.accessibilityPhrase == "2 items need your action")
        #expect(AccessRequestMenu.phrase(for: 1) == "1 item needs your action")
    }

    @Test func expiredRequestStaysListedAsExpiredAndCountsUntilClosed() {
        var state = PendingAskState()
        state.register(id: "first", agent: "Cursor", subject: "Payslip April")
        state.register(id: "second", agent: "Grok", subject: "Contract")

        let firstExpiry = state.markExpired(id: "first")
        let repeatExpiry = state.markExpired(id: "first")
        #expect(firstExpiry)
        #expect(repeatExpiry == false)

        #expect(state.count == 2)
        let menu = AccessRequestMenu.project(state)
        #expect(menu.isVisible)
        #expect(menu.rows.first?.isExpired == true)
        #expect(menu.rows.first?.label == "Cursor · Payslip April · Expired")
        #expect(menu.rows.last?.isExpired == false)
    }

    @Test func removingAnExpiredRequestDropsItFromTheMenu() {
        var state = PendingAskState()
        state.register(id: "first", agent: "Cursor", subject: "Payslip April")
        _ = state.markExpired(id: "first")

        let removed = state.remove(id: "first")
        #expect(removed)
        #expect(AccessRequestMenu.project(state).isVisible == false)
    }

    @Test func proposeSendAndAskShareBadgeCountAndKindAwareLabels() {
        var state = PendingAskState()
        state.register(id: "ask-1", agent: "Cursor", subject: "Payslip", kind: .ask)
        state.register(
            id: "send-1",
            agent: "Grok Bot",
            subject: "Re: Lindsay",
            kind: .proposeSend
        )

        #expect(state.count == 2)
        let menu = AccessRequestMenu.project(state)
        #expect(menu.count == 2)
        #expect(
            menu.rows == [
                AccessRequestMenu.Row(
                    id: "ask-1",
                    label: "Cursor · Payslip",
                    kind: .ask,
                    isSelected: true
                ),
                AccessRequestMenu.Row(
                    id: "send-1",
                    label: "Grok Bot · Send · Re: Lindsay",
                    kind: .proposeSend,
                    isSelected: false
                ),
            ]
        )
    }

    @Test func bulkProjectionSplitsExpiredAndLiveAsksAndIgnoresProposeSend() {
        var state = PendingAskState()
        let deadline = Date(timeIntervalSince1970: 5_000)
        state.register(id: "expired-1", agent: "Cursor", subject: "Old", expiresAt: deadline)
        state.register(id: "live-1", agent: "Grok", subject: "Live", expiresAt: deadline)
        state.register(
            id: "send-1",
            agent: "Grok Bot",
            subject: "Re: Lindsay",
            kind: .proposeSend,
            expiresAt: deadline
        )
        state.register(id: "expired-2", agent: "Cursor", subject: "Older", expiresAt: deadline)
        _ = state.markExpired(id: "expired-1")
        _ = state.markExpired(id: "expired-2")

        let menu = AccessRequestMenu.project(state)

        #expect(menu.expiredCount == 2)
        #expect(menu.liveAskCount == 1)
        #expect(menu.expiredAskIDs == ["expired-1", "expired-2"])
        #expect(menu.liveAskIDs == ["live-1"])
        #expect(menu.count == 4)
    }

    @Test func bulkProjectionHidesEmptyCounts() {
        var state = PendingAskState()
        state.register(
            id: "send-1",
            agent: "Grok Bot",
            subject: "Re: Lindsay",
            kind: .proposeSend
        )

        let menu = AccessRequestMenu.project(state)

        #expect(menu.expiredCount == 0)
        #expect(menu.liveAskCount == 0)
        #expect(menu.expiredAskIDs.isEmpty)
        #expect(menu.liveAskIDs.isEmpty)
    }

    @Test func evictionClosesOldestExpiredAsksUntilUnderCapacity() {
        var state = PendingAskState()
        for index in 1...PendingAskState.capacity {
            state.register(id: "live-\(index)", agent: "Cursor", subject: "Ask \(index)")
        }
        #expect(state.evictionIDsToAdmit() == nil)

        _ = state.remove(id: "live-1")
        _ = state.remove(id: "live-2")
        state.register(id: "expired-old", agent: "Cursor", subject: "Old")
        state.register(id: "expired-new", agent: "Grok", subject: "New")
        _ = state.markExpired(id: "expired-old")
        _ = state.markExpired(id: "expired-new")
        #expect(state.count == PendingAskState.capacity)
        #expect(state.evictionIDsToAdmit() == ["expired-old"])
    }

    @Test func evictionNeverTouchesLiveAsksOrProposeSend() {
        var state = PendingAskState()
        for index in 1...PendingAskState.capacity {
            if index == 1 {
                state.register(
                    id: "send-1",
                    agent: "Grok Bot",
                    subject: "Send",
                    kind: .proposeSend
                )
            } else {
                state.register(id: "live-\(index)", agent: "Cursor", subject: "Ask \(index)")
            }
        }

        #expect(state.count == PendingAskState.capacity)
        #expect(state.evictionIDsToAdmit() == nil)
    }

    @Test func earliestLiveDeadlineIgnoresExpiredRows() {
        var state = PendingAskState()
        let early = Date(timeIntervalSince1970: 1_000)
        let later = Date(timeIntervalSince1970: 2_000)
        let latest = Date(timeIntervalSince1970: 3_000)
        state.register(id: "expired", agent: "Cursor", subject: "Old", expiresAt: early)
        state.register(id: "live-later", agent: "Grok", subject: "Later", expiresAt: latest)
        state.register(id: "live-soon", agent: "Cursor", subject: "Soon", expiresAt: later)
        _ = state.markExpired(id: "expired")

        #expect(state.earliestLiveDeadline() == later)
        #expect(state.queueFullRetry(now: Date(timeIntervalSince1970: 1_100), fallbackSeconds: 60).retryAfterSeconds == 900)
        #expect(state.queueFullRetry(now: Date(timeIntervalSince1970: 1_100), fallbackSeconds: 60).oldestExpiresAt == later)
    }
}
