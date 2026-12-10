import AppKit
import MailStore
import SwiftUI

struct MailGentSettingsView: View {
    @Bindable var session: CompanionSession
    @AppStorage(MailGentPreferences.agentMayChangeSourceKey) private var agentMayChangeSource = false
    @AppStorage(MailGentPreferences.agentMayOpenInMailKey) private var agentMayOpenInMail = false
    @AppStorage(MailGentPreferences.agentMayProposeSendKey) private var agentMayProposeSend = false
    @AppStorage(MailGentPreferences.proposeSendHardTimeoutSecondsKey) private var proposeSendHardTimeoutSeconds =
        MailGentPreferences.defaultProposeSendHardTimeoutSeconds
    @AppStorage(MailGentPreferences.revealAccountsWithNoPlacementsKey) private var revealAccountsWithNoPlacements = false
    @AppStorage(MailGentPreferences.allowConditionalAccessPromptsKey) private var allowConditionalAccessPrompts = false
    @AppStorage(MailGentPreferences.askDecisionCacheEnabledKey) private var askDecisionCacheEnabled = false
    @AppStorage(MailGentPreferences.askDecisionCacheTTLSecondsKey) private var askDecisionCacheTTLSeconds =
        MailGentPreferences.defaultAskDecisionCacheTTLSeconds
    @AppStorage(MailGentPreferences.askDecisionCacheShareScopeKey) private var askDecisionCacheShareScopeRaw =
        AskDecisionCacheShareScope.perAgent.rawValue
    @AppStorage(MailGentPreferences.loopbackPortKey) private var loopbackPort =
        Int(MailGentPreferences.defaultLoopbackPort)
    @AppStorage(MailGentPreferences.auditMaxAgeSecondsKey) private var auditMaxAgeSeconds = 0
    @AppStorage(MailGentPreferences.auditMaxCountKey) private var auditMaxCount = 0
    @AppStorage(MailGentPreferences.auditMaxBytesKey) private var auditMaxBytes = 0
    @AppStorage(MailGentPreferences.proposeSendContextExperimentalKey) private var proposeSendContextExperimental = false
    @AppStorage(MailGentPreferences.proposeSendEditExperimentalKey) private var proposeSendEditExperimental = false
    @AppStorage(MailGentPreferences.secretConstantsEnabledKey) private var secretConstantsEnabled = false
    @AppStorage(MailGentPreferences.logAwaitProposeSendSoftWaitsKey) private var logAwaitProposeSendSoftWaits = false
    @AppStorage(MailGentPreferences.fetchMailWhenStaleKey) private var fetchMailWhenStale = false
    @AppStorage(MailGentPreferences.openMailIfNotRunningKey) private var openMailIfNotRunning = false
    @State private var confirmClearAll = false
    @State private var confirmClear24h = false
    @State private var vaultRootPath: String = PersonalVaultBookmark.displayPath() ?? ""
    @State private var notePresets: [String] = MailGentPreferences.proposeSendNotePresets
    @State private var referShortcut: ProposalReferShortcut = MailGentPreferences.proposeSendReferShortcut
    @State private var recordingReferShortcut = false
    @State private var attachmentFolders: [AttachmentAccessPreferences.Folder] = []
    @State private var attachmentAllowedAgentIDs = Set<String>()
    @State private var attachmentError: String?
    @State private var attachmentFoldersUnreadable = false

    var body: some View {
        TabView {
            generalTab
                .tabItem { Label("General", systemImage: "gearshape") }
            GrantAccessView(session: session.access)
                .tabItem { Label("Access", systemImage: "lock.shield") }
        }
        .frame(width: 480, height: 640)
        .onChange(of: agentMayOpenInMail) { _, _ in
            session.agents.applyAgentMayOpenInMail()
        }
        .onChange(of: agentMayProposeSend) { _, _ in
            session.agents.applyAgentMayProposeSend()
        }
        .onChange(of: proposeSendContextExperimental) { _, _ in
            session.agents.applyProposeSendContextExperimental()
        }
        .onChange(of: revealAccountsWithNoPlacements) { _, _ in
            session.agents.applyRevealAccountsWithNoPlacements()
        }
        .onChange(of: allowConditionalAccessPrompts) { _, _ in
            session.agents.applyConditionalAccessPreference()
        }
        .onChange(of: askDecisionCacheEnabled) { _, _ in
            session.agents.applyAskDecisionCachePreference()
        }
        .onChange(of: askDecisionCacheTTLSeconds) { _, _ in
            session.agents.applyAskDecisionCachePreference()
        }
        .onChange(of: askDecisionCacheShareScopeRaw) { _, _ in
            session.agents.applyAskDecisionCachePreference()
        }
        .onChange(of: loopbackPort) { _, newValue in
            let normalized = Int(MailGentPreferences.normalizedLoopbackPort(newValue))
            if normalized != newValue {
                loopbackPort = normalized
                return
            }
            session.applyLoopbackPort()
        }
        .onChange(of: auditMaxAgeSeconds) { _, _ in session.agents.applyAuditRetention() }
        .onChange(of: auditMaxCount) { _, _ in session.agents.applyAuditRetention() }
        .onChange(of: auditMaxBytes) { _, _ in session.agents.applyAuditRetention() }
        .confirmationDialog(
            "Delete all access logs?",
            isPresented: $confirmClearAll,
            titleVisibility: .visible
        ) {
            Button("Delete all", role: .destructive) {
                session.agents.removeAllAudit()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes the full stored log (\(storedCount) entries, \(storedBytesLabel)). This cannot be undone.")
        }
        .confirmationDialog(
            "Delete logs older than 24 hours?",
            isPresented: $confirmClear24h,
            titleVisibility: .visible
        ) {
            Button("Delete older than 24 hours", role: .destructive) {
                session.agents.removeAuditOlderThan24Hours()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Keeps entries from the last 24 hours. Older rows are removed from the stored log.")
        }
    }

    private var storedCount: Int { session.agents.auditStoredCount }
    private var storedBytesLabel: String {
        AccessLogFormat.bytes(session.agents.auditStoredBytes)
    }

    private var proposeSendSettingsRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Allow agents to propose sending mail", isOn: $agentMayProposeSend)
            Text(proposeSendHelp)
                .foregroundStyle(.secondary)
                .font(.callout)
        }
    }

    private var attachmentFolderSettings: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Allow attachments from")
                Spacer()
                Button(attachmentFolders.isEmpty ? "Add folder…" : "Change folder…") { chooseAttachmentFolder() }
            }
            if attachmentFolders.isEmpty {
                Text("No folder allowed")
                    .foregroundStyle(.secondary)
            } else {
                if attachmentFolders.count > 1 {
                    Text("Choose one folder. Attachment access is disabled until then.")
                        .foregroundStyle(.red)
                        .font(.callout)
                }
                ForEach(attachmentFolders) { folder in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(folder.path)
                                .font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                            if let error = folder.error {
                                Text(error)
                                    .foregroundStyle(.red)
                                    .font(.callout)
                            }
                        }
                        Spacer()
                        Button("Remove") {
                            do {
                                try AttachmentAccessPreferences().removeFolder(id: folder.id)
                                reloadAttachmentAccess()
                            } catch {
                                attachmentError = error.localizedDescription
                            }
                        }
                    }
                }
            }
            if attachmentFoldersUnreadable {
                Button("Clear unreadable folder list") {
                    AttachmentAccessPreferences().clearFolders()
                    reloadAttachmentAccess()
                }
            }
            Text("Choose one folder for attachments. For a dedicated folder, consider ~/MailGent/Attachments. Files outside this folder are rejected.")
                .foregroundStyle(.secondary)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            if let attachmentError {
                Text(attachmentError)
                    .foregroundStyle(.red)
                    .font(.callout)
            }
        }
    }

    private var attachmentAgentSettings: some View {
        Group {
            if session.agents.pairedAgents.isEmpty {
                Text("No paired agents")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(session.agents.pairedAgents) { agent in
                    HStack {
                        Text(agent.name)
                        Spacer()
                        Toggle("Allow attachments", isOn: attachmentAgentBinding(agent.id))
                    }
                }
            }
            Text("Each paired agent needs permission.")
                .foregroundStyle(.secondary)
                .font(.callout)
        }
    }

    private func attachmentAgentBinding(_ id: String) -> Binding<Bool> {
        Binding(
            get: { attachmentAllowedAgentIDs.contains(id) },
            set: { allowed in
                do {
                    try AttachmentAccessPreferences().setAgentAllowed(
                        allowed,
                        agentID: id,
                        pairedAgentIDs: Set(session.agents.pairedAgents.map(\.id))
                    )
                    reloadAttachmentAccess()
                } catch {
                    attachmentError = error.localizedDescription
                }
            }
        )
    }

    private func chooseAttachmentFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Allow"
        panel.message = "Choose a folder for attachments. Suggested: ~/MailGent/Attachments."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try AttachmentAccessPreferences().addFolder(url)
            reloadAttachmentAccess()
        } catch {
            attachmentError = error.localizedDescription
        }
    }

    private func reloadAttachmentAccess() {
        let preferences = AttachmentAccessPreferences()
        attachmentAllowedAgentIDs = preferences.allowedAgentIDs(
            pairedAgentIDs: Set(session.agents.pairedAgents.map(\.id))
        )
        do {
            attachmentFolders = try preferences.folders()
            attachmentFoldersUnreadable = false
            attachmentError = nil
        } catch {
            attachmentFolders = []
            attachmentFoldersUnreadable = true
            attachmentError = error.localizedDescription
        }
        session.agents.refreshAttachmentAccess()
    }

    private var proposeSendHardTimeoutPicker: some View {
        VStack(alignment: .leading, spacing: 4) {
            Picker("Human wait limit", selection: $proposeSendHardTimeoutSeconds) {
                #if DEBUG
                Text("1 minute (dev)").tag(60)
                #endif
                Text("15 minutes").tag(900)
                Text("30 minutes").tag(1_800)
                Text("1 hour").tag(3_600)
                Text("2 hours").tag(7_200)
                Text("4 hours").tag(14_400)
                Text("8 hours").tag(28_800)
            }
            Text(
                "If you do not decide within this time, propose_send expires with no send and Conditional Ask expires without access."
            )
            .foregroundStyle(.secondary)
            .font(.callout)
        }
        .onChange(of: proposeSendHardTimeoutSeconds) { _, newValue in
            applyProposeSendHardTimeout(newValue)
        }
    }

    private func applyProposeSendHardTimeout(_ newValue: Int) {
        let clamped = MailGentPreferences.clampProposeSendHardTimeoutSeconds(newValue)
        if clamped != newValue {
            proposeSendHardTimeoutSeconds = clamped
            return
        }
        session.agents.applyProposeSendHardTimeout()
    }

    private var proposeSendHelp: String {
        "You confirm Send, Open in Mail, or Cancel before Apple Mail is touched."
    }

    private var mailSyncSettingsRows: some View {
        Group {
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Ask Apple Mail to fetch when mail looks stale", isOn: $fetchMailWhenStale)
                Text(
                    "Off by default. When on, Control Center / menu Update and MCP update ask Apple Mail to fetch if the newest indexed message is older than 15 minutes (or missing). Needs Automation permission for Mail. Failures still continue the index update."
                )
                .foregroundStyle(.secondary)
                .font(.callout)
            }
            VStack(alignment: .leading, spacing: 4) {
                Toggle("Open Mail if it isn’t running", isOn: $openMailIfNotRunning)
                    .disabled(!fetchMailWhenStale)
                Text(
                    "Off by default. When on, MailGent opens Mail in the background without bringing it forward before asking it to fetch."
                )
                .foregroundStyle(.secondary)
                .font(.callout)
            }
        }
    }

    private var logSoftWaitPollsRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Log soft-wait polls", isOn: $logAwaitProposeSendSoftWaits)
            Text(
                "Off by default. Soft await_propose_send / await_ask polls that return awaiting_user stay out of the log; terminal outcomes and errors still appear. On logs every poll."
            )
            .foregroundStyle(.secondary)
            .font(.callout)
        }
        .onChange(of: logAwaitProposeSendSoftWaits) { _, _ in
            session.agents.applyLogAwaitProposeSendSoftWaits()
        }
    }

    private var secretConstantsSettingsRow: some View {
        VStack(alignment: .leading, spacing: 4) {
            Toggle("Enable secret constants", isOn: $secretConstantsEnabled)
            Text(
                "Off by default. Agents always see the list_secrets tool; while off it errors as disabled. When on, allowlisted names work for list_secrets and {{mg:name}} in drafts / propose_send. Values stay local — resolved only for you on confirm and in Apple Mail."
            )
            .foregroundStyle(.secondary)
            .font(.callout)
            Button("Manage in Control Center → Secret constants…") {
                DetachedWindowHost.shared.showSecretConstants(session: session)
            }
            .buttonStyle(.link)
        }
        .onChange(of: secretConstantsEnabled) { _, _ in
            session.agents.applySecretConstantsEnabled()
        }
    }

    private var generalTab: some View {
        Form {
            Section("Agents") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Allow agents to change mail source", isOn: $agentMayChangeSource)
                    Text(agentMayChangeSourceHelp)
                        .foregroundStyle(.secondary)
                        .font(.callout)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Allow agents to open messages in Apple Mail", isOn: $agentMayOpenInMail)
                    Text(
                        "Off by default. When on, a paired agent may call MCP open_in_mail to open a granted message in Apple Mail."
                    )
                    .foregroundStyle(.secondary)
                    .font(.callout)
                }
                proposeSendSettingsRow
                attachmentFolderSettings
                if agentMayProposeSend {
                    proposeSendHardTimeoutPicker
                }
                secretConstantsSettingsRow
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Reveal accounts with no placements", isOn: $revealAccountsWithNoPlacements)
                    Text(
                        "Off by default. When off, agents do not see Mail identities without a read grant. When on, empty-placement accounts appear in list_accounts and may be used as propose_send From addresses."
                    )
                    .foregroundStyle(.secondary)
                    .font(.callout)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Allow conditional access prompts", isOn: $allowConditionalAccessPrompts)
                    Text(
                        "Off by default. When on, Grant Desk Ask chips prompt on MCP get (Allow / Block). When off, Ask fields show and act as Off — your Ask settings stay saved and come back when you turn this on again."
                    )
                    .foregroundStyle(.secondary)
                    .font(.callout)
                }
                if allowConditionalAccessPrompts {
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle("Remember Ask decisions", isOn: $askDecisionCacheEnabled)
                        Text(
                            "Off by default. When on, Allow / Block for an Ask field on a message is reused for later gets within the validity window — not a standing grant. New Ask fields still prompt. Pass/Block rules still win first. Timed and forever answers are stored locally; Until MailGent quits stays in memory only."
                        )
                        .foregroundStyle(.secondary)
                        .font(.callout)
                    }
                    if askDecisionCacheEnabled {
                        Picker("Remember for", selection: $askDecisionCacheTTLSeconds) {
                            Text("15 minutes").tag(900)
                            Text("1 hour").tag(3_600)
                            Text("24 hours").tag(86_400)
                            Text("30 days").tag(2_592_000)
                            Text("1 year").tag(31_536_000)
                            Text("Until MailGent quits").tag(0)
                            Text("Forever").tag(MailGentPreferences.askDecisionCacheTTLForever)
                        }
                        Picker("Share with", selection: $askDecisionCacheShareScopeRaw) {
                            Text("This agent only").tag(AskDecisionCacheShareScope.perAgent.rawValue)
                            Text("All agents").tag(AskDecisionCacheShareScope.allAgents.rawValue)
                        }
                        Text(
                            "This agent only keeps Cursor and Grok separate (MCP and CLI on one pairing still share). All agents lets any paired agent reuse the same message decision."
                        )
                        .foregroundStyle(.secondary)
                        .font(.callout)
                    }
                }
                TextField("Loopback MCP port", value: $loopbackPort, format: .number.grouping(.never))
                Text(session.agents.loopbackURL)
                    .foregroundStyle(.secondary)
                    .font(.callout)
                    .textSelection(.enabled)
                Text("Default 8788. Avoid 8787 — reserved for Cursor OAuth callbacks.")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }
            Section("Attachment access by agent") {
                attachmentAgentSettings
            }
            Section("Mail sync") {
                mailSyncSettingsRows
            }
            Section("Access log") {
                LabeledContent("Full log") {
                    Text("\(storedCount) logs · \(storedBytesLabel)")
                        .textSelection(.enabled)
                }
                if agentMayProposeSend {
                    logSoftWaitPollsRow
                }
                Picker("Delete entries older than", selection: $auditMaxAgeSeconds) {
                    Text("Never").tag(0)
                    Text("24 hours").tag(86_400)
                    Text("7 days").tag(604_800)
                    Text("30 days").tag(2_592_000)
                    Text("90 days").tag(7_776_000)
                }
                TextField("Maximum number of logs", value: $auditMaxCount, format: .number)
                TextField("Maximum size (bytes)", value: $auditMaxBytes, format: .number)
                if auditMaxBytes > 0 {
                    Text(AccessLogFormat.bytes(auditMaxBytes))
                        .foregroundStyle(.secondary)
                        .font(.callout)
                }
                Text("0 means no limit. Oldest entries are removed first when a limit is exceeded.")
                    .foregroundStyle(.secondary)
                    .font(.callout)
                Button("Delete older than 24 hours") {
                    confirmClear24h = true
                }
                .disabled(!session.agents.hasAuditOlderThan24Hours)
                Button("Delete all", role: .destructive) {
                    confirmClearAll = true
                }
                .disabled(storedCount == 0)
            }
            Section("Experimental") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Propose-send context thread", isOn: $proposeSendContextExperimental)
                    Text(
                        "Off by default. When on, propose_send may include an optional context timeline (vault + mail) beside the draft. Experimental — schema and UI may change."
                    )
                    .foregroundStyle(.secondary)
                    .font(.callout)
                }
                if proposeSendContextExperimental {
                    VStack(alignment: .leading, spacing: 8) {
                        LabeledContent("Personal vault root") {
                            Text(vaultRootPath.isEmpty ? "Not set" : vaultRootPath)
                                .foregroundStyle(vaultRootPath.isEmpty ? .secondary : .primary)
                                .lineLimit(2)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                        HStack {
                            Button("Choose…") { choosePersonalVaultRoot() }
                            if !vaultRootPath.isEmpty {
                                Button("Clear", role: .destructive) {
                                    PersonalVaultBookmark.clear()
                                    vaultRootPath = ""
                                }
                            }
                        }
                        Text(
                            "MailGent reads vault files under this folder when resolving context events. Required for vault rows; mail rows still use the store."
                        )
                        .foregroundStyle(.secondary)
                        .font(.callout)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Propose-send edit and revise", isOn: $proposeSendEditExperimental)
                    Text(
                        "Off by default. When on, every propose_send uses the editable confirm (pin passages, ask to look / revise, draft history) — with or without a context rail. The left rail still needs Propose-send context thread plus agent context. Experimental — schema and UI may change."
                    )
                    .foregroundStyle(.secondary)
                    .font(.callout)
                }
                if proposeSendEditExperimental {
                    referShortcutRow
                    notePresetEditor
                }
            }
        }
        .formStyle(.grouped)
        .padding(8)
        .onAppear {
            vaultRootPath = PersonalVaultBookmark.displayPath() ?? ""
            reloadAttachmentAccess()
        }
        .onChange(of: session.agents.pairedAgents.map(\.id)) { _, _ in
            reloadAttachmentAccess()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            reloadAttachmentAccess()
        }
    }

    private var referShortcutRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent("Refer shortcut") {
                Text(referShortcut.keycap)
                    .font(.body.monospaced())
            }
            HStack {
                Button(recordingReferShortcut ? "Press a shortcut…" : "Record") {
                    recordingReferShortcut = true
                }
                .background {
                    ReferShortcutRecorder(isRecording: $recordingReferShortcut) { shortcut in
                        referShortcut = shortcut
                        MailGentPreferences.setProposeSendReferShortcut(shortcut)
                    }
                }
                Button("Reset") {
                    recordingReferShortcut = false
                    referShortcut = .defaultShortcut
                    MailGentPreferences.setProposeSendReferShortcut(.defaultShortcut)
                }
            }
            Text("Shown on the refer bubble and the context menu. With no body selection the shortcut does nothing.")
                .foregroundStyle(.secondary)
                .font(.callout)
        }
    }

    private var notePresetEditor: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Passage note presets")
                .font(.body)
            ForEach(notePresets.indices, id: \.self) { index in
                HStack {
                    TextField("Preset", text: presetBinding(index))
                    Button("Up") { movePreset(from: index, by: -1) }
                        .disabled(index == 0)
                    Button("Down") { movePreset(from: index, by: 1) }
                        .disabled(index == notePresets.count - 1)
                    Button("Remove", role: .destructive) {
                        notePresets.remove(at: index)
                        MailGentPreferences.setProposeSendNotePresets(notePresets)
                    }
                }
            }
            Button("Add preset") {
                notePresets.append("")
                MailGentPreferences.setProposeSendNotePresets(notePresets)
            }
        }
    }

    private func presetBinding(_ index: Int) -> Binding<String> {
        Binding(
            get: { notePresets.indices.contains(index) ? notePresets[index] : "" },
            set: { newValue in
                guard notePresets.indices.contains(index) else { return }
                notePresets[index] = newValue
                MailGentPreferences.setProposeSendNotePresets(notePresets)
            }
        )
    }

    private func movePreset(from index: Int, by delta: Int) {
        let next = index + delta
        guard notePresets.indices.contains(next) else { return }
        notePresets.swapAt(index, next)
        MailGentPreferences.setProposeSendNotePresets(notePresets)
    }

    private func choosePersonalVaultRoot() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Select your Personal vault root for propose-send context."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try PersonalVaultBookmark.save(url)
            vaultRootPath = url.path
        } catch {
            vaultRootPath = PersonalVaultBookmark.displayPath() ?? ""
        }
    }

    private var agentMayChangeSourceHelp: String {
        #if DEBUG
        "Off by default. When on, a paired agent may call MCP set_source to switch fixture ↔ live Mail."
        #else
        "Off by default. When on, a paired agent may call MCP set_source (live Mail only in Release builds)."
        #endif
    }
}

/// Click-to-record control. The next key chord with ⌘ or ⌃ becomes the refer shortcut.
private struct ReferShortcutRecorder: NSViewRepresentable {
    @Binding var isRecording: Bool
    var onCapture: (ProposalReferShortcut) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.isRecording = $isRecording
        context.coordinator.onCapture = onCapture
        if isRecording {
            context.coordinator.start()
        } else {
            context.coordinator.stop()
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(isRecording: $isRecording, onCapture: onCapture)
    }

    final class Coordinator: @unchecked Sendable {
        var isRecording: Binding<Bool>
        var onCapture: (ProposalReferShortcut) -> Void
        private var monitor: Any?

        init(isRecording: Binding<Bool>, onCapture: @escaping (ProposalReferShortcut) -> Void) {
            self.isRecording = isRecording
            self.onCapture = onCapture
        }

        func start() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.isRecording.wrappedValue else { return event }
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
                let meaningful = flags.intersection([.command, .shift, .option, .control])
                guard meaningful.contains(.command) || meaningful.contains(.control),
                      let raw = event.charactersIgnoringModifiers?.lowercased(),
                      raw.count == 1,
                      let character = raw.first,
                      character.isLetter || character.isNumber
                else {
                    return event
                }
                let shortcut = ProposalReferShortcut(
                    key: String(character),
                    command: meaningful.contains(.command),
                    shift: meaningful.contains(.shift),
                    option: meaningful.contains(.option),
                    control: meaningful.contains(.control)
                )
                self.onCapture(shortcut)
                self.isRecording.wrappedValue = false
                self.stop()
                return nil
            }
        }

        func stop() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }
    }
}
