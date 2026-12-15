import Foundation
import Testing
@testable import MailStore

@Suite struct PendingAttachmentHandoffSafetyTests {
    @Test func inFlightHandoffCannotExpireOrOpenDuplicate() {
        let clock = HandoffClock(Date(timeIntervalSince1970: 1_000))
        let registry = PendingProposalRegistry(hardTimeoutSeconds: 60, now: clock.now)
        let proposal = SendProposal(id: "first", agentName: "Cursor", to: ["a@example.com"], subject: "Hi", body: "Hello")
        guard case .created = registry.submit(agentID: "agent", proposal: proposal) else {
            Issue.record("Expected an open proposal")
            return
        }
        #expect(registry.claimDelivery(id: proposal.id))
        clock.set(Date(timeIntervalSince1970: 1_601))
        registry.expireIfNeeded()
        #expect(!registry.isExpired(id: proposal.id))

        let duplicate = SendProposal(id: "second", agentName: "Cursor", to: proposal.to, subject: proposal.subject, body: proposal.body)
        guard case let .deduped(id, _, _) = registry.submit(agentID: "agent", proposal: duplicate) else {
            Issue.record("A handoff in progress must keep its duplicate-send guard")
            return
        }
        #expect(id == proposal.id)
        registry.markDeliverySucceeded(id: proposal.id)
        #expect(registry.resolve(id: proposal.id, decision: .send))
    }

    @Test func handoffFreezesApprovedDraft() {
        let registry = PendingProposalRegistry()
        let approved = SendProposal(id: "p", agentName: "Cursor", to: ["a@example.com"], subject: "Hi", body: "Approved")
        guard case .created = registry.submit(agentID: "agent", proposal: approved) else {
            Issue.record("Expected an open proposal")
            return
        }
        #expect(registry.claimDelivery(id: approved.id))
        let changed = SendProposal(id: approved.id, agentName: "Cursor", to: approved.to, subject: approved.subject, body: "Different")
        registry.updateDraft(id: approved.id, proposal: changed)
        #expect(registry.proposal(id: approved.id)?.body == "Approved")
    }

    @Test func editingCannotReplaceAnotherOpenProposalsDuplicateGuard() {
        let registry = PendingProposalRegistry()
        let first = SendProposal(id: "first", agentName: "Cursor", to: ["a@example.com"], subject: "One", body: "First")
        let second = SendProposal(id: "second", agentName: "Cursor", to: first.to, subject: "Two", body: "Second")
        guard case .created = registry.submit(agentID: "agent", proposal: first),
              case .created = registry.submit(agentID: "agent", proposal: second) else {
            Issue.record("Expected two open proposals")
            return
        }
        let colliding = SendProposal(id: second.id, agentName: "Cursor", to: first.to, subject: first.subject, body: second.body)
        registry.updateDraft(id: second.id, proposal: colliding)
        #expect(registry.proposal(id: second.id)?.subject == "Two")

        let duplicate = SendProposal(id: "third", agentName: "Cursor", to: first.to, subject: first.subject, body: "Again")
        guard case let .deduped(id, _, _) = registry.submit(agentID: "agent", proposal: duplicate) else {
            Issue.record("Expected the original proposal to keep its duplicate-send guard")
            return
        }
        #expect(id == first.id)
    }

    @Test func inFlightHandoffCannotBecomeCancelled() {
        let registry = PendingProposalRegistry()
        let proposal = SendProposal(id: "p", agentName: "Cursor", to: ["a@example.com"], subject: "Hi", body: "Hello")
        guard case .created = registry.submit(agentID: "agent", proposal: proposal) else {
            Issue.record("Expected an open proposal")
            return
        }
        #expect(registry.claimDelivery(id: proposal.id))
        #expect(!registry.resolve(id: proposal.id, decision: .cancel))
        #expect(registry.isDeliveryInProgress(id: proposal.id))
    }

    @Test func atomicClaimRejectsCollisionWithoutChangingDraftOrPayload() {
        let registry = PendingProposalRegistry()
        let first = SendProposal(id: "first", agentName: "Cursor", to: ["a@example.com"], subject: "One", body: "First")
        let second = SendProposal(id: "second", agentName: "Cursor", to: first.to, subject: "Two", body: "Second")
        _ = registry.submit(agentID: "agent", proposal: first)
        _ = registry.submit(agentID: "agent", proposal: second)
        let oldPayload = ProposalAgentPayload(outcome: "old", proposalId: second.id)
        registry.stagePayload(id: second.id, payload: oldPayload)
        let collision = SendProposal(id: second.id, agentName: "Cursor", to: first.to, subject: first.subject, body: "Edited")
        let result = registry.claimDelivery(
            id: second.id,
            approvedProposal: collision,
            payload: ProposalAgentPayload(outcome: "new", proposalId: second.id)
        )
        guard case .failure(.envelope(.conflict(proposalId: "first"))) = result else {
            Issue.record("Expected an envelope collision")
            return
        }
        #expect(registry.proposal(id: second.id) == second)
        #expect(registry.agentPayload(id: second.id) == oldPayload)
        #expect(!registry.isDeliveryInProgress(id: second.id))
        #expect(registry.resolve(id: second.id, decision: .cancel))
        guard case .deduped(proposalId: "first", _, _) = registry.submit(agentID: "agent", proposal: first) else {
            Issue.record("First proposal lost its duplicate guard")
            return
        }
    }

    @Test func atomicClaimStagesAndFreezesApprovedProposal() {
        let registry = PendingProposalRegistry()
        let original = SendProposal(id: "p", agentName: "Cursor", to: ["a@example.com"], subject: "Old", body: "Old")
        let approved = SendProposal(id: "p", agentName: "Cursor", to: original.to, subject: "New", body: "Approved")
        let payload = ProposalAgentPayload(outcome: "edited", proposalId: original.id)
        _ = registry.submit(agentID: "agent", proposal: original)
        guard case .success = registry.claimDelivery(id: original.id, approvedProposal: approved, payload: payload) else {
            Issue.record("Expected claim")
            return
        }
        #expect(registry.proposal(id: original.id) == approved)
        #expect(registry.agentPayload(id: original.id) == payload)
        #expect(!registry.updateDraft(id: original.id, proposal: original))
        #expect(!registry.publishInterim(id: original.id, decision: .reviseRequested, payload: payload))
        #expect(throws: ProposalRevisionApplyError.notWaitingForRevision) {
            try registry.applyRevision(agentID: "agent", proposalId: original.id, proposal: original)
        }
        #expect(!registry.resolve(id: original.id, decision: .cancel))
        registry.markDeliverySucceeded(id: original.id)
        #expect(!registry.resolve(id: original.id, decision: .cancel))
        #expect(registry.resolve(id: original.id, decision: .send))
        #expect(registry.agentPayload(id: original.id) == payload)
    }

    @Test func revisionCollisionPreservesBothOwners() throws {
        let registry = PendingProposalRegistry()
        let first = SendProposal(id: "first", agentName: "Cursor", to: ["a@example.com"], subject: "One", body: "First")
        let second = SendProposal(id: "second", agentName: "Cursor", to: first.to, subject: "Two", body: "Second")
        _ = registry.submit(agentID: "agent", proposal: first)
        _ = registry.submit(agentID: "agent", proposal: second)
        let payload = ProposalAgentPayload(outcome: "revise_requested", proposalId: second.id)
        #expect(registry.publishInterim(id: second.id, decision: .reviseRequested, payload: payload))
        let collision = SendProposal(id: second.id, agentName: "Cursor", to: first.to, subject: first.subject, body: "Changed")
        #expect(throws: PendingProposalEnvelopeError.conflict(proposalId: first.id)) {
            try registry.applyRevision(agentID: "agent", proposalId: second.id, proposal: collision)
        }
        #expect(registry.proposal(id: second.id) == second)
        #expect(registry.agentPayload(id: second.id) == payload)
        #expect(registry.awaitingRevisionIDs(agentID: "agent") == [second.id])
        guard case .deduped(proposalId: "first", _, _) = registry.submit(agentID: "agent", proposal: first),
              case .deduped(proposalId: "second", _, _) = registry.submit(agentID: "agent", proposal: second) else {
            Issue.record("Revision must preserve both duplicate guards")
            return
        }
    }

    @Test func claimedProposalRejectsOutstandingRevision() {
        let registry = PendingProposalRegistry()
        let proposal = SendProposal(id: "p", agentName: "Cursor", to: ["a@example.com"], subject: "Hi", body: "Original")
        _ = registry.submit(agentID: "agent", proposal: proposal)
        let payload = ProposalAgentPayload(outcome: "revise_requested", proposalId: proposal.id)
        #expect(registry.publishInterim(id: proposal.id, decision: .reviseRequested, payload: payload))
        #expect(registry.claimDelivery(id: proposal.id))
        let revised = SendProposal(id: proposal.id, agentName: "Cursor", to: proposal.to, subject: proposal.subject, body: "Changed")
        #expect(throws: ProposalRevisionApplyError.notWaitingForRevision) {
            try registry.applyRevision(agentID: "agent", proposalId: proposal.id, proposal: revised)
        }
        #expect(registry.proposal(id: proposal.id) == proposal)
    }

    @Test func sentEnvelopeCannotBeTakenByDraftOrClaim() {
        let registry = PendingProposalRegistry()
        let sent = SendProposal(id: "sent", agentName: "Cursor", to: ["a@example.com"], subject: "One", body: "First")
        let draft = SendProposal(id: "draft", agentName: "Cursor", to: sent.to, subject: "Two", body: "Second")
        _ = registry.submit(agentID: "agent", proposal: sent)
        _ = registry.submit(agentID: "agent", proposal: draft)
        #expect(registry.resolve(id: sent.id, decision: .send))
        let collision = SendProposal(id: draft.id, agentName: "Cursor", to: sent.to, subject: sent.subject, body: "Changed")
        #expect(!registry.updateDraft(id: draft.id, proposal: collision))
        guard case .failure(.envelope(.alreadySent(proposalId: "sent"))) =
            registry.claimDelivery(id: draft.id, approvedProposal: collision) else {
            Issue.record("Expected an already-sent envelope rejection")
            return
        }
        #expect(registry.proposal(id: draft.id) == draft)
    }

    @Test func handoffPastDeadlineCompletesSoftWaitsBeforeAndAfterSuccess() async {
        let clock = HandoffClock(Date(timeIntervalSince1970: 1_000))
        let registry = PendingProposalRegistry(hardTimeoutSeconds: 60, now: clock.now)
        let proposal = SendProposal(id: "p", agentName: "Cursor", to: ["a@example.com"], subject: "Hi", body: "Hello")
        _ = registry.submit(agentID: "agent", proposal: proposal)
        #expect(registry.claimDelivery(id: proposal.id))
        clock.set(Date(timeIntervalSince1970: 1_601))
        registry.expireIfNeeded()
        #expect(await registry.awaitDecision(id: proposal.id, softTimeout: 1) == .stillAwaiting)
        registry.markDeliverySucceeded(id: proposal.id)
        registry.expireIfNeeded()
        #expect(await registry.awaitDecision(id: proposal.id, softTimeout: 1) == .stillAwaiting)
        #expect(!registry.isExpired(id: proposal.id))
        #expect(registry.resolve(id: proposal.id, decision: .send))
        #expect(await registry.awaitDecision(id: proposal.id, softTimeout: 1) == .decided(.send))
    }

    @Test func ambiguousHandoffWakesWaitersAndBlocksDuplicateDuringRetention() async {
        let clock = HandoffClock(Date(timeIntervalSince1970: 1_000))
        let registry = PendingProposalRegistry(hardTimeoutSeconds: 300, now: clock.now)
        let proposal = SendProposal(id: "p", agentName: "Cursor", to: ["a@example.com"], subject: "Hi", body: "Hello")
        _ = registry.submit(agentID: "agent", proposal: proposal)
        #expect(registry.claimDelivery(id: proposal.id))
        async let wait = registry.awaitDecision(id: proposal.id, softTimeout: 5)
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(registry.markDeliveryUncertain(id: proposal.id))
        let waited = await wait
        #expect(waited == .unknown)
        #expect(await registry.awaitDecision(id: proposal.id, softTimeout: 1) == .unknown)
        #expect(registry.isDeliveryUncertain(id: proposal.id))
        registry.releaseDeliveryClaim(id: proposal.id)
        #expect(!registry.claimDelivery(id: proposal.id))
        #expect(!registry.resolve(id: proposal.id, decision: .cancel))
        #expect(!registry.resolve(id: proposal.id, decision: .send))
        clock.set(Date(timeIntervalSince1970: 1_121))
        registry.expireIfNeeded()
        #expect(registry.isDeliveryUncertain(id: proposal.id))
        #expect(await registry.awaitDecision(id: proposal.id, softTimeout: 1) == .unknown)
        let duplicate = SendProposal(id: "duplicate", agentName: "Cursor", to: proposal.to, subject: proposal.subject, body: "Other")
        guard case .deliveryUnknown(proposalId: "p", _) = registry.submit(agentID: "agent", proposal: duplicate) else {
            Issue.record("Unknown delivery must block duplicates without claiming success")
            return
        }
        clock.set(Date(timeIntervalSince1970: 1_301))
        guard case .created = registry.submit(agentID: "agent", proposal: duplicate) else {
            Issue.record("Expected duplicate guard to end after retention")
            return
        }
    }

    @Test func uncertainFallbackOverridesEarlierSendDecision() async {
        let registry = PendingProposalRegistry()
        let proposal = SendProposal(id: "p", agentName: "Cursor", to: ["a@example.com"], subject: "Hi", body: "Hello")
        _ = registry.submit(agentID: "agent", proposal: proposal)
        #expect(registry.resolve(id: proposal.id, decision: .send))
        #expect(registry.claimDelivery(id: proposal.id))
        #expect(await registry.awaitDecision(id: proposal.id, softTimeout: 1) == .stillAwaiting)
        #expect(registry.markDeliveryUncertain(id: proposal.id))
        #expect(await registry.awaitDecision(id: proposal.id, softTimeout: 1) == .unknown)
        let duplicate = SendProposal(id: "other", agentName: "Cursor", to: proposal.to, subject: proposal.subject, body: "Hello")
        guard case .deliveryUnknown(proposalId: "p", _) = registry.submit(agentID: "agent", proposal: duplicate) else {
            Issue.record("Earlier send decision must not turn uncertainty into success")
            return
        }
    }

    @Test func knownFailureAfterDeadlineExpiresAndWakesWaiters() async {
        let clock = HandoffClock(Date(timeIntervalSince1970: 1_000))
        let registry = PendingProposalRegistry(hardTimeoutSeconds: 60, now: clock.now)
        let proposal = SendProposal(id: "p", agentName: "Cursor", to: ["a@example.com"], subject: "Hi", body: "Hello")
        _ = registry.submit(agentID: "agent", proposal: proposal)
        #expect(registry.claimDelivery(id: proposal.id))
        clock.set(Date(timeIntervalSince1970: 1_601))
        registry.releaseDeliveryClaim(id: proposal.id)
        #expect(await registry.awaitDecision(id: proposal.id, softTimeout: 1) == .expired)
    }
}

private final class HandoffClock: @unchecked Sendable {
    private let lock = NSLock()
    private var instant: Date

    init(_ instant: Date) { self.instant = instant }
    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return instant
    }
    func set(_ value: Date) {
        lock.lock()
        instant = value
        lock.unlock()
    }
}
