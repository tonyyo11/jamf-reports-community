import Foundation
import os

/// Opt-in scheduled-run webhook digest (v2.2.0 Phase 3). Posts a compact
/// summary of a completed scheduled run to a Microsoft Teams or Slack incoming
/// webhook. OFF by default — the caller gates on `NotifyConfig.isUsable`.
///
/// Best-effort: a failed post logs a warning and never throws into the run.
/// Payload builders are pure and unit-tested; the network send is thin.
enum WebhookNotifier {

    /// One labeled fact in the digest (e.g. "Profile" → "prod").
    struct Fact: Sendable, Equatable {
        let label: String
        let value: String
    }

    // MARK: - Markup sanitization

    /// Neutralize webhook control markup in a single label/value/title before it
    /// enters a payload (review CONSIDER C1, applied uniformly to both providers).
    ///
    /// Escapes the three characters Slack's `mrkdwn` treats as control sequences
    /// — `&` → `&amp;`, `<` → `&lt;`, `>` → `&gt;` (Slack's own escaping rules).
    /// Escaping `<`/`>` structurally destroys Slack's mention/directive forms
    /// (`<!channel>`, `<!here>`, `<@U123>`, `<https://evil|click>`), so untrusted
    /// fact text can never inject a broadcast ping or a disguised link.
    ///
    /// Teams renders Markdown in `TextBlock` text and in `FactSet` titles and values
    /// (bold, italic, links, lists), so a name like `**x**` or `[a](https://x)` would
    /// format or link. `sanitizeForTeams` adds that escaping on top of this one; the
    /// `&`/`<`/`>` escape still applies there.
    ///
    /// `&` is escaped first so an already-`<`/`>`-escaped entity is never
    /// double-escaped (facts arrive as plain strings, escaped exactly once).
    static func sanitize(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;", options: .literal)
            .replacingOccurrences(of: "<", with: "&lt;", options: .literal)
            .replacingOccurrences(of: ">", with: "&gt;", options: .literal)
    }

    /// Sanitize a fact's label and value in one step.
    private static func sanitize(_ fact: Fact) -> Fact {
        Fact(label: sanitize(fact.label), value: sanitize(fact.value))
    }

    /// `sanitize`, then a backslash before each backslash, asterisk, bracket and backtick,
    /// before an underscore that is not between two letters or digits (`prod_east` cannot
    /// open emphasis and stays as typed), and before a line-leading `#`, `-`, `+` or `N.`
    /// marker followed by a space (so `92.4%` or `-2` stay as typed; a leading `>` is
    /// already `&gt;`). Slack uses `sanitize` alone.
    static func sanitizeForTeams(_ text: String) -> String {
        let marked = sanitize(text)
            .replacingOccurrences(of: "([\\\\*\\[\\]`])", with: "\\\\$1",
                                  options: .regularExpression)
            .replacingOccurrences(
                of: "(?<![\\p{L}\\p{N}])_|_(?![\\p{L}\\p{N}])", with: "\\\\_",
                options: .regularExpression)
        return marked
            .replacingOccurrences(of: "(?m)^([ \t]*)([#\\-+])(?=[ \t]|$)", with: "$1\\\\$2",
                                  options: .regularExpression)
            .replacingOccurrences(of: "(?m)^([ \t]*)([0-9]+)\\.(?=[ \t]|$)", with: "$1$2\\\\.",
                                  options: .regularExpression)
    }

    private static func sanitizeForTeams(_ fact: Fact) -> Fact {
        Fact(label: sanitizeForTeams(fact.label), value: sanitizeForTeams(fact.value))
    }

    /// JSON body for `provider`. Pure — no network. Returns nil only if
    /// serialization fails (never expected for these literal structures).
    static func payload(
        provider: NotifyConfig.Provider, title: String, facts: [Fact], tone: Tone = .neutral,
        footer: String? = nil
    ) -> Data? {
        let object: [String: Any]
        switch provider {
        case .teams: object = teamsCard(title: title, facts: facts, tone: tone, footer: footer)
        case .slack: object = slackBlocks(title: title, facts: facts, footer: footer)
        }
        return try? JSONSerialization.checkedData(withJSONObject: object, options: [.sortedKeys])
    }

    /// JSON body for a failed-run digest. Uses a red/attention accent so the
    /// failure stands out from success digests on Teams and Slack. Pure — no network.
    static func failedPayload(
        provider: NotifyConfig.Provider, title: String, facts: [Fact], footer: String? = nil
    ) -> Data? {
        let object: [String: Any]
        switch provider {
        case .teams: object = teamsFailedCard(title: title, facts: facts, footer: footer)
        case .slack: object = slackFailedBlocks(title: title, facts: facts, footer: footer)
        }
        return try? JSONSerialization.checkedData(withJSONObject: object, options: [.sortedKeys])
    }

    /// JSON body for a metric-alert digest (2.6 "trust trio" #1). Uses an
    /// Attention accent + ⚠️ so a tripped-threshold alert stands out from
    /// routine success digests. Pure — no network.
    static func alertPayload(
        provider: NotifyConfig.Provider, title: String, facts: [Fact], footer: String? = nil
    ) -> Data? {
        let object: [String: Any]
        switch provider {
        case .teams: object = teamsAlertCard(title: title, facts: facts, footer: footer)
        case .slack: object = slackAlertBlocks(title: title, facts: facts, footer: footer)
        }
        return try? JSONSerialization.checkedData(withJSONObject: object, options: [.sortedKeys])
    }

    /// The color a card carries: its Teams header band. A success digest is `good`, a partial
    /// one `warning`, a failure `attention`; the heartbeat and the test are `neutral`.
    enum Tone: Sendable {
        case neutral, good, warning, attention

        var containerStyle: String {
            switch self {
            case .neutral: "emphasis"
            case .good: "good"
            case .warning: "warning"
            case .attention: "attention"
            }
        }
    }

    /// Microsoft Teams Adaptive Card: a header band colored by `tone`, holding the product
    /// label and the title, then the facts.
    static func teamsCard(
        title rawTitle: String, facts rawFacts: [Fact], tone: Tone = .neutral,
        footer: String? = nil
    ) -> [String: Any] {
        teamsAdaptiveCard(
            title: sanitizeForTeams(rawTitle), facts: rawFacts, tone: tone, footer: footer)
    }

    /// Microsoft Teams Adaptive Card for a failed run: red band and title.
    static func teamsFailedCard(
        title rawTitle: String, facts rawFacts: [Fact], footer: String? = nil
    ) -> [String: Any] {
        teamsAdaptiveCard(
            title: sanitizeForTeams(rawTitle), facts: rawFacts, tone: .attention, footer: footer)
    }

    /// Microsoft Teams Adaptive Card for a metric alert: amber band and a ⚠️ before the title,
    /// so a tripped threshold reads apart from both success and failure.
    static func teamsAlertCard(
        title rawTitle: String, facts rawFacts: [Fact], footer: String? = nil
    ) -> [String: Any] {
        teamsAdaptiveCard(
            title: "⚠️ \(sanitizeForTeams(rawTitle))", facts: rawFacts, tone: .warning,
            footer: footer)
    }

    /// The one Teams layout (Adaptive Card 1.4, which Teams Workflows posts as sent). `title`
    /// arrives sanitized; the facts are sanitized here.
    private static func teamsAdaptiveCard(
        title: String, facts rawFacts: [Fact], tone: Tone, footer: String?
    ) -> [String: Any] {
        let facts = rawFacts.map(sanitizeForTeams)
        var body: [[String: Any]] = [
            [
                "type": "Container", "style": tone.containerStyle, "bleed": true,
                "items": [
                    ["type": "TextBlock", "text": ProductName.display.uppercased(), "size": "Small",
                     "weight": "Bolder", "isSubtle": true, "spacing": "None"],
                    titleBlock(title, tone: tone),
                ],
            ],
            ["type": "FactSet", "spacing": "Medium",
             "facts": facts.map { ["title": $0.label, "value": $0.value] }],
        ]
        if let footer {
            body.append([
                "type": "TextBlock", "text": sanitizeForTeams(footer), "size": "Small",
                "isSubtle": true, "wrap": true, "spacing": "Medium", "separator": true,
            ])
        }
        return [
            "type": "message",
            "attachments": [[
                "contentType": "application/vnd.microsoft.card.adaptive",
                "contentUrl": NSNull(),
                "content": [
                    "$schema": "http://adaptivecards.io/schemas/adaptive-card.json",
                    "type": "AdaptiveCard",
                    "version": "1.4",
                    "body": body,
                ],
            ]],
        ]
    }

    private static func titleBlock(_ title: String, tone: Tone) -> [String: Any] {
        var block: [String: Any] = [
            "type": "TextBlock", "size": "Large", "weight": "Bolder", "wrap": true,
            "spacing": "Small", "text": title,
        ]
        if tone == .attention { block["color"] = "Attention" }
        return block
    }

    /// Slack Block Kit message. `text` is the notification/fallback line; the
    /// blocks render the header + a mrkdwn fact list.
    static func slackBlocks(
        title rawTitle: String, facts rawFacts: [Fact], footer: String? = nil
    ) -> [String: Any] {
        let title = sanitize(rawTitle)
        let facts = rawFacts.map(sanitize)
        let factLines = facts.map { "*\($0.label):* \($0.value)" }.joined(separator: "\n")
        return [
            "text": title,
            "blocks": [
                slackProductLabel,
                ["type": "header",
                 "text": ["type": "plain_text", "text": title]],
                ["type": "section",
                 "text": ["type": "mrkdwn", "text": factLines.isEmpty ? title : factLines]],
            ] + slackFooter(footer),
        ]
    }

    /// Slack Block Kit message for a failed run. Prefixes the header with a
    /// red-circle emoji so failures stand out in notification feeds.
    static func slackFailedBlocks(
        title rawTitle: String, facts rawFacts: [Fact], footer: String? = nil
    ) -> [String: Any] {
        let failedTitle = "🔴 \(sanitize(rawTitle))"
        let facts = rawFacts.map(sanitize)
        let factLines = facts.map { "*\($0.label):* \($0.value)" }.joined(separator: "\n")
        return [
            "text": failedTitle,
            "blocks": [
                slackProductLabel,
                ["type": "header",
                 "text": ["type": "plain_text", "text": failedTitle]],
                ["type": "section",
                 "text": ["type": "mrkdwn", "text": factLines.isEmpty ? failedTitle : factLines]],
            ] + slackFooter(footer),
        ]
    }

    /// Slack Block Kit message for a metric alert. Prefixes the header with a
    /// warning emoji so tripped thresholds stand out in notification feeds.
    static func slackAlertBlocks(
        title rawTitle: String, facts rawFacts: [Fact], footer: String? = nil
    ) -> [String: Any] {
        let alertTitle = "⚠️ \(sanitize(rawTitle))"
        let facts = rawFacts.map(sanitize)
        let factLines = facts.map { "*\($0.label):* \($0.value)" }.joined(separator: "\n")
        return [
            "text": alertTitle,
            "blocks": [
                slackProductLabel,
                ["type": "header",
                 "text": ["type": "plain_text", "text": alertTitle, "emoji": true]],
                ["type": "section",
                 "text": ["type": "mrkdwn", "text": factLines.isEmpty ? alertTitle : factLines]],
            ] + slackFooter(footer),
        ]
    }

    /// The fine print as a trailing context block, or nothing.
    private static func slackFooter(_ footer: String?) -> [[String: Any]] {
        guard let footer else { return [] }
        return [["type": "context", "elements": [["type": "mrkdwn", "text": sanitize(footer)]]]]
    }

    /// The fine print under every card: what sent it, the organisation (`branding.org_name`,
    /// left out at minimal detail) and when, in this Mac's time zone.
    static func footer(organization: String?, detail: NotifyConfig.Detail, sentAt: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "MMM d, yyyy 'at' h:mm a zzz"
        let org = detail == .full ? organization : nil
        return ["\(ProductName.display) application notification", org, formatter.string(from: sentAt)]
            .compactMap { $0 }.joined(separator: " · ")
    }

    /// `branding.org_name` of `profile`'s workspace, filtered like other text from config.yaml,
    /// or nil when unset or unreadable.
    static func organization(profile: String) -> String? {
        guard let workspace = ProfileService.workspaceURL(for: profile) else { return nil }
        let config = ConfigLoader.loadBestEffort(
            from: workspace.appendingPathComponent("config.yaml"),
            defaultsEffect: "the notification names no organization")
        return organization(from: config)
    }

    static func organization(from config: ReportConfig?) -> String? {
        let name = ConfigSchema.displayText(config?.branding?.resolvedOrgName ?? "")
        return name.isEmpty ? nil : name
    }

    /// "Jamf Reports" above every Slack header, as Teams' band label.
    private static var slackProductLabel: [String: Any] { [
        "type": "context", "elements": [["type": "mrkdwn", "text": "*\(ProductName.display)*"]],
    ] }

    enum Endpoint: Equatable {
        case notConfigured
        case invalidURL
        case url(URL)
    }

    /// Splits "not configured" (a no-op) from "configured but unparseable". The callers stamp
    /// their once-a-day marker or ledger on `true`, so an unparseable URL must report failure
    /// or the alert is dropped for good and the day never retried.
    static func endpoint(for config: NotifyConfig) -> Endpoint {
        guard config.isUsable else { return .notConfigured }
        guard let url = URL(string: config.resolvedURL) else {
            AppLogger.webhook.error(
                "WebhookNotifier: notify.url is not a valid URL; nothing was sent"
            )
            return .invalidURL
        }
        return .url(url)
    }

    /// Post `facts` under `title` to the configured webhook. No-op when the
    /// config is not usable (off / no https URL). Never throws.
    ///
    /// Returns `true` when the post is a no-op (webhook disabled) or succeeds
    /// with a 2xx response. Returns `false` on encode failure, non-2xx, or
    /// network error so callers can record a warning in the run audit trail.
    @discardableResult
    static func send(
        config: NotifyConfig, title: String, facts: [Fact], tone: Tone = .neutral,
        organization: String? = nil, failure: DeliveryFailure? = nil
    ) async -> Bool {
        let ep = endpoint(for: config)
        guard case .url(let url) = ep else { return ep == .notConfigured }
        AppLogger.webhook.debug("posting \(config.resolvedProvider.rawValue, privacy: .public) digest")
        let footer = Self.footer(
            organization: organization, detail: config.resolvedDetail, sentAt: Date())
        guard let body = payload(
            provider: config.resolvedProvider, title: title, facts: facts, tone: tone,
            footer: footer) else {
            AppLogger.webhook.warning(
                "WebhookNotifier: failed to encode \(config.resolvedProvider.rawValue, privacy: .public) payload"
            )
            return false
        }
        return await deliver(
            to: url, body: body, provider: config.resolvedProvider, kind: "", failure: failure)
    }

    /// Post a failed-run digest using the attention-styled card/blocks. Gated on
    /// `config.isUsable` — no-op when webhook is off or URL is not https.
    /// Never throws.
    @discardableResult
    static func sendFailed(
        config: NotifyConfig, title: String, facts: [Fact], organization: String? = nil,
        failure: DeliveryFailure? = nil
    ) async -> Bool {
        let ep = endpoint(for: config)
        guard case .url(let url) = ep else { return ep == .notConfigured }
        let footer = Self.footer(
            organization: organization, detail: config.resolvedDetail, sentAt: Date())
        guard let body = failedPayload(
            provider: config.resolvedProvider, title: title, facts: facts, footer: footer) else {
            AppLogger.webhook.warning(
                "WebhookNotifier: failed to encode failed-run \(config.resolvedProvider.rawValue, privacy: .public) payload"
            )
            return false
        }
        return await deliver(
            to: url, body: body, provider: config.resolvedProvider, kind: "failed-run", failure: failure)
    }

    /// Post a metric-alert digest using the attention-styled card/blocks. Gated
    /// on `config.isUsable` — no-op when webhook is off or URL is not https.
    /// Never throws.
    @discardableResult
    static func sendAlert(
        config: NotifyConfig, title: String, facts: [Fact], organization: String? = nil,
        failure: DeliveryFailure? = nil
    ) async -> Bool {
        let ep = endpoint(for: config)
        guard case .url(let url) = ep else { return ep == .notConfigured }
        let footer = Self.footer(
            organization: organization, detail: config.resolvedDetail, sentAt: Date())
        guard let body = alertPayload(
            provider: config.resolvedProvider, title: title, facts: facts, footer: footer) else {
            AppLogger.webhook.warning(
                "WebhookNotifier: failed to encode alert \(config.resolvedProvider.rawValue, privacy: .public) payload"
            )
            return false
        }
        return await deliver(
            to: url, body: body, provider: config.resolvedProvider, kind: "alert", failure: failure)
    }

    /// Why the last post through a `send` call did not land, for a caller that reports it.
    /// Holds a status or an error class, never the URL, which is the credential.
    final class DeliveryFailure: Sendable {
        private let stored = OSAllocatedUnfairLock<String?>(initialState: nil)
        var reason: String? { stored.withLock { $0 } }
        fileprivate func record(_ reason: String) { stored.withLock { $0 = reason } }
    }

    private static func deliver(
        to url: URL, body: Data, provider: NotifyConfig.Provider, kind: String,
        failure: DeliveryFailure?
    ) async -> Bool {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        request.timeoutInterval = 10
        let what = kind.isEmpty ? "webhook" : "\(kind) webhook"
        do {
            // Ephemeral, and no redirect off the webhook's host: the URL is a credential.
            let session = HTTPSession.make(request: 15, resource: 30)
            defer { session.finishTasksAndInvalidate() }
            let (_, response) = try await session.data(
                for: request, delegate: HTTPSession.RedirectRule.sameHost(as: url))
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                failure?.record("HTTP \(http.statusCode) from the \(provider.rawValue) webhook")
                AppLogger.webhook.error(
                    "WebhookNotifier: \(what, privacy: .public) (\(provider.rawValue, privacy: .public)) returned HTTP \(http.statusCode)")
                return false
            }
            return true
        } catch {
            let code = (error as NSError)
            failure?.record("could not reach the \(provider.rawValue) webhook (\(code.domain) \(code.code))")
            AppLogger.webhook.warning(
                "WebhookNotifier: \(what, privacy: .public) post failed: \(error.englishDescription, privacy: .private)"
            )
            return false
        }
    }
}
