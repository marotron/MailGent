import CryptoKit
import Foundation

public struct LoopbackMCPRequest: Sendable {
    public let method: String
    public let path: String
    public let headers: [String: String]
    public let body: Data

    public init(method: String, path: String, headers: [String: String], body: Data) {
        self.method = method
        self.path = path
        self.headers = headers
        self.body = body
    }

    public var bearerToken: String? {
        guard let value = headers.first(where: { $0.key.lowercased() == "authorization" })?.value
        else { return nil }
        let prefix = "Bearer "
        guard value.hasPrefix(prefix) else { return nil }
        return String(value.dropFirst(prefix.count))
    }
}

public struct LoopbackMCPResponse: Sendable {
    public let status: Int
    public let body: String
    public let headers: [String: String]

    public init(status: Int, body: String, headers: [String: String] = [:]) {
        self.status = status
        self.body = body
        self.headers = headers
    }
}

/// Thin JSON-RPC MCP surface over AgentReadAPI + DraftLedger (Streamable HTTP POST /mcp).
public struct LoopbackMCPServer {
    public let host: LoopbackHost

    public init(host: LoopbackHost) {
        self.host = host
    }

    /// Tests and single-shot hosts with a fixed gateway.
    public init(
        gateway: AgentReadAPI,
        ledger: DraftLedger = DraftLedger(),
        indexUpdater: (any IndexUpdating)? = nil,
        sourceController: (any MailSourceControlling)? = nil,
        appleMailOpener: (any AppleMailOpening)? = nil,
        agentMayOpenInMail: Bool = false,
        mailOutgoingSender: (any MailOutgoingSending)? = nil,
        agentMayProposeSend: Bool = false,
        proposeSendContextExperimental: Bool = false,
        revealAccountsWithNoPlacements: Bool = false,
        sendProposalPrompter: (@Sendable (SendProposal) async -> SendProposalDecision)? = nil
    ) {
        let box = LoopbackHost(
            pairing: gateway.pairing,
            audit: gateway.audit,
            grants: gateway.grants,
            ledger: ledger,
            pendingAsks: gateway.pendingAsks
        )
        box.setGateway(gateway, indexUpdater: indexUpdater ?? LocalIndexUpdater(index: gateway.read.index))
        box.setSourceController(sourceController)
        box.setAppleMailOpener(appleMailOpener)
        box.setAgentMayOpenInMail(agentMayOpenInMail)
        box.setMailOutgoingSender(mailOutgoingSender)
        box.setAgentMayProposeSend(agentMayProposeSend)
        box.setProposeSendContextExperimental(proposeSendContextExperimental)
        box.setRevealAccountsWithNoPlacements(revealAccountsWithNoPlacements)
        box.setSendProposalPrompter(sendProposalPrompter)
        box.setIndexState(
            LoopbackIndexSnapshot(
                phase: .ready,
                indexedSoFar: (try? gateway.read.freshness().indexedCount) ?? 0
            )
        )
        self.host = box
    }

    public func handle(_ request: LoopbackMCPRequest) async -> LoopbackMCPResponse {
        let path = request.path.split(separator: "?", maxSplits: 1).first.map(String.init) ?? request.path
        guard path == "/mcp" else {
            return LoopbackMCPResponse(status: 404, body: #"{"error":"not_found"}"#)
        }

        // Native clients omit Origin. MailGent does not serve browser-origin requests.
        guard !request.headers.keys.contains(where: { $0.lowercased() == "origin" }) else {
            return LoopbackMCPResponse(status: 403, body: #"{"error":"forbidden_origin"}"#)
        }

        if request.method.uppercased() == "GET" {
            return LoopbackMCPResponse(status: 405, body: #"{"error":"method_not_allowed"}"#)
        }
        if request.method.uppercased() == "DELETE" {
            return LoopbackMCPResponse(status: 200, body: "", headers: ["Content-Type": "text/plain"])
        }
        guard request.method.uppercased() == "POST" else {
            return LoopbackMCPResponse(status: 405, body: #"{"error":"method_not_allowed"}"#)
        }

        let credential = request.bearerToken
        do {
            _ = try host.authenticate(credential)
        } catch {
            return LoopbackMCPResponse(status: 401, body: #"{"error":"unauthorized"}"#)
        }

        guard
            let obj = try? JSONSerialization.jsonObject(with: request.body) as? [String: Any],
            let method = obj["method"] as? String
        else {
            return LoopbackMCPResponse(status: 400, body: #"{"error":"bad_request"}"#)
        }

        let id = obj["id"]
        let params = obj["params"] as? [String: Any] ?? [:]

        do {
            switch method {
            case "initialize":
                let protocolVersion = params["protocolVersion"] as? String ?? "2025-03-26"
                let result: [String: Any] = [
                    "protocolVersion": protocolVersion,
                    "capabilities": [
                        "tools": [:] as [String: Any]
                    ],
                    "serverInfo": [
                        "name": "mailgent",
                        "version": MailGentVersion.label
                    ]
                ]
                return try rpcOK(id: id ?? NSNull(), result: result)

            case "notifications/initialized", "notifications/cancelled":
                return LoopbackMCPResponse(status: 202, body: "")

            case "ping":
                return try rpcOK(id: id ?? NSNull(), result: [:] as [String: Any])

            case "tools/list":
                return try rpcOK(id: id ?? NSNull(), result: ["tools": makeToolDescriptors()])

            case "tools/call":
                guard let name = params["name"] as? String else {
                    return LoopbackMCPResponse(status: 400, body: #"{"error":"bad_request"}"#)
                }
                let arguments = params["arguments"] as? [String: Any] ?? [:]
                let indexSnapshot = host.snapshot()
                if !indexSnapshot.isReady, name != "status", name != "list_secrets", name != "listSecrets" {
                    return try indexingUnavailable(id: id, snapshot: indexSnapshot)
                }
                do {
                    let requestID = UUID().uuidString
                    let text = try await AuditRequestContext.$id.withValue(requestID) {
                        try await callTool(name: name, arguments: arguments, credential: credential)
                    }
                    // list_secrets / soft-await tools own their audit rows (incl. soft-wait skip).
                    if let kind = AuditKind(toolName: name),
                       kind != .listSecrets,
                       kind != .proposeSend,
                       kind != .awaitProposeSend,
                       kind != .awaitAsk
                    {
                        var auditArguments = arguments
                        // Agent-supplied local paths are not Access Log data.
                        if auditArguments.removeValue(forKey: "attachments") != nil {
                            auditArguments["attachments"] = "[redacted]"
                        }
                        host.audit?.updateRequest(
                            id: requestID,
                            kind: kind,
                            request: AuditJSON.json(auditArguments),
                            response: Self.auditResponseSummary(kind: kind, toolText: text)
                        )
                    }
                    let envelope: [String: Any] = [
                        "jsonrpc": "2.0",
                        "id": id ?? NSNull(),
                        "result": [
                            "content": [
                                ["type": "text", "text": text]
                            ]
                        ]
                    ]
                    return LoopbackMCPResponse(status: 200, body: try jsonString(envelope))
                } catch PairingError.unauthorized {
                    return LoopbackMCPResponse(status: 401, body: #"{"error":"unauthorized"}"#)
                } catch {
                    let envelope: [String: Any] = [
                        "jsonrpc": "2.0",
                        "id": id ?? NSNull(),
                        "result": [
                            "content": [
                                ["type": "text", "text": String(describing: error)]
                            ],
                            "isError": true
                        ]
                    ]
                    return LoopbackMCPResponse(status: 200, body: try jsonString(envelope))
                }

            default:
                return LoopbackMCPResponse(status: 400, body: #"{"error":"unknown_method"}"#)
            }
        } catch PairingError.unauthorized {
            return LoopbackMCPResponse(status: 401, body: #"{"error":"unauthorized"}"#)
        } catch {
            return LoopbackMCPResponse(status: 500, body: #"{"error":"internal"}"#)
        }
    }

    private func callTool(
        name: String,
        arguments: [String: Any],
        credential: String?
    ) async throws -> String {
        // status / list_secrets must work even before a gateway is bound.
        if name == "status" {
            return try await statusTool(credential: credential)
        }
        if name == "list_secrets" || name == "listSecrets" {
            return try listSecrets(credential: credential)
        }
        guard let gateway = host.readGateway() else {
            throw CallError.indexNotReady
        }
        switch name {
        case "search":
            let query = arguments["query"] as? String ?? ""
            let limit = Self.intArgument(arguments["limit"]) ?? 25
            let cursor = Self.optionalStringArgument(arguments["cursor"])
            let accountID = Self.optionalStringArgument(arguments["accountID"])
            let placement = Self.optionalStringArgument(arguments["placement"])
            let page = try gateway.search(
                query,
                credential: credential,
                limit: limit,
                cursor: cursor,
                accountID: accountID,
                placement: placement
            )
            return try jsonString(AuditJSON.page(page))
        case "list":
            let limit = Self.intArgument(arguments["limit"]) ?? 25
            let cursor = Self.optionalStringArgument(arguments["cursor"])
            let accountID = Self.optionalStringArgument(arguments["accountID"])
            let placement = Self.optionalStringArgument(arguments["placement"])
            let page = try gateway.list(
                credential: credential,
                limit: limit,
                cursor: cursor,
                accountID: accountID,
                placement: placement
            )
            return try jsonString(AuditJSON.page(page))
        case "list_new", "listNew":
            let limit = Self.intArgument(arguments["limit"]) ?? 100
            let cursor = arguments["cursor"] as? String
            let page = try gateway.listNew(
                credential: credential,
                limit: limit,
                cursor: cursor
            )
            return try jsonString(AuditJSON.page(page))
        case "list_accounts", "listAccounts":
            let accounts = try gateway.listAccounts(
                credential: credential,
                includeEmptyPlacements: host.readRevealAccountsWithNoPlacements()
            )
            return try jsonString(AuditJSON.accounts(accounts))
        case "get":
            guard
                let accountID = arguments["accountID"] as? String,
                let placement = arguments["placement"] as? String,
                let messageID = arguments["id"] as? String
            else {
                throw CallError.badArguments
            }
            do {
                let message = try await gateway.get(
                    credential: credential,
                    accountID: accountID,
                    placement: placement,
                    id: messageID
                )
                return try jsonString(AuditJSON.messageDetail(message))
            } catch let pending as ConditionalAskPending {
                return try jsonString(Self.awaitingAskPayload(pending))
            }
        case "get_attachment":
            guard
                let accountID = arguments["accountID"] as? String,
                let placement = arguments["placement"] as? String,
                let messageID = arguments["id"] as? String,
                let filename = arguments["filename"] as? String
            else {
                throw CallError.badArguments
            }
            do {
                let result = try await gateway.getAttachment(
                    credential: credential,
                    accountID: accountID,
                    placement: placement,
                    id: messageID,
                    filename: filename
                )
                return try jsonString(AuditJSON.attachmentResult(result))
            } catch let pending as ConditionalAskPending {
                return try jsonString(Self.awaitingAskPayload(pending))
            }
        case "create_draft":
            let started = Date()
            let body = arguments["body"] as? String ?? ""
            let agent = try host.authenticate(credential)
            try validateSecretConstantInsert(body: body, agentID: agent.id)
            let batch = try stageDraftAttachments(arguments["attachments"], agent: agent)
            let version = host.ledger.create(body: body, agentID: agent.id, stagedAttachments: batch)
            host.audit?.append(
                AuditEntry(
                    kind: .createDraft,
                    agentID: agent.id,
                    agentName: agent.name,
                    detail: version.draftID,
                    at: started,
                    finishedAt: Date(),
                    requestSummary: AuditJSON.request(["body": body]),
                    responseSummary: AuditJSON.json(AuditJSON.version(version))
                )
            )
            return try jsonString(AuditJSON.version(version))
        case "update_draft":
            guard
                let draftID = arguments["draftID"] as? String,
                let body = arguments["body"] as? String
            else {
                throw CallError.badArguments
            }
            let started = Date()
            let agent = try host.authenticate(credential)
            try validateSecretConstantInsert(body: body, agentID: agent.id)
            guard host.ledger.isOwned(draftID: draftID, by: agent.id) else {
                throw DraftLedgerError.notFound
            }
            let batch = try stageDraftAttachments(arguments["attachments"], agent: agent)
            let version: DraftVersion
            do {
                version = try host.ledger.update(
                    draftID: draftID, body: body, agentID: agent.id,
                    stagedAttachments: batch, replaceAttachments: arguments["attachments"] != nil
                )
            } catch {
                try? batch?.cleanup()
                throw error
            }
            host.audit?.append(
                AuditEntry(
                    kind: .updateDraft,
                    agentID: agent.id,
                    agentName: agent.name,
                    detail: "\(version.draftID)/\(version.label)",
                    at: started,
                    finishedAt: Date(),
                    requestSummary: AuditJSON.request(["draftID": draftID, "body": body]),
                    responseSummary: AuditJSON.json(AuditJSON.version(version))
                )
            )
            return try jsonString(AuditJSON.version(version))
        case "open_in_mail", "openInMail":
            return try await openInMail(arguments: arguments, credential: credential)
        case "propose_send", "proposeSend":
            return try await proposeSend(arguments: arguments, credential: credential)
        case "await_propose_send", "awaitProposeSend":
            return try await awaitProposeSend(arguments: arguments, credential: credential)
        case "await_ask", "awaitAsk":
            return try await awaitAsk(arguments: arguments, credential: credential)
        case "set_source":
            return try await setSource(arguments: arguments, credential: credential)
        case "update":
            guard let indexUpdater = host.readIndexUpdater() else {
                throw CallError.indexNotReady
            }
            let outcome = try await gateway.updateIndex(credential: credential, updater: indexUpdater)
            return try jsonString(AuditJSON.update(outcome))
        default:
            throw CallError.unknownTool
        }
    }

    /// Drafts retain immutable local snapshots in memory; no upload or Mail handoff occurs here.
    private func stageDraftAttachments(_ value: Any?, agent: PairedAgent) throws -> StagedMailAttachments? {
        guard let value else { return nil }
        guard let roots = host.attachmentRoots(for: agent) else { throw CallError.attachmentsNotAllowed }
        let files = try Self.attachmentInputs(value)
        guard !files.isEmpty else { return nil }
        do {
            return try MailAttachmentStager(allowedRoots: roots).stage(files: files)
        } catch {
            // Staging errors and underlying filesystem errors must not expose local paths.
            throw CallError.attachmentStagingFailed
        }
    }

    private static func attachmentInputs(_ value: Any) throws -> [MailAttachmentInput] {
        guard let items = value as? [Any] else { throw CallError.invalidAttachments }
        var files: [MailAttachmentInput] = []
        for item in items {
            if let path = item as? String {
                files.append(MailAttachmentInput(path: path))
            } else if let object = item as? [String: Any] {
                guard Set(object.keys).isSubset(of: ["path", "filename", "mimeType"]),
                      let path = object["path"] as? String,
                      object["filename"] == nil || object["filename"] is String,
                      object["mimeType"] == nil || object["mimeType"] is String else {
                    throw CallError.invalidAttachments
                }
                files.append(MailAttachmentInput(
                    path: path, filename: object["filename"] as? String, mimeType: object["mimeType"] as? String
                ))
            } else {
                throw CallError.invalidAttachments
            }
        }
        return files
    }

    private static func attachmentFailureMessage(_ error: Error, files: [MailAttachmentInput]) -> String {
        let code: String
        switch error as? MailAttachmentStagingError {
        case .invalidPath: code = "attachment_invalid_path"
        case .outsideAllowedRoots: code = "attachment_outside_allowed_roots"
        case .unsupportedFile, .executableContent: code = "attachment_blocked_type"
        case .tooManyFiles: code = "attachments_too_many"
        case .tooLarge: code = "attachments_total_too_large"
        case .ioFailure: code = "attachment_not_found_or_unreadable"
        case .verificationFailed: code = "attachment_changed"
        case nil: code = "attachment_preparation_failed"
        }
        let filename = files.count == 1 ? URL(fileURLWithPath: files[0].path).lastPathComponent : ""
        return filename.isEmpty ? code : "\(code): \(filename)"
    }

    private func openInMail(arguments: [String: Any], credential: String?) async throws -> String {
        guard let gateway = host.readGateway() else {
            throw CallError.indexNotReady
        }
        guard
            let accountID = arguments["accountID"] as? String,
            let placement = arguments["placement"] as? String,
            let id = arguments["id"] as? String
        else {
            throw CallError.badArguments
        }
        let started = Date()
        let agent = try gateway.authenticate(credential)
        let request = AuditJSON.request([
            "accountID": accountID,
            "placement": placement,
            "id": id
        ])
        guard host.readAgentMayOpenInMail() else {
            recordOpenInMailFailure(
                agent: agent,
                started: started,
                request: request,
                detail: "\(accountID)/\(placement)/\(id)",
                error: CallError.openDenied
            )
            throw CallError.openDenied
        }
        // Reuse get for Scope + leak-guard envelope access (also audits as get).
        let message = try await gateway.get(
            credential: credential,
            accountID: accountID,
            placement: placement,
            id: id
        )
        let internetMessageID = message.internetMessageID
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !internetMessageID.isEmpty,
              let mailURL = AppleMailHandoff.messageURL(internetMessageID: internetMessageID)
        else {
            recordOpenInMailFailure(
                agent: agent,
                started: started,
                request: request,
                detail: "\(accountID)/\(placement)/\(id)",
                error: CallError.missingMessageID
            )
            throw CallError.missingMessageID
        }
        guard let opener = host.readAppleMailOpener() else {
            recordOpenInMailFailure(
                agent: agent,
                started: started,
                request: request,
                detail: "\(accountID)/\(placement)/\(id)",
                error: CallError.openerNotBound
            )
            throw CallError.openerNotBound
        }
        guard opener.openMessage(internetMessageID: internetMessageID) else {
            recordOpenInMailFailure(
                agent: agent,
                started: started,
                request: request,
                detail: "\(accountID)/\(placement)/\(id)",
                error: CallError.openFailed
            )
            throw CallError.openFailed
        }
        let payload: [String: Any] = [
            "opened": true,
            "accountID": accountID,
            "placement": placement,
            "id": id,
            "internetMessageID": internetMessageID,
            "mailURL": mailURL.absoluteString
        ]
        host.audit?.append(
            AuditEntry(
                kind: .openInMail,
                agentID: agent.id,
                agentName: agent.name,
                detail: "\(accountID)/\(placement)/\(id)",
                at: started,
                finishedAt: Date(),
                requestSummary: request,
                responseSummary: AuditJSON.json(payload)
            )
        )
        return try jsonString(payload)
    }

    private func recordOpenInMailFailure(
        agent: PairedAgent,
        started: Date,
        request: String,
        detail: String,
        error: CallError
    ) {
        host.audit?.append(
            AuditEntry(
                kind: .openInMail,
                agentID: agent.id,
                agentName: agent.name,
                detail: detail,
                at: started,
                finishedAt: Date(),
                requestSummary: request,
                responseSummary: AuditJSON.json(["error": error.description]),
                outcome: .error(error.description)
            )
        )
    }

    private func proposeSend(arguments: [String: Any], credential: String?) async throws -> String {
        let agent = try host.authenticate(credential)
        let requestedFiles = try arguments["attachments"].map(Self.attachmentInputs)
        let attachmentRoots: [String]?
        if requestedFiles != nil {
            guard let roots = host.attachmentRoots(for: agent) else { throw CallError.attachmentsNotAllowed }
            attachmentRoots = roots
        } else {
            attachmentRoots = nil
        }
        guard let to = Self.stringListArgument(arguments["to"]), !to.isEmpty else {
            throw CallError.badArguments
        }
        guard let subject = arguments["subject"] as? String else {
            throw CallError.badArguments
        }
        guard let body = arguments["body"] as? String else {
            throw CallError.badArguments
        }
        try validateSecretConstantInsert(body: body, agentID: agent.id)
        let cc = Self.stringListArgument(arguments["cc"]) ?? []
        let bcc = Self.stringListArgument(arguments["bcc"]) ?? []
        let sender = (arguments["sender"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let context: SendProposalContext?
        if host.readProposeSendContextExperimental() {
            do {
                context = try SendProposalContext.parseOptional(arguments["context"])
            } catch let error as SendProposalContextError {
                throw CallError.invalidContext(error.description)
            } catch {
                throw CallError.invalidContext(error.localizedDescription)
            }
        } else {
            context = nil
        }
        let revises = arguments["revises"] as? [String: Any]
        var revisesId = (revises?["proposalId"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let ambiguousAwaitingRevisionIDs: [String]
        if revisesId?.isEmpty != false {
            let awaiting = host.pendingProposals.awaitingRevisionIDs(agentID: agent.id)
            if awaiting.count == 1 {
                revisesId = awaiting[0]
                ambiguousAwaitingRevisionIDs = []
            } else if awaiting.count > 1 {
                ambiguousAwaitingRevisionIDs = awaiting
            } else {
                ambiguousAwaitingRevisionIDs = []
            }
        } else {
            ambiguousAwaitingRevisionIDs = []
        }
        if let revisesId, !revisesId.isEmpty,
           host.pendingProposals.agentID(for: revisesId) != agent.id {
            throw CallError.unknownProposal
        }
        let previous = revisesId.flatMap { host.pendingProposals.proposal(id: $0) }
        var revisionBatch: StagedMailAttachments?
        var revisionBatchAccepted = false
        defer { if !revisionBatchAccepted { try? revisionBatch?.cleanup() } }
        if previous != nil, let files = requestedFiles, !files.isEmpty, let roots = attachmentRoots {
            guard host.readAgentMayProposeSend() else { throw CallError.proposeSendDenied }
            do {
                revisionBatch = try MailAttachmentStager(allowedRoots: roots).stage(files: files)
            } catch {
                throw CallError.attachmentStagingFailed
            }
            guard host.readAgentMayProposeSend(), host.attachmentRoots(for: agent) == roots else {
                throw CallError.attachmentsNotAllowed
            }
        }
        let resolvedBody = resolveSecretConstantsForHuman(body: body)
        let proposal = SendProposal(
            id: (revisesId?.isEmpty == false) ? revisesId! : UUID().uuidString,
            agentName: agent.name,
            to: to,
            subject: subject,
            body: resolvedBody.body,
            cc: cc,
            bcc: bcc,
            sender: (sender?.isEmpty == false) ? sender : nil,
            context: context ?? previous?.context,
            secretConstantSpans: resolvedBody.spans,
            secretConstantMissing: resolvedBody.missing,
            tokenizedBody: body,
            attachments: requestedFiles == nil ? (previous?.attachments ?? []) : (revisionBatch?.attachments ?? [])
        )
        var requestFields: [String: Any] = [
            "to": to,
            "subject": subject,
            "body": body
        ]
        if !cc.isEmpty { requestFields["cc"] = cc }
        if !bcc.isEmpty { requestFields["bcc"] = bcc }
        if let sender = proposal.sender { requestFields["sender"] = sender }
        if context != nil { requestFields["context"] = true }
        if requestedFiles != nil { requestFields["attachments"] = "[redacted]" }
        let request = AuditJSON.request(requestFields)
        let started = Date()
        let detail = "\(subject) → \(to.joined(separator: ", "))"

        guard host.readAgentMayProposeSend() else {
            recordProposeSendFailure(
                agent: agent,
                started: started,
                request: request,
                detail: detail,
                error: .proposeSendDenied
            )
            throw CallError.proposeSendDenied
        }
        if !ambiguousAwaitingRevisionIDs.isEmpty {
            let call = CallError.revisionRejected(
                "Multiple proposals are waiting for a revised draft (\(ambiguousAwaitingRevisionIDs.joined(separator: ", "))). Pass revises.proposalId to choose one."
            )
            recordProposeSendFailure(
                agent: agent,
                started: started,
                request: request,
                detail: detail,
                error: call
            )
            throw call
        }
        if let sender = proposal.sender {
            guard let gateway = host.readGateway() else {
                throw CallError.indexNotReady
            }
            // Same filtered catalog as list_accounts for the reveal setting.
            let accounts = try gateway.listAccounts(
                credential: credential,
                includeEmptyPlacements: host.readRevealAccountsWithNoPlacements()
            )
            let allowed = accounts.compactMap(\.email)
            let matched = allowed.contains {
                MailOutgoingAppleScript.emailsEquivalent($0, sender)
            }
            if !matched {
                let error = CallError.unknownSender(allowed: allowed)
                recordProposeSendFailure(
                    agent: agent,
                    started: started,
                    request: request,
                    detail: detail,
                    error: error
                )
                throw error
            }
        }
        if let revisesId, !revisesId.isEmpty {
            let references = host.pendingProposals.agentPayload(id: revisesId)?.references ?? []
            let results: [ProposalInstructionResult]
            do {
                results = try ProposalInstructionResult.parseList(
                    revises?["results"],
                    references: references
                )
            } catch let error as ProposalInstructionResultError {
                let call = CallError.invalidRevisionResults(String(describing: error))
                recordProposeSendFailure(
                    agent: agent,
                    started: started,
                    request: request,
                    detail: detail,
                    error: call
                )
                throw call
            }
            do {
                try host.pendingProposals.applyRevision(
                    agentID: agent.id,
                    proposalId: revisesId,
                    proposal: proposal,
                    results: results,
                    attachmentBatch: revisionBatch
                )
                revisionBatchAccepted = true
            } catch let error as ProposalRevisionApplyError {
                let call = CallError.revisionRejected(Self.revisionFailure(error))
                recordProposeSendFailure(
                    agent: agent,
                    started: started,
                    request: request,
                    detail: detail,
                    error: call
                )
                throw call
            }
            let expiresAt = host.pendingProposals.expiresAt(id: revisesId) ?? Date()
            let payload: [String: Any] = [
                "status": "awaiting_user",
                "proposalId": revisesId,
                "expiresAt": Self.iso8601(expiresAt),
                "message":
                    "Updated the open confirm with this draft. Call await_propose_send with the same proposalId."
            ]
            host.audit?.append(
                AuditEntry(
                    kind: .proposeSend,
                    agentID: agent.id,
                    agentName: agent.name,
                    detail: "revised · \(detail)",
                    at: started,
                    finishedAt: Date(),
                    requestSummary: request,
                    responseSummary: AuditJSON.json(payload)
                )
            )
            return try jsonString(payload)
        }
        guard let prompter = host.readSendProposalPrompter() else {
            recordProposeSendFailure(
                agent: agent,
                started: started,
                request: request,
                detail: detail,
                error: .prompterNotBound
            )
            throw CallError.prompterNotBound
        }

        let preparationKey: String?
        if let files = requestedFiles, !files.isEmpty {
            let encoded = try JSONEncoder().encode(
                [attachmentRoots ?? []] + files.map { [$0.path, $0.filename ?? "", $0.mimeType ?? ""] }
            )
            preparationKey = SHA256.hash(data: encoded).map { String(format: "%02x", $0) }.joined()
        } else {
            preparationKey = nil
        }
        let submit = host.pendingProposals.submit(
            agentID: agent.id, proposal: proposal, preparationKey: preparationKey
        )
        switch submit {
        case let .deliveryUnknown(proposalId, _):
            let payload: [String: Any] = [
                "status": "delivery_unknown",
                "proposalId": proposalId,
                "message": "A previous handoff may have completed. Check Apple Mail before retrying."
            ]
            return try jsonString(payload)

        case let .alreadySent(proposalId, stored):
            var payload: [String: Any] = [
                "status": "already_sent",
                "proposalId": proposalId,
                "outcome": "send",
                "message":
                    "This envelope was already sent. Do not propose it again; check Sent or use a different subject if you need a new message."
            ]
            payload["subject"] = stored.subject
            payload["to"] = stored.to
            host.audit?.append(
                AuditEntry(
                    kind: .proposeSend,
                    agentID: agent.id,
                    agentName: agent.name,
                    detail: "already_sent · \(detail)",
                    at: started,
                    finishedAt: Date(),
                    requestSummary: request,
                    responseSummary: AuditJSON.json(payload)
                )
            )
            return try jsonString(payload)

        case let .conflict(proposalId, agentName, expiresAt):
            let payload: [String: Any] = [
                "status": "conflict",
                "proposalId": proposalId,
                "agentName": agentName,
                "expiresAt": Self.iso8601(expiresAt),
                "message":
                    "Another agent already has an open confirm for this envelope (\(agentName)). Wait for it to finish — do not open a second window."
            ]
            host.audit?.append(
                AuditEntry(
                    kind: .proposeSend,
                    agentID: agent.id,
                    agentName: agent.name,
                    detail: "conflict · \(detail)",
                    at: started,
                    finishedAt: Date(),
                    requestSummary: request,
                    responseSummary: AuditJSON.json(payload)
                )
            )
            return try jsonString(payload)

        case let .created(proposalId, expiresAt, stored):
            let registry = host.pendingProposals
            let audit = host.audit
            let auditAgent = agent
            let auditDetail = detail
            let host = host
            Task {
                var ready = stored
                if let files = requestedFiles, !files.isEmpty, let roots = attachmentRoots {
                    do {
                        let batch = try await Task.detached {
                            try MailAttachmentStager(allowedRoots: roots).stage(files: files)
                        }.value
                        guard host.readAgentMayProposeSend(), host.attachmentRoots(for: auditAgent) == roots else {
                            try? batch.cleanup()
                            let message = "Attachment permission changed during preparation."
                            registry.failAttachmentPreparation(id: proposalId, message: message)
                            audit?.append(AuditEntry(
                                kind: .proposeSend, agentID: auditAgent.id, agentName: auditAgent.name,
                                detail: "attachment preparation failed · \(auditDetail)", at: Date(), finishedAt: Date(),
                                requestSummary: AuditJSON.request(["proposalId": proposalId]),
                                responseSummary: AuditJSON.json(["error": message]), outcome: .error(message)
                            ))
                            return
                        }
                        ready = stored.replacingAttachments(batch.attachments)
                        guard registry.finishAttachmentPreparation(id: proposalId, proposal: ready, batch: batch) else {
                            try? batch.cleanup()
                            return
                        }
                        audit?.append(AuditEntry(
                            kind: .proposeSend,
                            agentID: auditAgent.id,
                            agentName: auditAgent.name,
                            detail: "attachments prepared · \(auditDetail)",
                            at: Date(),
                            finishedAt: Date(),
                            requestSummary: AuditJSON.request(["proposalId": proposalId]),
                            responseSummary: AuditJSON.json([
                                "attachments": ready.attachments.map {
                                    ["filename": $0.displayName, "path": $0.originalPath,
                                     "sizeBytes": $0.byteCount, "sha256": $0.sha256] as [String: Any]
                                }
                            ])
                        ))
                    } catch {
                        let message = Self.attachmentFailureMessage(error, files: files)
                        registry.failAttachmentPreparation(id: proposalId, message: message)
                        audit?.append(AuditEntry(
                            kind: .proposeSend, agentID: auditAgent.id, agentName: auditAgent.name,
                            detail: "attachment preparation failed · \(auditDetail)", at: Date(), finishedAt: Date(),
                            requestSummary: AuditJSON.request(["proposalId": proposalId]),
                            responseSummary: AuditJSON.json(["error": message]), outcome: .error(message)
                        ))
                        return
                    }
                }
                let decision = await prompter(ready)
                if registry.resolve(id: proposalId, decision: decision) {
                    let payload = Self.outcomePayload(
                        decision,
                        agentPayload: registry.agentPayload(id: proposalId)
                    )
                    let outcomeKey = Self.outcomeKey(decision)
                    audit?.append(
                        AuditEntry(
                            kind: .proposeSend,
                            agentID: auditAgent.id,
                            agentName: auditAgent.name,
                            detail: "\(outcomeKey) · \(auditDetail)",
                            at: Date(),
                            finishedAt: Date(),
                            requestSummary: AuditJSON.request(["proposalId": proposalId, "human": true]),
                            responseSummary: AuditJSON.json(payload)
                        )
                    )
                } else if registry.isExpired(id: proposalId) {
                    let payload: [String: Any] = ["outcome": "expired"]
                    audit?.append(
                        AuditEntry(
                            kind: .proposeSend,
                            agentID: auditAgent.id,
                            agentName: auditAgent.name,
                            detail: "expired · \(auditDetail)",
                            at: Date(),
                            finishedAt: Date(),
                            requestSummary: AuditJSON.request(["proposalId": proposalId, "human": true]),
                            responseSummary: AuditJSON.json(payload)
                        )
                    )
                }
            }
            let payload: [String: Any] = [
                "status": preparationKey == nil ? "awaiting_user" : "preparing_attachments",
                "proposalId": proposalId,
                "expiresAt": Self.iso8601(expiresAt),
                "message": preparationKey == nil
                    ? "Waiting for human confirmation. Call await_propose_send with this proposalId; do not bare re-propose the same envelope."
                    : "Preparing attachments. Call await_propose_send with this proposalId."
            ]
            host.audit?.append(
                AuditEntry(
                    kind: .proposeSend,
                    agentID: agent.id,
                    agentName: agent.name,
                    detail: "\(preparationKey == nil ? "awaiting_user" : "preparing_attachments") · \(detail)",
                    at: started,
                    finishedAt: Date(),
                    requestSummary: request,
                    responseSummary: AuditJSON.json(payload)
                )
            )
            return try jsonString(payload)

        case let .deduped(proposalId, expiresAt, _):
            let preparing = host.pendingProposals.attachmentPreparationState(id: proposalId).preparing
            let payload: [String: Any] = [
                "status": preparing ? "preparing_attachments" : "awaiting_user",
                "proposalId": proposalId,
                "expiresAt": Self.iso8601(expiresAt),
                "message":
                    "Confirm already open for this envelope. Call await_propose_send with this proposalId; do not open a new proposal."
            ]
            host.audit?.append(
                AuditEntry(
                    kind: .proposeSend,
                    agentID: agent.id,
                    agentName: agent.name,
                    detail: "awaiting_user · \(detail)",
                    at: started,
                    finishedAt: Date(),
                    requestSummary: request,
                    responseSummary: AuditJSON.json(payload)
                )
            )
            return try jsonString(payload)
        }
    }

    private func awaitProposeSend(arguments: [String: Any], credential: String?) async throws -> String {
        let agent = try host.authenticate(credential)
        guard let proposalId = arguments["proposalId"] as? String,
              !proposalId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw CallError.badArguments
        }
        let softRaw: TimeInterval
        if let n = arguments["timeout"] as? Double {
            softRaw = n
        } else if let n = arguments["timeout"] as? Int {
            softRaw = TimeInterval(n)
        } else if let n = arguments["timeout"] as? NSNumber {
            softRaw = n.doubleValue
        } else {
            softRaw = PendingProposalRegistry.defaultSoftTimeoutSeconds
        }
        let started = Date()
        let request = AuditJSON.request([
            "proposalId": proposalId,
            "timeout": softRaw
        ])

        guard host.pendingProposals.agentID(for: proposalId) == agent.id else {
            recordProposeSendFailure(
                kind: .awaitProposeSend,
                agent: agent,
                started: started,
                request: request,
                detail: proposalId,
                error: .unknownProposal
            )
            throw CallError.unknownProposal
        }
        let result = await host.pendingProposals.awaitDecision(id: proposalId, softTimeout: softRaw)
        switch result {
        case .unknown:
            if host.pendingProposals.isDeliveryUncertain(id: proposalId) {
                return try jsonString([
                    "status": "delivery_unknown",
                    "proposalId": proposalId,
                    "message": "Apple Mail may have completed the handoff. Check Mail before retrying."
                ])
            }
            recordProposeSendFailure(
                kind: .awaitProposeSend,
                agent: agent,
                started: started,
                request: request,
                detail: proposalId,
                error: .unknownProposal
            )
            throw CallError.unknownProposal
        case .stillAwaiting:
            let preparation = host.pendingProposals.attachmentPreparationState(id: proposalId)
            if let error = preparation.error {
                return try jsonString([
                    "status": "attachment_preparation_failed",
                    "proposalId": proposalId,
                    "message": error
                ])
            }
            if let status = preparation.status, let reference = preparation.reference {
                var payload: [String: Any] = [
                    "status": status,
                    "proposalId": reference
                ]
                switch status {
                case "deduped":
                    payload["message"] = "These attachments match an existing proposal. Await the returned proposalId."
                case "conflict":
                    payload["message"] = "Another agent owns this proposal. Wait for it to finish."
                case "already_sent":
                    payload["outcome"] = "send"
                    payload["message"] = "This proposal was already handed to Apple Mail; do not send again."
                default:
                    payload["message"] = "The handoff may have completed. Check Apple Mail before retrying."
                }
                return try jsonString(payload)
            }
            if preparation.preparing {
                return try jsonString([
                    "status": "preparing_attachments",
                    "proposalId": proposalId,
                    "message": "Preparing local attachment snapshots."
                ])
            }
            let handingOff = host.pendingProposals.isDeliveryInProgress(id: proposalId)
            var payload: [String: Any] = [
                "status": handingOff ? "handing_off" : "awaiting_user",
                "proposalId": proposalId,
                "message": handingOff
                    ? "Apple Mail handoff is in progress. Call await_propose_send again; do not retry the send."
                    : "Still waiting for human confirmation. Call await_propose_send again."
            ]
            if let expiresAt = host.pendingProposals.expiresAt(id: proposalId) {
                payload["expiresAt"] = Self.iso8601(expiresAt)
            }
            if let proposal = host.pendingProposals.proposal(id: proposalId), !proposal.attachments.isEmpty {
                payload["attachments"] = Self.attachmentMetadata(proposal.attachments)
            }
            if host.readLogAwaitProposeSendSoftWaits() {
                host.audit?.append(
                    AuditEntry(
                        kind: .awaitProposeSend,
                        agentID: agent.id,
                        agentName: agent.name,
                        detail: "awaiting_user · \(proposalId)",
                        at: started,
                        finishedAt: Date(),
                        requestSummary: request,
                        responseSummary: AuditJSON.json(payload)
                    )
                )
            }
            return try jsonString(payload)

        case .expired:
            let payload: [String: Any] = ["outcome": "expired"]
            host.audit?.append(
                AuditEntry(
                    kind: .awaitProposeSend,
                    agentID: agent.id,
                    agentName: agent.name,
                    detail: "expired · \(proposalId)",
                    at: started,
                    finishedAt: Date(),
                    requestSummary: request,
                    responseSummary: AuditJSON.json(payload)
                )
            )
            return try jsonString(payload)

        case let .decided(decision):
            guard let proposal = host.pendingProposals.proposal(id: proposalId) else {
                recordProposeSendFailure(
                    kind: .awaitProposeSend,
                    agent: agent,
                    started: started,
                    request: request,
                    detail: proposalId,
                    error: .unknownProposal
                )
                throw CallError.unknownProposal
            }
            let detail = "\(proposal.subject) → \(proposal.to.joined(separator: ", "))"
            let storedPayload = host.pendingProposals.agentPayload(id: proposalId)
            var payload = Self.outcomePayload(decision, agentPayload: storedPayload)
            if decision == .send || decision == .openInMail {
                let removed = host.pendingProposals.removedAttachments(id: proposalId)
                if !proposal.attachments.isEmpty || !removed.isEmpty {
                    payload["attachments"] = Self.attachmentMetadata(proposal.attachments)
                    payload["removedAttachments"] = removed.map {
                        ["filename": $0.displayName, "reason": "removed_by_human"]
                    }
                    if !removed.isEmpty { payload["attachmentsEdited"] = true }
                }
            }
            if decision == .reviseRequested || decision == .attentionRequested {
                let refs = storedPayload?.references.count ?? 0
                let edits = storedPayload?.userEdits?.count ?? storedPayload?.changes?.count ?? 0
                host.audit?.append(
                    AuditEntry(
                        kind: .awaitProposeSend,
                        agentID: agent.id,
                        agentName: agent.name,
                        detail: "\(Self.outcomeKey(decision)) · \(refs) references · \(edits) edits",
                        at: started,
                        finishedAt: Date(),
                        requestSummary: request,
                        responseSummary: AuditJSON.json(payload)
                    )
                )
                return try jsonString(payload)
            }
            if case let .queueFull(retryAfterSeconds, oldestExpiresAt) = decision {
                let payload = Self.queueFullPayload(
                    idKey: "proposalId",
                    id: proposalId,
                    retryAfterSeconds: retryAfterSeconds,
                    oldestExpiresAt: oldestExpiresAt
                )
                host.audit?.append(
                    AuditEntry(
                        kind: .awaitProposeSend,
                        agentID: agent.id,
                        agentName: agent.name,
                        detail: "queue_full · \(proposalId)",
                        at: started,
                        finishedAt: Date(),
                        requestSummary: request,
                        responseSummary: AuditJSON.json(payload)
                    )
                )
                return try jsonString(payload)
            }
            guard host.pendingProposals.claimDelivery(id: proposalId) else {
                // Only echo a successful outcome when deliver actually completed.
                if host.pendingProposals.isDeliverySucceeded(id: proposalId) {
                    host.audit?.append(
                        AuditEntry(
                            kind: .awaitProposeSend,
                            agentID: agent.id,
                            agentName: agent.name,
                            detail: "already_delivered · \(detail)",
                            at: started,
                            finishedAt: Date(),
                            requestSummary: request,
                            responseSummary: AuditJSON.json(payload)
                        )
                    )
                    return try jsonString(payload)
                }
                let error = CallError.outgoingFailed("Delivery already in progress for this proposal.")
                recordProposeSendFailure(
                    kind: .awaitProposeSend,
                    agent: agent,
                    started: started,
                    request: request,
                    detail: detail,
                    error: error
                )
                throw error
            }
            return try deliverProposeSendDecision(
                agent: agent,
                proposal: proposal,
                decision: decision,
                started: started,
                request: request,
                detail: detail
            )
        }
    }

    private static func outcomeKey(_ decision: SendProposalDecision) -> String {
        switch decision {
        case .cancel: "cancelled"
        case .send: "send"
        case .openInMail: "opened_in_mail"
        case .reviseRequested: "revise_requested"
        case .attentionRequested: "attention_requested"
        case .queueFull: "queue_full"
        }
    }

    private func awaitAsk(arguments: [String: Any], credential: String?) async throws -> String {
        let agent = try host.authenticate(credential)
        guard let askId = arguments["askId"] as? String,
              !askId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw CallError.badArguments
        }
        let softRaw: TimeInterval
        if let n = arguments["timeout"] as? Double {
            softRaw = n
        } else if let n = arguments["timeout"] as? Int {
            softRaw = TimeInterval(n)
        } else if let n = arguments["timeout"] as? NSNumber {
            softRaw = n.doubleValue
        } else {
            softRaw = PendingAskRegistry.defaultSoftTimeoutSeconds
        }
        let started = Date()
        let request = AuditJSON.request([
            "askId": askId,
            "timeout": softRaw
        ])

        let result = await host.pendingAsks.awaitDecision(
            askId: askId,
            agentID: agent.id,
            softTimeout: softRaw
        )
        switch result {
        case .unknown:
            recordProposeSendFailure(
                kind: .awaitAsk,
                agent: agent,
                started: started,
                request: request,
                detail: askId,
                error: .unknownAsk
            )
            throw CallError.unknownAsk
        case .stillAwaiting:
            var payload: [String: Any] = [
                "status": "awaiting_user",
                "askId": askId,
                "message": "Still waiting for human conditional access. Call await_ask again."
            ]
            if let expiresAt = host.pendingAsks.expiresAt(askId: askId) {
                payload["expiresAt"] = Self.iso8601(expiresAt)
            }
            if host.readLogAwaitProposeSendSoftWaits() {
                host.audit?.append(
                    AuditEntry(
                        kind: .awaitAsk,
                        agentID: agent.id,
                        agentName: agent.name,
                        detail: "awaiting_user · \(askId)",
                        at: started,
                        finishedAt: Date(),
                        requestSummary: request,
                        responseSummary: AuditJSON.json(payload)
                    )
                )
            }
            return try jsonString(payload)

        case let .allow(fields):
            let payload: [String: Any] = [
                "outcome": "allow",
                "askId": askId,
                "fields": fields
            ]
            host.audit?.append(
                AuditEntry(
                    kind: .awaitAsk,
                    agentID: agent.id,
                    agentName: agent.name,
                    detail: "allow · \(askId)",
                    at: started,
                    finishedAt: Date(),
                    requestSummary: request,
                    responseSummary: AuditJSON.json(payload)
                )
            )
            return try jsonString(payload)

        case let .block(fields):
            let payload: [String: Any] = [
                "outcome": "block",
                "askId": askId,
                "fields": fields
            ]
            host.audit?.append(
                AuditEntry(
                    kind: .awaitAsk,
                    agentID: agent.id,
                    agentName: agent.name,
                    detail: "block · \(askId)",
                    at: started,
                    finishedAt: Date(),
                    requestSummary: request,
                    responseSummary: AuditJSON.json(payload)
                )
            )
            return try jsonString(payload)

        case .expired:
            let payload: [String: Any] = [
                "outcome": "expired",
                "askId": askId
            ]
            host.audit?.append(
                AuditEntry(
                    kind: .awaitAsk,
                    agentID: agent.id,
                    agentName: agent.name,
                    detail: "expired · \(askId)",
                    at: started,
                    finishedAt: Date(),
                    requestSummary: request,
                    responseSummary: AuditJSON.json(payload)
                )
            )
            return try jsonString(payload)

        case .superseded:
            let payload: [String: Any] = [
                "outcome": "superseded",
                "askId": askId
            ]
            host.audit?.append(
                AuditEntry(
                    kind: .awaitAsk,
                    agentID: agent.id,
                    agentName: agent.name,
                    detail: "superseded · \(askId)",
                    at: started,
                    finishedAt: Date(),
                    requestSummary: request,
                    responseSummary: AuditJSON.json(payload)
                )
            )
            return try jsonString(payload)

        case .dismissed:
            let payload: [String: Any] = [
                "outcome": "dismissed",
                "askId": askId
            ]
            host.audit?.append(
                AuditEntry(
                    kind: .awaitAsk,
                    agentID: agent.id,
                    agentName: agent.name,
                    detail: "dismissed · \(askId)",
                    at: started,
                    finishedAt: Date(),
                    requestSummary: request,
                    responseSummary: AuditJSON.json(payload)
                )
            )
            return try jsonString(payload)

        case let .queueFull(retryAfterSeconds, oldestExpiresAt):
            let payload = Self.queueFullPayload(
                idKey: "askId",
                id: askId,
                retryAfterSeconds: retryAfterSeconds,
                oldestExpiresAt: oldestExpiresAt
            )
            host.audit?.append(
                AuditEntry(
                    kind: .awaitAsk,
                    agentID: agent.id,
                    agentName: agent.name,
                    detail: "queue_full · \(askId)",
                    at: started,
                    finishedAt: Date(),
                    requestSummary: request,
                    responseSummary: AuditJSON.json(payload)
                )
            )
            return try jsonString(payload)
        }
    }

    private static func awaitingAskPayload(_ pending: ConditionalAskPending) -> [String: Any] {
        var payload: [String: Any] = [
            "status": "awaiting_user",
            "askId": pending.askId,
            "expiresAt": iso8601(pending.expiresAt),
            "pendingFields": pending.pendingFields,
            "accountID": pending.accountID,
            "placement": pending.placement,
            "id": pending.messageID,
            "message":
                "Waiting for human conditional access. Call await_ask with this askId; do not treat this as denied."
        ]
        if let filename = pending.filename {
            payload["filename"] = filename
        }
        return payload
    }

    private static func revisionFailure(_ error: ProposalRevisionApplyError) -> String {
        switch error {
        case .unknown: "Unknown proposal."
        case .wrongAgent: "That proposal belongs to another agent."
        case .notWaitingForRevision: "That proposal is not waiting for a revised draft."
        case .expired: "That proposal has expired."
        }
    }

    private static func outcomePayload(
        _ decision: SendProposalDecision,
        agentPayload: ProposalAgentPayload?
    ) -> [String: Any] {
        if let agentPayload {
            return agentPayload.dictionary()
        }
        if case let .queueFull(retryAfterSeconds, oldestExpiresAt) = decision {
            return queueFullPayload(
                idKey: nil,
                id: nil,
                retryAfterSeconds: retryAfterSeconds,
                oldestExpiresAt: oldestExpiresAt
            )
        }
        return ["outcome": outcomeKey(decision)]
    }

    private static func queueFullPayload(
        idKey: String?,
        id: String?,
        retryAfterSeconds: Int,
        oldestExpiresAt: Date
    ) -> [String: Any] {
        let clock = DateFormatter()
        clock.dateFormat = "HH:mm"
        var payload: [String: Any] = [
            "outcome": "queue_full",
            "retryAfterSeconds": retryAfterSeconds,
            "oldestExpiresAt": iso8601(oldestExpiresAt),
            "message":
                "MailGent already has 50 requests waiting for the user. The oldest expires at \(clock.string(from: oldestExpiresAt)). Wait and retry — do not treat this as blocked."
        ]
        if let idKey, let id {
            payload[idKey] = id
        }
        return payload
    }

    private static func attachmentMetadata(_ attachments: [StagedMailAttachment]) -> [[String: Any]] {
        attachments.map {
            ["filename": $0.displayName, "sizeBytes": $0.byteCount, "sha256": $0.sha256]
        }
    }

    private func deliverProposeSendDecision(
        agent: PairedAgent,
        proposal: SendProposal,
        decision: SendProposalDecision,
        started: Date,
        request: String,
        detail: String
    ) throws -> String {
        switch decision {
        case .cancel:
            let payload: [String: Any] = ["outcome": "cancelled"]
            host.pendingProposals.markDeliverySucceeded(id: proposal.id)
            host.audit?.append(
                AuditEntry(
                    kind: .awaitProposeSend,
                    agentID: agent.id,
                    agentName: agent.name,
                    detail: "cancelled · \(detail)",
                    at: started,
                    finishedAt: Date(),
                    requestSummary: request,
                    responseSummary: AuditJSON.json(payload)
                )
            )
            return try jsonString(payload)

        case .reviseRequested, .attentionRequested:
            let payload = Self.outcomePayload(
                decision,
                agentPayload: host.pendingProposals.agentPayload(id: proposal.id)
            )
            host.audit?.append(
                AuditEntry(
                    kind: .awaitProposeSend,
                    agentID: agent.id,
                    agentName: agent.name,
                    detail: "\(Self.outcomeKey(decision)) · \(detail)",
                    at: started,
                    finishedAt: Date(),
                    requestSummary: request,
                    responseSummary: AuditJSON.json(payload)
                )
            )
            return try jsonString(payload)

        case .queueFull:
            let payload: [String: Any]
            if case let .queueFull(retryAfterSeconds, oldestExpiresAt) = decision {
                payload = Self.queueFullPayload(
                    idKey: "proposalId",
                    id: proposal.id,
                    retryAfterSeconds: retryAfterSeconds,
                    oldestExpiresAt: oldestExpiresAt
                )
            } else {
                payload = ["outcome": "queue_full"]
            }
            host.audit?.append(
                AuditEntry(
                    kind: .awaitProposeSend,
                    agentID: agent.id,
                    agentName: agent.name,
                    detail: "queue_full · \(detail)",
                    at: started,
                    finishedAt: Date(),
                    requestSummary: request,
                    responseSummary: AuditJSON.json(payload)
                )
            )
            return try jsonString(payload)

        case .send, .openInMail:
            if !proposal.attachments.isEmpty,
               !host.permitsAttachmentPaths(proposal.attachments.map(\.originalPath), for: agent) {
                host.pendingProposals.releaseDeliveryClaim(id: proposal.id)
                throw CallError.outgoingFailed("Attachment access changed. No handoff was attempted.")
            }
            guard proposal.canDeliverSecretConstants else {
                let error = CallError.secretConstantMissing(proposal.secretConstantMissing)
                host.pendingProposals.releaseDeliveryClaim(id: proposal.id)
                recordProposeSendFailure(
                    kind: .awaitProposeSend,
                    agent: agent,
                    started: started,
                    request: request,
                    detail: detail,
                    error: error
                )
                throw error
            }
            let mode: MailOutgoingMode = decision == .send ? .send : .visibleCompose
            let outcomeKey = decision == .send ? "send" : "opened_in_mail"
            do {
                try proposal.verifyAttachments()
            } catch {
                host.pendingProposals.releaseDeliveryClaim(id: proposal.id)
                throw CallError.outgoingFailed("attachment_changed: staged attachment no longer matches.")
            }
            guard let sender = host.readMailOutgoingSender() else {
                host.pendingProposals.releaseDeliveryClaim(id: proposal.id)
                recordProposeSendFailure(
                    kind: .awaitProposeSend,
                    agent: agent,
                    started: started,
                    request: request,
                    detail: "\(outcomeKey) · \(detail)",
                    error: .outgoingNotBound
                )
                throw CallError.outgoingNotBound
            }
            do {
                try sender.deliver(proposal, mode: mode)
            } catch {
                let message = proposal.attachments.isEmpty
                    ? ((error as? MailOutgoingError)?.description ?? String(describing: error))
                    : "Apple Mail handoff failed; the outcome is uncertain. Check Apple Mail before retrying."
                host.pendingProposals.markDeliveryUncertain(id: proposal.id)
                recordProposeSendFailure(
                    kind: .awaitProposeSend,
                    agent: agent,
                    started: started,
                    request: request,
                    detail: "\(outcomeKey) · \(detail)",
                    error: .outgoingFailed(message)
                )
                throw CallError.outgoingFailed(message)
            }
            host.pendingProposals.markDeliverySucceeded(id: proposal.id)
            var payload: [String: Any] = ["outcome": outcomeKey]
            let removed = host.pendingProposals.removedAttachments(id: proposal.id)
            if !proposal.attachments.isEmpty || !removed.isEmpty {
                payload["attachments"] = Self.attachmentMetadata(proposal.attachments)
                payload["removedAttachments"] = removed.map {
                    ["filename": $0.displayName, "reason": "removed_by_human"]
                }
                if !removed.isEmpty { payload["attachmentsEdited"] = true }
            }
            host.audit?.append(
                AuditEntry(
                    kind: .awaitProposeSend,
                    agentID: agent.id,
                    agentName: agent.name,
                    detail: "\(outcomeKey) · \(detail)",
                    at: started,
                    finishedAt: Date(),
                    requestSummary: request,
                    responseSummary: AuditJSON.json(payload)
                )
            )
            return try jsonString(payload)
        }
    }

    private static func iso8601(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    private func recordProposeSendFailure(
        kind: AuditKind = .proposeSend,
        agent: PairedAgent,
        started: Date,
        request: String,
        detail: String,
        error: CallError
    ) {
        host.audit?.append(
            AuditEntry(
                kind: kind,
                agentID: agent.id,
                agentName: agent.name,
                detail: detail,
                at: started,
                finishedAt: Date(),
                requestSummary: request,
                responseSummary: AuditJSON.json(["error": error.description]),
                outcome: .error(error.description)
            )
        )
    }

    /// Coerce a string or string-array MCP argument into a non-empty trimmed list (empty entries dropped).
    private static func stringListArgument(_ value: Any?) -> [String]? {
        let raw: [String]
        switch value {
        case let s as String:
            raw = [s]
        case let arr as [String]:
            raw = arr
        case let arr as [Any]:
            raw = arr.compactMap { $0 as? String }
            if raw.count != arr.count { return nil }
        case nil:
            return nil
        default:
            return nil
        }
        let trimmed = raw
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return trimmed
    }

    private func statusTool(credential: String?) async throws -> String {
        let snapshot = host.snapshot()
        let extra = await sourceExtras()
        if snapshot.isReady, let gateway = host.readGateway() {
            let freshness = try gateway.freshness(credential: credential)
            return try jsonString(AuditJSON.indexStatus(snapshot, freshness: freshness, extra: extra))
        }
        let started = Date()
        let agent = try host.authenticate(credential)
        let payload = AuditJSON.indexStatus(snapshot, extra: extra)
        host.audit?.append(
            AuditEntry(
                kind: .status,
                agentID: agent.id,
                agentName: agent.name,
                detail: snapshot.phase.rawValue,
                at: started,
                finishedAt: Date(),
                requestSummary: AuditJSON.json([:] as [String: Any]),
                responseSummary: AuditJSON.json(payload)
            )
        )
        return try jsonString(payload)
    }

    private func sourceExtras() async -> [String: Any] {
        guard let snap = await host.readSourceController()?.snapshot() else { return [:] }
        return [
            "source": snap.source.rawValue,
            "agentMayChangeSource": snap.agentMayChangeSource
        ]
    }

    private func indexingUnavailable(id: Any?, snapshot: LoopbackIndexSnapshot) throws -> LoopbackMCPResponse {
        let envelope: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id ?? NSNull(),
            "error": [
                "code": -32_000,
                "message": "Index not ready",
                "data": AuditJSON.indexStatus(snapshot)
            ]
        ]
        return LoopbackMCPResponse(status: 503, body: try jsonString(envelope))
    }

    private func setSource(arguments: [String: Any], credential: String?) async throws -> String {
        guard let gateway = host.readGateway() else {
            throw CallError.indexNotReady
        }
        guard let controller = host.readSourceController() else {
            throw MailSourceError.notAvailable
        }
        guard
            let raw = arguments["source"] as? String,
            let source = MailSourceID(rawValue: raw)
        else {
            throw MailSourceError.unknownSource
        }
        let started = Date()
        let agent = try gateway.authenticate(credential)
        do {
            let snap = try await controller.setSource(source)
            host.audit?.append(
                AuditEntry(
                    kind: .setSource,
                    agentID: agent.id,
                    agentName: agent.name,
                    detail: snap.source.rawValue,
                    at: started,
                    finishedAt: Date(),
                    requestSummary: AuditJSON.request(["source": raw]),
                    responseSummary: AuditJSON.json(AuditJSON.source(snap))
                )
            )
            return try jsonString(AuditJSON.source(snap))
        } catch {
            host.audit?.append(
                AuditEntry(
                    kind: .setSource,
                    agentID: agent.id,
                    agentName: agent.name,
                    detail: raw,
                    at: started,
                    finishedAt: Date(),
                    requestSummary: AuditJSON.request(["source": raw]),
                    responseSummary: AuditJSON.json(["error": String(describing: error)]),
                    outcome: .error(String(describing: error))
                )
            )
            throw error
        }
    }

    /// Access Log must never store attachment file bytes; for `get_attachment`, keep path basename only.
    private static func auditResponseSummary(kind: AuditKind, toolText: String) -> String {
        guard kind == .getAttachment,
              let data = toolText.data(using: .utf8),
              var obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let path = obj["path"] as? String
        else {
            return toolText
        }
        obj["path"] = URL(fileURLWithPath: path).lastPathComponent
        return AuditJSON.json(obj)
    }

    private static func intArgument(_ value: Any?) -> Int? {
        switch value {
        case let n as Int:
            return n
        case let n as NSNumber:
            return n.intValue
        case let s as String:
            return Int(s)
        default:
            return nil
        }
    }

    /// Non-empty trimmed string, or nil when missing/blank.
    private static func optionalStringArgument(_ value: Any?) -> String? {
        guard let raw = value as? String else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func rpcOK(id: Any, result: [String: Any]) throws -> LoopbackMCPResponse {
        let envelope: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "result": result
        ]
        return LoopbackMCPResponse(status: 200, body: try jsonString(envelope))
    }

    private func jsonString(_ object: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    private enum CallError: Error, CustomStringConvertible {
        case badArguments
        case indexNotReady
        case unknownTool
        case missingMessageID
        case openerNotBound
        case openFailed
        case openDenied
        case proposeSendDenied
        case attachmentsNotAllowed
        case invalidAttachments
        case attachmentStagingFailed
        case unknownSender(allowed: [String])
        case invalidContext(String)
        case prompterNotBound
        case outgoingNotBound
        case outgoingFailed(String)
        case unknownProposal
        case unknownAsk
        case secretConstantsDisabled
        case secretConstantNotAllowlisted([String])
        case secretConstantMissing([String])
        case invalidRevisionResults(String)
        case revisionRejected(String)

        var description: String {
            switch self {
            case .badArguments:
                return "bad_arguments"
            case .indexNotReady:
                return "index_not_ready"
            case .unknownTool:
                return "unknown_tool"
            case .missingMessageID:
                return "Message has no RFC Message-ID Apple Mail can open."
            case .openerNotBound:
                return "Apple Mail opener is not available (MailGent app host required)."
            case .openFailed:
                return "Apple Mail did not open the message."
            case .openDenied:
                return "Opening in Apple Mail is disabled. Enable it in MailGent Settings → General."
            case .proposeSendDenied:
                return "Proposing send is disabled. Enable it in MailGent Settings → General."
            case .attachmentsNotAllowed:
                return "Attachments are not enabled for this agent."
            case .invalidAttachments:
                return "Invalid attachments: use an array of local path strings or objects containing only path."
            case .attachmentStagingFailed:
                return "Attachment validation or staging failed; no draft was changed."
            case .unknownSender(let allowed):
                if allowed.isEmpty {
                    return "sender must match a Mail account email from list_accounts (none available)."
                }
                return "sender must match a Mail account email from list_accounts (allowed: \(allowed.joined(separator: ", ")))."
            case .invalidContext(let message):
                return message
            case .prompterNotBound:
                return "Send confirmation UI is not available (MailGent app host required)."
            case .outgoingNotBound:
                return "Apple Mail outgoing sender is not available (MailGent app host required)."
            case .outgoingFailed(let message):
                return message
            case .unknownProposal:
                return "Unknown or expired propose_send proposalId."
            case .unknownAsk:
                return "Unknown or expired await_ask askId."
            case .secretConstantsDisabled:
                return "Secret constants are disabled. Enable them in MailGent Settings → General (then omit {{mg:}} placeholders until enabled)."
            case .secretConstantNotAllowlisted(let names):
                return "Secret constant not allowlisted for this agent: \(names.joined(separator: ", "))."
            case .secretConstantMissing(let names):
                return "Unknown secret constant placeholder: \(names.joined(separator: ", "))."
            case .invalidRevisionResults(let message):
                return "Invalid revises.results: \(message)."
            case .revisionRejected(let message):
                return message
            }
        }
    }

    private struct HumanSecretResolve {
        let body: String
        let spans: [SecretConstantResolveSpan]
        let missing: [String]
    }

    /// Resolve `{{mg:}}` for confirm UI / Apple Mail only. Agent-facing audit still logged tokenized above.
    private func resolveSecretConstantsForHuman(body: String) -> HumanSecretResolve {
        let names = SecretConstantPlaceholders.uniqueNames(in: body)
        guard !names.isEmpty, host.readSecretConstantsEnabled() else {
            return HumanSecretResolve(body: body, spans: [], missing: [])
        }
        do {
            let result = try SecretConstantResolver.resolve(
                body: body,
                catalog: host.readSecretConstantsCatalog().dictionary
            )
            return HumanSecretResolve(body: result.resolved, spans: result.spans, missing: [])
        } catch SecretConstantResolveError.missingNames(let missing) {
            return HumanSecretResolve(body: body, spans: [], missing: missing)
        } catch {
            return HumanSecretResolve(body: body, spans: [], missing: names)
        }
    }

    private func listSecrets(credential: String?) throws -> String {
        let started = Date()
        let agent = try host.authenticate(credential)
        let request = AuditJSON.json([:] as [String: Any])
        guard host.readSecretConstantsEnabled() else {
            let error = CallError.secretConstantsDisabled
            host.audit?.append(
                AuditEntry(
                    kind: .listSecrets,
                    agentID: agent.id,
                    agentName: agent.name,
                    detail: "disabled",
                    at: started,
                    finishedAt: Date(),
                    requestSummary: request,
                    responseSummary: AuditJSON.json(["error": error.description]),
                    outcome: .error(error.description)
                )
            )
            throw error
        }
        let allowed = host.readSecretConstantsCatalog().allowed(forAgentID: agent.id)
        let items: [[String: Any]] = allowed.map { constant in
            var item: [String: Any] = ["name": constant.name]
            if !constant.label.isEmpty {
                item["label"] = constant.label
            }
            if let hint = constant.hint {
                item["hint"] = hint.rawValue
            }
            return item
        }
        let payload: [String: Any] = ["secrets": items]
        host.audit?.append(
            AuditEntry(
                kind: .listSecrets,
                agentID: agent.id,
                agentName: agent.name,
                detail: "\(items.count)",
                at: started,
                finishedAt: Date(),
                requestSummary: request,
                responseSummary: AuditJSON.json(payload)
            )
        )
        return try jsonString(payload)
    }

    /// Fail closed when body uses `{{mg:}}` tokens the agent may not insert.
    private func validateSecretConstantInsert(body: String, agentID: String) throws {
        let names = SecretConstantPlaceholders.uniqueNames(in: body)
        guard !names.isEmpty else { return }
        guard host.readSecretConstantsEnabled() else {
            throw CallError.secretConstantsDisabled
        }
        do {
            try host.readSecretConstantsCatalog().validateInsert(names: names, agentID: agentID)
        } catch SecretConstantsCatalogError.notAllowlisted(let rejected, _) {
            throw CallError.secretConstantNotAllowlisted(rejected)
        }
    }

    private func makeToolDescriptors() -> [[String: Any]] {
        let draftAttachmentsSchema: [String: Any] = [
            "type": "array",
            "description": "Use the single folder approved in MailGent Settings; ~/MailGent/Attachments is suggested, not automatically approved. Pass paths relative to that folder or absolute paths within it; expand ~ to the macOS home directory. The local agent must have attachment permission. Each item is a path string or an object with path and optional filename and mimeType. filename changes the recipient-visible name; mimeType is advisory because Apple Mail chooses the actual MIME type.",
            "items": [
                "oneOf": [
                    ["type": "string", "description": "Relative path inside the approved folder, or an absolute path within it."],
                    [
                        "type": "object",
                        "properties": [
                            "path": ["type": "string", "description": "Relative path inside the approved folder, or an absolute path within it."],
                            "filename": ["type": "string", "description": "Optional recipient-visible filename."],
                            "mimeType": ["type": "string", "description": "Optional advisory MIME type."]
                        ],
                        "required": ["path"],
                        "additionalProperties": false
                    ]
                ]
            ]
        ]
        let tools: [[String: Any]] = [
            [
                "name": "search",
                "description":
                    "Search granted Apple Mail messages by full-text query. Results are newest-first, with subject/from matches ranked above body-only hits. Optional accountID / placement narrow to one mailbox (use list_accounts for IDs). Pass cursor from nextCursor to page. Returns headers only (accountID, placement, id, subject, from, date, isPartial) — never body. Always follow with get for each hit you need to read. A quiet account needs an account-scoped search/list — do not infer sync lag from a global newest page.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "query": ["type": "string", "description": "Full-text search query"],
                        "limit": ["type": "integer", "description": "Page size (1–100, default 25)"],
                        "cursor": ["type": "string", "description": "Opaque page cursor from a prior nextCursor"],
                        "accountID": [
                            "type": "string",
                            "description": "Optional. Restrict hits to this Mail account id from list_accounts."
                        ],
                        "placement": [
                            "type": "string",
                            "description": "Optional. Restrict hits to this mailbox placement (e.g. INBOX)."
                        ]
                    ],
                    "required": ["query"]
                ]
            ],
            [
                "name": "list",
                "description":
                    "List recent granted Apple Mail messages, newest-first. Optional accountID / placement / limit / cursor (default limit 25, max 100). Without accountID this is global across accounts — busy inboxes can crowd out quiet ones; for one account’s newest mail pass accountID from list_accounts. Headers only — never body. Follow with get to read a message.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "limit": ["type": "integer", "description": "Page size (1–100, default 25)"],
                        "cursor": ["type": "string", "description": "Opaque page cursor from a prior nextCursor"],
                        "accountID": [
                            "type": "string",
                            "description": "Optional. Restrict to this Mail account id from list_accounts."
                        ],
                        "placement": [
                            "type": "string",
                            "description": "Optional. Restrict to this mailbox placement (e.g. INBOX)."
                        ]
                    ]
                ]
            ],
            [
                "name": "list_new",
                "description":
                    "List messages that arrived in non-trash mailboxes in the last ingest pass (update's newCount). Same header-only item shape as list/search (never body). Newest-first. Default page size 100 (max 100). Pass cursor from nextCursor to page. Follow with get to read.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "limit": ["type": "integer", "description": "Page size (1–100, default 100)"],
                        "cursor": ["type": "string", "description": "Opaque page cursor from a prior nextCursor"]
                    ]
                ]
            ],
            [
                "name": "list_accounts",
                "description":
                    "List Mail accounts (displayName, email) with grant-filtered mailbox placements nested under each. By default only accounts with at least one placement are returned. When Settings reveals accounts with no placements, empty placements means the identity is known but this agent has no read grant. Use email as propose_send sender when present. Search/list/get only work where placements is non-empty.",
                "inputSchema": [
                    "type": "object",
                    "properties": [:] as [String: Any]
                ]
            ],
            [
                "name": "get",
                "description":
                    "Fetch one granted message by account, placement, and id (use ids from search/list/list_new). Returns body when the grant allows: plain text, or HTML stripped to plain for HTML-only mail. When Conditional Ask is needed, returns immediately with { status: awaiting_user, askId, expiresAt, pendingFields, … } (not an error) — call await_ask, then re-call get after allow (do not treat awaiting_user as denied). When the message has an RFC Message-ID, also returns mailURL (message://…) for opening that message in Apple Mail, plus internetMessageID. subjectAccess / bodyAccess: granted, not_granted, sanitized, or withheld_confidential. Reasons: grant, leak_guard, conditional (user Allowed an Ask prompt), or conditional_blocked (user Blocked an Ask prompt). conditionalAccessFields / conditionalBlockedFields list fields decided on that prompt. sanitized includes sanitizedRules when disclosed. bodyAccess not_granted means the grant denies body — ask the user to enable body on the grant. bodyAccess granted with no body field means truly empty. When attachments are listed and content is granted, use get_attachment to fetch file bytes.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "accountID": ["type": "string"],
                        "placement": ["type": "string"],
                        "id": ["type": "string"]
                    ],
                    "required": ["accountID", "placement", "id"]
                ]
            ],
            [
                "name": "get_attachment",
                "description":
                    "Fetch one attachment’s bytes for a granted message (use filenames from get). Writes a unique local temp file and returns its path — not base64. Requires the message in Scope and fields.attachmentContent. When Conditional Ask is needed for attachment content, returns { status: awaiting_user, askId, filename, … } — call await_ask, then re-call get_attachment after allow. Rejects files over 25 MiB (too_large). Partial/undownloaded parts return not_available. attachmentContentAccess: granted, not_granted, not_available, or too_large.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "accountID": ["type": "string"],
                        "placement": ["type": "string"],
                        "id": ["type": "string"],
                        "filename": ["type": "string", "description": "Attachment filename from get"]
                    ],
                    "required": ["accountID", "placement", "id", "filename"]
                ]
            ],
            [
                "name": "await_ask",
                "description":
                    "Soft-wait for a pending Conditional Ask from get / get_attachment. Pass askId from the awaiting_user ack. Optional timeout seconds (default 25, clamped 1…120, never longer than the remaining hard deadline) — keep under the client socket budget (e.g. ≤25 for ~30s urllib). Returns { outcome: allow | block | expired | superseded | dismissed | queue_full }, or { status: awaiting_user, … } if the human has not decided yet within the soft wait — call again. After allow, re-call get / get_attachment (await_ask never returns body). Close / ⌘W is dismissed (not block); hard timeout is expired — neither writes Remember. queue_full means MailGent already has 50 pending requests and none are expired: wait retryAfterSeconds and retry; do not treat it as blocked. Unknown askId errors. Never auto-allows or auto-blocks on soft timeout.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "askId": ["type": "string"],
                        "timeout": [
                            "type": "number",
                            "description": "Soft wait seconds (default 25, max 120). Stay under the client transport budget."
                        ]
                    ],
                    "required": ["askId"]
                ]
            ],
            [
                "name": "open_in_mail",
                "description":
                    "Open a granted message in Apple Mail on this Mac (same as Companion Open in Apple Mail). Denied unless enabled in MailGent Settings → General. Use after search/list when the human needs to reply or view that exact message. Args match get. Does not send mail or create a draft. Fails if the message has no RFC Message-ID.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "accountID": ["type": "string"],
                        "placement": ["type": "string"],
                        "id": ["type": "string"]
                    ],
                    "required": ["accountID", "placement", "id"]
                ]
            ],
            [
                "name": "propose_send",
                "description":
                    "Propose a message for human confirmation. Settings must allow proposing send; attachments require permission for this local agent and paths relative to the single approved folder or absolute paths within it (suggested: ~/MailGent/Attachments; expand ~ to the macOS home directory). Optional attachments are copied and hashed before review. Returns status preparing_attachments or awaiting_user with proposalId; call await_propose_send with that same ID and do not retry while waiting or handing off. If await_propose_send returns queue_full, MailGent already has 50 pending requests: wait retryAfterSeconds and retry — do not treat it as cancelled. Apple Mail builds and sends the message; outcome send means handoff, not proof of delivery. A delivery_unknown status means check Mail before retrying. The human can remove attachments and ask for revision or attention; revise with revises.proposalId. No reply threading. Body may include allowlisted {{mg:name}} secret-constant placeholders. Optional experimental context requires Settings → Experimental → Propose-send context thread.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "to": [
                            "description": "One or more To addresses (string or string array). Display Name <email> is OK.",
                            "oneOf": [
                                ["type": "string"],
                                ["type": "array", "items": ["type": "string"], "minItems": 1]
                            ]
                        ],
                        "subject": ["type": "string"],
                        "body": ["type": "string", "description": "Plain-text body"],
                        "attachments": draftAttachmentsSchema,
                        "cc": [
                            "description": "Optional Cc addresses (string or string array).",
                            "oneOf": [
                                ["type": "string"],
                                ["type": "array", "items": ["type": "string"]]
                            ]
                        ],
                        "bcc": [
                            "description": "Optional Bcc addresses (string or string array).",
                            "oneOf": [
                                ["type": "string"],
                                ["type": "array", "items": ["type": "string"]]
                            ]
                        ],
                        "sender": [
                            "type": "string",
                            "description":
                                "Optional From address; must match an email from list_accounts (case-insensitive; Gmail/Googlemail local-part dots are ignored). Delivery uses Mail’s live identity string. Same catalog as list_accounts for the current Settings reveal toggle."
                        ],
                        "context": [
                            "type": "object",
                            "description":
                                "Experimental. Ignored unless Settings → Experimental → Propose-send context thread is on. Assembly C: agent chooses structure (events + links); MailGent resolves content. casePath is relative to the Personal vault root. events[].kind mail|phone|video|note|log; scope private|shared; ownership them|you|both. source is optional: omit it for an agent note. source.mail {accountID,placement,id} or source.vault {path,anchor?}."
                        ],
                        "revises": [
                            "type": "object",
                            "description":
                                "When replacing a draft the human asked to revise or look at. proposalId must be that proposal, same agent, still inside the original hard deadline. Optional results report pass/fail and typed Ask answers for referenceId + instructionId pairs. Omit unreported results; never infer them from body changes. Cap 5 round-trips.",
                            "properties": [
                                "proposalId": ["type": "string"],
                                "results": [
                                    "type": "array",
                                    "items": [
                                        "type": "object",
                                        "properties": [
                                            "referenceId": ["type": "string"],
                                            "instructionId": ["type": "string"],
                                            "status": [
                                                "type": "string",
                                                "enum": ["pass", "fail"],
                                            ],
                                            "answer": [
                                                "type": "object",
                                                "description":
                                                    "Typed answer matching the instruction's declared answerShape: yes_no boolean, number, choice, or text.",
                                            ],
                                        ],
                                        "required": ["referenceId", "instructionId"],
                                    ],
                                ],
                            ],
                            "required": ["proposalId"],
                        ]
                    ],
                    "required": ["to", "subject", "body"]
                ]
            ],
            [
                "name": "await_propose_send",
                "description":
                    "Soft-wait for a pending propose_send proposal. Pass proposalId from propose_send. Optional timeout seconds (default 60, clamped 1…120). Status preparing_attachments, awaiting_user, or handing_off means keep waiting with the same ID; attachment_preparation_failed means no handoff occurred. delivery_unknown means Apple Mail may have completed the handoff: check Mail and do not retry automatically. Outcomes send, opened_in_mail, cancelled, expired, revise_requested, attention_requested, or queue_full retain their existing meanings. queue_full means the pending queue is full: wait retryAfterSeconds and retry; do not treat it as cancelled. Send is a Mail handoff, not proof of delivery. Revision outcomes require propose_send with revises.proposalId. Unknown proposalId errors.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "proposalId": ["type": "string"],
                        "timeout": [
                            "type": "number",
                            "description": "Soft wait seconds (default 60, max 120). While Apple Mail handoff is in progress, status is handing_off; do not retry the send."
                        ]
                    ],
                    "required": ["proposalId"]
                ]
            ],
            [
                "name": "create_draft",
                "description":
                    "Create an in-memory MailGent draft and its first version; does not write Apple Mail. Optional attachments require permission for this local agent and paths relative to the single approved folder or absolute paths within it (suggested: ~/MailGent/Attachments; expand ~ to the macOS home directory). Results include filename, byteCount and sha256, never private staged paths. Body may include allowlisted {{mg:name}} secret-constant placeholders.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "body": ["type": "string", "description": "Draft body text"],
                        "attachments": draftAttachmentsSchema
                    ],
                    "required": ["body"]
                ]
            ],
            [
                "name": "update_draft",
                "description":
                    "Append a version to this agent's in-memory draft; does not write Apple Mail. Omit attachments to preserve the preceding snapshot, or supply an array to replace it (empty clears it). Attachments require permission for this local agent and paths relative to the single approved folder or absolute paths within it (suggested: ~/MailGent/Attachments; expand ~ to the macOS home directory). Body may include allowlisted {{mg:name}} secret-constant placeholders.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "draftID": ["type": "string"],
                        "body": ["type": "string", "description": "Updated draft body text"],
                        "attachments": draftAttachmentsSchema
                    ],
                    "required": ["draftID", "body"]
                ]
            ],
            [
                "name": "status",
                "description":
                    "Index lifecycle and freshness. While the companion is indexing, state is indexing with indexedSoFar/totalHint/currentTask; when ready, state is ready plus lastIngestAt, newestMessageDate, indexedCount, and accounts[{accountID, newestMessageDate, indexedCount}] for granted accounts. Use accounts[].newestMessageDate for one inbox — do not infer that account is stale from the global newestMessageDate alone. Also returns source and agentMayChangeSource when bound.",
                "inputSchema": [
                    "type": "object",
                    "properties": [:] as [String: Any]
                ]
            ],
            [
                "name": "update",
                "description":
                    "Run an incremental ingest from Apple Mail and wait until it finishes. Returns newCount (arrivals outside Trash/Junk) and removedCount, plus the same freshness fields as status (including per-account newestMessageDate). Call list_new to fetch those new messages.",
                "inputSchema": [
                    "type": "object",
                    "properties": [:] as [String: Any]
                ]
            ],
            Self.setSourceToolDescriptor,
            // Always listed so Cursor (and similar clients) see the tool without reconnecting
            // when the user later enables Secret constants. Call fails closed while disabled.
            [
                "name": "list_secrets",
                "description":
                    "List secret constants this agent may reference in draft / propose_send bodies as {{mg:name}} placeholders. Returns name, optional label, and optional hint (phone|address|id|other). Values are never included. Empty list when none are allowlisted for this agent. Errors if Secret constants are disabled in MailGent Settings → General.",
                "inputSchema": [
                    "type": "object",
                    "properties": [:] as [String: Any]
                ]
            ]
        ]
        return tools
    }

    private static var setSourceToolDescriptor: [String: Any] {
        #if DEBUG
        let sourceDescription = "fixture or liveMail"
        let sourceEnum = ["fixture", "liveMail"]
        let toolDescription =
            "Switch the companion mail source (fixture or liveMail). Denied unless enabled in MailGent Settings → General."
        #else
        let sourceDescription = "liveMail"
        let sourceEnum = ["liveMail"]
        let toolDescription =
            "Switch the companion mail source (liveMail). Fixture is Debug-only. Denied unless enabled in MailGent Settings → General."
        #endif
        return [
            "name": "set_source",
            "description": toolDescription,
            "inputSchema": [
                "type": "object",
                "properties": [
                    "source": [
                        "type": "string",
                        "description": sourceDescription,
                        "enum": sourceEnum
                    ]
                ],
                "required": ["source"]
            ]
        ]
    }
}
