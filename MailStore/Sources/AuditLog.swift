import Foundation

public enum AuditKind: String, Codable, Equatable, Hashable, Sendable {
    case pair
    case search
    case list
    case listNew
    case listAccounts
    case get
    case getAttachment = "get_attachment"
    case openInMail = "open_in_mail"
    case proposeSend = "propose_send"
    case awaitProposeSend = "await_propose_send"
    case awaitAsk = "await_ask"
    case listSecrets = "list_secrets"
    case createDraft
    case updateDraft
    case updateIndex
    case status
    case setSource = "set_source"
    case revoke
}

public enum AuditOutcome: Equatable, Sendable {
    case ok
    case error(String)
}

public enum AuditBodyAccess: String, Codable, Equatable, Hashable, Sendable {
    case granted
    case notGranted = "not_granted"
    case notAvailable = "not_available"
    case sanitized
    case withheldConfidential = "withheld_confidential"
}

/// One leak-guard hit recorded for the Access Log (human-facing).
public struct AuditLeakDetection: Equatable, Hashable, Codable, Sendable {
    public enum Field: String, Codable, Sendable {
        case subject
        case body
    }

    public enum Disposition: String, Codable, Sendable {
        case redacted
        case replaced
        case withheld
    }

    public let field: Field
    public let label: String
    public let disposition: Disposition
    public let discloseToAgent: Bool
    /// Matched substring from the original field.
    public let original: String
    /// Replacement text when disposition is `.replaced`; empty otherwise.
    public let replacement: String
    /// 1-based line in the original body for body hits; `nil` for subject / legacy rows.
    public let line: Int?

    public init(
        field: Field,
        label: String,
        disposition: Disposition,
        discloseToAgent: Bool,
        original: String = "",
        replacement: String = "",
        line: Int? = nil
    ) {
        self.field = field
        self.label = label
        self.disposition = disposition
        self.discloseToAgent = discloseToAgent
        self.original = original
        self.replacement = replacement
        self.line = line
    }

    /// 1-based line of `offset` in `text` (Character indices; `\n` newlines). Empty prefix → 1.
    public static func lineNumber(in text: String, atCharacterOffset offset: Int) -> Int {
        guard !text.isEmpty else { return 1 }
        let clamped = min(max(0, offset), text.count)
        if clamped == 0 { return 1 }
        let end = text.index(text.startIndex, offsetBy: clamped)
        let prefix = text[text.startIndex..<end]
        return prefix.reduce(1) { partial, char in
            char == "\n" ? partial + 1 : partial
        }
    }

    public static func from(
        subject: SanitizedField?,
        body: SanitizedField?
    ) -> [AuditLeakDetection]? {
        var out: [AuditLeakDetection] = []
        if let subject {
            out.append(contentsOf: from(field: .subject, sanitized: subject))
        }
        if let body {
            out.append(contentsOf: from(field: .body, sanitized: body))
        }
        return out.isEmpty ? nil : out
    }

    private static func from(field: Field, sanitized: SanitizedField) -> [AuditLeakDetection] {
        let withheld = sanitized.access == .withheldConfidential
        return sanitized.hitSpans.compactMap { hit in
            guard let originalPart = substring(sanitized.original, start: hit.start, end: hit.end)
            else { return nil }
            let disposition: Disposition
            let replacement: String
            if withheld {
                disposition = .withheld
                replacement = ""
            } else if hit.action == .replace {
                disposition = .replaced
                replacement = hit.actionValue
            } else {
                disposition = .redacted
                replacement = ""
            }
            let line: Int? =
                field == .body
                ? lineNumber(in: sanitized.original, atCharacterOffset: hit.start)
                : nil
            return AuditLeakDetection(
                field: field,
                label: hit.label,
                disposition: disposition,
                discloseToAgent: hit.discloseToAgent,
                original: originalPart,
                replacement: replacement,
                line: line
            )
        }
    }

    private static func substring(_ text: String, start: Int, end: Int) -> String? {
        guard start >= 0, end >= start, end <= text.count else { return nil }
        let lower = text.index(text.startIndex, offsetBy: start)
        let upper = text.index(text.startIndex, offsetBy: end)
        return String(text[lower..<upper])
    }
}

extension AuditLeakDetection {
    enum CodingKeys: String, CodingKey {
        case field, label, disposition, discloseToAgent, original, replacement, line
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        field = try container.decode(Field.self, forKey: .field)
        label = try container.decode(String.self, forKey: .label)
        disposition = try container.decode(Disposition.self, forKey: .disposition)
        discloseToAgent = try container.decode(Bool.self, forKey: .discloseToAgent)
        original = try container.decodeIfPresent(String.self, forKey: .original) ?? label
        replacement = try container.decodeIfPresent(String.self, forKey: .replacement) ?? ""
        line = try container.decodeIfPresent(Int.self, forKey: .line)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(field, forKey: .field)
        try container.encode(label, forKey: .label)
        try container.encode(disposition, forKey: .disposition)
        try container.encode(discloseToAgent, forKey: .discloseToAgent)
        try container.encode(original, forKey: .original)
        try container.encode(replacement, forKey: .replacement)
        try container.encodeIfPresent(line, forKey: .line)
    }
}

public struct AuditRetention: Equatable, Sendable {
    public var maxAge: TimeInterval?
    public var maxCount: Int?
    public var maxBytes: Int?

    public static let unlimited = AuditRetention()

    public init(
        maxAge: TimeInterval? = nil,
        maxCount: Int? = nil,
        maxBytes: Int? = nil
    ) {
        self.maxAge = Self.positive(maxAge)
        self.maxCount = Self.positive(maxCount)
        self.maxBytes = Self.positive(maxBytes)
    }

    private static func positive(_ value: TimeInterval?) -> TimeInterval? {
        guard let value, value > 0 else { return nil }
        return value
    }

    private static func positive(_ value: Int?) -> Int? {
        guard let value, value > 0 else { return nil }
        return value
    }
}

public struct AuditMessageRef: Equatable, Hashable, Sendable {
    public static let bodySnippetCap = 280

    public let accountID: String
    public let placement: String
    public let id: String
    public let subject: String
    public let from: String
    public let to: String
    public let cc: String
    public let date: String
    public let bodySnippet: String
    public let subjectAccess: AuditBodyAccess?
    public let bodyAccess: AuditBodyAccess
    public let subjectOriginal: String?
    public let bodyOriginal: String?
    public let sanitizedRules: [String]?
    public let stealth: Bool?
    public let leakDetections: [AuditLeakDetection]?
    public let fields: GrantFields
    public let attachments: [MailAttachment]
    /// Effectful Pass/Block applications for this message (audit-only).
    public let appliedRules: [AppliedGrantRule]?
    /// Fields the user Allowed on an Ask prompt for this get (Access Log tint).
    public let conditionalFields: GrantFields?
    /// Fields the user Blocked on an Ask prompt for this get (Access Log tint).
    public let conditionalBlockedFields: GrantFields?
    /// Ask fields reused from Remember Ask (subset of allow ∪ block; Access Log clock chip).
    public let conditionalCachedFields: GrantFields?
    /// From agent list/get payloads (`isPartial`); false when older logs omit it.
    public let isPartial: Bool

    public init(
        accountID: String,
        placement: String,
        id: String,
        subject: String,
        from: String,
        date: String,
        to: String = "",
        cc: String = "",
        bodySnippet: String = "",
        subjectAccess: AuditBodyAccess? = nil,
        bodyAccess: AuditBodyAccess = .notAvailable,
        subjectOriginal: String? = nil,
        bodyOriginal: String? = nil,
        sanitizedRules: [String]? = nil,
        stealth: Bool? = nil,
        leakDetections: [AuditLeakDetection]? = nil,
        fields: GrantFields = .headersOnly,
        attachments: [MailAttachment] = [],
        appliedRules: [AppliedGrantRule]? = nil,
        conditionalFields: GrantFields? = nil,
        conditionalBlockedFields: GrantFields? = nil,
        conditionalCachedFields: GrantFields? = nil,
        isPartial: Bool = false
    ) {
        self.accountID = accountID
        self.placement = placement
        self.id = id
        self.subject = subject
        self.from = from
        self.to = to
        self.cc = cc
        self.date = date
        self.bodySnippet = bodySnippet
        self.subjectAccess = subjectAccess
        self.bodyAccess = bodyAccess
        self.subjectOriginal = subjectOriginal
        self.bodyOriginal = bodyOriginal
        self.sanitizedRules = sanitizedRules
        self.stealth = stealth
        self.leakDetections = leakDetections
        self.fields = fields
        self.attachments = attachments
        self.appliedRules = appliedRules.flatMap { $0.isEmpty ? nil : $0 }
        let confirmed = conditionalFields ?? .none
        self.conditionalFields = confirmed.hasAnyGranted ? confirmed : nil
        let blocked = conditionalBlockedFields ?? .none
        self.conditionalBlockedFields = blocked.hasAnyGranted ? blocked : nil
        let cached = conditionalCachedFields ?? .none
        self.conditionalCachedFields = cached.hasAnyGranted ? cached : nil
        self.isPartial = isPartial
    }

    /// Fields Allowed via Ask for badge tinting (empty when none).
    public var conditionalConfirmedFields: GrantFields {
        conditionalFields ?? .none
    }

    /// Fields Blocked via Ask for badge tinting (empty when none).
    public var conditionalUserBlockedFields: GrantFields {
        conditionalBlockedFields ?? .none
    }

    /// Fields decided via Remember Ask reuse (empty when none / older logs).
    public var conditionalRememberedFields: GrantFields {
        conditionalCachedFields ?? .none
    }

    public var rowID: String { "\(accountID)/\(placement)/\(id)" }

    public var passApplicationCount: Int {
        (appliedRules ?? []).filter { $0.polarity == .pass }.count
    }

    public var blockApplicationCount: Int {
        (appliedRules ?? []).filter { $0.polarity == .block }.count
    }

    /// Union of field deltas from effectful Pass applications.
    public var passRevealedFields: GrantFields {
        (appliedRules ?? [])
            .filter { $0.polarity == .pass }
            .reduce(GrantFields.none) { $0.unioning($1.fields) }
    }

    /// Union of field deltas from effectful Block applications.
    public var blockWithheldFields: GrantFields {
        (appliedRules ?? [])
            .filter { $0.polarity == .block }
            .reduce(GrantFields.none) { $0.unioning($1.fields) }
    }

    /// Mark for a field touched by an applied rule. Block wins when both touched it.
    public func appliedRuleMark(
        for keyPath: KeyPath<GrantFields, Bool>
    ) -> AppliedGrantRule? {
        let rules = appliedRules ?? []
        if let block = rules.first(where: {
            $0.polarity == .block && $0.fields[keyPath: keyPath]
        }) {
            return block
        }
        return rules.first(where: {
            $0.polarity == .pass && $0.fields[keyPath: keyPath]
        })
    }

    /// Count of leak-guard parts for list badges. Prefers recorded hits; falls back for older logs.
    public var leakDetectionCount: Int {
        if let leakDetections, !leakDetections.isEmpty {
            return leakDetections.count
        }
        if let sanitizedRules, !sanitizedRules.isEmpty {
            return sanitizedRules.count
        }
        if stealth == true
            || subjectAccess == .sanitized
            || subjectAccess == .withheldConfidential
            || bodyAccess == .sanitized
            || bodyAccess == .withheldConfidential
        {
            return 1
        }
        return 0
    }

    /// Rows shown in Access Log detail (recorded hits, or a legacy proxy from rule labels).
    public var displayLeakDetections: [AuditLeakDetection] {
        if let leakDetections, !leakDetections.isEmpty {
            return leakDetections
        }
        guard leakDetectionCount > 0 else { return [] }
        let withheldSubject = subjectAccess == .withheldConfidential
        let withheldBody = bodyAccess == .withheldConfidential
        let disposition: AuditLeakDetection.Disposition
        if withheldSubject || withheldBody {
            disposition = .withheld
        } else if stealth == true {
            disposition = .replaced
        } else {
            disposition = .redacted
        }
        let field: AuditLeakDetection.Field =
            (bodyAccess == .sanitized || bodyAccess == .withheldConfidential || stealth == true
                || bodyOriginal != nil)
                ? .body
                : .subject
        let originalForField: String = {
            switch field {
            case .body:
                return bodyOriginal ?? ""
            case .subject:
                return subjectOriginal ?? ""
            }
        }()
        let deliveredForField: String = {
            switch field {
            case .body:
                return bodySnippet
            case .subject:
                return subject
            }
        }()
        let label = sanitizedRules?.first
            ?? (stealth == true ? "Stealth replace" : "Sensitive content")
        // Older logs often lack per-span hits; avoid fake A → A rows when snippet == original.
        let originalsMatchDelivered =
            !originalForField.isEmpty && originalForField == deliveredForField
        if originalsMatchDelivered || (originalForField.isEmpty && deliveredForField.isEmpty) {
            return [
                AuditLeakDetection(
                    field: field,
                    label: label,
                    disposition: disposition,
                    discloseToAgent: stealth != true,
                    original: "Hit details not retained in this log entry",
                    replacement: disposition == .replaced ? "re-fetch message to record spans" : ""
                )
            ]
        }
        if let sanitizedRules, !sanitizedRules.isEmpty {
            return sanitizedRules.map {
                AuditLeakDetection(
                    field: field,
                    label: $0,
                    disposition: disposition,
                    discloseToAgent: stealth != true,
                    original: previewSpan(originalForField, fallback: $0),
                    replacement: disposition == .replaced
                        ? previewSpan(deliveredForField, fallback: "…")
                        : ""
                )
            }
        }
        return [
            AuditLeakDetection(
                field: field,
                label: label,
                disposition: disposition,
                discloseToAgent: stealth != true,
                original: previewSpan(
                    originalForField,
                    fallback: stealth == true ? "Stealth replace" : "Sensitive content"
                ),
                replacement: disposition == .replaced
                    ? previewSpan(deliveredForField, fallback: "…")
                    : ""
            )
        ]
    }

    private static func previewSpan(_ text: String, fallback: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fallback }
        if let firstLine = trimmed.split(whereSeparator: \.isNewline).first {
            let line = String(firstLine)
            if line.count > 80 {
                return String(line.prefix(80)) + "…"
            }
            return line
        }
        return fallback
    }

    private func previewSpan(_ text: String, fallback: String) -> String {
        Self.previewSpan(text, fallback: fallback)
    }

    public var attachmentNamesDetail: String {
        if attachments.isEmpty { return "none in this response" }
        return attachments.map { "\($0.filename) · \($0.sizeLabel)" }.joined(separator: ", ")
    }
}

public struct AuditPlacementRef: Equatable, Hashable, Codable, Sendable {
    public let accountID: String
    public let placement: String

    public init(accountID: String, placement: String) {
        self.accountID = accountID
        self.placement = placement
    }

    public var rowID: String { "\(accountID)/\(placement)" }
}

enum AuditRequestContext {
    @TaskLocal static var id: String?
}

public struct AuditEntry: Equatable, Sendable, Identifiable {
    public let id: String
    public let requestID: String?
    public let kind: AuditKind
    public let agentID: String
    public let agentName: String
    public let detail: String
    public let at: Date
    public let finishedAt: Date?
    public let requestSummary: String
    public let responseSummary: String
    public let messages: [AuditMessageRef]
    public let placements: [AuditPlacementRef]
    public let outcome: AuditOutcome

    public init(
        id: String = UUID().uuidString,
        kind: AuditKind,
        agentID: String,
        agentName: String,
        detail: String = "",
        at: Date = Date(),
        finishedAt: Date? = nil,
        requestSummary: String = "",
        responseSummary: String = "",
        messages: [AuditMessageRef] = [],
        placements: [AuditPlacementRef] = [],
        outcome: AuditOutcome = .ok,
        requestID: String? = nil
    ) {
        self.id = id
        self.requestID = requestID ?? AuditRequestContext.id
        self.kind = kind
        self.agentID = agentID
        self.agentName = agentName
        self.detail = detail
        self.at = at
        self.finishedAt = finishedAt
        self.requestSummary = requestSummary
        self.responseSummary = responseSummary
        self.messages = messages
        self.placements = placements
        self.outcome = outcome
    }

    public var duration: TimeInterval? {
        guard let finishedAt else { return nil }
        return finishedAt.timeIntervalSince(at)
    }

    func withSummaries(request: String, response: String) -> AuditEntry {
        AuditEntry(
            id: id,
            kind: kind,
            agentID: agentID,
            agentName: agentName,
            detail: detail,
            at: at,
            finishedAt: finishedAt,
            requestSummary: request,
            responseSummary: response,
            messages: messages,
            placements: placements,
            outcome: outcome,
            requestID: requestID
        )
    }
}

public final class AuditLog: @unchecked Sendable {
    public static let messageRefCap = 25

    private var retention: AuditRetention
    public var policy: AuditRetention {
        get { lock.withLock { retention } }
        set { lock.withLock { retention = newValue } }
    }
    private let fileURL: URL?
    private var storage: [AuditEntry] = []
    private let lock = NSLock()
    /// Fired after each mutation (any thread). Bridge uses this to bump UI revision.
    public var onChange: (@Sendable () -> Void)?

    public init(fileURL: URL? = nil, policy: AuditRetention = .unlimited) {
        self.fileURL = fileURL
        self.retention = policy
        lock.lock()
        loadLocked()
        let trimmed = Self.trimmed(storage, policy: policy, now: Date())
        let changed = trimmed != storage
        storage = trimmed
        lock.unlock()
        if changed {
            persist()
        }
    }

    public func append(_ entry: AuditEntry) {
        mutate { storage in
            storage.append(entry)
        }
    }

    /// Update the row emitted by this invocation, even if other calls have logged since.
    func updateRequest(id: String, kind: AuditKind, request: String, response: String) {
        mutate { storage in
            guard let index = storage.lastIndex(where: { $0.requestID == id && $0.kind == kind })
            else { return }
            storage[index] = storage[index].withSummaries(request: request, response: response)
        }
    }

    public func removeAll() {
        mutate { storage in
            storage.removeAll()
        }
    }

    public func removeOlderThan(_ date: Date) {
        mutate { storage in
            storage.removeAll { $0.at < date }
        }
    }

    public func applyRetention(now: Date = Date()) {
        mutate(now: now) { _ in }
    }

    public func entries() -> [AuditEntry] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    public func byteCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        if storage.isEmpty { return 0 }
        return (try? Self.encode(storage).count) ?? 0
    }

    private func mutate(now: Date = Date(), _ body: (inout [AuditEntry]) -> Void) {
        lock.lock()
        let before = storage
        body(&storage)
        storage = Self.trimmed(storage, policy: retention, now: now)
        let changed = storage != before
        if changed { persist(storage) }
        lock.unlock()
        if changed { onChange?() }
    }

    private func loadLocked() {
        guard
            let fileURL,
            let data = try? Data(contentsOf: fileURL),
            let file = try? Self.decoder().decode(AuditLogFile.self, from: data)
        else { return }
        storage = file.entries
    }

    private func persist() {
        lock.lock()
        let snapshot = storage
        lock.unlock()
        persist(snapshot)
    }

    private func persist(_ entries: [AuditEntry]) {
        guard let fileURL else { return }
        if entries.isEmpty {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try OwnerOnlyFile.write(Self.encode(entries), to: fileURL)
        } catch {
            // Keep the in-memory log; disk is best-effort.
        }
    }

    static func trimmed(
        _ entries: [AuditEntry],
        policy: AuditRetention,
        now: Date
    ) -> [AuditEntry] {
        var kept = entries
        if let maxAge = policy.maxAge {
            let cutoff = now.addingTimeInterval(-maxAge)
            kept.removeAll { $0.at < cutoff }
        }
        if let maxCount = policy.maxCount, kept.count > maxCount {
            kept = Array(kept.suffix(maxCount))
        }
        if let maxBytes = policy.maxBytes {
            var encoded = (try? encode(kept)) ?? Data()
            while kept.count > 1, encoded.count > maxBytes {
                kept.removeFirst()
                encoded = (try? encode(kept)) ?? Data()
            }
        }
        return kept
    }

    private static func encode(_ entries: [AuditEntry]) throws -> Data {
        try encoder().encode(AuditLogFile(entries: entries))
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

private struct AuditLogFile: Codable {
    var entries: [AuditEntry]
}

extension AuditOutcome: Codable {
    enum CodingKeys: String, CodingKey {
        case type
        case message
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decodeIfPresent(String.self, forKey: .type) ?? "ok"
        if type == "error" {
            self = .error(try container.decodeIfPresent(String.self, forKey: .message) ?? "")
        } else {
            self = .ok
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .ok:
            try container.encode("ok", forKey: .type)
        case .error(let message):
            try container.encode("error", forKey: .type)
            try container.encode(message, forKey: .message)
        }
    }
}

extension AuditMessageRef: Codable {
    enum CodingKeys: String, CodingKey {
        case accountID, placement, id, subject, from, to, cc, date
        case bodySnippet, subjectAccess, bodyAccess, subjectOriginal, bodyOriginal
        case sanitizedRules, stealth, leakDetections, fields, attachments, appliedRules
        case conditionalFields, conditionalBlockedFields, conditionalCachedFields, isPartial
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        accountID = try container.decode(String.self, forKey: .accountID)
        placement = try container.decode(String.self, forKey: .placement)
        id = try container.decode(String.self, forKey: .id)
        subject = try container.decode(String.self, forKey: .subject)
        from = try container.decode(String.self, forKey: .from)
        date = try container.decode(String.self, forKey: .date)
        to = try container.decodeIfPresent(String.self, forKey: .to) ?? ""
        cc = try container.decodeIfPresent(String.self, forKey: .cc) ?? ""
        bodySnippet = try container.decodeIfPresent(String.self, forKey: .bodySnippet) ?? ""
        subjectAccess = try container.decodeIfPresent(AuditBodyAccess.self, forKey: .subjectAccess)
        bodyAccess = try container.decodeIfPresent(AuditBodyAccess.self, forKey: .bodyAccess)
            ?? .notAvailable
        subjectOriginal = try container.decodeIfPresent(String.self, forKey: .subjectOriginal)
        bodyOriginal = try container.decodeIfPresent(String.self, forKey: .bodyOriginal)
        sanitizedRules = try container.decodeIfPresent([String].self, forKey: .sanitizedRules)
        stealth = try container.decodeIfPresent(Bool.self, forKey: .stealth)
        leakDetections = try container.decodeIfPresent(
            [AuditLeakDetection].self,
            forKey: .leakDetections
        )
        fields = try container.decodeIfPresent(GrantFields.self, forKey: .fields) ?? .headersOnly
        attachments = try container.decodeIfPresent([MailAttachment].self, forKey: .attachments) ?? []
        let decodedRules = try container.decodeIfPresent(
            [AppliedGrantRule].self,
            forKey: .appliedRules
        )
        appliedRules = decodedRules.flatMap { $0.isEmpty ? nil : $0 }
        let decodedConditional = try container.decodeIfPresent(
            GrantFields.self,
            forKey: .conditionalFields
        )
        conditionalFields = decodedConditional.flatMap { $0.hasAnyGranted ? $0 : nil }
        let decodedBlocked = try container.decodeIfPresent(
            GrantFields.self,
            forKey: .conditionalBlockedFields
        )
        conditionalBlockedFields = decodedBlocked.flatMap { $0.hasAnyGranted ? $0 : nil }
        let decodedCached = try container.decodeIfPresent(
            GrantFields.self,
            forKey: .conditionalCachedFields
        )
        conditionalCachedFields = decodedCached.flatMap { $0.hasAnyGranted ? $0 : nil }
        isPartial = try container.decodeIfPresent(Bool.self, forKey: .isPartial) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(accountID, forKey: .accountID)
        try container.encode(placement, forKey: .placement)
        try container.encode(id, forKey: .id)
        try container.encode(subject, forKey: .subject)
        try container.encode(from, forKey: .from)
        try container.encode(to, forKey: .to)
        try container.encode(cc, forKey: .cc)
        try container.encode(date, forKey: .date)
        try container.encode(bodySnippet, forKey: .bodySnippet)
        try container.encodeIfPresent(subjectAccess, forKey: .subjectAccess)
        try container.encode(bodyAccess, forKey: .bodyAccess)
        try container.encodeIfPresent(subjectOriginal, forKey: .subjectOriginal)
        try container.encodeIfPresent(bodyOriginal, forKey: .bodyOriginal)
        try container.encodeIfPresent(sanitizedRules, forKey: .sanitizedRules)
        try container.encodeIfPresent(stealth, forKey: .stealth)
        try container.encodeIfPresent(leakDetections, forKey: .leakDetections)
        try container.encode(fields, forKey: .fields)
        try container.encode(attachments, forKey: .attachments)
        try container.encodeIfPresent(appliedRules, forKey: .appliedRules)
        try container.encodeIfPresent(conditionalFields, forKey: .conditionalFields)
        try container.encodeIfPresent(conditionalBlockedFields, forKey: .conditionalBlockedFields)
        try container.encodeIfPresent(conditionalCachedFields, forKey: .conditionalCachedFields)
        try container.encode(isPartial, forKey: .isPartial)
    }
}

extension AuditEntry: Codable {}

extension AuditMessageRef {
    public init(
        _ message: IndexedMessage,
        fields: GrantFields = .headersOnly,
        subjectSanitized: SanitizedField? = nil,
        appliedRules: [AppliedGrantRule]? = nil,
        conditionalFields: GrantFields? = nil,
        conditionalBlockedFields: GrantFields? = nil,
        conditionalCachedFields: GrantFields? = nil
    ) {
        let access: AuditBodyAccess
        let snippet: String
        if !fields.body {
            access = .notGranted
            snippet = ""
        } else if message.body.isEmpty {
            access = .notAvailable
            snippet = ""
        } else {
            access = .granted
            snippet = String(message.body.prefix(Self.bodySnippetCap))
        }
        let subjectAccess = subjectSanitized?.access.auditBodyAccess
        let subjectOriginal = subjectSanitized.flatMap { field in
            field.original != field.text ? field.original : nil
        }
        self.init(
            accountID: message.accountID,
            placement: message.placement,
            id: message.id,
            subject: fields.subject ? message.subject : "",
            from: fields.from ? message.from : "",
            date: fields.date ? message.date : "",
            to: fields.to ? message.to : "",
            cc: fields.cc ? message.cc : "",
            bodySnippet: snippet,
            subjectAccess: subjectAccess,
            bodyAccess: access,
            subjectOriginal: subjectOriginal,
            leakDetections: AuditLeakDetection.from(subject: subjectSanitized, body: nil),
            fields: fields,
            appliedRules: appliedRules,
            conditionalFields: conditionalFields,
            conditionalBlockedFields: conditionalBlockedFields,
            conditionalCachedFields: conditionalCachedFields,
            isPartial: message.isPartial
        )
    }

    public init(
        _ message: ReadMessage,
        fields: GrantFields = .headersOnly,
        subjectSanitized: SanitizedField? = nil,
        bodySanitized: SanitizedField? = nil,
        appliedRules: [AppliedGrantRule]? = nil,
        conditionalFields: GrantFields? = nil,
        conditionalBlockedFields: GrantFields? = nil,
        conditionalCachedFields: GrantFields? = nil
    ) {
        let bodyAuditAccess: AuditBodyAccess
        let snippet: String
        if let bodySanitized {
            bodyAuditAccess = bodySanitized.access.auditBodyAccess
            // Agent-facing text for preview; original stays in bodyOriginal.
            snippet = String(bodySanitized.text.prefix(Self.bodySnippetCap))
        } else {
            switch message.body {
            case .text(let text):
                if text.isEmpty {
                    bodyAuditAccess = .notAvailable
                    snippet = ""
                } else {
                    bodyAuditAccess = .granted
                    snippet = String(text.prefix(Self.bodySnippetCap))
                }
            case .notAvailable:
                bodyAuditAccess = .notAvailable
                snippet = ""
            case .notGranted:
                bodyAuditAccess = .notGranted
                snippet = ""
            }
        }
        let subjectAccess = subjectSanitized?.access.auditBodyAccess
        let subjectOriginal = subjectSanitized.flatMap { field in
            field.original != field.text ? field.original : nil
        }
        let bodyOriginal = bodySanitized.flatMap { field in
            field.original != field.text ? field.original : nil
        }
        let disclosed = Array(
            Set((subjectSanitized?.disclosedRules ?? []) + (bodySanitized?.disclosedRules ?? []))
        ).sorted()
        let stealth = (subjectSanitized?.stealth == true) || (bodySanitized?.stealth == true)
        self.init(
            accountID: message.accountID,
            placement: message.placement,
            id: message.id,
            subject: message.subject,
            from: message.from,
            date: message.date,
            to: message.to,
            cc: message.cc,
            bodySnippet: snippet,
            subjectAccess: subjectAccess,
            bodyAccess: bodyAuditAccess,
            subjectOriginal: subjectOriginal,
            bodyOriginal: bodyOriginal,
            sanitizedRules: disclosed.isEmpty ? nil : disclosed,
            stealth: stealth ? true : nil,
            leakDetections: AuditLeakDetection.from(
                subject: subjectSanitized,
                body: bodySanitized
            ),
            fields: fields,
            attachments: message.attachments,
            appliedRules: appliedRules,
            conditionalFields: conditionalFields,
            conditionalBlockedFields: conditionalBlockedFields,
            conditionalCachedFields: conditionalCachedFields,
            isPartial: message.isPartial
        )
    }
}
