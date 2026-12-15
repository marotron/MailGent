import Foundation

/// Thread-safe loopback session: auth + optional read gateway + index lifecycle.
public final class LoopbackHost: @unchecked Sendable {
    public let pairing: Pairing
    public let audit: AuditLog?
    public let grants: GrantGate
    public let ledger: DraftLedger

    private let lock = NSLock()
    private var gateway: AgentReadAPI?
    private var indexUpdater: (any IndexUpdating)?
    private var sourceController: (any MailSourceControlling)?
    private var appleMailOpener: (any AppleMailOpening)?
    private var mailOutgoingSender: (any MailOutgoingSending)?
    /// Off by default — agents may call MCP `open_in_mail` only when the companion enables it.
    private var agentMayOpenInMail = false
    /// Off by default — agents may call MCP `propose_send` only when the companion enables it.
    private var agentMayProposeSend = false
    /// Both the agent and at least one root must be explicitly permitted.
    private var attachmentAgentIDs: Set<String> = []
    private var attachmentAllowedRoots: [String] = []
    /// Off by default — optional `propose_send` `context` thread is ignored until Settings Experimental enables it.
    private var proposeSendContextExperimental = false
    /// Off by default — `list_accounts` / `propose_send` sender catalog omit empty-placement identities.
    private var revealAccountsWithNoPlacements = false
    /// Off by default — master Secret constants Settings toggle.
    private var secretConstantsEnabled = false
    /// Off by default — Access log skips soft `await_propose_send` / `await_ask` `awaiting_user` polls.
    private var logAwaitProposeSendSoftWaits = false
    /// Snapshot refreshed by the companion when the sealed catalog changes.
    private var secretConstantsCatalog = SecretConstantsCatalog()
    /// Suspends until the user chooses Send / Open in Mail / Cancel (or window close → Cancel).
    private var sendProposalPrompter: (@Sendable (SendProposal) async -> SendProposalDecision)?
    /// Pending propose_send confirmations (ack + soft await + hard expire).
    public let pendingProposals: PendingProposalRegistry
    /// Pending Conditional Ask prompts (ack + soft await + hard expire + post-allow lease).
    public let pendingAsks: PendingAskRegistry
    private var indexState = LoopbackIndexSnapshot.notStarted

    public init(
        pairing: Pairing,
        audit: AuditLog? = nil,
        grants: GrantGate,
        ledger: DraftLedger = DraftLedger(),
        pendingProposals: PendingProposalRegistry = PendingProposalRegistry(),
        pendingAsks: PendingAskRegistry = PendingAskRegistry()
    ) {
        self.pairing = pairing
        self.audit = audit
        self.grants = grants
        self.ledger = ledger
        self.pendingProposals = pendingProposals
        self.pendingAsks = pendingAsks
    }

    public func authenticate(_ credential: String?) throws -> PairedAgent {
        try pairing.authenticate(credential: credential)
    }

    public func snapshot() -> LoopbackIndexSnapshot {
        lock.lock()
        defer { lock.unlock() }
        return indexState
    }

    public func readGateway() -> AgentReadAPI? {
        lock.lock()
        defer { lock.unlock() }
        return gateway
    }

    public func readIndexUpdater() -> (any IndexUpdating)? {
        lock.lock()
        defer { lock.unlock() }
        return indexUpdater
    }

    public func readSourceController() -> (any MailSourceControlling)? {
        lock.lock()
        defer { lock.unlock() }
        return sourceController
    }

    public func readAppleMailOpener() -> (any AppleMailOpening)? {
        lock.lock()
        defer { lock.unlock() }
        return appleMailOpener
    }

    public func readAgentMayOpenInMail() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return agentMayOpenInMail
    }

    public func readAgentMayProposeSend() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return agentMayProposeSend
    }

    /// Atomically replace the local attachment policy. Empty sets deny access.
    public func setAttachmentPermissions(agentIDs: Set<String>, allowedRoots: [String]) {
        lock.lock()
        attachmentAgentIDs = agentIDs
        attachmentAllowedRoots = allowedRoots
        lock.unlock()
    }

    /// Returns permitted roots only for a locally paired, explicitly opted-in agent.
    public func attachmentRoots(for agent: PairedAgent) -> [String]? {
        lock.lock()
        defer { lock.unlock() }
        guard agent.trustClass == .machineLocal,
              attachmentAgentIDs.contains(agent.id),
              attachmentAllowedRoots.count == 1 else { return nil }
        return attachmentAllowedRoots
    }

    /// A staged proposal must still belong to the currently approved folder at handoff.
    public func permitsAttachmentPaths(_ paths: [String], for agent: PairedAgent) -> Bool {
        guard let root = attachmentRoots(for: agent)?.first else { return false }
        let rootPath = URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath().path
        return paths.allSatisfy { path in
            let resolved = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path
            return resolved.hasPrefix(rootPath + "/")
        }
    }

    public func readProposeSendContextExperimental() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return proposeSendContextExperimental
    }

    public func readRevealAccountsWithNoPlacements() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return revealAccountsWithNoPlacements
    }

    public func readSecretConstantsEnabled() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return secretConstantsEnabled
    }

    public func readLogAwaitProposeSendSoftWaits() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return logAwaitProposeSendSoftWaits
    }

    public func readSecretConstantsCatalog() -> SecretConstantsCatalog {
        lock.lock()
        defer { lock.unlock() }
        return secretConstantsCatalog
    }

    public func readMailOutgoingSender() -> (any MailOutgoingSending)? {
        lock.lock()
        defer { lock.unlock() }
        return mailOutgoingSender
    }

    public func readSendProposalPrompter() -> (@Sendable (SendProposal) async -> SendProposalDecision)? {
        lock.lock()
        defer { lock.unlock() }
        return sendProposalPrompter
    }

    public func setGateway(_ gateway: AgentReadAPI?, indexUpdater: (any IndexUpdating)?) {
        lock.lock()
        self.gateway = gateway
        self.indexUpdater = indexUpdater
        lock.unlock()
    }

    public func setSourceController(_ sourceController: (any MailSourceControlling)?) {
        lock.lock()
        self.sourceController = sourceController
        lock.unlock()
    }

    public func setAppleMailOpener(_ opener: (any AppleMailOpening)?) {
        lock.lock()
        self.appleMailOpener = opener
        lock.unlock()
    }

    public func setAgentMayOpenInMail(_ allowed: Bool) {
        lock.lock()
        agentMayOpenInMail = allowed
        lock.unlock()
    }

    public func setAgentMayProposeSend(_ allowed: Bool) {
        lock.lock()
        agentMayProposeSend = allowed
        lock.unlock()
    }

    public func setProposeSendContextExperimental(_ enabled: Bool) {
        lock.lock()
        proposeSendContextExperimental = enabled
        lock.unlock()
    }

    public func setRevealAccountsWithNoPlacements(_ reveal: Bool) {
        lock.lock()
        revealAccountsWithNoPlacements = reveal
        lock.unlock()
    }

    public func setSecretConstants(enabled: Bool, catalog: SecretConstantsCatalog) {
        lock.lock()
        secretConstantsEnabled = enabled
        secretConstantsCatalog = catalog
        lock.unlock()
    }

    public func setLogAwaitProposeSendSoftWaits(_ enabled: Bool) {
        lock.lock()
        logAwaitProposeSendSoftWaits = enabled
        lock.unlock()
    }

    public func setMailOutgoingSender(_ sender: (any MailOutgoingSending)?) {
        lock.lock()
        mailOutgoingSender = sender
        lock.unlock()
    }

    public func setSendProposalPrompter(
        _ prompter: (@Sendable (SendProposal) async -> SendProposalDecision)?
    ) {
        lock.lock()
        sendProposalPrompter = prompter
        lock.unlock()
    }

    /// Shared human-wait hard deadline for propose_send and Conditional Ask.
    public func setProposeSendHardTimeoutSeconds(_ seconds: TimeInterval) {
        pendingProposals.setHardTimeoutSeconds(seconds)
        pendingAsks.setHardTimeoutSeconds(seconds)
    }

    public func readProposeSendHardTimeoutSeconds() -> TimeInterval {
        pendingProposals.readHardTimeoutSeconds()
    }

    public func setIndexState(_ state: LoopbackIndexSnapshot) {
        lock.lock()
        indexState = state
        lock.unlock()
    }
}
