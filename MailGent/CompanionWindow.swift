import AppKit
import MailStore
import SwiftUI

/// Menu-bar (`LSUIElement`) apps stay `.accessory`. SwiftUI `Window` / `Settings` /
/// `openWindow` / `SettingsLink` then fail after the first close. Own the windows in
/// AppKit: hide on close, flip to `.regular` on the click that shows them.
///
/// MenuBarExtra `.window` dismiss also calls `NSApp.hide()` / `close()` / `orderOut`
/// on the new key window ~0.3–1.5s later. Delaying present is not enough — block
/// those hides, ignore synthetic `close()`, and only `orderOut` on traffic-light / ⌘W.
@MainActor
final class DetachedWindowHost: NSObject, NSWindowDelegate {
    static let shared = DetachedWindowHost()

    private var companion: NSWindow?
    private var access: NSWindow?
    private var grantDesk: NSWindow?
    private var accessLog: NSWindow?
    private var secretConstants: NSWindow?
    private var settings: NSWindow?
    private var about: NSWindow?
    private var changelog: NSWindow?
    /// One Ask dialog per request id. Concurrent prompts stay independent.
    private final class AskRecord {
        let window: NSWindow
        let context: ConditionalAccessPromptContext
        var continuation: CheckedContinuation<ConditionalAccessPromptFinish, Never>?
        var finished = false
        var pokeToken = 0
        let presentedAt = Date()
        let expiry: ConditionalAskExpiryModel

        init(
            window: NSWindow,
            context: ConditionalAccessPromptContext,
            continuation: CheckedContinuation<ConditionalAccessPromptFinish, Never>,
            expiry: ConditionalAskExpiryModel
        ) {
            self.window = window
            self.context = context
            self.continuation = continuation
            self.expiry = expiry
        }
    }

    /// One propose-send confirm dialog per proposal id (not on the Ask queue).
    private final class SendProposalRecord {
        let window: NSWindow
        let model: SendProposalConfirmModel
        var editModel: SendProposalEditModel?
        var continuation: CheckedContinuation<SendProposalDecision, Never>?
        /// Continuation resumed (agent may see outcome); window may still be open for Done.
        var decisionReported = false
        let presentedAt = Date()
        var handoffTask: Task<Void, Never>?

        init(
            window: NSWindow,
            model: SendProposalConfirmModel,
            continuation: CheckedContinuation<SendProposalDecision, Never>
        ) {
            self.window = window
            self.model = model
            self.continuation = continuation
        }
    }

    func replaceSendProposalDraft(
        id: String,
        proposal: SendProposal,
        roundTrips: Int,
        resolved: ProposeSendResolvedContext?,
        results: [ProposalInstructionResult]
    ) {
        guard let record = sendProposals[id], let edit = record.editModel else { return }
        edit.applyAgentDraft(
            proposal,
            roundTrips: roundTrips,
            resolved: resolved,
            results: results
        )
        record.window.title = edit.windowTitle
    }

    /// Runs the selected Apple Mail handoff while the confirm stays open.
    typealias SendProposalHandoff = @MainActor @Sendable (SendProposal, MailOutgoingMode, ProposalAgentPayload?) async -> String?

    private var asks: [String: AskRecord] = [:]
    private var sendProposals: [String: SendProposalRecord] = [:]
    /// True while the status dropdown is on screen. Ask windows must not become key then.
    private var statusMenuIsOpen = false
    #if DEBUG
    /// Layout sandbox — never touches the real Ask queue / MCP continuation.
    private var askLayoutSandbox: NSWindow?
    #endif
    /// Bumps when a new menu action schedules a present; stale delayed work bails.
    private var presentationToken = 0
    /// Bumps when the status menu opens again; a stale close must not steal key.
    private var menuOpenGeneration = 0
    /// Only `windowShouldClose` (user close) may order out hosted windows.
    private var allowingOrderOut = false
    private var presentedAt: Date?
    private var hideRecoveries = 0
    private var hideObserver: NSObjectProtocol?
    /// Windows the user asked to keep; extra dismiss must not resurrect closed ones.
    private var intendedVisible: Set<ObjectIdentifier> = []

    /// AppKit may call `orderOut` off the isolated host; HostedWindow reads this on main.
    var shouldBlockOrderOut: Bool { !allowingOrderOut }

    /// MenuBarExtra dismiss calls `NSApp.hide()` after the click; swallow that while we own windows.
    var shouldSuppressAppHide: Bool { isRecentPresent || !intendedVisible.isEmpty }

    override init() {
        super.init()
        hideObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didHideNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.recoverFromHideIfNeeded()
            }
        }
    }

    func showCompanion(session: CompanionSession) {
        beginPresentation()
        scheduleAfterMenuDismissal {
            self.presentCompanion(session: session)
        }
    }

    func showAccess(session: MailAccessSession) {
        beginPresentation()
        scheduleAfterMenuDismissal {
            self.presentAccess(session: session)
        }
    }

    func showGrantDesk(session: CompanionSession) {
        beginPresentation()
        scheduleAfterMenuDismissal {
            self.presentGrantDesk(session: session)
        }
    }

    func showAccessLog(session: CompanionSession, selectedID: String? = nil) {
        beginPresentation()
        scheduleAfterMenuDismissal {
            self.presentAccessLog(session: session, selectedID: selectedID)
        }
    }

    func showSecretConstants(session: CompanionSession) {
        beginPresentation()
        scheduleAfterMenuDismissal {
            self.presentSecretConstants(session: session)
        }
    }

    func showSettings(session: CompanionSession) {
        beginPresentation()
        scheduleAfterMenuDismissal {
            self.presentSettings(session: session)
        }
    }

    func showAbout() {
        beginPresentation()
        scheduleAfterMenuDismissal {
            self.presentAbout()
        }
    }

    func showChangelog() {
        beginPresentation()
        scheduleAfterMenuDismissal {
            self.presentChangelog()
        }
    }

    /// Status menu opened: raise every pending Ask without taking key from the dropdown.
    func noteStatusMenuOpened() {
        statusMenuIsOpen = true
        menuOpenGeneration += 1
        let generation = menuOpenGeneration
        DispatchQueue.main.async { [weak self] in
            guard let self, generation == self.menuOpenGeneration else { return }
            self.surfacePendingAsks(makeKey: false)
        }
    }

    /// Status menu closed without starting another window: keep the selected Ask in front.
    func noteStatusMenuClosed() {
        let generation = menuOpenGeneration
        let token = presentationToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, generation == self.menuOpenGeneration else { return }
            guard token == self.presentationToken else { return }
            self.statusMenuIsOpen = false
            self.surfacePendingAsks(makeKey: true)
        }
    }

    /// Row click: select and raise that Ask or propose-send confirm. No Allow / Block.
    func raisePendingAsk(id: String) {
        _ = AskQueueIndicator.shared.select(id: id)
        guard AskQueueIndicator.shared.pending.selectedID == id else { return }
        if asks[id] != nil {
            orderAsk(id: id, makeKey: !statusMenuIsOpen)
        } else if let record = sendProposals[id] {
            bringForward(record.window)
        }
    }

    /// Menu Block / Allow — same once-only path as the dialog buttons (Remember follows Settings).
    func decidePendingAsk(id: String, decision: ConditionalAccessDecision) {
        let finish: ConditionalAccessPromptFinish = decision == .allow ? .allow : .block
        finishAsk(id: id, finish: finish)
    }

    /// Menu Close on an expired row — same as the window Close button (no decision reported).
    func closeExpiredAsk(id: String) {
        guard asks[id] != nil else {
            _ = AskQueueIndicator.shared.remove(id: id)
            return
        }
        finishAsk(id: id, finish: .dismissed)
    }

    /// Snapshot bulk Close — expired Asks only. Later registrations are left alone.
    func closeExpiredAsks(ids: [String]) {
        for id in ids {
            closeExpiredAsk(id: id)
        }
    }

    /// Snapshot bulk Allow / Block — live Asks only. Later registrations are left alone.
    func decidePendingAsks(ids: [String], decision: ConditionalAccessDecision) {
        for id in ids {
            decidePendingAsk(id: id, decision: decision)
        }
    }

    /// Evict oldest expired Asks until under the cap. Nil when a slot is free.
    /// Returns queue-full finish when all 50 remaining rows are live.
    private func queueFullIfNeeded() -> (retryAfterSeconds: Int, oldestExpiresAt: Date)? {
        let pending = AskQueueIndicator.shared.pending
        guard let evictionIDs = pending.evictionIDsToAdmit() else {
            return pending.queueFullRetry(
                fallbackSeconds: TimeInterval(MailGentPreferences.proposeSendHardTimeoutSeconds)
            )
        }
        for id in evictionIDs {
            closeExpiredAsk(id: id)
        }
        return nil
    }

    /// True when an Ask dialog for this registry askId is already on screen.
    func hasOpenAsk(id: String) -> Bool {
        asks[id] != nil
    }

    /// Hard-timeout path: close Ask without Block / Remember. Registry already marked `expired`.
    /// Resumes the UI waiter with `.dismissed` (non-cache); resolve is a no-op when already terminal.
    func expireConditionalAsk(id: String) {
        guard let record = asks[id] else { return }
        if record.finished || record.expiry.isExpired {
            MailGentLog.trace("ask expire ignored (already decided) id=\(id)")
            return
        }
        MailGentLog.trace("ask expired id=\(id)")
        // Window stays up with the expired banner until Close (or ⌘W) dismisses it.
        // The menu row stays listed as Expired until then.
        record.expiry.markExpired()
        record.pokeToken += 1
        AskQueueIndicator.shared.markExpired(id: id)
        let continuation = record.continuation
        record.continuation = nil
        continuation?.resume(returning: .dismissed)
    }

    /// After an armed rule commit, recheck other open Asks for the same agent when the rule can change them.
    func rematchPendingAsks(
        excluding id: String,
        agentID: String,
        rule: GrantRule,
        enablements: [RuleEnablement]
    ) {
        let targets = asks.compactMap { askID, record -> String? in
            guard askID != id else { return nil }
            guard record.context.agentID == agentID else { return nil }
            guard AskRuleRematch.shouldRecheck(
                rule: rule,
                enablements: enablements,
                context: record.context
            ) else { return nil }
            return askID
        }
        for askID in targets {
            finishAsk(id: askID, finish: .recheck)
        }
    }

    /// Raise every pending Ask / propose-send. The selected window is ordered last. `makeKey` only when the menu is closed.
    private func surfacePendingAsks(makeKey: Bool) {
        let pending = AskQueueIndicator.shared.pending
        guard pending.count > 0 else { return }
        for summary in pending.summaries {
            if asks[summary.id] != nil {
                orderAsk(id: summary.id, makeKey: false)
            } else if let record = sendProposals[summary.id] {
                bringForward(record.window)
            }
        }
        if let selected = pending.selectedID {
            if asks[selected] != nil {
                orderAsk(id: selected, makeKey: makeKey)
            } else if let record = sendProposals[selected] {
                bringForward(record.window)
            }
        }
    }

    private func orderAsk(id: String, makeKey: Bool) {
        guard let record = asks[id], wantsVisible(record.window) else { return }
        if record.window.isMiniaturized {
            record.window.deminiaturize(nil)
        }
        record.window.orderFrontRegardless()
        guard makeKey, !statusMenuIsOpen else { return }
        claimActivation()
        record.window.makeKeyAndOrderFront(nil)
    }

    /// Flip off `.accessory` on the click itself so MenuBarExtra dismiss does not hide the app.
    func claimActivation() {
        presentedAt = Date()
        NSApp.setActivationPolicy(.regular)
        NSApp.unhide(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Present one conditional Ask dialog until Allow / Block / rematch recheck / traffic-light close.
    /// Each request gets its own `HostedWindow`. MenuBarExtra `hide` / `orderOut` cannot flash-dismiss it.
    func runConditionalAsk(
        request: ConditionalAccessPromptRequest,
        accountLabel: String,
        ruleSupport: ConditionalAccessAskRuleSupport? = nil,
        expiresAt: Date
    ) async -> ConditionalAccessPromptFinish {
        await presentConditionalAsk(
            request: request,
            accountLabel: accountLabel,
            ruleSupport: ruleSupport,
            expiresAt: expiresAt
        )
    }

    /// Present propose-send confirm until Open in Mail / Cancel / traffic-light close,
    /// or Send handoff finishes and the human presses Done.
    ///
    /// Shell: `edit != nil` → extended `SendProposalEditDialog` (even when
    /// `resolvedContext` is nil). `edit == nil` → simple `SendProposalPromptDialog`.
    /// Callers must not pass `edit == nil` while edit Experimental is on.
    func runSendProposalConfirm(
        proposal: SendProposal,
        expiresAt: Date,
        resolvedContext: ProposeSendResolvedContext? = nil,
        onOpenContextOriginal: @escaping (ContextThreadOriginal) -> Void = { _ in },
        handoff: SendProposalHandoff? = nil,
        edit: SendProposalEditLaunch? = nil,
        onInterim: ((SendProposalDecision, ProposalAgentPayload) -> Void)? = nil
    ) async -> SendProposalDecision {
        if let full = queueFullIfNeeded() {
            return .queueFull(
                retryAfterSeconds: full.retryAfterSeconds,
                oldestExpiresAt: full.oldestExpiresAt
            )
        }
        return await withCheckedContinuation { continuation in
            let model = SendProposalConfirmModel(proposal: proposal)
            let editModel: SendProposalEditModel?
            let root: AnyView
            if let edit {
                let experimental = SendProposalEditModel(
                    proposal: proposal,
                    constants: edit.constants,
                    agentID: edit.agentID
                )
                experimental.resolved = resolvedContext
                experimental.revisionRoundTrips = edit.roundTrips
                editModel = experimental
                root = AnyView(
                    SendProposalEditDialog(
                        model: experimental,
                        attachmentReview: experimental.attachmentReview,
                        shortcut: edit.shortcut,
                        notePresets: edit.notePresets,
                        onSend: { [weak self] delivered, payload in
                            self?.beginSendHandoff(id: delivered.id, proposal: delivered, mode: .send, handoff: handoff, payload: payload)
                        },
                        onOpenInMail: { [weak self] delivered in
                            self?.beginSendHandoff(id: delivered.id, proposal: delivered, mode: .visibleCompose, handoff: handoff)
                        },
                        onCancel: { [weak self] in
                            self?.finishSendProposal(id: proposal.id, decision: .cancel)
                        },
                        onDone: { [weak self] in
                            self?.dismissSendProposalWindow(id: proposal.id)
                        },
                        onInterim: { decision, payload in
                            onInterim?(decision, payload)
                        },
                        onOpenContextOriginal: onOpenContextOriginal
                    )
                )
            } else {
                editModel = nil
                root = AnyView(
                    SendProposalPromptDialog(
                        model: model,
                        attachmentReview: model.attachmentReview,
                        proposal: proposal,
                        resolvedContext: resolvedContext,
                        onSend: { [weak self] in
                            let delivered = model.deliveredProposal(proposal)
                            self?.beginSendHandoff(id: proposal.id, proposal: delivered, mode: .send, handoff: handoff)
                        },
                        onOpenInMail: { [weak self] in
                            let delivered = model.deliveredProposal(proposal)
                            self?.beginSendHandoff(id: proposal.id, proposal: delivered, mode: .visibleCompose, handoff: handoff)
                        },
                        onCancel: { [weak self] in
                            self?.finishSendProposal(id: proposal.id, decision: .cancel)
                        },
                        onDone: { [weak self] in
                            self?.dismissSendProposalWindow(id: proposal.id)
                        },
                        onOpenContextOriginal: onOpenContextOriginal
                    )
                )
            }
            let withContext = resolvedContext != nil
            let size = withContext
                ? SendProposalPromptDialog.contextWindowSize
                : SendProposalPromptDialog.windowSize
            let minSize = withContext
                ? SendProposalPromptDialog.contextWindowMinSize
                : SendProposalPromptDialog.windowMinSize
            if !statusMenuIsOpen {
                beginPresentation()
            }
            let window = makeWindow(
                title: editModel?.windowTitle ?? model.windowTitle,
                size: size,
                minSize: minSize,
                root: root
            )
            window.styleMask.remove(.miniaturizable)
            window.maxSize = NSSize(width: withContext ? 1100 : 900, height: 900)
            attachHardWaitExpiryTitlebar(expiresAt: expiresAt, to: window)
            cascade(window, index: sendProposals.count)
            let record = SendProposalRecord(
                window: window,
                model: model,
                continuation: continuation
            )
            record.editModel = editModel
            sendProposals[proposal.id] = record
            AskQueueIndicator.shared.register(
                id: proposal.id,
                agent: proposal.agentName,
                subject: proposal.subject,
                kind: .proposeSend,
                expiresAt: expiresAt
            )
            // Same raise path as Companion / Settings / Ask: orderFrontRegardless + delayed
            // re-pokes so Cursor (or another front app) does not leave the confirm buried.
            bringForward(window)
        }
    }

    /// Trailing titlebar countdown for Settings → Human wait limit (Ask + propose_send).
    private func attachHardWaitExpiryTitlebar(expiresAt: Date, to window: NSWindow) {
        let hosting = NSHostingView(rootView: ProposeSendExpiryTitlebarLabel(expiresAt: expiresAt))
        hosting.frame.size = hosting.fittingSize
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .trailing
        accessory.view = hosting
        window.addTitlebarAccessoryViewController(accessory)
    }

    private func presentConditionalAsk(
        request: ConditionalAccessPromptRequest,
        accountLabel: String,
        ruleSupport: ConditionalAccessAskRuleSupport?,
        expiresAt: Date
    ) async -> ConditionalAccessPromptFinish {
        if let full = queueFullIfNeeded() {
            return .queueFull(
                retryAfterSeconds: full.retryAfterSeconds,
                oldestExpiresAt: full.oldestExpiresAt
            )
        }
        return await withCheckedContinuation { continuation in
            AskQueueIndicator.shared.register(
                id: request.id,
                agent: request.agentName,
                subject: request.context.envelope.subject,
                expiresAt: expiresAt
            )
            let index = max(0, AskQueueIndicator.shared.pending.count - 1)
            let expiry = ConditionalAskExpiryModel(deadline: expiresAt)
            let dialog = ConditionalAccessPromptDialog(
                request: request,
                accountLabel: accountLabel,
                onAllow: { [weak self] remember in
                    self?.finishAsk(id: request.id, finish: .allow(remember: remember))
                },
                onBlock: { [weak self] remember in
                    self?.finishAsk(id: request.id, finish: .block(remember: remember))
                },
                ruleSupport: ruleSupport,
                showOpenInMail: request.context.mailURL != nil,
                onOpenInMail: {
                    if let mailURL = request.context.mailURL {
                        NSWorkspace.shared.open(mailURL)
                    }
                },
                onPreviewVisibilityChange: { [weak self] visible in
                    self?.resizeAskWindow(id: request.id, previewVisible: visible)
                },
                onPreferredHeightChange: { [weak self] height in
                    self?.fitAskWindowHeight(id: request.id, preferredHeight: height)
                },
                expiry: expiry,
                onClose: { [weak self] in
                    self?.finishAsk(id: request.id, finish: .dismissed)
                }
            )

            let size = ConditionalAskLayout.contentSize(previewVisible: true)
            if !statusMenuIsOpen {
                beginPresentation()
            }
            let window = makeWindow(
                title: "Email access request",
                size: size,
                minSize: ConditionalAskLayout.minContentSize(previewVisible: true),
                root: dialog
            )
            window.styleMask.remove(.miniaturizable)
            window.maxSize = NSSize(width: 2400, height: 1600)
            attachHardWaitExpiryTitlebar(expiresAt: expiresAt, to: window)
            cascade(window, index: index)
            asks[request.id] = AskRecord(
                window: window,
                context: request.context,
                continuation: continuation,
                expiry: expiry
            )
            bringAskForward(id: request.id)
        }
    }

    private func cascade(_ window: NSWindow, index: Int) {
        window.center()
        guard index > 0 else { return }
        var frame = window.frame
        frame.origin.x += CGFloat(index) * 28
        frame.origin.y -= CGFloat(index) * 28
        window.setFrame(frame, display: false)
    }

    private func bringAskForward(id: String) {
        guard let record = asks[id] else { return }
        intendedVisible.insert(ObjectIdentifier(record.window))
        record.pokeToken += 1
        let token = record.pokeToken
        let poke = { [weak self] in
            guard let self, let record = self.asks[id], record.pokeToken == token else { return }
            guard self.wantsVisible(record.window) else { return }
            if record.window.isMiniaturized {
                record.window.deminiaturize(nil)
            }
            record.window.orderFrontRegardless()
            guard !self.statusMenuIsOpen else { return }
            guard AskQueueIndicator.shared.pending.selectedID == id else { return }
            self.claimActivation()
            record.window.makeKeyAndOrderFront(nil)
        }
        poke()
        DispatchQueue.main.async { poke() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { poke() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { poke() }
    }

    #if DEBUG
    /// Temp layout sandbox — sample Ask UI without blocking MCP / the real Ask queue.
    /// Rule save stays in memory so the editor can be exercised without writing rules.json.
    func showAskLayoutSandbox(longBody: Bool = false) {
        let request = AskLayoutSandboxSamples.request(longBody: longBody)
        let dialog = ConditionalAccessPromptDialog(
            request: request,
            accountLabel: "iCloud",
            onAllow: { [weak self] _ in self?.dismissAskLayoutSandbox() },
            onBlock: { [weak self] _ in self?.dismissAskLayoutSandbox() },
            ruleSupport: AskSandboxRuleBox.support(for: request.context),
            showOpenInMail: true,
            onOpenInMail: {},
            onPreviewVisibilityChange: { [weak self] visible in
                self?.resizeAskLayoutSandbox(previewVisible: visible)
            },
            onPreferredHeightChange: { [weak self] height in
                self?.fitAskLayoutSandboxHeight(height)
            }
        )
        let size = ConditionalAskLayout.contentSize(previewVisible: true)
        let sandboxExpiresAt = Date().addingTimeInterval(
            TimeInterval(MailGentPreferences.proposeSendHardTimeoutSeconds)
        )
        beginPresentation()
        if let askLayoutSandbox {
            askLayoutSandbox.styleMask.insert(.resizable)
            askLayoutSandbox.styleMask.remove(.miniaturizable)
            askLayoutSandbox.minSize = ConditionalAskLayout.minContentSize(previewVisible: true)
            askLayoutSandbox.maxSize = NSSize(width: 2400, height: 1600)
            askLayoutSandbox.title = "Email access request"
            install(dialog, in: askLayoutSandbox, contentSize: size)
            askLayoutSandbox.setContentSize(size)
            hideHardWaitExpiryTitlebar(on: askLayoutSandbox)
            attachHardWaitExpiryTitlebar(expiresAt: sandboxExpiresAt, to: askLayoutSandbox)
        } else {
            askLayoutSandbox = makeWindow(
                title: "Email access request",
                size: size,
                minSize: ConditionalAskLayout.minContentSize(previewVisible: true),
                root: dialog
            )
            askLayoutSandbox?.styleMask.remove(.miniaturizable)
            if let askLayoutSandbox {
                attachHardWaitExpiryTitlebar(expiresAt: sandboxExpiresAt, to: askLayoutSandbox)
            }
        }
        bringForward(askLayoutSandbox)
    }

    private final class AskSandboxRuleBox: @unchecked Sendable {
        static let shared = AskSandboxRuleBox()
        private let lock = NSLock()
        private var rules: [GrantRule] = []

        func allRules() -> [GrantRule] {
            lock.lock()
            defer { lock.unlock() }
            return rules
        }

        func save(_ rule: GrantRule) {
            lock.lock()
            if let index = rules.firstIndex(where: { $0.id == rule.id }) {
                rules[index] = rule
            } else {
                rules.append(rule)
            }
            lock.unlock()
            MailGentLog.trace("ask sandbox rule \(rule.nick) id=\(rule.id) matchers=\(rule.fromRules.count + rule.subjectRules.count)")
        }

        static func support(for context: ConditionalAccessPromptContext) -> ConditionalAccessAskRuleSupport {
            let box = shared
            return ConditionalAccessAskRuleSupport(
                allRules: { box.allRules() },
                nextNick: {
                    let used = Set(box.allRules().map(\.nick))
                    return (65...90).compactMap { UnicodeScalar($0).map(String.init) }.first { !used.contains($0) } ?? "Z"
                },
                messageProbe: context.matcherProbeMessage(),
                onSave: { rule, _ in box.save(rule) }
            )
        }
    }

    private func dismissAskLayoutSandbox() {
        guard let askLayoutSandbox else { return }
        intendedVisible.remove(ObjectIdentifier(askLayoutSandbox))
        allowingOrderOut = true
        askLayoutSandbox.orderOut(nil)
        allowingOrderOut = false
    }

    private func resizeAskLayoutSandbox(previewVisible: Bool) {
        guard let askLayoutSandbox else { return }
        resizeAskWindow(askLayoutSandbox, previewVisible: previewVisible)
    }

    private func fitAskLayoutSandboxHeight(_ preferredHeight: CGFloat) {
        guard let askLayoutSandbox else { return }
        fitAskWindow(askLayoutSandbox, preferredHeight: preferredHeight)
    }
    #endif

    private func resizeAskWindow(id: String, previewVisible: Bool) {
        guard let window = asks[id]?.window else { return }
        resizeAskWindow(window, previewVisible: previewVisible)
    }

    private func resizeAskWindow(_ window: NSWindow, previewVisible: Bool) {
        let target = ConditionalAskLayout.contentSize(previewVisible: previewVisible)
        let minimum = ConditionalAskLayout.minContentSize(previewVisible: previewVisible)
        window.minSize = minimum

        var content = window.contentRect(forFrameRect: window.frame).size
        if previewVisible {
            // Growing: at least the default expanded size.
            content.width = max(content.width, target.width)
            content.height = max(content.height, target.height)
        } else {
            // Shrinking: snap to compact default if still wide from preview.
            content.width = min(content.width, target.width)
            if content.width < minimum.width { content.width = minimum.width }
            content.height = max(content.height, minimum.height)
        }
        applyAskContentSize(content, to: window)
    }

    private func fitAskWindowHeight(id: String, preferredHeight: CGFloat) {
        guard let window = asks[id]?.window else { return }
        fitAskWindow(window, preferredHeight: preferredHeight)
    }

    private func fitAskWindow(_ window: NSWindow, preferredHeight: CGFloat) {
        var content = window.contentRect(forFrameRect: window.frame).size
        let next = ConditionalAskLayout.clampedHeight(preferredHeight)
        // Only grow on first fit / when content needs more room — don't fight user shrinks below.
        if abs(content.height - next) < 2 { return }
        if next > content.height + 1 || content.height <= ConditionalAskLayout.dialogHeight + 1 {
            content.height = next
            applyAskContentSize(content, to: window)
        }
    }

    private func applyAskContentSize(_ content: NSSize, to window: NSWindow) {
        if let hosting = window.contentView {
            hosting.autoresizingMask = [.width, .height]
            hosting.frame.size = content
        }
        window.setContentSize(content)
        // Keep the window on-screen after resizing from the trailing / top edge.
        var frame = window.frame
        if let screen = window.screen ?? NSScreen.main {
            let visible = screen.visibleFrame
            if frame.maxX > visible.maxX {
                frame.origin.x = visible.maxX - frame.width
            }
            if frame.maxY > visible.maxY {
                frame.origin.y = visible.maxY - frame.height
            }
            if frame.minX < visible.minX {
                frame.origin.x = visible.minX
            }
            if frame.minY < visible.minY {
                frame.origin.y = visible.minY
            }
            window.setFrame(frame, display: true)
        }
    }

    private func finishAsk(id: String, finish: ConditionalAccessPromptFinish) {
        guard let record = asks[id] else { return }
        if record.finished {
            MailGentLog.trace("ask finish ignored (already decided) id=\(id)")
            return
        }
        if record.expiry.isExpired {
            // Decision was reported at expiry; Close / ⌘W only dismisses the window and menu row.
            record.finished = true
            asks[id] = nil
            _ = AskQueueIndicator.shared.remove(id: id)
            dismissAskWindow(record.window)
            return
        }
        let removed: Bool
        switch finish.outcome {
        case .allow:
            removed = AskQueueIndicator.shared.resolve(id: id, with: .allow) != nil
        case .block:
            removed = AskQueueIndicator.shared.resolve(id: id, with: .block) != nil
        case .recheck, .dismissed, .queueFull:
            removed = AskQueueIndicator.shared.remove(id: id)
        }
        guard removed else { return }
        record.finished = true
        record.pokeToken += 1
        let continuation = record.continuation
        record.continuation = nil
        asks[id] = nil
        dismissAskWindow(record.window)
        continuation?.resume(returning: finish)
    }

    private func beginSendHandoff(
        id: String,
        proposal: SendProposal,
        mode: MailOutgoingMode,
        handoff: SendProposalHandoff?,
        payload: ProposalAgentPayload? = nil
    ) {
        guard let record = sendProposals[id], !record.decisionReported else { return }
        guard record.model.isReview else { return }
        record.handoffTask?.cancel()
        record.model.handoffMode = mode
        record.editModel?.handoffMode = mode
        record.model.phase = .sending
        record.editModel?.phase = .sending
        record.window.title = record.editModel?.windowTitle ?? record.model.windowTitle
        hideHardWaitExpiryTitlebar(on: record.window)
        record.handoffTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            let errorMessage: String?
            if let handoff {
                errorMessage = await handoff(proposal, mode, payload)
            } else {
                errorMessage = "Mail outgoing sender is not bound."
            }
            guard let self, let live = self.sendProposals[id], !live.decisionReported else { return }
            if Task.isCancelled {
                live.model.phase = .failed("Send was cancelled.")
                live.editModel?.phase = .failed("Send was cancelled.")
                live.window.title = live.editModel?.windowTitle ?? live.model.windowTitle
                return
            }
            if let errorMessage {
                live.model.phase = .failed(errorMessage)
                live.editModel?.phase = .failed(errorMessage)
                live.window.title = live.editModel?.windowTitle ?? live.model.windowTitle
                MailGentLog.trace("send proposal handoff failed id=\(id) \(errorMessage)")
                return
            }
            live.model.phase = .handedOff
            live.editModel?.phase = .handedOff
            live.window.title = live.editModel?.windowTitle ?? live.model.windowTitle
            live.handoffTask = nil
            self.reportSendProposalDecision(id: id, decision: mode == .send ? .send : .openInMail)
        }
    }

    /// Resume the prompter continuation once (MCP / audit). Window may stay open.
    private func reportSendProposalDecision(id: String, decision: SendProposalDecision) {
        guard let record = sendProposals[id], !record.decisionReported else { return }
        record.decisionReported = true
        let continuation = record.continuation
        record.continuation = nil
        _ = AskQueueIndicator.shared.remove(id: id)
        continuation?.resume(returning: decision)
    }

    private func dismissSendProposalWindow(id: String) {
        guard let record = sendProposals[id] else { return }
        record.handoffTask?.cancel()
        record.handoffTask = nil
        sendProposals[id] = nil
        if !record.decisionReported {
            _ = AskQueueIndicator.shared.remove(id: id)
            let continuation = record.continuation
            record.continuation = nil
            record.decisionReported = true
            continuation?.resume(returning: .cancel)
        }
        dismissAskWindow(record.window)
    }

    private func finishSendProposal(id: String, decision: SendProposalDecision) {
        guard let record = sendProposals[id] else { return }
        // Closing cannot cancel an Apple Event that may already have reached Mail.
        if case .sending = record.model.phase { return }
        if record.decisionReported {
            // Already handed off successfully — traffic-light / Close only dismisses.
            if decision == .cancel || decision == .send {
                dismissSendProposalWindow(id: id)
            }
            return
        }
        reportSendProposalDecision(id: id, decision: decision)
        dismissSendProposalWindow(id: id)
    }

    /// Hard-timeout path: dismiss confirm without delivering. Resumes cancel so the
    /// fire-and-forget prompter Task can finish; registry already marked `expired`.
    func expireSendProposal(id: String) {
        guard let record = sendProposals[id] else { return }
        if record.decisionReported {
            MailGentLog.trace("send proposal expire ignored (already decided) id=\(id)")
            dismissSendProposalWindow(id: id)
            return
        }
        MailGentLog.trace("send proposal expired id=\(id)")
        record.handoffTask?.cancel()
        record.handoffTask = nil
        reportSendProposalDecision(id: id, decision: .cancel)
        dismissSendProposalWindow(id: id)
    }

    private func hideHardWaitExpiryTitlebar(on window: NSWindow) {
        while !window.titlebarAccessoryViewControllers.isEmpty {
            window.removeTitlebarAccessoryViewController(at: 0)
        }
    }

    /// Hide one Ask window. Other pending requests stay up.
    private func dismissAskWindow(_ window: NSWindow) {
        intendedVisible.remove(ObjectIdentifier(window))
        allowingOrderOut = true
        window.orderOut(nil)
        allowingOrderOut = false
        if intendedVisible.isEmpty {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    private func beginPresentation() {
        hideRecoveries = 0
        claimActivation()
    }

    private var isRecentPresent: Bool {
        guard let presentedAt else { return false }
        // MenuBarExtra teardown can land ~0.3–1.5s after the open click.
        return Date().timeIntervalSince(presentedAt) < 2.0
    }

    private func wantsVisible(_ window: NSWindow) -> Bool {
        intendedVisible.contains(ObjectIdentifier(window))
    }

    private var hostedWindows: [NSWindow] {
        let fixed = [companion, access, grantDesk, accessLog, settings, about, changelog].compactMap { $0 }
        let selected = AskQueueIndicator.shared.pending.selectedID
        let others = asks.filter { $0.key != selected }.values.map(\.window)
        let selectedWindow = selected.flatMap { asks[$0]?.window }
        let sendWindows = sendProposals.values.map(\.window)
        return fixed + others + [selectedWindow].compactMap { $0 } + sendWindows
    }

    /// MenuBarExtra `.window` tears down on the same turn as the click; wait one turn.
    private func scheduleAfterMenuDismissal(_ body: @escaping () -> Void) {
        presentationToken += 1
        let token = presentationToken
        DispatchQueue.main.async { [weak self] in
            guard let self, token == self.presentationToken else { return }
            body()
        }
    }

    private func presentCompanion(session: CompanionSession) {
        let root = CompanionWindow(session: session)
        if let companion {
            install(root, in: companion)
        } else {
            companion = makeWindow(
                title: "MailGent",
                size: NSSize(width: 980, height: 640),
                minSize: NSSize(width: 720, height: 480),
                root: root
            )
        }
        bringForward(companion)
    }

    private func presentAccess(session: MailAccessSession) {
        let root = GrantAccessView(session: session)
        if let access {
            install(root, in: access)
        } else {
            access = makeWindow(
                title: "Grant access",
                size: NSSize(width: 440, height: 400),
                minSize: NSSize(width: 420, height: 300),
                root: root
            )
        }
        bringForward(access)
    }

    private func presentGrantDesk(session: CompanionSession) {
        let size = NSSize(width: 700, height: 640)
        let minSize = NSSize(width: 640, height: 520)
        let root = GrantDeskView(session: session)
        if let grantDesk {
            grantDesk.minSize = minSize
            install(root, in: grantDesk)
        } else {
            grantDesk = makeWindow(
                title: "Grant desk",
                size: size,
                minSize: minSize,
                root: root
            )
        }
        bringForward(grantDesk)
    }

    private func presentAccessLog(session: CompanionSession, selectedID: String?) {
        let size = NSSize(width: 900, height: 560)
        let minSize = NSSize(width: 780, height: 420)
        let root = AccessLogView(session: session, initialSelection: selectedID)
        if let accessLog {
            install(root, in: accessLog)
        } else {
            accessLog = makeWindow(
                title: "Access log",
                size: size,
                minSize: minSize,
                root: root
            )
        }
        bringForward(accessLog)
    }

    private func presentSecretConstants(session: CompanionSession) {
        let size = NSSize(width: 860, height: 520)
        let minSize = NSSize(width: 720, height: 420)
        let root = SecretConstantsCatalogView(session: session)
        if let secretConstants {
            secretConstants.minSize = minSize
            install(root, in: secretConstants)
        } else {
            secretConstants = makeWindow(
                title: "Secret constants",
                size: size,
                minSize: minSize,
                root: root
            )
        }
        bringForward(secretConstants)
    }

    private func presentSettings(session: CompanionSession) {
        let size = NSSize(width: 480, height: 600)
        let minSize = NSSize(width: 440, height: 400)
        let root = MailGentSettingsView(session: session)
        if let settings {
            settings.minSize = minSize
            install(root, in: settings)
        } else {
            settings = makeWindow(
                title: "MailGent Settings",
                size: size,
                minSize: minSize,
                root: root
            )
        }
        bringForward(settings)
    }

    private func presentAbout() {
        let root = MailGentAboutView()
        if let about {
            install(root, in: about)
        } else {
            about = makeWindow(
                title: "About MailGent",
                size: NSSize(width: 400, height: 460),
                minSize: NSSize(width: 400, height: 460),
                root: root
            )
            about?.styleMask.remove(.resizable)
        }
        bringForward(about)
    }

    private func presentChangelog() {
        let size = NSSize(width: 520, height: 560)
        let minSize = NSSize(width: 440, height: 360)
        let root = MailGentChangelogView()
        if let changelog {
            install(root, in: changelog)
        } else {
            changelog = makeWindow(
                title: "MailGent Changelog",
                size: size,
                minSize: minSize,
                root: root
            )
        }
        bringForward(changelog)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        // Opening click is still `currentEvent` while MenuBarExtra tears down —
        // treating that mouseUp as a real close flash-dismisses the new window and
        // thrash-reinstalls hosting views (memory climb). Ignore until present ages.
        // Each Ask ages on its own so a second prompt does not freeze the first close button.
        if let record = asks.first(where: { $0.value.window === sender })?.value {
            if Date().timeIntervalSince(record.presentedAt) < 2 { return false }
        } else if let record = sendProposals.first(where: { $0.value.window === sender })?.value {
            if Date().timeIntervalSince(record.presentedAt) < 2 { return false }
        } else if isRecentPresent {
            return false
        }
        // After that, only traffic-light / ⌘W may order out; synthetic close/orderOut
        // from the status item must keep intended windows up.
        guard isUserInitiatedClose(for: sender) else {
            if wantsVisible(sender) {
                sender.orderFrontRegardless()
                let senderIsAsk = asks.contains { $0.value.window === sender }
                if !(statusMenuIsOpen && senderIsAsk) {
                    sender.makeKeyAndOrderFront(nil)
                }
            }
            return false
        }
        if let id = asks.first(where: { $0.value.window === sender })?.key {
            // Traffic-light / ⌘W → dismissed (not Block); no Remember; agent may re-prompt.
            finishAsk(id: id, finish: .dismissed)
            return false
        }
        if let id = sendProposals.first(where: { $0.value.window === sender })?.key {
            finishSendProposal(id: id, decision: .cancel)
            return false
        }
        #if DEBUG
        if sender === askLayoutSandbox {
            dismissAskLayoutSandbox()
            return false
        }
        #endif
        intendedVisible.remove(ObjectIdentifier(sender))
        allowingOrderOut = true
        sender.orderOut(nil)
        allowingOrderOut = false
        if intendedVisible.isEmpty {
            NSApp.setActivationPolicy(.accessory)
        }
        return false
    }

    /// Traffic-light close or ⌘W. Menu-item mouseUp must not count as a close.
    private func isUserInitiatedClose(for window: NSWindow) -> Bool {
        guard let event = NSApp.currentEvent else { return false }
        switch event.type {
        case .leftMouseDown, .leftMouseUp:
            guard let closeButton = window.standardWindowButton(.closeButton),
                  let closeSuperview = closeButton.superview
            else { return false }
            let pointInTitle = closeSuperview.convert(event.locationInWindow, from: nil)
            return closeButton.frame.insetBy(dx: -6, dy: -6).contains(pointInTitle)
        case .keyDown:
            let key = event.charactersIgnoringModifiers?.lowercased()
            return event.modifierFlags.contains(.command) && key == "w"
        default:
            return false
        }
    }

    private func recoverFromHideIfNeeded() {
        guard !intendedVisible.isEmpty else { return }
        guard hideRecoveries < 8 else { return }
        hideRecoveries += 1
        claimActivation()
        for window in hostedWindows where wantsVisible(window) {
            window.orderFrontRegardless()
            window.makeKeyAndOrderFront(nil)
        }
    }

    private func makeWindow<Content: View>(
        title: String,
        size: NSSize,
        minSize: NSSize,
        root: Content
    ) -> NSWindow {
        let window = HostedWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = title
        window.minSize = minSize
        window.setContentSize(size)
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.canHide = false
        window.animationBehavior = .none
        window.delegate = self
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        install(root, in: window, contentSize: size)
        window.center()
        return window
    }

    private func install<Content: View>(_ root: Content, in window: NSWindow, contentSize: NSSize? = nil) {
        let size = contentSize ?? window.contentRect(forFrameRect: window.frame).size
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = []
        hosting.frame = NSRect(origin: .zero, size: size)
        window.contentView = hosting
    }

    private func bringForward(_ window: NSWindow?) {
        guard let window else { return }
        intendedVisible.insert(ObjectIdentifier(window))
        let token = presentationToken
        let poke = { [weak self] in
            guard let self, token == self.presentationToken else { return }
            // Never resurrect a window the user (or finishAsk) already dismissed.
            guard self.wantsVisible(window) else { return }
            self.claimActivation()
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.orderFrontRegardless()
            window.makeKeyAndOrderFront(nil)
        }
        poke()
        // Extra dismiss / NSApp.hide can still land after the first present.
        DispatchQueue.main.async { poke() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { poke() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { poke() }
    }
}

@objc(MailGentApplication)
final class MailGentApplication: NSApplication {
    override func hide(_ sender: Any?) {
        let suppress = MainActor.assumeIsolated {
            DetachedWindowHost.shared.shouldSuppressAppHide
        }
        if suppress { return }
        super.hide(sender)
    }
}

/// Status-item teardown calls `close` / `orderOut` on whoever became key.
/// Never destroy hosted windows; only the host may `orderOut` on a real user close.
private final class HostedWindow: NSWindow {
    override func close() {
        // `close()` skips `windowShouldClose` — MenuBarExtra uses it and would
        // flash-dismiss the new key window. Route through the delegate instead.
        if let delegate = delegate {
            _ = delegate.windowShouldClose?(self)
            return
        }
        let blocked = MainActor.assumeIsolated {
            DetachedWindowHost.shared.shouldBlockOrderOut
        }
        if blocked { return }
        super.close()
    }

    override func orderOut(_ sender: Any?) {
        let blocked = MainActor.assumeIsolated {
            DetachedWindowHost.shared.shouldBlockOrderOut
        }
        if blocked { return }
        super.orderOut(sender)
    }
}

struct CompanionWindow: View {
    @Bindable var session: CompanionSession

    var body: some View {
        Group {
            switch session.page {
            case .home:
                controlCenter
            case .search:
                CompanionSearchPage(session: session)
            case .read:
                CompanionReadPage(session: session)
            }
        }
        .frame(minWidth: 720, minHeight: 480)
        // Conditional Ask prompts use DetachedWindowHost.runConditionalAsk (HostedWindow)
        // so they appear even when this window is closed (menu-bar app).
    }

    private var controlCenter: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Control center")
                            .font(.title.bold())
                        Text("Access and ingest first. Mail search is a separate step.")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    HStack(spacing: 8) {
                        Button("Grant desk…") {
                            DetachedWindowHost.shared.showGrantDesk(session: session)
                        }
                        Button("Access log…") {
                            DetachedWindowHost.shared.showAccessLog(session: session)
                        }
                    }
                }

                HStack(alignment: .top, spacing: 16) {
                    healthCard
                    ingestCard
                }

                agentCards

                VStack(alignment: .leading, spacing: 10) {
                    Text("Detected on disk")
                        .font(.headline)
                    Text("Accounts and mailboxes in the Mail store. Counts are indexed messages. Tap a mailbox to search it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if session.scanCatalog.isEmpty {
                        Text(session.isIndexing ? "Scanning…" : "No accounts detected")
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(session.scanCatalog) { account in
                            DetectedAccountCard(session: session, account: account)
                        }
                    }
                }

                Button("Search mail") {
                    session.openSearch(placement: nil)
                }
                .buttonStyle(.borderedProminent)
            }
            .padding(24)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var agentCards: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !session.agents.isListening {
                Text(session.agents.listenNote)
                    .font(.caption)
                    .foregroundStyle(Color.orange)
            }
            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 12),
                    GridItem(.flexible(), spacing: 12),
                ],
                spacing: 12
            ) {
                ForEach(AgentPairingPreset.allCases) { preset in
                    AgentPresetCard(session: session, preset: preset)
                }
            }
        }
    }

    private var healthCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Access health")
                .font(.headline)
            Text(session.access.snapshot.headline)
                .foregroundStyle(session.mailAccessGranted ? .green : .orange)
            Text(session.access.snapshot.explanation)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("Companion will not write Apple Mail’s store.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Divider()
            CompanionStatusMetrics(session: session)
            if !session.mailAccessGranted {
                Button("Open grant settings…") {
                    session.access.openFullDiskAccessSettings()
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12).stroke(.separator)
        }
    }

    private var ingestCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Last ingest")
                .font(.headline)
            if session.isIndexing {
                ingestProgressBlock
                if session.indexedCount > 0 {
                    Text("\(session.indexedCount) indexed so far")
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(session.lastIngestAt?.formatted(date: .abbreviated, time: .shortened) ?? "Never")
                Text("\(session.indexedCount) indexed · \(session.source.title)")
                    .foregroundStyle(session.source == .fixture ? Color.purple : Color.secondary)
                    .fontWeight(session.source == .fixture ? .semibold : .regular)
                Text("\(session.scanAccounts) accounts · \(session.scanMailboxes) mailboxes · \(session.scanMessagesLabel) indexed")
                    .foregroundStyle(.secondary)
                Text(ingestSummary)
                    .foregroundStyle(.secondary)
                if session.isUpdating {
                    ingestProgressBlock
                }
            }
            HStack {
                Button("Update", action: session.ingestAgain)
                    .disabled(session.isBusy)
                Button("Reindex now", action: session.reindexNow)
                    .disabled(session.isBusy)
                Button("Next source") {
                    session.cycleSource()
                }
                .disabled(session.isBusy || !session.canCycleSource)
                .help("Switch to \(session.nextSource.title)")
            }
            #if DEBUG
            // SCREENSHOT_DEMO_POLICY — remove with CompanionDemoPolicy.swift
            if session.source == .fixture {
                Divider()
                Text("DEBUG · screenshot policy")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.purple)
                Text("Backs up live grants/rules, then plants 2 fixture accounts + Shared rules A–D. Restore undoes.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button("Load screenshot policy") {
                        session.applyScreenshotDemoPolicy()
                    }
                    .disabled(session.isBusy)
                    Button("Restore real policy") {
                        session.restoreScreenshotDemoPolicy()
                    }
                    .disabled(session.isBusy || !session.hasScreenshotDemoPolicyBackup)
                }
            }
            #endif
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12).stroke(.separator)
        }
    }

    private var ingestSummary: String {
        switch session.ingestPassNote {
        case "Full reindex":
            return "Indexed \(session.indexedCount) from disk"
        case "Loaded from disk":
            return "Opened existing index"
        default:
            return IngestPassCopy.companionSummary(
                newCount: session.lastNewCount,
                removedCount: session.lastRemovedCount
            )
        }
    }

    @ViewBuilder
    private var ingestProgressBlock: some View {
        if let total = session.ingestTotal, total > 0 {
            ProgressView(value: Double(min(session.ingestProcessed, total)), total: Double(total))
            Text(session.ingestCurrentTask.isEmpty ? session.status : session.ingestCurrentTask)
                .foregroundStyle(.secondary)
        } else {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(session.ingestCurrentTask.isEmpty ? session.status : session.ingestCurrentTask)
                    .foregroundStyle(.secondary)
            }
        }
        if session.ingestProcessed > 0 || session.ingestInserted > 0 {
            Text("\(session.ingestInserted) new / \(session.ingestProcessed) scanned")
                .foregroundStyle(.secondary)
        }
    }
}

private struct AgentPresetCard: View {
    let session: CompanionSession
    let preset: AgentPairingPreset

    @State private var confirmRevoke = false
    @State private var copiedHint: String?
    @State private var showSetupInstructions = false

    private var paired: PairedAgentCredential? {
        session.agents.pairedCredential(named: preset.displayName)
    }

    private var isSelected: Bool {
        paired.map { $0.id == session.agents.selectedAgentID } ?? false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                AgentGlyph(name: preset.displayName, size: 30)
                VStack(alignment: .leading, spacing: 2) {
                    Text(preset.displayName)
                        .font(.headline)
                    Text(paired?.trustClass.rawValue ?? "Not paired")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                if paired != nil {
                    MCPMark(size: 26)
                }
            }

            if let paired {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    if session.agents.isListening {
                        Text(session.agents.listenNote)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Spacer(minLength: 0)
                    }
                    let count = session.agents.grantCount(for: paired.id)
                    Text(count == 0
                         ? "Nothing granted"
                         : "\(count) grant(s)")
                        .font(.caption)
                        .foregroundStyle(count == 0 ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.secondary))
                }

                Divider()

                AgentMCPConfigDisclosure(
                    redactedSnippet: session.agents.displayConfigSnippet(for: paired),
                    revealedSnippet: session.agents.configSnippet(for: paired),
                    issuedAt: paired.issuedAt
                )

                HStack(spacing: 8) {
                    Button("Copy Bearer") {
                        copyToPasteboard(session.agents.bearerString(for: paired), hint: "Bearer copied")
                    }
                    Button("Copy MCP config") {
                        copyToPasteboard(session.agents.configSnippet(for: paired), hint: "MCP config copied")
                    }
                    if let copiedHint, copiedHint != "Instructions copied" {
                        Text(copiedHint)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .transition(.opacity)
                    }
                    Spacer(minLength: 0)
                    Button("Revoke credential", role: .destructive) {
                        confirmRevoke = true
                    }
                }

                Divider()
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        showSetupInstructions.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(showSetupInstructions ? "Hide agent setup instructions" : "Show agent setup instructions")
                        Image(systemName: "chevron.right")
                            .rotationEffect(.degrees(showSetupInstructions ? 90 : 0))
                            .imageScale(.small)
                    }
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .accessibilityValue(showSetupInstructions ? "Expanded" : "Collapsed")
                if showSetupInstructions {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Paste these instructions into the agent. Credentials are copied separately.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ScrollView {
                            Text(AgentSetupInstructions.text(
                                agentName: preset.displayName,
                                loopbackURL: session.agents.loopbackURL
                            ))
                            .font(.caption)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                        }
                        .frame(height: 170)
                    }
                    .padding(.top, 6)
                }
                HStack(spacing: 8) {
                    Button("Copy instructions") {
                        copyToPasteboard(
                            AgentSetupInstructions.text(
                                agentName: preset.displayName,
                                loopbackURL: session.agents.loopbackURL
                            ),
                            hint: "Instructions copied"
                        )
                    }
                    if copiedHint == "Instructions copied" {
                        Text("Instructions copied")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Text("Pair to issue a Bearer for this host.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Button("Pair \(preset.displayName)") {
                    _ = session.agents.pairAgent(named: preset.displayName)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .stroke(isSelected ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: isSelected ? 2 : 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .onTapGesture {
            guard let paired else { return }
            session.agents.selectAgent(id: paired.id)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .confirmationDialog(
            "Revoke \(preset.displayName) credential?",
            isPresented: $confirmRevoke,
            titleVisibility: .visible
        ) {
            Button("Revoke credential", role: .destructive) {
                guard let id = paired?.id else { return }
                session.agents.revoke(agentID: id)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Invalidates the Bearer and clears this agent’s grants. Re-pair issues a new credential.")
        }
    }

    private func copyToPasteboard(_ string: String, hint: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
        withAnimation(.easeOut(duration: 0.15)) {
            copiedHint = hint
        }
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.6))
            if copiedHint == hint {
                withAnimation(.easeOut(duration: 0.2)) {
                    copiedHint = nil
                }
            }
        }
    }
}

/// MCP config disclosure for Control Center agent cards; snippet hidden until expanded.
private struct AgentMCPConfigDisclosure: View {
    let redactedSnippet: String
    let revealedSnippet: String
    let issuedAt: Date?

    @State private var showConfig = false
    @State private var showBearer = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        showConfig.toggle()
                        if !showConfig { showBearer = false }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(showConfig ? "Hide MCP config" : "Show MCP config")
                        Image(systemName: "chevron.right")
                            .rotationEffect(.degrees(showConfig ? 90 : 0))
                            .imageScale(.small)
                    }
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)

                Spacer(minLength: 0)

                if showConfig {
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            showBearer.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: showBearer ? "eye.slash" : "eye")
                                .imageScale(.small)
                            Text(showBearer ? "Hide Bearer" : "Show Bearer")
                        }
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                } else if let issuedAt {
                    Text(Self.issuedCaption(issuedAt))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .multilineTextAlignment(.trailing)
                }
            }

            if showConfig {
                Text(showBearer ? revealedSnippet : redactedSnippet)
                    .font(.system(.caption2, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
            }
        }
    }

    /// Short datetime plus calendar age, e.g. `12/10/2026, 17:39 (3 days ago)`.
    private static func issuedCaption(_ issuedAt: Date, now: Date = .now) -> String {
        let clock = issuedAt.formatted(date: .numeric, time: .shortened)
        let days = Calendar.current.dateComponents(
            [.day],
            from: Calendar.current.startOfDay(for: issuedAt),
            to: Calendar.current.startOfDay(for: now)
        ).day ?? 0
        let age: String
        switch days {
        case ...0: age = "today"
        case 1: age = "1 day ago"
        default: age = "\(days) days ago"
        }
        return "Generated \(clock) (\(age))"
    }
}

private struct DetectedAccountCard: View {
    let session: CompanionSession
    let account: DetectedAccount

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(account.displayName ?? CompanionAccounts.label(account.id))
                        .font(.subheadline.weight(.semibold))
                    if let email = account.email, !email.isEmpty, email != account.displayName {
                        Text(email)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    } else if let email = account.email,
                              let brand = MailAccountIdentityResolver.displayName(fromEmail: email),
                              brand != account.displayName
                    {
                        Text(brand)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(account.id)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .textSelection(.enabled)
                }
                Spacer()
                Text(account.hasPendingCounts ? "… indexed" : "\(account.messageCount) indexed")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if account.mailboxes.isEmpty {
                Text("No mailboxes detected")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(account.mailboxes) { mailbox in
                    Button {
                        session.openSearch(
                            placement: Placement(accountID: account.id, id: mailbox.placement)
                        )
                    } label: {
                        HStack {
                            Text(mailbox.placement)
                                .font(.caption)
                                .foregroundStyle(.primary)
                            Spacer()
                            Text(mailbox.messageCount < 0 ? "…" : "\(mailbox.messageCount)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(mailbox.messageCount <= 0 ? .tertiary : .secondary)
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 2)
                        .padding(.leading, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(session.isIndexing || mailbox.messageCount < 0)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10).stroke(.separator)
        }
    }
}

private struct CompanionSearchPage: View {
    @Bindable var session: CompanionSession

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Button {
                    session.openHome()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                        Text("Control center")
                    }
                }
                Text("Search mail")
                    .font(.title2.bold())
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 16)
            HStack {
                TextField("Find across accounts", text: $session.query)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(session.refresh)
                Button("Search", action: session.refresh)
                PlacementMenu(session: session)
            }
            .padding(16)
            Text(session.status)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            Divider()
            if session.items.isEmpty {
                ContentUnavailableView(
                    "No messages",
                    systemImage: "envelope",
                    description: Text(session.status.isEmpty ? "Ingest fixture mail from the control center, then search." : session.status)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(session.items, id: \.rowID) { message in
                            Button {
                                session.openRead(message)
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    HStack {
                                        Text(message.subject.isEmpty ? "(no subject)" : message.subject)
                                            .font(.headline)
                                        if message.isPartial { PartialBadge() }
                                    }
                                    Text(message.from)
                                        .foregroundStyle(.secondary)
                                    SourceChip(session: session, accountID: message.accountID, placement: message.placement)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                            }
                            .buttonStyle(.plain)
                            Divider()
                        }
                    }
                }
            }
        }
        .onChange(of: session.query) { _, _ in
            if session.query.isEmpty { session.refresh() }
        }
    }
}

private struct CompanionReadPage: View {
    @Bindable var session: CompanionSession
    @State private var showRaw = false

    var body: some View {
        Group {
            if let detail = session.detail {
                let ownedScroll = usesOwnedScroll(for: detail)
                VStack(alignment: .leading, spacing: 0) {
                    readHeader(detail: detail)
                        .padding(.horizontal, 24)
                        .padding(.top, 24)
                        .padding(.bottom, 12)

                    Divider()

                    if ownedScroll {
                        MessageBodyView(
                            readBody: detail.body,
                            htmlBody: detail.prettyHTMLBody,
                            rawBody: detail.rawBody,
                            showRaw: showRaw
                        )
                        .id(detail.rowID)
                        .padding(.horizontal, 24)
                        .padding(.top, 12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        readAttachments(detail)
                            .padding(.horizontal, 24)
                            .padding(.top, 8)
                        OpenInMailButton(session: session)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 12)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 12) {
                                MessageBodyView(
                                    readBody: detail.body,
                                    htmlBody: detail.prettyHTMLBody,
                                    rawBody: detail.rawBody,
                                    showRaw: showRaw
                                )
                                .id(detail.rowID)
                                readAttachments(detail)
                                OpenInMailButton(session: session)
                            }
                            .padding(24)
                        }
                    }
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        backButton
                        Text("Message not available")
                            .foregroundStyle(.secondary)
                    }
                    .padding(24)
                }
            }
        }
        .onChange(of: session.detail?.rowID) { _, _ in
            showRaw = false
        }
    }

    private func usesOwnedScroll(for detail: ReadMessage) -> Bool {
        let showingRaw = showRaw
            && !detail.rawBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return showingRaw || detail.prettyHTMLBody != nil
    }

    @ViewBuilder
    private func readAttachments(_ detail: ReadMessage) -> some View {
        MessageAttachmentRow(attachments: detail.attachments) { attachment in
            session.openAttachment(attachment, of: detail)
        }
    }

    private var backButton: some View {
        Button {
            session.page = .search
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chevron.left")
                Text("Search mail")
            }
        }
    }

    @ViewBuilder
    private func readHeader(detail: ReadMessage) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            backButton
            Text(detail.subject.isEmpty ? "(no subject)" : detail.subject)
                .font(.title2.bold())
            AddressLine(label: "From", raw: detail.from)
            AddressLine(label: "To", raw: detail.to) {
                Text(detail.placement)
                    .foregroundStyle(.secondary)
                if detail.isPartial { PartialBadge() }
            }
            if !detail.cc.isEmpty {
                AddressLine(label: "Cc", raw: detail.cc)
            }
            HStack(alignment: .center) {
                Text(AccessLogFormat.compactMailDate(detail.date) ?? detail.date)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if !detail.rawBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    BodyFormatPicker(showRaw: $showRaw)
                }
            }
        }
    }
}

struct SendProposalEditLaunch {
    var constants: [SecretConstant]
    var agentID: String
    var shortcut: ProposalReferShortcut
    var notePresets: [String]
    var roundTrips: Int
}
