import Foundation

/// Rows for a value typed into config.yaml that the app replaced, clamped or ignored. Each says
/// what was typed and what the app uses, so a hand-typed value is never replaced in silence.
/// Warnings, never failures: a typo must not turn a healthy scheduled run red.
/// Text from the file reaches a row only through `ConfigSchema.displayText`, and a URL
/// never does.
extension ConfigDoctorService {

    /// Reads the file for the one value the decoder drops (`alerts.rules[].lookback_days`).
    static func valueRows(
        profile: String, config: ReportConfig, workspaceRoot: URL? = nil
    ) -> [DoctorRow] {
        let url = try? ConfigService.configURL(for: profile, workspaceRoot: workspaceRoot)
        let raw = url.flatMap { try? ConfigLoader.readText(at: $0) }
            .flatMap { try? ConfigLoader.rawMapping(fromYAML: $0) } ?? [:]
        return valueRows(
            config, raw: raw, workspace: url?.deletingLastPathComponent(), profile: profile)
    }

    static func valueRows(
        _ config: ReportConfig, raw: [String: Any], workspace: URL? = nil, profile: String
    ) -> [DoctorRow] {
        var rows = notifyValueRows(config.notify)
        rows += timestampAuthorityRows(config.output, raw: raw)
        rows += filePrefixRows(config.output, raw: raw)
        rows += retentionValueRows(config.retention, workspace: workspace)
        rows += sharedWorkspaceValueRows(config.sharedWorkspace)
        rows += limitValueRows(config, raw: raw, profile: profile)
        rows += colourValueRows(config)
        rows += sheetValueRows(config, profile: profile)
        rows += exceptionValueRows(config)
        rows += thresholdValueRows(config)
        rows += wholeNumberRows(raw)
        rows += customEAValueRows(config)
        rows += textListRows(raw)
        rows += alertValueRows(config.alerts, raw: raw)
        rows += productValueRows(config, profile: profile)
        rows += displayValueRows(raw)
        rows += chartStyleValueRows(raw)
        rows += dataDirRows(profile: profile)
        rows += mistypedPathRows(profile: profile)
        return rows
    }

    /// One row per folder typed in config.yaml that did not read as typed.
    private static func mistypedPathRows(profile: String) -> [DoctorRow] {
        guard let url = ProfileService.workspaceURL(for: profile)?
            .appendingPathComponent("config.yaml"),
              let text = try? ConfigLoader.readText(at: url) else { return [] }
        return MistypedPath.defaults.keys.sorted { $0.joined() < $1.joined() }.compactMap {
            guard let path = MistypedPath.find($0, in: text) else { return nil }
            let key = $0.joined(separator: ".")
            return valueRow(
                key, L("\(key) is not used on this Mac: \(path.reason)."),
                L("Correct the line, then run the check again."))
        }
    }

    /// The screens send the reader here for why a `data_dir` is refused, so the check and its
    /// words are theirs.
    private static func dataDirRows(profile: String) -> [DoctorRow] {
        do {
            _ = try WorkspacePaths.dataDir(for: profile)
            return []
        } catch WorkspacePaths.PathError.invalidProfile {
            return []
        } catch WorkspacePaths.PathError.mistyped {
            return []  // `mistypedPathRows` has it
        } catch {
            let words = dataDirRefusalWords(error, profile: profile)
            return [valueRow("jamf_cli.data_dir", words.message, words.remedy)]
        }
    }

    /// The words for a refused `jamf_cli.data_dir`, shared with Data Sources, which a School or
    /// Protect-only workspace reads them on.
    static func dataDirRefusalWords(
        _ error: Error, profile: String
    ) -> (message: String, remedy: String) {
        let why = WorkspacePaths.RefusalReason(
            of: error, workspace: ProfileService.workspaceURL(for: profile))
        return (L("jamf_cli.data_dir is not used on this Mac: \(why.shownText)."), why.remedy)
    }

    /// `charts.story` and `charts.palette` that are not one of their values read as the
    /// default.
    static func chartStyleValueRows(_ raw: [String: Any]) -> [DoctorRow] {
        func typed(_ key: String) -> String? {
            guard let value = ConfigLoader.rawValue(at: ["charts", key], in: raw),
                  !(value is NSNull) else { return nil }
            return (value as? String).map(shown) ?? "\(value)"
        }
        var rows: [DoctorRow] = []
        if let value = typed("story"),
           (ConfigLoader.rawValue(at: ["charts", "story"], in: raw) as? String)
            .flatMap(ChartStory.init(typed:)) == nil {
            rows.append(valueRow(
                "charts.story",
                L("\(value) is not plain, guided or annotated, so charts are guided."),
                L("Set it to plain, guided or annotated, or choose it under Customize › Chart style.")))
        }
        if let value = typed("palette"),
           (ConfigLoader.rawValue(at: ["charts", "palette"], in: raw) as? String)
            .flatMap(ChartColourSet.init(typed:)) == nil {
            rows.append(valueRow(
                "charts.palette",
                L("\(value) is not standard or colour_blind_safe, so charts use the standard colours."),
                L("Set it to standard or colour_blind_safe, or choose it under Customize › Chart style.")))
        }
        return rows
    }

    /// The tab `EASheets` can write besides one per custom EA; the Jamf-cli tabs are `SheetID`.
    static let eaWarningsSheetNames = ["EA Warnings"]

    /// The tabs `SchoolDashboard.sheetPlan` can write, the only tabs of a Jamf School workbook
    /// (with the Protect tabs from 2.11).
    static let schoolSheetNames = SchoolDashboard.sheetNames

    // MARK: - Settings the app replaced or clamped

    private static func notifyValueRows(_ notify: NotifyConfig?) -> [DoctorRow] {
        guard let notify else { return [] }
        var rows = [
            choiceRow("notify.provider", typed: notify.provider, of: NotifyConfig.Provider.self,
                      uses: notify.resolvedProvider.rawValue),
            choiceRow("notify.detail", typed: notify.detail, of: NotifyConfig.Detail.self,
                      uses: notify.resolvedDetail.rawValue),
        ].compactMap { $0 }
        if notify.isEnabled, !notify.isUsable {
            let why = notify.resolvedURL.isEmpty ? L("is empty") : L("does not start with https://")
            rows.append(valueRow(
                "notify.url", L("notify.enabled is true but url \(why). The app sends no webhook."),
                L("Set url to an https:// address, or set enabled to false.")))
        }
        if notify.isUsable, let row = unknownWebhookHostRow(notify.resolvedURL) { rows.append(row) }
        return rows
    }

    /// A `timestamp_authority` the run does not use. The host only is shown, as for the webhook.
    private static func timestampAuthorityRows(
        _ output: OutputConfig?, raw: [String: Any]
    ) -> [DoctorRow] {
        // A number, boolean or list there decodes as unset; say so rather than stay silent.
        if let value = ConfigLoader.rawValue(at: ["output", "timestamp_authority"], in: raw),
           !(value is String), !(value is NSNull) {
            return [valueRow(
                "output.timestamp_authority",
                L("output.timestamp_authority is not text, so the app reads it as unset. Run manifests are written but not timestamped."),
                L("Set it to the https:// address of an RFC 3161 time-stamp authority in quotes, or remove it."), tag: ".type")]
        }
        guard let typed = output?.timestampAuthority?.trimmingCharacters(in: .whitespaces),
              !typed.isEmpty, output?.timestampAuthorityURL == nil else { return [] }
        let detail = URL(string: typed)?.host.map {
            L("output.timestamp_authority (host \(shown($0))) is not an https:// address. Run manifests are written but not timestamped.")
        } ?? L("output.timestamp_authority is not an https:// address. Run manifests are written but not timestamped.")
        return [valueRow(
            "output.timestamp_authority",
            detail,
            L("Set it to the https:// address of an RFC 3161 time-stamp authority, or remove it."))]
    }

    /// `output.file_prefix` that cannot start a file name reads as `jamf`; say what was typed.
    private static func filePrefixRows(_ output: OutputConfig?, raw: [String: Any]) -> [DoctorRow] {
        guard let value = ConfigLoader.rawValue(at: ["output", "file_prefix"], in: raw),
              !(value is NSNull) else { return [] }
        let typed = (value as? String)?.trimmingCharacters(in: .whitespaces)
        guard typed?.isEmpty != true, ExportNaming.validFilePrefix(typed) == nil else { return [] }
        let detail = typed.map {
            L("output.file_prefix (\(shown($0))) cannot start a file name, so reports are named jamf_report_….")
        } ?? L("output.file_prefix is not text, so reports are named jamf_report_….")
        return [valueRow(
            "output.file_prefix", detail,
            L("Use 1 to 24 letters, digits or hyphens (no underscores or spaces), or clear it in Config › Output."))]
    }

    /// Warns, never refuses: a relay or proxy may front a webhook. The host only is shown; the
    /// path of an incoming-webhook URL is its secret.
    private static func unknownWebhookHostRow(_ url: String) -> DoctorRow? {
        let host = URL(string: url)?.host ?? ""
        guard !LogRedactor.isKnownNotifyWebhookHost(host) else { return nil }
        let what = host.isEmpty ? L("has no readable host") : L("points at \(shown(host))")
        return valueRow(
            "notify.url",
            L("notify.url \(what), which is not a known Microsoft Teams, Power Automate or Slack webhook host. The app still sends to it."),
            L("Check the address was copied whole from the Teams Workflows or Slack webhook setup. Ignore this if a relay you run fronts the webhook."),
            tag: ".host")
    }

    private static func retentionValueRows(
        _ retention: RetentionConfig?, workspace: URL?
    ) -> [DoctorRow] {
        guard let retention else { return [] }
        var rows = [
            choiceRow("retention.mode", typed: retention.mode, of: RetentionConfig.Mode.self,
                      uses: retention.resolvedMode.rawValue),
        ].compactMap { $0 }
        if retention.isEnabled, !SnapshotRetentionService.policy(from: retention).isActive {
            rows.append(valueRow(
                "retention.enabled",
                L("retention.enabled is true but snapshot_keep_days is \(retention.keepDays) and snapshot_keep_count is \(retention.keepCount), so no snapshot is ever archived or deleted."),
                L("Set snapshot_keep_days or snapshot_keep_count above 0, or set enabled to false.")))
        }
        if let workspace, let row = archiveDirRow(retention, workspace: workspace) {
            rows.append(row)
        }
        return rows
    }

    /// The sweep falls back to `_archive` for a path `SnapshotRetentionService` refuses.
    private static func archiveDirRow(_ retention: RetentionConfig, workspace: URL) -> DoctorRow? {
        do {
            _ = try SnapshotRetentionService.typedArchiveRoot(config: retention,
                                                              workspace: workspace)
            return nil
        } catch {
            return valueRow(
                "retention.archive_dir",
                L("\(shown(retention.resolvedArchiveDir)) is outside the workspace. The app archives to _archive in the workspace instead."),
                L("Use a path inside the workspace, or an absolute path with output.allow_absolute_paths: true. System folders are always refused."))
        }
    }

    private static func sharedWorkspaceValueRows(_ shared: SharedWorkspaceConfig?) -> [DoctorRow] {
        guard let shared else { return [] }
        let hours = Int(shared.minCollectInterval / 3600)
        return [
            clampRow("shared_workspace.claim_ttl_minutes", typed: shared.claimTtlMinutes,
                     used: Int(shared.claimTTL / 60), range: L("5 to 720")),
            clampRow("shared_workspace.min_collect_interval_hours",
                     typed: shared.minCollectIntervalHours, used: hours, range: L("0 to 168"),
                     note: hours == 0 ? L(", which turns the freshness check off") : ""),
        ].compactMap { $0 }
    }

    private static func limitValueRows(
        _ config: ReportConfig, raw: [String: Any], profile: String
    ) -> [DoctorRow] {
        var rows = collectSkipValueRows(config, raw: raw, profile: profile)
        if let output = config.output, let typed = output.keepLatestRuns, typed < 1 {
            rows.append(valueRow(
                "output.keep_latest_runs",
                L("\(typed) is below 1. The app keeps the newest \(output.resolvedKeepLatestRuns) report."), L("Set a number from 1 up.")))
        }
        if let limits = config.html?.sectionLimits {
            rows += [
                clampRow("html.section_limits.protect_alerts", typed: limits.protectAlerts,
                         used: limits.resolvedProtectAlerts, range: L("1 to 200")),
            ].compactMap { $0 }
        }
        if let ai = config.ai {
            rows += [
                choiceRow("ai.tier", typed: ai.tier, of: AIConfig.Tier.self,
                          uses: ai.resolvedTier.rawValue),
                choiceRow("ai.reasoning_level", typed: ai.reasoningLevel,
                          of: AIConfig.ReasoningLevel.self,
                          uses: ai.resolvedReasoningLevel.rawValue),
            ].compactMap { $0 }
        }
        return rows
    }

    /// Mirrors what the reader accepts: `BrandingConfig.sanitizedAccentColor` for both reports.
    private static func colourValueRows(_ config: ReportConfig) -> [DoctorRow] {
        var rows: [DoctorRow] = []
        if let typed = config.branding?.resolvedAccentColor, !typed.isEmpty,
           config.branding?.sanitizedAccentColor != typed {
            rows.append(valueRow(
                "branding.accent_color",
                L("\(shown(typed)) is not a hex colour such as #2D5EA2. The workbook and the HTML report use #2D5EA2 instead."),
                L("Write it as #RRGGBB.")))
        }
        return rows
    }

    // MARK: - Values the app ignored

    private static func sheetValueRows(_ config: ReportConfig, profile: String) -> [DoctorRow] {
        guard let sheets = config.sheets else { return [] }
        let lists = [("only", sheets.only), ("skip", sheets.skip), ("order", sheets.order)]
        let tabs = ProfileProductType.detect(from: config, profile: profile).type == .jamfSchool
            ? schoolSheetNames
            : EnvironmentProfiles.showsProtectOnlyReport(config: config, workspace: profile)
            ? CoreDashboard.protectOnlySheetNames
            : SheetID.allCases.map(\.rawValue) + eaWarningsSheetNames + [ReportEngine.chartsSheetName]
                + (config.customEas ?? []).map(\.name)
        let known = Set(tabs.map { $0.lowercased() })
        return lists.compactMap { key, names in
            let unmatched = (names ?? []).filter { !known.contains($0.lowercased()) }
            guard !unmatched.isEmpty else { return nil }
            // `ReportEngine.sheetSettings` drops an only list that matches no tab.
            let detail = key == "only" && unmatched.count == names?.count
                ? (unmatched.count == 1 ? L("\(listed(unmatched)) matches no sheet, so the app ignores the whole only list and says so in the run log.") : L("\(listed(unmatched)) match no sheet, so the app ignores the whole only list and says so in the run log."))
                : L("\(listed(unmatched)) matches no sheet, so the app ignores it.")
            return valueRow("sheets.\(key)", detail,
                            L("Names are matched against the tab names, ignoring case."))
        }
    }

    /// The same reading `HtmlReport` uses to mark an exception not valid.
    private static func exceptionValueRows(_ config: ReportConfig) -> [DoctorRow] {
        (config.exceptions ?? []).enumerated().compactMap { index, exception in
            guard exception.hasUnreadExpiry, let typed = exception.expiresDate else { return nil }
            return valueRow("exceptions[\(index)].expires_date",
                            L("Exception \(shown(exception.id)): \(shown(typed)) is not a yyyy-MM-dd date. The report marks this exception not valid."),
                            L("Write it as yyyy-MM-dd, for example 2027-03-31."))
        }
    }

    private static func thresholdValueRows(_ config: ReportConfig) -> [DoctorRow] {
        let limits = config.thresholds ?? ThresholdsConfig()
        let positive: [(key: String, typed: Int?, effect: String)] = [
            ("stale_device_days", limits.staleDeviceDays,
             L("a Mac counts as stale as soon as a day passes without a check-in")),
            ("warning_disk_percent", limits.warningDiskPercent,
             L("every percentage value counts as over it")),
            ("critical_disk_percent", limits.criticalDiskPercent,
             L("every percentage value counts as over it")),
            ("cert_warning_days", limits.certWarningDays,
             L("no date is flagged ahead of its expiry")),
            ("profile_error_warning", limits.profileErrorWarning,
             L("every profile is highlighted")),
        ]
        let staleUsed = limits.staleDeviceDays.map(StaleRule.bounded)
        var rows = positive.compactMap { key, typed, effect -> DoctorRow? in
            // Outside the range the stale row below says what is used; "as written" would be false.
            guard let typed, typed <= 0, !(key == "stale_device_days" && staleUsed != typed)
            else { return nil }
            return valueRow("thresholds.\(key)",
                            L("\(typed) is not above 0. The app uses it as written, so \(effect)."),
                            L("Set a number above 0, or remove the key for the default."))
        }
        if let typed = limits.staleDeviceDays, let used = staleUsed, used != typed {
            rows.append(valueRow(
                "thresholds.stale_device_days",
                L("\(typed) is outside \(-StaleRule.maxDays) to \(StaleRule.maxDays) days. The app uses \(used)."),
                L("Set a number of days from 1 to \(StaleRule.maxDays), or remove the key for the default.")))
        }
        rows += staleBasisRows(limits)
        let (warn, crit) = (limits.resolvedWarningDisk, limits.resolvedCriticalDisk)
        if limits.warningDiskPercent != nil || limits.criticalDiskPercent != nil, warn > crit {
            rows.append(valueRow(
                "thresholds.warning_disk_percent",
                L("warning_disk_percent (\(warn)) is above critical_disk_percent (\(crit)), so the warning band never applies."), L("Set the warning below the critical one."),
                tag: ".order"))
        }
        rows += deploymentLevelRows(limits)
        for (index, ea) in (config.customEas ?? []).enumerated() where ea.type == .percentage {
            guard ea.warningThreshold != nil || ea.criticalThreshold != nil else { continue }
            let (eaWarn, eaCrit) = (ea.warningThreshold ?? warn, ea.criticalThreshold ?? crit)
            guard eaWarn > eaCrit else { continue }
            rows.append(valueRow(
                "custom_eas[\(index)].warning_threshold",
                L("warning_threshold (\(eaWarn)) is above critical_threshold (\(eaCrit)), so the warning band never applies."), L("Set the warning below the critical one."),
                tag: ".order"))
        }
        return rows
    }

    /// A deployment failure level the app does not use as typed: out of 1-100, or a pair whose
    /// warning ends up above critical. The levels named are `resolvedDeploymentLevels`', the
    /// ones every surface uses.
    private static func deploymentLevelRows(_ limits: ThresholdsConfig) -> [DoctorRow] {
        let used = limits.resolvedDeploymentLevels
        var rows: [DoctorRow] = []
        for (key, typed) in [
            ("deployment_failure_warning_percent", limits.deploymentFailureWarningPercent),
            ("deployment_failure_critical_percent", limits.deploymentFailureCriticalPercent),
        ] {
            guard let typed, ThresholdsConfig.usableDeploymentPercent(typed) == nil else { continue }
            rows.append(valueRow(
                "thresholds.\(key)",
                L("\(typed) is not from 1 to 100. The app uses warning \(used.warning)% and critical \(used.critical)%."),
                L("Set a whole number from 1 to 100, or remove the key for the default.")))
        }
        let defaults = DeploymentHealth.Levels.defaults
        let typedWarning = ThresholdsConfig.usableDeploymentPercent(
            limits.deploymentFailureWarningPercent)
        let typedCritical = ThresholdsConfig.usableDeploymentPercent(
            limits.deploymentFailureCriticalPercent)
        let (warning, critical) = (typedWarning ?? defaults.warning, typedCritical ?? defaults.critical)
        if warning > critical {
            // Name only what was typed: a default level is called the default.
            let detail = switch (typedWarning, typedCritical) {
            case (.some, .some):
                L("The deployment failure warning level (\(warning)%) is above the critical level (\(critical)%).")
            case (.some, nil):
                L("The deployment failure warning level (\(warning)%) is above the default critical level (\(critical)%).")
            default:
                L("The deployment failure critical level (\(critical)%) is below the default warning level (\(warning)%).")
            }
            rows.append(valueRow(
                "thresholds.deployment_failure_warning_percent",
                L("\(detail) The app uses warning \(used.warning)% and critical \(used.critical)%."),
                L("Set the warning at or below the critical one."), tag: ".order"))
        }
        return rows
    }

    /// The counts the engine reads as whole numbers and treats as unset otherwise
    /// (`KeyedDecodingContainer.wholeNumber`), with the default each then uses.
    static let wholeNumberKeys: [(path: [String], fallback: Int)] = [
        (["thresholds", "stale_device_days"], 30),
        (["thresholds", "checkin_overdue_days"], 7),
        (["thresholds", "warning_disk_percent"], 80),
        (["thresholds", "critical_disk_percent"], 90),
        (["thresholds", "cert_warning_days"], 90),
        (["thresholds", "profile_error_warning"], 10),
        (["thresholds", "deployment_failure_warning_percent"], 10),
        (["thresholds", "deployment_failure_critical_percent"], 25),
        (["output", "keep_latest_runs"], 10),
    ]

    /// A count typed as something other than a whole number (`30.0`, `"30 days"`, `true`): the
    /// engine uses the default, so the row says which.
    private static func wholeNumberRows(_ raw: [String: Any]) -> [DoctorRow] {
        wholeNumberKeys.compactMap { key in
            // The decoder's own reading, so a quoted "30" passes and a `true` does not.
            let typed = ConfigLoader.rawValue(at: key.path, in: raw)
            guard let setting = WholeNumberSetting(raw: typed), setting.value == nil else {
                return nil
            }
            let path = key.path.joined(separator: ".")
            return valueRow(
                path,
                L("\(shown(setting.typed)) is not a whole number. The app uses \(key.fallback)."),
                L("Write a whole number, such as \(key.fallback), or remove the key."),
                tag: ".number")
        }
    }

    /// `thresholds.stale_basis` and `contact_gap_days`: a date the app does not know is skipped,
    /// a list with none uses the default, and a gap outside 1 to 365 days uses 14.
    private static func staleBasisRows(_ limits: ThresholdsConfig) -> [DoctorRow] {
        var rows: [DoctorRow] = []
        let known = StaleBasis.allCases.map(\.rawValue).joined(separator: ", ")
        let hint = L("List any of: \(known). A single word is read as a one-item list.")
        if let setting = limits.staleBasis {
            if setting.wrongShape {
                rows.append(valueRow(
                    "thresholds.stale_basis",
                    L("stale_basis is neither a date nor a list of dates. The app counts check_in."),
                    hint))
            } else if setting.words.isEmpty {
                rows.append(valueRow(
                    "thresholds.stale_basis",
                    L("stale_basis is an empty list. The app counts check_in."), hint))
            } else if !setting.skipped.isEmpty {
                let many = setting.skipped.count > 1
                let outcome = setting.known.isEmpty
                    ? L("the app counts check_in")
                    : (many ? L("the app skips them") : L("the app skips it"))
                rows.append(valueRow(
                    "thresholds.stale_basis",
                    (many ? L("\(listed(setting.skipped)) name no date the app counts, so \(outcome).") : L("\(listed(setting.skipped)) names no date the app counts, so \(outcome).")), hint))
            }
        }
        if let typed = limits.contactGapDays,
           typed.value.map({ !ContactGap.dayRange.contains($0) }) ?? true {
            rows.append(valueRow(
                "thresholds.contact_gap_days",
                L("\(shown(typed.typed)) is not a whole number from 1 to 365. The app uses \(ContactGap.defaultDays)."),
                L("Set a whole number of days from 1 to 365, or remove the key.")))
        }
        return rows
    }

    /// The text-list keys the decoder reads leniently: a value that is no list reads as unset and a
    /// non-text item is skipped, so each is named from the file as typed.
    private static func textListRows(_ raw: [String: Any]) -> [DoctorRow] {
        var found: [(key: String, value: Any?)] = ["only", "skip", "order"].map {
            ("sheets.\($0)", ConfigLoader.rawValue(at: ["sheets", $0], in: raw))
        }
        let benchmarks = "platform.compliance_benchmarks"
        found.append((benchmarks, ConfigLoader.rawValue(
            at: benchmarks.split(separator: ".").map(String.init), in: raw)))
        let eas = ConfigLoader.rawValue(at: ["custom_eas"], in: raw) as? [Any] ?? []
        for (index, ea) in eas.enumerated() {
            found.append(("custom_eas[\(index)].current_versions",
                          (ea as? [String: Any])?["current_versions"]))
        }
        var rows: [DoctorRow] = []
        for (key, value) in found {
            guard let value, !(value is NSNull) else { continue }
            guard let items = value as? [Any] else {
                rows.append(valueRow(
                    key, L("\(key) is not a list, so the app ignores it."),
                    L("Write it as a list of text values."), tag: ".notList"))
                continue
            }
            let strays = items.filter { !TextOrIgnored.readsAsText($0) }.map { ConfigSchema.displayText(yamlish($0)) }
            if !strays.isEmpty {
                let detail = strays.count == 1
                    ? L("\(listed(strays)) in \(key) is not text, so the app skips it.")
                    : L("\(listed(strays)) in \(key) are not text, so the app skips them.")
                // An empty sheets list does nothing (`SheetsConfig.applyTo`).
                let hint = key.hasPrefix("sheets.") && strays.count == items.count
                    ? L("Quote them to keep them as text. With every item skipped, the list is empty and does nothing.")
                    : L("Quote it to keep it as text.")
                rows.append(valueRow(key, detail, hint, tag: ".dropped"))
            }
        }
        guard rows.count > textListRowCap else { return rows }
        let more = rows.count - textListRowCap
        return Array(rows.prefix(textListRowCap)) + [DoctorRow(
            id: "config.value.textLists.more", severity: .warn, title: L("Text lists"),
            detail: more == 1 ? L("\(more) more problem not shown.") : L("\(more) more problems not shown."),
            hint: L("Fix the keys above, then run the check again to see the rest."))]
    }

    private static let textListRowCap = 20

    /// `true_value` is left out: the period report reads it for any type.
    private static func customEAValueRows(_ config: ReportConfig) -> [DoctorRow] {
        var rows: [DoctorRow] = []
        for (index, ea) in (config.customEas ?? []).enumerated() {
            let typed: [(key: String, applies: CustomEAConfig.EAType, set: Bool)] = [
                ("warning_threshold", .percentage, ea.warningThreshold != nil),
                ("critical_threshold", .percentage, ea.criticalThreshold != nil),
                ("current_versions", .version, !(ea.currentVersions ?? []).isEmpty),
                ("warning_days", .date, ea.warningDays != nil),
            ]
            for (key, applies, set) in typed where set && ea.type != applies {
                rows.append(valueRow(
                    "custom_eas[\(index)].\(key)",
                    L("\(key) applies to \(applies.rawValue) extension attributes, and this one is \(ea.type.rawValue). The app ignores it."),
                    L("Move it to a \(applies.rawValue) entry, or remove it.")))
            }
        }
        return rows
    }

    private static func alertValueRows(
        _ alerts: AlertsConfig?, raw: [String: Any]
    ) -> [DoctorRow] {
        guard let alerts else { return [] }
        let rules = alerts.rules ?? []
        var rows: [DoctorRow] = []
        if alerts.enabled == nil, !rules.isEmpty {
            rows.append(valueRow(
                "alerts.enabled",
                (rules.count == 1 ? L("alerts.rules lists \(rules.count) rule but alerts.enabled is not set. No alert is sent until it is true; below and above rules still set the levels the Overview's issues use.") : L("alerts.rules lists \(rules.count) rules but alerts.enabled is not set. No alert is sent until it is true; below and above rules still set the levels the Overview's issues use.")),
                L("Set enabled: true under alerts, or remove the rules.")))
        }
        let typedRules = ((raw["alerts"] as? [String: Any])?["rules"] as? [Any]) ?? []
        for (index, rule) in rules.enumerated()
        where rule.lookbackDays == nil && rule.resolvedComparison == .dropsMoreThan {
            guard index < typedRules.count, let item = typedRules[index] as? [String: Any],
                  let typed = item["lookback_days"], !(typed is NSNull) else { continue }
            rows.append(valueRow(
                "alerts.rules[\(index)].lookback_days",
                L("\(shown("\(typed)")) is not a whole number of days. The app uses \(rule.resolvedLookbackDays)."),
                L("Set lookback_days to a whole number, or remove it.")))
        }
        return rows
    }

    private static func productValueRows(_ config: ReportConfig, profile: String) -> [DoctorRow] {
        guard let foreign = EnvironmentProfiles.resolve(config: config, workspace: profile)
            .foreignSchool else { return [] }
        return [valueRow(
            "school_cli.profile",
            L("school_cli.profile names \(shown(foreign)), not this workspace's profile. The app collects Jamf Pro for this workspace and does not use that Jamf School profile here. Jamf School needs its own workspace."),
            L("Set school_cli.enabled to false here, and add Jamf School as a separate workspace."))]
    }

    /// `display.percent_decimals` other than 0 or 1 reads as 1.
    static func displayValueRows(_ raw: [String: Any]) -> [DoctorRow] {
        guard let value = ConfigLoader.rawValue(at: ["display", "percent_decimals"], in: raw),
              !(value is NSNull) else { return [] }
        if !(value is Bool), let number = value as? Int, number == 0 || number == 1 { return [] }
        let typed = (value as? String).map(shown) ?? "\(value)"
        return [valueRow(
            "display.percent_decimals",
            L("\(typed) is not 0 or 1, so the app shows percentages with one decimal."),
            L("Set it to 0 for whole numbers or 1 for one decimal."))]
    }

    // MARK: - Row builders

    /// A value as YAML flow text (`{a: b}`, `[a, b]`), not Swift's dictionary description.
    private static func yamlish(_ value: Any) -> String {
        if let map = value as? [String: Any] {
            return "{" + map.sorted { $0.key < $1.key }
                .map { "\($0.key): \(yamlish($0.value))" }.joined(separator: ", ") + "}"
        }
        if let list = value as? [Any] { return "[" + list.map(yamlish).joined(separator: ", ") + "]" }
        return String(describing: value)
    }

    /// `collect_skip` names that turn nothing off: a core source (always collected) or no source.
    private static func collectSkipValueRows(
        _ config: ReportConfig, raw: [String: Any], profile: String
    ) -> [DoctorRow] {
        let protectOnly = EnvironmentProfiles.resolve(config: config, workspace: profile)
            .showsProtectOnly(workspace: profile, persist: true)
        let typed = config.jamfCli?.collectSkip ?? []
        let fleet = FleetState.load(dataDir: try? WorkspacePaths.dataDir(for: profile))
        let core = typed.filter {
            ReportEngine.isCoreKind(
                ReportEngine.normalizedKind($0), protectOnly: protectOnly, fleet: fleet)
        }
        // The decoder drops an item that is not text, so name it from the file as typed.
        let strays = ((ConfigLoader.rawValue(at: ["jamf_cli", "collect_skip"], in: raw) as? [Any])
            ?? []).filter { !($0 is String) }.map { ConfigSchema.displayText(yamlish($0)) }
        let unknown = typed.filter {
            !ReportEngine.allSourceKinds.contains(ReportEngine.normalizedKind($0))
        } + strays
        let optIn = typed.filter {
            ReportEngine.serverHealthOptInKinds.contains(ReportEngine.normalizedKind($0))
        }
        var rows: [DoctorRow] = []
        if let value = ConfigLoader.rawValue(at: ["jamf_cli", "collect_skip"], in: raw),
           !(value is [Any]), !(value is NSNull) {
            rows.append(valueRow(
                "jamf_cli.collect_skip",
                L("jamf_cli.collect_skip is not a list, so nothing is turned off."),
                L("Turn sources off with the switches on Data Sources."), tag: ".notList"))
        }
        if !optIn.isEmpty {
            rows.append(valueRow(
                "jamf_cli.collect_skip",
                optIn.count > 1 ? L("\(listed(optIn)) are collected only when collect_opt_in lists them; collect_skip does nothing for them.") : L("\(listed(optIn)) is collected only when collect_opt_in lists it; collect_skip does nothing for it."),
                L("Turn it off by removing it from collect_opt_in, or with its switch on Data Sources."), tag: ".optIn"))
        }
        if !core.isEmpty {
            rows.append(valueRow(
                "jamf_cli.collect_skip",
                core.count > 1 ? L("\(listed(core)) are always collected: the daily summary and most screens are built from them.") : L("\(listed(core)) is always collected: the daily summary and most screens are built from it."),
                L("Remove it from the list; it turns nothing off."), tag: ".core"))
        }
        if !unknown.isEmpty {
            rows.append(valueRow(
                "jamf_cli.collect_skip",
                unknown.count > 1 ? L("\(listed(unknown)) are not sources this app collects, so they turn nothing off.") : L("\(listed(unknown)) is not a source this app collects, so it turns nothing off."),
                L("Turn sources off with the switches on Data Sources.")))
        }
        return rows
    }

    private static func valueRow(
        _ key: String, _ detail: String, _ hint: String, tag: String = ""
    ) -> DoctorRow {
        DoctorRow(id: "config.value.\(key)\(tag)", severity: .warn, title: key,
                  detail: detail, hint: hint)
    }

    /// File text, quoted, through the one display helper.
    private static func shown(_ text: String) -> String { "\"\(ConfigSchema.displayText(text))\"" }

    private static func listed(_ names: [String]) -> String {
        let head = names.prefix(5).map(shown).joined(separator: ", ")
        return names.count > 5 ? L("\(head), and \(names.count - 5) more") : head
    }

    /// A text value that is not one of the enum's cases, read case-insensitively as the app does.
    private static func choiceRow<Choice: RawRepresentable & CaseIterable>(
        _ key: String, typed: String?, of _: Choice.Type, uses: String
    ) -> DoctorRow? where Choice.RawValue == String {
        guard let typed, Choice(rawValue: typed.lowercased()) == nil else { return nil }
        let names = Choice.allCases.map(\.rawValue).joined(separator: ", ")
        return valueRow(key, L("\(shown(typed)) is not one of \(names). The app uses \(uses)."),
                        L("Set it to one of: \(names)."))
    }

    /// A number the app clamped into `range`.
    private static func clampRow(
        _ key: String, typed: Int?, used: Int, range: String, note: String = ""
    ) -> DoctorRow? {
        guard let typed, typed != used else { return nil }
        return valueRow(key, L("\(typed) is outside \(range). The app uses \(used)\(note)."),
                        L("Set a value from \(range)."))
    }
}
