import CryptoKit
import Foundation

// MARK: - HtmlReport

/// T-13 integrity envelope: placeholder for the self-attesting SHA-256 hash.
/// Same shape as a real hex digest (64 chars) so HTML structure is identical
/// pre- and post-substitution. A verifier reproduces the digest by replacing
/// the embedded hash with this placeholder and re-hashing the bytes.
let HTMLReportSHA256Placeholder = String(repeating: "0", count: 64)

/// Generates a self-contained `.html` instance report from cached jamf-cli JSON snapshots.
///
/// The page runs top to bottom: a header of facts (profile, collection date, jamf-cli version,
/// Mac count, template, reporting week), six figures with their change over about a week,
/// a short "Needs attention" list, jamf-cli's fleet dashboard when one was collected, then
/// collapsed detail groups (each a `<details>` whose summary carries its headline numbers)
/// and a collapsed audit appendix. Which of those a report has comes from the template's
/// `htmlSections`; which groups start open comes from its `htmlOpenSections`. Lists show ten
/// rows and keep the rest behind "Show all". The layout is built in `HtmlReport+Layout`.
///
/// Full device lists are not in the HTML report at all: a report is forwarded, and the
/// workbook is where a Mac-by-Mac inventory lives.
///
/// Design adapted from @DevliegereM's JamfDash.
struct HtmlReport: Sendable {
    let config: ReportConfig
    let dataDir: URL
    /// The workspace this report is for, from the caller. It holds the config.yaml and the
    /// shared-config pin. Not read from config.yaml, which a peer can edit.
    var workspace: WorkspaceID? = nil
    /// GUI-generate-only AI executive narrative (F3). nil (the default) omits
    /// the `.aiNarrative` section entirely — headless callers never set it.
    var aiNarrative: String? = nil
    /// Where a `[warn]` line goes, beside the run's other log lines.
    var onLine: (@Sendable (CLIBridge.LogLine) -> Void)? = nil
    /// The installed jamf-cli's version, for the header. Nil leaves it out; the version the
    /// newest daily summary recorded stands in.
    var jamfCLIVersion: String? = nil
    /// The template's display name, for the header.
    var templateName: String? = nil
    /// Sections whose detail group starts open. A group is open when it holds any of them.
    var openSections: Set<SectionID> = []
    /// Renders every `<details>` open and leaves out the expand and collapse buttons, for
    /// the PDF export, whose renderer runs no script.
    var expandAll: Bool = false
    /// The PDF's file name when this page is rendered into one; its footer then says how to
    /// check that file (its manifest and the run log), not the temporary HTML it came from.
    var pdfFileName: String? = nil
    /// The run's one time, so days left agree with the workbook's and the summary's.
    var now: Date = Date()
    /// When the report began, the latest day its device ages can count to; nil takes `now`.
    /// A scheduled run's `now` is its start, before the collect.
    var run: Date?

    // MARK: - HTML local config

    /// `html.track_history` and `html.history_file`, which the decoder does not model.
    private struct HtmlConfig: Sendable {
        var trackHistory: Bool = false
        var historyFile: String = ""
    }

    /// Where the daily summaries are read from: the folder the run wrote them to
    /// (`charts.historical_csv_dir`) for a named workspace, else `snapshots/summaries` beside
    /// the data folder. Nil, with one `[warn]`, when the path rules refuse it (a link,
    /// a folder outside the workspace), as the engine refuses it when it writes them.
    var summariesDir: URL? { summariesFolder?.dir }

    /// The answer `summariesFolder` first gave this report, shared by every copy of it. The two
    /// history readers take their folder from it, so a config.yaml edited between them cannot
    /// point one at another folder, and a refusal is logged once.
    let summariesResolution = SummariesResolution()

    final class SummariesResolution: @unchecked Sendable {
        private enum Held {
            case unresolved
            case refused
            case folder(dir: URL, root: URL)
        }

        private let lock = NSLock()
        private var held = Held.unresolved

        func folder(_ resolve: () -> (dir: URL, root: URL)?) -> (dir: URL, root: URL)? {
            lock.withLock {
                switch held {
                case .folder(let dir, let root): return (dir, root)
                case .refused: return nil
                case .unresolved:
                    let found = resolve()
                    held = found.map { Held.folder(dir: $0.dir, root: $0.root) } ?? .refused
                    return found
                }
            }
        }
    }

    /// `summariesDir` and the folder a file read opens from: the workspace root for a folder inside
    /// it, so a link swapped in at any level under it after the check is refused instead of
    /// followed (`BoundedFile` follows the links of the root it opens, never of what is below).
    var summariesFolder: (dir: URL, root: URL)? {
        summariesResolution.folder { resolveSummariesFolder() }
    }

    private func resolveSummariesFolder() -> (dir: URL, root: URL)? {
        let onLine = onLine ?? CLIBridge.noOpOnLine
        guard let workspace else {
            return WorkspacePaths.confinedFolderOrWarn(
                ["snapshots", "summaries"], under: dataDir.deletingLastPathComponent(),
                onLine: onLine
            ).map { ($0, $0.deletingLastPathComponent().deletingLastPathComponent()) }
        }
        do {
            let dir = try WorkspacePaths.summariesDir(for: workspace.name)
            return (dir, WorkspacePaths.readRoot(
                for: dir, workspace: WorkspacePaths.workspaceURL(for: workspace)))
        } catch {
            // Fixed wording: the raw error carries config.yaml text a peer can write.
            let why = WorkspacePaths.refusal(
                of: error, workspace: WorkspacePaths.workspaceURL(for: workspace))
            let msg = "[warn] the daily summaries folder is not used: \(why)."
            AppLogger.report.warning("\(msg, privacy: .private)")
            onLine(.init(timestamp: Date(), level: .warn, text: msg))
            return nil
        }
    }

    /// The workspace's folder, which holds its config.yaml and its shared-config pin.
    /// `jamf_cli.data_dir` can name any folder, so the parent of `dataDir` is the workspace only
    /// as a fallback: when the caller named no workspace or it has no config.yaml.
    private var workspaceURL: URL {
        if let workspace = workspace.map({ WorkspacePaths.workspaceURL(for: $0) }),
           FileManager.default.fileExists(
               atPath: workspace.appendingPathComponent("config.yaml").path) {
            return workspace
        }
        return dataDir.deletingLastPathComponent()
    }

    /// Read from the workspace's config.yaml through the engine's loader, so a value reads as
    /// the decoder would read it. `html.history_file` reads as blank (the default beside the
    /// report) while the shared config.yaml's value is not confirmed on this Mac.
    private func htmlConfig() -> HtmlConfig {
        let workspace = workspaceURL
        let configURL = workspace.appendingPathComponent("config.yaml")
        guard let text = try? ConfigLoader.readText(at: configURL),
              let root = try? ConfigLoader.rawMapping(fromYAML: text)
        else { return HtmlConfig() }
        let typed = ConfigLoader.rawValue(at: ["html", "history_file"], in: root) as? String ?? ""
        var safe = SharedConfigPin.safePathValue(
            workspace: workspace, section: "html", key: "history_file") as? String
        // The file was read above and judged below; the value read is held to the pin as well.
        if safe == nil, let name = self.workspace, !SharedConfigPin.pathInHandMatchesPin(
            .htmlHistoryFile, typed: typed, profile: name.name) { safe = "" }
        return HtmlConfig(
            trackHistory: ConfigLoader.rawValue(at: ["html", "track_history"], in: root)
                as? Bool ?? false,
            historyFile: safe ?? typed
        )
    }

    // MARK: - Public API

    /// Generate the HTML report and write it atomically to `outputURL`.
    ///
    /// - Parameters:
    ///   - outputURL: Destination file URL.
    ///   - profileName: The workspace's name for the header. Empty leaves it out.
    ///   - sections: The sections to render, as the active `ReportTemplate.htmlSections`
    ///     lists them. `nil` renders every section (`FullInstanceTemplate`).
    /// - Returns: The embedded SHA-256 source fingerprint, and the sources the report says it
    ///   could not read.
    ///
    /// The digest is the hash of the placeholder-version bytes (before the real hash is
    /// substituted in). Verifiers reproduce it by replacing the embedded hash with 64 zeros
    /// and re-hashing the file.
    @discardableResult
    func generate(
        outputURL: URL,
        profileName: String = "",
        sections: [SectionID]? = nil
    ) async throws -> Written {
        // The report's own `charts.palette`, not the screen's active workspace.
        let (html, unreadSources) = ChartPalette.$reportColourSet.withValue(config.chartColourSet) {
            buildTemplatedHTML(
                outputURL: outputURL,
                profileName: profileName,
                sections: sections ?? FullInstanceTemplate().htmlSections
            )
        }
        // T-13 integrity envelope: the rendered HTML carries
        // HTMLReportSHA256Placeholder in two sites (meta tag + footer).
        // Compute SHA-256 over the placeholder-version bytes, then substitute
        // the real digest for the placeholder so the embedded fingerprint
        // covers the final document. Verifiers reproduce the digest by
        // replacing the embedded hash with 64 zeros and re-hashing.
        let placeholderBytes = Data(html.utf8)
        let digestHex = SHA256.hash(data: placeholderBytes)
            .compactMap { String(format: "%02x", $0) }.joined()
        let finalHTML = html.replacingOccurrences(
            of: HTMLReportSHA256Placeholder, with: digestHex
        )
        try ReportWriteFailure.naming(outputURL) {
            try FileManager.default.createDirectory(
                at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try finalHTML.write(to: outputURL, atomically: true, encoding: .utf8)
        }
        return Written(digest: digestHex, unreadSources: unreadSources)
    }

    /// What `generate` wrote: the fingerprint embedded in the file, and the sources the report
    /// prints a "not read" sentence for (an audit that is there and cannot be read, which no
    /// section can show as zero findings). A run that wrote the report ends partial on them.
    struct Written {
        let digest: String
        let unreadSources: [UnreadSource]
    }

    // MARK: - Section builders

    func buildSummaryTiles(
        total: Int,
        fileVaultPct: Double?,
        sipPct: Double?,
        firewallPct: Double?,
        gatekeeperPct: Double?,
        fleet: SecurityFleetCounts?,
        noneKept: Bool = false,
        totalSource: String? = nil
    ) -> String {
        let tiles: [(String, String, Double?, SecurityControl?)] = [
            ("Computers", total > 0 || noneKept ? "\(total)" : "\u{2014}", nil, nil),
            ("FileVault", config.percentFormat.text(fileVaultPct), fileVaultPct, .fileVault),
            ("SIP", config.percentFormat.text(sipPct), sipPct, .sip),
            ("Firewall", config.percentFormat.text(firewallPct), firewallPct, .firewall),
            ("Gatekeeper", config.percentFormat.text(gatekeeperPct), gatekeeperPct, .gatekeeper),
        ]
        let tileHTML = tiles.map { label, value, pct, control -> String in
            let ignored = control.map { config.resolvedSecurityPolicy.level(for: $0) == .ignore }
                ?? false
            let statusClass = ignored || pct == nil ? ""
                : control.map { securityTileClass($0, pct: pct ?? 0, fleet: fleet) } ?? ""
            let label = ignored ? label + " (not counted)" : label
            let hardwareMacs = control == .fileVault ? fleet?.fileVaultOffHardwareEncrypted ?? 0 : 0
            let counts = control.flatMap { fleet?.controls[$0] }
            let unreported = ignored ? 0 : counts?.notReported ?? 0
            // The tile's share is the summary's, so the note names its base; the colour reads
            // the Macs that reported (`not reported: N`). The base comes from the reader the
            // figure comes from, so a tile with no figure (no Mac reported) names none.
            let baseLine = control.flatMap { fleet?.onCount($0, reported: nil) }
                .map { "on for \($0) of \(total) Macs" }
            let notes = [
                control == nil ? totalSource.map { "from the \($0)" } : nil,
                hardwareMacs > 0
                    ? "\(hardwareMacs) more hardware-encrypted, FileVault off" : nil,
                unreported > 0 ? baseLine : nil,
                unreported > 0 ? "not reported: \(unreported)" : nil,
            ].compactMap { $0 }
            let note = notes.map {
                "\n  <div class=\"tile-label\">" + HtmlSectionFormatters.escapeHTML($0) + "</div>"
            }.joined()
            // Its own element, so a reader of a tile's notes never mistakes it for one.
            let status = Self.tileStatusWord(statusClass).map {
                "\n  <div class=\"tile-status\">\($0)</div>"
            } ?? ""
            return """
            <div class="tile \(statusClass)">
              <div class="tile-value">\(HtmlSectionFormatters.escapeHTML(value))</div>
              <div class="tile-label">\(HtmlSectionFormatters.escapeHTML(label))</div>\(status)\(note)
            </div>
            """
        }.joined(separator: "\n")
        return """
        <section class="tiles-row">\n\(tileHTML)\n</section>
        """
    }

    /// The tiles are the security snapshot's; one older than the cache limit says so.
    private func securityAgeNote(_ inputs: Inputs) -> String {
        guard let date = inputs.staleSources.first(where: { $0.kind == "security" })?.date
        else { return "" }
        let when = HtmlSectionFormatters.escapeHTML(Self.mediumDateTime(date))
        let limit = Self.ageLimitText(hours: ReportConfig.cacheAgeHours(config))
        return "\n<p class=\"block-note\">The security report is from \(when), more than "
            + "\(limit) before this report. The figures below are as of that date.</p>"
    }

    /// A cache-age limit in the largest whole unit: 168 reads "7 days", 36 reads "36 hours".
    static func ageLimitText(hours: Int) -> String {
        hours % 24 == 0
            ? HtmlSectionFormatters.plural(hours / 24, "day")
            : HtmlSectionFormatters.plural(hours, "hour")
    }

    /// The words for a tile's border colour, so the status is not carried by colour alone.
    private static func tileStatusWord(_ statusClass: String) -> String? {
        switch statusClass {
        case "ok": return "On track"
        case "warn": return "Check"
        case "bad": return "Needs action"
        default: return nil
        }
    }

    /// A security tile's colour under the workspace's policy: the share of Macs not failing
    /// the control (the tile's own share without fleet counts), amber instead of green while
    /// some Macs only warn, none when no Mac is left to grade. Never green while most Macs
    /// have not reported the control: a share of the few that did is not "on track".
    private func securityTileClass(
        _ control: SecurityControl, pct: Double, fleet: SecurityFleetCounts?
    ) -> String {
        guard let fleet, fleet.controls[control] != nil, fleet.totalDevices > 0 else {
            return colorClass(pct)
        }
        guard let share = fleet.nonFailingPct(control) else { return "" }
        let statusClass = colorClass(share)
        guard statusClass == "ok" else { return statusClass }
        if (fleet.controls[control]?.warning ?? 0) > 0 { return "warn" }
        return fleet.mostlyUnreported(control) ? "" : statusClass
    }

    /// Why a section has no data: the refusal when the newest snapshot of any of `kinds` was
    /// refused (a folder, a link, a read error, a size over the limit), else `absent`. An unread
    /// file is not an absent one, and the same sentence reaches the run log and the appendix.
    static func omission(_ absent: String, refused kinds: [String]) -> String {
        BoundedFile.refusalSentence(forAnyOf: kinds) ?? absent
    }

    /// The Security and compliance group's controls: the four control tiles under the
    /// workspace's `security_policy`, then the sentence that names the gaps. Omitted without
    /// a security report.
    func buildSecurityControls(_ inputs: Inputs) -> HtmlBlock {
        guard !inputs.security.isEmpty || inputs.totalDevices > 0 else {
            return .omitted(Self.omission("no security report snapshot", refused: ["security"]))
        }
        let secSummary = inputs.security.first { $0["section"] as? String == "summary" }
        let secData = secSummary?["data"] as? [String: Any] ?? [:]
        let total = inputs.totalDevices
        // Through the fleet counts, so a control no Mac reported shows no share.
        func share(_ control: SecurityControl, _ key: String) -> Double? {
            let reported = asInt(secData[key])
            return (inputs.fleet.map { $0.onCount(control, reported: reported) } ?? reported)
                .map { computePct($0, total: total) }
        }
        let tiles = buildSummaryTiles(
            total: total,
            fileVaultPct: share(.fileVault, "filevault_encrypted"),
            sipPct: share(.sip, "sip_enabled"),
            firewallPct: share(.firewall, "firewall_enabled"),
            gatekeeperPct: share(.gatekeeper, "gatekeeper_enabled"),
            fleet: inputs.fleet,
            noneKept: inputs.scopeRun?.keptMacs == 0,
            totalSource: inputs.macCountsDiffer ? inputs.totalDevicesSource : nil)
        let age = securityAgeNote(inputs)
        // The overview can supply the total alone: with the security report refused the tiles hold
        // no shares, and the block says why.
        let refused = inputs.security.isEmpty
            ? BoundedFile.refusalSentence(forAnyOf: ["security"]).map {
                "\n<p class=\"block-note\">" + HtmlSectionFormatters.escapeHTML($0) + "</p>"
            } ?? "" : ""
        // Without fleet counts the sentence could only say it has none to word.
        let note = inputs.fleet.map { $0.totalDevices > 0 } == true
            ? "\n<p class=\"block-note\">"
                + HtmlSectionFormatters.escapeHTML(Self.securityGapSentence(inputs.fleet))
                + "</p>"
            : ""
        return .shown(HtmlSectionFormatters.block(
            id: "security-controls", title: "Security controls",
            body: age + refused + tiles + note + buildP0GapTable(inputs.p0Gaps, p0: inputs.p0)))
    }

    /// The compliance hero and the devices with the most failures. Omitted when the
    /// device-compliance rows carry no failure count (jamf-cli's do not), which neither can
    /// be drawn without.
    func buildComplianceBands(
        deviceCompliance: [[String: Any]], computers: [[String: Any]], judging: JudgingDate
    ) -> HtmlBlock {
        let hero = buildComplianceTile(deviceCompliance: deviceCompliance)
        let top = buildTopNonCompliantTable(
            deviceCompliance: deviceCompliance, computersInventory: computers, judging: judging)
        let html = [hero, top].filter { !$0.isEmpty }.joined(separator: "\n")
        guard !html.isEmpty else {
            return .omitted(Self.omission(
                "the device-compliance rows carry no failure count, so no Mac can be called "
                    + "compliant or not", refused: CoreDashboard.complianceKinds))
        }
        return .shown("<div id=\"compliance-posture\">\n\(html)\n</div>")
    }

    // MARK: - Task 1: Compliance posture hero tile

    /// Renders a prominent compliance score tile from the device-compliance snapshot.
    /// Omitted gracefully when the snapshot is empty, and when its rows carry no failure
    /// count: jamf-cli's device-compliance rows (name, serial, managed, stale, days since
    /// contact) do not, and a missing count read as zero failures claimed 100%.
    func buildComplianceTile(deviceCompliance: [[String: Any]]) -> String {
        // A row with no count was not judged: it is neither passing nor failing.
        let counts = deviceCompliance.compactMap {
            asInt($0["failure_count"]) ?? asInt($0["failures_count"])
        }
        guard !counts.isEmpty else { return "" }
        let total = counts.count
        let passing = counts.filter { $0 == 0 }.count
        let failing = total - passing
        let pct = total > 0 ? Double(passing) / Double(total) * 100 : 0
        let colorCls = pct >= 95 ? "compliance-hero-green"
                       : pct >= 80 ? "compliance-hero-amber"
                       : "compliance-hero-red"
        let pctStr = PercentFormat.whole.text(pct)
        let label = "\(pctStr) Computer Compliance &middot; \(failing) of \(total) "
            + "computer\(total == 1 ? "" : "s") have failures"
        return """
        <div class="compliance-hero \(colorCls)">
          <div class="compliance-hero-value">\(pctStr)</div>
          <div class="compliance-hero-label">\(label)</div>
        </div>
        """
    }

    // MARK: - Task 2: Top non-compliant devices table

    private struct NonCompliantDevice {
        let name: String
        let serial: String
        let daysSinceCheckin: Int?
        let failureCount: Int
        let topFailure: String
    }

    /// Renders the top-10 non-compliant devices table sorted by failure count desc,
    /// then oldest check-in first.
    func buildTopNonCompliantTable(
        deviceCompliance: [[String: Any]],
        computersInventory: [[String: Any]],
        judging: JudgingDate
    ) -> String {
        // Build a name → inventory lookup for enriching check-in dates and serials
        var inventoryByName: [String: [String: Any]] = [:]
        for inv in computersInventory {
            let name = inventoryName(inv)
            if !name.isEmpty { inventoryByName[name] = inv }
        }

        let failing = deviceCompliance.filter { item -> Bool in
            let failCount = asInt(item["failure_count"]) ?? asInt(item["failures_count"]) ?? 0
            return failCount > 0
        }

        guard !failing.isEmpty else { return "" }

        let devices: [NonCompliantDevice] = failing.map { item -> NonCompliantDevice in
            let name = item["name"] as? String ?? item["device_name"] as? String ?? ""
            let failureCount = asInt(item["failure_count"]) ?? asInt(item["failures_count"]) ?? 0

            // Serial: prefer compliance snapshot, fall back to inventory lookup (handles nested shape)
            let serial: String
            if let s = item["serial_number"] as? String, !s.isEmpty {
                serial = s
            } else if let s = item["serial"] as? String, !s.isEmpty {
                serial = s
            } else if let inv = inventoryByName[name] {
                serial = inventorySerial(inv)
            } else {
                serial = ""
            }

            // Days since last check-in
            let rawCheckin: String
            if let s = item["last_check_in"] as? String, !s.isEmpty {
                rawCheckin = s
            } else if let s = item["last_contact"] as? String, !s.isEmpty {
                rawCheckin = s
            } else if let inv = inventoryByName[name] {
                rawCheckin = inventoryLastContact(inv)
            } else {
                rawCheckin = ""
            }
            let daysSinceCheckin = DateParser().parse(rawCheckin).map {
                max(judging.wholeDays(since: $0), 0)
            }

            // Top failure: first entry in failures list
            let topFailure: String
            if let failures = item["failures"] as? [String], let first = failures.first {
                topFailure = first
            } else if let failures = item["failure_list"] as? String {
                topFailure = failures.components(separatedBy: ",").first?.trimmingCharacters(in: .whitespaces) ?? ""
            } else {
                topFailure = item["top_failure"] as? String ?? ""
            }

            return NonCompliantDevice(
                name: name,
                serial: serial,
                daysSinceCheckin: daysSinceCheckin,
                failureCount: failureCount,
                topFailure: topFailure
            )
        }
        .sorted { lhs, rhs -> Bool in
            if lhs.failureCount != rhs.failureCount { return lhs.failureCount > rhs.failureCount }
            return (lhs.daysSinceCheckin ?? -1) > (rhs.daysSinceCheckin ?? -1)
        }

        let rows = devices.map { d -> [String] in
            let daysLabel = d.daysSinceCheckin.map { "\($0)" } ?? "—"
            return [d.name, d.serial, daysLabel, "\(d.failureCount)", d.topFailure]
        }

        return HtmlSectionFormatters.block(
            id: "top-noncompliant",
            title: "Top non-compliant computers (\(devices.count))",
            body: HtmlSectionFormatters.renderCappedTable(
                headers: ["Computer", "Serial", "Days Since Check-in", "Failure Count",
                          "Top Failure"],
                rows: rows, maxRows: HtmlSectionFormatters.maxNonCompliantRows,
                expanded: expandAll))
    }

    /// Whole days from the date in `raw` to today (0 for a future date); nil when it does not read.
    func daysAgo(from raw: String) -> Int? {
        guard let date = DateParser().parse(raw) else { return nil }
        return Calendar.current.dateComponents([.day], from: date, to: now).day.map { max($0, 0) }
    }

    // MARK: - Charts

    /// OS version distribution as bars, most Macs first. "26.7" and "26.7.0" are one
    /// release (`OSVersionName`).
    func buildOSChart(osVersions: [[String: Any]]) -> HtmlBlock {
        guard !osVersions.isEmpty else {
            return .omitted(Self.omission(
                "the security report has no OS version counts", refused: ["security"]))
        }
        // A row with no count is left out: a bar of 0 would claim no Mac runs it.
        let osRows = OSVersionName.merged(osVersions.compactMap { row in
            asCountToAdd(row["count"]).map {
                .init(version: row["os_version"] as? String ?? "", count: $0, pct: 0)
            }
        })
        let rows = osRows.enumerated()
            .sorted { ($0.element.count, $1.offset) > ($1.element.count, $0.offset) }
            .map { (label: $0.element.version, count: $0.element.count) }
        return .shown(HtmlSectionFormatters.block(
            id: "os-chart", title: "OS version distribution",
            body: HtmlSectionFormatters.renderBars(rows, expanded: expandAll, colored: .version)))
    }

    /// Compliance of the first ten patch titles as bars on a 0–100% track.
    func buildPatchChart(patchStatus: [[String: Any]]) -> HtmlBlock {
        guard !patchStatus.isEmpty else {
            return .omitted(Self.omission("no patch-status snapshot", refused: ["patch-status"]))
        }
        // A title with no measured share ("N/A", no devices) has no bar, not a 0% one.
        let rows = patchStatus.compactMap { item -> (label: String, pct: Double)? in
            patchTitlePct(item).map { (item["title"] as? String ?? "", $0) }
        }.prefix(10).map { $0 }
        guard !rows.isEmpty else { return .omitted("no patch title has a measured share") }
        return .shown(HtmlSectionFormatters.block(
            id: "patch-chart", title: "Patch compliance (first 10 titles)",
            body: HtmlSectionFormatters.renderPercentBars(
                rows, colored: .title, percent: config.percentFormat)))
    }

    // MARK: - Policies, profiles and apps

    /// Policy findings, errors first, with the policy counts as one line. Omitted when the
    /// snapshot has no findings: a healthy policy set is counted in the group's summary line,
    /// not listed.
    func buildPolicyHealthSection(_ policyStatus: [[String: Any]]) -> HtmlBlock {
        guard let first = policyStatus.first else {
            return .omitted(Self.omission("no policy-status snapshot", refused: ["policy-status"]))
        }
        let summary = first["summary"] as? [String: Any] ?? [:]
        let findings = first["config_findings"] as? [[String: Any]] ?? []
        let total = asInt(summary["total_policies"])
        let enabled = asInt(summary["enabled"])
        let disabled = asInt(summary["disabled"])
        let totalText = total.map { $0 == 1 ? "1 policy" : "\($0) policies" }
        // A figure the snapshot lacks is left out of the sentence, never printed as 0.
        let enabledText = enabled.map { "\($0) enabled" }
        guard !findings.isEmpty else {
            let figures = [totalText, enabledText].compactMap { $0 }.joined(separator: ", ")
            return .omitted(figures.isEmpty ? "no policy findings" : "no policy findings; \(figures)")
        }
        func rank(_ finding: [String: Any]) -> Int {
            switch (finding["severity"] as? String ?? "").lowercased() {
            case "error": return 0
            case "warning", "warn": return 1
            default: return 2
            }
        }
        let ordered = findings.enumerated()
            .sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }
            .map(\.element)
        let rows = ordered.map { f in
            [f["severity"] as? String ?? "", f["policy"] as? String ?? "",
             f["check"] as? String ?? "", f["detail"] as? String ?? ""]
        }
        let classes: [String?] = ordered.map {
            switch rank($0) {
            case 0: return "row-error"
            case 1: return "row-warn"
            default: return nil
            }
        }
        let counts = [enabledText, disabled.map { "\($0) disabled" }]
            .compactMap { $0 }.joined(separator: ", ")
        let lead = [totalText, counts.isEmpty ? nil : counts].compactMap { $0 }
            .joined(separator: ": ")
        let findingsText = "\(findings.count) finding\(findings.count == 1 ? "" : "s")"
            + (asInt(summary["warnings"]).map { ", \($0) of them warnings" } ?? "")
        let note = (lead.isEmpty ? "" : lead + ". ") + findingsText + "."
        let body = "<p class=\"block-note\">\(HtmlSectionFormatters.escapeHTML(note))</p>"
            + HtmlSectionFormatters.renderCappedTable(
                headers: ["Severity", "Policy", "Check", "Detail"], rows: rows,
                rowClasses: classes, expanded: expandAll)
        return .shown(HtmlSectionFormatters.block(
            id: "policy-health", title: "Policy findings (\(findings.count))", body: body))
    }

    /// Configuration profiles that errored in the report window, from `profile-status`.
    /// `profileCount` is every profile the workspace has, so the line says how many of them
    /// are healthy without listing them.
    func buildProfileStatusSection(
        _ report: FailureReport?, profileCount: Int
    ) -> HtmlBlock {
        failureBlock(report, id: "profile-status", noun: "configuration profile",
                     kind: "profile-status", total: profileCount)
    }

    /// Apps that failed to install in the report window, from `app-status`.
    func buildAppStatusSection(_ report: FailureReport?) -> HtmlBlock {
        failureBlock(report, id: "app-status", noun: "app", kind: "app-status", total: 0)
    }

    /// The shared body of the profile and app failure lists: the items that errored, most
    /// errors first. Omitted when none did.
    private func failureBlock(
        _ report: FailureReport?, id: String, noun: String, kind: String, total: Int
    ) -> HtmlBlock {
        guard let report else {
            return .omitted(Self.omission("no \(kind) snapshot", refused: [kind]))
        }
        let window = report.days.map { "the last \(HtmlSectionFormatters.plural($0, "day"))" } ?? "the report window"
        guard !report.failures.isEmpty else {
            return .omitted("no \(noun) reported install errors in \(window)")
        }
        let ordered = report.failures.sorted {
            (asInt($0["errors"]) ?? 0) > (asInt($1["errors"]) ?? 0)
        }
        let rows = ordered.map { item in
            [FailureRowName.display(
                name: item["name"] as? String,
                id: item["id"] as? String ?? asInt(item["id"]).map(String.init),
                noun: noun == "app" ? "app" : "profile"),
             item["device_type"] as? String ?? "",
             asInt(item["errors"]).map(String.init) ?? "\u{2014}",
             asInt(item["devices"]).map(String.init) ?? "\u{2014}",
             item["top_error"] as? String ?? item["last_error"] as? String ?? ""]
        }
        let count = ordered.count
        let healthy = total > count ? " (\(total - count) of \(total) had none)" : ""
        let note = "\(count) \(noun)\(count == 1 ? "" : "s") reported install errors in "
            + "\(window)\(healthy): "
            + Self.failureTotalsText(report)
        let body = "<p class=\"block-note\">\(HtmlSectionFormatters.escapeHTML(note))</p>"
            + HtmlSectionFormatters.renderCappedTable(
                headers: ["Name", "Device type", "Errors", "Devices", "Top error"],
                rows: rows, expanded: expandAll)
        let title = noun == "app" ? "Apps failing to install (\(count))"
            : "Configuration profiles failing (\(count))"
        return .shown(HtmlSectionFormatters.block(id: id, title: title, body: body))
    }

    // MARK: - Catalog overview

    /// Object counts for the catalog, as cards. Omitted when no catalog snapshot exists.
    func buildCatalogSection(counts: [(label: String, count: Int)]) -> HtmlBlock {
        guard !counts.isEmpty else {
            return .omitted(Self.omission(
                "no catalog snapshots", refused: Self.catalogKinds.flatMap(\.kinds)))
        }
        let cards = counts.map {
            HtmlSectionFormatters.SectionCard(name: $0.label, value: "\($0.count)")
        }
        return .shown(HtmlSectionFormatters.block(
            id: "catalog-overview", title: "Catalog overview",
            body: HtmlSectionFormatters.renderCardGrid(cards: cards)))
    }

    // MARK: - History tracking + inline SVG trend

    /// Append a metric snapshot to the history file (when `html.track_history: true`)
    /// and render an inline SVG trend chart from recent history entries.
    func buildHistorySection(security: [[String: Any]], outputURL: URL) -> String {
        let cfg = htmlConfig()
        guard cfg.trackHistory else { return "" }

        let histPath = resolvedHistoryPath(cfg.historyFile, outputURL: outputURL)
        appendHistoryEntry(security: security, path: histPath)

        let history = loadHistory(path: histPath)
        guard history.count >= 2 else {
            let count = history.count == 1 ? "1 snapshot" : "\(history.count) snapshots"
            return HtmlSectionFormatters.block(
                id: "os-adoption-trend", title: "Mac count history",
                body: "<p class=\"empty-note\">Not enough history yet (\(count)). "
                    + "Run again after collecting more data.</p>")
        }
        return HtmlSectionFormatters.block(
            id: "os-adoption-trend", title: "Mac count history",
            body: renderHistorySVG(history: history))
    }

    // MARK: History helpers

    /// `html.history_file`, which the report writes to, under the rules for every path
    /// config.yaml names (`WorkspacePaths.resolve`): relative to the workspace and inside it,
    /// an absolute path outside it only with `output.allow_absolute_paths`, never a system or
    /// credentials folder, and, as for every file the report writes, never `/Users/Shared`,
    /// `~/Public` or `/tmp`. It must also end in `.json`, so it cannot name config.yaml or a
    /// shell profile. Blank or refused, it is `html_history.json` beside the report; a
    /// refused path is one `[warn]` line.
    func resolvedHistoryPath(_ configured: String, outputURL: URL) -> URL {
        let fallback = outputURL.deletingLastPathComponent()
            .appendingPathComponent("html_history.json")
        let trimmed = configured.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return fallback }
        let workspace = workspaceURL.resolvingSymlinksInPath().standardizedFileURL
        let refusal: String
        do {
            let resolved = try WorkspacePaths.resolve(
                rawValue: trimmed, fallback: fallback.path, workspace: workspace,
                reportsFolder: true)
            if resolved.pathExtension.lowercased() == "json" {
                return URL(fileURLWithPath: resolved.path, isDirectory: false)
            }
            refusal = "the history file must end in .json"
        } catch {
            refusal = WorkspacePaths.refusal(of: error)
        }
        warn("[warn] html.history_file \"\(ConfigSchema.displayText(trimmed))\" is not "
            + "used: \(refusal). Writing the history to \(fallback.lastPathComponent) "
            + "beside the report instead.")
        return fallback
    }

    func warn(_ msg: String) {
        AppLogger.report.warning("\(msg, privacy: .private)")
        onLine?(.init(timestamp: Date(), level: .warn, text: msg))
    }

    struct HistoryEntry: Sendable {
        let timestamp: String
        let versions: [(version: String, count: Int)]
    }

    private func appendHistoryEntry(security: [[String: Any]], path: URL) {
        // Build the versions snapshot from the security report.
        var versions: [(String, Int)] = []
        var countUnread = false
        for item in security {
            guard item["section"] as? String == "os_version" else { continue }
            let ver = item["os_version"] as? String ?? ""
            guard OSVersionName.isMeasured(ver) else { continue }
            guard let count = asCountToAdd(item["count"]) else {
                countUnread = true
                continue
            }
            versions.append((ver, count))
        }

        let ts = ISO8601Time.string(now)
        let entry: [String: Any] = [
            "ts": ts,
            "versions": versions.map { ["v": $0.0, "c": $0.1] },
        ]

        // A file that is not our history array is not ours to replace: the path is whatever
        // config.yaml names, and it may be a file that already holds something else.
        var history: [[String: Any]] = []
        let name = ConfigSchema.displayText(path.lastPathComponent)
        do {
            let existing = try BoundedFile.read(path, limit: Self.maxHistoryBytes)
            guard let parsed = try? JSONSerialization.jsonObject(with: existing)
                    as? [[String: Any]],
                  parsed.allSatisfy({ $0["ts"] is String && $0["versions"] is [Any] })
            else {
                warn("[warn] html.history_file \"\(name)\" is not written: it exists and "
                    + "is not an HTML report history.")
                return
            }
            history = parsed
        } catch BoundedFile.Failure.unreadable(let code) where code == ENOENT {
            // No history yet: the first entry creates the file.
        } catch {
            let why = (error as? BoundedFile.Failure) == .tooLarge
                ? "it is over \(Self.maxHistoryBytes / 1_048_576) MB"
                : "it is not a regular file or could not be read"
            warn("[warn] html.history_file \"\(name)\" is not written: \(why). The file is "
                + "left as it is.")
            return
        }
        // A total without one of its counts would chart as Macs that left: a gap is honest.
        guard !countUnread else {
            warn("[warn] no history point written for \(ts.prefix(10)): a macOS version count "
                + "could not be read")
            return
        }
        // No version counts (no security report, or one that was refused) is no measurement: a
        // point of zero Macs would chart as a fleet that vanished for the day.
        guard !versions.isEmpty else { return }
        history.append(entry)
        // Trim to last 365 entries
        if history.count > 365 { history = Array(history.suffix(365)) }

        do {
            let data = try JSONSerialization.checkedData(
                withJSONObject: history, options: [.prettyPrinted])
            // Owner-only inside the workspace; a file outside it keeps its mode.
            try AtomicInstall.write(
                data, to: path,
                mode: WorkspacePaths.isInWorkspace(path, workspaceURL) ? 0o600 : nil)
        } catch {
            warn("[warn] html.history_file \"\(name)\" is not written: "
                + ConfigSchema.displayText(error.englishDescription))
        }
    }

    /// The largest history file read. A year of entries is a few hundred KB.
    static let maxHistoryBytes = 8 * 1_048_576

    private func loadHistory(path: URL) -> [HistoryEntry] {
        guard let data = try? BoundedFile.read(path, limit: Self.maxHistoryBytes),
              let raw = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return [] }

        var unread = 0
        let history = raw.compactMap { item -> HistoryEntry? in
            guard let ts = item["ts"] as? String,
                  let verList = item["versions"] as? [[String: Any]]
            else { return nil }
            let versions = verList.compactMap { v -> (String, Int)? in
                guard let ver = v["v"] as? String, let count = asCountToAdd(v["c"])
                else { return nil }
                return (ver, count)
            }
            guard versions.count == verList.count else {
                unread += 1
                return nil
            }
            // A point written before the guards in `appendHistoryEntry` holds no counts at all.
            guard !versions.isEmpty else { return nil }
            return HistoryEntry(timestamp: ts, versions: versions)
        }
        if unread > 0 {
            warn("[warn] the Mac count history leaves out \(unread) saved "
                + (unread == 1 ? "point" : "points") + ": a macOS version count could not be read")
        }
        return history
    }

    /// Render a small inline SVG line chart from history entries.
    /// Shows total device count over time. No external dependencies.
    func renderHistorySVG(history rawHistory: [HistoryEntry]) -> String {
        let history = HtmlSectionFormatters.newestPerDay(rawHistory) { String($0.timestamp.prefix(10)) }
        guard history.count >= 2 else { return "<p class=\"empty-note\">Not enough data.</p>" }

        let totals: [Int] = history.map { entry in
            entry.versions.reduce(0) { $0 + $1.count }
        }
        let labels: [String] = history.map { entry in
            String(entry.timestamp.prefix(10))
        }

        let svgWidth: Double = 600
        let svgHeight: Double = 160
        let leftPad: Double = 50
        let topPad: Double = 16
        let rightPad: Double = 16
        let bottomPad: Double = 30
        let plotW = svgWidth - leftPad - rightPad
        let plotH = svgHeight - topPad - bottomPad

        // A count axis starts at 0 and steps by whole numbers, so no tick repeats.
        let axis = HtmlSectionFormatters.countAxis(max: totals.max() ?? 1)
        let maxVal = Double(axis.top)
        let minVal = 0.0
        let yRange = maxVal

        func xPos(_ i: Int) -> Double {
            leftPad + (Double(i) / Double(totals.count - 1)) * plotW
        }
        func yPos(_ v: Int) -> Double {
            topPad + plotH - ((Double(v) - minVal) / yRange) * plotH
        }

        let pointPairs = totals.indices.map { i in (xPos(i), yPos(totals[i])) }
        let polylinePoints = pointPairs
            .map { x, y in "\(String(format: "%.1f", x)),\(String(format: "%.1f", y))" }
            .joined(separator: " ")

        // Y-axis grid lines (4 lines)
        var gridLines = ""
        for (idx, tick) in axis.ticks.reversed().enumerated() {
            let yCoord = topPad + plotH * Double(idx) / 4.0
            let label = "\(tick)"
            gridLines += """
            <line x1="\(String(format: "%.1f", leftPad))" y1="\(String(format: "%.1f", yCoord))" \
            x2="\(String(format: "%.1f", svgWidth - rightPad))" y2="\(String(format: "%.1f", yCoord))" \
            stroke="var(--border)" stroke-width="1"/>
            <text x="\(String(format: "%.1f", leftPad - 4))" y="\(String(format: "%.1f", yCoord + 4))" \
            text-anchor="end" style="font-size:9px;fill:var(--subtext)">\(HtmlSectionFormatters.escapeHTML(label))</text>
            """
        }

        // X-axis labels (show at most 6)
        var xLabels = ""
        for i in HtmlSectionFormatters.labelIndices(count: totals.count) {
            let xCoord = xPos(i)
            xLabels += """
            <text x="\(String(format: "%.1f", xCoord))" y="\(String(format: "%.1f", svgHeight - 4))" \
            text-anchor="middle" style="font-size:9px;fill:var(--subtext)">\(HtmlSectionFormatters.escapeHTML(labels[i]))</text>
            """
        }

        // Dots on each data point
        let dots = pointPairs.map { x, y in
            """
            <circle cx="\(String(format: "%.1f", x))" cy="\(String(format: "%.1f", y))" \
            r="3" fill="var(--accent)"/>
            """
        }.joined()

        // The values by date, for a reader of the page who cannot see the line.
        let values = HtmlSectionFormatters.disclosure(
            label: "Values by date (\(totals.count))",
            body: HtmlSectionFormatters.renderTable(
                headers: ["Date", "Macs"],
                rows: zip(labels, totals).map { [$0, String($1)] }),
            expanded: false)
        let summary = "Mac count history from \(labels[0]) to \(labels[labels.count - 1]); "
            + "the values by date follow the chart."
        return """
        <svg viewBox="0 0 \(Int(svgWidth)) \(Int(svgHeight))" class="history-svg" \
        role="img" aria-label="\(HtmlSectionFormatters.escapeHTML(summary))">
          \(gridLines)
          <polyline fill="none" stroke="var(--accent)" stroke-width="2" \
          stroke-linejoin="round" points="\(polylinePoints)"/>
          \(dots)
          \(xLabels)
        </svg>
        \(values)
        """
    }

    // MARK: - Data helpers

    /// Load the newest JSON file for any of the given kind names from `dataDir`.
    /// Returns an empty array if no file is found or it cannot be parsed. A file that is cut off
    /// or is not a list is recorded as a refused one is (`null` is the empty answer of a list some
    /// kinds print that way), so the section that leaves it out says it was not read.
    func loadJSONList(kinds: [String]) -> [[String: Any]] {
        for kind in kinds {
            guard let data = loadJSONData(kind: kind) else { continue }
            let object = try? JSONSerialization.jsonObject(
                with: data.unwrappingResults, options: .fragmentsAllowed)
            if let result = object as? [[String: Any]] {
                AttentionLog.noteReadable([kind])
                if !result.isEmpty { return result }
            } else if object is NSNull {
                AttentionLog.noteReadable([kind])
            } else {
                BoundedFile.noteOtherRefusal(kind: kind, reason: BoundedFile.notAListReason)
            }
        }
        return []
    }

    func loadJSONData(kind: String) -> Data? { loadJSONData(kinds: [kind]) }

    /// The newest file of `kinds` (whichever spelling), the one the workbook reads. A newest file
    /// that cannot be read is the answer: no older spelling's file stands in for it.
    func loadJSONData(kinds: [String]) -> Data? {
        CoreDashboard.newestSnapshot(names: kinds, dataDir: dataDir).flatMap {
            BoundedFile.readNewestSnapshotLogged($0, kind: kinds, inside: dataDir)
        }
    }

    /// The newest snapshot file for `kind` under `dataDir`; the shared picker decides which is
    /// newest, so an HTML report and the workbook generated from the same workspace never read
    /// different days.
    func newestSnapshotURL(kind: String) -> URL? {
        FileManager.newestSnapshotURL(kind: kind, in: dataDir)
    }

    /// The newest snapshot across `kinds` is there and is not a list of rows. The report reads the
    /// newest file only, so it says the snapshot was not read, not that it found nothing.
    func newestSnapshotIsNotAList(kinds: [String]) -> Bool {
        FileManager.newestSnapshotIsNotAList(kinds: kinds, in: dataDir)
    }

    /// The `security` snapshot's counts under the workspace's policy (the same fleet the
    /// workbook and summary.json grade by; nil without a decodable summary section) and the
    /// Macs behind its P0 gaps, from one decode.
    func securityCounts() -> (fleet: SecurityFleetCounts?, p0Gaps: P0Gaps) {
        guard let data = loadJSONData(kind: "security"),
              let items = try? JSONDecoder().decode(
                  [SecurityReportItem].self, from: data.nullAsEmptyList)
        else { return (nil, P0Gaps()) }
        AttentionLog.noteReadable(["security"])
        let policy = config.resolvedSecurityPolicy
        let hardware = HardwareEncryption.index(dataDir: dataDir, for: policy)
        return (
            SecurityFleetCounts.build(items: items, hardware: hardware, policy: policy),
            P0Gaps.build(items: items, hardware: hardware, policy: policy))
    }

    /// "N errors on M devices", with each figure the snapshot lacks left out.
    static func failureTotalsText(_ report: FailureReport) -> String {
        let errors = report.totalErrors.map { HtmlSectionFormatters.plural($0, "error") }
        let devices = report.uniqueDevices.map { HtmlSectionFormatters.plural($0, "device") }
        switch (errors, devices) {
        case let (e?, d?): return "\(e) on \(d)."
        case let (e?, nil): return "\(e)."
        case let (nil, d?): return "errors on \(d)."
        case (nil, nil): return "error counts not reported."
        }
    }

    func overviewDeviceCount(_ overview: [[String: Any]]) -> Int {
        for item in overview {
            if let resource = item["resource"] as? String,
               resource.lowercased().contains("computer"),
               resource.lowercased().contains("total") {
                return asInt(item["value"]) ?? 0
            }
        }
        return 0
    }

    func computePct(_ count: Int?, total: Int) -> Double {
        guard let count, total > 0 else { return 0 }
        return Double(count) / Double(total) * 100
    }

    private func colorClass(_ pct: Double) -> String {
        if pct >= 95 { return "ok" }
        if pct >= 80 { return "warn" }
        return "bad"
    }

    func formattedNow() -> String {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateStyle = .medium
        fmt.timeStyle = .short
        return fmt.string(from: Date())
    }

    // MARK: - Inventory field accessors

    /// Extract device name from a jamf-cli `computers list` record.
    ///
    /// Handles both the nested `{general: {name: …}}` shape produced by
    /// `jamf-cli pro computers list --output json` and the flat `{name: …}` shape
    /// that older snapshots or other sources may emit.
    func inventoryName(_ item: [String: Any]) -> String {
        if let general = item["general"] as? [String: Any],
           let name = general["name"] as? String, !name.isEmpty {
            return name
        }
        return item["name"] as? String ?? item["device_name"] as? String ?? ""
    }

    /// Extract serial number from a `computers list` record.
    func inventorySerial(_ item: [String: Any]) -> String {
        if let hardware = item["hardware"] as? [String: Any],
           let serial = hardware["serialNumber"] as? String, !serial.isEmpty {
            return serial
        }
        return item["serial_number"] as? String ?? item["serial"] as? String ?? ""
    }

    /// Extract last contact/check-in time string from a `computers list` record.
    /// v4 renamed `lastContactTime` to `lastCheckIn`; v4's `lastContact` is a different field.
    func inventoryLastContact(_ item: [String: Any]) -> String {
        if let general = item["general"] as? [String: Any] {
            if let ts = general["lastCheckIn"] as? String, !ts.isEmpty { return ts }
            if let ts = general["lastContactTime"] as? String, !ts.isEmpty { return ts }
            if let ts = general["reportDate"] as? String, !ts.isEmpty { return ts }
        }
        return item["last_check_in"] as? String ?? item["last_contact"] as? String ?? ""
    }

    /// Extract department name from a `computers list` record.
    func inventoryDepartment(_ item: [String: Any]) -> String {
        if let ual = item["userAndLocation"] as? [String: Any] {
            if let dept = ual["department"] as? String, !dept.isEmpty { return dept }
            if let dept = ual["departmentName"] as? String, !dept.isEmpty { return dept }
        }
        if let dept = item["department"] as? String, !dept.isEmpty { return dept }
        if let dept = item["departmentName"] as? String, !dept.isEmpty { return dept }
        return "—"
    }

    /// Extract building name from a `computers list` record.
    func inventoryBuilding(_ item: [String: Any]) -> String {
        if let ual = item["userAndLocation"] as? [String: Any] {
            if let bld = ual["building"] as? String, !bld.isEmpty { return bld }
            if let bld = ual["buildingName"] as? String, !bld.isEmpty { return bld }
        }
        if let bld = item["building"] as? String, !bld.isEmpty { return bld }
        if let bld = item["buildingName"] as? String, !bld.isEmpty { return bld }
        return "—"
    }

    /// Extract primary username from a `computers list` record.
    func inventoryUsername(_ item: [String: Any]) -> String {
        if let ual = item["userAndLocation"] as? [String: Any] {
            if let user = ual["username"] as? String, !user.isEmpty { return user }
            if let user = ual["email"] as? String, !user.isEmpty { return user }
        }
        if let user = item["username"] as? String, !user.isEmpty { return user }
        if let user = item["last_logged_in_user"] as? String, !user.isEmpty { return user }
        return "—"
    }

    /// The PO date from a `computers list` record: Jamf Pro's Purchasing section has no field
    /// named purchase date. Blank when the record has none.
    func inventoryPurchaseDate(_ item: [String: Any]) -> String {
        (item["purchasing"] as? [String: Any])?["poDate"] as? String ?? ""
    }

    /// Fill each record's department and building name from its `departmentId` and
    /// `buildingId`: `computers list` carries only the ids, the names live in the
    /// `departments` and `buildings` snapshots (`{id, name}`). A record that already names
    /// its department or building keeps it, and an id no snapshot lists stays unassigned.
    func resolvingLocationNames(
        _ inventory: [[String: Any]],
        buildings: [[String: Any]],
        departments: [[String: Any]]
    ) -> [[String: Any]] {
        let buildingNames = LocationNames.idToName(buildings)
        let departmentNames = LocationNames.idToName(departments)
        guard !buildingNames.isEmpty || !departmentNames.isEmpty else { return inventory }
        return inventory.map { item in
            guard var location = item["userAndLocation"] as? [String: Any] else { return item }
            let names = LocationNames.resolve(
                departmentID: location["departmentId"].map { "\($0)" },
                buildingID: location["buildingId"].map { "\($0)" },
                departments: departmentNames, buildings: buildingNames)
            func fill(_ key: String, with name: String?) {
                let named = (location[key] as? String) ?? (location[key + "Name"] as? String)
                guard (named ?? "").isEmpty, let name else { return }
                location[key] = name
            }
            fill("department", with: names.department)
            fill("building", with: names.building)
            var resolved = item
            resolved["userAndLocation"] = location
            return resolved
        }
    }
}
