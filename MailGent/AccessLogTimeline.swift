import Foundation
import MailStore
import SwiftUI

enum AccessLogMode: String, CaseIterable {
    case all = "All"
    case zen = "Zen"
    case monk = "Monk"
}

enum AccessLogDirection: String, CaseIterable {
    case down = "Down"
    case up = "Up"
}

/// Pale row fills for the Access Log list (prototype tint wash, no system blue).
/// Focused row is stronger; other visible members of the focused group are lighter.
enum AccessLogRowWash {
    static let focusedOpacity = 0.18
    static let relatedOpacity = 0.08

    static func opacity(isFocused: Bool, isRelatedGroupMember: Bool) -> Double {
        if isFocused { return focusedOpacity }
        return isRelatedGroupMember ? relatedOpacity : 0
    }
}

struct AccessLogGroup: Identifiable {
    enum Key: Hashable {
        case call(String)
        case repeatRun(String)
        case proposal(String, String)
        case ask(String, String)
        case message(String, String, String, String)
    }

    let id: Key
    var calls: [AuditEntry] // Newest first, in the same stable order as the timeline.

    var isRepeated: Bool { if case .repeatRun = id { true } else { false } }
    var title: String {
        switch id {
        case .proposal: "Send proposal"
        case .ask: "Access request"
        case .message: "Message activity"
        case .repeatRun: calls[0].kind == .search ? "Search calls" : "List calls"
        case .call: calls[0].kind.badgeTitle
        }
    }

    var reason: String {
        switch id {
        case .proposal(_, let id): "Same agent and proposal · \(id)"
        case .ask(_, let id): "Same agent and Ask · \(id)"
        case .message(_, _, _, let id): "Same agent, mailbox and message · \(id)"
        case .repeatRun: "Consecutive calls of the same type and agent, at most two minutes apart"
        case .call: ""
        }
    }

    var start: Date { calls.last!.at }
    var end: Date { calls.map { max($0.at, $0.finishedAt ?? $0.at) }.max() ?? start }

    var duration: TimeInterval? {
        let durations = calls.compactMap(\.duration).filter { $0 >= 0 && $0.isFinite }
        return durations.count == calls.count ? durations.reduce(0, +) : nil
    }

    var resultSummary: String {
        let counts = calls.compactMap { AccessLogFormat.jsonObject($0.responseSummary)?["count"] as? Int }
        guard !counts.isEmpty else { return "Result counts unavailable" }
        let total = counts.reduce(0) { $0 + Double($1) }.formatted(.number.precision(.fractionLength(0)))
        return counts.count == calls.count ? "\(total) results" : "\(total) recorded results"
    }

    var outcome: AccessLogBadge? {
        if isRepeated { return nil }
        if case .proposal = id {
            let outcomes = calls.sorted { ($0.finishedAt ?? $0.at) > ($1.finishedAt ?? $1.at) }
                .compactMap { AccessLogBadge.proposal($0) }
            return outcomes.first(where: { $0.isTerminal }) ?? outcomes.first ?? .unknown
        }
        for call in calls {
            let remembered = call.messages.contains { $0.conditionalCachedFields != nil }
            let allowed = call.messages.contains { $0.conditionalFields != nil }
            let blocked = call.messages.contains { $0.conditionalBlockedFields != nil }
            if allowed && blocked { return remembered ? .rememberedMixed : .mixed }
            if allowed { return remembered ? .rememberedAllow : .allowed }
            if blocked { return remembered ? .rememberedBlock : .blocked }
            if remembered { return .remembered }
            if let decision = AccessLogBadge.ask(call) { return decision }
        }
        for call in calls {
            if let read = AccessLogBadge.bodyRead(call) { return read }
            if AccessLogBadge.responseCode(call) == "awaiting_user" { return .awaiting }
        }
        return .unknown
    }

    struct Run {
        var calls: [AuditEntry]
        var kind: AuditKind { calls[0].kind }
        var outcomes: [AccessLogBadge] {
            guard kind == .awaitAsk else { return [] }
            return calls.map { AccessLogBadge.ask($0) ?? .unknown }
        }
    }

    var runs: [Run] {
        var result: [Run] = []
        for call in calls.reversed() {
            if result.last?.kind == call.kind { result[result.count - 1].calls.append(call) }
            else { result.append(Run(calls: [call])) }
        }
        return result
    }
}

struct AccessLogTimeline {
    struct Row: Identifiable {
        let call: AuditEntry
        let group: AccessLogGroup?
        var expanded = false
        var isAnchor = false
        var order: Int?
        var railAbove = false
        var railBelow = false
        var gapDuration: TimeInterval?
        var id: String { call.id }
        var isSummary: Bool { group != nil && !expanded }
    }

    let rows: [Row]

    init(entries: [AuditEntry], visibleIDs: Set<String>, mode: AccessLogMode,
         expanded: AccessLogGroup.Key?, direction: AccessLogDirection) {
        let ordered = entries.enumerated().sorted {
            $0.element.at == $1.element.at ? $0.offset < $1.offset : $0.element.at > $1.element.at
        }.map(\.element)
        if mode == .all {
            rows = ordered.filter { visibleIDs.contains($0.id) }.map { Row(call: $0, group: nil) }
            return
        }

        var messageAsks: [AccessLogGroup.Key: Set<AccessLogGroup.Key>] = [:]
        var relationships: [String: AccessLogGroup.Key] = [:]
        for call in ordered {
            guard [.get, .getAttachment, .awaitAsk, .proposeSend, .awaitProposeSend].contains(call.kind),
                  !call.agentID.isEmpty else { continue }
            let request = AccessLogFormat.jsonObject(call.requestSummary) ?? [:]
            let response = AccessLogFormat.jsonObject(call.responseSummary) ?? [:]
            func value(_ key: String) -> String? {
                [request[key], response[key]].compactMap { $0 as? String }.first { !$0.isEmpty }
            }
            if [.proposeSend, .awaitProposeSend].contains(call.kind) {
                let revision = (request["revises"] as? [String: Any])?["proposalId"] as? String
                if let proposal = value("proposalId") ?? revision, !proposal.isEmpty {
                    relationships[call.id] = .proposal(call.agentID, proposal.lowercased())
                }
                continue
            }
            let ask = value("askId").map { AccessLogGroup.Key.ask(call.agentID, $0.lowercased()) }
            if let ask {
                relationships[call.id] = ask
            }
            if call.kind != .awaitAsk,
               let account = value("accountID"), let placement = value("placement"),
               let message = value("id") ?? value("messageID") {
                let key = AccessLogGroup.Key.message(call.agentID, account.lowercased(), placement, message)
                if let ask { messageAsks[key, default: []].insert(ask) }
                else { relationships[call.id] = key }
            }
        }

        var previous: AuditEntry?
        var runID: String?
        var groups: [AccessLogGroup.Key: AccessLogGroup] = [:]
        var keys: [String: AccessLogGroup.Key] = [:]
        for call in ordered {
            var key = relationships[call.id] ?? .call(call.id)
            if let asks = messageAsks[key], asks.count == 1, let ask = asks.first { key = ask }
            if [.search, .list, .listNew].contains(call.kind) {
                if let preceding = previous, preceding.kind == call.kind, preceding.agentID == call.agentID,
                   preceding.at.timeIntervalSince(call.at) <= 120, !call.agentID.isEmpty {
                    runID = runID ?? preceding.id
                } else {
                    runID = call.id
                }
                key = .repeatRun(runID ?? call.id)
            } else {
                runID = nil
            }
            previous = call
            guard visibleIDs.contains(call.id) else { continue }
            keys[call.id] = key
            if groups[key] == nil { groups[key] = AccessLogGroup(id: key, calls: []) }
            groups[key]?.calls.append(call)
        }

        let positions = groups.values.reduce(into: [String: Int]()) { positions, group in
            guard group.id == expanded else { return }
            for (index, call) in group.calls.reversed().enumerated() { positions[call.id] = index + 1 }
        }
        var visible = ordered.compactMap { call -> Row? in
            guard let key = keys[call.id], let group = groups[key] else { return nil }
            guard group.calls.count > 1 else { return Row(call: call, group: nil) }
            let anchor = (direction == .down ? group.calls.first : group.calls.last)?.id == call.id
            let open = key == expanded
            guard open || anchor else { return nil }
            return Row(call: call, group: group, expanded: open, isAnchor: anchor, order: positions[call.id])
        }
        if let first = visible.firstIndex(where: \.expanded), let last = visible.lastIndex(where: \.expanded) {
            for index in first...last {
                visible[index].railAbove = index > first
                visible[index].railBelow = index < last
            }
            let groupRows = (first...last).filter { visible[$0].expanded }
            for (upper, lower) in zip(groupRows, groupRows.dropFirst()) where lower - upper > 1 {
                let midpoint = upper + (lower - upper) / 2
                visible[midpoint].gapDuration = abs(visible[upper].call.at.timeIntervalSince(visible[lower].call.at))
            }
        }
        rows = visible
    }

    func focusedRow(_ id: String?) -> Row? {
        guard let id else { return nil }
        return rows.first { $0.id == id || ($0.isSummary && $0.group?.calls.contains { $0.id == id } == true) }
    }
}

enum AccessLogBadge: Equatable, Hashable {
    case allowed, blocked, cancelled, timeout, expired, awaiting, sent, opened, preparing, revision, attention
    case remembered, rememberedAllow, rememberedBlock, rememberedMixed, mixed, paired, failed, unknown
    case bodyRead, bodySanitized, bodyNotGranted, bodyUnavailable, bodyWithheld

    var title: String {
        switch self {
        case .allowed: "Allowed"
        case .blocked: "Blocked"
        case .cancelled: "Cancelled"
        case .timeout: "Timed out"
        case .expired: "Expired"
        case .awaiting: "Awaiting approval"
        case .sent: "Sent"
        case .opened: "Opened in Mail"
        case .preparing: "Preparing attachments"
        case .revision: "Revision requested"
        case .attention: "Attention requested"
        case .remembered: "Remembered"
        case .rememberedAllow: "Remembered · allowed fields"
        case .rememberedBlock: "Remembered · blocked fields"
        case .rememberedMixed: "Remembered · allowed and blocked fields"
        case .mixed: "Allowed and blocked fields"
        case .paired: "Paired"
        case .failed: "Failed"
        case .unknown: "Unknown"
        case .bodyRead: "Body granted"
        case .bodySanitized: "Body sanitized"
        case .bodyNotGranted: "Body not granted"
        case .bodyUnavailable: "Body unavailable"
        case .bodyWithheld: "Body withheld"
        }
    }

    var color: Color {
        switch self {
        case .allowed, .sent, .paired, .rememberedAllow: .green
        case .blocked, .failed, .rememberedBlock: .red
        case .timeout, .expired: .purple
        case .cancelled, .awaiting, .revision, .attention, .mixed, .rememberedMixed: .orange
        default: .secondary
        }
    }

    var icon: String {
        switch self {
        case .allowed: "checkmark"
        case .blocked: "xmark"
        case .cancelled: "minus"
        case .timeout, .expired: "clock"
        default: "questionmark"
        }
    }

    var isTerminal: Bool { [.sent, .opened, .cancelled, .expired].contains(self) }

    static func responseCode(_ entry: AuditEntry) -> String? {
        let response = AccessLogFormat.jsonObject(entry.responseSummary)
        return (response?["outcome"] as? String ?? response?["status"] as? String)?.lowercased()
    }

    static func bodyRead(_ entry: AuditEntry) -> Self? {
        guard entry.kind == .get, entry.outcome == .ok,
              let value = AccessLogFormat.jsonObject(entry.responseSummary)?["bodyAccess"] as? String,
              let access = AuditBodyAccess(rawValue: value) else { return nil }
        switch access {
        case .granted: return .bodyRead
        case .sanitized: return .bodySanitized
        case .notGranted: return .bodyNotGranted
        case .notAvailable: return .bodyUnavailable
        case .withheldConfidential: return .bodyWithheld
        }
    }

    static func ask(_ entry: AuditEntry) -> Self? {
        guard entry.kind == .awaitAsk, entry.outcome == .ok else { return nil }
        switch responseCode(entry) {
        case "allow": return .allowed
        case "block", "deny": return .blocked
        case "cancelled", "canceled": return .cancelled
        case "timeout", "timed_out": return .timeout
        case "expired": return .expired
        default: return nil
        }
    }

    static func proposal(_ entry: AuditEntry) -> Self? {
        guard entry.outcome == .ok else { return nil }
        switch responseCode(entry) {
        case "send", "sent": return .sent
        case "opened_in_mail": return .opened
        case "cancelled", "canceled": return .cancelled
        case "expired": return .expired
        case "awaiting_user": return .awaiting
        case "preparing_attachments": return .preparing
        case "revise_requested": return .revision
        case "attention_requested": return .attention
        default: return nil
        }
    }
}

enum AccessLogTime {
    static func timestamp(_ value: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        "\(date(value, now: now, calendar: calendar)), \(clock(value, calendar: calendar))"
    }

    static func range(_ start: Date, _ end: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let first = timestamp(start, now: now, calendar: calendar)
        let last = clock(end, calendar: calendar)
        if calendar.isDate(start, inSameDayAs: end) {
            let a = calendar.dateComponents([.hour, .minute], from: start)
            let b = calendar.dateComponents([.hour, .minute], from: end)
            let prefix = a.hour != b.hour ? 0 : a.minute != b.minute ? 3 : 6
            return "\(first) – \(last.dropFirst(prefix))"
        }
        if calendar.isDate(start, inSameDayAs: now) || calendar.isDate(end, inSameDayAs: now) {
            return "\(first) – \(timestamp(end, now: now, calendar: calendar))"
        }
        let sameMonth = calendar.isDate(start, equalTo: end, toGranularity: .month)
        let from = sameMonth ? String(calendar.component(.day, from: start)) : date(start, now: now, calendar: calendar)
        return "\(from) – \(date(end, now: now, calendar: calendar))"
    }

    private static func date(_ value: Date, now: Date, calendar: Calendar) -> String {
        let components = calendar.dateComponents([.year, .day], from: value)
        var englishCalendar = calendar
        englishCalendar.locale = Locale(identifier: "en_GB")
        let month = englishCalendar.shortMonthSymbols[calendar.component(.month, from: value) - 1]
        let year = components.year ?? 0
        return "\(components.day ?? 0) \(month)" + (year == calendar.component(.year, from: now) ? "" : " \(year)")
    }

    private static func clock(_ value: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.hour, .minute, .second], from: value)
        return String(format: "%02d:%02d:%02d", parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0)
    }
}

struct AccessLogLane: View {
    let row: AccessLogTimeline.Row
    let showOrder: Bool
    let selecting: Bool
    let selectionCount: Int
    let focused: Bool
    let halo: Color
    let showsBranchLane: Bool
    let dimmed: Bool
    let railDimmed: Bool
    @State private var hovering = false
    let activate: () -> Void

    private let mainX: CGFloat = 12
    private let branchX: CGFloat = 36
    /// Column shared by call-order numbers and (rotated) gap durations.
    /// A gap row is never an expanded member, so it never carries an order
    /// number and the two labels never collide in this column.
    private let orderX: CGFloat = 54

    private var tint: Color {
        if selectionCount > 0 || (focused && row.group != nil) { return .accentColor }
        if row.group == nil && row.call.kind == .pair {
            return row.call.outcome == .ok ? .green : .red
        }
        return .secondary
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Path { path in
                if row.railAbove {
                    path.move(to: CGPoint(x: branchX, y: 0))
                    path.addLine(to: CGPoint(x: branchX, y: row.expanded ? 7 : 15))
                }
                if row.railBelow {
                    path.move(to: CGPoint(x: branchX, y: row.expanded ? 23 : 15))
                    path.addLine(to: CGPoint(x: branchX, y: 30))
                }
                if row.expanded && row.isAnchor {
                    path.move(to: CGPoint(x: mainX + 11, y: 15))
                    path.addLine(to: CGPoint(x: branchX - 8, y: 15))
                }
            }
            .stroke(Color.accentColor.opacity(railDimmed ? 0.16 : 0.4), lineWidth: 1)
            .accessibilityHidden(true)

            if row.expanded && row.isAnchor {
                if selecting {
                    Circle().strokeBorder(tint, lineWidth: 1).frame(width: 20, height: 20)
                        .position(x: mainX, y: 15)
                        .accessibilityHidden(true)
                } else {
                    nodeButton(icon: "minus", ring: true, label: "Collapse group")
                        .position(x: mainX, y: 15)
                }
            }

            if row.isSummary || selecting {
                let count = row.isSummary ? row.group?.calls.count ?? 1 : 1
                let icon = selecting && selectionCount > 0
                    ? (selectionCount == count ? "checkmark" : "minus")
                    : hovering ? (selecting ? "checkmark" : "plus") : row.call.kind.systemImage
                nodeButton(
                    icon: icon, ring: row.isSummary,
                    label: selecting ? "Select or deselect \(count) calls for agent" : "Expand group of \(count) calls"
                )
                .position(x: row.expanded ? branchX : mainX, y: 15)
            } else {
                node(icon: row.call.kind.systemImage, ring: false)
                    .position(x: row.expanded ? branchX : mainX, y: 15)
                    .accessibilityHidden(true)
            }
            if showOrder, let order = row.order {
                Text("\(order)").font(.system(size: 8).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .position(x: orderX, y: 15)
                    .accessibilityLabel("Call \(order)")
            }
            if showOrder, let gap = row.gapDuration,
               let duration = AccessLogFormat.compactDuration(seconds: gap) {
                // Rotated 90° so the duration runs along the lane line in
                // the order column instead of needing its own wide column.
                Text(duration)
                    .font(.system(size: 8).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(90))
                    .position(x: orderX, y: 15)
                    .accessibilityLabel("\(duration) between calls")
            }
        }
        // 62pt fits the order column (54) plus the rotated text thickness;
        // the horizontal gap column used to push the lane out to 84pt.
        .frame(width: showsBranchLane ? (showOrder ? 62 : 47) : 30, height: 30)
    }

    private func nodeButton(icon: String, ring: Bool, label: String) -> some View {
        Button(action: activate) { node(icon: icon, ring: ring) }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .accessibilityLabel(label)
            .help(label)
    }

    private func node(icon: String, ring: Bool) -> some View {
        ZStack {
            if ring {
                Circle().strokeBorder(tint, style: StrokeStyle(
                    lineWidth: 1, dash: row.group?.isRepeated == true ? [2, 2] : []
                )).frame(width: 23, height: 23)
            }
            Image(systemName: icon)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.white)
                .offset(y: icon == "envelope.open" ? -0.7 : 0)
                .frame(width: 16, height: 16)
                .background(tint, in: Circle())
        }
        .frame(width: 24, height: 28)
        .opacity(dimmed ? 0.48 : 1)
        .contentShape(Rectangle())
        .overlay(alignment: .topTrailing) {
            if row.isSummary, let group = row.group {
                Text("\(group.calls.count)")
                    .font(.system(size: 8, weight: .semibold).monospacedDigit())
                    .padding(.horizontal, 3)
                    .frame(minWidth: 12, minHeight: 12)
                    .foregroundStyle(.white)
                    .background(tint, in: Capsule())
                    .padding(1)
                    .background(halo, in: Capsule())
                    .offset(x: 5, y: 0)
                    .allowsHitTesting(false)
            }
        }
    }
}

struct AccessLogTiming: View {
    let label: String
    let duration: TimeInterval?

    var body: some View {
        HStack(spacing: 5) {
            // Full timestamp/range always prints (e.g.
            // "15 Dec, 08:48:03 – 09:03:33"); the row's request/response
            // text truncates before the date does.
            Text(label).lineLimit(1).help(label)
            Text(AccessLogFormat.compactDuration(seconds: duration) ?? "—")
                .frame(width: 29, alignment: .trailing)
                .help(duration.map { "\($0.formatted()) seconds" } ?? "Duration unavailable")
        }
        .font(.caption2.monospacedDigit())
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: true, vertical: false)
    }
}

struct AccessLogOutcomePill: View {
    let outcome: AccessLogBadge

    var body: some View {
        Text(outcome.title)
            .font(.caption2.weight(.medium))
            .foregroundStyle(outcome.color)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(outcome.color.opacity(0.12), in: Capsule())
            .help(outcome.title)
    }
}

struct AccessLogGroupRow: View {
    let group: AccessLogGroup
    let accounts: [DetectedAccount]
    let focused: Bool
    let halo: Color

    var body: some View {
        HStack(spacing: 5) {
            AgentGlyph(name: group.calls[0].agentName, size: 13)
            ViewThatFits(in: .horizontal) {
                sequence
                EmptyView()
            }
            AccessLogIdentifiers(entries: group.calls, accounts: accounts)
            if group.isRepeated {
                Text(group.resultSummary).font(.caption).lineLimit(1)
                    .help("Sum of returned counts. The same message can appear in more than one call.")
            } else if let outcome = group.outcome {
                AccessLogOutcomePill(outcome: outcome).layoutPriority(1)
            }
            Spacer(minLength: 2)
            AccessLogTiming(label: AccessLogTime.range(group.start, group.end), duration: group.duration)
                .layoutPriority(2)
        }
        .fontWeight(focused ? .semibold : .regular)
    }

    private var sequence: some View {
        let runs = group.runs
        return HStack(spacing: 4) {
            ForEach(runs.indices, id: \.self) { index in
                if index > 0 {
                    Image(systemName: "arrow.right").font(.system(size: 7)).foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                runBadge(runs[index])
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func runBadge(_ run: AccessLogGroup.Run) -> some View {
        let outcomes = run.outcomes.reduce(into: [AccessLogBadge]()) {
            if !$0.contains($1) { $0.append($1) }
        }
        return AuditKindBadge(kind: run.kind, compact: true)
            .overlay(alignment: .topTrailing) {
                if run.calls.count > 1 {
                    HStack(spacing: -2) {
                        Text("\(run.calls.count)")
                            .font(.system(size: 8, weight: .semibold))
                            .padding(.horizontal, 3)
                            .frame(minWidth: 12, minHeight: 12)
                            .foregroundStyle(.white)
                            .background(outcomes.count == 1 && outcomes[0] != .unknown ? outcomes[0].color : .gray, in: Capsule())
                            .padding(1)
                            .background(halo, in: Capsule())
                        ForEach(outcomes.count > 1 ? outcomes.filter { $0 != .unknown } : [], id: \.self) { outcome in
                            Image(systemName: outcome.icon)
                                .font(.system(size: 6, weight: .bold))
                                .frame(width: 11, height: 11)
                                .foregroundStyle(.white)
                                .background(outcome.color, in: Circle())
                                .padding(1)
                                .background(halo, in: Circle())
                        }
                    }
                    .offset(x: 4, y: -6)
                }
            }
            .padding(.trailing, outcomes.count > 1 ? CGFloat(outcomes.count * 6) : run.calls.count > 1 ? 4 : 0)
            .help(([run.kind.badgeTitle, "\(run.calls.count) calls"] + outcomes.map(\.title)).joined(separator: " · "))
    }
}

/// Compact silhouettes for the Access Log's focus modes.
struct AccessLogModeIcon: View {
    let mode: AccessLogMode

    var body: some View {
        Canvas { context, size in
            let sx = size.width / 24
            let sy = size.height / 24
            context.scaleBy(x: sx, y: sy)
            if mode == .zen {
                context.fill(Path(ellipseIn: CGRect(x: 8.5, y: 1, width: 6, height: 4.5)), with: .foreground)
                var upper = Path()
                upper.move(to: CGPoint(x: 7, y: 6.5))
                upper.addCurve(to: CGPoint(x: 18, y: 9.5), control1: CGPoint(x: 9, y: 7.5), control2: CGPoint(x: 17, y: 7))
                upper.addCurve(to: CGPoint(x: 5.5, y: 10), control1: CGPoint(x: 18, y: 12), control2: CGPoint(x: 5, y: 11.5))
                upper.addQuadCurve(to: CGPoint(x: 7, y: 6.5), control: CGPoint(x: 5.5, y: 8))
                context.fill(upper, with: .foreground)
                var middle = Path()
                middle.move(to: CGPoint(x: 5, y: 11.5))
                middle.addCurve(to: CGPoint(x: 21, y: 15), control1: CGPoint(x: 10, y: 13.5), control2: CGPoint(x: 16, y: 11))
                middle.addCurve(to: CGPoint(x: 4, y: 17), control1: CGPoint(x: 20, y: 18), control2: CGPoint(x: 5, y: 19))
                middle.addQuadCurve(to: CGPoint(x: 5, y: 11.5), control: CGPoint(x: 2, y: 14))
                context.fill(middle, with: .foreground)
                var base = Path()
                base.move(to: CGPoint(x: 5, y: 18))
                base.addCurve(to: CGPoint(x: 23, y: 20.5), control1: CGPoint(x: 11, y: 19.5), control2: CGPoint(x: 17, y: 17))
                base.addCurve(to: CGPoint(x: 1, y: 21), control1: CGPoint(x: 23, y: 24), control2: CGPoint(x: 5, y: 24))
                base.addQuadCurve(to: CGPoint(x: 5, y: 18), control: CGPoint(x: 0, y: 19.5))
                context.fill(base, with: .foreground)
            } else if mode == .monk {
                context.fill(Path(ellipseIn: CGRect(x: 9, y: 1, width: 6, height: 6)), with: .foreground)
                var torso = Path()
                torso.move(to: CGPoint(x: 8, y: 8))
                torso.addQuadCurve(to: CGPoint(x: 4.5, y: 16), control: CGPoint(x: 5.5, y: 8))
                torso.addQuadCurve(to: CGPoint(x: 10, y: 18), control: CGPoint(x: 4, y: 18))
                torso.addLine(to: CGPoint(x: 14, y: 18))
                torso.addQuadCurve(to: CGPoint(x: 19.5, y: 16), control: CGPoint(x: 20, y: 18))
                torso.addQuadCurve(to: CGPoint(x: 16, y: 8), control: CGPoint(x: 18.5, y: 8))
                torso.closeSubpath()
                context.fill(torso, with: .foreground)
                context.fill(Path(ellipseIn: CGRect(x: 2, y: 18, width: 20, height: 5)), with: .foreground)
                var fold = Path()
                fold.move(to: CGPoint(x: 15.5, y: 8.5))
                fold.addQuadCurve(to: CGPoint(x: 8, y: 16.5), control: CGPoint(x: 13, y: 14))
                context.stroke(fold, with: .color(Color(nsColor: .windowBackgroundColor)), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
            }
        }
    }
}

private struct AccessLogIdentifier: Identifiable {
    let label: String
    let value: String
    let symbol: String
    var id: String { label + ":" + value }
}

struct AccessLogIdentifiers: View {
    let entries: [AuditEntry]
    let accounts: [DetectedAccount]

    private var identifiers: [AccessLogIdentifier] {
        var result: [AccessLogIdentifier] = []
        func add(_ label: String, _ value: String?, _ symbol: String) {
            guard let value, !value.isEmpty else { return }
            let candidate = AccessLogIdentifier(label: label, value: value, symbol: symbol)
            if !result.contains(where: { $0.label == label }) { result.append(candidate) }
        }
        for entry in entries {
            let request = AccessLogFormat.jsonObject(entry.requestSummary) ?? [:]
            let response = AccessLogFormat.jsonObject(entry.responseSummary) ?? [:]
            func value(_ key: String) -> String? { request[key] as? String ?? response[key] as? String }
            add("Account", value("accountID") ?? entry.messages.first?.accountID, "person.crop.rectangle")
            if entry.kind == .get || entry.kind == .getAttachment {
                add("Message", value("id") ?? value("messageID") ?? entry.messages.first?.id, "envelope")
            }
            add("Ask", value("askId"), "person.badge.clock")
            let revisionID = (request["revises"] as? [String: Any])?["proposalId"] as? String
            add("Proposal", value("proposalId") ?? revisionID, "paperplane")
        }
        return result
    }

    var body: some View {
        HStack(spacing: 3) {
            ForEach(identifiers) { item in
                HStack(spacing: 2) {
                    if item.label == "Account", let account = accounts.first(where: { $0.id.caseInsensitiveCompare(item.value) == .orderedSame }),
                       let email = account.email, let at = email.firstIndex(of: "@"), at != email.startIndex {
                        AccessLogProviderIcon(domain: String(email[email.index(after: at)...]).lowercased())
                        Text(String(email[..<at]))
                            .font(.caption2)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: 80, alignment: .leading)
                    } else {
                        Image(systemName: item.symbol)
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                        AccessLogIdenticon(value: item.value)
                            .frame(width: 13, height: 13)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(accessibilityLabel(item))
                .help(accessibilityLabel(item))
            }
        }
        .fixedSize()
    }

    private func accessibilityLabel(_ item: AccessLogIdentifier) -> String {
        if item.label == "Account", let email = accounts.first(where: { $0.id.caseInsensitiveCompare(item.value) == .orderedSame })?.email, !email.isEmpty {
            return "Account · \(email) · \(item.value)"
        }
        return "\(item.label) ID \(item.value)"
    }
}

private struct AccessLogProviderIcon: View {
    let domain: String

    var body: some View {
        if domain == "gmail.com" || domain == "googlemail.com" {
            Canvas { context, size in
                context.scaleBy(x: size.width / 14, y: size.height / 14)
                let points = [CGPoint(x: 1, y: 12), CGPoint(x: 1, y: 2), CGPoint(x: 7, y: 7), CGPoint(x: 13, y: 2), CGPoint(x: 13, y: 12)]
                let colors: [Color] = [.blue, .red, .red, .green]
                for index in 0..<4 {
                    var line = Path()
                    line.move(to: points[index])
                    line.addLine(to: points[index + 1])
                    context.stroke(line, with: .color(colors[index]), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
                }
            }
            .frame(width: 9, height: 9)
            .frame(width: 14, height: 14)
            .background(.white, in: Circle())
            .overlay(Circle().strokeBorder(Color.gray.opacity(0.45), lineWidth: 0.6))
            .accessibilityHidden(true)
        } else if domain == "yahoo.com" || domain.hasSuffix(".yahoo.com") || domain.hasPrefix("yahoo.") {
            Text("y!").font(.system(size: 11, weight: .heavy).italic()).tracking(-1)
                .foregroundStyle(Color(red: 0.35, green: 0.18, blue: 0.68))
                .frame(width: 14, height: 14)
                .background(.white, in: Circle())
            .overlay(Circle().strokeBorder(Color.gray.opacity(0.45), lineWidth: 0.6))
                .accessibilityHidden(true)
        } else {
            Image(systemName: "envelope.fill").font(.system(size: 10)).foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
    }
}

struct AccessLogIdenticon: View {
    let value: String

    var body: some View {
        let hash = value.lowercased().utf8.reduce(UInt32(2166136261)) { ($0 ^ UInt32($1)) &* 16777619 }
        let color = Color(hue: Double(hash % 360) / 360, saturation: 0.55, brightness: 0.65)
        Canvas { context, size in
            let cell = size.width / 5
            for y in 0..<5 {
                for x in 0..<5 where (hash >> UInt32(y * 3 + min(x, 4 - x))) & 1 == 1 {
                    context.fill(Path(CGRect(x: CGFloat(x) * cell, y: CGFloat(y) * cell, width: cell, height: size.height / 5)), with: .color(color))
                }
            }
        }
        .background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 2))
        .clipShape(RoundedRectangle(cornerRadius: 2))
        .accessibilityHidden(true)
    }
}
