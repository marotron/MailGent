import AppKit
import MailStore
import SwiftUI

struct MenuBarStatus: View {
    @Bindable var session: CompanionSession
    @ObservedObject private var askQueue = AskQueueIndicator.shared
    @State private var needsActionExpanded = false
    @State private var confirmingAllowAll = false
    @State private var bulkHint: AccessRequestBulkHint?
    @State private var menuSurfaceColor = Color(nsColor: .windowBackgroundColor)

    private var accessRequestMenu: AccessRequestMenu {
        AccessRequestMenu.project(askQueue.pending)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center) {
                Text("MailGent")
                    .font(.headline)
                Spacer(minLength: 8)
                Button {
                    DetachedWindowHost.shared.claimActivation()
                    let work = { DetachedWindowHost.shared.showChangelog() }
                    DispatchQueue.main.async(execute: work)
                } label: {
                    Text(MailGentAboutInfo.menuBarVersionLabel)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .buttonStyle(.plain)
                .help("View changelog")
            }
            .padding(.horizontal, 8)
            .accessibilityElement(children: .combine)

            // Keep relative-time refresh off the action rows — TimelineView rebuilds
            // were cancelling clicks / swapping which row received the mouse-up.
            TimelineView(.periodic(from: .now, by: 15)) { context in
                VStack(alignment: .leading, spacing: 2) {
                    statusRow("Access") {
                        Text(session.mailAccessGranted ? "Granted" : "Denied")
                            .foregroundStyle(session.mailAccessGranted ? .green : .orange)
                    }
                    lastIngestRow(at: context.date)
                    changesRow(at: context.date)
                    sourceRow
                    statusRow("Connected agent") {
                        ConnectedAgentsValue(names: session.agents.pairedAgents.map(\.name))
                    }
                    lastAgentCallRow(at: context.date)
                }
                .padding(.horizontal, 8)
            }

            Divider()
                .padding(.vertical, 2)
                .padding(.horizontal, 8)

            if accessRequestMenu.isVisible {
                accessRequestsSection
                Divider()
                    .padding(.vertical, 2)
                    .padding(.horizontal, 8)
            }

            VStack(spacing: 1) {
                MenuBarActionRow(title: "Open Companion", id: "open-companion") {
                    session.openHome()
                    DetachedWindowHost.shared.showCompanion(session: session)
                }
                MenuBarActionRow(title: "Open Grant Desk", id: "open-grant-desk") {
                    DetachedWindowHost.shared.showGrantDesk(session: session)
                }
                MenuBarActionRow(title: "Open Access Log", id: "open-access-log") {
                    DetachedWindowHost.shared.showAccessLog(session: session)
                }
                MenuBarActionRow(title: "Secret constants…", id: "open-secret-constants") {
                    DetachedWindowHost.shared.showSecretConstants(session: session)
                }

                #if DEBUG
                Divider()
                    .padding(.vertical, 2)
                    .padding(.horizontal, 8)

                MenuBarActionRow(title: "Debug: Ask layout…", id: "debug-ask-layout") {
                    DetachedWindowHost.shared.showAskLayoutSandbox()
                }
                MenuBarActionRow(title: "Debug: Ask layout (long body)…", id: "debug-ask-layout-long") {
                    DetachedWindowHost.shared.showAskLayoutSandbox(longBody: true)
                }
                #endif

                Divider()
                    .padding(.vertical, 2)
                    .padding(.horizontal, 8)

                MenuBarActionRow(title: "Settings…", id: "settings") {
                    DetachedWindowHost.shared.showSettings(session: session)
                }

                Divider()
                    .padding(.vertical, 2)
                    .padding(.horizontal, 8)

                MenuBarActionRow(title: "About MailGent", id: "about") {
                    DetachedWindowHost.shared.showAbout()
                }

                Divider()
                    .padding(.vertical, 2)
                    .padding(.horizontal, 8)

                MenuBarActionRow(title: "Quit MailGent", id: "quit") {
                    NSApplication.shared.terminate(nil)
                }
            }
        }
        .padding(.vertical, 6)
        .padding(.horizontal, 4)
        .frame(width: 320)
        .environment(\.menuSurfaceColor, menuSurfaceColor)
        .background(alignment: .topLeading) {
            MenuSurfaceColorSampler(color: $menuSurfaceColor)
                .frame(width: 1, height: 1)
                .accessibilityHidden(true)
        }
        .onAppear {
            session.refreshAccess()
            DetachedWindowHost.shared.noteStatusMenuOpened()
        }
        .onDisappear {
            confirmingAllowAll = false
            bulkHint = nil
            DetachedWindowHost.shared.noteStatusMenuClosed()
        }
        .onChange(of: accessRequestMenu.liveAskCount) { _, _ in
            confirmingAllowAll = false
        }
    }

    private var accessRequestsSection: some View {
        VStack(alignment: .leading, spacing: 1) {
            Button {
                needsActionExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    Text("Needs your action")
                    Spacer(minLength: 8)
                    if !needsActionExpanded,
                       accessRequestMenu.expiredCount > 0 || accessRequestMenu.liveAskCount > 0
                    {
                        HStack(spacing: 4) {
                            if accessRequestMenu.expiredCount > 0 {
                                AccessRequestCountChip(
                                    count: accessRequestMenu.expiredCount,
                                    fill: AccessRequestPalette.closeInk
                                )
                            }
                            if accessRequestMenu.liveAskCount > 0 {
                                AccessRequestCountChip(
                                    count: accessRequestMenu.liveAskCount,
                                    fill: AccessRequestPalette.blockInk
                                )
                                AccessRequestCountChip(
                                    count: accessRequestMenu.liveAskCount,
                                    fill: AccessRequestPalette.allowInk
                                )
                            }
                        }
                    } else {
                        Text("\(accessRequestMenu.count)")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(Color(red: 110 / 255, green: 110 / 255, blue: 115 / 255))
                        .rotationEffect(.degrees(needsActionExpanded ? 90 : 0))
                }
                .font(.callout)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Needs your action")
            .accessibilityValue(collapsedHeaderAccessibilityValue)

            if needsActionExpanded {
                AccessRequestBulkBar(
                    expiredCount: accessRequestMenu.expiredCount,
                    liveAskCount: accessRequestMenu.liveAskCount,
                    confirmingAllowAll: $confirmingAllowAll,
                    bulkHint: $bulkHint,
                    expiredIDs: accessRequestMenu.expiredAskIDs,
                    liveAskIDs: accessRequestMenu.liveAskIDs
                )
                ForEach(accessRequestMenu.rows, id: \.id) { row in
                    AccessRequestMenuRow(row: row, bulkHint: bulkHint)
                }
            }
        }
    }

    private var collapsedHeaderAccessibilityValue: String {
        var parts: [String] = []
        if let phrase = accessRequestMenu.accessibilityPhrase {
            parts.append(phrase)
        }
        if !needsActionExpanded {
            if accessRequestMenu.expiredCount > 0 {
                parts.append("\(accessRequestMenu.expiredCount) expired")
            }
            if accessRequestMenu.liveAskCount > 0 {
                parts.append("\(accessRequestMenu.liveAskCount) waiting")
            }
        }
        return parts.joined(separator: ", ")
    }

    private func statusRow<Content: View>(_ title: String, @ViewBuilder value: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .foregroundStyle(.secondary)
                .frame(width: 118, alignment: .leading)
            value()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.callout)
    }

    private func lastIngestRow(at now: Date) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text("Last ingest")
                .foregroundStyle(.secondary)
                .frame(width: 118, alignment: .leading)
            LastIngestValue(copy: CompanionStatusCopy(session: session, now: now))
            Button {
                let work = { session.ingestAgain() }
                DispatchQueue.main.async(execute: work)
            } label: {
                Group {
                    if session.isBusy {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .frame(width: 16, height: 16)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(session.isBusy)
            .help("Update ingest")
            .id("quick-ingest")
        }
        .font(.callout)
    }

    private var sourceRow: some View {
        HStack(alignment: .center, spacing: 8) {
            Text("Source")
                .foregroundStyle(.secondary)
                .frame(width: 118, alignment: .leading)
            Text(session.source.title)
                .foregroundStyle(session.source == .fixture ? Color.purple : Color.primary)
                .fontWeight(session.source == .fixture ? .semibold : .regular)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                let work = { session.cycleSource() }
                DispatchQueue.main.async(execute: work)
            } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(session.isBusy || !session.canCycleSource)
            .help("Switch to \(session.nextSource.title)")
            .id("cycle-source")
        }
        .font(.callout)
    }

    private func changesRow(at now: Date) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("Changes")
                .foregroundStyle(.secondary)
                .frame(width: 118, alignment: .leading)
            IngestChangesValue(
                newCount: session.lastNewCount,
                removedCount: session.lastRemovedCount,
                sinceLine: CompanionStatusCopy(session: session, now: now).changesWindow
            )
            Button {
                DetachedWindowHost.shared.claimActivation()
                let work = {
                    session.openLastNewMessages()
                    DetachedWindowHost.shared.showCompanion(session: session)
                }
                DispatchQueue.main.async(execute: work)
            } label: {
                Image(systemName: "envelope")
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(session.lastNewMessages.isEmpty)
            .help("Open new messages")
            .id("open-new-messages")
        }
        .font(.callout)
    }

    private func lastAgentCallRow(at now: Date) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Text("Last agent call")
                .foregroundStyle(.secondary)
                .frame(width: 118, alignment: .leading)
            LastAgentCallValue(copy: CompanionStatusCopy(session: session, now: now))
            Button {
                DetachedWindowHost.shared.claimActivation()
                let work = {
                    DetachedWindowHost.shared.showAccessLog(
                        session: session,
                        selectedID: session.agents.lastAgentRequest?.id
                    )
                }
                DispatchQueue.main.async(execute: work)
            } label: {
                Image(systemName: "list.bullet.rectangle")
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(session.agents.lastAgentRequest == nil)
            .help("Open access log")
            .id("open-last-agent-request")
        }
        .font(.callout)
    }
}

private enum AccessRequestBulkHint {
    case close
    case block
    case allow
}

private enum AccessRequestPalette {
    static let markGrey = Color(red: 142 / 255, green: 142 / 255, blue: 147 / 255)
    static let blockFill = Color(red: 248 / 255, green: 208 / 255, blue: 208 / 255)
    static let blockInk = Color(red: 196 / 255, green: 18 / 255, blue: 18 / 255)
    static let allowFill = Color(red: 223 / 255, green: 244 / 255, blue: 228 / 255)
    static let allowInk = Color(red: 22 / 255, green: 106 / 255, blue: 45 / 255)
    static let closeFill = Color(red: 232 / 255, green: 232 / 255, blue: 237 / 255)
    static let closeInk = Color(red: 60 / 255, green: 60 / 255, blue: 67 / 255)
}

private struct MenuSurfaceColorKey: EnvironmentKey {
    static let defaultValue = Color(nsColor: .windowBackgroundColor)
}

private extension EnvironmentValues {
    var menuSurfaceColor: Color {
        get { self[MenuSurfaceColorKey.self] }
        set { self[MenuSurfaceColorKey.self] = newValue }
    }
}

private struct MenuSurfaceColorSampler: NSViewRepresentable {
    @Binding var color: Color

    func makeNSView(context: Context) -> MenuSurfaceColorSamplerView {
        let view = MenuSurfaceColorSamplerView()
        view.onColor = { color = Color(nsColor: $0) }
        return view
    }

    func updateNSView(_ nsView: MenuSurfaceColorSamplerView, context: Context) {
        nsView.onColor = { color = Color(nsColor: $0) }
        nsView.sample()
    }
}

private final class MenuSurfaceColorSamplerView: NSView {
    var onColor: ((NSColor) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        sample()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        sample()
    }

    func sample() {
        DispatchQueue.main.async { [weak self] in
            self?.sampleNow()
        }
    }

    private func sampleNow() {
        guard let window, let content = window.contentView else { return }
        let point = CGPoint(x: 12, y: 12)
        let rect = CGRect(origin: point, size: CGSize(width: 1, height: 1))
        guard content.bounds.contains(point),
              let rep = content.bitmapImageRepForCachingDisplay(in: rect)
        else { return }
        content.cacheDisplay(in: rect, to: rep)
        guard let sampled = rep.colorAt(x: 0, y: 0)?.usingColorSpace(.sRGB),
              sampled.alphaComponent > 0.2
        else { return }
        onColor?(sampled)
    }
}

private struct AccessRequestCountChip: View {
    let count: Int
    let fill: Color
    @Environment(\.menuSurfaceColor) private var menuSurfaceColor

    var body: some View {
        Text("\(count)")
            .font(.system(size: 10, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 4)
            .frame(minWidth: 16, minHeight: 16)
            .background(Capsule().fill(fill))
            .overlay(Capsule().stroke(menuSurfaceColor, lineWidth: 1.5))
            .accessibilityHidden(true)
    }
}

private struct AccessRequestBulkBar: View {
    let expiredCount: Int
    let liveAskCount: Int
    @Binding var confirmingAllowAll: Bool
    @Binding var bulkHint: AccessRequestBulkHint?
    let expiredIDs: [String]
    let liveAskIDs: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if expiredCount > 0 || liveAskCount > 0 {
                HStack(spacing: 4) {
                    if expiredCount > 0 {
                        compactButton(
                            title: "Close expired",
                            count: expiredCount,
                            fill: AccessRequestPalette.closeFill,
                            ink: AccessRequestPalette.closeInk,
                            chip: AccessRequestPalette.closeInk,
                            hint: .close
                        ) {
                            let ids = expiredIDs
                            DispatchQueue.main.async {
                                DetachedWindowHost.shared.closeExpiredAsks(ids: ids)
                            }
                        }
                    }
                    if liveAskCount > 0 {
                        compactButton(
                            title: "Block all",
                            count: liveAskCount,
                            fill: AccessRequestPalette.blockFill,
                            ink: AccessRequestPalette.blockInk,
                            chip: AccessRequestPalette.blockInk,
                            hint: .block
                        ) {
                            let ids = liveAskIDs
                            DispatchQueue.main.async {
                                DetachedWindowHost.shared.decidePendingAsks(ids: ids, decision: .block)
                            }
                        }
                        compactButton(
                            title: "Allow all",
                            count: liveAskCount,
                            fill: AccessRequestPalette.allowFill,
                            ink: AccessRequestPalette.allowInk,
                            chip: AccessRequestPalette.allowInk,
                            hint: .allow
                        ) {
                            confirmingAllowAll = true
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.top, 8)
                .padding(.bottom, 4)
            }
            if confirmingAllowAll, liveAskCount > 0 {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Allow all \(liveAskCount) pending Asks?")
                        .font(.system(size: 12))
                    Text("Each agent gets its requested access. Remember follows Settings, same as a single-row Allow.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        Spacer(minLength: 0)
                        confirmChip("Cancel", fill: AccessRequestPalette.closeFill, ink: AccessRequestPalette.closeInk) {
                            confirmingAllowAll = false
                        }
                        confirmChip("Allow all", fill: AccessRequestPalette.allowFill, ink: AccessRequestPalette.allowInk) {
                            let ids = liveAskIDs
                            confirmingAllowAll = false
                            DispatchQueue.main.async {
                                DetachedWindowHost.shared.decidePendingAsks(ids: ids, decision: .allow)
                            }
                        }
                    }
                }
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(Color.black.opacity(0.12), lineWidth: 1)
                )
                .padding(.horizontal, 4)
                .padding(.bottom, 4)
            }
        }
    }

    private func compactButton(
        title: String,
        count: Int,
        fill: Color,
        ink: Color,
        chip: Color,
        hint: AccessRequestBulkHint,
        action: @escaping () -> Void
    ) -> some View {
        let hovering = bulkHint == hint
        return Button(action: action) {
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(hovering ? Color.white : ink)
                .frame(maxWidth: .infinity)
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 7)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hovering ? chip : fill)
                )
                .overlay(alignment: .topTrailing) {
                    AccessRequestCountChip(count: count, fill: chip)
                        .offset(x: 3, y: -5)
                }
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            bulkHint = hovering ? hint : (bulkHint == hint ? nil : bulkHint)
        }
        .accessibilityLabel("\(title), \(count) item\(count == 1 ? "" : "s")")
    }

    private func confirmChip(
        _ title: String,
        fill: Color,
        ink: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(ink)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(fill))
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if title == "Allow all" {
                bulkHint = hovering ? .allow : (bulkHint == .allow ? nil : bulkHint)
            }
        }
    }
}

private struct AccessRequestMenuRow: View {
    let row: AccessRequestMenu.Row
    var bulkHint: AccessRequestBulkHint? = nil
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 4) {
            Button {
                let id = row.id
                DispatchQueue.main.async {
                    DetachedWindowHost.shared.raisePendingAsk(id: id)
                }
            } label: {
                HStack(spacing: 7) {
                    AccessRequestMark(selected: row.isSelected, grey: AccessRequestPalette.markGrey)
                    Text(row.label)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(hovering ? Color.black.opacity(0.08) : Color.clear)
            }
            .onHover { hovering = $0 }
            .accessibilityLabel(row.label)
            .accessibilityAddTraits(row.isSelected ? .isSelected : [])

            if row.isExpired {
                quickButton(
                    "Close",
                    fill: AccessRequestPalette.closeFill,
                    ink: AccessRequestPalette.closeInk,
                    reversed: AccessRequestPalette.closeInk,
                    hinted: bulkHint == .close,
                    dimmed: bulkHint != nil && bulkHint != .close
                ) {
                    let id = row.id
                    DispatchQueue.main.async {
                        DetachedWindowHost.shared.closeExpiredAsk(id: id)
                    }
                }
            } else if row.kind == .ask {
                quickButton(
                    "Block",
                    fill: AccessRequestPalette.blockFill,
                    ink: AccessRequestPalette.blockInk,
                    reversed: AccessRequestPalette.blockInk,
                    hinted: bulkHint == .block,
                    dimmed: bulkHint != nil && bulkHint != .block
                ) {
                    let id = row.id
                    DispatchQueue.main.async {
                        DetachedWindowHost.shared.decidePendingAsk(id: id, decision: .block)
                    }
                }
                quickButton(
                    "Allow",
                    fill: AccessRequestPalette.allowFill,
                    ink: AccessRequestPalette.allowInk,
                    reversed: AccessRequestPalette.allowInk,
                    hinted: bulkHint == .allow,
                    dimmed: bulkHint != nil && bulkHint != .allow
                ) {
                    let id = row.id
                    DispatchQueue.main.async {
                        DetachedWindowHost.shared.decidePendingAsk(id: id, decision: .allow)
                    }
                }
            }
        }
        .padding(.horizontal, 4)
        .font(.callout)
    }

    private func quickButton(
        _ title: String,
        fill: Color,
        ink: Color,
        reversed: Color,
        hinted: Bool,
        dimmed: Bool,
        action: @escaping () -> Void
    ) -> some View {
        AccessRequestQuickButton(
            title: title,
            fill: fill,
            ink: ink,
            reversed: reversed,
            hinted: hinted,
            dimmed: dimmed,
            action: action
        )
    }
}

private struct AccessRequestQuickButton: View {
    let title: String
    let fill: Color
    let ink: Color
    let reversed: Color
    let hinted: Bool
    let dimmed: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        let reversedNow = hinted || hovering
        Button(action: action) {
            Text(title)
                .font(.system(size: 11))
                .foregroundStyle(reversedNow ? Color.white : ink)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(reversedNow ? reversed : fill)
                )
        }
        .buttonStyle(.plain)
        .opacity(dimmed && !hovering ? 0.35 : 1)
        .onHover { hovering = $0 }
    }
}

/// Selected mark is a grey disc with the question mark punched out. Unselected is an outline.
private struct AccessRequestMark: View {
    let selected: Bool
    let grey: Color

    var body: some View {
        ZStack {
            if selected {
                Circle().fill(grey)
                Text("?")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.black)
                    .blendMode(.destinationOut)
            } else {
                Circle().strokeBorder(grey, lineWidth: 1)
                Text("?")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(grey)
            }
        }
        .compositingGroup()
        .frame(width: 16, height: 16)
        .accessibilityHidden(true)
    }
}

/// Menu-item row: full-width, blue hover fill, white label — matches system status menus.
private struct MenuBarActionRow: View {
    let title: String
    let id: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button {
            // Become `.regular` on the click so extra dismiss does not hide the app.
            DetachedWindowHost.shared.claimActivation()
            // Capture work immediately; MenuBarExtra may tear this view down before
            // a synchronous present finishes.
            let work = action
            DispatchQueue.main.async(execute: work)
        } label: {
            Text(title)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(id)
        .foregroundStyle(hovering ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
        .background {
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(hovering ? Color.accentColor : Color.clear)
        }
        .onHover { hovering = $0 }
    }
}
