import XCTest
@testable import JamfReports

/// v2.2.0 Phase 3 opt-in webhook digest. The payload builders are pure; the
/// network send is not exercised here.
final class WebhookNotifierTests: XCTestCase {

    private var root: URL!
    private var saved: [String: String?] = [:]

    // The failure card's redaction lists the workspaces folder and reads the jamf-cli config: an
    // empty folder of the class's own for both, so the tests do not depend on what ran before
    // them or on this Mac.
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-webhook-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for key in ["JRC_TEST_WORKSPACES_ROOT", "XDG_CONFIG_HOME"] {
            saved[key] = ProcessInfo.processInfo.environment[key]
            setenv(key, root.path, 1)
        }
    }

    override func tearDownWithError() throws {
        for (key, value) in saved {
            if let value { setenv(key, value, 1) } else { unsetenv(key) }
        }
        try? FileManager.default.removeItem(at: root)
    }

    private let facts: [WebhookNotifier.Fact] = [
        .init(label: "Profile", value: "prod"),
        .init(label: "Status", value: "Success"),
    ]

    func testTeamsPayloadIsAdaptiveCardWithFacts() throws {
        let data = try XCTUnwrap(
            WebhookNotifier.payload(provider: .teams, title: "Jamf Report", facts: facts)
        )
        let obj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: data) as? [String: Any]
        )
        XCTAssertEqual(obj["type"] as? String, "message")
        let attachments = try XCTUnwrap(obj["attachments"] as? [[String: Any]])
        let content = try XCTUnwrap(attachments.first?["content"] as? [String: Any])
        XCTAssertEqual(content["type"] as? String, "AdaptiveCard")
        let body = try XCTUnwrap(content["body"] as? [[String: Any]])
        let factSet = try XCTUnwrap(body.first { $0["type"] as? String == "FactSet" })
        let cardFacts = try XCTUnwrap(factSet["facts"] as? [[String: String]])
        XCTAssertEqual(cardFacts.map { $0["title"] }, ["Profile", "Status"])
        XCTAssertEqual(cardFacts.map { $0["value"] }, ["prod", "Success"])
    }

    func testSlackPayloadIsBlockKitWithFallbackText() throws {
        let data = try XCTUnwrap(
            WebhookNotifier.payload(provider: .slack, title: "Jamf Report", facts: facts)
        )
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["text"] as? String, "Jamf Report", "fallback notification text")
        let blocks = try XCTUnwrap(obj["blocks"] as? [[String: Any]])
        let header = try XCTUnwrap(blocks.first { $0["type"] as? String == "header" })
        let headerText = try XCTUnwrap(header["text"] as? [String: Any])
        XCTAssertEqual(headerText["text"] as? String, "Jamf Report")
        let section = try XCTUnwrap(blocks.first { $0["type"] as? String == "section" })
        let sectionText = try XCTUnwrap(section["text"] as? [String: Any])
        let mrkdwn = try XCTUnwrap(sectionText["text"] as? String)
        XCTAssertTrue(mrkdwn.contains("*Profile:* prod"))
        XCTAssertTrue(mrkdwn.contains("*Status:* Success"))
    }

    // MARK: - Change log

    /// Change log section 8: a payload is built from strings the caller passes (`Fact` holds
    /// two), and no file that builds or sends one names the change log.
    func testNoWebhookPayloadBuilderTakesChangeLogInput() throws {
        XCTAssertEqual(
            Mirror(reflecting: facts[0]).children.compactMap(\.label), ["label", "value"])
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(
            at: sources, includingPropertiesForKeys: nil))
        var users: [String] = []
        for case let url as URL in enumerator where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            guard text.contains("WebhookNotifier") else { continue }
            users.append(url.lastPathComponent)
            XCTAssertFalse(
                text.contains("ChangeLog") || text.contains("change-log"),
                "\(url.lastPathComponent) names the change log and builds a webhook payload")
        }
        XCTAssertTrue(users.contains("WebhookNotifier.swift"), "scanned: \(users)")
        XCTAssertTrue(users.contains("ScheduledRunSignals.swift"), "scanned: \(users)")
    }

    // MARK: - NotifyConfig gating

    func testNotifyConfigUsabilityGate() {
        XCTAssertFalse(NotifyConfig().isUsable, "off + no url by default")
        XCTAssertFalse(
            NotifyConfig(enabled: true, provider: "teams", url: "http://insecure").isUsable,
            "must be https"
        )
        XCTAssertFalse(
            NotifyConfig(enabled: false, provider: "slack", url: "https://hooks.slack.com/x").isUsable,
            "disabled → not usable even with a valid url"
        )
        XCTAssertTrue(
            NotifyConfig(enabled: true, provider: "slack", url: "https://hooks.slack.com/x").isUsable
        )
    }

    /// A configured webhook whose URL does not parse is a failed send, not a no-op: the
    /// callers stamp the day as sent on `true`.
    func testUnparseableURLReportsFailureOnEverySender() async {
        let bad = NotifyConfig(enabled: true, provider: "teams", url: "https://exa mple.com/x")
        XCTAssertTrue(bad.isUsable)
        XCTAssertEqual(WebhookNotifier.endpoint(for: bad), .invalidURL)

        let sent = await WebhookNotifier.send(config: bad, title: "t", facts: facts)
        let failed = await WebhookNotifier.sendFailed(config: bad, title: "t", facts: facts)
        let alert = await WebhookNotifier.sendAlert(config: bad, title: "t", facts: facts)
        XCTAssertFalse(sent)
        XCTAssertFalse(failed)
        XCTAssertFalse(alert)
    }

    func testNotConfiguredWebhookIsStillANoOpSuccess() async {
        let off = NotifyConfig(enabled: false, provider: "teams", url: "https://exa mple.com/x")
        XCTAssertEqual(WebhookNotifier.endpoint(for: off), .notConfigured)
        let sent = await WebhookNotifier.send(config: off, title: "t", facts: facts)
        let alert = await WebhookNotifier.sendAlert(
            config: NotifyConfig(), title: "t", facts: facts)
        XCTAssertTrue(sent)
        XCTAssertTrue(alert)
    }

    func testNotifyConfigProviderResolution() {
        XCTAssertEqual(NotifyConfig(provider: "SLACK").resolvedProvider, .slack)
        XCTAssertEqual(NotifyConfig(provider: "teams").resolvedProvider, .teams)
        XCTAssertEqual(NotifyConfig(provider: "bogus").resolvedProvider, .teams, "unknown → teams")
        XCTAssertEqual(NotifyConfig().resolvedProvider, .teams, "nil → teams")
    }

    // MARK: - Failed-run digest builders

    func testTeamsFailedCardUsesAttentionColor() throws {
        let failedFacts: [WebhookNotifier.Fact] = [
            .init(label: "Profile", value: "prod"),
            .init(label: "Status", value: "Failed"),
            .init(label: "Error", value: "collect dead: 401"),
        ]
        let card = WebhookNotifier.teamsFailedCard(title: "Jamf Report — prod", facts: failedFacts)
        let attachments = try XCTUnwrap(card["attachments"] as? [[String: Any]])
        let content = try XCTUnwrap(attachments.first?["content"] as? [String: Any])
        let body = try XCTUnwrap(content["body"] as? [[String: Any]])
        let titleBlock = try XCTUnwrap(Self.titleBlock(in: body))
        XCTAssertEqual(titleBlock["color"] as? String, "Attention",
                       "failed-run card must use Attention color")
        let factSet = try XCTUnwrap(body.first { $0["type"] as? String == "FactSet" })
        let cardFacts = try XCTUnwrap(factSet["facts"] as? [[String: String]])
        XCTAssertEqual(cardFacts.map { $0["title"] }, ["Profile", "Status", "Error"])
        XCTAssertEqual(cardFacts.map { $0["value"] }, ["prod", "Failed", "collect dead: 401"])
    }

    func testTeamsFailedCardContainsNoSecretMaterial() throws {
        let failedFacts: [WebhookNotifier.Fact] = [
            .init(label: "Profile", value: "prod"),
            .init(label: "Status", value: "Failed"),
            .init(label: "Error", value: "collect dead: credentials expired"),
        ]
        let data = try XCTUnwrap(
            WebhookNotifier.failedPayload(provider: .teams, title: "Jamf Report", facts: failedFacts)
        )
        let text = String(data: data, encoding: .utf8) ?? ""
        // The payload must not contain URL-shaped content, tokens, or passwords.
        XCTAssertFalse(text.contains("https://"), "payload must not contain URLs")
        XCTAssertFalse(text.contains("Bearer"), "payload must not contain auth headers")
        XCTAssertFalse(text.contains("password"), "payload must not contain password literals")
    }

    func testSlackFailedBlocksPrefixesTitle() throws {
        let failedFacts: [WebhookNotifier.Fact] = [
            .init(label: "Profile", value: "school-prod"),
            .init(label: "Status", value: "Failed"),
        ]
        let blocks = WebhookNotifier.slackFailedBlocks(title: "Jamf Report — school-prod",
                                                       facts: failedFacts)
        let fallbackText = try XCTUnwrap(blocks["text"] as? String)
        XCTAssertTrue(fallbackText.hasPrefix("🔴 "),
                      "Slack failed digest must prefix fallback text with 🔴")
        let blockList = try XCTUnwrap(blocks["blocks"] as? [[String: Any]])
        let header = try XCTUnwrap(blockList.first { $0["type"] as? String == "header" })
        let headerText = try XCTUnwrap(header["text"] as? [String: Any])
        XCTAssertTrue((headerText["text"] as? String)?.hasPrefix("🔴 ") == true,
                      "Slack failed header block must also carry the 🔴 prefix")
    }

    func testSlackFailedBlocksContainsNoSecretMaterial() throws {
        let failedFacts: [WebhookNotifier.Fact] = [
            .init(label: "Profile", value: "prod"),
            .init(label: "Error", value: "connect failed"),
        ]
        let data = try XCTUnwrap(
            WebhookNotifier.failedPayload(provider: .slack, title: "Jamf Report", facts: failedFacts)
        )
        let text = String(data: data, encoding: .utf8) ?? ""
        XCTAssertFalse(text.contains("https://"), "payload must not contain URLs")
        XCTAssertFalse(text.contains("Bearer"), "payload must not contain auth headers")
    }

    func testSendFailedIsNoOpWhenWebhookDisabled() async {
        let config = NotifyConfig(enabled: false, provider: "teams",
                                  url: "https://example.com/hook")
        let sent = await WebhookNotifier.sendFailed(
            config: config, title: "Jamf Report",
            facts: [.init(label: "Status", value: "Failed")]
        )
        // When not usable, sendFailed returns true (no-op, not an error).
        XCTAssertTrue(sent, "disabled config must be a no-op (returns true)")
    }

    func testSendFailedIsNoOpWhenURLNotHTTPS() async {
        let config = NotifyConfig(enabled: true, provider: "teams",
                                  url: "http://insecure.example.com/hook")
        let sent = await WebhookNotifier.sendFailed(
            config: config, title: "Jamf Report",
            facts: [.init(label: "Status", value: "Failed")]
        )
        XCTAssertTrue(sent, "non-https URL must be a no-op (returns true)")
    }

    // MARK: - Markup sanitization (review CONSIDER C1)

    func testSanitizeNeutralizesSlackChannelBroadcast() {
        // <!channel> is Slack's @channel broadcast form. Escaping < and >
        // structurally destroys it — the angle brackets no longer delimit a
        // directive, so no broadcast ping can be injected via fact text.
        let out = WebhookNotifier.sanitize("<!channel>")
        XCTAssertFalse(out.contains("<"), "opening angle bracket must be escaped")
        XCTAssertFalse(out.contains(">"), "closing angle bracket must be escaped")
        XCTAssertEqual(out, "&lt;!channel&gt;")
    }

    func testSanitizeNeutralizesSlackUserMention() {
        let out = WebhookNotifier.sanitize("<@U123ABC>")
        XCTAssertFalse(out.contains("<"))
        XCTAssertFalse(out.contains(">"))
        XCTAssertEqual(out, "&lt;@U123ABC&gt;")
    }

    func testSanitizeEscapesAmpersandExactlyOnce() {
        // A lone & becomes &amp; — never &amp;amp;. Facts arrive as plain
        // strings, so the helper escapes them exactly once.
        XCTAssertEqual(WebhookNotifier.sanitize("Tom & Jerry"), "Tom &amp; Jerry")
        // An input containing what looks like an entity is still single-escaped
        // (the & is escaped, the rest is literal), never double-escaped.
        XCTAssertEqual(WebhookNotifier.sanitize("&amp;"), "&amp;amp;")
    }

    func testSanitizeLeavesBenignTextUnchanged() {
        XCTAssertEqual(WebhookNotifier.sanitize("prod"), "prod")
        XCTAssertEqual(WebhookNotifier.sanitize("Compliance Benchmark 92%"),
                       "Compliance Benchmark 92%")
    }

    func testSanitizeRoutesThroughEveryPayloadFamily() throws {
        // A single crafted fact value must be neutralized in all four families
        // (send / sendFailed / sendAlert) across both providers.
        let hostile: [WebhookNotifier.Fact] = [
            .init(label: "Profile", value: "<!channel>"),
        ]
        let builds: [Data?] = [
            WebhookNotifier.payload(provider: .teams, title: "T", facts: hostile),
            WebhookNotifier.payload(provider: .slack, title: "T", facts: hostile),
            WebhookNotifier.failedPayload(provider: .teams, title: "T", facts: hostile),
            WebhookNotifier.failedPayload(provider: .slack, title: "T", facts: hostile),
            WebhookNotifier.alertPayload(provider: .teams, title: "T", facts: hostile),
            WebhookNotifier.alertPayload(provider: .slack, title: "T", facts: hostile),
        ]
        for build in builds {
            let data = try XCTUnwrap(build)
            let text = try XCTUnwrap(String(data: data, encoding: .utf8))
            // JSON-encoded output must carry the escaped entity, never the raw
            // <!channel> directive form.
            XCTAssertTrue(text.contains("&lt;!channel&gt;"),
                          "each family must carry the neutralized form")
            XCTAssertFalse(text.contains("<!channel>"),
                           "no family may emit the raw broadcast directive")
        }
    }

    /// The title: the last TextBlock of the header band, after the product label.
    private static func titleBlock(in body: [[String: Any]]) -> [String: Any]? {
        (body.first?["items"] as? [[String: Any]])?.last
    }

    private static func band(_ card: [String: Any]) -> [String: Any]? {
        let content = (card["attachments"] as? [[String: Any]])?.first?["content"] as? [String: Any]
        return (content?["body"] as? [[String: Any]])?.first
    }

    func testEachCardKindHasItsBandAndTheProductLabel() throws {
        let cases: [(card: [String: Any], style: String)] = [
            (WebhookNotifier.teamsCard(title: "t", facts: facts), "emphasis"),
            (WebhookNotifier.teamsCard(title: "t", facts: facts, tone: .good), "good"),
            (WebhookNotifier.teamsCard(title: "t", facts: facts, tone: .warning), "warning"),
            (WebhookNotifier.teamsFailedCard(title: "t", facts: facts), "attention"),
            (WebhookNotifier.teamsAlertCard(title: "t", facts: facts), "warning"),
        ]
        for (card, style) in cases {
            let band = try XCTUnwrap(Self.band(card))
            XCTAssertEqual(band["type"] as? String, "Container")
            XCTAssertEqual(band["style"] as? String, style)
            let items = try XCTUnwrap(band["items"] as? [[String: Any]])
            XCTAssertEqual(items.first?["text"] as? String, ProductName.display.uppercased())
        }
        let slack = WebhookNotifier.slackBlocks(title: "t", facts: facts)
        let first = try XCTUnwrap((slack["blocks"] as? [[String: Any]])?.first)
        XCTAssertEqual(first["type"] as? String, "context", "Slack carries the same label")
    }

    func testTheFootSaysWhatSentItForWhomAndWhen() throws {
        let sentAt = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-10-26T15:37:00Z"))
        let full = WebhookNotifier.footer(organization: "Acme Corp", detail: .full, sentAt: sentAt)
        XCTAssertTrue(full.hasPrefix("\(ProductName.display) application notification · Acme Corp · Oct 26, 2026 at "), full)
        let minimal = WebhookNotifier.footer(
            organization: "Acme Corp", detail: .minimal, sentAt: sentAt)
        XCTAssertFalse(minimal.contains("Acme"), "minimal detail leaves the organisation out")
        XCTAssertTrue(minimal.hasPrefix("\(ProductName.display) application notification · Oct 26, 2026"))
        XCTAssertFalse(
            WebhookNotifier.footer(organization: nil, detail: .full, sentAt: sentAt)
                .contains("·  ·"), "no empty part when the organisation is unset")

        let card = WebhookNotifier.teamsCard(title: "t", facts: facts, footer: "**Acme**")
        let content = (card["attachments"] as? [[String: Any]])?.first?["content"] as? [String: Any]
        let last = try XCTUnwrap((content?["body"] as? [[String: Any]])?.last)
        XCTAssertEqual(last["isSubtle"] as? Bool, true)
        XCTAssertEqual(last["text"] as? String, "\\*\\*Acme\\*\\*", "the foot is escaped too")
        let slack = WebhookNotifier.slackFailedBlocks(title: "t", facts: facts, footer: "<!here>")
        let foot = try XCTUnwrap((slack["blocks"] as? [[String: Any]])?.last)
        XCTAssertEqual(foot["type"] as? String, "context")
        XCTAssertFalse("\(foot)".contains("<!here>"))
        XCTAssertEqual(
            (WebhookNotifier.slackBlocks(title: "t", facts: facts)["blocks"] as? [[String: Any]])?
                .last?["type"] as? String, "section", "no foot, no trailing block")
    }

    func testSanitizeAlsoNeutralizesTitle() throws {
        let card = WebhookNotifier.teamsCard(title: "<!here> alert", facts: [])
        let attachments = try XCTUnwrap(card["attachments"] as? [[String: Any]])
        let content = try XCTUnwrap(attachments.first?["content"] as? [String: Any])
        let body = try XCTUnwrap(content["body"] as? [[String: Any]])
        let titleBlock = try XCTUnwrap(Self.titleBlock(in: body))
        let titleText = try XCTUnwrap(titleBlock["text"] as? String)
        XCTAssertFalse(titleText.contains("<!here>"))
        XCTAssertTrue(titleText.contains("&lt;!here&gt;"))
    }

    // MARK: - Teams Markdown

    func testTeamsEscapesInlineMarkdown() {
        let cases: [(String, String)] = [
            ("**x**", "\\*\\*x\\*\\*"),
            ("_x_", "\\_x\\_"),
            ("[a](https://x)", "\\[a\\](https://x)"),
            ("`code`", "\\`code\\`"),
            ("a\\b", "a\\\\b"),
            ("Tom & <b>", "Tom &amp; &lt;b&gt;"),
            ("prod 92%", "prod 92%"),
            ("prod_east", "prod_east"),
            ("a_b_c", "a_b_c"),
            ("a_", "a\\_"),
            ("_a", "\\_a"),
            ("__a__", "\\_\\_a\\_\\_"),
            ("_prod_east_", "\\_prod_east\\_"),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(WebhookNotifier.sanitizeForTeams(input), expected, input)
        }
    }

    func testTeamsEscapesALineLeadingListOrHeadingMarker() {
        XCTAssertEqual(WebhookNotifier.sanitizeForTeams("- item"), "\\- item")
        XCTAssertEqual(WebhookNotifier.sanitizeForTeams("+ item"), "\\+ item")
        XCTAssertEqual(WebhookNotifier.sanitizeForTeams("# head"), "\\# head")
        XCTAssertEqual(WebhookNotifier.sanitizeForTeams("1. item"), "1\\. item")
        XCTAssertEqual(WebhookNotifier.sanitizeForTeams("> quote"), "&gt; quote")
        XCTAssertEqual(WebhookNotifier.sanitizeForTeams("ok\n- item\n12. two"),
                       "ok\n\\- item\n12\\. two")
        XCTAssertEqual(WebhookNotifier.sanitizeForTeams("a - b # c 1. d"), "a - b # c 1. d")
        // Values that only look like markers at the line start are left as typed.
        for value in ["92.4%", "26.7.1", "-2", "#3", "+5", "1.", "-"] {
            let expected = value == "1." ? "1\\." : (value == "-" ? "\\-" : value)
            XCTAssertEqual(WebhookNotifier.sanitizeForTeams(value), expected, value)
        }
    }

    func testEveryTeamsCardEscapesTitleAndFactsButSlackDoesNot() throws {
        let hostile = [WebhookNotifier.Fact(label: "**L**", value: "[a](https://x)")]
        let teams: [Data?] = [
            WebhookNotifier.payload(provider: .teams, title: "_T_", facts: hostile),
            WebhookNotifier.failedPayload(provider: .teams, title: "_T_", facts: hostile),
            WebhookNotifier.alertPayload(provider: .teams, title: "_T_", facts: hostile),
        ]
        for build in teams {
            let obj = try XCTUnwrap(JSONSerialization.jsonObject(
                with: try XCTUnwrap(build)) as? [String: Any])
            let attachments = try XCTUnwrap(obj["attachments"] as? [[String: Any]])
            let content = try XCTUnwrap(attachments.first?["content"] as? [String: Any])
            let body = try XCTUnwrap(content["body"] as? [[String: Any]])
            let title = try XCTUnwrap(Self.titleBlock(in: body)?["text"] as? String)
            XCTAssertTrue(title.contains("\\_T\\_"), title)
            let set = try XCTUnwrap(body.first { $0["type"] as? String == "FactSet" })
            let fact = try XCTUnwrap((set["facts"] as? [[String: String]])?.first)
            XCTAssertEqual(fact["title"], "\\*\\*L\\*\\*")
            XCTAssertEqual(fact["value"], "\\[a\\](https://x)")
        }
        let slack = try XCTUnwrap(String(data: try XCTUnwrap(WebhookNotifier.payload(
            provider: .slack, title: "_T_", facts: hostile)), encoding: .utf8))
        XCTAssertTrue(slack.contains("**L**"), slack)
        XCTAssertFalse(slack.contains("\\\\"), slack)
    }

    // MARK: - Minimal-detail fact reduction (HeadlessRun.swift assembly helpers)

    func testSuccessFactsFullKeepsRichFacts() {
        let full = successFacts(
            detail: .full, profile: "prod", mode: .jamfCLIFull,
            artifact: "report_prod_2026-07-06_101500.xlsx", sheetFailures: 2
        )
        XCTAssertEqual(full.map { $0.label },
                       ["Profile", "Run", "Status", "Sheets failed", "Report"])
        XCTAssertEqual(full.first { $0.label == "Status" }?.value, "Partial")
    }

    func testSuccessFactsMinimalKeepsOnlyProfileRunStatus() {
        let minimal = successFacts(
            detail: .minimal, profile: "prod", mode: .jamfCLIFull,
            artifact: "report_prod_2026-07-06_101500.xlsx", sheetFailures: 2
        )
        XCTAssertEqual(minimal.map { $0.label }, ["Profile", "Run", "Status"])
        // Filename (embeds profile+timestamp) and sheet-failure count dropped.
        XCTAssertFalse(minimal.contains { $0.label == "Report" })
        XCTAssertFalse(minimal.contains { $0.label == "Sheets failed" })
        // Status still reflects the partial run (it's a status word, not data).
        XCTAssertEqual(minimal.first { $0.label == "Status" }?.value, "Partial")
    }

    /// An HTML report written without a source it could not read is a partial run, and the card
    /// names the source in the report's own words; a report has no sheets, so no sheet count.
    func testSuccessFactsNameTheSourcesAReportCouldNotRead() {
        let unread: [UnreadSource] = [.auditSnapshot, .patchFailureScan]
        let full = successFacts(
            detail: .full, profile: "prod", mode: .jamfCLIOnly, artifact: "report.html",
            sheetFailures: 0, unreadSources: unread)
        XCTAssertEqual(
            full.map { $0.label }, ["Profile", "Run", "Status", "Sources not read", "Report"])
        XCTAssertEqual(full.first { $0.label == "Status" }?.value, "Partial")
        XCTAssertEqual(
            full.first { $0.label == "Sources not read" }?.value,
            "the audit snapshot, the patch failure scan")
        let both = successFacts(
            detail: .full, profile: "prod", mode: .jamfCLIFull, artifact: "report.xlsx",
            sheetFailures: 2, unreadSources: unread)
        XCTAssertEqual(
            both.map { $0.label },
            ["Profile", "Run", "Status", "Sheets failed", "Sources not read", "Report"])
        let minimal = successFacts(
            detail: .minimal, profile: "prod", mode: .jamfCLIOnly, artifact: "report.html",
            sheetFailures: 0, unreadSources: unread)
        XCTAssertEqual(minimal.map { $0.label }, ["Profile", "Run", "Status"])
        XCTAssertEqual(minimal.first { $0.label == "Status" }?.value, "Partial")
    }

    /// Partial for the CSV folder alone: the card says which part is missing, and only then.
    func testSuccessFactsNameACSVFolderThatWasNotWritten() {
        // Partial both times: a run can be that for another reason.
        func facts(_ detail: NotifyConfig.Detail, missing: Bool) -> [WebhookNotifier.Fact] {
            successFacts(
                detail: detail, profile: "prod", mode: .jamfCLIOnly, artifact: "report.xlsx",
                sheetFailures: 0, csvFolderMissing: missing, partial: true)
        }
        let full = facts(.full, missing: true)
        XCTAssertEqual(full.map { $0.label }, ["Profile", "Run", "Status", "CSV folder", "Report"])
        XCTAssertEqual(full.first { $0.label == "CSV folder" }?.value, "Not written")
        XCTAssertEqual(
            facts(.full, missing: false).map { $0.label }, ["Profile", "Run", "Status", "Report"])
        // A status, which the short card carries as well.
        XCTAssertEqual(
            facts(.minimal, missing: true).map { $0.label },
            ["Profile", "Run", "Status", "CSV folder"])
        XCTAssertEqual(
            facts(.minimal, missing: false).map { $0.label }, ["Profile", "Run", "Status"])
    }

    func testFailureFactsFullRedactsHostnameFromError() {
        // A network errorDescription can embed the Jamf server hostname — the
        // only free-text egress channel. Full mode must scrub it.
        let host = "jamf.prod-example.gov"
        let error = "collect failed: could not connect to https://\(host)/api/v1/auth"
        let full = failureFacts(
            detail: .full, profile: "prod", mode: .jamfCLIFull, errorDescription: error
        )
        let errorFact = full.first { $0.label == "Error" }
        XCTAssertNotNil(errorFact, "full mode carries the (redacted) error fact")
        XCTAssertFalse(errorFact?.value.contains(host) == true,
                       "the raw server hostname must not survive redaction")
        XCTAssertTrue(errorFact?.value.contains("host-") == true,
                      "the hostname is replaced by a redaction placeholder")
    }

    func testFailureFactsFullRedactsScopeIDs() {
        // jamf-cli repeats the tenant/environment ID in "Environment not found" lines.
        let id = "3f2b8c1e-5d4a-4e7b-9c10-a1b2c3d4e5f6"
        let error = "[ENVIRONMENT_NOT_FOUND] Environment '\(id)' not found."
        var asked: [String] = []
        let full = failureFacts(
            detail: .full, profile: "harbor", mode: .jamfCLIFull, errorDescription: error,
            scopeIDs: { asked.append($0); return $0 == "harbor" ? [id.uppercased()] : [] }
        )
        XCTAssertEqual(asked, ["harbor"])
        let value = full.first { $0.label == "Error" }?.value ?? ""
        XCTAssertFalse(value.lowercased().contains("3f2b8c1e"), value)
        XCTAssertTrue(value.contains("not found."), value)
    }

    func testFailureFactsFullRedactsBearerTokenFromError() {
        let token = "Bearer abcdEFGH1234567890xyzTOKEN"
        let full = failureFacts(
            detail: .full, profile: "prod", mode: .jamfCLIFull,
            errorDescription: "auth echoed \(token)"
        )
        let errorFact = full.first { $0.label == "Error" }
        XCTAssertFalse(errorFact?.value.contains("abcdEFGH1234567890xyzTOKEN") == true)
        XCTAssertTrue(errorFact?.value.contains("REDACTED_BEARER") == true)
    }

    func testFailureFactsMinimalDropsErrorEntirely() {
        let full = failureFacts(
            detail: .minimal, profile: "prod", mode: .jamfCLIFull,
            errorDescription: "collect failed: https://jamf.prod-example.gov timed out"
        )
        XCTAssertEqual(full.map { $0.label }, ["Profile", "Run", "Status"])
        XCTAssertEqual(full.first { $0.label == "Status" }?.value, "Failed")
        XCTAssertFalse(full.contains { $0.label == "Error" },
                       "minimal mode carries no free-text error channel at all")
    }

    func testAlertFactsFullListsEveryHit() {
        let hits = [
            MetricAlertHit(metricLabel: "FileVault", ruleDescription: "below 90",
                           current: 82, prior: nil, message: "82% below 90"),
            MetricAlertHit(metricLabel: "Patch", ruleDescription: "drops_more_than 5",
                           current: 60, prior: 70, message: "dropped 10pp"),
        ]
        let full = alertFacts(detail: .full, profile: "prod", hits: hits)
        XCTAssertEqual(full.map { $0.label }, ["Profile", "FileVault", "Patch"])
        XCTAssertEqual(full.first { $0.label == "FileVault" }?.value, "82% below 90")
    }

    func testAlertFactsMinimalHidesMetricNamesAndValues() {
        let hits = [
            MetricAlertHit(metricLabel: "FileVault", ruleDescription: "below 90",
                           current: 82, prior: nil, message: "82% below 90"),
            MetricAlertHit(metricLabel: "Patch", ruleDescription: "below 80",
                           current: 60, prior: nil, message: "60% below 80"),
        ]
        let minimal = alertFacts(detail: .minimal, profile: "prod", hits: hits)
        XCTAssertEqual(minimal.map { $0.label }, ["Profile", "Alerts"])
        XCTAssertEqual(minimal.first { $0.label == "Alerts" }?.value, "2 rules tripped")
        // No metric name, value, threshold, or date leaks.
        let joined = minimal.map { "\($0.label)\($0.value)" }.joined()
        XCTAssertFalse(joined.contains("FileVault"))
        XCTAssertFalse(joined.contains("82"))
        XCTAssertFalse(joined.contains("below"))
    }

    func testAlertFactsMinimalSingularWording() {
        let hits = [
            MetricAlertHit(metricLabel: "FileVault", ruleDescription: "below 90",
                           current: 82, prior: nil, message: "82% below 90"),
        ]
        let minimal = alertFacts(detail: .minimal, profile: "prod", hits: hits)
        XCTAssertEqual(minimal.first { $0.label == "Alerts" }?.value, "1 rule tripped")
    }

    // MARK: - Overdue dead-man digest reduction (WorkspaceStore+Automation)

    func testOverdueFactsFullListsEverySchedule() {
        let issues = [
            AutomationHealthIssue(
                label: "com.x.prod.freshness", displayName: "Daily freshness",
                kind: .overdue, isMulti: false, profile: "prod",
                expectedFire: Date(timeIntervalSince1970: 1_700_000_000),
                lastRunFinishedAt: nil),
            AutomationHealthIssue(
                label: "com.x.prod.weekly-report", displayName: "Weekly reports",
                kind: .overdue, isMulti: false, profile: "prod",
                expectedFire: nil, lastRunFinishedAt: nil),
        ]
        let full = WorkspaceStore.overdueFacts(detail: .full, profile: "prod", overdue: issues)
        XCTAssertEqual(full.map { $0.label }, ["prod — Daily freshness", "prod — Weekly reports"])
        XCTAssertEqual(full.first { $0.label == "prod — Weekly reports" }?.value, "no run recorded")
    }

    /// The evaluation is fleet-wide: an issue's OWN profile must appear on its
    /// fact, not whichever profile happened to send the digest (the bug: the
    /// full-detail card previously carried no attribution at all).
    func testOverdueFactsFullAttributesEachScheduleToItsOwnProfileNotTheSender() {
        let issues = [
            AutomationHealthIssue(
                label: "com.x.prod.freshness", displayName: "Daily freshness",
                kind: .overdue, isMulti: false, profile: "prod",
                expectedFire: nil, lastRunFinishedAt: nil),
        ]
        // Digest sent via "dev"'s webhook, but the schedule itself belongs to "prod".
        let full = WorkspaceStore.overdueFacts(detail: .full, profile: "dev", overdue: issues)
        XCTAssertEqual(full.first?.label, "prod — Daily freshness")
    }

    /// An `isMulti` (global managed) schedule belongs to no single profile — it
    /// must be labeled fleet-wide, matching OverviewView's banner wording,
    /// never attributed to the sending profile or left unattributed.
    func testOverdueFactsFullLabelsMultiAsFleetWideNotAnyProfile() {
        let issues = [
            AutomationHealthIssue(
                label: "com.x.multi.managed-backup", displayName: "Managed Backup",
                kind: .overdue, isMulti: true, profile: "",
                expectedFire: nil, lastRunFinishedAt: nil),
        ]
        let full = WorkspaceStore.overdueFacts(detail: .full, profile: "prod", overdue: issues)
        XCTAssertEqual(full.first?.label, "Managed automation (all profiles) — Backup")
    }

    func testOverdueFactsMinimalCollapsesToCount() {
        let issues = [
            AutomationHealthIssue(
                label: "com.x.managed-freshness", displayName: "Daily freshness",
                kind: .overdue, expectedFire: nil, lastRunFinishedAt: nil),
            AutomationHealthIssue(
                label: "com.x.managed-reports", displayName: "Weekly reports",
                kind: .overdue, expectedFire: nil, lastRunFinishedAt: nil),
        ]
        let minimal = WorkspaceStore.overdueFacts(detail: .minimal, profile: "prod", overdue: issues)
        XCTAssertEqual(minimal.map { $0.label }, ["Profile", "Overdue"])
        XCTAssertEqual(minimal.first { $0.label == "Overdue" }?.value,
                       "2 schedules missed their run")
        // Schedule display names never leak in minimal mode.
        let joined = minimal.map { "\($0.label)\($0.value)" }.joined()
        XCTAssertFalse(joined.contains("Daily freshness"))
        XCTAssertFalse(joined.contains("Weekly reports"))
    }

    func testOverdueFactsMinimalSingularWording() {
        let issues = [
            AutomationHealthIssue(
                label: "com.x.managed-freshness", displayName: "Daily freshness",
                kind: .overdue, expectedFire: nil, lastRunFinishedAt: nil),
        ]
        let minimal = WorkspaceStore.overdueFacts(detail: .minimal, profile: "prod", overdue: issues)
        XCTAssertEqual(minimal.first { $0.label == "Overdue" }?.value,
                       "1 schedule missed their run")
    }

    /// A `.tickerDisabled` issue is a distinct doorbell fact, not a schedule
    /// name — full mode names the remedy, minimal mode never says "missed
    /// their run" (nothing was scheduled to run; the background item itself
    /// is disabled).
    func testOverdueFactsTickerDisabledNamesLoginItemsNotAScheduleMiss() {
        let issues = [
            AutomationHealthIssue(
                label: AutomationHealth.tickerLabel, displayName: "Background item disabled",
                kind: .tickerDisabled, isMulti: true, profile: "",
                expectedFire: nil, lastRunFinishedAt: nil),
        ]
        let full = WorkspaceStore.overdueFacts(detail: .full, profile: "prod", overdue: issues)
        XCTAssertTrue(full.contains { $0.value.contains("Login Items") })

        let minimal = WorkspaceStore.overdueFacts(
            detail: .minimal, profile: "prod", overdue: issues
        )
        XCTAssertTrue(minimal.contains { $0.value == "background item disabled" })
        XCTAssertFalse(minimal.contains { $0.value.contains("missed their run") })
    }

    func testANon2xxAnswerFailsTheSendAndReportsTheStatusWithoutTheURL() async {
        WebhookCapture.start()
        defer { WebhookCapture.stop() }
        WebhookCapture.respond(with: 404)
        let config = NotifyConfig(
            enabled: true, provider: "slack", url: WebhookCapture.webhookURL)
        let senders: [(NotifyConfig, String, [WebhookNotifier.Fact], WebhookNotifier.DeliveryFailure?)
            async -> Bool] = [
            { await WebhookNotifier.send(config: $0, title: $1, facts: $2, failure: $3) },
            { await WebhookNotifier.sendFailed(config: $0, title: $1, facts: $2, failure: $3) },
            { await WebhookNotifier.sendAlert(config: $0, title: $1, facts: $2, failure: $3) },
        ]
        for send in senders {
            let failure = WebhookNotifier.DeliveryFailure()
            let delivered = await send(config, "t", facts, failure)
            XCTAssertFalse(delivered)
            XCTAssertEqual(failure.reason, "HTTP 404 from the slack webhook")
        }
        WebhookCapture.respond(with: 200)
        let ok = WebhookNotifier.DeliveryFailure()
        let delivered = await WebhookNotifier.send(config: config, title: "t", facts: facts, failure: ok)
        XCTAssertTrue(delivered)
        XCTAssertNil(ok.reason)
    }

    /// What a sent card carries, not only what its session was set to.
    func testASentCardCarriesTheFixedHeaders() async throws {
        WebhookCapture.start()
        defer { WebhookCapture.stop() }
        let config = NotifyConfig(enabled: true, provider: "slack", url: WebhookCapture.webhookURL)
        let delivered = await WebhookNotifier.send(config: config, title: "t", facts: facts)
        XCTAssertTrue(delivered)
        let headers = try XCTUnwrap(WebhookCapture.sentHeaders.last)
        XCTAssertEqual(headers["User-Agent"], ProductName.userAgent)
        XCTAssertEqual(headers["Accept-Language"], "*")
    }
}
