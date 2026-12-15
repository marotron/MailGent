import Foundation
import MailStore
import Testing
@testable import MailGent

struct AccessLogFormatTests {

    @Test func expandedThreadPreservesInterleavingInZenAndMonk() {
        let request = #"{"accountID":"A","placement":"INBOX","id":"42"}"#
        let calls = [
            call("initial", .get, at: 1, request: request, response: #"{"askId":"ask","status":"awaiting_user"}"#),
            call("noise", .status, at: 2),
            call("decision", .awaitAsk, at: 3, request: #"{"askId":"ask"}"#, response: #"{"outcome":"allow"}"#),
            call("other-agent", .get, at: 4, agent: "B", request: request),
            call("read", .get, at: 5, request: request)
        ]
        let ids = Set(calls.map(\.id))
        let group = AccessLogGroup.Key.ask("A", "ask")
        let expected = ["read", "other-agent", "decision", "noise", "initial"]
        for mode in [AccessLogMode.zen, .monk] {
            let collapsed = AccessLogTimeline(entries: calls, visibleIDs: ids, mode: mode, expanded: nil, direction: .down)
            #expect(collapsed.rows.map(\.id) == ["read", "other-agent", "noise"])
            #expect(collapsed.focusedRow("decision")?.group?.outcome == .allowed)
            #expect(collapsed.focusedRow("decision")?.group?.duration == 6)
            for direction in AccessLogDirection.allCases {
                let expanded = AccessLogTimeline(entries: calls, visibleIDs: ids, mode: mode, expanded: group, direction: direction)
                #expect(expanded.rows.map(\.id) == expected)
                #expect(expanded.rows.first(where: \.isAnchor)?.id == (direction == .down ? "read" : "initial"))
                #expect(expanded.rows.first { $0.id == "noise" }?.railBelow == true)
                #expect(expanded.rows.first { $0.id == "noise" }?.group == nil)
            }
        }
        let all = AccessLogTimeline(entries: calls, visibleIDs: ids, mode: .all, expanded: group, direction: .down)
        #expect(all.rows.map(\.id) == expected)
        #expect(all.rows.allSatisfy { $0.group == nil })
    }

    @Test func rowWashOpacityDistinguishesFocusGroupAndPlainRows() {
        // Focused row always strongest; other members of its group lighter; plain rows clear.
        #expect(AccessLogRowWash.opacity(isFocused: true, isRelatedGroupMember: true) == 0.18)
        #expect(AccessLogRowWash.opacity(isFocused: true, isRelatedGroupMember: false) == 0.18)
        #expect(AccessLogRowWash.opacity(isFocused: false, isRelatedGroupMember: true) == 0.08)
        #expect(AccessLogRowWash.opacity(isFocused: false, isRelatedGroupMember: false) == 0)
    }

    @Test func distinctAsksForSameMessageStaySeparate() {
        let request = #"{"accountID":"A","placement":"INBOX","id":"42"}"#
        let calls = [
            call("get-first", .get, at: 1, request: request, response: #"{"askId":"first"}"#),
            call("wait-first", .awaitAsk, at: 2, request: #"{"askId":"first"}"#),
            call("get-second", .get, at: 3, request: request, response: #"{"askId":"second"}"#),
            call("wait-second", .awaitAsk, at: 4, request: #"{"askId":"second"}"#),
            call("unlinked-read", .get, at: 5, request: request)
        ]
        for mode in [AccessLogMode.zen, .monk] {
            let timeline = AccessLogTimeline(entries: calls, visibleIDs: Set(calls.map(\.id)), mode: mode, expanded: nil, direction: .down)
            #expect(timeline.rows.count == 3)
            #expect(Set(timeline.focusedRow("wait-first")?.group?.calls.map(\.id) ?? []) == ["get-first", "wait-first"])
            #expect(Set(timeline.focusedRow("wait-second")?.group?.calls.map(\.id) ?? []) == ["get-second", "wait-second"])
            #expect(timeline.focusedRow("unlinked-read")?.group == nil)
        }
    }

    @Test func groupedReadsShowRecordedBodyAccess() {
        let request = #"{"accountID":"A","placement":"INBOX","id":"42"}"#
        let calls = [
            call("earlier", .get, at: 1, request: request, response: #"{"bodyAccess":"granted"}"#),
            call("latest", .get, at: 2, request: request,
                 response: #"{"bodyAccess":"sanitized","subjectAccess":"granted","attachmentAccess":"granted"}"#)
        ]
        let timeline = AccessLogTimeline(entries: calls, visibleIDs: ["earlier", "latest"],
                                         mode: .zen, expanded: nil, direction: .down)
        #expect(timeline.rows.first?.group?.outcome?.title == "Body sanitized")
    }

    @Test func filteredSearchRunsKeepBoundariesAndCountReturnedResults() {
        let calls = [
            call("a", .search, at: 1, response: #"{"count":2}"#),
            call("b", .search, at: 2, response: #"{"count":3}"#),
            call("separator", .get, at: 3),
            call("c", .search, at: 4, response: #"{"count":1}"#)
        ]
        let timeline = AccessLogTimeline(entries: calls, visibleIDs: ["a", "b", "c"], mode: .zen, expanded: nil, direction: .down)
        #expect(timeline.rows.map(\.id) == ["c", "b"])
        #expect(timeline.rows.last?.group?.resultSummary == "5 results")
    }

    @Test func diagnosticCopyOmitsRecordedMailAndErrorText() {
        let entry = AuditEntry(
            kind: .get, agentID: "private agent ID", agentName: "private agent",
            detail: "private subject", requestSummary: "private request",
            responseSummary: "private response", outcome: .error("private error")
        )
        let copy = AccessLogFormat.diagnosticCopy([entry])
        #expect(copy.contains("get · Failed"))
        #expect(!copy.contains("private"))
    }

    @Test func auditRangesOmitSharedClockComponents() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(secondsFromGMT: 0))
        func date(_ minute: Int, _ second: Int) throws -> Date {
            try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 1, minute: minute, second: second)))
        }
        let start = try date(40, 10)
        let finish = try date(40, 12)
        #expect(AccessLogTime.range(start, finish, now: finish, calendar: calendar) == "10 Dec, 01:40:10 – 12")
        let earlier = try date(39, 37)
        let nextMinute = try date(40, 1)
        #expect(AccessLogTime.range(earlier, nextMinute, now: finish, calendar: calendar) == "10 Dec, 01:39:37 – 40:01")
    }

    private func call(_ id: String, _ kind: AuditKind, at seconds: TimeInterval,
                      agent: String = "A", request: String = "", response: String = "") -> AuditEntry {
        AuditEntry(
            id: id, kind: kind, agentID: agent, agentName: "Agent",
            at: Date(timeIntervalSince1970: seconds), finishedAt: Date(timeIntervalSince1970: seconds + 2),
            requestSummary: request, responseSummary: response
        )
    }

    @Test func entriesForAgentIncludesOnlySelectedExistingCallsInLogOrder() {
        let entries = [
            AuditEntry(id: "new", kind: .get, agentID: "a", agentName: "Agent"),
            AuditEntry(id: "middle", kind: .list, agentID: "a", agentName: "Agent"),
            AuditEntry(id: "old", kind: .status, agentID: "a", agentName: "Agent")
        ]
        let selected = AccessLogFormat.entriesForAgent(entries, selectedIDs: ["old", "new", "deleted"])
        #expect(selected.map(\.id) == ["new", "old"])
        #expect(AccessLogFormat.entriesForAgent(entries, selectedIDs: []).isEmpty)
    }

    @Test func copyForAgentIncludesRecordedRequestsAndResponsesInOrder() {
        let entries = [
            AuditEntry(
                kind: .get,
                agentID: "a",
                agentName: "Example agent",
                at: Date(timeIntervalSince1970: 0),
                requestSummary: #"{"id":"one"}"#,
                responseSummary: "{\n  \"body\": \"example\"\n}"
            ),
            AuditEntry(
                kind: .getAttachment,
                agentID: "a",
                agentName: "Example agent",
                at: Date(timeIntervalSince1970: 1),
                requestSummary: "{}",
                responseSummary: ""
            )
        ]
        #expect(AccessLogFormat.copyForAgent(entries) == """
        1970-01-01T00:00:00Z · Example agent · get
        Request: {"id":"one"}
        Response: {
          "body": "example"
        }

        1970-01-01T00:00:01Z · Example agent · get_attachment
        Request: {}
        Response: (not recorded)
        """)
        #expect(AccessLogFormat.copyForAgent([]).isEmpty)
    }

    @Test func copyForAgentMarksMissingRequestWithoutInventingData() {
        let entry = AuditEntry(
            kind: .status,
            agentID: "a",
            agentName: "Agent",
            at: Date(timeIntervalSince1970: 0),
            responseSummary: #"{"status":"ready"}"#
        )
        #expect(AccessLogFormat.copyForAgent([entry]).contains("Request: (not recorded)"))
        #expect(AccessLogFormat.copyForAgent([entry]).contains(#"Response: {"status":"ready"}"#))
    }

    @Test func emptyJSONObjectHasNoPrettyPairs() {
        #expect(AccessLogFormat.jsonPairs("{}")?.isEmpty == true)
        #expect(AccessLogFormat.jsonPairs("{ }")?.isEmpty == true)
        #expect(AccessLogFormat.jsonPairs("{\n}")?.isEmpty == true)
    }

    @Test func highlightedPrettyJSONPreservesTextAndSplitsColorRuns() {
        let json = #"{"ok":true,"n":1,"s":"hi","z":null}"#
        let pretty = AccessLogFormat.prettyJSON(json)
        let highlighted = AccessLogFormat.highlightedPrettyJSON(json)
        #expect(String(highlighted.characters) == pretty)
        let coloredRunCount = highlighted.runs.filter { $0.foregroundColor != nil }.count
        #expect(coloredRunCount >= 4)
    }

    @Test func statusJSONPrettyPairsAreKeyValues() {
        let json = """
        {"agentMayChangeSource":false,"indexedCount":18970,"lastIngestAt":"2026-08-22T22:37:13Z","newestMessageDate":"Sat, 22 Aug 2026 22:10:15 +0000","source":"liveMail"}
        """
        let pairs = AccessLogFormat.jsonPairs(json) ?? []
        #expect(pairs.map { "\($0.0)=\($0.1)" } == [
            "agentMayChangeSource=false",
            "indexedCount=18970",
            "lastIngestAt=2026-08-22T22:37:13Z",
            "newestMessageDate=Sat, 22 Aug 2026 22:10:15 +0000",
            "source=liveMail",
        ])
    }

    @Test func jsonPairsNilWhenNotAnObject() {
        #expect(AccessLogFormat.jsonPairs("not json") == nil)
        #expect(AccessLogFormat.jsonPairs("[1,2]") == nil)
        #expect(AccessLogFormat.jsonPairs("—") == nil)
    }

    @Test func displayValueDecodesAccountID() {
        #expect(
            AccessLogFormat.displayValue("accountID", "abc-uuid") { _ in "Work Gmail" }
                == "Work Gmail"
        )
        #expect(
            AccessLogFormat.displayValue("account", "abc-uuid") { _ in "Personal" }
                == "Personal"
        )
        #expect(
            AccessLogFormat.displayValue("query", "flights") { _ in "nope" }
                == "flights"
        )
    }

    @Test func displayValueFormatsMailDatesLocally() {
        let raw = "Fri, 28 Aug 2026 15:46:13 +0000"
        let formatted = AccessLogFormat.displayValue("newestMessageDate", raw) { _ in "" }
        #expect(formatted != raw)
        #expect(formatted.contains("28"))
        #expect(
            AccessLogFormat.displayValue("lastIngestAt", "2026-08-22T22:37:13Z") { _ in "" }
                != "2026-08-22T22:37:13Z"
        )
    }

    @Test func compactMailDateParsesRFC822() {
        let raw = "Sat, 22 Aug 2026 10:46:17 +0000"
        let formatted = AccessLogFormat.compactMailDate(raw)
        #expect(formatted != nil)
        #expect(formatted != raw)
        #expect(formatted?.contains("22") == true)
        #expect(AccessLogFormat.compactMailDate("") == nil)
        #expect(AccessLogFormat.compactMailDate("not-a-date") == "not-a-date")
    }

    @Test func jsonStringReadsNextCursor() {
        let json = #"{"count":5,"nextCursor":"100"}"#
        #expect(AccessLogFormat.jsonString(json, key: "nextCursor") == "100")
        #expect(AccessLogFormat.jsonString(json, key: "missing") == nil)
    }

    @Test func nestedJSONValueRendersCompact() {
        let json = #"{"count":1,"items":[{"id":"a"}]}"#
        let pairs = AccessLogFormat.jsonPairs(json) ?? []
        #expect(pairs.map { "\($0.0)=\($0.1)" } == [
            "count=1",
            #"items=[{"id":"a"}]"#,
        ])
    }

    @Test func matchesWordsEmptyQueryMatchesAnything() {
        #expect(AccessLogFormat.matchesWords("", in: ["hello"]))
        #expect(AccessLogFormat.matchesWords("   ", in: []))
        #expect(AccessLogFormat.matchesWords("\n\t", in: ["x"]))
    }

    @Test func matchesWordsRequiresEveryTokenInAnyText() {
        let request = #"{"query":"invoice"}"#
        let response = #"{"count":3,"items":[{"subject":"Invoice due"}]}"#
        #expect(AccessLogFormat.matchesWords("invoice 3", in: [request, response]))
        #expect(AccessLogFormat.matchesWords("due", in: [request, response]))
        #expect(!AccessLogFormat.matchesWords("invoice missing", in: [request, response]))
        #expect(!AccessLogFormat.matchesWords("invoice", in: ["", ""]))
    }

    @Test func matchesWordsIgnoresCaseAndDiacritics() {
        #expect(AccessLogFormat.matchesWords("INVOICE", in: [#"{"query":"invoice"}"#]))
        #expect(AccessLogFormat.matchesWords("cafe", in: ["subject: café"]))
        #expect(AccessLogFormat.matchesWords("CAFÉ", in: ["cafe"]))
    }

    @Test func isLargeStoreUsesCountOrByteThreshold() {
        #expect(!AccessLogFormat.isLargeStore(count: 0, bytes: 0))
        #expect(!AccessLogFormat.isLargeStore(count: 999, bytes: 1_048_575))
        #expect(AccessLogFormat.isLargeStore(count: 1_000, bytes: 0))
        #expect(AccessLogFormat.isLargeStore(count: 1, bytes: 1_048_576))
    }

    @Test func isEmptySuccessForZeroResultLookups() {
        let searchEmpty = AuditEntry(
            kind: .search,
            agentID: "a",
            agentName: "Grok Bot",
            responseSummary: #"{"count":0,"items":[]}"#
        )
        let searchHit = AuditEntry(
            kind: .search,
            agentID: "a",
            agentName: "Grok Bot",
            responseSummary: #"{"count":5,"items":[{}]}"#
        )
        let listEmpty = AuditEntry(
            kind: .list,
            agentID: "a",
            agentName: "Grok Bot",
            responseSummary: #"{"count":0,"items":[]}"#
        )
        let newEmpty = AuditEntry(
            kind: .listNew,
            agentID: "a",
            agentName: "Grok Bot",
            responseSummary: #"{"count":0,"items":[]}"#
        )
        let placementsEmpty = AuditEntry(
            kind: .listAccounts,
            agentID: "a",
            agentName: "Grok Bot",
            responseSummary: #"{"accounts":[]}"#
        )
        let placementsHit = AuditEntry(
            kind: .listAccounts,
            agentID: "a",
            agentName: "Grok Bot",
            responseSummary: #"{"accounts":[{"accountID":"acct","displayName":"Acct","email":"a@example.com","placements":["INBOX"]}]}"#,
            placements: [AuditPlacementRef(accountID: "acct", placement: "INBOX")]
        )
        let getOk = AuditEntry(
            kind: .get,
            agentID: "a",
            agentName: "Grok Bot",
            responseSummary: #"{"id":"1"}"#
        )
        let searchError = AuditEntry(
            kind: .search,
            agentID: "a",
            agentName: "Grok Bot",
            responseSummary: #"{"count":0}"#,
            outcome: .error("boom")
        )

        #expect(AccessLogFormat.isEmptySuccess(searchEmpty))
        #expect(!AccessLogFormat.isEmptySuccess(searchHit))
        #expect(AccessLogFormat.isEmptySuccess(listEmpty))
        #expect(AccessLogFormat.isEmptySuccess(newEmpty))
        #expect(AccessLogFormat.isEmptySuccess(placementsEmpty))
        #expect(!AccessLogFormat.isEmptySuccess(placementsHit))
        #expect(!AccessLogFormat.isEmptySuccess(getOk))
        #expect(!AccessLogFormat.isEmptySuccess(searchError))

        let secretsEmpty = AuditEntry(
            kind: .listSecrets,
            agentID: "a",
            agentName: "Cursor",
            responseSummary: #"{"secrets":[]}"#
        )
        let secretsHit = AuditEntry(
            kind: .listSecrets,
            agentID: "a",
            agentName: "Cursor",
            responseSummary: #"{"secrets":[{"name":"my_first_name","hint":"other"}]}"#
        )
        #expect(AccessLogFormat.isEmptySuccess(secretsEmpty))
        #expect(!AccessLogFormat.isEmptySuccess(secretsHit))
    }

    @Test func compactResponseCountsSecrets() {
        #expect(
            AccessLogFormat.compactResponse(
                #"{"secrets":[{"name":"a"},{"name":"b"},{"name":"c"}]}"#
            ) == "3 secrets"
        )
        #expect(AccessLogFormat.compactResponse(#"{"secrets":[]}"#) == "0 secrets")
    }

    @Test func compactResponsePrefersProposeSendStatusAndShortId() {
        #expect(
            AccessLogFormat.compactResponse(
                #"{"status":"awaiting_user","proposalId":"AAEE6134-1234-5678","expiresAt":"x","message":"long"}"#
            ) == "awaiting_user · AAEE6134"
        )
        #expect(
            AccessLogFormat.compactResponse(
                #"{"status":"already_sent","proposalId":"D91C0311-abcd","outcome":"send"}"#
            ) == "already_sent · send · D91C0311"
        )
    }

    @Test func shortProposalIdFromEntry() {
        let entry = AuditEntry(
            kind: .proposeSend,
            agentID: "a",
            agentName: "Grok Bot",
            requestSummary: #"{"proposalId":"8E33A48D-ffff","human":true}"#,
            responseSummary: #"{"outcome":"send"}"#
        )
        #expect(AccessLogFormat.shortProposalId(for: entry) == "8E33A48D")
    }

    @Test func displayDetailStripsAskIdSuffixLeavingStatusWord() {
        let askID = "A24E7C11-1111-4222-8333-444444444444"
        #expect(AccessLogFormat.displayDetail("awaiting_user · \(askID)", askId: askID) == "awaiting_user")
        #expect(AccessLogFormat.displayDetail("allow · \(askID)", askId: askID) == "allow")
        #expect(AccessLogFormat.displayDetail("expired · \(askID)", askId: askID) == "expired")
        // Case-insensitive, matching the old proposal-only strip.
        #expect(AccessLogFormat.displayDetail("block · \(askID)", askId: askID.lowercased()) == "block")
        // Bare askId (unknown-ask failure rows) becomes empty, not a UUID column.
        #expect(AccessLogFormat.displayDetail(askID, askId: askID) == "")
    }

    @Test func displayDetailStripsProposalIdLikeAskId() {
        let proposalID = "8E33A48D-2222-4333-8444-555555555555"
        #expect(
            AccessLogFormat.displayDetail("awaiting_user · \(proposalID)", proposalId: proposalID)
                == "awaiting_user")
        #expect(AccessLogFormat.displayDetail(proposalID, proposalId: proposalID) == "")
        // Subject details on propose rows keep their text: the suffix is
        // the subject/recipients, not the proposal ID.
        #expect(
            AccessLogFormat.displayDetail(
                "awaiting_user · Hello → a@example.com", proposalId: proposalID)
                == "awaiting_user · Hello → a@example.com")
    }

    @Test func displayDetailStripsLeadingAccountIdFromPath() {
        let accountID = "B24E7C11-1111-4222-8333-444444444444"
        #expect(
            AccessLogFormat.displayDetail("\(accountID)/INBOX/42", accountID: accountID)
                == "INBOX/42")
        #expect(
            AccessLogFormat.displayDetail("\(accountID)/INBOX/42/statement.pdf", accountID: accountID)
                == "INBOX/42/statement.pdf")
        #expect(
            AccessLogFormat.displayDetail("\(accountID)/INBOX/42", accountID: accountID.lowercased())
                == "INBOX/42")
    }

    @Test func displayDetailLeavesNonIDTextUnchanged() {
        let askID = "A24E7C11-1111-4222-8333-444444444444"
        let accountID = "B24E7C11-1111-4222-8333-444444444444"
        // Search query text, even with a separator, is not an entry ID.
        #expect(
            AccessLogFormat.displayDetail(
                "invoice · flights", askId: askID, proposalId: askID, accountID: accountID)
                == "invoice · flights")
        // A suffix that is some other UUID than this entry's ask ID stays.
        #expect(
            AccessLogFormat.displayDetail("awaiting_user · \(accountID)", askId: askID)
                == "awaiting_user · \(accountID)")
        // Draft-style `<draftID>/<label>` details stay (separate pass).
        #expect(
            AccessLogFormat.displayDetail("\(askID)/Receipts", accountID: accountID)
                == "\(askID)/Receipts")
        #expect(AccessLogFormat.displayDetail("") == "")
        #expect(AccessLogFormat.displayDetail("status") == "status")
    }

    @Test func displayDetailForEntryUsesStoredSummaryIds() {
        let askID = "A24E7C11-1111-4222-8333-444444444444"
        let accountID = "B24E7C11-1111-4222-8333-444444444444"
        let awaiting = AuditEntry(
            kind: .awaitAsk,
            agentID: "a",
            agentName: "Grok Bot",
            detail: "awaiting_user · \(askID)",
            requestSummary: #"{"askId":"A24E7C11-1111-4222-8333-444444444444","timeout":25}"#,
            responseSummary: #"{"status":"awaiting_user","askId":"A24E7C11-1111-4222-8333-444444444444"}"#
        )
        #expect(AccessLogFormat.displayDetail(for: awaiting) == "awaiting_user")

        let unknownAsk = AuditEntry(
            kind: .awaitAsk,
            agentID: "a",
            agentName: "Grok Bot",
            detail: askID,
            requestSummary: #"{"askId":"A24E7C11-1111-4222-8333-444444444444"}"#
        )
        #expect(AccessLogFormat.displayDetail(for: unknownAsk) == "")

        let get = AuditEntry(
            kind: .get,
            agentID: "a",
            agentName: "Grok Bot",
            detail: "\(accountID)/INBOX/42",
            requestSummary: #"{"accountID":"B24E7C11-1111-4222-8333-444444444444","placement":"INBOX","id":"42"}"#
        )
        #expect(AccessLogFormat.displayDetail(for: get) == "INBOX/42")

        let attachment = AuditEntry(
            kind: .getAttachment,
            agentID: "a",
            agentName: "Grok Bot",
            detail: "\(accountID)/INBOX/42/statement.pdf",
            responseSummary: #"{"accountID":"B24E7C11-1111-4222-8333-444444444444","filename":"statement.pdf"}"#
        )
        #expect(AccessLogFormat.displayDetail(for: attachment) == "INBOX/42/statement.pdf")
    }

    @Test func displaySecretsParsesAllowlistItems() {
        let entry = AuditEntry(
            kind: .listSecrets,
            agentID: "a",
            agentName: "Cursor",
            responseSummary: #"{"secrets":[{"hint":"phone","label":"UK mobile","name":"my_mobile"},{"name":"my_first_name","hint":"other"}]}"#
        )
        let items = AccessLogFormat.displaySecrets(for: entry) ?? []
        #expect(items.count == 2)
        #expect(items[0].name == "my_mobile")
        #expect(items[0].label == "UK mobile")
        #expect(items[0].hint == "phone")
        #expect(items[1].name == "my_first_name")
        #expect(items[1].label == nil)
        #expect(items[1].hint == "other")

        let error = AuditEntry(
            kind: .listSecrets,
            agentID: "a",
            agentName: "Cursor",
            responseSummary: #"{"error":"secret_constants_disabled"}"#,
            outcome: .error("secret_constants_disabled")
        )
        #expect(AccessLogFormat.displaySecrets(for: error) == nil)
    }

    @Test func passAndBlockApplicationCountsSumDisplayMessages() {
        let entry = AuditEntry(
            kind: .list,
            agentID: "a",
            agentName: "Cursor",
            messages: [
                AuditMessageRef(
                    accountID: "acc",
                    placement: "INBOX",
                    id: "1",
                    subject: "A",
                    from: "a@example.com",
                    date: "2024-01-01T00:00:00Z",
                    appliedRules: [
                        AppliedGrantRule(
                            id: "p1",
                            nick: "A",
                            polarity: .pass,
                            fields: GrantFields(envelope: false, body: true)
                        ),
                        AppliedGrantRule(
                            id: "b1",
                            nick: "B",
                            polarity: .block,
                            fields: GrantFields(envelope: false, body: true)
                        )
                    ]
                ),
                AuditMessageRef(
                    accountID: "acc",
                    placement: "INBOX",
                    id: "2",
                    subject: "B",
                    from: "b@example.com",
                    date: "2024-01-02T00:00:00Z",
                    appliedRules: [
                        AppliedGrantRule(
                            id: "p2",
                            nick: "C",
                            polarity: .pass,
                            fields: GrantFields(envelope: false, body: true)
                        ),
                        AppliedGrantRule(
                            id: "p3",
                            nick: "D",
                            polarity: .pass,
                            fields: GrantFields(
                                subject: false,
                                from: false,
                                to: false,
                                cc: false,
                                date: false,
                                body: false,
                                attachmentMetadata: true
                            )
                        )
                    ]
                )
            ]
        )

        #expect(AccessLogFormat.passApplicationCount(for: entry) == 3)
        #expect(AccessLogFormat.blockApplicationCount(for: entry) == 1)
    }

    @Test func passAndBlockApplicationCountsZeroWhenNoAppliedRules() {
        let entry = AuditEntry(
            kind: .search,
            agentID: "a",
            agentName: "Cursor",
            messages: [
                AuditMessageRef(
                    accountID: "acc",
                    placement: "INBOX",
                    id: "1",
                    subject: "A",
                    from: "a@example.com",
                    date: "2024-01-01T00:00:00Z"
                )
            ]
        )

        #expect(AccessLogFormat.passApplicationCount(for: entry) == 0)
        #expect(AccessLogFormat.blockApplicationCount(for: entry) == 0)
    }

    @Test func conditionalAskCountsFromMessageRef() {
        let entry = AuditEntry(
            kind: .get,
            agentID: "a",
            agentName: "Cursor",
            messages: [
                AuditMessageRef(
                    accountID: "acc",
                    placement: "INBOX",
                    id: "1",
                    subject: "A",
                    from: "a@example.com",
                    date: "2024-01-01T00:00:00Z",
                    conditionalFields: GrantFields(envelope: false, body: true, attachmentMetadata: true),
                    conditionalBlockedFields: GrantFields(
                        subject: true,
                        from: false,
                        to: false,
                        cc: false,
                        date: false,
                        body: false
                    )
                )
            ]
        )

        #expect(AccessLogFormat.conditionalAskAllowedCount(for: entry) == 2)
        #expect(AccessLogFormat.conditionalAskBlockedCount(for: entry) == 1)
        #expect(AccessLogFormat.conditionalAskAllowedLiveCount(for: entry) == 2)
        #expect(AccessLogFormat.conditionalAskAllowedRememberedCount(for: entry) == 0)
        #expect(AccessLogFormat.conditionalAskBlockedLiveCount(for: entry) == 1)
        #expect(AccessLogFormat.conditionalAskBlockedRememberedCount(for: entry) == 0)
    }

    @Test func conditionalAskRememberedCountsSplitLiveVsCache() {
        let entry = AuditEntry(
            kind: .get,
            agentID: "a",
            agentName: "Cursor",
            messages: [
                AuditMessageRef(
                    accountID: "acc",
                    placement: "INBOX",
                    id: "1",
                    subject: "A",
                    from: "a@example.com",
                    date: "2024-01-01T00:00:00Z",
                    conditionalFields: GrantFields(envelope: false, body: true, attachmentMetadata: true),
                    conditionalBlockedFields: GrantFields(
                        subject: true,
                        from: false,
                        to: false,
                        cc: false,
                        date: false,
                        body: false
                    ),
                    conditionalCachedFields: GrantFields(envelope: false, body: true)
                )
            ]
        )

        #expect(AccessLogFormat.conditionalAskAllowedLiveCount(for: entry) == 1)
        #expect(AccessLogFormat.conditionalAskAllowedRememberedCount(for: entry) == 1)
        #expect(AccessLogFormat.conditionalAskBlockedLiveCount(for: entry) == 1)
        #expect(AccessLogFormat.conditionalAskBlockedRememberedCount(for: entry) == 0)
        #expect(AccessLogFormat.conditionalAskAllowedCount(for: entry) == 2)
    }

    @Test func conditionalAskFullyRememberedDoesNotInflateLiveCount() {
        // Agent JSON still lists conditionalAccessFields with no cache bit — must not
        // reappear as a live ? chip when message refs say all fields were remembered.
        let entry = AuditEntry(
            kind: .get,
            agentID: "a",
            agentName: "Cursor",
            responseSummary: #"{"id":"1","accountID":"acc","placement":"INBOX","bodyAccess":"granted","bodyAccessReason":"conditional","conditionalAccessFields":["Body","Attachment names","Attachment content"]}"#,
            messages: [
                AuditMessageRef(
                    accountID: "acc",
                    placement: "INBOX",
                    id: "1",
                    subject: "A",
                    from: "a@example.com",
                    date: "2024-01-01T00:00:00Z",
                    conditionalFields: GrantFields(
                        envelope: false,
                        body: true,
                        attachmentMetadata: true,
                        attachmentContent: true
                    ),
                    conditionalCachedFields: GrantFields(
                        envelope: false,
                        body: true,
                        attachmentMetadata: true,
                        attachmentContent: true
                    )
                )
            ]
        )

        #expect(AccessLogFormat.conditionalAskAllowedLiveCount(for: entry) == 0)
        #expect(AccessLogFormat.conditionalAskAllowedRememberedCount(for: entry) == 3)
        #expect(AccessLogFormat.conditionalAskAllowedCount(for: entry) == 3)
    }

    @Test func conditionalAskCountsFromResponseSummaryFallback() {
        let allowed = AuditEntry(
            kind: .get,
            agentID: "a",
            agentName: "Cursor",
            responseSummary: #"{"id":"1","accountID":"acc","placement":"INBOX","bodyAccess":"granted","bodyAccessReason":"conditional"}"#
        )
        let blocked = AuditEntry(
            kind: .get,
            agentID: "a",
            agentName: "Cursor",
            responseSummary: #"{"id":"1","accountID":"acc","placement":"INBOX","bodyAccess":"not_granted","bodyAccessReason":"conditional_blocked"}"#
        )

        #expect(AccessLogFormat.conditionalAskAllowedCount(for: allowed) == 1)
        #expect(AccessLogFormat.conditionalAskBlockedCount(for: allowed) == 0)
        #expect(AccessLogFormat.conditionalAskBlockedCount(for: blocked) == 1)
        #expect(AccessLogFormat.conditionalAskAllowedCount(for: blocked) == 0)
        #expect(AccessLogFormat.compactResponse(allowed.responseSummary) == "bodyAccess=granted")
    }

    @Test func attachmentContentMapsAccessStates() {
        func entry(_ responseSummary: String) -> AuditEntry {
            AuditEntry(
                kind: .getAttachment,
                agentID: "a",
                agentName: "Cursor",
                responseSummary: responseSummary
            )
        }

        let granted = AccessLogFormat.attachmentContent(
            for: entry(
                #"{"accountID":"acc","attachmentContentAccess":"granted","byteCount":95723,"filename":"statement.pdf","id":"1","placement":"INBOX"}"#
            )
        )
        #expect(granted?.state == .granted)
        #expect(granted?.filename == "statement.pdf")
        #expect(granted?.detailString.contains("statement.pdf") == true)

        let denied = AccessLogFormat.attachmentContent(
            for: entry(
                #"{"accountID":"acc","attachmentContentAccess":"not_granted","filename":"statement.pdf","id":"1","placement":"INBOX"}"#
            )
        )
        #expect(denied?.state == .denied)
        #expect(denied?.detailString == "not granted")
        #expect(denied?.previewBlockedReason != nil)

        let missing = AccessLogFormat.attachmentContent(
            for: entry(
                #"{"accountID":"acc","attachmentContentAccess":"not_available","filename":"statement.pdf","id":"1","placement":"INBOX"}"#
            )
        )
        #expect(missing?.state == .missing)
        #expect(missing?.detailString == "not available")

        let huge = AccessLogFormat.attachmentContent(
            for: entry(
                #"{"accountID":"acc","attachmentContentAccess":"too_large","byteCount":28000000,"filename":"statement.pdf","id":"1","placement":"INBOX"}"#
            )
        )
        #expect(huge?.state == .huge)
        #expect(huge?.detailString.contains("too large") == true)

        #expect(
            AccessLogFormat.attachmentContentDetail(
                for: entry(
                    #"{"attachmentContentAccess":"granted","byteCount":10,"filename":"statement.pdf"}"#
                )
            ).contains("statement.pdf")
        )
        #expect(
            AccessLogFormat.attachmentContent(
                for: AuditEntry(kind: .get, agentID: "a", agentName: "Cursor")
            ) == nil
        )
    }

    @Test func getAttachmentContentCardsUseMissingOrDeniedChrome() {
        let denied = AuditMessageRef(
            accountID: "acc",
            placement: "INBOX",
            id: "1",
            subject: "Bill",
            from: "a@example.com",
            date: "2024-01-01T00:00:00Z",
            fields: GrantFields(
                envelope: true,
                body: true,
                attachmentMetadata: true,
                attachmentContent: false
            ),
            attachments: [MailAttachment(filename: "a.pdf", byteCount: 10)]
        )
        let deniedCards = AccessLogFormat.getAttachmentContentCards(for: denied)
        #expect(deniedCards.count == 1)
        #expect(deniedCards[0].state == .denied)
        #expect(deniedCards[0].filename == "a.pdf")
        #expect(deniedCards[0].canStillPreviewFromMail)
        #expect(AccessLogFormat.showsGetAttachmentContentPreviewNote(for: deniedCards))
        #expect(AccessLogFormat.getAttachmentContentPreviewNote.contains("get call"))

        let omitted = AuditMessageRef(
            accountID: "acc",
            placement: "INBOX",
            id: "1",
            subject: "Bill",
            from: "a@example.com",
            date: "2024-01-01T00:00:00Z",
            fields: GrantFields(
                envelope: true,
                body: true,
                attachmentMetadata: true,
                attachmentContent: true
            ),
            attachments: [MailAttachment(filename: "a.pdf", byteCount: 10)]
        )
        let omittedCards = AccessLogFormat.getAttachmentContentCards(for: omitted)
        #expect(omittedCards.count == 1)
        #expect(omittedCards[0].state == .missing)
        #expect(omittedCards[0].stateLine.contains("get_attachment"))
        #expect(omittedCards[0].canStillPreviewFromMail)
        #expect(AccessLogFormat.showsGetAttachmentContentPreviewNote(for: omittedCards))
    }
}
