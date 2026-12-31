import Foundation

// MARK: - Result types

/// Severity of a single config-doctor check, ordered least → most serious.
enum DoctorSeverity: String, Sendable {
    case pass, suggest, warn, fail
}

/// One config-validation finding. `hint` carries fix-it guidance; `nil` for `.pass`.
struct DoctorRow: Identifiable, Sendable, Equatable {
    let id: String
    /// The text of `id` that came from a name in a file (an EA, agent or baseline name, a config
    /// key), so output that leaves the app masks those parts and leaves the id's fixed words
    /// alone (`CheckMasker.maskID`); empty for a row whose id is all fixed words or a number.
    var idParts: [String] = []
    let severity: DoctorSeverity
    let title: String
    let detail: String
    let hint: String?
    /// A button the Config Doctor screen shows on the row; nil for every row but one.
    var action: DoctorAction?
    /// Parts of `detail` that carry a button of their own; empty for every row but one.
    var items: [DoctorRowItem] = []
    /// The other Macs', workspaces' and merged folders' names the row prints, so output that
    /// leaves the app can hide them (`CheckMasker`); empty for a row that prints none.
    var names: [String] = []
    /// A stable, unlocalized word for why the row is there, for `check --json`; nil for most.
    var reason: String?
}

/// One part of a row, such as a single drifted key, with its own button.
struct DoctorRowItem: Identifiable, Sendable, Equatable {
    let id: String
    let text: String
    var action: DoctorAction?
}

/// What a row's button does. The screen runs it for the active profile.
enum DoctorAction: Sendable, Equatable {
    /// Re-pin the listed values, each only while config.yaml still holds the value shown.
    case confirmSharedConfig([SharedConfigPin.Drift])
    /// Answer the first-sight review with the entries as shown: each is cleared only while
    /// config.yaml still holds the value shown (`SharedConfigPin.acknowledgeFirstSightReview`).
    case acknowledgeFirstSightReview([SharedConfigPin.ReviewEntry])
    /// Remove account names from the workspace's saved snapshots, after a confirmation
    /// (`WorkspaceStore.requestAccountNameReduce`).
    case reduceAccountNames(profile: String)
    /// Save this Mac's first pin for a workspace that looks local, after a confirmation, only
    /// while what it would hold is still what the row listed (`SharedConfigPin.treatAsShared`).
    case treatAsShared(profile: String, SharedConfigPin.TreatAsShared)
    /// Move the hidden half-copied backup folders listed into the merged folder, after a
    /// confirmation, only while the folder still holds exactly those
    /// (`HalfCopiedBackups.move`).
    case moveHalfCopiedBackups(profile: String, HalfCopiedBackups.Found)
    /// Remove this Mac's pin for a workspace the app does not see as shared, after a
    /// confirmation, only while what it would release is still what the row listed
    /// (`SharedConfigPin.stopTreatingAsShared`).
    case stopTreatingAsShared(profile: String, SharedConfigPin.StopTreatingAsShared)
}

/// The full result of a config-doctor run, with per-severity counts.
struct DoctorReport: Sendable {
    let rows: [DoctorRow]
    var passCount: Int { rows.filter { $0.severity == .pass }.count }
    var warnCount: Int { rows.filter { $0.severity == .warn }.count }
    var failCount: Int { rows.filter { $0.severity == .fail }.count }
    var suggestCount: Int { rows.filter { $0.severity == .suggest }.count }
}

// MARK: - ConfigDoctorService

/// Native port of the Python `cmd_check` config-validation logic (EPIC #182 #1).
///
/// Validates a profile's `config.yaml` against its cached EA results, surfacing
/// mismatched mappings and structural mistakes. Skips the
/// Python check's jamf-cli auth/command probes and the matplotlib check (charts are
/// native here). The pure `evaluate(...)` seam is the test entry point; `run(...)`
/// loads the on-disk artifacts and calls it.
enum ConfigDoctorService {

    // MARK: - Wiring

    /// Load `config.yaml` and cached EA coverage names for `profile`, then evaluate. Missing artifacts are non-fatal — their
    /// checks are skipped rather than crashing.
    static func run(
        profile: String, workspaceRoot: URL? = nil, includeProbes: Bool = true,
        schedules: [Schedule]? = nil,
        ticker: () -> TickerWakeCheck.Verdict = { liveBackgroundItemVerdict() }
    ) -> DoctorReport {
        var config: ReportConfig?
        var parseError: String?
        var parseHint: String? = yamlLocationHint
        do {
            let url = try ConfigService.configURL(for: profile, workspaceRoot: workspaceRoot)
            config = try ConfigLoader.load(from: url)
        } catch let error as ConfigLoader.LoadError {
            let text = missingWorkspaceText(profile: profile, error: error) ?? parseText(for: error)
            parseError = text.detail
            parseHint = text.hint
        } catch {
            parseError = error.localizedDescription
        }

        // `includeProbes: false` is the headless run, which keeps only `.fail` rows: it skips the
        // rows that ask jamf-cli or decode the big snapshots, none of which can fail.
        let eaSnapshot = includeProbes ? ExtensionAttributeService.load(profile: profile) : nil
        let eaNames = eaSnapshot?.coverage.map(\.eaName) ?? []
        let eaUnread = eaSnapshot?.unreadableKinds.contains("ea-results") == true

        var rows = evaluate(
            config: config,
            parseError: parseError,
            eaCoverageNames: eaNames,
            eaDefinitionNames: eaSnapshot?.definitions.compactMap(\.name) ?? [],
            eaResultsUnread: eaUnread,
            parseHint: parseHint
        )
        rows += unknownKeyRows(profile: profile, workspaceRoot: workspaceRoot)
        rows += readerRows(profile: profile, workspaceRoot: workspaceRoot)
        if let config, parseError == nil {
            rows += profileOwnerRows(profile: profile, config: config)
            rows += cannotRunRows(profile: profile, config: config)
            rows += oldKeyRows(profile: profile, config: config)
            rows += unknownSlotProfileRows(
                profile: profile, config: config, includeProbes: includeProbes)
            rows += profileSharedRows(profile: profile, config: config)
            rows += platformHostRows(
                profile: profile, config: config, includeProbes: includeProbes)
            if includeProbes {
                rows += protectProfileFolderRows(profile: profile, config: config)
                rows += protectProfileProductRows(config: config, workspace: profile)
                rows += securityCloudProfileProductRows(
                    config: config, workspace: profile,
                    resolved: { ProfileAuthMethod.resolve(profile: $0) })
            }
            rows += protectMatchRows(profile: profile, config: config)
            rows += serverHealthRows(
                profile: profile, config: config, includeProbes: includeProbes)
            rows += protectSyncedBackupRows(
                ProtectBackup.syncedStorageChoice(profile: profile, config: config))
            rows += proSyncedBackupRows(
                ProBackup.syncedStorageChoice(profile: profile, config: config))
            let keepConfigured = config.jamfCli?.keepsAccountNames ?? false
            rows += accountNameRows(
                profile: profile, configured: keepConfigured,
                effective: SharedConfigPin.keepAccountNames(keepConfigured, profile: profile),
                pass: accountNamePass(profile: profile, workspaceRoot: workspaceRoot),
                onSharedStorage: {
                    (try? WorkspacePaths.dataDir(for: profile)).map {
                        CloudStorage.isSharedStorage($0)
                    } ?? false
                })
            rows += valueRows(profile: profile, config: config, workspaceRoot: workspaceRoot)
            if includeProbes {
                // The comparison passes over an unread newest file and answers for older days:
                // a drop it found there stays, "stable" would speak for today.
                rows += accuracyRows(config: config, profile: profile)
                    .filter {
                        !(eaUnread && $0.id == "accuracy.coverage_drift.ok" && $0.severity == .pass)
                    }
                rows += lostModeUncheckedRows(
                    dataDir: try? WorkspacePaths.dataDir(for: profile))
                rows += dataFolderSizeRows(
                    dataDir: try? WorkspacePaths.dataDir(for: profile),
                    retentionEnabled: config.retention?.enabled ?? false)
            }
            rows += securityPolicyRows(profile: profile, config: config)
        }
        rows += organizationLevelRows(profile: profile)
        if includeProbes { rows += platformTwinRows(profile: profile) }
        rows += sharedConfigRows(profile: profile, parseRowShown: parseError != nil)
        rows += siteScopeRows(profile: profile)
        let workspace = (try? ConfigService.configURL(for: profile, workspaceRoot: workspaceRoot))?
            .deletingLastPathComponent()
        rows += automationFolderRows(workspace: workspace)
        rows += backupsFolderRows(profile: profile, config: config, schedules: schedules)
        let root = workspaceRoot ?? ProfileService.workspacesRoot()
        rows += linkedFolderRows(
            workspace: WorkspaceID(profile).map { WorkspacePaths.workspaceURL(for: $0, under: root) },
            root: root)
        rows += csvInboxRows(
            workspace: workspace,
            shared: includeProbes && (workspace.map { CloudStorage.isSharedStorage($0) } ?? false))
        if includeProbes {
            rows += legacyResidueRows(
                profile: profile, config: config, parseError: parseError, workspace: workspace)
            rows += halfCopiedBackupRows(profile: profile)
            rows += backgroundItemRows(ticker())
        }
        rows += evaluateCloudStorage(cloudStorageInputs(profile: profile, config: config))
        rows += evaluateWorkspaceContinuity(
            workspaceContinuityInputs(profile: profile, config: config))
        return DoctorReport(rows: rows)
    }

    /// `csv-inbox/` is not read since 2.11. A suggestion, or a warning on shared storage where
    /// the exports are readable by every Mac; never a failure.
    static func csvInboxRows(workspace: URL?, shared: Bool) -> [DoctorRow] {
        guard let workspace,
              let names = try? FileManager.default.contentsOfDirectory(
                atPath: workspace.appendingPathComponent("csv-inbox").path),
              names.contains(where: { !$0.hasPrefix(".") }) else { return [] }
        return [DoctorRow(
            id: "workspace.csv_inbox", severity: shared ? .warn : .suggest, title: "csv-inbox",
            detail: L("csv-inbox holds inventory exports that nothing has read since 2.11. They can list serial numbers, user names and email addresses."),
            hint: L("Move any export you still need elsewhere, then delete the folder."))]
    }

    /// Above this many bytes of saved snapshots, with retention off, the Doctor suggests it.
    static let dataFolderSuggestionBytes: Int64 = 20 * 1_073_741_824

    /// Snapshots are kept for ever by default, which on a large fleet is hundreds of MB a day.
    /// A suggestion only. The walk stops at `maxEntries`, so a huge folder costs a bounded read
    /// and can only under-count.
    static func dataFolderSizeRows(
        dataDir: URL?, retentionEnabled: Bool, limit: Int64 = dataFolderSuggestionBytes,
        maxEntries: Int = 200_000
    ) -> [DoctorRow] {
        guard !retentionEnabled, let dataDir,
              let walker = FileManager.default.enumerator(
                at: dataDir, includingPropertiesForKeys: [.totalFileAllocatedSizeKey],
                options: [.skipsHiddenFiles]) else { return [] }
        var bytes: Int64 = 0
        var seen = 0
        for case let url as URL in walker {
            seen += 1
            if seen > maxEntries { break }
            bytes = BackupSpace.sum(bytes, Int64(
                (try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]))?
                    .totalFileAllocatedSize ?? 0))
            if bytes > limit { break }
        }
        guard bytes > limit else { return [] }
        let gigabytes = Int(limit / 1_073_741_824)
        return [DoctorRow(
            id: "retention.data_folder_size", severity: .suggest,
            title: L("Saved snapshots"),
            detail: L("Saved snapshots use more than \(gigabytes) GB and retention is off."),
            hint: L("""
                Turn on retention in config.yaml (retention.enabled) to archive or remove old \
                snapshots.
                """))]
    }

    /// The hint for a config.yaml that fails at a key: the detail names where.
    static var yamlLocationHint: String {
        L("Fix the YAML at the location above, or restore defaults in Config.")
    }

    /// A profile's folder sits directly under the workspaces folder. When that folder is gone and
    /// is not the default `~/Jamf-Reports` (a custom root on a volume that is not mounted, or one
    /// that was deleted), no spelling of the profile would find a workspace, and the app never
    /// swaps the root for the default (`WorkspaceRootStore.current`). The default being absent is
    /// a Mac the app has not set up, where a mistyped name is the likelier fault.
    static func workspacesFolderIsMissing(workspace: URL) -> Bool {
        let root = workspace.deletingLastPathComponent().standardizedFileURL
        guard !FileManager.default.fileExists(atPath: root.path) else { return false }
        return root.path != WorkspaceRootStore.defaultRoot.standardizedFileURL.path
    }

    /// A profile with no folder is a mistyped name, or a workspaces folder that is not there:
    /// "restore a copy of the file" would send the person after a file that never existed. A
    /// folder with no file keeps the repair.
    static func missingWorkspaceText(
        profile: String, error: ConfigLoader.LoadError
    ) -> (detail: String, hint: String)? {
        guard case .fileNotFound(let file) = error else { return nil }
        let workspace = file.deletingLastPathComponent()
        var isFolder: ObjCBool = false
        guard !FileManager.default.fileExists(
            atPath: workspace.path, isDirectory: &isFolder) || !isFolder.boolValue
        else { return nil }
        let name = ConfigSchema.displayText(profile)
        if workspacesFolderIsMissing(workspace: workspace) {
            return (L("The folder that holds the workspaces is not available, so there is no workspace for profile '\(name)' to read."),
                    L("Check that the volume it is on is mounted, then run Config Doctor again."))
        }
        return (L("No workspace for profile '\(name)'."),
                L("Check the spelling of the profile name."))
    }

    /// The one row for a config.yaml that did not load.
    static func parseRow(
        detail: String, hint: String?, title: String = L("Config could not be parsed"),
        id: String = "config.parse"
    ) -> DoctorRow {
        DoctorRow(
            id: id, severity: .fail, title: title,
            detail: detail, hint: hint)
    }

    /// The `config.parse` row's detail and hint for a config.yaml that did not load: the key the
    /// decode failed at with the hint to find it, or the reason with its repair, once each.
    static func parseText(for error: ConfigLoader.LoadError) -> (detail: String, hint: String) {
        if let keyPath = error.keyPathDetail { return (keyPath, yamlLocationHint) }
        if let parts = ConfigLoader.screenParts(for: error) { return (parts.reason, parts.repair) }
        return (error.localizedDescription, yamlLocationHint)
    }

    // MARK: - Pure evaluator (test seam)

    /// Pure evaluation over already-loaded inputs. Order: parse → custom EAs → structural →
    /// baselines. Passing checks emit `.pass` rows so the doctor shows green confirmations
    /// (like Python's `[ok]` lines).
    static func evaluate(
        config: ReportConfig?,
        parseError: String?,
        eaCoverageNames: [String],
        eaDefinitionNames: [String] = [],
        eaResultsUnread: Bool = false,
        parseHint: String? = yamlLocationHint
    ) -> [DoctorRow] {
        if let parseError { return [parseRow(detail: parseError, hint: parseHint)] }
        guard let config else { return [] }

        var rows = eaResultsUnread
            ? unreadResultsRows(config)
            : customEAResultRows(
                config, eaCoverageNames: eaCoverageNames, eaDefinitionNames: eaDefinitionNames)
        rows += securityAgentStructuralRows(config)
        rows += structuralRows(config)
        rows += baselineRows(config, eaCoverageNames: eaCoverageNames)
        rows += alertsRows(config)
        return rows
    }

    /// A custom EA's tab is built
    /// from the `ea-results` rows whose name is its `column` (`EASheets`). Never `.fail`: only
    /// fail rows reach the run log, and an EA that is not collected yet is a valid setup.
    private static func customEAResultRows(
        _ config: ReportConfig,
        eaCoverageNames: [String],
        eaDefinitionNames: [String]
    ) -> [DoctorRow] {
        let collected = Set(eaCoverageNames.map { $0.lowercased() })
        let defined = Set(eaDefinitionNames.map { $0.lowercased() })
        return (config.customEas ?? []).compactMap { ea in
            let column = ea.column.trimmingCharacters(in: .whitespaces)
            guard !column.isEmpty else { return nil }
            let id = "custom_ea.\(ea.name).ea_results"
            let idParts = [ea.name]
            let title = L("EA: \(ConfigSchema.displayText(ea.name))")
            let shown = ConfigSchema.displayText(column)
            if collected.contains(column.lowercased()) {
                return DoctorRow(id: id, idParts: idParts, severity: .pass, title: title,
                                 detail: L("'\(shown)' has collected values."), hint: nil)
            }
            if defined.isEmpty || defined.contains(column.lowercased()) {
                return DoctorRow(
                    id: id, idParts: idParts, severity: .warn, title: title,
                    detail: L("No collected values for '\(shown)', so this EA has no sheet."),
                    hint: L("Run Collect; a defined extension attribute with no value on any Mac stays empty."))
            }
            return DoctorRow(
                id: id, idParts: idParts, severity: .warn, title: title,
                detail: L("'\(shown)' is not an extension attribute defined in Jamf Pro, so this EA has no sheet."),
                hint: L("Fix the custom_eas column to match the extension attribute's name."))
        }
    }

    /// The results file is there and was not read, so no custom EA or baseline was checked
    /// against it: one row, where a line for each would say nothing was collected.
    private static func unreadResultsRows(_ config: ReportConfig) -> [DoctorRow] {
        let mapped = (config.customEas ?? []).contains { nonEmpty($0.column) != nil }
            || (config.compliance?.resolvedBaselines ?? []).contains {
                nonEmpty($0.failuresCountColumn) != nil || nonEmpty($0.failuresListColumn) != nil
            }
        guard mapped else { return [] }
        return [DoctorRow(
            id: "ea_results.unread", severity: .warn, title: L("Extension Attributes"),
            detail: L("The newest extension-attribute results file could not be read, so custom EAs and baselines were not checked. Run Collect again."),
            hint: nil)]
    }

    // MARK: - Structural checks

    private static func structuralRows(_ config: ReportConfig) -> [DoctorRow] {
        var rows: [DoctorRow] = []
        rows += complianceStructuralRows(config)
        rows += customEAStructuralRows(config)
        return rows
    }

    private static func complianceStructuralRows(_ config: ReportConfig) -> [DoctorRow] {
        guard let compliance = config.compliance, compliance.isEnabled else { return [] }
        let hasCount = nonEmpty(compliance.failuresCountColumn) != nil
        let hasList = nonEmpty(compliance.failuresListColumn) != nil
        guard !hasCount || !hasList else { return [] }
        return [DoctorRow(
            id: "compliance.columns", severity: .warn, title: L("Compliance enabled"),
            detail: L("Compliance is on but failures_count_column or failures_list_column is empty."),
            hint: L("Set both compliance columns, or disable compliance.")
        )]
    }

    private static func customEAStructuralRows(_ config: ReportConfig) -> [DoctorRow] {
        var rows: [DoctorRow] = []
        for ea in config.customEas ?? [] {
            // `ea.type` is a decoded enum, so an invalid type string is already a
            // ConfigLoader parse failure — no type-validity row is reachable here.
            if ea.type == .boolean, nonEmpty(ea.trueValue) == nil {
                rows.append(DoctorRow(
                    id: "custom_ea.\(ea.name).true_value", idParts: [ea.name], severity: .warn,
                    title: L("EA: \(ConfigSchema.displayText(ea.name))"),
                    detail: L("Boolean EA has no true_value set."),
                    hint: L("Set true_value (the cell value that counts as a pass).")
                ))
            }
        }
        return rows
    }

    private static func securityAgentStructuralRows(_ config: ReportConfig) -> [DoctorRow] {
        var rows: [DoctorRow] = []
        let agents = config.securityAgents ?? []
        // Numbered as every other screen numbers them, so a row names the agent meant.
        let labels = MetricLabelInputs.agentLabels(agentNames: agents.map(\.name))
        for agent in agents {
            let title = L("Agent: \(labels[agent.name] ?? ConfigSchema.displayText(agent.name))")
            if agent.column.trimmingCharacters(in: .whitespaces).isEmpty {
                rows.append(DoctorRow(
                    id: "security_agent.\(agent.name).column.structural", idParts: [agent.name],
                    severity: .warn,
                    title: title,
                    detail: L("No column configured."),
                    hint: L("Set the agent's status column.")
                ))
            }
            if agent.connectedValue.trimmingCharacters(in: .whitespaces).isEmpty {
                rows.append(DoctorRow(
                    id: "security_agent.\(agent.name).connected_value.structural",
                    idParts: [agent.name], severity: .warn,
                    title: title,
                    detail: L("No connected_value set."),
                    hint: L("Set connected_value for a precise match.")
                ))
            }
        }
        return rows
    }

    // MARK: - Baselines vs EA results

    private static func baselineRows(
        _ config: ReportConfig,
        eaCoverageNames: [String]
    ) -> [DoctorRow] {
        guard !eaCoverageNames.isEmpty else { return [] }
        let seen = Set(eaCoverageNames.map { $0.lowercased() })
        let baselines = config.compliance?.resolvedBaselines ?? []
        let labels = MetricLabelInputs.baselineLabels(names: baselines.map(\.name))
        return baselines.compactMap { baseline -> DoctorRow? in
            let title = L("Baseline: \(labels[baseline.name] ?? ConfigSchema.displayText(baseline.name))")
            let column = baseline.failuresCountColumn.trimmingCharacters(in: .whitespaces)
            guard !column.isEmpty else { return nil }
            if seen.contains(column.lowercased()) {
                return DoctorRow(
                    id: "compliance.baseline.\(baseline.name)", idParts: [baseline.name],
                    severity: .pass,
                    title: title,
                    detail: L("EA '\(ConfigSchema.displayText(column))' seen in cached ea-results."),
                    hint: nil
                )
            }
            return DoctorRow(
                id: "compliance.baseline.\(baseline.name)", idParts: [baseline.name],
                    severity: .warn,
                title: title,
                detail: L("Baseline EA '\(ConfigSchema.displayText(column))' not seen in cached ea-results."),
                hint: L("Collect EA results, or fix the baseline column name.")
            )
        }
    }

    // MARK: - Alerts (2.6 metric-threshold alerting)

    /// Validates the `alerts:` block. Only emitted when the block is present at
    /// all (an unopted-in workspace gets no rows). Each malformed rule (unknown
    /// metric/when, absent/non-finite/negative/oversized threshold — the same criteria as
    /// `AlertsConfig.resolvedRules`) gets its own error row; an enabled-but-
    /// undeliverable configuration warns; a healthy configuration confirms.
    private static func alertsRows(_ config: ReportConfig) -> [DoctorRow] {
        guard let alerts = config.alerts else { return [] }
        var rows: [DoctorRow] = []

        for (index, rule) in (alerts.rules ?? []).enumerated() {
            guard let failure = alertRuleFailure(rule) else { continue }
            let label = rule.metric.map(ConfigSchema.displayText) ?? L("(no metric)")
            rows.append(DoctorRow(
                id: "alerts.rule.\(index)", severity: .fail,
                title: L("Alert rule ignored"),
                detail: L("Rule for '\(label)' ignored — \(failure)."),
                hint: L("Fix the rule under alerts.rules in config.yaml, or remove it.")
            ))
        }

        let notifyUsable = config.notify?.isUsable ?? false
        if alerts.isEnabled, !notifyUsable {
            rows.append(DoctorRow(
                id: "alerts.notify_missing", severity: .warn,
                title: L("Alerts enabled without a webhook"),
                detail: L("Alerts are enabled but no usable webhook is configured (notify.url must be https and notify.enabled true) — alerts cannot be delivered."),
                hint: L("Configure notify: in config.yaml, or disable alerts.")
            ))
        } else if alerts.isEnabled, notifyUsable, !alerts.resolvedRules.isEmpty {
            rows.append(DoctorRow(
                id: "alerts.armed", severity: .pass, title: L("Alerts armed"),
                detail: L("\(alerts.resolvedRules.count) alert rule(s) armed."), hint: nil
            ))
        }
        return rows
    }

    /// Reason a raw alert rule doesn't survive `AlertsConfig.resolvedRules`, or
    /// `nil` when the rule is valid. Mirrors that filter's criteria exactly.
    private static func alertRuleFailure(_ rule: AlertRule) -> String? {
        let sampleKeys = AlertMetric.allCases.prefix(4).map(\.rawValue).joined(separator: ", ")
        guard let metricRaw = nonEmpty(rule.metric) else {
            return L("no metric set — valid keys: \(sampleKeys), … (see config.example.yaml)")
        }
        guard let metric = AlertMetric(rawValue: metricRaw) else {
            let shown = ConfigSchema.displayText(metricRaw)
            return L("unknown metric '\(shown)' — valid keys: \(sampleKeys), … (see config.example.yaml)")
        }
        guard let whenRaw = nonEmpty(rule.when) else {
            return L("no 'when' comparison set — valid values: below, above, drops_more_than")
        }
        guard let comparison = AlertRule.Comparison(rawValue: whenRaw) else {
            let shown = ConfigSchema.displayText(whenRaw)
            return L("unknown 'when' comparison '\(shown)' — valid values: below, above, drops_more_than")
        }
        guard metric.accepts(comparison) else {
            return L("'\(ConfigSchema.displayText(metricRaw))' only accepts 'below'")
        }
        guard let threshold = rule.threshold else {
            return L("no threshold set")
        }
        guard rule.lookbackIsAccepted else {
            return L("lookback_days \(rule.resolvedLookbackDays) is outside 1 to \(AlertRule.maxLookbackDays)")
        }
        return thresholdFailure(threshold)
    }

    private static func thresholdFailure(_ threshold: Double) -> String? {
        guard threshold.isFinite, threshold >= 0 else {
            return L("threshold \(String(describing: threshold)) is not a valid non-negative number")
        }
        guard threshold <= AlertRule.maxThreshold else {
            return L("threshold \(String(describing: threshold)) is above \(Int(AlertRule.maxThreshold)), the largest the app accepts")
        }
        return nil
    }

    // MARK: - Unknown keys

    private static let unknownKeyCap = 20

    /// Reads the profile's config.yaml as the decoder sees it, whether or not it decodes: a
    /// misspelled required key is the likeliest reason it does not. Nothing for a file that is
    /// missing or is not YAML.
    static func unknownKeyRows(profile: String, workspaceRoot: URL? = nil) -> [DoctorRow] {
        guard let url = try? ConfigService.configURL(for: profile, workspaceRoot: workspaceRoot),
              let text = try? ConfigLoader.readText(at: url),
              let root = try? ConfigLoader.rawMapping(fromYAML: text)
        else { return [] }
        return unknownKeyRows(ConfigSchema.unknownKeys(in: root))
    }

    /// One warning per unknown key, titled with its key path. The value is never shown: it can
    /// be a webhook URL under a misspelled key. A key the app once wrote and no longer reads
    /// gets a suggestion of its own instead (`retiredKeyRows`), so it is reported once.
    static func unknownKeyRows(_ allKeys: [UnknownKey]) -> [DoctorRow] {
        let keys = allKeys.filter { $0.retiredSince == nil }
        var rows = keys.prefix(unknownKeyCap).enumerated().map { index, key in
            DoctorRow(
                id: "config.unknown_key.\(index)", severity: .warn, title: key.keyPath,
                detail: key.suggestion.map { L("The app does not read this key. Did you mean \"\($0)\"?") }
                    ?? L("The app does not read this key."),
                hint: L("Remove it from config.yaml, or check its spelling: keys are case-sensitive.")
            )
        }
        if keys.count > unknownKeyCap {
            let more = keys.count - unknownKeyCap
            rows.append(DoctorRow(
                id: "config.unknown_key.more", severity: .warn,
                title: L("More keys the app does not read"),
                detail: (more == 1 ? L("\(more) more key in config.yaml that the app does not read.") : L("\(more) more keys in config.yaml that the app does not read.")),
                hint: L("Fix the keys above, then run the check again to see the rest.")
            ))
        }
        return rows + retiredKeyRows(allKeys.compactMap { key in
            key.retiredSince.map { (key.keyPath, $0) }
        })
    }

    /// One suggestion per retired key (path, release): nothing is broken, the app just stopped
    /// reading it, and only `.fail` rows reach the run log. The hint says what removes it.
    private static func retiredKeyRows(_ keys: [(path: String, since: String)]) -> [DoctorRow] {
        keys.enumerated().map { index, key in
            let block = key.path.components(separatedBy: ".").first ?? ""
            let hint = ConfigService.retiredKeyRemover(inBlock: block)
                .map { L("The next \($0) removes it.") } ?? L("Delete the line from config.yaml.")
            return DoctorRow(
                id: "config.retired_key.\(index)", severity: .suggest, title: key.path,
                detail: L("No longer read since \(key.since)."), hint: hint)
        }
    }

    // MARK: - What the reader did not take as written

    /// Reads the profile's config.yaml whether or not it decodes: a skipped line can be why it
    /// does not. Nothing for a file that is missing or is not YAML.
    static func readerRows(profile: String, workspaceRoot: URL? = nil) -> [DoctorRow] {
        guard let url = try? ConfigService.configURL(for: profile, workspaceRoot: workspaceRoot),
              let text = try? ConfigLoader.readText(at: url),
              let document = try? YAMLCodec.decode(text),
              let root = try? ConfigLoader.rawMapping(fromYAML: text)
        else { return [] }
        return parseNoteRows(document.parseNotes) + fileReadBooleanRows(root)
    }

    private static let parseNoteCap = 20

    /// One warning per line the reader did not take as written, titled with its line number.
    static func parseNoteRows(_ notes: [YAMLCodec.ParseNote]) -> [DoctorRow] {
        var rows = notes.prefix(parseNoteCap).enumerated().map { index, note in
            DoctorRow(
                id: "config.parse_note.\(index)", severity: .warn,
                title: L("config.yaml line \(note.line)"),
                detail: note.detail.prefix(1).uppercased() + note.detail.dropFirst() + ".",
                hint: parseNoteHint(note.kind)
            )
        }
        if notes.count > parseNoteCap {
            let more = notes.count - parseNoteCap
            rows.append(DoctorRow(
                id: "config.parse_note.more", severity: .warn,
                title: L("More lines the app did not read as written"),
                detail: more == 1
                    ? L("1 more line in config.yaml was not read as written.")
                    : L("\(more) more lines in config.yaml were not read as written."),
                hint: L("Fix the lines above, then run the check again to see the rest.")
            ))
        }
        return rows
    }

    private static func parseNoteHint(_ kind: YAMLCodec.ParseNote.Kind) -> String {
        switch kind {
        case .indentation: L("Line it up with the other keys of its block.")
        case .noKey: L("Write it as key: value, or remove it.")
        case .tab: L("Replace the tab with spaces.")
        case .duplicateKey: L("Remove one of the two lines.")
        case .blockScalar: L("Put the value on the same line, in quotes.")
        case .orphanItems: L("Put the list under the key it belongs to, or remove it.")
        case .unclosedFlow: L("Close it on the same line, or put one item per line under the key.")
        case .secondDocument: L("Remove the --- line; config.yaml holds one document.")
        case .nestingTooDeep: L("Flatten it; no setting is nested that deep.")
        }
    }

    /// true/false keys the decoder does not model, and `html.with_workbook`,
    /// `output.csv_folder`, `output.latest_copy`, `notify.heartbeat`, `protect.backup_on_synced_storage`,
    /// `backup.pro_on_synced_storage`, `jamf_cli.keep_account_names` and
    /// `devices.exclude_unmanaged`, which it reads as off
    /// for any other value instead of failing the decode.
    /// `output.allow_absolute_paths` also takes yes, on and 1 (`WorkspacePaths.optIn`); the
    /// others take only true and false.
    static func fileReadBooleanRows(_ root: [String: Any]) -> [DoctorRow] {
        var rows: [DoctorRow] = []
        if let value = typedNonBoolean(at: ["output", "allow_absolute_paths"], in: root) {
            switch WorkspacePaths.optIn(value) {
            case true?:
                rows.append(DoctorRow(
                    id: "config.value.output.allow_absolute_paths", severity: .suggest,
                    title: "output.allow_absolute_paths",
                    detail: L("\(typedText(value)) opts in, as true does."),
                    hint: L("Write true: the rest of config.yaml reads only true and false.")))
            case false?: break
            case nil: rows.append(readsAsFalseRow("output.allow_absolute_paths", value))
            }
        }
        // A `backup:` that is not a block of settings reads as an explicit no.
        if let value = ConfigLoader.rawValue(at: ["backup"], in: root),
           !(value is NSNull), !(value is [String: Any]) {
            rows.append(DoctorRow(
                id: "config.value.backup", severity: .warn, title: "backup",
                detail: L("\((value as? Bool).map { "\($0)" } ?? typedText(value)) is not a block of settings, so the app reads backup.pro_on_synced_storage as false."),
                hint: L("Write backup: with pro_on_synced_storage: true or false under it.")))
        }
        let switches = [
            ["html", "track_history"], ["html", "with_workbook"], ["output", "csv_folder"],
            ["output", "latest_copy"], ["notify", "heartbeat"],
            ["protect", "backup_on_synced_storage"], ["backup", "pro_on_synced_storage"],
            ["jamf_cli", "keep_account_names"], ["devices", "exclude_unmanaged"],
        ]
        for path in switches {
            if let value = typedNonBoolean(at: path, in: root) {
                rows.append(readsAsFalseRow(path.joined(separator: "."), value))
            }
        }
        return rows
    }

    /// The value at `path` unless it is absent, null, true or false.
    private static func typedNonBoolean(at path: [String], in root: [String: Any]) -> Any? {
        guard let value = ConfigLoader.rawValue(at: path, in: root),
              !(value is NSNull), !(value is Bool) else { return nil }
        return value
    }

    private static func typedText(_ value: Any) -> String {
        ((value as? String) ?? (value as? Int).map { String($0) })
            .map { "\"\(ConfigSchema.displayText($0))\"" } ?? L("This value")
    }

    private static func readsAsFalseRow(_ keyPath: String, _ value: Any) -> DoctorRow {
        DoctorRow(
            id: "config.value.\(keyPath)", severity: .warn, title: keyPath,
            detail: L("\(typedText(value)) is not true or false, so the app reads it as false."),
            hint: L("Write true or false.")
        )
    }

    // MARK: - Security policy (hand-typed values)

    /// Reads what the workspace's `security_policy:` block says that the app did not use as
    /// written. Warnings only: a typo must not turn a healthy scheduled run red.
    static func securityPolicyRows(profile: String, config: ReportConfig) -> [DoctorRow] {
        let policy = config.resolvedSecurityPolicy
        let hardware = (try? WorkspacePaths.dataDir(for: profile))
            .map { HardwareEncryption.index(dataDir: $0, for: policy) } ?? [:]
        return securityPolicyRows(
            issues: SecurityPolicyConfigLoader.issues(profile: profile),
            policy: policy, hardware: hardware)
            + edrAgentRows(policy: policy, agents: config.securityAgents ?? [])
            + scoreFactorRows(config: config)
    }

    /// Listed score factors the score cannot count: an agent no `security_agents` entry names,
    /// a baseline `compliance.baselines` does not have (or mSCP with no baseline), and an empty
    /// list, which scores nothing. A control set to `ignore` is left out by the policy, not
    /// by a mistake, so it is not named.
    static func scoreFactorRows(config: ReportConfig) -> [DoctorRow] {
        let policy = config.resolvedSecurityPolicy
        guard let listed = policy.scoreFactors else { return [] }
        let path = SecurityPolicyConfigLoader.factorsPath
        guard !listed.isEmpty else {
            return [DoctorRow(
                id: "security_policy.score_factors.empty", severity: .warn, title: path,
                detail: L("The list is empty, so the security score counts nothing."),
                hint: "Add factors in Config > Scoring, or remove the key to use the defaults.")]
        }
        let kept = Set(config.resolvedScoreFactors.map(\.key))
        return listed.filter { $0.kind.control == nil && !kept.contains($0.key) }
            .enumerated().map { index, factor in
                let name = ConfigSchema.displayText(factor.target ?? "")
                let detail = factor.kind == .agent
                    ? L("\"\(name)\" matches no security_agents entry, so it is not scored.")
                    : factor.target == nil
                        ? L("No compliance.baselines entry is configured, so mSCP is not scored.")
                        : L("\"\(name)\" matches no compliance.baselines entry, so it is not scored.")
                return DoctorRow(
                    id: "security_policy.score_factors.unmatched.\(index)", severity: .warn,
                    title: path, detail: detail,
                    hint: L("Write the name exactly as configured, or remove the factor in Config > Scoring."))
            }
    }

    /// `security_policy.edr_agent` names an agent the score would count as EDR; a name that
    /// matches no `security_agents` entry leaves the first agent counting.
    static func edrAgentRows(
        policy: SecurityControlPolicy, agents: [SecurityAgentConfig]
    ) -> [DoctorRow] {
        guard let chosen = policy.edrAgent,
              SecurityScoreInputs.edrAgent(among: agents, chosen: chosen)?.name
                  .trimmingCharacters(in: .whitespacesAndNewlines)
                  .caseInsensitiveCompare(chosen) != .orderedSame
        else { return [] }
        let counted = SecurityScoreInputs.edrAgent(among: agents, chosen: nil)?.name
        return [DoctorRow(
            id: "security_policy.edr_agent", severity: .warn,
            title: SecurityPolicyConfigLoader.edrAgentPath,
            detail: L("\"\(ConfigSchema.displayText(chosen))\" matches no security_agents entry, so ")
                + (counted.map { L("\"\(ConfigSchema.displayText($0))\" counts as the EDR agent") }
                    ?? L("no agent counts as the EDR agent"))
                + ".",
            hint: L("Write the agent's name exactly as under security_agents, or pick it in Config > Scoring.")
        )]
    }

    /// One warning per value the app did not use as written, titled with its key path, plus
    /// one when the hardware rule is set but no Mac has hardware facts yet (the value is valid,
    /// so it is no issue). A key the app does not read (an empty `used`) is left to
    /// `unknownKeyRows`, so it is reported once.
    static func securityPolicyRows(
        issues: [SecurityPolicyIssue], policy: SecurityControlPolicy, hardware: [String: Bool]
    ) -> [DoctorRow] {
        var rows = issues.filter { !$0.used.isEmpty }.enumerated().map { index, issue in
            DoctorRow(
                id: "security_policy.issue.\(index)", severity: .warn, title: issue.keyPath,
                detail: securityPolicyDetail(issue), hint: securityPolicyHint(issue)
            )
        }
        if policy.usesHardwareRule, hardware.isEmpty {
            rows.append(DoctorRow(
                id: "security_policy.hardware_facts", severity: .warn,
                title: "security_policy.filevault_off_hardware_encrypted",
                detail: L("No hardware information yet — the rule applies after an inventory collect. Until then FileVault off counts at the FileVault level."),
                hint: L("Run a collect for this profile.")
            ))
        }
        return rows
    }

    private static func securityPolicyDetail(_ issue: SecurityPolicyIssue) -> String {
        if issue.keyPath == SecurityPolicyConfigLoader.edrAgentPath {
            return L("Expected the name of a security agent, found \"\(issue.value)\" — using \(issue.used)")
        }
        if SecurityPolicyConfigLoader.blockKeyPaths.contains(issue.keyPath) {
            return L("Expected a block of settings, found \"\(issue.value)\" — using \(issue.used)")
        }
        if SecurityPolicyConfigLoader.isFactorPath(issue.keyPath) {
            return issue.value.isEmpty
                ? L("This entry is \(issue.used)") : "\"\(issue.value)\" — \(issue.used)"
        }
        if SecurityPolicyConfigLoader.isVocabularyPath(issue.keyPath) {
            return securityVocabularyDetail(issue)
        }
        return L("\"\(issue.value)\" is not fail, warning or ignore — using \(issue.used)")
    }

    private static func securityVocabularyDetail(_ issue: SecurityPolicyIssue) -> String {
        let list = issue.keyPath.hasPrefix(SecurityPolicyConfigLoader.onValuesPath)
            ? "on_values" : "off_values"
        if issue.used == SecurityPolicyConfigLoader.vocabularyReadAsOff {
            return L("\"\(issue.value)\" is listed in both on_values and off_values — reading it as off")
        }
        if issue.value.isEmpty { return L("An empty value in \(list) is skipped") }
        return L("\"\(issue.value)\" in \(list) is not text — skipped")
    }

    private static func securityPolicyHint(_ issue: SecurityPolicyIssue) -> String {
        if issue.keyPath == SecurityPolicyConfigLoader.edrAgentPath {
            return L("Write the agent's name as text, or remove the line.")
        }
        if SecurityPolicyConfigLoader.blockKeyPaths.contains(issue.keyPath) {
            return L("Write it as indented key: value lines in config.yaml, or remove it.")
        }
        if SecurityPolicyConfigLoader.isFactorPath(issue.keyPath) {
            return L("Fix the entry in config.yaml, or edit the factors in Config > Scoring.")
        }
        if SecurityPolicyConfigLoader.isVocabularyPath(issue.keyPath) {
            return issue.used == SecurityPolicyConfigLoader.vocabularyReadAsOff
                ? L("Remove it from on_values, or from off_values, in config.yaml.")
                : L("Write each value as text, such as \"Pass\" (quote a number), or remove it.")
        }
        return L("Set it to fail, warning or ignore in config.yaml, or remove the line.")
    }

    private static func nonEmpty(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespaces) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - Data-accuracy family (checks 1–4)

extension ConfigDoctorService {

    // MARK: Pure inputs (test seam)

    /// Everything the accuracy checks need, already loaded off `evaluate`'s path so
    /// the pure seam never touches disk. Any field may be nil/empty — each check
    /// degrades to a single info row or no row rather than failing the doctor.
    struct AccuracyInputs: Sendable {
        /// Device count from the newest `computers` snapshot; nil when absent.
        var computersCount: Int?
        /// Newest decodable `ea-results` rows; nil when absent/undecodable.
        var eaRows: [EAResultRow]?
        /// Coverage drift outcome between the two newest ea-results days; nil
        /// when the caller never gathered a data dir to check (e.g. tests that
        /// don't exercise this check at all). When gathered, distinguishes a
        /// computed drift (possibly empty/stable) from insufficient data.
        var coverageDrift: EAParseHealthService.CoverageDriftOutcome?
    }

    /// One warn row while the persisted collect verdict says the login sees only some sites.
    static func siteScopeRows(profile: String) -> [DoctorRow] {
        siteScopeRows(SiteScope.persisted(profile: profile))
    }

    static func siteScopeRows(_ scope: SiteScope) -> [DoctorRow] {
        guard case .limited(let computers, let mobile) = scope else { return [] }
        let summary = [
            computers.map {
                $0.total == 1 ? L("\($0.seen) of 1 managed computer")
                    : L("\($0.seen) of \($0.total) managed computers")
            },
            mobile.map {
                $0.total == 1 ? L("\($0.seen) of 1 managed mobile device")
                    : L("\($0.seen) of \($0.total) managed mobile devices")
            },
        ].compactMap { $0 }.joined(separator: ", ")
        return [DoctorRow(
            id: "accuracy.site_scope", severity: .warn,
            title: L("This login sees only part of Jamf Pro"),
            detail: summary,
            hint: L("""
                Collect with a Jamf Pro API client, which sees every site, \
                or treat these reports as one site's.
                """))]
    }

    // MARK: IO gather (real run)

    /// Load the on-disk inputs (decoding the ~13 MB ea-results snapshot ONCE and
    /// sharing it across checks 1/2/4), then evaluate the pure seam.
    static func accuracyRows(config: ReportConfig, profile: String) -> [DoctorRow] {
        let dataDir = try? WorkspacePaths.dataDir(for: profile)

        let inputs = AccuracyInputs(
            computersCount: loadComputersCount(dataDir: dataDir),
            eaRows: loadNewestEARows(dataDir: dataDir),
            coverageDrift: dataDir.map { EAParseHealthService.coverageDriftOutcome(dataDir: $0) }
        )
        return evaluateAccuracy(config: config, inputs: inputs)
    }

    /// Device count from the newest `computers` snapshot. Nil when the snapshot is
    /// absent or not a list.
    static func loadComputersCount(dataDir: URL?) -> Int? {
        guard let dataDir else { return nil }
        let dir = dataDir.appendingPathComponent("computers", isDirectory: true)
        guard let url = FileManager.newestSnapshotFile(in: dir),
              let data = BoundedFile.readLogged(url, inside: dataDir),
              let items = try? JSONSerialization.jsonObject(with: data.unwrappingResults) as? [Any]
        else { return nil }
        return items.count
    }

    /// Decode the newest `ea-results` snapshot ONCE. Nil when absent, undecodable or cut off.
    private static func loadNewestEARows(dataDir: URL?) -> [EAResultRow]? {
        guard let dataDir else { return nil }
        let dir = dataDir.appendingPathComponent("ea-results", isDirectory: true)
        guard let url = FileManager.newestSnapshotFile(in: dir),
              let data = BoundedFile.readLogged(url, inside: dataDir) else { return nil }
        let decoded = EAResultRow.decodeSnapshot(data)
        return EAResultRow.isSalvageReason(decoded.reason) ? nil : decoded.rows
    }

    // MARK: Pure evaluator

    /// Pure over already-loaded inputs. Emits the accuracy family in check order.
    /// Every check degrades gracefully — a missing input drops its rows, never an
    /// error that blocks the doctor.
    static func evaluateAccuracy(config: ReportConfig, inputs: AccuracyInputs) -> [DoctorRow] {
        var rows: [DoctorRow] = []
        rows += reconciliationRows(config: config, inputs: inputs)
        rows += parseHealthRows(config: config, inputs: inputs)
        rows += coverageDriftRows(inputs: inputs)
        rows += crossCheckRows(config: config, inputs: inputs)
        return rows
    }

    // MARK: Check 1 — cross-source device-count reconciliation

    private struct CountSource { let label: String; let count: Int }

    private static func reconciliationRows(
        config: ReportConfig,
        inputs: AccuracyInputs
    ) -> [DoctorRow] {
        var sources: [CountSource] = []
        if let computers = inputs.computersCount, computers > 0 {
            sources.append(CountSource(label: L("computers snapshot"), count: computers))
        }
        if let eaRows = inputs.eaRows {
            let ids = MSCPComplianceService.allDistinctDeviceIds(in: eaRows).count
            if ids > 0 { sources.append(CountSource(label: "ea-results", count: ids)) }
        }

        guard sources.count >= 2 else { return [] }  // < 2 comparable sources → skip

        if let divergent = firstDivergentPair(sources) {
            let (a, b) = divergent
            return [DoctorRow(
                id: "accuracy.reconciliation", severity: .warn,
                title: L("Device counts disagree"),
                detail: L("\(a.label) has \(a.count) devices but \(b.label) has \(b.count) (more than 10% apart)."),
                hint: L("Re-collect, or replace the stale export, so the sources agree.")
            )]
        }
        let summary = sources.map { "\($0.label) \($0.count)" }.joined(separator: ", ")
        return [DoctorRow(
            id: "accuracy.reconciliation", severity: .pass,
            title: L("Device counts agree"),
            detail: L("Within 10% across sources (\(summary))."), hint: nil
        )]
    }

    /// First pair (in source order) whose counts diverge by more than 10% of the
    /// larger count. Nil when every pair is within tolerance.
    private static func firstDivergentPair(
        _ sources: [CountSource]
    ) -> (CountSource, CountSource)? {
        for i in sources.indices {
            for j in sources.index(after: i)..<sources.endIndex {
                let a = sources[i], b = sources[j]
                let larger = Double(max(a.count, b.count))
                guard larger > 0 else { continue }
                if Double(abs(a.count - b.count)) / larger > 0.10 { return (a, b) }
            }
        }
        return nil
    }

    // MARK: Check 2 — per-column parse health

    private static func parseHealthRows(config: ReportConfig, inputs: AccuracyInputs) -> [DoctorRow] {
        // Each health carries its assessed type (nil = int-count) for hint wording.
        var healths: [(health: EAParseHealthService.ColumnHealth, type: CustomEAConfig.EAType?)] = []

        if let eaRows = inputs.eaRows {
            func values(of column: String) -> [String] {
                eaRows.filter { $0.eaName?.caseInsensitiveCompare(column) == .orderedSame }
                    .map { $0.value?.stringValue ?? "" }
            }
            // custom_eas assessed against their collected values.
            for ea in config.customEas ?? [] {
                let column = ea.column.trimmingCharacters(in: .whitespaces)
                let found = values(of: column)
                guard !column.isEmpty, !found.isEmpty else { continue }
                healths.append((EAParseHealthService.assess(
                    column: column, values: found, type: ea.type
                ), ea.type))
            }
            // compliance baselines assessed against the ea-results failure-count column.
            for baseline in config.compliance?.resolvedBaselines ?? [] {
                let column = baseline.failuresCountColumn.trimmingCharacters(in: .whitespaces)
                let found = values(of: column)
                guard !column.isEmpty, !found.isEmpty else { continue }
                healths.append((EAParseHealthService.assessIntCount(
                    column: column, values: found, maxValid: baseline.ruleCount
                ), nil))
            }
        }

        guard !healths.isEmpty else { return [] }

        var rows: [DoctorRow] = []
        var cleanCount = 0
        for entry in healths {
            guard let rate = entry.health.parseRate else { continue }  // no non-empty → skip
            if rate < 0.90 {
                rows.append(parseHealthWarnRow(entry.health, type: entry.type, rate: rate))
            } else {
                cleanCount += 1
            }
        }
        if cleanCount > 0 {
            rows.insert(DoctorRow(
                id: "accuracy.parse_health.ok", severity: .pass,
                title: L("Column values parse cleanly"),
                detail: (cleanCount == 1 ? L("\(cleanCount) column parse cleanly (≥90%).") : L("\(cleanCount) columns parse cleanly (≥90%).")),
                hint: nil
            ), at: 0)
        }
        return rows
    }

    private static func parseHealthWarnRow(
        _ health: EAParseHealthService.ColumnHealth,
        type: CustomEAConfig.EAType?,
        rate: Double
    ) -> DoctorRow {
        let pct = Int((rate * 100).rounded())
        var detail = L("Only \(pct)% of '\(ConfigSchema.displayText(health.column))' values parse (\(health.parseable) of \(health.nonEmpty)).")
        let topSkeleton = health.topUnparseable.first
        if let top = topSkeleton {
            detail = L("\(detail) Most common unparseable shape: \(top.skeleton) (\(top.count)).")
        }
        // A percentage EA whose worst skeleton is all-digits is usually a raw-count
        // column mis-typed by the scaffold (values >100 fail the 0–100 clamp).
        let looksLikeCounts = type == .percentage
            && topSkeleton?.skeleton.range(of: #"^9+$"#, options: .regularExpression) != nil
        let hint = looksLikeCounts
            ? L("Values look like raw counts — if this EA holds counts rather than percentages, change its type (percentage expects 0–100).")
            : L("Check the EA type or the source column — bad values become No Data.")
        return DoctorRow(
            id: "accuracy.parse_health.\(health.column)", idParts: [health.column],
            severity: .warn,
            title: L("Column parses poorly"),
            detail: detail,
            hint: hint
        )
    }

    // MARK: Check 3 — EA coverage drift

    private static let coverageDriftCap = 5

    private static func coverageDriftRows(inputs: AccuracyInputs) -> [DoctorRow] {
        guard let outcome = inputs.coverageDrift else { return [] }  // nothing gathered → skip
        let drift: [EAParseHealthService.CoverageDrift]
        switch outcome {
        case .insufficientData(let reason):
            // Absence of a comparable pair of days is NOT the same as "stable" —
            // surface it distinctly rather than rendering the green OK row.
            return [DoctorRow(
                id: "accuracy.coverage_drift.unavailable", severity: .suggest,
                title: L("EA coverage drift unavailable"),
                detail: reason + ".",
                hint: L("Collect ea-results on two different days to enable this check.")
            )]
        case .computed(let computedDrift):
            drift = computedDrift
        }
        let drops = drift.filter { $0.deltaPP <= -15 }
        guard !drops.isEmpty else {
            return [DoctorRow(
                id: "accuracy.coverage_drift.ok", severity: .pass,
                title: L("EA coverage stable"),
                detail: L("No EA lost more than 15 points of coverage since the prior snapshot."),
                hint: nil
            )]
        }
        var rows: [DoctorRow] = drops.prefix(coverageDriftCap).map { drop in
            let delta = Int(drop.deltaPP.rounded())
            return DoctorRow(
                id: "accuracy.coverage_drift.\(drop.eaName)", idParts: [drop.eaName],
                severity: .warn,
                title: L("EA coverage dropped"),
                detail: L("'\(ConfigSchema.displayText(drop.eaName))' coverage fell \(delta) points (\(Int(PercentFormat.whole.rounded(drop.previousPct)))% → \(Int(PercentFormat.whole.rounded(drop.currentPct)))%)."),
                hint: L("Confirm the EA still populates — a drop can silently thin a report.")
            )
        }
        if drops.count > coverageDriftCap {
            let more = drops.count - coverageDriftCap
            rows.append(DoctorRow(
                id: "accuracy.coverage_drift.more", severity: .warn,
                title: L("More EAs dropped coverage"),
                detail: (more == 1 ? L("+\(more) more EA dropped over 15 points.") : L("+\(more) more EAs dropped over 15 points.")),
                hint: L("Review the ea-results snapshot for a broader collection failure.")
            ))
        }
        return rows
    }

    // MARK: Check 4 — mSCP count-vs-list cross-check

    private static func crossCheckRows(config: ReportConfig, inputs: AccuracyInputs) -> [DoctorRow] {
        guard let eaRows = inputs.eaRows else { return [] }
        let baselines = config.compliance?.resolvedBaselines ?? []
        let results = MSCPComplianceService.crossCheck(rows: eaRows, baselines: baselines)
        guard !results.isEmpty else { return [] }  // no list columns configured → skip
        let labels = MetricLabelInputs.baselineLabels(names: baselines.map(\.name))

        return results.compactMap { result in
            let shown = labels[result.baselineName]
                ?? ConfigSchema.displayText(result.baselineName)
            guard let rate = result.disagreementRate else {
                // Both columns configured but no device had both rows → nothing to
                // compare; surface as a benign OK rather than a false alarm.
                return DoctorRow(
                    id: "accuracy.cross_check.\(result.baselineName)", idParts: [result.baselineName],
                    severity: .pass,
                    title: L("Baseline count vs list: \(shown)"),
                    detail: L("No devices had both a count and a list value to compare."),
                    hint: nil
                )
            }
            if rate > 0.05 {
                let pct = Int((rate * 100).rounded())
                return DoctorRow(
                    id: "accuracy.cross_check.\(result.baselineName)", idParts: [result.baselineName],
                    severity: .warn,
                    title: L("Baseline count vs list disagree: \(shown)"),
                    detail: L("\(pct)% of \(result.devicesCompared) compared devices have a failure count that doesn't match their failure list length."),
                    hint: L("One EA is out of date — re-run the mSCP audit so both agree.")
                )
            }
            return DoctorRow(
                id: "accuracy.cross_check.\(result.baselineName)", idParts: [result.baselineName],
                    severity: .pass,
                title: L("Baseline count vs list agree: \(shown)"),
                detail: L("Count and list agree on \(result.devicesCompared) compared devices."),
                hint: nil
            )
        }
    }
}

// MARK: - Cloud-storage family

/// Inputs for the cloud-storage and shared-workspace checks.
///
/// Split out so every rule below is exercisable without a real synced volume,
/// a second Mac, or a mounted share.
struct CloudStorageInputs: Sendable {
    let workspaceRoot: URL
    let rootValidation: WorkspaceRootStore.Validation
    let rootIsCustom: Bool
    let workspace: URL?
    let outputDir: URL?
    let archiveDir: URL?
    let backupsDir: URL?
    /// Sync-conflict filenames found in the workspace (sampled, not exhaustive).
    let conflictCopies: [String]
    /// Whether multi-machine coordination is active for this workspace.
    let coordinationEnabled: Bool
    /// True when `shared_workspace.enabled` was set explicitly rather than
    /// inferred from the volume. Changes the advice: an explicit `false` on a
    /// synced volume is a deliberate (and risky) choice, not an oversight.
    let coordinationExplicit: Bool
    let minCollectInterval: TimeInterval
    let otherHosts: [SharedWorkspace.HostActivity]
    let claim: SharedWorkspace.Claim?
    let now: Date
    /// Why a folder counts as shared with other Macs. Path-only by default so the rules stay pure;
    /// the gather passes `CloudStorage.sharedStorage`, which also finds iCloud Desktop & Documents,
    /// a network volume and a sync tool's marker folder.
    var sharedStorageOf: @Sendable (URL) -> CloudStorage.SharedStorage? = {
        CloudStorage.provider(for: $0).map { .provider($0) }
    }
    /// The volume's own `volumeIsLocal` value; nil when it cannot be asked.
    var volumeIsLocalOf: @Sendable (URL) -> Bool? = CloudStorage.isOnLocalVolume
}

extension ConfigDoctorService {

    /// Pure rules for the "Cloud storage" family.
    ///
    /// 2.7.0 changed what these rules are for. Previously a synced workspace
    /// was simply wrong and every row said so. Hosting the workspace on a team
    /// folder is now supported, so the rows describe **which shape is in
    /// effect**, whether the coordination that makes the shape safe is switched
    /// on, and what specifically remains the operator's responsibility. A row
    /// only warns when there is a real exposure, not merely because a sync
    /// provider is involved.
    static func evaluateCloudStorage(_ inputs: CloudStorageInputs) -> [DoctorRow] {
        rootRows(inputs)
            + workspaceShapeRows(inputs)
            + coordinationRows(inputs)
            + publishTargetRows(inputs)
            + conflictRows(inputs)
    }

    // MARK: Workspace root

    private static func rootRows(_ inputs: CloudStorageInputs) -> [DoctorRow] {
        let path = inputs.workspaceRoot.path

        switch inputs.rootValidation {
        case .missing:
            return [DoctorRow(
                id: "cloud.root",
                severity: .fail,
                title: L("Workspace folder is not there"),
                detail: L("Nothing exists at \(path). On a synced folder this usually means the provider has not finished mounting, you are signed out of it, or the share was renamed. Until it returns, no profile can be read or written."),
                hint: L("Open the folder in Finder to confirm it mounts, then reopen the app. To go back to local storage, clear the folder in Settings › Workspace.")
            )]
        case .notADirectory:
            return [DoctorRow(
                id: "cloud.root",
                severity: .fail,
                title: L("Workspace path is a file"),
                detail: L("\(path) is a file, so no workspace can live there."),
                hint: L("Pick a folder in Settings › Workspace.")
            )]
        case .notWritable:
            return [DoctorRow(
                id: "cloud.root",
                severity: .fail,
                title: L("Workspace folder is read-only"),
                detail: L("\(path) cannot be written by your account. On a shared team folder this normally means you have been granted read access rather than edit access."),
                hint: L("Ask the folder's owner for edit permission, or point Settings › Workspace at a folder you can write to.")
            )]
        case .sensitiveLocation:
            return [DoctorRow(
                id: "cloud.root",
                severity: .fail,
                title: L("Workspace folder is in a reserved location"),
                detail: L("\(path) is a system directory or holds credentials, so it will not be used for fleet data."),
                hint: L("Pick a folder under your home directory or a synced team folder.")
            )]
        case .notOwned, .groupOrWorldWritable, .hasACL:
            return [DoctorRow(
                id: "cloud.root",
                severity: .fail,
                title: L("Workspace folder is open to other accounts"),
                detail: L("\(path): \(inputs.rootValidation.message ?? "") Device inventory and run logs kept here are exposed to them. The app keeps using this folder until the root is changed, and would refuse it as a new root."),
                hint: L("Fix the folder's owner or permissions, or point Settings › Workspace at a folder you own.")
            )]
        case .ok:
            guard inputs.rootIsCustom else { return ownershipUncheckedRows(inputs) }
            let storage = inputs.sharedStorageOf(inputs.workspaceRoot)
            let where_ = storage.map { L("on \($0.localizedName)") } ?? L("at a custom location")
            return [DoctorRow(
                id: "cloud.root",
                severity: .pass,
                title: L("Workspace is \(where_)"),
                detail: L("Profiles, history and reports are read from and written to \(path)."),
                hint: nil
            )] + ownershipUncheckedRows(inputs)
        }
    }

    /// The owner and permission checks are skipped on network and File Provider volumes, which
    /// report modes that say nothing about who can write, so say so instead of staying silent.
    private static func ownershipUncheckedRows(_ inputs: CloudStorageInputs) -> [DoctorRow] {
        let path = inputs.workspaceRoot.path
        guard WorkspaceRootStore.skipsOwnershipChecks(
            path, volumeIsLocal: inputs.volumeIsLocalOf) else { return [] }
        return [DoctorRow(
            id: "cloud.root_ownership_unchecked",
            severity: .warn,
            title: L("Workspace folder ownership is not checked on this volume"),
            detail: L("\(path) is on a network or synced volume, where the app cannot read who owns the folder or who can write to it. Device inventory and run logs kept here are exposed to any account that can write it."),
            hint: L("Make sure other accounts cannot write this folder, on the share or in the provider's sharing settings.")
        )]
    }

    // MARK: Workspace shape

    private static func workspaceShapeRows(_ inputs: CloudStorageInputs) -> [DoctorRow] {
        guard let workspace = inputs.workspace,
              let storage = inputs.sharedStorageOf(workspace) else { return [] }

        // The genuinely risky state: the folder syncs to other people's Macs
        // but nothing is coordinating writes to it.
        guard inputs.coordinationEnabled else {
            let why = inputs.coordinationExplicit
                ? L("shared_workspace.enabled is set to false, so coordination is switched off even though this folder syncs.")
                : L("Coordination could not be enabled automatically for this folder.")
            return [DoctorRow(
                id: "cloud.workspace",
                severity: .warn,
                title: L("Shared folder with coordination off"),
                detail: L("\(why) If a second Mac points at this folder, both will collect the same day's inventory, each will report success for work the other did, and neither will wait for the other to finish writing."),
                hint: L("Set shared_workspace.enabled: true in config.yaml — or leave it unset so it turns on by itself — unless you are certain this Mac is the only writer.")
            )]
        }

        return [DoctorRow(
            id: "cloud.workspace",
            severity: .pass,
            title: L("Shared workspace on \(storage.localizedName)"),
            detail: L("Several Macs can report against these tenants and build one shared history. \(collectSpacing(inputs.minCollectInterval)) Each run is announced with a short claim so two machines do not collect at once."),
            hint: nil
        )] + privacyRow(storage: storage)
    }

    /// Phrase the configured spacing as the number an operator set, not the key
    /// name — zero is a real choice here and reads very differently.
    private static func collectSpacing(_ interval: TimeInterval) -> String {
        guard interval > 0 else {
            return L("Freshness checks are off, so every Mac collects on its own schedule.")
        }
        let hours = Int(interval / 3600)
        return (hours == 1 ? L("A scheduled collect stands down if another Mac collected in the last \(hours) hour.") : L("A scheduled collect stands down if another Mac collected in the last \(hours) hours."))
    }

    /// Always paired with an enabled shared workspace. Coordination solves
    /// collisions; it does nothing about who can read the folder, and that is
    /// the part an operator has to decide deliberately.
    private static func privacyRow(storage: CloudStorage.SharedStorage) -> [DoctorRow] {
        [DoctorRow(
            id: "cloud.privacy",
            severity: .suggest,
            title: L("Everyone with folder access can read raw fleet data"),
            detail: L("Raw snapshots under jamf-cli-data/ and the files in automation/logs/ hold device serials, usernames and email addresses in clear text, and config.yaml holds any webhook URL you have configured. \(storage.localizedName) shares those with everyone the folder is shared with; the file permissions this Mac sets are not carried across."),
            hint: L("Confirm the folder is shared only with people cleared to see device-level inventory. To share findings more widely, keep the workspace private and point output.output_dir at a second, wider folder so only finished reports are published.")
        )]
    }

    // MARK: Multi-machine coordination

    private static func coordinationRows(_ inputs: CloudStorageInputs) -> [DoctorRow] {
        guard inputs.coordinationEnabled else { return [] }
        var rows: [DoctorRow] = []

        rows += peerRows(inputs)
        rows += claimRows(inputs)
        rows += clockSkewRows(inputs)
        return rows
    }

    private static func peerRows(_ inputs: CloudStorageInputs) -> [DoctorRow] {
        guard !inputs.otherHosts.isEmpty else {
            return [DoctorRow(
                id: "cloud.peers",
                severity: .pass,
                title: L("This Mac is the only one writing here"),
                detail: L("No other machine has recorded a run in this workspace. Coordination is armed and will engage as soon as one does."),
                hint: nil
            )]
        }

        let named = inputs.otherHosts
            .sorted { ($0.lastCollectAt ?? .distantPast) > ($1.lastCollectAt ?? .distantPast) }
            .prefix(4)
            .map { activity -> String in
                guard let at = activity.lastCollectAt else {
                    return L("\(activity.host.display) (no collect recorded)")
                }
                let age = Localization.approximateAge(since: at, now: inputs.now)
                return L("\(activity.host.display) \(age)")
            }
            .joined(separator: ", ")
        let lastCollects = inputs.otherHosts.count > 4
            ? L("Last collects: \(named) (+\(inputs.otherHosts.count - 4) more).")
            : L("Last collects: \(named).")

        // A mixed-version fleet is worth naming: an older build writing here
        // predates the ordering and pruning guards this one relies on.
        let versions = Set(inputs.otherHosts.map {
            SharedWorkspace.displayVersion($0.appVersion)
        })
            .subtracting([SharedWorkspace.appVersion])
        let mismatched = versions.subtracting(["unknown"]).sorted()

        var rows = [DoctorRow(
            id: "cloud.peers",
            severity: .pass,
            title: L("\(inputs.otherHosts.count) other Mac(s) share this workspace"),
            detail: lastCollects,
            hint: nil,
            names: inputs.otherHosts.map(\.host.display)
        )]

        if !mismatched.isEmpty {
            rows.append(DoctorRow(
                id: "cloud.peerversions",
                severity: .warn,
                title: L("Other Macs are running different app versions"),
                detail: L("This Mac runs \(SharedWorkspace.appVersion); others report \(Localization.joined(mismatched)). Versions before 2.7.0 order snapshots by modification date, which a sync provider rewrites, and prune backups without checking whose they are."),
                hint: L("Update every Mac writing to this folder to the same version before relying on the shared history.")
            ))
        }
        return rows
    }

    private static func claimRows(_ inputs: CloudStorageInputs) -> [DoctorRow] {
        guard let claim = inputs.claim else { return [] }
        if claim.host.id == SharedWorkspace.currentHost.id { return [] }

        if claim.isExpired(at: inputs.now) {
            return [DoctorRow(
                id: "cloud.claim",
                severity: .suggest,
                title: L("Stale claim left by \(claim.host.display)"),
                // A renewal rewrites `startedAt`, so its age is the last write's, not the run's.
                detail: L("The claim \(claim.host.display) holds for \(claim.operation) was last written \(Localization.approximateAge(since: claim.startedAt, now: inputs.now)) and is still there, usually because that Mac slept or was shut down mid-run. It has expired, so the next run here takes it over automatically."),
                hint: nil,
                names: [claim.host.display]
            )]
        }

        return [DoctorRow(
            id: "cloud.claim",
            severity: .pass,
            title: L("\(claim.host.display) is running \(claim.operation)"),
            detail: L("Its claim expires \(Localization.approximateAge(until: claim.expiresAt, now: inputs.now)). Scheduled runs on this Mac will stand down until then; Refresh still works and will say it is running alongside."),
            hint: nil,
            names: [claim.host.display]
        )]
    }

    /// Every coordination decision compares timestamps written by different
    /// machines, so a badly-set clock is not cosmetic here — it decides whether
    /// a collect is skipped as recent or treated as overdue.
    private static func clockSkewRows(_ inputs: CloudStorageInputs) -> [DoctorRow] {
        let tolerance = SharedWorkspace.clockSkewTolerance
        let ahead = inputs.otherHosts.compactMap { activity -> (String, Date)? in
            guard let at = activity.lastCollectAt,
                  at.timeIntervalSince(inputs.now) > tolerance else { return nil }
            return (activity.host.display, at)
        }
        guard !ahead.isEmpty else { return [] }

        let names = ahead.map(\.0).joined(separator: ", ")
        return [DoctorRow(
            id: "cloud.clockskew",
            severity: .warn,
            title: L("Another Mac's clock is ahead of this one"),
            detail: L("\(names) recorded a collect dated in the future relative to this Mac. Freshness checks compare these timestamps, so this Mac may keep standing down for a collect that has not actually happened recently."),
            hint: L("Turn on Set date and time automatically in System Settings › General › Date & Time on every Mac sharing this folder."),
            names: ahead.map(\.0)
        )]
    }

    // MARK: Publish targets

    private static func publishTargetRows(_ inputs: CloudStorageInputs) -> [DoctorRow] {
        var rows: [DoctorRow] = []
        let workspaceStorage = inputs.workspace.flatMap(inputs.sharedStorageOf)
        let outputStorage = inputs.outputDir.flatMap(inputs.sharedStorageOf)
        let archiveStorage = inputs.archiveDir.flatMap(inputs.sharedStorageOf)

        if workspaceStorage == nil, let storage = outputStorage {
            rows.append(DoctorRow(
                id: "cloud.output",
                severity: .pass,
                title: L("Reports publish to \(storage.localizedName)"),
                detail: L("Generated reports are written to \(storage.localizedName) while the workspace stays on local disk — the narrowest way to share output, since only finished reports leave this Mac."),
                hint: nil
            ))
        }

        if workspaceStorage == nil, outputStorage == nil, let storage = archiveStorage {
            rows.append(DoctorRow(
                id: "cloud.archive",
                severity: .warn,
                title: L("Report archive is on \(storage.localizedName), reports are not"),
                detail: L("output.archive_dir points at \(storage.localizedName) but output.output_dir does not, so rotated reports leave the machine while current ones stay behind — the opposite of what most people intend."),
                hint: L("Point output.output_dir at the shared folder too, or set archive_dir back to a local path.")
            ))
        }

        if workspaceStorage != nil || inputs.backupsDir.flatMap(inputs.sharedStorageOf) != nil {
            rows.append(DoctorRow(
                id: "cloud.backups",
                severity: .suggest,
                title: L("Only this Mac's backups are pruned here"),
                detail: L("Retention on a shared folder applies to backups this Mac made — each one records which machine produced it. Another Mac's backups, and any made before ownership was recorded, are left alone rather than counted against this machine's retention budget."),
                hint: L("Backups from other Macs, and any predating this version, need removing by hand or by running each machine at least once so it prunes its own.")
            ))
        }
        return rows
    }

    // MARK: Conflict copies

    private static let conflictOwner = try! NSRegularExpression(
        pattern: #"(?<=\()(?:[^()]|\([^()]*\))+?(?=['\u2019]s conflicted copy)"#,
        options: .caseInsensitive)

    /// The Macs Dropbox names in a conflict copy (`name (Fabrikam Mac's conflicted copy …).json`),
    /// one for each marker: a copy that conflicted again holds two. The other providers' markers
    /// carry no name that is told apart from the file's own. A Mac named `Avas-Studio (2)` holds
    /// one level of parentheses, and the marker's case is the provider's, as
    /// `CloudStorage.isLikelySyncConflict` reads it.
    static func conflictCopyOwners(_ file: String) -> [String] {
        conflictOwner.matches(in: file, range: NSRange(file.startIndex..., in: file)).compactMap {
            Range($0.range, in: file).map { String(file[$0]) }
        }
    }

    private static func conflictRows(_ inputs: CloudStorageInputs) -> [DoctorRow] {
        guard !inputs.conflictCopies.isEmpty else { return [] }
        let sample = inputs.conflictCopies.prefix(3).joined(separator: ", ")

        // With coordination on, conflict copies are expected background noise
        // from overlapping runs rather than evidence of an unknown writer.
        let severity: DoctorSeverity = inputs.coordinationEnabled ? .suggest : .warn
        let cause = inputs.coordinationEnabled
            ? L("Two Macs wrote the same file closely enough that the provider kept both copies. They are ignored when reading data, so no report is built from them.")
            : L("A sync provider created these when two machines wrote the same file. They are ignored when reading data, but their presence means something other than this Mac is writing here.")
        let hint = inputs.coordinationEnabled
            ? L("Safe to delete. If they keep appearing, raise shared_workspace.min_collect_interval_hours so runs overlap less often.")
            : L("Delete the duplicates, then either turn on shared_workspace.enabled or make sure only one Mac writes to this folder.")

        return [DoctorRow(
            id: "cloud.conflicts",
            severity: severity,
            title: L("\(inputs.conflictCopies.count) sync-conflict file(s) in the workspace"),
            detail: inputs.conflictCopies.count > 3
                ? L("Files such as \(sample) (+\(inputs.conflictCopies.count - 3) more). \(cause)")
                : L("Files such as \(sample). \(cause)"),
            hint: hint,
            names: inputs.conflictCopies.flatMap(Self.conflictCopyOwners)
        )]
    }

    // MARK: IO gather

    /// Resolve the cloud-storage inputs for a profile. Path resolution failures
    /// are non-fatal — a workspace whose `output_dir` is rejected has bigger
    /// problems, already reported by other families.
    static func cloudStorageInputs(profile: String, config: ReportConfig? = nil)
        -> CloudStorageInputs {
        let root = ProfileService.workspacesRoot()
        let workspace = ProfileService.workspaceURL(for: profile)
        let scanRoots = [
            workspace?.appendingPathComponent("snapshots/summaries", isDirectory: true),
            workspace?.appendingPathComponent("automation", isDirectory: true),
            try? WorkspacePaths.outputDir(for: profile),
            // `output.latest_copy` writes the same names from every Mac that runs.
            (try? WorkspacePaths.outputDir(for: profile))?
                .appendingPathComponent(WorkspacePaths.latestFolderName, isDirectory: true),
        ].compactMap { $0 }
        let conflicts = scanRoots.flatMap { CloudStorage.conflictCopies(in: $0) }

        let shared = config?.sharedWorkspace ?? SharedWorkspaceConfig()
        // The coordination gate's own rule, so network volumes and sync markers count too.
        let coordinating = workspace.map {
            SharedWorkspace.isEffectivelyShared(workspace: $0, config: config?.sharedWorkspace)
        } ?? shared.isEnabled(workspaceIsSynced: false)

        return CloudStorageInputs(
            workspaceRoot: root,
            rootValidation: WorkspaceRootStore.validate(root),
            rootIsCustom: WorkspaceRootStore.isCustomised(),
            workspace: workspace,
            outputDir: try? WorkspacePaths.outputDir(for: profile),
            archiveDir: try? WorkspacePaths.archiveDir(for: profile),
            backupsDir: workspace?.appendingPathComponent("backups", isDirectory: true),
            conflictCopies: conflicts,
            coordinationEnabled: coordinating,
            coordinationExplicit: shared.enabled != nil,
            minCollectInterval: shared.minCollectInterval,
            otherHosts: coordinating ? SharedWorkspace.otherHosts(profile: profile) : [],
            claim: coordinating ? SharedWorkspace.readClaim(profile: profile) : nil,
            now: Date(),
            sharedStorageOf: { CloudStorage.sharedStorage(for: $0) }
        )
    }
}

// MARK: - Workspace continuity

/// Inputs for the "did I lose my history?" family. Every other family reports a
/// workspace that is *broken*; this one reports a workspace that is healthy but
/// not the one the operator expected — the state after moving the workspace to a
/// shared folder, where nothing is wrong and everything looks empty.
struct WorkspaceContinuityInputs: Sendable, Equatable {
    /// One candidate workspace found outside the active root.
    struct Elsewhere: Sendable, Equatable {
        let profile: String
        let root: URL
        let summaryCount: Int
    }

    /// Where this profile's history currently lives, and how much of it there is.
    let activeRoot: URL
    let activeSummaryCount: Int
    /// True when the root came from the stored preference rather than the default.
    let rootIsCustom: Bool
    /// True when config.yaml carries operator-authored content — custom EAs,
    /// security agents or compliance baselines. A scaffold-fresh file has none.
    let configIsCustomised: Bool
    /// Workspaces for the same profile found under other roots, richest first.
    let elsewhere: [Elsewhere]
}

extension ConfigDoctorService {

    /// Two checks that fire on a *valid* workspace:
    ///
    /// 1. history for this profile exists somewhere else with more of it, which
    ///    is what a workspace move looks like from the inside;
    /// 2. this workspace is new, so settings are defaults and nothing was lost.
    ///
    /// Both are `.suggest`: nothing is broken, and only `.fail` rows reach the run
    /// log, so neither can turn a healthy scheduled run red.
    static func evaluateWorkspaceContinuity(_ inputs: WorkspaceContinuityInputs) -> [DoctorRow] {
        var rows: [DoctorRow] = []

        // 1 — richer history elsewhere. Only worth saying when the other copy has
        // strictly more, otherwise a stale leftover folder nags forever.
        if let best = inputs.elsewhere.max(by: { $0.summaryCount < $1.summaryCount }),
           best.summaryCount > inputs.activeSummaryCount {
            rows.append(DoctorRow(
                id: "continuity.history-elsewhere",
                severity: .suggest,
                title: L("More history for this profile exists in another folder"),
                detail: (inputs.activeSummaryCount == 1 ? L("This workspace has \(inputs.activeSummaryCount) daily summary; \(ConfigSchema.displayText(best.root.path)) has \(best.summaryCount). Trends and every period-over-period figure read only the folder in use, so the older history is not lost — it is simply not being read.") : L("This workspace has \(inputs.activeSummaryCount) daily summaries; \(ConfigSchema.displayText(best.root.path)) has \(best.summaryCount). Trends and every period-over-period figure read only the folder in use, so the older history is not lost — it is simply not being read.")),
                hint: L("To use it, point Settings › Workspace at that folder, or copy its snapshots/summaries into this workspace.")
            ))
        }

        // 2 — a fresh workspace. Deliberately silent once real history exists, and
        // silent when the config is customised: an operator who has configured EAs
        // knows where they are.
        if inputs.activeSummaryCount == 0 && !inputs.configIsCustomised {
            let moved = inputs.rootIsCustom
                ? L("This is a new workspace at a folder you chose")
                : L("This is a new workspace")
            rows.append(DoctorRow(
                id: "continuity.fresh-workspace",
                severity: .suggest,
                title: L("Settings here are defaults"),
                detail: L("\(moved), so it starts with a scaffold config and no history. Custom extension attributes and thresholds are at their defaults rather than anything you set previously."),
                hint: inputs.rootIsCustom
                    ? L("If you moved here from another folder, copy its config.yaml and snapshots/ across — changing the workspace location does not move existing data.")
                    : L("Set up custom extension attributes and thresholds in Config.")
            ))
        }

        return rows
    }

    /// Gather continuity inputs. Scans the default root and, when the active root
    /// differs, the active one — enough to answer "is my history somewhere else"
    /// without walking arbitrary disk.
    static func workspaceContinuityInputs(
        profile: String, config: ReportConfig?,
        legacyCLIPreferences: URL = legacyCLIPreferencesURL
    ) -> WorkspaceContinuityInputs {
        let activeRoot = ProfileService.workspacesRoot()
        let candidateRoots = [activeRoot, WorkspaceRootStore.defaultRoot]
            + (legacyCLIRoot(preferences: legacyCLIPreferences).map { [$0] } ?? [])
        var seen: Set<String> = []
        var counts: [(URL, Int)] = []
        for root in candidateRoots where seen.insert(root.standardizedFileURL.path).inserted {
            counts.append((root, summaryCount(profile: profile, root: root)))
        }
        let active = counts.first { $0.0.standardizedFileURL == activeRoot.standardizedFileURL }
        let elsewhere = counts
            .filter { $0.0.standardizedFileURL != activeRoot.standardizedFileURL && $0.1 > 0 }
            .map { WorkspaceContinuityInputs.Elsewhere(
                profile: profile, root: $0.0, summaryCount: $0.1) }

        return WorkspaceContinuityInputs(
            activeRoot: activeRoot,
            activeSummaryCount: active?.1 ?? 0,
            rootIsCustom: WorkspaceRootStore.isCustomised(),
            configIsCustomised: isCustomised(config),
            elsewhere: elsewhere
        )
    }

    /// Scaffold-fresh configs have no operator-authored content.
    private static func isCustomised(_ config: ReportConfig?) -> Bool {
        guard let config else { return false }
        if !(config.customEas ?? []).isEmpty { return true }
        if !(config.securityAgents ?? []).isEmpty { return true }
        if !(config.compliance?.baselines ?? []).isEmpty { return true }
        return false
    }

    private static func summaryCount(profile: String, root: URL) -> Int {
        guard let id = WorkspaceID(profile) else { return 0 }
        let dir = WorkspacePaths.workspaceURL(for: id, under: root)
            .appendingPathComponent("snapshots/summaries", isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { $0.hasPrefix("summary_") && $0.hasSuffix(".json") }.count
    }
}
