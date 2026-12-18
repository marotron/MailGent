import Foundation

/// Result of submitting a send proposal into the pending registry.
public enum PendingProposalSubmitResult: Equatable, Sendable {
    case created(proposalId: String, expiresAt: Date, proposal: SendProposal)
    /// Same agent already has an open confirm for this envelope (headers only).
    case deduped(proposalId: String, expiresAt: Date, proposal: SendProposal)
    /// Same agent already sent this envelope within the hard-timeout retention window.
    case alreadySent(proposalId: String, proposal: SendProposal)
    /// Delivery may have happened; do not retry during the retention window.
    case deliveryUnknown(proposalId: String, proposal: SendProposal)
    /// Another agent already has an open confirm for this envelope.
    case conflict(proposalId: String, agentName: String, expiresAt: Date)
}

/// A draft or revision cannot take an envelope owned by another proposal.
public enum PendingProposalEnvelopeError: Error, Equatable, Sendable {
    case conflict(proposalId: String)
    case alreadySent(proposalId: String)
    case deliveryUnknown(proposalId: String)
}

public enum PendingProposalClaimError: Error, Equatable, Sendable {
    case unavailable
    case expired
    case invalidProposal
    case envelope(PendingProposalEnvelopeError)
}

/// Soft-wait result for `await_propose_send`.
public enum PendingProposalAwaitResult: Equatable, Sendable {
    case stillAwaiting
    case decided(SendProposalDecision)
    case expired
    case unknown
}

/// In-memory pending `propose_send` proposals: envelope dedupe, soft wait, hard expire.
public final class PendingProposalRegistry: @unchecked Sendable {
    public static let defaultHardTimeoutSeconds: TimeInterval = 3_600
    /// DEBUG builds allow 1 minute for dogfooding expiry; Release keeps 5 minutes.
    #if DEBUG
    public static let hardTimeoutMinSeconds: TimeInterval = 60
    #else
    public static let hardTimeoutMinSeconds: TimeInterval = 300
    #endif
    public static let hardTimeoutMaxSeconds: TimeInterval = 28_800
    public static let defaultSoftTimeoutSeconds: TimeInterval = 60
    public static let softTimeoutMinSeconds: TimeInterval = 1
    public static let softTimeoutMaxSeconds: TimeInterval = 120
    /// Keep terminal outcomes briefly so a late `await_propose_send` still sees them.
    public static let terminalRetentionSeconds: TimeInterval = 120
    /// Revise and look round-trips per proposal. The original hard expiry is not reset.
    public static let revisionCap = 5

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<PendingProposalAwaitResult, Never>
    }

    private struct Entry {
        let proposalId: String
        let agentID: String
        var envelopeKey: String
        var proposal: SendProposal
        let expiresAt: Date
        var decision: SendProposalDecision?
        /// One-shot outcome for the next `await_propose_send`. Not terminal.
        var pendingInterim: SendProposalDecision?
        var agentPayload: ProposalAgentPayload?
        var awaitingRevision: Bool
        /// Survives the one-shot interim delivery so `revises` can still be accepted.
        var revisionKind: SendProposalDecision?
        var revisionRoundTrips: Int
        var revisionResults: [ProposalInstructionResult]
        var expired: Bool
        var preparingAttachments: Bool
        var attachmentPreparationError: String?
        var attachmentPreparationStatus: String?
        var attachmentPreparationReference: String?
        var attachmentBatches: [StagedMailAttachments]
        var proposedAttachments: [StagedMailAttachment]
        /// A failed external handoff can be uncertain, not safely retryable.
        var deliveryPhase: DeliveryPhase
        var waiters: [Waiter]
        var terminalAt: Date?
    }

    private struct TerminalEnvelope {
        let proposalId: String
        let proposal: SendProposal
        let retainUntil: Date
        let uncertain: Bool
    }

    private enum DeliveryPhase: Equatable {
        case idle
        case inFlight
        case succeeded
        case uncertain
    }

    private let lock = NSLock()
    private var hardTimeoutSeconds: TimeInterval
    private let now: @Sendable () -> Date
    private var entries: [String: Entry] = [:]
    /// Open (undecided) proposals by envelope key. Key excludes agent so cross-agent conflicts surface.
    private var envelopeIndex: [String: String] = [:]
    /// After a successful send, block bare re-propose of the same envelope for the hard-timeout window.
    private var envelopeTerminalIndex: [String: TerminalEnvelope] = [:]
    private var expirationHandler: (@Sendable (String) -> Void)?
    private var revisionHandler: (@Sendable (String, SendProposal, [ProposalInstructionResult]) -> Void)?
    private var expiryTasks: [String: Task<Void, Never>] = [:]

    public init(
        hardTimeoutSeconds: TimeInterval = PendingProposalRegistry.defaultHardTimeoutSeconds,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.hardTimeoutSeconds = Self.clampHardTimeout(hardTimeoutSeconds)
        self.now = now
    }

    public static func clampHardTimeout(_ seconds: TimeInterval) -> TimeInterval {
        min(max(seconds, hardTimeoutMinSeconds), hardTimeoutMaxSeconds)
    }

    public static func clampSoftTimeout(_ seconds: TimeInterval) -> TimeInterval {
        min(max(seconds, softTimeoutMinSeconds), softTimeoutMaxSeconds)
    }

    /// Envelope key for conflict / already-sent guards: normalized to/cc/bcc/sender/subject (not body, not agent).
    public static func envelopeKey(
        to: [String],
        cc: [String],
        bcc: [String],
        sender: String?,
        subject: String
    ) -> String {
        func norm(_ s: String) -> String {
            s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        func list(_ values: [String]) -> String {
            values.map(norm).joined(separator: "\u{1e}")
        }
        return [
            list(to),
            list(cc),
            list(bcc),
            norm(sender ?? ""),
            norm(subject)
        ].joined(separator: "\u{1f}")
    }

    /// Legacy name — same as `envelopeKey` (body ignored). Prefer `envelopeKey`.
    public static func fingerprint(
        agentID: String,
        to: [String],
        cc: [String],
        bcc: [String],
        sender: String?,
        subject: String,
        body: String
    ) -> String {
        _ = agentID
        _ = body
        return envelopeKey(to: to, cc: cc, bcc: bcc, sender: sender, subject: subject)
    }

    public func setHardTimeoutSeconds(_ seconds: TimeInterval) {
        lock.lock()
        hardTimeoutSeconds = Self.clampHardTimeout(seconds)
        lock.unlock()
    }

    public func readHardTimeoutSeconds() -> TimeInterval {
        lock.lock()
        defer { lock.unlock() }
        return hardTimeoutSeconds
    }

    public func setExpirationHandler(_ handler: (@Sendable (String) -> Void)?) {
        lock.lock()
        expirationHandler = handler
        lock.unlock()
    }

    @discardableResult
    public func submit(
        agentID: String,
        proposal: SendProposal,
        preparationKey: String? = nil
    ) -> PendingProposalSubmitResult {
        expireIfNeeded()
        let key = preparationKey.map { Self.envelopeKey(for: proposal) + "\u{1f}preparing:" + $0 }
            ?? Self.envelopeKey(for: proposal)
        lock.lock()
        if let existingID = envelopeIndex[key],
           let existing = entries[existingID],
           existing.deliveryPhase == .inFlight {
            lock.unlock()
            if existing.agentID == agentID {
                return .deduped(proposalId: existingID, expiresAt: existing.expiresAt, proposal: existing.proposal)
            }
            return .conflict(proposalId: existingID, agentName: existing.proposal.agentName, expiresAt: existing.expiresAt)
        }
        if let terminal = envelopeTerminalIndex[key], terminalIsRetainedLocked(terminal) {
            let proposalId = terminal.proposalId
            let stored = terminal.proposal
            lock.unlock()
            if terminal.uncertain {
                return .deliveryUnknown(proposalId: proposalId, proposal: stored)
            }
            return .alreadySent(proposalId: proposalId, proposal: stored)
        }
        if let existingID = envelopeIndex[key],
           let existing = entries[existingID],
           !existing.expired,
           existing.decision == nil
        {
            let expiresAt = existing.expiresAt
            let stored = existing.proposal
            if existing.agentID != agentID {
                lock.unlock()
                return .conflict(
                    proposalId: existingID,
                    agentName: stored.agentName,
                    expiresAt: expiresAt
                )
            }
            // Same agent: keep the open draft; bare re-propose must not replace it.
            lock.unlock()
            return .deduped(proposalId: existingID, expiresAt: expiresAt, proposal: stored)
        }
        // A reused id must never overwrite an entry or orphan its envelope index.
        if let existing = entries[proposal.id] {
            lock.unlock()
            return .conflict(
                proposalId: existing.proposalId,
                agentName: existing.proposal.agentName,
                expiresAt: existing.expiresAt
            )
        }
        if let terminal = envelopeTerminalIndex.values.first(where: {
            $0.proposalId == proposal.id && terminalIsRetainedLocked($0)
        }) {
            lock.unlock()
            return .conflict(
                proposalId: terminal.proposalId,
                agentName: terminal.proposal.agentName,
                expiresAt: terminal.retainUntil
            )
        }
        let timeout = hardTimeoutSeconds
        let expiresAt = now().addingTimeInterval(timeout)
        let id = proposal.id
        entries[id] = Entry(
            proposalId: id,
            agentID: agentID,
            envelopeKey: key,
            proposal: proposal,
            expiresAt: expiresAt,
            decision: nil,
            pendingInterim: nil,
            agentPayload: nil,
            awaitingRevision: false,
            revisionKind: nil,
            revisionRoundTrips: 0,
            revisionResults: [],
            expired: false,
            preparingAttachments: preparationKey != nil,
            attachmentPreparationError: nil,
            attachmentPreparationStatus: nil,
            attachmentPreparationReference: nil,
            attachmentBatches: [],
            proposedAttachments: proposal.attachments,
            deliveryPhase: .idle,
            waiters: [],
            terminalAt: nil
        )
        envelopeIndex[key] = id
        lock.unlock()
        scheduleExpiry(id: id, expiresAt: expiresAt)
        return .created(proposalId: id, expiresAt: expiresAt, proposal: proposal)
    }

    public func awaitDecision(id: String, softTimeout: TimeInterval) async -> PendingProposalAwaitResult {
        expireIfNeeded()
        let soft = Self.clampSoftTimeout(softTimeout)
        switch peekAwaitState(id: id, soft: soft) {
        case let .finished(result):
            return result
        case let .needsWait(wait):
            let waiterID = UUID()
            return await withCheckedContinuation { continuation in
                let immediate = self.enqueueWaiter(id: id, waiterID: waiterID, continuation: continuation)
                if let immediate {
                    continuation.resume(returning: immediate)
                    return
                }
                Task { [weak self] in
                    let ns = UInt64(wait * 1_000_000_000)
                    try? await Task.sleep(nanoseconds: ns)
                    self?.softTimeout(id: id, waiterID: waiterID)
                }
            }
        }
    }

    private enum PeekAwait {
        case finished(PendingProposalAwaitResult)
        case needsWait(TimeInterval)
    }

    private func peekAwaitState(id: String, soft: TimeInterval) -> PeekAwait {
        lock.lock()
        guard var entry = entries[id] else {
            lock.unlock()
            return .finished(.unknown)
        }
        if entry.expired {
            lock.unlock()
            return .finished(.expired)
        }
        if entry.preparingAttachments || entry.attachmentPreparationError != nil || entry.attachmentPreparationStatus != nil {
            lock.unlock()
            return .finished(.stillAwaiting)
        }
        if entry.deliveryPhase == .uncertain {
            lock.unlock()
            return .finished(.unknown)
        }
        if entry.deliveryPhase != .inFlight, let decision = entry.decision {
            lock.unlock()
            return .finished(.decided(decision))
        }
        if entry.deliveryPhase == .idle, let interim = entry.pendingInterim {
            entry.pendingInterim = nil
            entries[id] = entry
            lock.unlock()
            return .finished(.decided(interim))
        }
        let protectedHandoff = entry.deliveryPhase == .inFlight || entry.deliveryPhase == .succeeded
        let remainingHard = entry.expiresAt.timeIntervalSince(now())
        lock.unlock()
        if protectedHandoff {
            return .needsWait(soft)
        }
        if remainingHard <= 0 {
            expire(id: id)
            // A claim may have won the race with expiry.
            return peekAwaitState(id: id, soft: soft)
        }
        return .needsWait(min(soft, remainingHard))
    }

    /// Returns a terminal result if the entry finished between peek and enqueue; otherwise nil (waiter stored).
    private func enqueueWaiter(
        id: String,
        waiterID: UUID,
        continuation: CheckedContinuation<PendingProposalAwaitResult, Never>
    ) -> PendingProposalAwaitResult? {
        lock.lock()
        defer { lock.unlock() }
        guard var live = entries[id] else { return .unknown }
        if live.expired { return .expired }
        if live.deliveryPhase == .uncertain { return .unknown }
        if live.deliveryPhase != .inFlight, let decision = live.decision { return .decided(decision) }
        if live.deliveryPhase == .idle, let interim = live.pendingInterim {
            live.pendingInterim = nil
            entries[id] = live
            return .decided(interim)
        }
        live.waiters.append(Waiter(id: waiterID, continuation: continuation))
        entries[id] = live
        return nil
    }

    /// Record a terminal human decision (`send`, `openInMail`, `cancel`). Second resolve is a no-op.
    @discardableResult
    public func resolve(
        id: String,
        decision: SendProposalDecision,
        payload: ProposalAgentPayload? = nil
    ) -> Bool {
        expireIfNeeded()
        lock.lock()
        guard var entry = entries[id], !entry.expired, entry.decision == nil else {
            lock.unlock()
            return false
        }
        guard entry.deliveryPhase != .idle || entry.expiresAt > now() else {
            lock.unlock()
            expire(id: id)
            return false
        }
        guard entry.deliveryPhase != .inFlight, entry.deliveryPhase != .uncertain,
              !entry.preparingAttachments, entry.attachmentPreparationError == nil, entry.attachmentPreparationStatus == nil,
              entry.deliveryPhase != .succeeded || decision == .send || decision == .openInMail
        else {
            lock.unlock()
            return false
        }
        entry.decision = decision
        entry.pendingInterim = nil
        entry.awaitingRevision = false
        entry.revisionKind = nil
        switch decision {
        case .send, .reviseRequested, .attentionRequested:
            if let payload { entry.agentPayload = payload }
        case .cancel, .openInMail:
            entry.agentPayload = payload
        case .queueFull:
            break
        }
        let terminalInstant = now()
        entry.terminalAt = terminalInstant
        let waiters = entry.waiters
        entry.waiters = []
        removeEnvelopeIndexLocked(key: entry.envelopeKey, owner: id)
        if decision == .send {
            envelopeTerminalIndex[entry.envelopeKey] = TerminalEnvelope(
                proposalId: id,
                proposal: entry.proposal,
                retainUntil: terminalInstant.addingTimeInterval(hardTimeoutSeconds),
                uncertain: false
            )
        }
        entries[id] = entry
        cancelExpiryTaskLocked(id: id)
        lock.unlock()

        if decision == .cancel {
            for batch in entry.attachmentBatches { try? batch.cleanup() }
        } else if decision == .send || decision == .openInMail {
            Self.scheduleAttachmentCleanup(entry.attachmentBatches)
        }
        for waiter in waiters {
            waiter.continuation.resume(returning: .decided(decision))
        }
        scheduleTerminalCleanup(id: id)
        return true
    }

    /// Mark due proposals expired (hard clock). Safe to call repeatedly.
    public func expireIfNeeded() {
        lock.lock()
        let due = entries.values
            .filter { !$0.expired && $0.decision == nil && $0.deliveryPhase == .idle && $0.expiresAt <= now() }
            .map(\.proposalId)
        lock.unlock()
        for id in due {
            expire(id: id)
        }
        sweepTerminal()
        sweepEnvelopeTerminals()
    }

    public func agentID(for id: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        return entries[id]?.agentID
    }

    public func proposal(id: String) -> SendProposal? {
        lock.lock()
        defer { lock.unlock() }
        return entries[id]?.proposal
    }

    public func expiresAt(id: String) -> Date? {
        lock.lock()
        defer { lock.unlock() }
        return entries[id]?.expiresAt
    }

    /// Legacy claim for the existing await fallback, which uses the stored draft.
    ///
    /// A caller delivering an edited or approved draft must instead use
    /// `claimDelivery(id:approvedProposal:payload:)` and deliver only after success.
    public func claimDelivery(id: String) -> Bool {
        expireIfNeeded()
        lock.lock()
        defer { lock.unlock() }
        guard var entry = entries[id],
              !entry.expired,
              (entry.decision != nil || entry.expiresAt > now()),
              entry.deliveryPhase == .idle,
              !entry.preparingAttachments, entry.attachmentPreparationError == nil, entry.attachmentPreparationStatus == nil
        else {
            return false
        }
        if let owner = envelopeIndex[entry.envelopeKey], owner != id { return false }
        if let terminal = envelopeTerminalIndex[entry.envelopeKey],
           terminalIsRetainedLocked(terminal), terminal.proposalId != id { return false }
        entry.deliveryPhase = .inFlight
        entry.pendingInterim = nil
        envelopeIndex[entry.envelopeKey] = id
        entries[id] = entry
        return true
    }

    /// Atomically stage exactly the approved draft and payload and claim its handoff.
    /// Deliver only the passed proposal after `.success`; on failure do not deliver it.
    /// Release only when the caller knows no external handoff occurred. If an Apple Event
    /// may have been accepted despite an error, call `markDeliveryUncertain(id:)` instead.
    public func claimDelivery(
        id: String,
        approvedProposal: SendProposal,
        payload: ProposalAgentPayload? = nil
    ) -> Result<Void, PendingProposalClaimError> {
        expireIfNeeded()
        lock.lock()
        defer { lock.unlock() }
        guard var entry = entries[id] else { return .failure(.unavailable) }
        guard !entry.expired, entry.expiresAt > now() else { return .failure(.expired) }
        guard entry.decision == nil, entry.deliveryPhase == .idle,
              !entry.preparingAttachments, entry.attachmentPreparationError == nil,
              entry.attachmentPreparationStatus == nil else { return .failure(.unavailable) }
        guard approvedProposal.id == id else { return .failure(.invalidProposal) }
        let key = Self.envelopeKey(for: approvedProposal)
        if let error = envelopeErrorLocked(key: key, owner: id) {
            return .failure(.envelope(error))
        }
        removeEnvelopeIndexLocked(key: entry.envelopeKey, owner: id)
        entry.envelopeKey = key
        entry.proposal = approvedProposal
        entry.agentPayload = payload
        entry.pendingInterim = nil
        entry.awaitingRevision = false
        entry.revisionKind = nil
        entry.deliveryPhase = .inFlight
        envelopeIndex[key] = id
        entries[id] = entry
        return .success(())
    }

    /// Release only after a failure known to have occurred before external handoff.
    public func releaseDeliveryClaim(id: String) {
        lock.lock()
        guard var entry = entries[id], entry.deliveryPhase == .inFlight else {
            lock.unlock()
            return
        }
        entry.deliveryPhase = .idle
        if entry.decision != nil {
            removeEnvelopeIndexLocked(key: entry.envelopeKey, owner: id)
        }
        entries[id] = entry
        let shouldExpire = entry.decision == nil && entry.expiresAt <= now()
        lock.unlock()
        if shouldExpire { expire(id: id) }
    }

    /// Mark deliver finished successfully (or cancel handled). Idempotent claim stays closed.
    public func markDeliverySucceeded(id: String) {
        lock.lock()
        guard var entry = entries[id], entry.deliveryPhase == .inFlight else {
            lock.unlock()
            return
        }
        entry.deliveryPhase = .succeeded
        let waiters = entry.decision == nil ? [] : entry.waiters
        if entry.decision != nil { entry.waiters = [] }
        if let decision = entry.decision {
            let instant = now()
            entry.terminalAt = instant
            removeEnvelopeIndexLocked(key: entry.envelopeKey, owner: id)
            if decision == .send {
                envelopeTerminalIndex[entry.envelopeKey] = TerminalEnvelope(
                    proposalId: id,
                    proposal: entry.proposal,
                    retainUntil: instant.addingTimeInterval(hardTimeoutSeconds),
                    uncertain: false
                )
            }
        }
        entries[id] = entry
        let terminal = entry.decision != nil
        let decision = entry.decision
        lock.unlock()
        if let decision {
            for waiter in waiters {
                waiter.continuation.resume(returning: .decided(decision))
            }
        }
        if terminal { scheduleTerminalCleanup(id: id) }
    }

    /// Fail closed after an external handoff error whose outcome cannot be established.
    /// Wakes all waiters with `.unknown` and blocks the envelope for the hard-timeout retention.
    @discardableResult
    public func markDeliveryUncertain(id: String) -> Bool {
        lock.lock()
        guard var entry = entries[id], entry.deliveryPhase == .inFlight else {
            lock.unlock()
            return false
        }
        let instant = now()
        entry.deliveryPhase = .uncertain
        entry.decision = nil
        entry.pendingInterim = nil
        entry.awaitingRevision = false
        entry.revisionKind = nil
        entry.terminalAt = instant
        let retention = max(Self.terminalRetentionSeconds, hardTimeoutSeconds)
        let waiters = entry.waiters
        entry.waiters = []
        removeEnvelopeIndexLocked(key: entry.envelopeKey, owner: id)
        envelopeTerminalIndex[entry.envelopeKey] = TerminalEnvelope(
            proposalId: id,
            proposal: entry.proposal,
            retainUntil: instant.addingTimeInterval(hardTimeoutSeconds),
            uncertain: true
        )
        entries[id] = entry
        cancelExpiryTaskLocked(id: id)
        lock.unlock()
        Self.scheduleAttachmentCleanup(entry.attachmentBatches)
        for waiter in waiters {
            waiter.continuation.resume(returning: .unknown)
        }
        scheduleTerminalCleanup(id: id, delay: retention)
        return true
    }

    public func isDeliveryUncertain(id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return entries[id]?.deliveryPhase == .uncertain
    }

    public func isDeliverySucceeded(id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return entries[id]?.deliveryPhase == .succeeded
    }

    public func isDeliveryInProgress(id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return entries[id]?.deliveryPhase == .inFlight
    }

    public func attachmentPreparationState(id: String) -> (preparing: Bool, error: String?, status: String?, reference: String?) {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[id] else { return (false, nil, nil, nil) }
        return (entry.preparingAttachments, entry.attachmentPreparationError, entry.attachmentPreparationStatus, entry.attachmentPreparationReference)
    }

    /// Publishes staged bytes and moves the provisional envelope guard atomically.
    /// The caller retains cleanup responsibility if this returns false.
    public func finishAttachmentPreparation(
        id: String, proposal: SendProposal, batch: StagedMailAttachments
    ) -> Bool {
        expireIfNeeded()
        lock.lock()
        defer { lock.unlock() }
        guard var entry = entries[id], entry.preparingAttachments, !entry.expired,
              entry.decision == nil, entry.expiresAt > now(), proposal.id == id else { return false }
        let key = Self.envelopeKey(for: proposal)
        if let collision = envelopeErrorLocked(key: key, owner: id) {
            entry.preparingAttachments = false
            switch collision {
            case .conflict(let otherID):
                entry.attachmentPreparationStatus = entries[otherID]?.agentID == entry.agentID ? "deduped" : "conflict"
                entry.attachmentPreparationReference = otherID
            case .alreadySent(let otherID):
                entry.attachmentPreparationStatus = "already_sent"
                entry.attachmentPreparationReference = otherID
            case .deliveryUnknown(let otherID):
                entry.attachmentPreparationStatus = "delivery_unknown"
                entry.attachmentPreparationReference = otherID
            }
            entry.terminalAt = now()
            removeEnvelopeIndexLocked(key: entry.envelopeKey, owner: id)
            entries[id] = entry
            cancelExpiryTaskLocked(id: id)
            scheduleTerminalCleanup(id: id)
            return false
        }
        removeEnvelopeIndexLocked(key: entry.envelopeKey, owner: id)
        entry.envelopeKey = key
        entry.proposal = proposal
        entry.preparingAttachments = false
        entry.attachmentBatches.append(batch)
        entry.proposedAttachments = proposal.attachments
        envelopeIndex[key] = id
        entries[id] = entry
        return true
    }

    public func failAttachmentPreparation(id: String, message: String) {
        lock.lock()
        guard var entry = entries[id], entry.preparingAttachments, !entry.expired else {
            lock.unlock()
            return
        }
        entry.preparingAttachments = false
        entry.attachmentPreparationError = message
        entry.terminalAt = now()
        removeEnvelopeIndexLocked(key: entry.envelopeKey, owner: id)
        entries[id] = entry
        cancelExpiryTaskLocked(id: id)
        lock.unlock()
        scheduleTerminalCleanup(id: id)
    }

    public func removedAttachments(id: String) -> [StagedMailAttachment] {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[id] else { return [] }
        let kept = Set(entry.proposal.attachments.map(\.stagedPath))
        return entry.proposedAttachments.filter { !kept.contains($0.stagedPath) }
    }

    public func isExpired(id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return entries[id]?.expired == true
    }

    /// Keep an agent payload on the open proposal until `resolve` or the next interim.
    public func stagePayload(id: String, payload: ProposalAgentPayload) {
        lock.lock()
        defer { lock.unlock() }
        guard var entry = entries[id], !entry.expired, entry.decision == nil,
              entry.deliveryPhase == .idle, entry.expiresAt > now() else { return }
        entry.agentPayload = payload
        entries[id] = entry
    }

    /// Replace the draft that delivery will use. Does not decide or reset the deadline.
    @discardableResult
    public func updateDraft(id: String, proposal: SendProposal) -> Bool {
        expireIfNeeded()
        lock.lock()
        defer { lock.unlock() }
        guard var entry = entries[id], !entry.expired, entry.decision == nil,
              entry.deliveryPhase == .idle, entry.expiresAt > now(), proposal.id == id else { return false }
        let key = Self.envelopeKey(for: proposal)
        guard envelopeErrorLocked(key: key, owner: id) == nil else { return false }
        removeEnvelopeIndexLocked(key: entry.envelopeKey, owner: id)
        entry.envelopeKey = key
        entry.proposal = proposal
        envelopeIndex[key] = id
        entries[id] = entry
        return true
    }

    public func agentPayload(id: String) -> ProposalAgentPayload? {
        lock.lock()
        defer { lock.unlock() }
        return entries[id]?.agentPayload
    }

    public func revisionRoundTrips(id: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return entries[id]?.revisionRoundTrips ?? 0
    }

    public func revisionResults(id: String) -> [ProposalInstructionResult] {
        lock.lock()
        defer { lock.unlock() }
        return entries[id]?.revisionResults ?? []
    }

    /// Further Ask to revise / Ask to look. Send, Open in Mail, and Cancel stay available.
    public func canRequestRevision(id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[id], !entry.expired, entry.decision == nil,
              entry.deliveryPhase == .idle, entry.expiresAt > now() else { return false }
        return entry.revisionRoundTrips < Self.revisionCap
    }

    /// Proposal ids for this agent that are waiting on `propose_send` with `revises`.
    public func awaitingRevisionIDs(agentID: String) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return entries.values
            .filter {
                $0.agentID == agentID
                    && $0.awaitingRevision
                    && !$0.expired
                    && $0.decision == nil
                    && $0.deliveryPhase == .idle
            }
            .map(\.proposalId)
            .sorted()
    }

    public func setRevisionHandler(
        _ handler: (@Sendable (String, SendProposal, [ProposalInstructionResult]) -> Void)?
    ) {
        lock.lock()
        revisionHandler = handler
        lock.unlock()
    }

    /// Wake `await_propose_send` with revise or attention. Does not deliver mail, cancel, or move the deadline.
    @discardableResult
    public func publishInterim(
        id: String,
        decision: SendProposalDecision,
        payload: ProposalAgentPayload
    ) -> Bool {
        guard decision == .reviseRequested || decision == .attentionRequested else { return false }
        lock.lock()
        guard var entry = entries[id], !entry.expired, entry.decision == nil,
              entry.deliveryPhase == .idle, entry.expiresAt > now() else {
            lock.unlock()
            return false
        }
        guard entry.revisionRoundTrips < Self.revisionCap else {
            lock.unlock()
            return false
        }
        entry.revisionRoundTrips += 1
        entry.awaitingRevision = true
        entry.revisionKind = decision
        entry.agentPayload = payload
        entry.pendingInterim = decision
        let waiters = entry.waiters
        entry.waiters = []
        if !waiters.isEmpty {
            entry.pendingInterim = nil
        }
        let expiresAt = entry.expiresAt
        entries[id] = entry
        lock.unlock()
        _ = expiresAt
        for waiter in waiters {
            waiter.continuation.resume(returning: .decided(decision))
        }
        return true
    }

    /// Swap the draft in place after `propose_send` `revises`. Same id, same hard deadline.
    public func applyRevision(
        agentID: String,
        proposalId: String,
        proposal: SendProposal,
        results: [ProposalInstructionResult] = [],
        attachmentBatch: StagedMailAttachments? = nil
    ) throws {
        expireIfNeeded()
        lock.lock()
        guard var entry = entries[proposalId] else {
            lock.unlock()
            throw ProposalRevisionApplyError.unknown
        }
        if entry.expired || (entry.deliveryPhase == .idle && entry.expiresAt <= now()) {
            lock.unlock()
            throw ProposalRevisionApplyError.expired
        }
        guard entry.agentID == agentID else {
            lock.unlock()
            throw ProposalRevisionApplyError.wrongAgent
        }
        guard entry.awaitingRevision,
              entry.decision == nil,
              entry.deliveryPhase == .idle,
              entry.revisionKind == .reviseRequested || entry.revisionKind == .attentionRequested
        else {
            lock.unlock()
            throw ProposalRevisionApplyError.notWaitingForRevision
        }
        guard proposal.id == proposalId else {
            lock.unlock()
            throw ProposalRevisionApplyError.unknown
        }
        let key = Self.envelopeKey(for: proposal)
        if let error = envelopeErrorLocked(key: key, owner: proposalId) {
            lock.unlock()
            throw error
        }
        removeEnvelopeIndexLocked(key: entry.envelopeKey, owner: proposalId)
        entry.envelopeKey = key
        entry.proposal = proposal
        entry.awaitingRevision = false
        entry.revisionKind = nil
        entry.pendingInterim = nil
        entry.agentPayload = nil
        entry.revisionResults = results
        if let attachmentBatch { entry.attachmentBatches.append(attachmentBatch) }
        entry.proposedAttachments = proposal.attachments
        envelopeIndex[key] = proposalId
        entries[proposalId] = entry
        let handler = revisionHandler
        lock.unlock()
        handler?(proposalId, proposal, results)
    }

    // MARK: - Private

    private static func envelopeKey(for proposal: SendProposal) -> String {
        let envelope = envelopeKey(
            to: proposal.to,
            cc: proposal.cc,
            bcc: proposal.bcc,
            sender: proposal.sender,
            subject: proposal.subject
        )
        guard !proposal.attachments.isEmpty else { return envelope }
        let files = proposal.attachments.map {
            $0.sha256 + ":" + Data($0.displayName.utf8).base64EncodedString()
        }.sorted()
        return envelope + "\u{1f}attachments:" + files.joined(separator: ",")
    }

    /// All index ownership checks and moves happen while holding `lock`.
    private func envelopeErrorLocked(key: String, owner: String) -> PendingProposalEnvelopeError? {
        if let terminal = envelopeTerminalIndex[key], terminalIsRetainedLocked(terminal) {
            return terminal.uncertain
                ? .deliveryUnknown(proposalId: terminal.proposalId)
                : .alreadySent(proposalId: terminal.proposalId)
        }
        if let existing = envelopeIndex[key], existing != owner {
            return .conflict(proposalId: existing)
        }
        return nil
    }

    private func removeEnvelopeIndexLocked(key: String, owner: String) {
        if envelopeIndex[key] == owner {
            envelopeIndex[key] = nil
        }
    }

    private func terminalIsRetainedLocked(_ terminal: TerminalEnvelope) -> Bool {
        terminal.retainUntil > now() || entries[terminal.proposalId]?.deliveryPhase == .inFlight
    }

    private func softTimeout(id: String, waiterID: UUID) {
        lock.lock()
        guard var entry = entries[id] else {
            lock.unlock()
            return
        }
        guard let idx = entry.waiters.firstIndex(where: { $0.id == waiterID }) else {
            lock.unlock()
            return
        }
        if entry.expired {
            let waiter = entry.waiters.remove(at: idx)
            entries[id] = entry
            lock.unlock()
            waiter.continuation.resume(returning: .expired)
            return
        }
        if entry.deliveryPhase == .uncertain {
            let waiter = entry.waiters.remove(at: idx)
            entries[id] = entry
            lock.unlock()
            waiter.continuation.resume(returning: .unknown)
            return
        }
        if entry.deliveryPhase == .idle, let interim = entry.pendingInterim {
            entry.pendingInterim = nil
            let waiter = entry.waiters.remove(at: idx)
            entries[id] = entry
            lock.unlock()
            waiter.continuation.resume(returning: .decided(interim))
            return
        }
        if entry.deliveryPhase != .inFlight, let decision = entry.decision {
            let waiter = entry.waiters.remove(at: idx)
            entries[id] = entry
            lock.unlock()
            waiter.continuation.resume(returning: .decided(decision))
            return
        }
        if entry.deliveryPhase == .idle && entry.expiresAt <= now() {
            lock.unlock()
            expire(id: id)
            // Expiry can lose a race to a claim. Always complete this soft wait.
            softTimeout(id: id, waiterID: waiterID)
            return
        }
        let waiter = entry.waiters.remove(at: idx)
        entries[id] = entry
        lock.unlock()
        waiter.continuation.resume(returning: .stillAwaiting)
    }

    private func expire(id: String) {
        lock.lock()
        guard var entry = entries[id], !entry.expired, entry.decision == nil,
              entry.deliveryPhase == .idle, entry.expiresAt <= now() else {
            lock.unlock()
            return
        }
        entry.expired = true
        entry.terminalAt = now()
        let waiters = entry.waiters
        entry.waiters = []
        removeEnvelopeIndexLocked(key: entry.envelopeKey, owner: id)
        entries[id] = entry
        cancelExpiryTaskLocked(id: id)
        let handler = expirationHandler
        lock.unlock()

        for batch in entry.attachmentBatches { try? batch.cleanup() }
        for waiter in waiters {
            waiter.continuation.resume(returning: .expired)
        }
        handler?(id)
        scheduleTerminalCleanup(id: id)
    }

    private func scheduleExpiry(id: String, expiresAt: Date) {
        let delay = expiresAt.timeIntervalSince(now())
        let task = Task { [weak self] in
            if delay > 0 {
                let ns = UInt64(delay * 1_000_000_000)
                try? await Task.sleep(nanoseconds: ns)
            }
            self?.expireIfNeeded()
        }
        lock.lock()
        expiryTasks[id]?.cancel()
        expiryTasks[id] = task
        lock.unlock()
    }

    private func cancelExpiryTaskLocked(id: String) {
        expiryTasks[id]?.cancel()
        expiryTasks[id] = nil
    }

    private func scheduleTerminalCleanup(
        id: String,
        delay: TimeInterval = PendingProposalRegistry.terminalRetentionSeconds
    ) {
        Task { [weak self] in
            let ns = UInt64(delay * 1_000_000_000)
            try? await Task.sleep(nanoseconds: ns)
            self?.sweepTerminal()
            _ = id
        }
    }

    /// Mail may read files after an Apple Event returns; retain handoff copies for 24 hours.
    private static func scheduleAttachmentCleanup(_ batches: [StagedMailAttachments]) {
        guard !batches.isEmpty else { return }
        for batch in batches {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: batch.directory)
        }
        Task.detached {
            try? await Task.sleep(nanoseconds: 86_400_000_000_000)
            for batch in batches { try? batch.cleanup() }
        }
    }

    private func sweepTerminal() {
        lock.lock()
        let cutoff = now().addingTimeInterval(-Self.terminalRetentionSeconds)
        let stale = entries.values
            .filter { entry in
                guard let terminalAt = entry.terminalAt else { return false }
                if entry.deliveryPhase == .uncertain,
                   let terminal = envelopeTerminalIndex[entry.envelopeKey],
                   terminal.proposalId == entry.proposalId,
                   terminalIsRetainedLocked(terminal) { return false }
                return entry.deliveryPhase != .inFlight && terminalAt <= cutoff
            }
            .map(\.proposalId)
        for id in stale {
            entries[id] = nil
            cancelExpiryTaskLocked(id: id)
        }
        lock.unlock()
    }

    private func sweepEnvelopeTerminals() {
        lock.lock()
        for (key, terminal) in envelopeTerminalIndex where !terminalIsRetainedLocked(terminal) {
            envelopeTerminalIndex[key] = nil
        }
        lock.unlock()
    }
}
