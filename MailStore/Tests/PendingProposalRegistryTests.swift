import Foundation
import Testing
@testable import MailStore

@Suite struct PendingProposalRegistryTests {
    @Test func submitCreatesAwaitingProposal() {
        let clock = FakeClock(Date(timeIntervalSince1970: 1_000))
        let registry = PendingProposalRegistry(hardTimeoutSeconds: 3_600, now: clock.now)
        let proposal = makeProposal()

        let result = registry.submit(agentID: "agent-1", proposal: proposal)

        guard case let .created(id, expiresAt, stored) = result else {
            Issue.record("expected created")
            return
        }
        #expect(id == proposal.id)
        #expect(stored.id == proposal.id)
        #expect(expiresAt == Date(timeIntervalSince1970: 4_600))
    }

    @Test func fingerprintHitReturnsSameIdWithoutSecondCreate() {
        let registry = PendingProposalRegistry(hardTimeoutSeconds: 3_600)
        let first = makeProposal(id: "p1", subject: "Hi", body: "Hello")
        let second = makeProposal(id: "p2", subject: "Hi", body: "Hello")

        let a = registry.submit(agentID: "agent-1", proposal: first)
        let b = registry.submit(agentID: "agent-1", proposal: second)

        guard case let .created(idA, _, _) = a else {
            Issue.record("expected created")
            return
        }
        guard case let .deduped(idB, _, _) = b else {
            Issue.record("expected deduped")
            return
        }
        #expect(idA == idB)
        #expect(idA == "p1")
    }

    @Test func envelopeDedupeIgnoresBodyChanges() {
        let registry = PendingProposalRegistry(hardTimeoutSeconds: 3_600)
        let first = makeProposal(id: "p1", subject: "Thanks", body: "Draft A")
        let second = makeProposal(id: "p2", subject: "Thanks", body: "Draft B fresh copy")

        let a = registry.submit(agentID: "agent-1", proposal: first)
        let b = registry.submit(agentID: "agent-1", proposal: second)

        guard case let .created(idA, _, stored) = a,
              case let .deduped(idB, _, kept) = b
        else {
            Issue.record("expected envelope dedupe")
            return
        }
        #expect(idA == idB)
        #expect(kept.body == "Draft A")
        #expect(stored.body == "Draft A")
    }

    @Test func envelopeConflictAcrossAgentsWhileAwaiting() {
        let registry = PendingProposalRegistry(hardTimeoutSeconds: 3_600)
        let first = makeProposal(id: "p1", subject: "Hi", body: "Hello", agentName: "Jobby")
        let second = makeProposal(id: "p2", subject: "Hi", body: "Other body", agentName: "Admin")

        let a = registry.submit(agentID: "agent-1", proposal: first)
        let b = registry.submit(agentID: "agent-2", proposal: second)

        guard case let .created(idA, _, _) = a else {
            Issue.record("expected created")
            return
        }
        guard case let .conflict(idB, agentName, _) = b else {
            Issue.record("expected conflict")
            return
        }
        #expect(idA == idB)
        #expect(agentName == "Jobby")
    }

    @Test func alreadySentBlocksBareReproposeWithinHardTimeout() {
        let clock = FakeClock(Date(timeIntervalSince1970: 1_000))
        let registry = PendingProposalRegistry(hardTimeoutSeconds: 3_600, now: clock.now)
        let first = makeProposal(id: "p1", subject: "Hi", body: "Hello")
        guard case let .created(id, _, _) = registry.submit(agentID: "agent-1", proposal: first) else {
            Issue.record("expected created")
            return
        }
        #expect(registry.resolve(id: id, decision: .send))

        let again = makeProposal(id: "p2", subject: "Hi", body: "Fresh copy")
        let result = registry.submit(agentID: "agent-1", proposal: again)
        guard case let .alreadySent(sentId, stored) = result else {
            Issue.record("expected alreadySent")
            return
        }
        #expect(sentId == id)
        #expect(stored.subject == "Hi")

        clock.instant = Date(timeIntervalSince1970: 1_000 + 3_601)
        let afterTTL = registry.submit(agentID: "agent-1", proposal: makeProposal(id: "p3", subject: "Hi", body: "Later"))
        guard case .created = afterTTL else {
            Issue.record("expected create after envelope TTL")
            return
        }
    }

    @Test func cancelDoesNotArmAlreadySentEnvelope() {
        let registry = PendingProposalRegistry(hardTimeoutSeconds: 3_600)
        let first = makeProposal(id: "p1", subject: "Hi", body: "Hello")
        guard case let .created(id, _, _) = registry.submit(agentID: "agent-1", proposal: first) else {
            Issue.record("expected created")
            return
        }
        #expect(registry.resolve(id: id, decision: .cancel))

        let again = registry.submit(
            agentID: "agent-1",
            proposal: makeProposal(id: "p2", subject: "Hi", body: "Retry")
        )
        guard case .created = again else {
            Issue.record("expected create after cancel")
            return
        }
    }

    @Test func fingerprintIgnoresContext() {
        let registry = PendingProposalRegistry()
        let withContext = makeProposal(id: "a")
        // Context is not on SendProposal factory here — envelope API ignores it by construction.
        let again = makeProposal(id: "b", subject: withContext.subject, body: withContext.body)
        let a = registry.submit(agentID: "agent-1", proposal: withContext)
        let b = registry.submit(agentID: "agent-1", proposal: again)
        guard case let .created(id, _, _) = a,
              case let .deduped(same, _, _) = b
        else {
            Issue.record("expected dedupe")
            return
        }
        #expect(id == same)
    }

    @Test func softWaitTimesOutWhileStillAwaiting() async {
        let registry = PendingProposalRegistry(hardTimeoutSeconds: 3_600)
        let proposal = makeProposal()
        guard case let .created(id, _, _) = registry.submit(agentID: "agent-1", proposal: proposal) else {
            Issue.record("expected created")
            return
        }

        let result = await registry.awaitDecision(id: id, softTimeout: 1)
        #expect(result == .stillAwaiting)
    }

    @Test func resolveWakesAwaiterWithDecision() async {
        let registry = PendingProposalRegistry(hardTimeoutSeconds: 3_600)
        let proposal = makeProposal()
        guard case let .created(id, _, _) = registry.submit(agentID: "agent-1", proposal: proposal) else {
            Issue.record("expected created")
            return
        }

        async let wait = registry.awaitDecision(id: id, softTimeout: 60)
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(registry.resolve(id: id, decision: .send))
        let result = await wait
        #expect(result == .decided(.send))
    }

    @Test func secondResolveIsNoOp() {
        let registry = PendingProposalRegistry()
        let proposal = makeProposal()
        guard case let .created(id, _, _) = registry.submit(agentID: "agent-1", proposal: proposal) else {
            Issue.record("expected created")
            return
        }
        #expect(registry.resolve(id: id, decision: .send))
        #expect(!registry.resolve(id: id, decision: .cancel))
    }

    @Test func resolveQueueFullWakesAwaiterAndSurvivesLateAwait() async {
        let registry = PendingProposalRegistry(hardTimeoutSeconds: 3_600)
        let proposal = makeProposal()
        guard case let .created(id, _, _) = registry.submit(agentID: "agent-1", proposal: proposal) else {
            Issue.record("expected created")
            return
        }
        let oldest = Date(timeIntervalSince1970: 4_600)
        async let wait = registry.awaitDecision(id: id, softTimeout: 60)
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(
            registry.resolve(
                id: id,
                decision: .queueFull(retryAfterSeconds: 120, oldestExpiresAt: oldest)
            )
        )
        let result = await wait
        #expect(result == .decided(.queueFull(retryAfterSeconds: 120, oldestExpiresAt: oldest)))
        #expect(
            await registry.awaitDecision(id: id, softTimeout: 1)
                == .decided(.queueFull(retryAfterSeconds: 120, oldestExpiresAt: oldest))
        )
    }

    @Test func hardClockExpiresWithoutDeliverDecision() async {
        let clock = FakeClock(Date(timeIntervalSince1970: 1_000))
        let registry = PendingProposalRegistry(hardTimeoutSeconds: 300, now: clock.now)
        let proposal = makeProposal()
        guard case let .created(id, _, _) = registry.submit(agentID: "agent-1", proposal: proposal) else {
            Issue.record("expected created")
            return
        }

        clock.instant = Date(timeIntervalSince1970: 1_301)
        registry.expireIfNeeded()

        let result = await registry.awaitDecision(id: id, softTimeout: 1)
        #expect(result == .expired)
        #expect(!registry.resolve(id: id, decision: .send))
    }

    @Test func lateAwaitAfterTerminalStillReturnsOutcome() async {
        let registry = PendingProposalRegistry()
        let proposal = makeProposal()
        guard case let .created(id, _, _) = registry.submit(agentID: "agent-1", proposal: proposal) else {
            Issue.record("expected created")
            return
        }
        #expect(registry.resolve(id: id, decision: .cancel))
        let result = await registry.awaitDecision(id: id, softTimeout: 1)
        #expect(result == .decided(.cancel))
    }

    @Test func unknownIdReturnsUnknown() async {
        let registry = PendingProposalRegistry()
        let result = await registry.awaitDecision(id: "missing", softTimeout: 1)
        #expect(result == .unknown)
    }

    @Test func hardTimeoutClampedFromSettingsSeconds() {
        let registry = PendingProposalRegistry(hardTimeoutSeconds: 10)
        #expect(registry.readHardTimeoutSeconds() == PendingProposalRegistry.hardTimeoutMinSeconds)

        registry.setHardTimeoutSeconds(99_999)
        #expect(registry.readHardTimeoutSeconds() == 28_800)

        let clock = FakeClock(Date(timeIntervalSince1970: 0))
        let mid = PendingProposalRegistry(hardTimeoutSeconds: 1_800, now: clock.now)
        let proposal = makeProposal()
        guard case let .created(_, expiresAt, _) = mid.submit(agentID: "a", proposal: proposal) else {
            Issue.record("expected created")
            return
        }
        #expect(expiresAt == Date(timeIntervalSince1970: 1_800))
    }

    @Test func expirationHandlerFiresOnHardExpire() {
        let clock = FakeClock(Date(timeIntervalSince1970: 0))
        let registry = PendingProposalRegistry(hardTimeoutSeconds: 300, now: clock.now)
        let box = ExpireBox()
        registry.setExpirationHandler { id in box.id = id }
        let proposal = makeProposal(id: "exp-1")
        _ = registry.submit(agentID: "a", proposal: proposal)
        clock.instant = Date(timeIntervalSince1970: 301)
        registry.expireIfNeeded()
        #expect(box.id == "exp-1")
    }

    @Test func releaseDeliveryClaimAllowsSecondClaim() {
        let registry = PendingProposalRegistry()
        let proposal = makeProposal()
        guard case let .created(id, _, _) = registry.submit(agentID: "agent-1", proposal: proposal) else {
            Issue.record("expected created")
            return
        }
        #expect(registry.resolve(id: id, decision: .send))
        #expect(registry.claimDelivery(id: id))
        #expect(!registry.claimDelivery(id: id))
        #expect(!registry.isDeliverySucceeded(id: id))

        registry.releaseDeliveryClaim(id: id)
        #expect(registry.claimDelivery(id: id))
        registry.markDeliverySucceeded(id: id)
        #expect(registry.isDeliverySucceeded(id: id))
        #expect(!registry.claimDelivery(id: id))
    }

    @Test func claimDeliveryAllowedBeforeDecisionForConfirmHandoff() {
        let registry = PendingProposalRegistry()
        let proposal = makeProposal()
        guard case let .created(id, _, _) = registry.submit(agentID: "agent-1", proposal: proposal) else {
            Issue.record("expected created")
            return
        }
        #expect(registry.claimDelivery(id: id))
        registry.markDeliverySucceeded(id: id)
        #expect(registry.resolve(id: id, decision: .send))
        #expect(registry.isDeliverySucceeded(id: id))
        #expect(!registry.claimDelivery(id: id))
    }

    @Test func claimDeliveryAllowedAfterCancelForAwaitPath() {
        let registry = PendingProposalRegistry()
        let proposal = makeProposal()
        guard case let .created(id, _, _) = registry.submit(agentID: "agent-1", proposal: proposal) else {
            Issue.record("expected created")
            return
        }
        #expect(registry.resolve(id: id, decision: .cancel))
        #expect(registry.claimDelivery(id: id))
        registry.markDeliverySucceeded(id: id)
        #expect(registry.isDeliverySucceeded(id: id))
    }

    @Test func reviseWakesAwaiterWithoutExpiringOrResettingDeadline() async throws {
        let clock = FakeClock(Date(timeIntervalSince1970: 1_000))
        let registry = PendingProposalRegistry(hardTimeoutSeconds: 3_600, now: clock.now)
        let proposal = makeProposal(id: "p1")
        guard case let .created(id, expiresAt, _) = registry.submit(agentID: "agent-1", proposal: proposal) else {
            Issue.record("expected created")
            return
        }
        async let wait = registry.awaitDecision(id: id, softTimeout: 60)
        try? await Task.sleep(nanoseconds: 50_000_000)
        let payload = ProposalAgentPayload(outcome: "revise_requested", proposalId: id)
        #expect(registry.publishInterim(id: id, decision: .reviseRequested, payload: payload))
        let result = await wait
        #expect(result == .decided(.reviseRequested))
        #expect(registry.expiresAt(id: id) == expiresAt)
        #expect(registry.isExpired(id: id) == false)
        #expect(await registry.awaitDecision(id: id, softTimeout: 1) == .stillAwaiting)

        let revised = makeProposal(id: id, subject: "Next", body: "Draft v2")
        try registry.applyRevision(agentID: "agent-1", proposalId: id, proposal: revised)
        #expect(registry.proposal(id: id)?.body == "Draft v2")
        #expect(registry.expiresAt(id: id) == expiresAt)

        #expect(throws: ProposalRevisionApplyError.wrongAgent) {
            try registry.applyRevision(agentID: "other", proposalId: id, proposal: revised)
        }
        #expect(throws: ProposalRevisionApplyError.notWaitingForRevision) {
            try registry.applyRevision(agentID: "agent-1", proposalId: id, proposal: revised)
        }
    }

    @Test func revisionKeepsTypedInstructionResultsForTheReplacementDraft() throws {
        let registry = PendingProposalRegistry()
        let proposal = makeProposal(id: "p1")
        _ = registry.submit(agentID: "agent-1", proposal: proposal)
        let reference = ProposalReferenceRecord(
            id: "r1",
            quote: "Hello",
            note: nil,
            stale: false,
            instructions: [
                ProposalPassageInstruction(
                    id: "accurate",
                    kind: .ask,
                    label: "Check this is accurate",
                    answerShape: .yesNo
                ),
            ]
        )
        let payload = ProposalAgentPayload(
            outcome: "attention_requested",
            proposalId: proposal.id,
            references: [reference]
        )
        #expect(registry.publishInterim(id: proposal.id, decision: .attentionRequested, payload: payload))
        let result = ProposalInstructionResult(
            referenceID: "r1",
            instructionID: "accurate",
            status: .pass,
            answer: .yesNo(true)
        )

        try registry.applyRevision(
            agentID: "agent-1",
            proposalId: proposal.id,
            proposal: makeProposal(id: proposal.id, body: "Hello"),
            results: [result]
        )

        #expect(registry.revisionResults(id: proposal.id) == [result])
    }

    @Test func revisionCapStopsTheSixthRoundTrip() {
        let registry = PendingProposalRegistry(hardTimeoutSeconds: 3_600)
        let proposal = makeProposal(id: "p1")
        guard case let .created(id, _, _) = registry.submit(agentID: "agent-1", proposal: proposal) else {
            Issue.record("expected created")
            return
        }
        let payload = ProposalAgentPayload(outcome: "attention_requested", proposalId: id)
        for _ in 0..<PendingProposalRegistry.revisionCap {
            #expect(registry.publishInterim(id: id, decision: .attentionRequested, payload: payload))
            let revised = makeProposal(id: id, body: "v")
            try? registry.applyRevision(agentID: "agent-1", proposalId: id, proposal: revised)
        }
        #expect(registry.canRequestRevision(id: id) == false)
        #expect(!registry.publishInterim(id: id, decision: .reviseRequested, payload: payload))
        #expect(registry.resolve(id: id, decision: .send))
    }

    @Test func awaitingRevisionIDsListsOnlyThisAgentsOpenRevisions() {
        let registry = PendingProposalRegistry(hardTimeoutSeconds: 3_600)
        let first = makeProposal(id: "p1", subject: "One")
        let second = makeProposal(id: "p2", subject: "Two")
        let other = makeProposal(id: "p3", subject: "Other")
        _ = registry.submit(agentID: "agent-1", proposal: first)
        _ = registry.submit(agentID: "agent-1", proposal: second)
        _ = registry.submit(agentID: "agent-2", proposal: other)
        #expect(registry.awaitingRevisionIDs(agentID: "agent-1").isEmpty)

        let payload = ProposalAgentPayload(outcome: "attention_requested", proposalId: "p1")
        #expect(registry.publishInterim(id: "p1", decision: .attentionRequested, payload: payload))
        #expect(registry.awaitingRevisionIDs(agentID: "agent-1") == ["p1"])
        #expect(registry.awaitingRevisionIDs(agentID: "agent-2").isEmpty)

        #expect(registry.publishInterim(
            id: "p2",
            decision: .reviseRequested,
            payload: ProposalAgentPayload(outcome: "revise_requested", proposalId: "p2")
        ))
        #expect(registry.awaitingRevisionIDs(agentID: "agent-1") == ["p1", "p2"])

        #expect(registry.publishInterim(
            id: "p3",
            decision: .attentionRequested,
            payload: ProposalAgentPayload(outcome: "attention_requested", proposalId: "p3")
        ))
        #expect(registry.awaitingRevisionIDs(agentID: "agent-2") == ["p3"])
        #expect(registry.awaitingRevisionIDs(agentID: "agent-1") == ["p1", "p2"])
    }
}

private final class FakeClock: @unchecked Sendable {
    private let lock = NSLock()
    private var _instant: Date

    var instant: Date {
        get { lock.lock(); defer { lock.unlock() }; return _instant }
        set { lock.lock(); _instant = newValue; lock.unlock() }
    }

    init(_ instant: Date) { _instant = instant }

    var now: @Sendable () -> Date {
        { [self] in self.instant }
    }
}

private final class ExpireBox: @unchecked Sendable {
    var id: String?
}

private func makeProposal(
    id: String = UUID().uuidString,
    subject: String = "Hi",
    body: String = "Hello",
    to: [String] = ["alex@example.com"],
    agentName: String = "Cursor"
) -> SendProposal {
    SendProposal(
        id: id,
        agentName: agentName,
        to: to,
        subject: subject,
        body: body
    )
}
