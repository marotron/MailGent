import Foundation
import MailStore
import Testing
@testable import MailGent

struct AccessLogFormatTests {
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
