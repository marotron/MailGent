import Foundation
import MailStore
import SQLite3
import Testing

struct LoopbackMCPServerTests {
    @Test func unauthenticatedCallIsRejected() async throws {
        let env = try LoopbackFixture()
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: [:],
                body: Self.toolCallJSON(name: "search", arguments: ["query": "invoice"])
            )
        )

        #expect(response.status == 401)
        #expect(response.body.contains("unauthorized"))
    }

    @Test func originHeaderIsRejectedEvenWithAValidBearer() async throws {
        let env = try LoopbackFixture()
        defer { env.remove() }

        let response = await env.server.handle(LoopbackMCPRequest(
            method: "POST", path: "/mcp",
            headers: ["oRiGiN": "https://example.invalid", "Authorization": "Bearer \(env.credential)"],
            body: Self.toolCallJSON(name: "search", arguments: ["query": "invoice"])
        ))
        #expect(response.status == 403)
        #expect(!env.audit.entries().contains { $0.kind == .search })
    }

    @Test func authenticatedSearchReturnsHits() async throws {
        let env = try LoopbackFixture()
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(name: "search", arguments: ["query": "invoice"])
            )
        )

        #expect(response.status == 200)
        #expect(response.body.contains("Invoice due"))
        #expect(response.body.contains("accountID"))
        #expect(response.body.contains("placement"))
        #expect(response.body.contains("items"))
        #expect(env.audit.entries().contains { $0.kind == .search && $0.detail == "invoice" })
    }

    @Test func listAndSearchAcceptAccountScopeAndPagination() async throws {
        let env = try MultiAccountLoopbackFixture()
        defer { env.remove() }

        let listScoped = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: try Self.toolCallJSONObject(
                    name: "list",
                    arguments: [
                        "accountID": env.accountA,
                        "limit": 10
                    ]
                )
            )
        )
        #expect(listScoped.status == 200)
        let listPayload = try Self.toolPayload(listScoped.body)
        let listItems = try #require(listPayload["items"] as? [[String: Any]])
        #expect(listItems.count == 1)
        #expect(listItems[0]["accountID"] as? String == env.accountA)
        #expect(listItems[0]["subject"] as? String == "Alpha A")
        #expect(!listScoped.body.contains("Alpha B"))

        let searchScoped = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: try Self.toolCallJSONObject(
                    name: "search",
                    arguments: [
                        "query": "alpha",
                        "accountID": env.accountB,
                        "placement": "INBOX",
                        "limit": 10
                    ]
                )
            )
        )
        #expect(searchScoped.status == 200)
        let searchPayload = try Self.toolPayload(searchScoped.body)
        let searchItems = try #require(searchPayload["items"] as? [[String: Any]])
        #expect(searchItems.count == 1)
        #expect(searchItems[0]["accountID"] as? String == env.accountB)
        #expect(searchItems[0]["subject"] as? String == "Alpha B")
        #expect(!searchScoped.body.contains("Alpha A"))

        let tools = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)
            )
        )
        #expect(tools.body.contains("\"name\":\"list\""))
        #expect(tools.body.contains("\"accountID\""))
        #expect(tools.body.contains("busy inboxes can crowd out quiet ones"))
    }

    @Test func searchWithFTSOperatorSyntaxReturnsHitsNotInternalError() async throws {
        let env = try LoopbackFixture()
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(name: "search", arguments: ["query": "from:amazon OR invoice"])
            )
        )

        #expect(response.status == 200)
        #expect(!response.body.contains(#""error":"internal""#))
        #expect(response.body.contains("items"))
        #expect(!response.body.contains("Invoice due"))
    }

    @Test func unknownToolReturnsIsErrorResultNotHTTP500() async throws {
        let env = try LoopbackFixture()
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(name: "nope", arguments: [:])
            )
        )

        #expect(response.status == 200)
        #expect(response.body.contains("isError"))
        #expect(!response.body.contains(#""error":"internal""#))
    }

    @Test func statusReturnsLastIngestAndNewestMessageDate() async throws {
        let env = try LoopbackFixture()
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(name: "status", arguments: [:])
            )
        )

        #expect(response.status == 200)
        let payload = try Self.toolPayload(response.body)
        #expect(payload["newestMessageDate"] as? String == "Mon, 1 Jan 2024 00:00:00 +0000")
        #expect((payload["indexedCount"] as? NSNumber)?.intValue == 1)
        #expect(payload["lastIngestAt"] is String)
        #expect(payload["state"] as? String == "ready")
        let accounts = try #require(payload["accounts"] as? [[String: Any]])
        #expect(accounts.count == 1)
        #expect(accounts[0]["accountID"] as? String == env.accountID)
        #expect(accounts[0]["newestMessageDate"] as? String == "Mon, 1 Jan 2024 00:00:00 +0000")
        #expect((accounts[0]["indexedCount"] as? NSNumber)?.intValue == 1)
    }

    @Test func statusReturnsPerAccountFreshnessForGrantedAccountsOnly() async throws {
        let env = try MultiAccountLoopbackFixture()
        defer { env.remove() }

        let both = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(name: "status", arguments: [:])
            )
        )
        #expect(both.status == 200)
        let bothPayload = try Self.toolPayload(both.body)
        #expect(bothPayload["newestMessageDate"] as? String == "Wed, 3 Jan 2024 00:00:00 +0000")
        let bothAccounts = try #require(bothPayload["accounts"] as? [[String: Any]])
        #expect(bothAccounts.count == 2)
        #expect(bothAccounts.map { $0["accountID"] as? String } == [env.accountA, env.accountB])
        #expect(bothAccounts[0]["newestMessageDate"] as? String == "Mon, 1 Jan 2024 00:00:00 +0000")
        #expect(bothAccounts[1]["newestMessageDate"] as? String == "Wed, 3 Jan 2024 00:00:00 +0000")

        let tools = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)
            )
        )
        #expect(tools.body.contains("accounts[{accountID, newestMessageDate, indexedCount}]"))

        let restricted = try MultiAccountLoopbackFixture(grantAccountIDs: [env.accountA])
        defer { restricted.remove() }
        let one = await restricted.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(restricted.credential)"],
                body: Self.toolCallJSON(name: "status", arguments: [:])
            )
        )
        let onePayload = try Self.toolPayload(one.body)
        let oneAccounts = try #require(onePayload["accounts"] as? [[String: Any]])
        #expect(oneAccounts.count == 1)
        #expect(oneAccounts[0]["accountID"] as? String == restricted.accountA)
        #expect(oneAccounts[0]["newestMessageDate"] as? String == "Mon, 1 Jan 2024 00:00:00 +0000")
        // Global newest stays index-wide (pre-existing); per-account rows are grant-filtered.
        #expect(onePayload["newestMessageDate"] as? String == "Wed, 3 Jan 2024 00:00:00 +0000")
    }

    @Test func indexingSearchReturns503WithProgress() async throws {
        let env = try LoopbackFixture()
        defer { env.remove() }

        let host = LoopbackHost(
            pairing: env.pairing,
            audit: env.audit,
            grants: env.grants
        )
        host.setIndexState(
            LoopbackIndexSnapshot(
                phase: .indexing,
                indexedSoFar: 12,
                totalHint: 40,
                currentTask: "Indexing INBOX",
                statusMessage: "Indexing INBOX"
            )
        )
        let server = LoopbackMCPServer(host: host)

        let response = await server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(name: "search", arguments: ["query": "invoice"])
            )
        )

        #expect(response.status == 503)
        #expect(response.body.contains("Index not ready"))
        #expect(response.body.contains("indexing"))
        #expect(response.body.contains("12"))
        #expect(response.body.contains("40"))
    }

    @Test func indexingStatusReturnsProgressWithoutGateway() async throws {
        let env = try LoopbackFixture()
        defer { env.remove() }

        let host = LoopbackHost(
            pairing: env.pairing,
            audit: env.audit,
            grants: env.grants
        )
        host.setIndexState(
            LoopbackIndexSnapshot(
                phase: .indexing,
                indexedSoFar: 12,
                totalHint: 40,
                currentTask: "Indexing INBOX",
                statusMessage: "Indexing INBOX"
            )
        )
        let server = LoopbackMCPServer(host: host)

        let response = await server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(name: "status", arguments: [:])
            )
        )

        #expect(response.status == 200)
        let payload = try Self.toolPayload(response.body)
        #expect(payload["state"] as? String == "indexing")
        #expect((payload["indexedSoFar"] as? NSNumber)?.intValue == 12)
        #expect((payload["totalHint"] as? NSNumber)?.intValue == 40)
        #expect(payload["currentTask"] as? String == "Indexing INBOX")
    }

    @Test func initializeWorksWhileIndexing() async throws {
        let env = try LoopbackFixture()
        defer { env.remove() }

        let host = LoopbackHost(
            pairing: env.pairing,
            audit: env.audit,
            grants: env.grants
        )
        host.setIndexState(
            LoopbackIndexSnapshot(phase: .indexing, indexedSoFar: 1, totalHint: 10)
        )
        let server = LoopbackMCPServer(host: host)

        let response = await server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Data(
                    #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"cursor","version":"1"}}}"#
                        .utf8
                )
            )
        )

        #expect(response.status == 200)
        #expect(response.body.contains("mailgent"))
    }

    @Test func updateIngestsNewMailAndReturnsFreshness() async throws {
        let env = try LoopbackFixture()
        defer { env.remove() }

        let accountID = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        try env.root.writeEmlx(
            named: "2.emlx",
            rfc822: """
            From: Carol <carol@example.com>
            To: Bob <bob@example.com>
            Subject: Arrival
            Date: Tue, 2 Jan 2024 00:00:00 +0000
            Content-Type: text/plain

            New mail
            """,
            account: accountID,
            mailbox: "INBOX.mbox"
        )

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(name: "update", arguments: [:])
            )
        )

        #expect(response.status == 200)
        let payload = try Self.toolPayload(response.body)
        #expect((payload["newCount"] as? NSNumber)?.intValue == 1)
        #expect(payload["newestMessageDate"] as? String == "Tue, 2 Jan 2024 00:00:00 +0000")
        #expect((payload["indexedCount"] as? NSNumber)?.intValue == 2)
        #expect(payload["lastIngestAt"] is String)
        #expect(env.audit.entries().contains { $0.kind == .updateIndex })
    }

    @Test func updateReportsRemovedCountWhenMessageLeavesDisk() async throws {
        let env = try LoopbackFixture()
        defer { env.remove() }

        try FileManager.default.removeItem(
            at: env.root.mailboxURL(
                account: "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
                mailbox: "INBOX.mbox"
            )
            .appendingPathComponent("Messages/1.emlx")
        )

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(name: "update", arguments: [:])
            )
        )

        #expect(response.status == 200)
        let payload = try Self.toolPayload(response.body)
        #expect((payload["newCount"] as? NSNumber)?.intValue == 0)
        #expect((payload["removedCount"] as? NSNumber)?.intValue == 1)
        #expect((payload["indexedCount"] as? NSNumber)?.intValue == 0)
    }

    @Test func listNewReturnsMessagesFromLastUpdate() async throws {
        let env = try LoopbackFixture()
        defer { env.remove() }

        let accountID = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
        try env.root.writeEmlx(
            named: "2.emlx",
            rfc822: """
            From: Carol <carol@example.com>
            To: Bob <bob@example.com>
            Subject: Arrival
            Date: Tue, 2 Jan 2024 00:00:00 +0000
            Content-Type: text/plain

            New mail
            """,
            account: accountID,
            mailbox: "INBOX.mbox"
        )

        _ = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(name: "update", arguments: [:])
            )
        )

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(name: "list_new", arguments: [:])
            )
        )

        #expect(response.status == 200)
        let payload = try Self.toolPayload(response.body)
        #expect((payload["count"] as? NSNumber)?.intValue == 1)
        let items = payload["items"] as? [[String: Any]]
        #expect(items?.count == 1)
        #expect(items?.first?["subject"] as? String == "Arrival")
        #expect(items?.first?["id"] as? String == "2")
        #expect(payload["nextCursor"] == nil)
        #expect(env.audit.entries().contains { $0.kind == .listNew })
    }

    @Test func authenticatedGetReturnsMessage() async throws {
        let env = try LoopbackFixture()
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(
                    name: "get",
                    arguments: [
                        "accountID": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
                        "placement": "INBOX",
                        "id": "1"
                    ]
                )
            )
        )

        #expect(response.status == 200)
        #expect(response.body.contains("Invoice due"))
        #expect(response.body.contains("Please pay"))
        #expect(response.body.contains("alice@example.com"))
        #expect(response.body.contains("finance@example.com"))
        #expect(try Self.extractJSONString(response.body, key: "bodyAccess") == "granted")
        #expect(env.audit.entries().contains { $0.kind == .get })
    }

    @Test func getWithBodyDeniedReportsNotGranted() async throws {
        let env = try LoopbackFixture(bodyGranted: false)
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(
                    name: "get",
                    arguments: [
                        "accountID": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
                        "placement": "INBOX",
                        "id": "1"
                    ]
                )
            )
        )

        #expect(response.status == 200)
        #expect(response.body.contains("Invoice due"))
        let payload = try Self.toolPayload(response.body)
        #expect(payload["bodyAccess"] as? String == "not_granted")
        #expect(payload["bodyAccessReason"] as? String == "grant")
        #expect(payload["body"] == nil)
        #expect(!response.body.contains("Please pay"))
    }

    @Test func getReportsSanitizedLeakGuardFields() async throws {
        let env = try LoopbackFixture(
            body: "password=hunter2\nPlease pay",
            leakGuard: OutboundLeakGuard(
                policy: OutboundLeakGuardPolicy(
                    enabled: true,
                    scopes: ["AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE/INBOX"],
                    builtInClasses: [.passwordCtx: true]
                )
            )
        )
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(
                    name: "get",
                    arguments: [
                        "accountID": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
                        "placement": "INBOX",
                        "id": "1"
                    ]
                )
            )
        )

        #expect(response.status == 200)
        let payload = try Self.toolPayload(response.body)
        #expect(payload["subjectAccess"] as? String == "granted")
        #expect(payload["bodyAccess"] as? String == "sanitized")
        #expect(payload["bodyAccessReason"] as? String == "leak_guard")
        #expect((payload["sanitizedRules"] as? [String])?.contains("Password patterns") == true)
        #expect(payload["body"] as? String == "password=[REDACTED:passwordCtx]\nPlease pay")
        #expect(payload["note"] == nil)
    }

    @Test func getReportsWithheldConfidentialWhenBlockWhole() async throws {
        let env = try LoopbackFixture(
            body: "password=hunter2\nPlease pay",
            leakGuard: OutboundLeakGuard(
                policy: OutboundLeakGuardPolicy(
                    enabled: true,
                    scopes: ["AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE/INBOX"],
                    builtInClasses: [.passwordCtx: true],
                    bodyHitMode: .blockWhole
                )
            )
        )
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(
                    name: "get",
                    arguments: [
                        "accountID": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
                        "placement": "INBOX",
                        "id": "1"
                    ]
                )
            )
        )

        #expect(response.status == 200)
        let payload = try Self.toolPayload(response.body)
        #expect(payload["bodyAccess"] as? String == "withheld_confidential")
        #expect(payload["bodyAccessReason"] as? String == "leak_guard")
        #expect(payload["body"] == nil)
    }

    @Test func getStealthReplaceIncludesNoteNotSanitizedRules() async throws {
        let rule = CustomLeakRule(
            label: "My name",
            kind: .literal,
            pattern: "Marotron",
            action: .replace,
            actionValue: "John Smith",
            discloseToAgent: false
        )
        let env = try LoopbackFixture(
            body: "From Marotron",
            leakGuard: OutboundLeakGuard(
                policy: OutboundLeakGuardPolicy(
                    enabled: true,
                    scopes: ["AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE/INBOX"],
                    builtInClasses: [:],
                    customRules: [rule]
                )
            )
        )
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(
                    name: "get",
                    arguments: [
                        "accountID": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
                        "placement": "INBOX",
                        "id": "1"
                    ]
                )
            )
        )

        #expect(response.status == 200)
        let payload = try Self.toolPayload(response.body)
        #expect(payload["bodyAccess"] as? String == "granted")
        #expect(payload["bodyAccessReason"] as? String == "grant")
        #expect(payload["sanitizedRules"] == nil)
        #expect((payload["note"] as? String)?.contains("substituted on device") == true)
        #expect(payload["body"] as? String == "From John Smith")
    }

    @Test func initializeReturnsServerCapabilities() async throws {
        let env = try LoopbackFixture()
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Data(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"cursor","version":"1"}}}"#.utf8)
            )
        )

        #expect(response.status == 200)
        #expect(response.body.contains("\"protocolVersion\":\"2025-03-26\""))
        #expect(response.body.contains("\"name\":\"mailgent\""))
        #expect(response.body.contains("\"version\":\"\(MailGentVersion.label)\""))
        #expect(response.body.contains("\"tools\""))
    }

    @Test func toolsListReturnsReadTools() async throws {
        let env = try LoopbackFixture()
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)
            )
        )

        #expect(response.status == 200)
        #expect(response.body.contains("\"name\":\"search\""))
        #expect(response.body.contains("\"name\":\"list\""))
        #expect(response.body.contains("\"name\":\"list_new\""))
        #expect(response.body.contains("\"name\":\"get\""))
        #expect(response.body.contains("\"name\":\"get_attachment\""))
        #expect(response.body.contains("\"name\":\"open_in_mail\""))
        #expect(response.body.contains("\"name\":\"propose_send\""))
        #expect(response.body.contains("\"name\":\"await_propose_send\""))
        #expect(response.body.contains("\"name\":\"await_ask\""))
        #expect(response.body.contains("client socket budget") || response.body.contains("client transport budget"))
        #expect(response.body.contains("\"name\":\"list_accounts\""))
        #expect(!response.body.contains("\"name\":\"listNew\""))
        #expect(!response.body.contains("\"name\":\"list_placements\""))
        #expect(!response.body.contains("\"name\":\"listPlacements\""))
        #expect(!response.body.contains("\"name\":\"listAccounts\""))
        #expect(!response.body.contains("\"name\":\"openInMail\""))
        #expect(!response.body.contains("\"name\":\"proposeSend\""))
        #expect(!response.body.contains("\"name\":\"awaitProposeSend\""))
        #expect(!response.body.contains("\"name\":\"awaitAsk\""))
        #expect(response.body.contains("\"name\":\"create_draft\""))
        #expect(response.body.contains("\"name\":\"update_draft\""))
        #expect(response.body.contains("\"name\":\"set_source\""))
        // Always listed (even when master toggle off) so MCP clients need not reconnect.
        #expect(response.body.contains("\"name\":\"list_secrets\""))
        let json = try #require(JSONSerialization.jsonObject(with: Data(response.body.utf8)) as? [String: Any])
        let result = try #require(json["result"] as? [String: Any])
        let tools = try #require(result["tools"] as? [[String: Any]])
        for name in ["propose_send", "create_draft", "update_draft"] {
            let tool = try #require(tools.first { $0["name"] as? String == name })
            let description = try #require(tool["description"] as? String)
            #expect(description.contains("~/MailGent/Attachments"))
            #expect(description.contains("single approved folder"))
            #expect(description.contains("permission"))
            let schema = try #require(tool["inputSchema"] as? [String: Any])
            let properties = try #require(schema["properties"] as? [String: Any])
            let attachments = try #require(properties["attachments"] as? [String: Any])
            let guidance = try #require(attachments["description"] as? String)
            #expect(guidance.contains("absolute path"))
            #expect(guidance.contains("paths relative"))
            #expect(guidance.contains("~/MailGent/Attachments"))
            #expect(guidance.contains("not automatically approved"))
            let items = try #require(attachments["items"] as? [String: Any])
            let choices = try #require(items["oneOf"] as? [[String: Any]])
            let stringChoice = try #require(choices.first { $0["type"] as? String == "string" })
            #expect((stringChoice["description"] as? String)?.contains("approved") == true)
            let objectChoice = try #require(choices.first { $0["type"] as? String == "object" })
            let objectProperties = try #require(objectChoice["properties"] as? [String: Any])
            let path = try #require(objectProperties["path"] as? [String: Any])
            #expect((path["description"] as? String)?.contains("approved") == true)
        }
    }

    @Test func listSecretsErrorsWhenDisabled() async throws {
        let env = try LoopbackFixture()
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(name: "list_secrets", arguments: [:])
            )
        )
        #expect(response.status == 200)
        #expect(response.body.contains("isError"))
        #expect(response.body.contains("Secret constants are disabled"))
        let entries = env.audit.entries().filter { $0.kind == .listSecrets }
        #expect(entries.count == 1)
        #expect(entries[0].outcome != .ok)
        #expect(!entries[0].responseSummary.contains("+1-555"))
    }

    @Test func listSecretsReturnsAllowlistedWhenEnabled() async throws {
        let env = try LoopbackFixture()
        defer { env.remove() }
        let agent = try env.server.host.authenticate(env.credential)
        var catalog = SecretConstantsCatalog()
        try catalog.upsert(
            SecretConstant(
                name: "phone_mobile",
                label: "Mobile",
                hint: .phone,
                value: "+1-555-0100",
                allowedAgentIDs: [agent.id]
            )
        )
        env.server.host.setSecretConstants(enabled: true, catalog: catalog)

        let list = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Data(#"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#.utf8)
            )
        )
        #expect(list.body.contains("\"name\":\"list_secrets\""))

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(name: "list_secrets", arguments: [:])
            )
        )
        #expect(response.status == 200)
        #expect(!response.body.contains("isError"))
        #expect(response.body.contains("phone_mobile"))
        #expect(response.body.contains("Mobile"))
        #expect(response.body.contains("phone"))
        #expect(!response.body.contains("+1-555-0100"))
        let entries = env.audit.entries().filter { $0.kind == .listSecrets }
        #expect(entries.count == 1)
        #expect(entries[0].outcome == .ok)
        #expect(entries[0].responseSummary.contains("phone_mobile"))
        #expect(!entries[0].responseSummary.contains("+1-555-0100"))
    }

    @Test func awaitProposeSendSoftWaitNotLoggedByDefault() async throws {
        // Soft timeout clamps to ≥1s; keep the human decision pending longer so we get awaiting_user.
        let env = try LoopbackFixture(
            mailOutgoingSender: FakeMailOutgoingSender(),
            agentMayProposeSend: true,
            sendProposalPrompter: { _ in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                return .cancel
            }
        )
        defer { env.remove() }

        let ack = try await Self.proposeSendAck(
            env.server,
            credential: env.credential,
            arguments: ["to": "a@b.c", "subject": "Hi", "body": "Hello"]
        )
        let proposalId = try #require(ack["proposalId"] as? String)
        let before = env.audit.entries().filter { $0.kind == .awaitProposeSend }.count

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: try Self.toolCallJSONObject(
                    name: "await_propose_send",
                    arguments: ["proposalId": proposalId, "timeout": 1]
                )
            )
        )
        let payload = try Self.toolPayload(response.body)
        #expect(payload["status"] as? String == "awaiting_user")
        #expect(env.audit.entries().filter { $0.kind == .awaitProposeSend }.count == before)
    }

    @Test func awaitProposeSendSoftWaitLoggedWhenEnabled() async throws {
        let env = try LoopbackFixture(
            mailOutgoingSender: FakeMailOutgoingSender(),
            agentMayProposeSend: true,
            sendProposalPrompter: { _ in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                return .cancel
            }
        )
        defer { env.remove() }
        env.server.host.setLogAwaitProposeSendSoftWaits(true)

        let ack = try await Self.proposeSendAck(
            env.server,
            credential: env.credential,
            arguments: ["to": "a@b.c", "subject": "Hi", "body": "Hello"]
        )
        let proposalId = try #require(ack["proposalId"] as? String)

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: try Self.toolCallJSONObject(
                    name: "await_propose_send",
                    arguments: ["proposalId": proposalId, "timeout": 1]
                )
            )
        )
        let payload = try Self.toolPayload(response.body)
        #expect(payload["status"] as? String == "awaiting_user")
        #expect(env.audit.entries().contains {
            $0.kind == .awaitProposeSend && $0.detail.hasPrefix("awaiting_user")
        })
    }

    @Test func getAskNeededReturnsAwaitingUserNotError() async throws {
        let env = try LoopbackFixture(
            grantFields: Self.askBodyGrantFields,
            allowConditionalAccessPrompts: true
        )
        defer { env.remove() }

        let started = ContinuousClock.now
        let payload = try await Self.getAskAck(env)
        let elapsed = ContinuousClock.now - started

        #expect(payload["status"] as? String == "awaiting_user")
        #expect(payload["askId"] is String)
        #expect(payload["expiresAt"] is String)
        #expect(payload["pendingFields"] as? [String] == ["Body"])
        #expect(payload["accountID"] as? String == env.accountID)
        #expect(payload["placement"] as? String == "INBOX")
        #expect(payload["id"] as? String == "1")
        #expect(payload["message"] is String)
        #expect(elapsed < .seconds(1))
        #expect(env.server.host.pendingAsks.snapshot(askId: payload["askId"] as! String)?.isPending == true)
    }

    @Test func awaitAskDefaultSoftTimeoutIs25WhenOmitted() async throws {
        let probe = AwaitAskSleepProbe()
        let env = try LoopbackFixture(
            grantFields: Self.askBodyGrantFields,
            allowConditionalAccessPrompts: true,
            pendingAsks: PendingAskRegistry(sleep: probe.sleep)
        )
        defer { env.remove() }

        let ack = try await Self.getAskAck(env)
        let askId = try #require(ack["askId"] as? String)

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: try Self.toolCallJSONObject(name: "await_ask", arguments: ["askId": askId])
            )
        )
        let payload = try Self.toolPayload(response.body)
        #expect(payload["status"] as? String == "awaiting_user")
        #expect(probe.lastSeconds == PendingAskRegistry.defaultSoftTimeoutSeconds)
        #expect(PendingAskRegistry.defaultSoftTimeoutSeconds == 25)
    }

    @Test func awaitAskSoftWaitNotLoggedByDefault() async throws {
        let env = try LoopbackFixture(
            grantFields: Self.askBodyGrantFields,
            allowConditionalAccessPrompts: true
        )
        defer { env.remove() }
        let ack = try await Self.getAskAck(env)
        let askId = try #require(ack["askId"] as? String)
        let before = env.audit.entries().filter { $0.kind == .awaitAsk }.count

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: try Self.toolCallJSONObject(
                    name: "await_ask",
                    arguments: ["askId": askId, "timeout": 1]
                )
            )
        )
        let payload = try Self.toolPayload(response.body)
        #expect(payload["status"] as? String == "awaiting_user")
        #expect(env.audit.entries().filter { $0.kind == .awaitAsk }.count == before)
    }

    @Test func awaitAskSoftWaitLoggedWhenEnabled() async throws {
        let env = try LoopbackFixture(
            grantFields: Self.askBodyGrantFields,
            allowConditionalAccessPrompts: true
        )
        defer { env.remove() }
        env.server.host.setLogAwaitProposeSendSoftWaits(true)
        let ack = try await Self.getAskAck(env)
        let askId = try #require(ack["askId"] as? String)

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: try Self.toolCallJSONObject(
                    name: "await_ask",
                    arguments: ["askId": askId, "timeout": 1]
                )
            )
        )
        let payload = try Self.toolPayload(response.body)
        #expect(payload["status"] as? String == "awaiting_user")
        #expect(env.audit.entries().contains {
            $0.kind == .awaitAsk && $0.detail.hasPrefix("awaiting_user")
        })
    }

    @Test func awaitAskTerminalOutcomesAreAudited() async throws {
        for decision in [PendingAskDecision.allow, .block, .superseded, .dismissed] {
            let env = try LoopbackFixture(
                grantFields: Self.askBodyGrantFields,
                allowConditionalAccessPrompts: true
            )
            defer { env.remove() }
            let ack = try await Self.getAskAck(env)
            let askId = try #require(ack["askId"] as? String)
            #expect(env.server.host.pendingAsks.resolve(askId: askId, decision: decision))
            let payload = try await Self.awaitAskPayload(
                env.server,
                credential: env.credential,
                askId: askId,
                timeout: 1
            )
            let outcome: String = switch decision {
            case .allow: "allow"
            case .block: "block"
            case .superseded: "superseded"
            case .dismissed: "dismissed"
            case .queueFull: "queue_full"
            }
            #expect(payload["outcome"] as? String == outcome)
            #expect(env.audit.entries().contains {
                $0.kind == .awaitAsk && $0.detail.hasPrefix(outcome)
            })
            if decision == .allow || decision == .block {
                #expect(payload["fields"] as? [String] == ["Body"])
            }
        }

        let clock = AwaitAskFakeClock(Date(timeIntervalSince1970: 1_000))
        let clockRegistry = PendingAskRegistry(
            hardTimeoutSeconds: 300,
            now: clock.now,
            sleep: { _ in }
        )
        let clockEnv = try LoopbackFixture(
            grantFields: Self.askBodyGrantFields,
            allowConditionalAccessPrompts: true,
            pendingAsks: clockRegistry
        )
        defer { clockEnv.remove() }
        let clockAck = try await Self.getAskAck(clockEnv)
        let clockId = try #require(clockAck["askId"] as? String)
        clock.instant = Date(timeIntervalSince1970: 1_000 + 301)
        clockRegistry.expireIfNeeded()
        let expiredPayload = try await Self.awaitAskPayload(
            clockEnv.server,
            credential: clockEnv.credential,
            askId: clockId,
            timeout: 1
        )
        #expect(expiredPayload["outcome"] as? String == "expired")
        #expect(clockEnv.audit.entries().contains {
            $0.kind == .awaitAsk && $0.detail.hasPrefix("expired")
        })
    }

    @Test func awaitAskQueueFullReturnsRetryGuidance() async throws {
        let env = try LoopbackFixture(
            grantFields: Self.askBodyGrantFields,
            allowConditionalAccessPrompts: true
        )
        defer { env.remove() }
        let ack = try await Self.getAskAck(env)
        let askId = try #require(ack["askId"] as? String)
        let oldest = Date(timeIntervalSince1970: 4_600)
        #expect(
            env.server.host.pendingAsks.resolve(
                askId: askId,
                decision: .queueFull(retryAfterSeconds: 3421, oldestExpiresAt: oldest)
            )
        )
        let payload = try await Self.awaitAskPayload(
            env.server,
            credential: env.credential,
            askId: askId,
            timeout: 1
        )
        #expect(payload["outcome"] as? String == "queue_full")
        #expect(payload["askId"] as? String == askId)
        #expect(payload["retryAfterSeconds"] as? Int == 3421)
        #expect((payload["message"] as? String)?.contains("Wait and retry") == true)
        #expect(env.audit.entries().contains {
            $0.kind == .awaitAsk && $0.detail.hasPrefix("queue_full")
        })
    }

    @Test func awaitAskUnknownIdErrors() async throws {
        let env = try LoopbackFixture(
            grantFields: Self.askBodyGrantFields,
            allowConditionalAccessPrompts: true
        )
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: try Self.toolCallJSONObject(
                    name: "await_ask",
                    arguments: ["askId": "missing-ask", "timeout": 1]
                )
            )
        )
        #expect(response.body.contains("isError"))
        #expect(response.body.contains("Unknown or expired await_ask askId"))
    }

    @Test func awaitAskWrongAgentIsUnknown() async throws {
        let env = try LoopbackFixture(
            grantFields: Self.askBodyGrantFields,
            allowConditionalAccessPrompts: true
        )
        defer { env.remove() }
        let ack = try await Self.getAskAck(env)
        let askId = try #require(ack["askId"] as? String)

        let otherCredential = "other-agent-token"
        let other = try env.pairing.register(
            name: "Other",
            trustClass: .machineLocal,
            credential: otherCredential
        )
        try env.grants.allow(
            agentID: other.id,
            accountID: env.accountID,
            fields: Self.askBodyGrantFields
        )

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(otherCredential)"],
                body: try Self.toolCallJSONObject(
                    name: "await_ask",
                    arguments: ["askId": askId, "timeout": 1]
                )
            )
        )
        #expect(response.body.contains("isError"))
        #expect(response.body.contains("Unknown or expired await_ask askId"))
        #expect(!response.body.contains("\"outcome\""))
    }

    @Test func identicalSecondGetWhilePendingReturnsSameAskId() async throws {
        let env = try LoopbackFixture(
            grantFields: Self.askBodyGrantFields,
            allowConditionalAccessPrompts: true
        )
        defer { env.remove() }
        let first = try await Self.getAskAck(env)
        let second = try await Self.getAskAck(env)
        #expect(first["askId"] as? String == second["askId"] as? String)
        #expect(first["expiresAt"] as? String == second["expiresAt"] as? String)
    }

    @Test func getAttachmentAskPendingIncludesFilename() async throws {
        let env = try AttachmentLoopbackFixture(
            attachmentContentMode: .ask,
            allowConditionalAccessPrompts: true
        )
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: try Self.toolCallJSONObject(
                    name: "get_attachment",
                    arguments: [
                        "accountID": env.accountID,
                        "placement": "INBOX",
                        "id": "1",
                        "filename": "statement.pdf"
                    ]
                )
            )
        )
        #expect(!response.body.contains("isError"))
        let payload = try Self.toolPayload(response.body)
        #expect(payload["status"] as? String == "awaiting_user")
        #expect(payload["filename"] as? String == "statement.pdf")
        #expect(payload["pendingFields"] as? [String] == ["Attachment content"])
        #expect(payload["askId"] is String)
    }

    @Test func createDraftRejectsTokensWhenSecretConstantsDisabled() async throws {
        let env = try LoopbackFixture()
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(
                    name: "create_draft",
                    arguments: ["body": "Call {{mg:phone_mobile}}"]
                )
            )
        )
        #expect(response.status == 200)
        #expect(response.body.contains("isError"))
        #expect(response.body.contains("Secret constants are disabled"))
    }

    @Test func createDraftAcceptsAllowlistedTokenAndKeepsBodyTokenized() async throws {
        let env = try LoopbackFixture()
        defer { env.remove() }
        let agent = try env.server.host.authenticate(env.credential)
        var catalog = SecretConstantsCatalog()
        try catalog.upsert(
            SecretConstant(
                name: "phone_mobile",
                label: "Mobile",
                hint: .phone,
                value: "+1-555-0100",
                allowedAgentIDs: [agent.id]
            )
        )
        env.server.host.setSecretConstants(enabled: true, catalog: catalog)

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(
                    name: "create_draft",
                    arguments: ["body": "Call {{mg:phone_mobile}}"]
                )
            )
        )
        #expect(response.status == 200)
        #expect(!response.body.contains("isError"))
        #expect(response.body.contains("{{mg:phone_mobile}}"))
        #expect(!response.body.contains("+1-555-0100"))
    }

    @Test func createDraftRejectsNonAllowlistedToken() async throws {
        let env = try LoopbackFixture()
        defer { env.remove() }
        var catalog = SecretConstantsCatalog()
        try catalog.upsert(
            SecretConstant(
                name: "phone_mobile",
                label: "Mobile",
                hint: .phone,
                value: "+1-555-0100",
                allowedAgentIDs: ["other-agent"]
            )
        )
        env.server.host.setSecretConstants(enabled: true, catalog: catalog)

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(
                    name: "create_draft",
                    arguments: ["body": "Call {{mg:phone_mobile}}"]
                )
            )
        )
        #expect(response.status == 200)
        #expect(response.body.contains("isError"))
        #expect(response.body.contains("not allowlisted"))
        #expect(response.body.contains("phone_mobile"))
    }

    @Test func openInMailOpensGrantedMessage() async throws {
        let opener = FakeAppleMailOpener(result: true)
        let env = try LoopbackFixture(
            appleMailOpener: opener,
            agentMayOpenInMail: true,
            internetMessageID: "<hello.42@example.com>"
        )
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(
                    name: "open_in_mail",
                    arguments: [
                        "accountID": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
                        "placement": "INBOX",
                        "id": "1"
                    ]
                )
            )
        )

        #expect(response.status == 200)
        #expect(!response.body.contains("isError"))
        let payload = try Self.toolPayload(response.body)
        #expect((payload["opened"] as? NSNumber)?.boolValue == true)
        #expect(payload["internetMessageID"] as? String == "<hello.42@example.com>")
        #expect(payload["mailURL"] as? String == "message://%3Chello.42%40example.com%3E")
        #expect(opener.openedIDs == ["<hello.42@example.com>"])
        let opened = env.audit.entries().contains { entry in
            entry.kind == .openInMail && entry.outcome == .ok
        }
        #expect(opened)
    }

    @Test func openInMailDeniedWhenSettingOff() async throws {
        let opener = FakeAppleMailOpener(result: true)
        let env = try LoopbackFixture(
            appleMailOpener: opener,
            agentMayOpenInMail: false,
            internetMessageID: "<hello.42@example.com>"
        )
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(
                    name: "open_in_mail",
                    arguments: [
                        "accountID": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
                        "placement": "INBOX",
                        "id": "1"
                    ]
                )
            )
        )

        #expect(response.status == 200)
        #expect(response.body.contains("isError"))
        #expect(response.body.contains("MailGent Settings"))
        #expect(opener.openedIDs.isEmpty)
        #expect(env.audit.entries().contains {
            $0.kind == .openInMail && $0.outcome != .ok
        })
    }

    @Test func openInMailFailsWhenMessageIDMissing() async throws {
        let opener = FakeAppleMailOpener(result: true)
        let env = try LoopbackFixture(appleMailOpener: opener, agentMayOpenInMail: true)
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(
                    name: "open_in_mail",
                    arguments: [
                        "accountID": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
                        "placement": "INBOX",
                        "id": "1"
                    ]
                )
            )
        )

        #expect(response.status == 200)
        #expect(response.body.contains("isError"))
        #expect(response.body.contains("Message-ID"))
        #expect(opener.openedIDs.isEmpty)
        #expect(env.audit.entries().contains {
            $0.kind == .openInMail && $0.outcome != .ok
        })
    }

    @Test func openInMailFailsWhenOpenerUnset() async throws {
        let env = try LoopbackFixture(
            agentMayOpenInMail: true,
            internetMessageID: "<hello.42@example.com>"
        )
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(
                    name: "open_in_mail",
                    arguments: [
                        "accountID": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
                        "placement": "INBOX",
                        "id": "1"
                    ]
                )
            )
        )

        #expect(response.status == 200)
        #expect(response.body.contains("isError"))
        #expect(response.body.contains("opener"))
        #expect(env.audit.entries().contains {
            $0.kind == .openInMail && $0.outcome != .ok
        })
    }

    @Test func openInMailFailsWhenOpenerReturnsFalse() async throws {
        let opener = FakeAppleMailOpener(result: false)
        let env = try LoopbackFixture(
            appleMailOpener: opener,
            agentMayOpenInMail: true,
            internetMessageID: "<hello.42@example.com>"
        )
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(
                    name: "open_in_mail",
                    arguments: [
                        "accountID": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
                        "placement": "INBOX",
                        "id": "1"
                    ]
                )
            )
        )

        #expect(response.status == 200)
        #expect(response.body.contains("isError"))
        #expect(response.body.contains("did not open"))
        #expect(opener.openedIDs == ["<hello.42@example.com>"])
        let failed = env.audit.entries().contains { entry in
            entry.kind == .openInMail && entry.outcome != .ok
        }
        #expect(failed)
    }

    @Test func proposeSendDeniedWhenSettingOff() async throws {
        let outgoing = FakeMailOutgoingSender()
        let env = try LoopbackFixture(
            mailOutgoingSender: outgoing,
            agentMayProposeSend: false,
            sendProposalPrompter: { _ in .send }
        )
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(
                    name: "propose_send",
                    arguments: [
                        "to": "alex@example.com",
                        "subject": "Hi",
                        "body": "Hello"
                    ]
                )
            )
        )

        #expect(response.status == 200)
        #expect(response.body.contains("isError"))
        #expect(response.body.contains("MailGent Settings"))
        #expect(outgoing.deliveries.isEmpty)
        #expect(env.audit.entries().contains {
            $0.kind == .proposeSend && $0.outcome != .ok
        })
    }

    @Test func proposeSendAcksAwaitingUser() async throws {
        let outgoing = FakeMailOutgoingSender()
        let env = try LoopbackFixture(
            mailOutgoingSender: outgoing,
            agentMayProposeSend: true,
            sendProposalPrompter: { _ in .send }
        )
        defer { env.remove() }

        let ack = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Data(
                    """
                    {"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"propose_send","arguments":{"to":["Alex <alex@example.com>"],"subject":"Hi","body":"Hello","cc":"ops@example.com"}}}
                    """.utf8
                )
            )
        )

        #expect(ack.status == 200)
        #expect(!ack.body.contains("isError"))
        let payload = try Self.toolPayload(ack.body)
        #expect(payload["status"] as? String == "awaiting_user")
        #expect(payload["proposalId"] as? String != nil)
        #expect(payload["expiresAt"] as? String != nil)
        #expect(outgoing.deliveries.isEmpty)
        #expect(env.audit.entries().contains {
            $0.kind == .proposeSend && $0.detail.hasPrefix("awaiting_user")
        })
    }

    @Test func proposeSendHumanCancelAuditedWithoutAwait() async throws {
        let env = try LoopbackFixture(
            mailOutgoingSender: FakeMailOutgoingSender(),
            agentMayProposeSend: true,
            sendProposalPrompter: { _ in .cancel }
        )
        defer { env.remove() }

        let ack = try await Self.proposeSendAck(
            env.server,
            credential: env.credential,
            arguments: ["to": "alex@example.com", "subject": "Hi", "body": "Hello"]
        )
        let proposalId = try #require(ack["proposalId"] as? String)

        // Human decision is audited at resolve — not only when an agent later awaits.
        var sawCancel = false
        for _ in 0..<40 {
            if env.audit.entries().contains(where: {
                $0.kind == .proposeSend && $0.detail.hasPrefix("cancelled")
            }) {
                sawCancel = true
                break
            }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(sawCancel)
        #expect(env.audit.entries().contains {
            $0.kind == .proposeSend && $0.detail.hasPrefix("awaiting_user")
        })
        // No await yet → no await_propose_send receipt row.
        #expect(!env.audit.entries().contains { $0.kind == .awaitProposeSend })
        _ = proposalId
    }

    @Test func awaitProposeSendReturnsSendOutcome() async throws {
        let outgoing = FakeMailOutgoingSender()
        let env = try LoopbackFixture(
            mailOutgoingSender: outgoing,
            agentMayProposeSend: true,
            sendProposalPrompter: { _ in .send }
        )
        defer { env.remove() }

        let ack = try await Self.proposeSendAck(
            env.server,
            credential: env.credential,
            arguments: [
                "to": ["Alex <alex@example.com>"],
                "subject": "Hi",
                "body": "Hello",
                "cc": "ops@example.com"
            ]
        )
        let proposalId = try #require(ack["proposalId"] as? String)
        let payload = try await Self.awaitProposeSendPayload(
            env.server,
            credential: env.credential,
            proposalId: proposalId
        )
        #expect(payload["outcome"] as? String == "send")
        #expect(outgoing.deliveries.count == 1)
        #expect(outgoing.deliveries[0].mode == .send)
        #expect(outgoing.deliveries[0].proposal.to == ["Alex <alex@example.com>"])
        #expect(outgoing.deliveries[0].proposal.cc == ["ops@example.com"])
        #expect(env.audit.entries().contains {
            $0.kind == .awaitProposeSend && $0.outcome == .ok && $0.detail.hasPrefix("send")
        })
    }

    /// Confirm UI owns Send handoff (claim → deliver → mark) before the prompter returns;
    /// await must echo `send` without a second AppleScript deliver.
    @Test func awaitProposeSendEchoesWhenConfirmAlreadyDelivered() async throws {
        let outgoing = FakeMailOutgoingSender()
        final class RegistryBox: @unchecked Sendable {
            var registry: PendingProposalRegistry?
        }
        let box = RegistryBox()
        let env = try LoopbackFixture(
            mailOutgoingSender: outgoing,
            agentMayProposeSend: true,
            sendProposalPrompter: { proposal in
                guard let registry = box.registry else { return .cancel }
                #expect(registry.claimDelivery(id: proposal.id))
                do {
                    try outgoing.deliver(proposal, mode: .send)
                } catch {
                    registry.releaseDeliveryClaim(id: proposal.id)
                    return .cancel
                }
                registry.markDeliverySucceeded(id: proposal.id)
                return .send
            }
        )
        defer { env.remove() }
        box.registry = env.server.host.pendingProposals

        let ack = try await Self.proposeSendAck(
            env.server,
            credential: env.credential,
            arguments: ["to": "a@b.c", "subject": "Hi", "body": "Hello"]
        )
        let proposalId = try #require(ack["proposalId"] as? String)
        let payload = try await Self.awaitProposeSendPayload(
            env.server,
            credential: env.credential,
            proposalId: proposalId
        )
        #expect(payload["outcome"] as? String == "send")
        #expect(outgoing.deliveries.count == 1)
        #expect(env.audit.entries().contains {
            $0.kind == .awaitProposeSend && $0.detail.hasPrefix("already_delivered")
        })
    }

    @Test func proposeSendDedupesSameFingerprint() async throws {
        let env = try LoopbackFixture(
            mailOutgoingSender: FakeMailOutgoingSender(),
            agentMayProposeSend: true,
            sendProposalPrompter: { _ in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                return .cancel
            }
        )
        defer { env.remove() }

        let first = try await Self.proposeSendAck(
            env.server,
            credential: env.credential,
            arguments: ["to": "a@b.c", "subject": "Hi", "body": "Hello"]
        )
        let second = try await Self.proposeSendAck(
            env.server,
            credential: env.credential,
            arguments: ["to": "a@b.c", "subject": "Hi", "body": "Hello"]
        )
        #expect(first["proposalId"] as? String == second["proposalId"] as? String)
    }

    @Test func proposeSendRevisionParsesTypedInstructionResults() async throws {
        let env = try LoopbackFixture(
            mailOutgoingSender: FakeMailOutgoingSender(),
            agentMayProposeSend: true,
            sendProposalPrompter: { _ in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                return .cancel
            }
        )
        defer { env.remove() }
        let ack = try await Self.proposeSendAck(
            env.server,
            credential: env.credential,
            arguments: ["to": "a@b.c", "subject": "Hi", "body": "Hello"]
        )
        let proposalID = try #require(ack["proposalId"] as? String)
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
        #expect(
            env.server.host.pendingProposals.publishInterim(
                id: proposalID,
                decision: .attentionRequested,
                payload: ProposalAgentPayload(
                    outcome: "attention_requested",
                    proposalId: proposalID,
                    references: [reference]
                )
            )
        )

        _ = try await Self.proposeSendAck(
            env.server,
            credential: env.credential,
            arguments: [
                "to": "a@b.c",
                "subject": "Hi",
                "body": "Hello",
                "revises": [
                    "proposalId": proposalID,
                    "results": [[
                        "referenceId": "r1",
                        "instructionId": "accurate",
                        "status": "pass",
                        "answer": ["type": "yes_no", "value": true],
                    ]],
                ],
            ]
        )

        #expect(
            env.server.host.pendingProposals.revisionResults(id: proposalID)
                == [
                    ProposalInstructionResult(
                        referenceID: "r1",
                        instructionID: "accurate",
                        status: .pass,
                        answer: .yesNo(true)
                    ),
                ]
        )
    }

    @Test func proposeSendBareAfterAttentionRevisesSameWindow() async throws {
        let prompterCalls = PrompterCallCounter()
        let revisedBodies = RevisionBodyBox()
        let env = try LoopbackFixture(
            mailOutgoingSender: FakeMailOutgoingSender(),
            agentMayProposeSend: true,
            sendProposalPrompter: { _ in
                prompterCalls.increment()
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                return .cancel
            }
        )
        defer { env.remove() }
        env.server.host.pendingProposals.setRevisionHandler { _, proposal, _ in
            revisedBodies.value = proposal.body
        }

        let ack = try await Self.proposeSendAck(
            env.server,
            credential: env.credential,
            arguments: ["to": "a@b.c", "subject": "Hi", "body": "Hello"]
        )
        let proposalID = try #require(ack["proposalId"] as? String)
        // Prompter runs in a fire-and-forget Task after propose_send ack.
        for _ in 0..<40 where prompterCalls.count < 1 {
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        #expect(prompterCalls.count == 1)
        #expect(
            env.server.host.pendingProposals.publishInterim(
                id: proposalID,
                decision: .attentionRequested,
                payload: ProposalPayloadBuilder.attention(
                    proposalId: proposalID,
                    userEdits: ProposalChanges(),
                    references: [],
                    context: nil
                )
            )
        )

        let revised = try await Self.proposeSendAck(
            env.server,
            credential: env.credential,
            arguments: ["to": "a@b.c", "subject": "Hi", "body": "Hello formally"]
        )
        #expect(revised["proposalId"] as? String == proposalID)
        #expect((revised["message"] as? String)?.contains("Updated the open confirm") == true)
        #expect(prompterCalls.count == 1)
        #expect(revisedBodies.value == "Hello formally")
        #expect(env.server.host.pendingProposals.proposal(id: proposalID)?.body == "Hello formally")
    }

    @Test func proposeSendBareErrorsWhenMultipleAwaitingRevision() async throws {
        let env = try LoopbackFixture(
            mailOutgoingSender: FakeMailOutgoingSender(),
            agentMayProposeSend: true,
            sendProposalPrompter: { _ in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                return .cancel
            }
        )
        defer { env.remove() }

        let first = try await Self.proposeSendAck(
            env.server,
            credential: env.credential,
            arguments: ["to": "a@b.c", "subject": "One", "body": "A"]
        )
        let second = try await Self.proposeSendAck(
            env.server,
            credential: env.credential,
            arguments: ["to": "a@b.c", "subject": "Two", "body": "B"]
        )
        let firstID = try #require(first["proposalId"] as? String)
        let secondID = try #require(second["proposalId"] as? String)
        #expect(
            env.server.host.pendingProposals.publishInterim(
                id: firstID,
                decision: .attentionRequested,
                payload: ProposalAgentPayload(outcome: "attention_requested", proposalId: firstID)
            )
        )
        #expect(
            env.server.host.pendingProposals.publishInterim(
                id: secondID,
                decision: .reviseRequested,
                payload: ProposalAgentPayload(outcome: "revise_requested", proposalId: secondID)
            )
        )

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: try Self.toolCallJSONObject(
                    name: "propose_send",
                    arguments: ["to": "a@b.c", "subject": "Three", "body": "C"]
                )
            )
        )
        #expect(response.body.contains("isError"))
        #expect(response.body.contains("Multiple proposals"))
        #expect(response.body.contains(firstID) || response.body.contains(secondID))
    }

@Test func proposeSendAlreadySentAfterSend() async throws {
        let env = try LoopbackFixture(
            mailOutgoingSender: FakeMailOutgoingSender(),
            agentMayProposeSend: true,
            sendProposalPrompter: { _ in .send }
        )
        defer { env.remove() }

        let first = try await Self.proposeSendAck(
            env.server,
            credential: env.credential,
            arguments: ["to": "a@b.c", "subject": "Thanks", "body": "Draft A"]
        )
        let proposalId = try #require(first["proposalId"] as? String)
        let outcome = try await Self.awaitProposeSendPayload(
            env.server,
            credential: env.credential,
            proposalId: proposalId
        )
        #expect(outcome["outcome"] as? String == "send")

        let second = try await Self.proposeSendAck(
            env.server,
            credential: env.credential,
            arguments: ["to": "a@b.c", "subject": "Thanks", "body": "Fresh copy"]
        )
        #expect(second["status"] as? String == "already_sent")
        #expect(second["proposalId"] as? String == proposalId)
        #expect(second["outcome"] as? String == "send")
    }

@Test func proposeSendConflictAcrossAgents() async throws {
        let env = try LoopbackFixture(
            mailOutgoingSender: FakeMailOutgoingSender(),
            agentMayProposeSend: true,
            sendProposalPrompter: { _ in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                return .cancel
            }
        )
        defer { env.remove() }

        let otherCredential = "other-token"
        _ = try env.pairing.register(
            name: "Admin",
            trustClass: .machineLocal,
            credential: otherCredential
        )

        let first = try await Self.proposeSendAck(
            env.server,
            credential: env.credential,
            arguments: ["to": "a@b.c", "subject": "Thanks", "body": "Draft A"]
        )
        let second = try await Self.proposeSendAck(
            env.server,
            credential: otherCredential,
            arguments: ["to": "a@b.c", "subject": "Thanks", "body": "Other draft"]
        )
        #expect(second["status"] as? String == "conflict")
        #expect(second["proposalId"] as? String == first["proposalId"] as? String)
        #expect(second["agentName"] as? String == "Cursor")
    }

@Test func proposeSendDedupesSameEnvelopeDifferentBody() async throws {
        let env = try LoopbackFixture(
            mailOutgoingSender: FakeMailOutgoingSender(),
            agentMayProposeSend: true,
            sendProposalPrompter: { _ in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                return .cancel
            }
        )
        defer { env.remove() }

        let first = try await Self.proposeSendAck(
            env.server,
            credential: env.credential,
            arguments: ["to": "a@b.c", "subject": "Thanks", "body": "Draft A"]
        )
        let second = try await Self.proposeSendAck(
            env.server,
            credential: env.credential,
            arguments: ["to": "a@b.c", "subject": "Thanks", "body": "Fresh copy"]
        )
        #expect(first["proposalId"] as? String == second["proposalId"] as? String)
        #expect(second["status"] as? String == "awaiting_user")
        #expect((second["message"] as? String)?.contains("already open") == true)
    }


    @Test func awaitProposeSendUnknownIdErrors() async throws {
        let env = try LoopbackFixture(
            mailOutgoingSender: FakeMailOutgoingSender(),
            agentMayProposeSend: true,
            sendProposalPrompter: { _ in .cancel }
        )
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(
                    name: "await_propose_send",
                    arguments: ["proposalId": "missing-id"]
                )
            )
        )
        #expect(response.body.contains("isError"))
        #expect(response.body.contains("Unknown") || response.body.contains("proposalId"))
    }

    @Test func awaitProposeSendRejectsAnotherAgentWithoutConsumingInterim() async throws {
        let env = try LoopbackFixture(
            mailOutgoingSender: FakeMailOutgoingSender(),
            agentMayProposeSend: true,
            sendProposalPrompter: { _ in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                return .cancel
            }
        )
        defer { env.remove() }
        let otherCredential = "other-token"
        _ = try env.pairing.register(name: "Other", trustClass: .machineLocal, credential: otherCredential)
        let ack = try await Self.proposeSendAck(
            env.server,
            credential: env.credential,
            arguments: ["to": "a@b.c", "subject": "Private", "body": "Hello"]
        )
        let proposalId = try #require(ack["proposalId"] as? String)
        #expect(env.server.host.pendingProposals.publishInterim(
            id: proposalId,
            decision: .attentionRequested,
            payload: ProposalAgentPayload(outcome: "attention_requested", proposalId: proposalId)
        ))

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(otherCredential)"],
                body: try Self.toolCallJSONObject(
                    name: "await_propose_send",
                    arguments: ["proposalId": proposalId, "timeout": 1]
                )
            )
        )
        #expect(response.body.contains("isError"))
        #expect(!response.body.contains("attention_requested"))
        let owner = try await Self.awaitProposeSendPayload(
            env.server, credential: env.credential, proposalId: proposalId
        )
        #expect(owner["outcome"] as? String == "attention_requested")
    }

    @Test func revisionRejectsAnotherAgentBeforeInspectingItsPayload() async throws {
        let env = try LoopbackFixture(
            agentMayProposeSend: true,
            sendProposalPrompter: { _ in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                return .cancel
            }
        )
        defer { env.remove() }
        let otherCredential = "other-token"
        _ = try env.pairing.register(name: "Other", trustClass: .machineLocal, credential: otherCredential)
        let ack = try await Self.proposeSendAck(
            env.server, credential: env.credential,
            arguments: ["to": "a@b.c", "subject": "Private", "body": "Hello"]
        )
        let proposalId = try #require(ack["proposalId"] as? String)
        #expect(env.server.host.pendingProposals.publishInterim(
            id: proposalId,
            decision: .attentionRequested,
            payload: ProposalAgentPayload(outcome: "attention_requested", proposalId: proposalId)
        ))
        let response = await env.server.handle(LoopbackMCPRequest(
            method: "POST", path: "/mcp",
            headers: ["Authorization": "Bearer \(otherCredential)"],
            body: try Self.toolCallJSONObject(name: "propose_send", arguments: [
                "to": "a@b.c", "subject": "Private", "body": "changed",
                "revises": ["proposalId": proposalId, "results": "invalid"]
            ])
        ))
        #expect(response.body.contains("isError"))
        #expect(response.body.contains("Unknown or expired"))
        let owner = try await Self.awaitProposeSendPayload(
            env.server, credential: env.credential, proposalId: proposalId
        )
        #expect(owner["outcome"] as? String == "attention_requested")
    }

    @Test func awaitProposeSendReportsHandoffInProgress() async throws {
        let env = try LoopbackFixture(
            mailOutgoingSender: FakeMailOutgoingSender(),
            agentMayProposeSend: true,
            sendProposalPrompter: { _ in
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                return .cancel
            }
        )
        defer { env.remove() }
        let ack = try await Self.proposeSendAck(
            env.server,
            credential: env.credential,
            arguments: ["to": "a@b.c", "subject": "Handoff", "body": "Hello"]
        )
        let proposalId = try #require(ack["proposalId"] as? String)
        #expect(env.server.host.pendingProposals.claimDelivery(id: proposalId))
        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: try Self.toolCallJSONObject(
                    name: "await_propose_send",
                    arguments: ["proposalId": proposalId, "timeout": 1]
                )
            )
        )
        let payload = try Self.toolPayload(response.body)
        #expect(payload["status"] as? String == "handing_off")
    }

    @Test func awaitProposeSendReportsPreparationAndFailure() async throws {
        let env = try LoopbackFixture()
        defer { env.remove() }
        let agent = try env.pairing.authenticate(credential: env.credential)
        let proposal = SendProposal(agentName: agent.name, to: ["a@b.c"], subject: "Preparing", body: "Hello")
        guard case .created = env.server.host.pendingProposals.submit(
            agentID: agent.id, proposal: proposal, preparationKey: "synthetic"
        ) else {
            Issue.record("Expected a preparing proposal")
            return
        }
        func awaitPayload() async throws -> [String: Any] {
            let response = await env.server.handle(LoopbackMCPRequest(
                method: "POST", path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: try Self.toolCallJSONObject(name: "await_propose_send", arguments: [
                    "proposalId": proposal.id, "timeout": 1
                ])
            ))
            return try Self.toolPayload(response.body)
        }
        #expect(try await awaitPayload()["status"] as? String == "preparing_attachments")
        env.server.host.pendingProposals.failAttachmentPreparation(id: proposal.id, message: "Synthetic failure")
        let failed = try await awaitPayload()
        #expect(failed["status"] as? String == "attachment_preparation_failed")
        #expect(failed["message"] as? String == "Synthetic failure")
    }

    @Test func proposeSendRejectsAttachmentsWithoutAgentPermission() async throws {
        let captured = ProposalCaptureBox()
        let env = try LoopbackFixture(
            mailOutgoingSender: FakeMailOutgoingSender(),
            agentMayProposeSend: true,
            sendProposalPrompter: { proposal in
                captured.value = proposal
                return .cancel
            }
        )
        defer { env.remove() }
        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: try Self.toolCallJSONObject(
                    name: "propose_send",
                    arguments: [
                        "to": "a@b.c", "subject": "PDF", "body": "Hello",
                        "attachments": ["/Users/example/Documents/test.pdf"]
                    ]
                )
            )
        )
        #expect(response.body.contains("isError"))
        #expect(captured.value == nil)
    }

    @Test func proposeSendStagesAndHandsOffAttachments() async throws {
        let captured = ProposalCaptureBox()
        let outgoing = FakeMailOutgoingSender()
        let env = try LoopbackFixture(
            mailOutgoingSender: outgoing,
            agentMayProposeSend: true,
            sendProposalPrompter: { proposal in
                captured.value = proposal
                return .send
            }
        )
        defer { env.remove() }
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("MailGent-proposal-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("source.txt")
        try Data("synthetic".utf8).write(to: file)
        let agent = try env.pairing.authenticate(credential: env.credential)
        env.server.host.setAttachmentPermissions(agentIDs: [agent.id], allowedRoots: [root.path])
        let response = await env.server.handle(LoopbackMCPRequest(
            method: "POST", path: "/mcp",
            headers: ["Authorization": "Bearer \(env.credential)"],
            body: try Self.toolCallJSONObject(name: "propose_send", arguments: [
                "to": "a@b.c", "subject": "Synthetic", "body": "Hello",
                "attachments": [["path": "source.txt", "filename": "żółć.txt"]]
            ])
        ))
        let ack = try Self.toolPayload(response.body)
        #expect(ack["status"] as? String == "preparing_attachments")
        let id = try #require(ack["proposalId"] as? String)
        var result: [String: Any] = [:]
        for _ in 0..<50 {
            let awaited = await env.server.handle(LoopbackMCPRequest(
                method: "POST", path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: try Self.toolCallJSONObject(name: "await_propose_send", arguments: [
                    "proposalId": id, "timeout": 1
                ])
            ))
            result = try Self.toolPayload(awaited.body)
            if result["outcome"] != nil || result["status"] as? String == "attachment_preparation_failed" { break }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        #expect(result["outcome"] as? String == "send")
        let metadata = try #require(result["attachments"] as? [[String: Any]])
        #expect(metadata.first?["filename"] as? String == "żółć.txt")
        let attachment = try #require(captured.value?.attachments.first)
        #expect(attachment.originalPath == file.path)
        defer {
            let batchDirectory = URL(fileURLWithPath: attachment.stagedPath)
                .deletingLastPathComponent().deletingLastPathComponent()
            try? FileManager.default.removeItem(at: batchDirectory)
        }
        #expect(try Data(contentsOf: URL(fileURLWithPath: attachment.stagedPath)) == Data("synthetic".utf8))
        #expect(outgoing.deliveries.count == 1)
        let proposalRows = env.audit.entries().filter { $0.kind == .proposeSend }
        let initialRows = proposalRows.filter { $0.detail.hasPrefix("preparing_attachments ·") }
        #expect(initialRows.count == 1)
        #expect(initialRows.first?.requestSummary.contains("[redacted]") == true)
        #expect(proposalRows.filter { $0.responseSummary.contains("preparing_attachments") }.count == 1)
        #expect(!response.body.contains(attachment.stagedPath))
    }

    @Test func proposeSendIgnoresContextWhenExperimentalOff() async throws {
        let box = ProposalCaptureBox()
        let env = try LoopbackFixture(
            mailOutgoingSender: FakeMailOutgoingSender(),
            agentMayProposeSend: true,
            proposeSendContextExperimental: false,
            sendProposalPrompter: { proposal in
                box.value = proposal
                return .cancel
            }
        )
        defer { env.remove() }

        let ack = try await Self.proposeSendAck(
            env.server,
            credential: env.credential,
            arguments: [
                "to": ["a@b.c"],
                "subject": "Hi",
                "body": "Hello",
                "context": ["casePath": "../escape", "events": [] as [Any]]
            ]
        )
        let proposalId = try #require(ack["proposalId"] as? String)
        _ = try await Self.awaitProposeSendPayload(
            env.server,
            credential: env.credential,
            proposalId: proposalId
        )
        #expect(box.value?.context == nil)
    }

    @Test func proposeSendParsesContextWhenExperimentalOn() async throws {
        let box = ProposalCaptureBox()
        let env = try LoopbackFixture(
            mailOutgoingSender: FakeMailOutgoingSender(),
            agentMayProposeSend: true,
            proposeSendContextExperimental: true,
            sendProposalPrompter: { proposal in
                box.value = proposal
                return .cancel
            }
        )
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Data(
                    """
                    {"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"propose_send","arguments":{"to":["a@b.c"],"subject":"Hi","body":"Hello","context":{"casePath":"cases/acme","caseLabel":"Acme","events":[{"id":"e1","kind":"note","scope":"private","ownership":"you","at":"2026-10-20T11:40:00Z","summary":"Prep","source":{"vault":{"path":"LOG.md"}}}]}}}}
                    """.utf8
                )
            )
        )

        #expect(response.status == 200)
        #expect(!response.body.contains("isError"))
        let ack = try Self.toolPayload(response.body)
        let proposalId = try #require(ack["proposalId"] as? String)
        _ = try await Self.awaitProposeSendPayload(
            env.server,
            credential: env.credential,
            proposalId: proposalId
        )
        #expect(box.value?.context?.casePath == "cases/acme")
        #expect(box.value?.context?.caseLabel == "Acme")
        #expect(box.value?.context?.events.count == 1)
    }

    @Test func proposeSendRejectsBadContextWhenExperimentalOn() async throws {
        let env = try LoopbackFixture(
            mailOutgoingSender: FakeMailOutgoingSender(),
            agentMayProposeSend: true,
            proposeSendContextExperimental: true,
            sendProposalPrompter: { _ in .cancel }
        )
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Data(
                    """
                    {"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"propose_send","arguments":{"to":["a@b.c"],"subject":"Hi","body":"Hello","context":{"casePath":"../escape","events":[]}}}}
                    """.utf8
                )
            )
        )

        #expect(response.status == 200)
        #expect(response.body.contains("isError"))
        #expect(response.body.contains("relative path") || response.body.contains("casePath"))
    }

    @Test func awaitProposeSendReturnsOpenedInMailOutcome() async throws {
        let outgoing = FakeMailOutgoingSender()
        let env = try LoopbackFixture(
            mailOutgoingSender: outgoing,
            agentMayProposeSend: true,
            sendProposalPrompter: { _ in .openInMail }
        )
        defer { env.remove() }

        let ack = try await Self.proposeSendAck(
            env.server,
            credential: env.credential,
            arguments: ["to": "alex@example.com", "subject": "Hi", "body": "Hello"]
        )
        let proposalId = try #require(ack["proposalId"] as? String)
        let payload = try await Self.awaitProposeSendPayload(
            env.server,
            credential: env.credential,
            proposalId: proposalId
        )
        #expect(payload["outcome"] as? String == "opened_in_mail")
        #expect(outgoing.deliveries[0].mode == .visibleCompose)
    }

    @Test func awaitProposeSendReturnsCancelledOutcome() async throws {
        let outgoing = FakeMailOutgoingSender()
        let env = try LoopbackFixture(
            mailOutgoingSender: outgoing,
            agentMayProposeSend: true,
            sendProposalPrompter: { _ in .cancel }
        )
        defer { env.remove() }

        let ack = try await Self.proposeSendAck(
            env.server,
            credential: env.credential,
            arguments: ["to": "alex@example.com", "subject": "Hi", "body": "Hello"]
        )
        let proposalId = try #require(ack["proposalId"] as? String)
        let payload = try await Self.awaitProposeSendPayload(
            env.server,
            credential: env.credential,
            proposalId: proposalId
        )
        #expect(payload["outcome"] as? String == "cancelled")
        #expect(outgoing.deliveries.isEmpty)
    }

    @Test func awaitProposeSendFailsAfterSendWhenScriptingThrows() async throws {
        let outgoing = FakeMailOutgoingSender(error: .scriptFailed("Mail refused"))
        let env = try LoopbackFixture(
            mailOutgoingSender: outgoing,
            agentMayProposeSend: true,
            sendProposalPrompter: { _ in .send }
        )
        defer { env.remove() }

        let ack = try await Self.proposeSendAck(
            env.server,
            credential: env.credential,
            arguments: ["to": "alex@example.com", "subject": "Hi", "body": "Hello"]
        )
        let proposalId = try #require(ack["proposalId"] as? String)
        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: try Self.toolCallJSONObject(
                    name: "await_propose_send",
                    arguments: ["proposalId": proposalId, "timeout": 5]
                )
            )
        )

        #expect(response.body.contains("isError"))
        #expect(response.body.contains("Mail refused"))
        #expect(outgoing.deliveries.count == 1)
        #expect(env.audit.entries().contains {
            $0.kind == .awaitProposeSend && $0.outcome != .ok
        })
    }

    @Test func awaitProposeSendAfterFailedDeliverDoesNotReportBareSendOnRetry() async throws {
        let outgoing = FakeMailOutgoingSender(error: .scriptFailed("Mail refused"))
        let env = try LoopbackFixture(
            mailOutgoingSender: outgoing,
            agentMayProposeSend: true,
            sendProposalPrompter: { _ in .send }
        )
        defer { env.remove() }

        let ack = try await Self.proposeSendAck(
            env.server,
            credential: env.credential,
            arguments: ["to": "alex@example.com", "subject": "Hi", "body": "Hello"]
        )
        let proposalId = try #require(ack["proposalId"] as? String)

        let first = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: try Self.toolCallJSONObject(
                    name: "await_propose_send",
                    arguments: ["proposalId": proposalId, "timeout": 5]
                )
            )
        )
        #expect(first.body.contains("isError"))
        #expect(outgoing.deliveries.count == 1)

        // Mail may have accepted the Apple Event despite an error; do not retry it.
        let second = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: try Self.toolCallJSONObject(
                    name: "await_propose_send",
                    arguments: ["proposalId": proposalId, "timeout": 5]
                )
            )
        )
        let payload = try Self.toolPayload(second.body)
        #expect(payload["status"] as? String == "delivery_unknown")
        #expect(payload["outcome"] as? String != "send")
        #expect(outgoing.deliveries.count == 1)
    }

    @Test func awaitProposeSendDoesNotRetryAmbiguousDelivery() async throws {
        let outgoing = FakeMailOutgoingSender(error: .scriptFailed("Mail refused"))
        let env = try LoopbackFixture(
            mailOutgoingSender: outgoing,
            agentMayProposeSend: true,
            sendProposalPrompter: { _ in .send }
        )
        defer { env.remove() }

        let ack = try await Self.proposeSendAck(
            env.server,
            credential: env.credential,
            arguments: ["to": "alex@example.com", "subject": "Hi", "body": "Hello"]
        )
        let proposalId = try #require(ack["proposalId"] as? String)

        let first = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: try Self.toolCallJSONObject(
                    name: "await_propose_send",
                    arguments: ["proposalId": proposalId, "timeout": 5]
                )
            )
        )
        #expect(first.body.contains("isError"))
        #expect(outgoing.deliveries.count == 1)

        outgoing.error = nil
        let response = await env.server.handle(LoopbackMCPRequest(
            method: "POST",
            path: "/mcp",
            headers: ["Authorization": "Bearer \(env.credential)"],
            body: try Self.toolCallJSONObject(name: "await_propose_send", arguments: ["proposalId": proposalId])
        ))
        let payload = try Self.toolPayload(response.body)
        #expect(payload["status"] as? String == "delivery_unknown")
        #expect(outgoing.deliveries.count == 1)
    }

    @Test func proposeSendRejectsEmptyPlacementSenderWhenRevealOff() async throws {
        let outgoing = FakeMailOutgoingSender()
        let env = try ProposeSendIdentityFixture(
            mailOutgoingSender: outgoing,
            revealAccountsWithNoPlacements: false,
            sendProposalPrompter: { _ in .send }
        )
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(
                    name: "propose_send",
                    arguments: [
                        "to": "alex@example.com",
                        "subject": "Hi",
                        "body": "Hello",
                        "sender": env.emailB.uppercased()
                    ]
                )
            )
        )

        #expect(response.status == 200)
        #expect(response.body.contains("isError"))
        #expect(response.body.contains("list_accounts"))
        #expect(response.body.contains(env.emailA))
        #expect(!response.body.contains(env.emailB))
        #expect(outgoing.deliveries.isEmpty)
    }

    @Test func proposeSendAllowsSenderFromEmptyPlacementAccountWhenRevealOn() async throws {
        let outgoing = FakeMailOutgoingSender()
        let env = try ProposeSendIdentityFixture(
            mailOutgoingSender: outgoing,
            revealAccountsWithNoPlacements: true,
            sendProposalPrompter: { _ in .send }
        )
        defer { env.remove() }

        let ack = try await Self.proposeSendAck(
            env.server,
            credential: env.credential,
            arguments: [
                "to": "alex@example.com",
                "subject": "Hi",
                "body": "Hello",
                "sender": env.emailB.uppercased()
            ]
        )
        let proposalId = try #require(ack["proposalId"] as? String)
        _ = try await Self.awaitProposeSendPayload(
            env.server,
            credential: env.credential,
            proposalId: proposalId
        )
        #expect(outgoing.deliveries.count == 1)
        #expect(outgoing.deliveries[0].proposal.sender == env.emailB.uppercased())
    }

    @Test func proposeSendAllowsGmailDotEquivalentSender() async throws {
        let outgoing = FakeMailOutgoingSender()
        let env = try ProposeSendIdentityFixture(
            mailOutgoingSender: outgoing,
            sendProposalPrompter: { _ in .send }
        )
        defer { env.remove() }

        // list_accounts has marotron@gmail.com; dotted form is the same Gmail mailbox.
        let ack = try await Self.proposeSendAck(
            env.server,
            credential: env.credential,
            arguments: [
                "to": "alex@example.com",
                "subject": "Hi",
                "body": "Hello",
                "sender": "m.arotron@gmail.com"
            ]
        )
        let proposalId = try #require(ack["proposalId"] as? String)
        _ = try await Self.awaitProposeSendPayload(
            env.server,
            credential: env.credential,
            proposalId: proposalId
        )
        #expect(outgoing.deliveries.count == 1)
        #expect(outgoing.deliveries[0].proposal.sender == "m.arotron@gmail.com")
    }

    @Test func proposeSendRejectsUnknownSender() async throws {
        let outgoing = FakeMailOutgoingSender()
        let env = try ProposeSendIdentityFixture(
            mailOutgoingSender: outgoing,
            sendProposalPrompter: { _ in .send }
        )
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(
                    name: "propose_send",
                    arguments: [
                        "to": "alex@example.com",
                        "subject": "Hi",
                        "body": "Hello",
                        "sender": "nobody@example.com"
                    ]
                )
            )
        )

        #expect(response.status == 200)
        #expect(response.body.contains("isError"))
        #expect(response.body.contains("list_accounts"))
        #expect(response.body.contains(env.emailA))
        #expect(outgoing.deliveries.isEmpty)
    }

    @Test func listAccountsOmitsEmptyPlacementsByDefault() async throws {
        let env = try ProposeSendIdentityFixture(
            mailOutgoingSender: FakeMailOutgoingSender(),
            sendProposalPrompter: { _ in .cancel }
        )
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_accounts","arguments":{}}}"#.utf8)
            )
        )

        #expect(response.status == 200)
        #expect(!response.body.contains("isError"))
        let payload = try Self.toolPayload(response.body)
        let accounts = payload["accounts"] as? [[String: Any]]
        #expect(accounts?.count == 1)
        let byEmail = Dictionary(
            uniqueKeysWithValues: (accounts ?? []).compactMap { row -> (String, [String])? in
                guard let email = row["email"] as? String,
                      let placements = row["placements"] as? [String]
                else { return nil }
                return (email, placements)
            }
        )
        #expect(byEmail[env.emailA] == ["INBOX"])
        #expect(byEmail[env.emailB] == nil)
        #expect(env.audit.entries().contains { $0.kind == .listAccounts })
    }

    @Test func listAccountsIncludesEmptyPlacementsWhenRevealOn() async throws {
        let env = try ProposeSendIdentityFixture(
            mailOutgoingSender: FakeMailOutgoingSender(),
            revealAccountsWithNoPlacements: true,
            sendProposalPrompter: { _ in .cancel }
        )
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Data(#"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_accounts","arguments":{}}}"#.utf8)
            )
        )

        #expect(response.status == 200)
        #expect(!response.body.contains("isError"))
        let payload = try Self.toolPayload(response.body)
        let accounts = payload["accounts"] as? [[String: Any]]
        #expect(accounts?.count == 2)
        let byEmail = Dictionary(
            uniqueKeysWithValues: (accounts ?? []).compactMap { row -> (String, [String])? in
                guard let email = row["email"] as? String,
                      let placements = row["placements"] as? [String]
                else { return nil }
                return (email, placements)
            }
        )
        #expect(byEmail[env.emailA] == ["INBOX"])
        #expect(byEmail[env.emailB] == [])
        #expect(env.audit.entries().contains { $0.kind == .listAccounts })
    }

    @Test func authenticatedGetAttachmentReturnsPathJSON() async throws {
        let env = try AttachmentLoopbackFixture(attachmentContent: true)
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(
                    name: "get_attachment",
                    arguments: [
                        "accountID": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
                        "placement": "INBOX",
                        "id": "1",
                        "filename": "statement.pdf"
                    ]
                )
            )
        )

        #expect(response.status == 200)
        #expect(!response.body.contains("isError"))
        let payload = try Self.toolPayload(response.body)
        #expect(payload["attachmentContentAccess"] as? String == "granted")
        let path = try #require(payload["path"] as? String)
        #expect(FileManager.default.fileExists(atPath: path))
        #expect(try Data(contentsOf: URL(fileURLWithPath: path)) == env.pdfBytes)
        let attach = try #require(env.audit.entries().last { $0.kind == .getAttachment })
        let auditJSON = jsonObject(attach.responseSummary)
        #expect(auditJSON["path"] as? String == "statement.pdf")
        #expect(attach.messages.first?.fields.attachmentContent == true)
    }

    @Test func getAttachmentDeniedContentReturnsNotGrantedWithoutIsError() async throws {
        let env = try AttachmentLoopbackFixture(attachmentContent: false)
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(
                    name: "get_attachment",
                    arguments: [
                        "accountID": "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE",
                        "placement": "INBOX",
                        "id": "1",
                        "filename": "statement.pdf"
                    ]
                )
            )
        )

        #expect(response.status == 200)
        #expect(!response.body.contains("isError"))
        let payload = try Self.toolPayload(response.body)
        #expect(payload["attachmentContentAccess"] as? String == "not_granted")
        #expect(payload["path"] == nil)
    }

    @Test func setSourceDeniedWhenSettingOff() async throws {
        let controller = FakeMailSourceController(agentMayChangeSource: false)
        let env = try LoopbackFixture(sourceController: controller)
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(name: "set_source", arguments: ["source": "liveMail"])
            )
        )

        #expect(response.status == 200)
        #expect(response.body.contains("isError"))
        #expect(response.body.contains("MailGent Settings"))
        #expect(controller.source == .fixture)
        #expect(env.audit.entries().contains { $0.kind == .setSource && $0.outcome != .ok })
    }

    @Test func setSourceSwitchesWhenSettingOn() async throws {
        let controller = FakeMailSourceController(agentMayChangeSource: true)
        let env = try LoopbackFixture(sourceController: controller)
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(name: "set_source", arguments: ["source": "liveMail"])
            )
        )

        #expect(response.status == 200)
        #expect(!response.body.contains("isError"))
        let payload = try Self.toolPayload(response.body)
        #expect(payload["source"] as? String == "liveMail")
        #expect((payload["agentMayChangeSource"] as? NSNumber)?.boolValue == true)
        #expect(controller.source == .liveMail)
        #expect(env.audit.entries().contains { $0.kind == .setSource && $0.outcome == .ok })
    }

    @Test func statusIncludesSourceWhenControllerBound() async throws {
        let controller = FakeMailSourceController(agentMayChangeSource: false)
        let env = try LoopbackFixture(sourceController: controller)
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(name: "status", arguments: [:])
            )
        )

        #expect(response.status == 200)
        let payload = try Self.toolPayload(response.body)
        #expect(payload["source"] as? String == "fixture")
        #expect((payload["agentMayChangeSource"] as? NSNumber)?.boolValue == false)
        let status = try #require(env.audit.entries().last { $0.kind == .status })
        let logged = jsonObject(status.responseSummary)
        #expect(logged["source"] as? String == "fixture")
        #expect(logged["lastIngestAt"] is String)
        #expect(intValue(logged["indexedCount"]) == 1)
        #expect(status.requestSummary == "{}")
    }

    @Test func authenticatedCreateAndUpdateDraft() async throws {
        let env = try LoopbackFixture()
        defer { env.remove() }

        let create = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(
                    name: "create_draft",
                    arguments: ["body": "Hello Ava"]
                )
            )
        )
        #expect(create.status == 200)
        #expect(create.body.contains("Hello Ava"))
        #expect(create.body.contains("draftID"))
        #expect(create.body.contains("v1"))
        #expect(env.audit.entries().contains { $0.kind == .createDraft })

        let draftID = try Self.extractJSONString(create.body, key: "draftID")
        let update = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Self.toolCallJSON(
                    name: "update_draft",
                    arguments: ["draftID": draftID, "body": "Hello Ava — revised"]
                )
            )
        )
        #expect(update.status == 200)
        #expect(update.body.contains("Hello Ava — revised"))
        #expect(update.body.contains("v2"))
        #expect(env.audit.entries().contains { $0.kind == .updateDraft })

        let versions = try env.server.host.ledger.list(draftID: draftID)
        #expect(versions.map(\.label) == ["v2", "v1"])
        #expect(try env.server.host.ledger.copy(versionID: versions[0].id) == "Hello Ava — revised")
    }

    @Test func draftAttachmentSnapshotsRequireOptInAndRemainPrivate() async throws {
        let env = try LoopbackFixture()
        defer { env.remove() }
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("MailGent-draft-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("sample.txt")
        try Data("first".utf8).write(to: source)

        func call(_ name: String, _ arguments: [String: Any], credential: String) async throws -> LoopbackMCPResponse {
            await env.server.handle(LoopbackMCPRequest(
                method: "POST", path: "/mcp",
                headers: ["Authorization": "Bearer \(credential)"],
                body: try Self.toolCallJSONObject(name: name, arguments: arguments)
            ))
        }

        let arguments: [String: Any] = ["body": "draft", "attachments": [source.path]]
        let denied = try await call("create_draft", arguments, credential: env.credential)
        #expect(denied.body.contains("isError"))
        let agent = try env.pairing.authenticate(credential: env.credential)
        env.server.host.setAttachmentPermissions(agentIDs: [agent.id], allowedRoots: [root.path])
        let created = try await call("create_draft", arguments, credential: env.credential)
        #expect(!created.body.contains("isError"))
        #expect(!created.body.contains(root.path))
        let createdPayload = try Self.toolPayload(created.body)
        let draftID = try #require(createdPayload["draftID"] as? String)
        let metadata = try #require(createdPayload["attachments"] as? [[String: Any]])
        #expect(metadata.first?["filename"] as? String == "sample.txt")
        #expect(metadata.first?["byteCount"] as? Int == 5)
        #expect(metadata.first?["sha256"] is String)
        #expect(metadata.first?["stagedPath"] == nil)
        let auditEntry = try #require(env.audit.entries().first { $0.kind == .createDraft })
        #expect(auditEntry.requestSummary.contains("[redacted]"))
        #expect(!env.audit.entries().contains { $0.requestSummary.contains(root.path) })

        try Data("second".utf8).write(to: source)
        let preserved = try await call("update_draft", ["draftID": draftID, "body": "v2"], credential: env.credential)
        #expect(!preserved.body.contains("isError"))
        let cleared = try await call(
            "update_draft", ["draftID": draftID, "body": "v3", "attachments": []], credential: env.credential
        )
        #expect((try Self.toolPayload(cleared.body)["attachments"] as? [[String: Any]])?.isEmpty == true)
        let versions = try env.server.host.ledger.list(draftID: draftID)
        #expect(versions.count == 3)
        #expect(versions[0].attachments.isEmpty)
        let snapshot = try #require(versions[1].attachments.first)
        #expect(snapshot == versions[2].attachments.first)
        #expect(try Data(contentsOf: URL(fileURLWithPath: snapshot.stagedPath)) == Data("first".utf8))
    }

    @Test func draftAttachmentsRejectInvalidRequestsAndOtherAgents() async throws {
        let env = try LoopbackFixture()
        defer { env.remove() }
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("MailGent-draft-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("sample.txt")
        try Data("first".utf8).write(to: source)
        let agent = try env.pairing.authenticate(credential: env.credential)
        env.server.host.setAttachmentPermissions(agentIDs: [agent.id], allowedRoots: [root.path])

        func call(_ name: String, _ arguments: [String: Any], credential: String) async throws -> LoopbackMCPResponse {
            await env.server.handle(LoopbackMCPRequest(
                method: "POST", path: "/mcp",
                headers: ["Authorization": "Bearer \(credential)"],
                body: try Self.toolCallJSONObject(name: name, arguments: arguments)
            ))
        }
        let created = try await call(
            "create_draft", ["body": "original", "attachments": [["path": source.path]]], credential: env.credential
        )
        let draftID = try Self.extractJSONString(created.body, key: "draftID")
        let renamed = try await call("update_draft", [
            "draftID": draftID, "body": "bad",
            "attachments": [["path": "sample.txt", "filename": "other.txt"]]
        ], credential: env.credential)
        #expect(!renamed.body.contains("isError"))
        let renamedMetadata = try #require(try Self.toolPayload(renamed.body)["attachments"] as? [[String: Any]])
        #expect(renamedMetadata.first?["filename"] as? String == "other.txt")
        let outside = try await call("update_draft", [
            "draftID": draftID, "body": "bad", "attachments": ["/outside/sample.txt"]
        ], credential: env.credential)
        #expect(outside.body.contains("isError"))
        #expect(!outside.body.contains("/outside/sample.txt"))

        let otherCredential = "other-token"
        _ = try env.pairing.register(name: "Other", trustClass: .machineLocal, credential: otherCredential)
        let other = try await call(
            "update_draft", ["draftID": draftID, "body": "bad"], credential: otherCredential
        )
        #expect(other.body.contains("isError"))
        #expect(try env.server.host.ledger.list(draftID: draftID).count == 2)

        let proposed = try await call("propose_send", [
            "to": "a@b.c", "subject": "PDF", "body": "draft", "attachments": [source.path]
        ], credential: env.credential)
        #expect(proposed.body.contains("isError"))
        #expect(proposed.body.contains("disabled"))
        #expect(!proposed.body.contains(source.path))
    }

    @Test func initializedNotificationReturnsAccepted() async throws {
        let env = try LoopbackFixture()
        defer { env.remove() }

        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8)
            )
        )

        #expect(response.status == 202)
        #expect(response.body.isEmpty)
    }

    @Test func concurrentStatusCallsWithMainActorSourceDoNotHang() async throws {
        let controller = BlockingMailSourceController(
            snapshot: {
                await MainActor.run {
                    MailSourceSnapshot(source: .fixture, agentMayChangeSource: false)
                }
            },
            setSource: { source in
                await MainActor.run {
                    MailSourceSnapshot(source: source, agentMayChangeSource: true)
                }
            }
        )
        let env = try LoopbackFixture(sourceController: controller)
        defer { env.remove() }
        let box = ServerBox(env.server)
        let credential = env.credential

        await withTaskGroup(of: Int.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    let response = await box.server.handle(
                        LoopbackMCPRequest(
                            method: "POST",
                            path: "/mcp",
                            headers: ["Authorization": "Bearer \(credential)"],
                            body: Self.toolCallJSON(name: "status", arguments: [:])
                        )
                    )
                    return response.status
                }
            }
            var statuses: [Int] = []
            for await status in group {
                statuses.append(status)
            }
            #expect(statuses.allSatisfy { $0 == 200 })
            #expect(statuses.count == 8)
        }
    }

    private static func toolCallJSON(name: String, arguments: [String: String]) -> Data {
        let args = arguments
            .map { "\"\($0.key)\":\"\($0.value)\"" }
            .joined(separator: ",")
        let json = """
        {"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"\(name)","arguments":{\(args)}}}
        """
        return Data(json.utf8)
    }

    private static func toolCallJSONObject(name: String, arguments: [String: Any]) throws -> Data {
        let envelope: [String: Any] = [
            "jsonrpc": "2.0",
            "id": 1,
            "method": "tools/call",
            "params": [
                "name": name,
                "arguments": arguments
            ]
        ]
        return try JSONSerialization.data(withJSONObject: envelope)
    }

    private static let askBodyGrantFields = GrantFields(
        subjectMode: .on,
        fromMode: .on,
        toMode: .on,
        ccMode: .on,
        dateMode: .on,
        bodyMode: .ask
    )

    private static func getAskAck(_ env: LoopbackFixture) async throws -> [String: Any] {
        let response = await env.server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(env.credential)"],
                body: try toolCallJSONObject(
                    name: "get",
                    arguments: [
                        "accountID": env.accountID,
                        "placement": "INBOX",
                        "id": "1"
                    ]
                )
            )
        )
        #expect(!response.body.contains("isError"))
        return try toolPayload(response.body)
    }

    private static func awaitAskPayload(
        _ server: LoopbackMCPServer,
        credential: String,
        askId: String,
        timeout: Double = 1
    ) async throws -> [String: Any] {
        let response = await server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(credential)"],
                body: try toolCallJSONObject(
                    name: "await_ask",
                    arguments: ["askId": askId, "timeout": timeout]
                )
            )
        )
        if response.body.contains("isError") {
            return try toolPayload(response.body)
        }
        return try toolPayload(response.body)
    }

    private static func proposeSendAck(
        _ server: LoopbackMCPServer,
        credential: String,
        arguments: [String: Any]
    ) async throws -> [String: Any] {
        let response = await server.handle(
            LoopbackMCPRequest(
                method: "POST",
                path: "/mcp",
                headers: ["Authorization": "Bearer \(credential)"],
                body: try toolCallJSONObject(name: "propose_send", arguments: arguments)
            )
        )
        #expect(!response.body.contains("isError"))
        return try toolPayload(response.body)
    }

    private static func awaitProposeSendPayload(
        _ server: LoopbackMCPServer,
        credential: String,
        proposalId: String,
        timeout: Double = 5
    ) async throws -> [String: Any] {
        // Prompter runs in a fire-and-forget Task after propose_send ack.
        for _ in 0..<40 {
            let response = await server.handle(
                LoopbackMCPRequest(
                    method: "POST",
                    path: "/mcp",
                    headers: ["Authorization": "Bearer \(credential)"],
                    body: try toolCallJSONObject(
                        name: "await_propose_send",
                        arguments: ["proposalId": proposalId, "timeout": timeout]
                    )
                )
            )
            if response.body.contains("isError") {
                return try toolPayload(response.body)
            }
            let payload = try toolPayload(response.body)
            if payload["outcome"] != nil {
                return payload
            }
            // Soft still-awaiting: brief pause then retry.
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        throw DraftLedgerError.notFound
    }

    /// Pull a string value from the nested MCP tool JSON text payload.
    private static func extractJSONString(_ responseBody: String, key: String) throws -> String {
        let obj = try toolPayload(responseBody)
        guard let value = obj[key] as? String else {
            throw DraftLedgerError.notFound
        }
        return value
    }

    private static func toolPayload(_ responseBody: String) throws -> [String: Any] {
        struct RPC: Decodable {
            struct Result: Decodable {
                struct Content: Decodable {
                    let text: String
                }
                let content: [Content]
            }
            let result: Result
        }
        let rpc = try JSONDecoder().decode(RPC.self, from: Data(responseBody.utf8))
        guard let text = rpc.result.content.first?.text,
              let data = text.data(using: .utf8),
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            throw DraftLedgerError.notFound
        }
        return obj
    }
}

private func jsonObject(_ text: String) -> [String: Any] {
    guard let data = text.data(using: .utf8),
          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return [:] }
    return obj
}

private func intValue(_ any: Any?) -> Int? {
    switch any {
    case let n as Int: n
    case let n as NSNumber: n.intValue
    default: nil
    }
}

/// Two accounts so MCP list/search/status can prove account scoping and freshness.
private struct MultiAccountLoopbackFixture {
    let root: FixtureTree
    let db: URL
    let credential = "secret-token"
    let accountA = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
    let accountB = "BBBBBBBB-CCCC-DDDD-EEEE-FFFFFFFFFFFF"
    let audit: AuditLog
    let server: LoopbackMCPServer

    init(grantAccountIDs: [String]? = nil) throws {
        root = try FixtureTree()
        try root.writeEmlx(
            named: "1.emlx",
            rfc822: """
            From: A <a@example.com>
            To: Bob <bob@example.com>
            Subject: Alpha A
            Date: Mon, 1 Jan 2024 00:00:00 +0000
            Content-Type: text/plain

            alpha
            """,
            account: accountA,
            mailbox: "INBOX.mbox"
        )
        try root.writeEmlx(
            named: "2.emlx",
            rfc822: """
            From: B <b@example.com>
            To: Bob <bob@example.com>
            Subject: Alpha B
            Date: Wed, 3 Jan 2024 00:00:00 +0000
            Content-Type: text/plain

            alpha
            """,
            account: accountB,
            mailbox: "INBOX.mbox"
        )

        db = FileManager.default.temporaryDirectory
            .appendingPathComponent("MailGent-mcp-multi-\(UUID().uuidString).sqlite")
        let index = try MailboxIndex(store: MailStore(root: root.mail), databaseURL: db)
        _ = try index.ingest()

        audit = AuditLog()
        let pairing = Pairing(audit: audit)
        let agent = try pairing.register(
            name: "Cursor",
            trustClass: .machineLocal,
            credential: credential
        )
        let grants = GrantGate()
        let allowed = grantAccountIDs ?? [accountA, accountB]
        for accountID in allowed {
            try grants.allow(agentID: agent.id, accountID: accountID)
        }
        let gateway = AgentReadAPI(
            read: ReadAPI(index: index),
            pairing: pairing,
            grants: grants,
            audit: audit
        )
        server = LoopbackMCPServer(gateway: gateway)
    }

    func remove() {
        root.remove()
        try? FileManager.default.removeItem(at: db)
    }
}

private struct LoopbackFixture {
    let root: FixtureTree
    let db: URL
    let credential = "secret-token"
    let accountID = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
    let audit: AuditLog
    let pairing: Pairing
    let grants: GrantGate
    let server: LoopbackMCPServer

    init(
        bodyGranted: Bool = true,
        grantFields: GrantFields? = nil,
        allowConditionalAccessPrompts: Bool = false,
        pendingAsks: PendingAskRegistry = PendingAskRegistry(),
        sourceController: (any MailSourceControlling)? = nil,
        appleMailOpener: (any AppleMailOpening)? = nil,
        agentMayOpenInMail: Bool = false,
        mailOutgoingSender: (any MailOutgoingSending)? = nil,
        agentMayProposeSend: Bool = false,
        proposeSendContextExperimental: Bool = false,
        sendProposalPrompter: (@Sendable (SendProposal) async -> SendProposalDecision)? = nil,
        internetMessageID: String? = nil,
        subject: String = "Invoice due",
        body: String = "Please pay",
        leakGuard: OutboundLeakGuard = OutboundLeakGuard()
    ) throws {
        root = try FixtureTree()
        let messageIDHeader = internetMessageID.map { "Message-ID: \($0)\n" } ?? ""
        try root.writeEmlx(
            named: "1.emlx",
            rfc822: """
            From: Alice <alice@example.com>
            To: Bob <bob@example.com>
            Cc: Finance <finance@example.com>
            Subject: \(subject)
            Date: Mon, 1 Jan 2024 00:00:00 +0000
            \(messageIDHeader)Content-Type: text/plain

            \(body)
            """,
            account: accountID,
            mailbox: "INBOX.mbox"
        )

        db = FileManager.default.temporaryDirectory
            .appendingPathComponent("MailGent-mcp-\(UUID().uuidString).sqlite")
        let index = try MailboxIndex(store: MailStore(root: root.mail), databaseURL: db)
        _ = try index.ingest()

        audit = AuditLog()
        pairing = Pairing(audit: audit)
        let agent = try pairing.register(
            name: "Cursor",
            trustClass: .machineLocal,
            credential: credential
        )
        grants = GrantGate()
        let fields = grantFields ?? GrantFields(envelope: true, body: bodyGranted)
        try grants.allow(
            agentID: agent.id,
            accountID: accountID,
            fields: fields
        )
        let gateway = AgentReadAPI(
            read: ReadAPI(index: index),
            pairing: pairing,
            grants: grants,
            leakGuard: leakGuard,
            audit: audit,
            allowConditionalAccessPrompts: allowConditionalAccessPrompts,
            pendingAsks: pendingAsks
        )
        server = LoopbackMCPServer(
            gateway: gateway,
            sourceController: sourceController,
            appleMailOpener: appleMailOpener,
            agentMayOpenInMail: agentMayOpenInMail,
            mailOutgoingSender: mailOutgoingSender,
            agentMayProposeSend: agentMayProposeSend,
            proposeSendContextExperimental: proposeSendContextExperimental,
            sendProposalPrompter: sendProposalPrompter
        )
    }

    func remove() {
        root.remove()
        try? FileManager.default.removeItem(at: db)
    }
}

private final class AwaitAskSleepProbe: @unchecked Sendable {
    nonisolated(unsafe) var lastSeconds: TimeInterval?

    var sleep: @Sendable (Duration) async throws -> Void {
        { [self] duration in
            let seconds = Double(duration.components.seconds)
                + Double(duration.components.attoseconds) / 1e18
            self.lastSeconds = seconds
        }
    }
}

private final class AwaitAskFakeClock: @unchecked Sendable {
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

/// Two accounts; only A is granted. B has empty placements unless reveal is on.
private struct ProposeSendIdentityFixture {
    let root: FixtureTree
    let db: URL
    let accountsDB: URL
    let credential = "secret-token"
    let accountA = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
    let accountB = "BBBBBBBB-CCCC-DDDD-EEEE-FFFFFFFFFFFF"
    let emailA = "marotron@gmail.com"
    let emailB = "nite.ma.roux@gmail.com"
    let audit: AuditLog
    let server: LoopbackMCPServer

    init(
        mailOutgoingSender: (any MailOutgoingSending)?,
        revealAccountsWithNoPlacements: Bool = false,
        sendProposalPrompter: (@Sendable (SendProposal) async -> SendProposalDecision)?
    ) throws {
        root = try FixtureTree()
        try root.writeEmlx(
            named: "1.emlx",
            rfc822: """
            From: Alice <alice@example.com>
            To: Bob <bob@example.com>
            Subject: Invoice due
            Date: Mon, 1 Jan 2024 00:00:00 +0000
            Content-Type: text/plain

            Please pay
            """,
            account: accountA,
            mailbox: "INBOX.mbox"
        )
        try root.writeEmlx(
            named: "2.emlx",
            rfc822: """
            From: Other <other@example.com>
            To: Bob <bob@example.com>
            Subject: Other
            Date: Tue, 2 Jan 2024 00:00:00 +0000
            Content-Type: text/plain

            hi
            """,
            account: accountB,
            mailbox: "INBOX.mbox"
        )

        accountsDB = try Self.writeAccountsDatabase([
            (id: accountA, displayName: "Maro - gmail", email: emailA),
            (id: accountB, displayName: "MaRoux - gmail", email: emailB),
        ])

        db = FileManager.default.temporaryDirectory
            .appendingPathComponent("MailGent-mcp-send-\(UUID().uuidString).sqlite")
        let index = try MailboxIndex(store: MailStore(root: root.mail), databaseURL: db)
        _ = try index.ingest()

        audit = AuditLog()
        let pairing = Pairing(audit: audit)
        let agent = try pairing.register(
            name: "Cursor",
            trustClass: .machineLocal,
            credential: credential
        )
        let grants = GrantGate()
        try grants.allow(agentID: agent.id, accountID: accountA)
        let gateway = AgentReadAPI(
            read: ReadAPI(index: index),
            pairing: pairing,
            grants: grants,
            audit: audit,
            accountsDatabases: [accountsDB]
        )
        server = LoopbackMCPServer(
            gateway: gateway,
            mailOutgoingSender: mailOutgoingSender,
            agentMayProposeSend: true,
            revealAccountsWithNoPlacements: revealAccountsWithNoPlacements,
            sendProposalPrompter: sendProposalPrompter
        )
    }

    func remove() {
        root.remove()
        try? FileManager.default.removeItem(at: db)
        try? FileManager.default.removeItem(at: accountsDB)
    }

    private static func writeAccountsDatabase(
        _ rows: [(id: String, displayName: String, email: String)]
    ) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("Accounts-\(UUID().uuidString).sqlite")
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK, let db else {
            throw NSError(domain: "ProposeSendIdentityFixture", code: 1)
        }
        defer { sqlite3_close(db) }
        guard sqlite3_exec(
            db,
            """
            CREATE TABLE ZACCOUNT (
              ZIDENTIFIER TEXT,
              ZACCOUNTDESCRIPTION TEXT,
              ZUSERNAME TEXT
            );
            """,
            nil,
            nil,
            nil
        ) == SQLITE_OK else {
            throw NSError(domain: "ProposeSendIdentityFixture", code: 2)
        }
        for row in rows {
            let sql = """
            INSERT INTO ZACCOUNT (ZIDENTIFIER, ZACCOUNTDESCRIPTION, ZUSERNAME)
            VALUES ('\(row.id)', '\(row.displayName)', '\(row.email)');
            """
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
                throw NSError(domain: "ProposeSendIdentityFixture", code: 3)
            }
        }
        return url
    }
}

private struct AttachmentLoopbackFixture {
    let root: FixtureTree
    let db: URL
    let credential = "secret-token"
    let accountID = "AAAAAAAA-BBBB-CCCC-DDDD-EEEEEEEEEEEE"
    let pdfBytes = Data("%PDF-1.4\nattachment-bytes".utf8)
    let audit: AuditLog
    let server: LoopbackMCPServer

    init(
        attachmentContent: Bool = true,
        attachmentContentMode: FieldAccessMode? = nil,
        allowConditionalAccessPrompts: Bool = false
    ) throws {
        root = try FixtureTree()
        let pdfB64 = pdfBytes.base64EncodedString()
        try root.writeEmlx(
            named: "1.emlx",
            rfc822: """
            From: Alice <alice@example.com>
            To: Bob <bob@example.com>
            Subject: Statement
            Date: Mon, 1 Jan 2024 00:00:00 +0000
            MIME-Version: 1.0
            Content-Type: multipart/mixed; boundary="MIX"

            --MIX
            Content-Type: text/plain; charset=utf-8

            See statement.

            --MIX
            Content-Type: application/pdf; name="statement.pdf"
            Content-Disposition: attachment; filename="statement.pdf"
            Content-Transfer-Encoding: base64

            \(pdfB64)
            --MIX--
            """,
            account: accountID,
            mailbox: "INBOX.mbox"
        )

        db = FileManager.default.temporaryDirectory
            .appendingPathComponent("MailGent-mcp-attach-\(UUID().uuidString).sqlite")
        let index = try MailboxIndex(store: MailStore(root: root.mail), databaseURL: db)
        _ = try index.ingest()

        audit = AuditLog()
        let pairing = Pairing(audit: audit)
        let agent = try pairing.register(
            name: "Cursor",
            trustClass: .machineLocal,
            credential: credential
        )
        let grants = GrantGate()
        let fields: GrantFields
        if let attachmentContentMode {
            fields = GrantFields(
                subjectMode: .on,
                fromMode: .on,
                toMode: .on,
                ccMode: .on,
                dateMode: .on,
                bodyMode: .on,
                attachmentMetadataMode: .on,
                attachmentContentMode: attachmentContentMode
            )
        } else {
            fields = GrantFields(
                envelope: true,
                body: true,
                attachmentMetadata: true,
                attachmentContent: attachmentContent
            )
        }
        try grants.allow(
            agentID: agent.id,
            accountID: accountID,
            fields: fields
        )
        let gateway = AgentReadAPI(
            read: ReadAPI(index: index),
            pairing: pairing,
            grants: grants,
            audit: audit,
            allowConditionalAccessPrompts: allowConditionalAccessPrompts
        )
        server = LoopbackMCPServer(gateway: gateway)
    }

    func remove() {
        root.remove()
        try? FileManager.default.removeItem(at: db)
    }
}

private final class ServerBox: @unchecked Sendable {
    let server: LoopbackMCPServer
    init(_ server: LoopbackMCPServer) { self.server = server }
}

private final class FakeMailSourceController: MailSourceControlling, @unchecked Sendable {
    var source: MailSourceID
    var agentMayChangeSource: Bool

    init(source: MailSourceID = .fixture, agentMayChangeSource: Bool) {
        self.source = source
        self.agentMayChangeSource = agentMayChangeSource
    }

    func snapshot() async -> MailSourceSnapshot {
        MailSourceSnapshot(source: source, agentMayChangeSource: agentMayChangeSource)
    }

    func setSource(_ source: MailSourceID) async throws -> MailSourceSnapshot {
        guard agentMayChangeSource else { throw MailSourceError.denied }
        self.source = source
        return await snapshot()
    }
}

private final class FakeAppleMailOpener: AppleMailOpening, @unchecked Sendable {
    var openedIDs: [String] = []
    var result: Bool

    init(result: Bool) {
        self.result = result
    }

    func openMessage(internetMessageID: String) -> Bool {
        openedIDs.append(internetMessageID)
        return result
    }
}

private final class ProposalCaptureBox: @unchecked Sendable {
    var value: SendProposal?
}

private final class PrompterCallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return _count
    }

    func increment() {
        lock.lock()
        _count += 1
        lock.unlock()
    }
}

private final class RevisionBodyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: String?

    var value: String? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _value
        }
        set {
            lock.lock()
            _value = newValue
            lock.unlock()
        }
    }
}

private final class FakeMailOutgoingSender: MailOutgoingSending, @unchecked Sendable {
    struct Delivery: Equatable {
        let proposal: SendProposal
        let mode: MailOutgoingMode
    }

    var deliveries: [Delivery] = []
    var error: MailOutgoingError?

    init(error: MailOutgoingError? = nil) {
        self.error = error
    }

    func deliver(_ proposal: SendProposal, mode: MailOutgoingMode) throws {
        deliveries.append(Delivery(proposal: proposal, mode: mode))
        if let error { throw error }
    }
}
