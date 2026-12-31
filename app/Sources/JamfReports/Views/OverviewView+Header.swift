import SwiftUI

extension OverviewView {
    /// The demo fleet's departments, counted rather than claimed.
    private static let demoDepartmentCount = Set(DemoData.fleetMacs.map(\.department)).count

    private var headerKicker: String {
        // The demo's snapshot is its daily collect, which finished at 06:01.
        if workspace.demoMode { return L("Snapshot · Apr 25, 2026 · 06:01") }
        return L("Snapshot · \(trendStore.filteredSummaries.last.map { IssuesBlockText.day($0.date) } ?? L("No Data"))")
    }

    private var headerSubtitle: String {
        // The default is a whole string: French starts both "Compliance Benchmark" and
        // "%@ baseline" with "Référentiel", so nesting them repeated the word.
        let baseline = workspace.complianceBenchmarkLabel.map { L("\($0) baseline") }
            ?? L("Compliance Benchmark baseline")
        if workspace.demoMode {
            return L("\(DemoData.totalDevices) Macs across \(Self.demoDepartmentCount) departments · \(baseline)")
        }
        // No summary yet: no count to give, rather than "0 Macs".
        guard let latest = trendStore.filteredSummaries.last else { return baseline }
        if workspace.environmentComposition == .mobileOnly {
            // No Macs, so no compliance baseline either.
            guard let mobile = latest.mobileDeviceCount ?? latest.mobile?.managed else {
                return L("Mobile devices")
            }
            return mobile == 1 ? L("\(mobile) mobile device") : L("\(mobile) mobile devices")
        }
        let macs = latest.totalDevices
        return macs == 1 ? L("\(macs) Mac · \(baseline)") : L("\(macs) Macs · \(baseline)")
    }

    /// What the newest day left out, and a flip of the saved setting since; the demo's own
    /// summary says the same in demo mode. The unreadable-config warning, when there is one,
    /// follows the day's note.
    private var scopeNotes: [FleetScopeNote] {
        var notes = workspace.demoMode
            ? [DemoData.scopeNote(for: workspace.profile, scope: workspace.demoFleetScope)]
                .compactMap { $0 }
            : FleetScopeNote.forSummary(trendStore.filteredSummaries.last, saved: savedScope)
        // The live sections below the cards read every device's rows (the figures the scope
        // never touches): the OS distribution and the failing rules.
        if !notes.isEmpty {
            notes[0].wholeFleetFigures += [L("macOS Distribution"), L("Top Failing Rules")]
        }
        return notes
    }

    var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            pageHeader
            ScopeFootnote(notes: scopeNotes)
            if workspace.showsPlatformLens { PlatformLensControl() }
        }
    }

    private var pageHeader: some View {
        PageHeader(
            kicker: headerKicker,
            title: L("\(workspace.org.name) Fleet Overview"),
            subtitle: headerSubtitle,
            // The demo dataset is frozen on purpose; an age warning on it is noise.
            lastModified: workspace.demoMode ? nil : trendStore.filteredSummaries.last?.parsedDate,
            wrapsTrailing: true
        ) {
            WrappingRow {
                PNPButton(title: L("Customize"), icon: "slider.horizontal.3") {
                    showCustomize = true
                }
                .help("Choose the Overview's sections and score cards, and their order.")
                PNPButton(title: L("Refresh"), icon: "arrow.clockwise") {
                    workspace.reloadFromDisk()
                    Task {
                        // Off-main scan so the explicit Refresh doesn't freeze
                        // the UI; picks up any newly-written summaries.
                        await loadTrendsOffMain()
                        await loadLiveSectionsOffMain()
                        await reloadChecklist()
                    }
                }
                .help("Reload workspace state and trend snapshots from disk. Doesn't run jamf-cli.")
                PNPButton(
                    title: isRunning ? L("Running…") : L("Generate Report"),
                    icon: isRunning ? "hourglass" : "play.fill",
                    style: .gold
                ) {
                    guard !isRunning else { return }
                    Task { await runGenerate() }
                }
                // Generating runs jamf-cli against the selected profile; in demo
                // mode that is the fictional meridian-prod, so it would create a
                // real workspace for it.
                .disabled(workspace.demoMode)
                .help(workspace.demoMode
                      ? L("Demo data is fixed. Generating a report needs a live profile.")
                      : L("Collect if the data is stale, then build this profile's report."))
            }
        }
    }

    func runGenerate() async {
        guard !workspace.demoMode else { return }
        guard ProfileService.isValid(workspace.profile) else {
            workspace.toast = Toast(message: L("Invalid profile name — generate aborted"), style: .danger)
            return
        }

        let profile = workspace.profile
        guard workspace.beginReportRun(for: profile) else { return }

        isRunning = true
        defer {
            workspace.clearRunInProgress(for: profile)
            isRunning = false
        }

        let freshnessDecision = await Task.detached(priority: .utility) {
            SnapshotFreshness.evaluate(profile: profile)
        }.value

        let shouldSkipCollect: Bool
        switch freshnessDecision {
        case .fresh:
            shouldSkipCollect = true
        case .stale, .noSnapshots:
            shouldSkipCollect = false
        }

        if shouldSkipCollect {
            workspace.globalStatus = "generate from cached snapshots · \(profile)"
        } else {
            workspace.globalStatus = "collect + generate · \(profile)"
        }

        // Status-bar race guard — see AuditView.runAudit comment.
        do {
            // Opt-in audit-before-generate (v2.2.0): refresh Health Audit data
            // so audit-derived workbook content reflects this run, not the
            // last manual audit. Failures warn and continue — a stale audit
            // is preferable to no report.
            if includeAuditInGenerate && !workspace.demoMode {
                workspace.globalStatus = "health audit · \(profile)"
                do {
                    _ = try await bridge.audit(profile: profile, category: nil) { [weak workspace] line in
                        Task { @MainActor in
                            guard let workspace, self.isRunning else { return }
                            workspace.globalStatus = line.text
                        }
                    }
                } catch {
                    AppLogger.cli.warning(
                        "Pre-generate audit failed; continuing with cached audit data: \(error.englishDescription, privacy: .private)"
                    )
                }
            }

            // F3: GUI-only AI executive narrative, time-boxed (nil = section omitted). Both
            // branches ask the same way; the collect branch asks after its collect, so the
            // paragraph describes the snapshots the report is built from.
            let makeNarrative: () async -> String? = {
                if workspace.demoMode { return nil }
                return await ReportNarrative.makeForGUIGenerate(profile: profile)
            }

            let exit: Int32
            var collectExit: Int32?
            if shouldSkipCollect {
                // Emit a durable-intent message through the live log channel so the
                // skip reason is visible in globalStatus and any log viewer that reads
                // this stream. True Runs-log durability (writing to automation/logs/)
                // requires CLIBridge-side emit, which is outside this change's scope.
                let skipMessage: String
                if case .fresh(let ageMinutes) = freshnessDecision {
                    skipMessage = "[info] snapshots are fresh (\(ageMinutes)m old) — skipped collect;"
                        + " Trends will not gain a new data point this run"
                } else {
                    skipMessage = "[info] snapshots are fresh — skipped collect"
                }
                await MainActor.run { workspace.globalStatus = skipMessage }
                AppLogger.cli.info("\(skipMessage, privacy: .private)")

                // The report is built from snapshots a collect would replace, so it holds
                // the lock from the narrative on, as `collectThenGenerate` does.
                exit = try await CLIBridge.holdingGenerate {
                    let narrative = await makeNarrative()
                    return try await bridge.generate(
                        profile: profile, aiNarrative: narrative
                    ) { [weak workspace] line in
                        Task { @MainActor in
                            guard let workspace, self.isRunning else { return }
                            if let parsed = GenerateSheetState.parseSHA256LogLine(line.text) {
                                self.generatedHashes[parsed.filename] = parsed.hash
                            }
                            workspace.globalStatus = line.text
                        }
                    }
                }
            } else {
                exit = try await bridge.collectThenGenerate(
                    profile: profile, narrative: makeNarrative,
                    collectStopped: { collectExit = $0 }
                ) { [weak workspace] line in
                    Task { @MainActor in
                        guard let workspace, self.isRunning else { return }
                        // PR-15: capture T-13 SHA-256 fingerprints from the live log
                        // so the success toast surfaces the same artifact-hash
                        // provenance the Generate sheet shows. Same `[ok] sha256:
                        // <64hex> <basename>` sentinel; parser reused from
                        // GenerateSheetState to avoid drift.
                        if let parsed = GenerateSheetState.parseSHA256LogLine(line.text) {
                            self.generatedHashes[parsed.filename] = parsed.hash
                        }
                        workspace.globalStatus = line.text
                    }
                }
            }
            workspace.globalStatus = nil

            if CLIBridge.reportWasWritten(exit: exit) {
                let suffix = firstFingerprintSummary()
                let message = suffix.isEmpty
                    ? L("Report generated successfully")
                    : L("Report generated · \(suffix)")
                // A report written without some sheets is on disk and reloads like any other;
                // only its toast says what is missing.
                workspace.toast = Toast.reportWritten(
                    exit: exit, success: message,
                    withoutSomeSheets: bridge.workbookPartialMessage(
                        sheets: L("Report generated without some sheets")))
                workspace.reloadFromDisk()
                generatedHashes.removeAll()
                await loadTrendsOffMain()
                await loadLiveSectionsOffMain()
                // A generated report completes the checklist's last step — re-derive
                // it so the card ticks "Generate a report" and auto-hides.
                await reloadChecklist()
            } else {
                workspace.toast = Toast(
                    message: bridge.workbookFailedMessage(
                        collectExit: collectExit,
                        else: CLIBridge.reportFailedMessage(
                            exit, operation: L("Generate"),
                            else: L("Generate failed · exit \(exit)"))),
                    style: .danger)
                generatedHashes.removeAll()
            }
        } catch {
            workspace.globalStatus = nil
            // The bridge logs a refusal itself, as a notice.
            if !CLIBridgeError.isCollectRefusal(error) {
                AppLogger.cli.error("collectThenGenerate failed: \(error, privacy: .private)")
            }
            workspace.toast = Self.generateFailureToast(error)
            generatedHashes.removeAll()
        }
    }

    /// A scheduled run holding the tick lock, or another collect running, is a refusal, shown
    /// as information.
    nonisolated static func generateFailureToast(_ error: Error) -> Toast {
        WorkspaceStore.collectFailureToast(error, operation: L("Generate"))
    }

    /// Format the first artifact's 12-char short fingerprint for the toast.
    /// Empty when no `[ok] sha256:` line was captured (the Jamf School workbook logs none).
    /// The workbook's fingerprint when there is one: with `html.with_workbook` on, the HTML
    /// report's is in the dictionary too, and `first` would pick either.
    private func firstFingerprintSummary() -> String {
        let workbook = generatedHashes.first { $0.key.hasSuffix(".xlsx") }
        guard let first = workbook ?? generatedHashes.first else { return "" }
        let short = String(first.value.prefix(12))
        return L("sha256: \(short)…")
    }
}
