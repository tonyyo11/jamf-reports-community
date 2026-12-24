import XCTest
@testable import JamfReports

/// Tests for UpdateStatusService and UpdatesView instantiation.
@MainActor
final class UpdateStatusServiceTests: XCTestCase {
    func test_failedPlansTrailing_saysSampledWhenJamfCLIListedFewerThanFailing() {
        XCTAssertEqual(
            UpdatesView.failedPlansTrailing(listed: 200, failing: 3481), "200 sampled of 3481")
        XCTAssertEqual(UpdatesView.failedPlansTrailing(listed: 12, failing: 12), "12 total")
        XCTAssertEqual(UpdatesView.failedPlansTrailing(listed: 3, failing: 0), "3 total")
    }


    /// The status icon follows the colour's grouping of Jamf's values, so INSTALLED gets the
    /// check mark and a value Jamf never sends (COMPLETED, PENDING) the plain dot.
    func testStatusIconAndColourShareOneGrouping() {
        let cases: [(String, UpdateStatusService.StatusKind, String)] = [
            ("INSTALLED", .installed, "checkmark.circle"),
            ("DOWNLOADING", .inProgress, "arrow.triangle.2.circlepath"),
            ("INSTALLING", .inProgress, "arrow.triangle.2.circlepath"),
            ("IDLE", .inProgress, "arrow.triangle.2.circlepath"),
            ("INSTALL_FAILED", .failed, "exclamationmark.triangle"),
            ("ERROR", .failed, "exclamationmark.triangle"),
            ("COMPLETED", .other, "circle.fill"),
            ("PENDING", .other, "circle.fill"),
        ]
        for (status, kind, icon) in cases {
            XCTAssertEqual(UpdateStatusService.statusKind(for: status), kind, status)
            XCTAssertEqual(UpdatesView.statusIcon(for: status), icon, status)
        }
    }

    func testUpdatesViewInstantiatesInDemoMode() throws {
        let workspace = WorkspaceStore()
        workspace.profile = "test"
        workspace.demoMode = true

        _ = UpdatesView().environment(workspace)
    }

    func testUpdatesViewInstantiatesOutsideDemoMode() throws {
        let workspace = WorkspaceStore()
        workspace.profile = "test"
        workspace.demoMode = false

        _ = UpdatesView().environment(workspace)
    }

    /// Tests decode parity with summary-only JSON (no failure arrays).
    func testSubtitleCountsStatusesNotDevices() {
        XCTAssertNil(UpdatesView.subtitle(total: 0))
        XCTAssertEqual(UpdatesView.subtitle(total: 1), "1 update status, one per device and update.")
        XCTAssertEqual(
            UpdatesView.subtitle(total: 3832), "3832 update statuses, one per device and update.")
    }

    func testUpdateStatusServiceDecodesSummaryOnlyReport() throws {
        let json = """
        [
          {
            "total": 150,
            "status_summary": [
              {"status": "INSTALLED", "count": 120},
              {"status": "DOWNLOADING", "count": 20},
              {"status": "ERROR", "count": 10}
            ],
            "plan_total": 8,
            "plan_state_summary": [
              {"state": "PlanCompleted", "count": 5},
              {"state": "CollectingOSUpdateStatus", "count": 2},
              {"state": "PlanFailed", "count": 1}
            ]
          }
        ]
        """

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("update-status-test-\(UUID().uuidString).json")
        try Data(json.utf8).write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let snapshot = try XCTUnwrap(UpdateStatusService.load(from: tmp))

        XCTAssertEqual(snapshot.total, 150)
        XCTAssertEqual(snapshot.planTotal, 8)
        XCTAssertEqual(snapshot.statusBreakdown.count, 3)
        XCTAssertEqual(snapshot.planStateBreakdown.count, 3)
        XCTAssertTrue(snapshot.errorDevices.isEmpty)
        XCTAssertTrue(snapshot.failedPlans.isEmpty)

        // Verify breakdown contents
        let statusByLabel = Dictionary(uniqueKeysWithValues:
            snapshot.statusBreakdown.map { ($0.label, $0.count) }
        )
        XCTAssertEqual(statusByLabel["INSTALLED"], 120)
        XCTAssertEqual(statusByLabel["DOWNLOADING"], 20)
        XCTAssertEqual(statusByLabel["ERROR"], 10)
        // Jamf's update statuses: INSTALLED is done, DOWNLOADING still under way.
        let colorByStatus = Dictionary(uniqueKeysWithValues:
            snapshot.statusBreakdown.map { ($0.label, $0.colorHex) })
        XCTAssertEqual(colorByStatus["INSTALLED"], 0x30D158)
        XCTAssertEqual(colorByStatus["DOWNLOADING"], 0x007AFF)
        XCTAssertEqual(colorByStatus["ERROR"], 0xFF453A)

        let planByLabel = Dictionary(uniqueKeysWithValues:
            snapshot.planStateBreakdown.map { ($0.label, $0.count) }
        )
        XCTAssertEqual(planByLabel["PlanCompleted"], 5)
        XCTAssertEqual(planByLabel["CollectingOSUpdateStatus"], 2)
        XCTAssertEqual(planByLabel["PlanFailed"], 1)
    }

    /// Tests decode parity with scan-failures JSON.
    func testUpdateStatusServiceDecodesFailuresReport() throws {
        let json = """
        [
          {
            "total": 100,
            "status_summary": [
              {"status": "INSTALLED", "count": 80},
              {"status": "ERROR", "count": 20}
            ],
            "error_devices": [
              {
                "name": "MacBook-001",
                "serial": "ABC123",
                "device_type": "Computer",
                "os_version": "15.2.1",
                "username": "jdoe",
                "status": "ERROR",
                "product_key": "macOS Sequoia 15.3",
                "updated": "2026-05-10T10:30:00Z"
              }
            ],
            "plan_total": 5,
            "plan_state_summary": [
              {"state": "PlanCompleted", "count": 4},
              {"state": "PlanFailed", "count": 1}
            ],
            "failed_plans": [
              {
                "name": "MacBook-035",
                "serial": "JKL012",
                "device_type": "Computer",
                "os_version": "14.7.5",
                "username": "cjohnson",
                "state": "PlanFailed",
                "action": "Install",
                "version": "SPECIFIC_VERSION",
                "error": "NO_DISK_SPACE",
                "last_event": "2026-05-11T14:20:00Z"
              }
            ]
          }
        ]
        """

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("update-failures-test-\(UUID().uuidString).json")
        try Data(json.utf8).write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let snapshot = try XCTUnwrap(UpdateStatusService.load(from: tmp))

        XCTAssertEqual(snapshot.total, 100)
        XCTAssertEqual(snapshot.planTotal, 5)
        XCTAssertEqual(snapshot.errorDevices.count, 1)
        XCTAssertEqual(snapshot.failedPlans.count, 1)

        // Verify error device
        let errorDevice = snapshot.errorDevices.first!
        XCTAssertEqual(errorDevice.name, "MacBook-001")
        XCTAssertEqual(errorDevice.serial, "ABC123")
        XCTAssertEqual(errorDevice.status, "ERROR")

        // Verify failed plan
        let failedPlan = snapshot.failedPlans.first!
        XCTAssertEqual(failedPlan.name, "MacBook-035")
        XCTAssertEqual(failedPlan.serial, "JKL012")
        XCTAssertEqual(failedPlan.state, "PlanFailed")
        XCTAssertEqual(failedPlan.error, "NO_DISK_SPACE")
    }

    /// 2.8.0: the weekly `--scan-failures` kind lives in its own directory. The
    /// summary supplies totals; the scan supplies the failure tables and its
    /// own freshness date.
    /// failed_plans is one row per plan, so one Mac with several failed plans
    /// shares a serial; the rows still need distinct Table identities, and a
    /// byte-identical duplicate row is dropped rather than rendered twice.
    /// A Vision Pro row is kept like any other device; jamf-cli names its type `Mobile`.
    func testVisionProRowsAreKept() throws {
        let json = """
        [{"total": 2, "status_summary": [],
          "error_devices": [{"name": "Vision-01", "serial": "VP1", "device_type": "Mobile",
                             "os_version": "26.1", "username": "", "status": "ERROR",
                             "product_key": "", "updated": "2026-11-20T10:00:00Z"}],
          "plan_total": 1, "plan_state_summary": [],
          "failed_plans": [{"name": "Vision-01", "serial": "VP1", "device_type": "Mobile",
                            "os_version": "26.1", "username": "", "state": "PlanFailed",
                            "action": "DOWNLOAD_INSTALL", "version": "SPECIFIC_VERSION", "error": "X",
                            "last_event": "2026-11-20T10:00:00Z"}]}]
        """
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("update-failures-\(UUID().uuidString).json")
        try Data(json.utf8).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }

        let snapshot = try XCTUnwrap(UpdateStatusService.load(from: url))
        XCTAssertEqual(snapshot.errorDevices.map(\.serial), ["VP1"])
        XCTAssertEqual(snapshot.failedPlans.map(\.serial), ["VP1"])
    }

    func testRowsSharingASerialKeepDistinctIdentities() throws {
        func plan(_ version: String) -> String {
            """
            {"name": "MacBook-001", "serial": "ABC123", "device_type": "Computer",
             "os_version": "15.2.1", "username": "", "state": "PlanFailed",
             "action": "DOWNLOAD_INSTALL_RESTART", "version": "\(version)",
             "error": "EXISTING_PLAN_FOR_DEVICE_IN_PROGRESS", "last_event": "2026-05-10T10:30:00Z"}
            """
        }
        let json = """
        [{"total": 1, "status_summary": [], "error_devices": [],
          "plan_total": 3, "plan_state_summary": [],
          "failed_plans": [\(plan("26.5")), \(plan("26.6")), \(plan("26.6"))]}]
        """
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("update-failures-\(UUID().uuidString).json")
        try Data(json.utf8).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }

        let snapshot = try XCTUnwrap(UpdateStatusService.load(from: url))
        XCTAssertEqual(snapshot.failedPlans.count, 2)
        XCTAssertEqual(Set(snapshot.failedPlans.map(\.id)).count, 2)
        XCTAssertEqual(snapshot.failedPlans.map(\.serial), ["ABC123", "ABC123"])
    }

    func testLoadMergesTheScanDirectoryIntoTheSummary() throws {
        let summary = """
        [{"total": 150, "status_summary": [{"status": "INSTALLED", "count": 150}],
          "plan_total": 8, "plan_state_summary": [{"state": "PlanCompleted", "count": 8}]}]
        """
        let scan = """
        [{"total": 100, "status_summary": [{"status": "ERROR", "count": 1}],
          "error_devices": [{"name": "MacBook-001", "serial": "ABC123",
            "device_type": "Computer", "os_version": "15.2.1", "username": "jdoe",
            "status": "ERROR", "product_key": "macOS Sequoia 15.3",
            "updated": "2026-05-10T10:30:00Z"}],
          "plan_total": 5, "plan_state_summary": [{"state": "PlanFailed", "count": 1}],
          "failed_plans": []}]
        """
        let tmp = FileManager.default.temporaryDirectory
        let statusURL = tmp.appendingPathComponent("us-\(UUID().uuidString).json")
        let scanURL = tmp.appendingPathComponent("udf-\(UUID().uuidString).json")
        try Data(summary.utf8).write(to: statusURL)
        try Data(scan.utf8).write(to: scanURL)
        defer {
            try? FileManager.default.removeItem(at: statusURL)
            try? FileManager.default.removeItem(at: scanURL)
        }

        let merged = UpdateStatusService.load(statusURL: statusURL, failuresURL: scanURL)
        XCTAssertEqual(merged.total, 150, "totals come from the summary")
        XCTAssertEqual(merged.errorDevices.count, 1, "failure tables come from the scan")
        XCTAssertTrue(merged.scanFailuresAvailable)
        XCTAssertNotNil(merged.sourceDates["update-device-failures"])

        let summaryOnly = UpdateStatusService.load(statusURL: statusURL, failuresURL: nil)
        XCTAssertFalse(summaryOnly.scanFailuresAvailable)
        XCTAssertNil(summaryOnly.sourceDates["update-device-failures"])
    }

    /// Tests color mapping for plan states.
    func testUpdateStatusServiceSliceColorMapping() throws {
        let json = """
        [
          {
            "total": 50,
            "status_summary": [],
            "plan_total": 3,
            "plan_state_summary": [
              {"state": "PlanCompleted", "count": 1},
              {"state": "PlanFailed", "count": 1},
              {"state": "CollectingOSUpdateStatus", "count": 1}
            ]
          }
        ]
        """

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("color-mapping-test-\(UUID().uuidString).json")
        try Data(json.utf8).write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let snapshot = try XCTUnwrap(UpdateStatusService.load(from: tmp))

        let colorByState = Dictionary(uniqueKeysWithValues:
            snapshot.planStateBreakdown.map { ($0.label, $0.colorHex) }
        )

        XCTAssertEqual(colorByState["PlanCompleted"], 0x30D158)  // green
        XCTAssertEqual(colorByState["PlanFailed"], 0xFF453A)     // red
        XCTAssertEqual(colorByState["CollectingOSUpdateStatus"], 0x007AFF)     // blue
    }

    /// Failed, exception and canceled were one red, and every state in progress one blue.
    func testPlanStatesEachTakeTheirOwnColour() throws {
        let json = #"""
        [{"total": 7, "status_summary": [], "plan_total": 7, "plan_state_summary": [
            {"state": "PlanFailed", "count": 1}, {"state": "PlanException", "count": 1},
            {"state": "PlanCanceled", "count": 1}, {"state": "PlanCompleted", "count": 1},
            {"state": "Init", "count": 1}, {"state": "PendingPlanValidation", "count": 1},
            {"state": "CollectingOSUpdateStatus", "count": 1}]}]
        """#
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("plan-colours-\(UUID().uuidString).json")
        try Data(json.utf8).write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let slices = try XCTUnwrap(UpdateStatusService.load(from: tmp)).planStateBreakdown
        XCTAssertEqual(slices.count, 7)
        XCTAssertEqual(Set(slices.map(\.colorHex)).count, 7)
    }

    /// 2.8.1 visual pass: the donut legend and the Failed Plans pills printed
    /// the raw enum (`PlanCompleted`; the pill upper-cased `PlanException` to
    /// `PLANEXCEPTION`).
    func testPlanStateDisplayNameReadsAsWords() {
        let name = UpdateStatusService.planStateDisplayName
        XCTAssertEqual(name("PlanCompleted"), "Completed")
        XCTAssertEqual(name("CollectingOSUpdateStatus"), "Collecting OS Update Status")
        XCTAssertEqual(name("UpToDate"), "Up To Date")
        XCTAssertEqual(name("PlanFailed"), "Failed")
        XCTAssertEqual(name("PlanException"), "Exception")
        XCTAssertEqual(name("PlanCanceled"), "Canceled")
        // A run-together all-caps word has no word boundary to find; it is not
        // guessed at, so `PLANNED` cannot become `Ned`.
        XCTAssertEqual(name("PLANNED"), "Planned")
        XCTAssertEqual(name("PLAN_FAILED"), "Failed")
        // Unknown states fall back to their words, acronyms kept.
        XCTAssertEqual(name("PendingPlanValidation"), "Pending Plan Validation")
        XCTAssertEqual(name("DDMPlanStart"), "DDM Plan Start")
        XCTAssertEqual(name("Init"), "Init")
        XCTAssertEqual(name("Plan"), "Plan")
        XCTAssertEqual(name(""), "")
    }

    /// Tests empty input handling.
    func testUpdateStatusServiceHandlesEmptyInput() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("empty-test-\(UUID().uuidString).json")
        try "invalid json".write(to: tmp, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let snapshot = UpdateStatusService.load(from: tmp)
        XCTAssertNil(snapshot)
    }

    // MARK: - KPI honesty: scan-failures availability + plan-state failures

    /// Production bug: a summary-only snapshot (no --scan-failures) showed
    /// "0 failing plans / 0 error devices" while the plan-state donut showed
    /// thousands of PlanFailed entries. The empty arrays mean "not scanned",
    /// never "zero failures".
    func testSummaryOnlySnapshotReportsScanNotAvailable() throws {
        let json = """
        [
          {
            "total": 864,
            "status_summary": [{"status": "IDLE", "count": 641}],
            "plan_total": 4421,
            "plan_state_summary": [
              {"state": "PlanFailed", "count": 3724},
              {"state": "PlanCompleted", "count": 656},
              {"state": "PlanException", "count": 13},
              {"state": "PlanCanceled", "count": 4}
            ]
          }
        ]
        """
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("kpi-honesty-\(UUID().uuidString).json")
        try Data(json.utf8).write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let snapshot = try XCTUnwrap(UpdateStatusService.load(from: tmp))

        XCTAssertFalse(snapshot.scanFailuresAvailable)
        // PlanFailed (3724) + PlanException (13); PlanCanceled is a user
        // action, not a failure; PlanCompleted is success.
        XCTAssertEqual(snapshot.plansFailedFromStates, 3737)
    }

    /// The donut colours a state without its underscores and in any case, and the Failing Plans
    /// tile counts the same slices: one reading of a state, not one per screen.
    func testPlanStatesReadWithoutCaseOrUnderscoresInEveryCount() {
        func snapshot(_ states: [(String, Int)]) -> UpdateStatusService.Snapshot {
            UpdateStatusService.Snapshot(
                total: 10, planTotal: states.reduce(0) { $0 + $1.1 }, statusBreakdown: [],
                planStateBreakdown: states.map { .init(label: $0.0, count: $0.1, colorHex: 0) },
                errorDevices: [], failedPlans: [], sourceFile: nil, snapshotDate: nil)
        }
        XCTAssertEqual(
            snapshot([("PLAN_FAILED", 4), ("plan_exception", 2), ("PlanCanceled", 1),
                      ("PlanCompleted", 9)]).plansFailedFromStates,
            6, "failed and exception in any spelling; canceled is not a failure")
    }

    func testPlanStateKindReadsAnySpellingOfAState() {
        let cases: [(String, UpdateStatusService.PlanStateKind)] = [
            ("PlanCompleted", .completed), ("PLAN_COMPLETED", .completed),
            ("plancompleted", .completed), ("PlanFailed", .failed), ("plan_failed", .failed),
            ("PlanException", .exception), ("PLAN_EXCEPTION", .exception),
            ("PlanCanceled", .canceled), ("PLAN_CANCELLED", .canceled),
            ("PendingPlanValidation", .inProgress), ("PlanInProgress", .inProgress),
            ("", .inProgress),
        ]
        for (state, kind) in cases {
            XCTAssertEqual(UpdateStatusService.planStateKind(for: state), kind, state)
        }
    }

    /// The Plans Completed tile looked "PlanCompleted" up by exact case and printed 0 for any
    /// other spelling, while the donut beside it painted the slice green.
    func testPlansCompletedCountsEverySpellingAndIsUnknownWithoutASummary() {
        func snapshot(planTotal: Int, _ states: [(String, Int)]) -> UpdateStatusService.Snapshot {
            UpdateStatusService.Snapshot(
                total: 10, planTotal: planTotal, statusBreakdown: [],
                planStateBreakdown: states.map { .init(label: $0.0, count: $0.1, colorHex: 0) },
                errorDevices: [], failedPlans: [], sourceFile: nil, snapshotDate: nil)
        }
        XCTAssertEqual(
            snapshot(planTotal: 12, [("PLAN_COMPLETED", 5), ("plancompleted", 4), ("PlanFailed", 3)])
                .plansCompletedFromStates, 9)
        XCTAssertEqual(
            snapshot(planTotal: 3, [("PlanFailed", 3)]).plansCompletedFromStates, 0,
            "a summary with no completed plan: a true 0")
        let unreported = snapshot(planTotal: 7, [])
        XCTAssertNil(unreported.plansCompletedFromStates, "plans but no summary: unknown")
        XCTAssertNil(unreported.plansFailedFromStates)
        XCTAssertEqual(snapshot(planTotal: 0, []).plansCompletedFromStates, 0, "no plans at all")
    }

    /// A canceled plan is a user action: gray on the donut, muted on the pill, and not counted
    /// by Failing Plans. The donut colour and the pill tone are read side by side so they cannot
    /// part again.
    func testThePlanPillAndTheDonutAgreeOnEverySpelling() {
        let gray: UInt32 = 0x8E8E93
        for state in ["PlanCompleted", "PLAN_COMPLETED"] {
            XCTAssertEqual(UpdatesView.pillTone(for: state), .teal, state)
            XCTAssertEqual(UpdateStatusService.planStateColor(for: state), 0x30D158, state)
        }
        for state in ["PlanFailed", "PLAN_FAILED", "plan_exception"] {
            XCTAssertEqual(UpdatesView.pillTone(for: state), .danger, state)
            XCTAssertNotNil(UpdateStatusService.planStateColor(for: state), state)
        }
        for state in ["PlanCanceled", "PLAN_CANCELED", "PlanCancelled"] {
            XCTAssertEqual(UpdatesView.pillTone(for: state), .muted, state)
            XCTAssertEqual(UpdateStatusService.planStateColor(for: state), gray, state)
        }
        XCTAssertEqual(UpdatesView.pillTone(for: "PendingPlanValidation"), .muted)
        XCTAssertNil(UpdateStatusService.planStateColor(for: "PendingPlanValidation"))
    }

    func testPlanTilesShowADashAndTheReasonWhenStatesWereNotReported() {
        XCTAssertEqual(UpdatesView.plansText(nil), "—")
        XCTAssertEqual(UpdatesView.plansText(0), "0")
        XCTAssertEqual(UpdatesView.plansText(656), "656")
        XCTAssertEqual(UpdatesView.planTileSub(nil, "Successfully finished"),
                       "Plan states not reported")
        XCTAssertEqual(UpdatesView.planTileSub(3, "Successfully finished"), "Successfully finished")
    }

    /// With no total there is no share: the spoken line drops the percent clause, and the
    /// printed one is a dash (`PercentFormat`), where both said 0 percent.
    func testAStatusBarWithNoTotalSpeaksNoPercent() {
        let slice = UpdateStatusService.Snapshot.Slice(label: "INSTALLED", count: 5, colorHex: 0)
        let format = PercentFormat.whole
        let name = ManagementDetail.displayValue("INSTALLED")
        XCTAssertEqual(UpdatesView.statusSpoken(slice, of: 0, format),
                       "\(name) update status, 5 update statuses")
        XCTAssertEqual(UpdatesView.statusSpoken(slice, of: 10, format),
                       "\(name) update status, 50 percent, 5 update statuses")
    }

    /// The plan legend's spoken row is built with `L`, like the status bar's, so VoiceOver speaks
    /// the app's language; with no plan total it names the count and no percent.
    func testAPlanLegendRowSpeaksNoPercentWithoutATotal() {
        let format = PercentFormat.whole
        XCTAssertEqual(
            UpdatesView.planLegendSpoken("Completed", count: 4, share: nil, format),
            "Completed, 4 plans")
        XCTAssertEqual(
            UpdatesView.planLegendSpoken("Completed", count: 4, share: 40, format),
            "Completed, 4 plans, 40 percent")
        // `L` returns English under test, so the proof is that the line carries the pseudo mark.
        Localization.$isPseudo.withValue(true) {
            XCTAssertTrue(
                UpdatesView.planLegendSpoken("Completed", count: 4, share: nil, format)
                    .contains("\u{27E6}"))
            XCTAssertTrue(
                UpdatesView.planLegendSpoken("Completed", count: 4, share: 40, format)
                    .contains("\u{27E6}"))
        }
    }

    /// One plan or one status is spoken in the singular, as a whole sentence for each form:
    /// "1 plans" is not a sentence, and a suffix cannot be translated.
    func testOnePlanAndOneStatusAreSpokenInTheSingular() {
        let format = PercentFormat.whole
        XCTAssertEqual(
            UpdatesView.planLegendSpoken("Completed", count: 1, share: nil, format),
            "Completed, 1 plan")
        XCTAssertEqual(
            UpdatesView.planLegendSpoken("Completed", count: 1, share: 25, format),
            "Completed, 1 plan, 25 percent")
        let slice = UpdateStatusService.Snapshot.Slice(label: "INSTALLED", count: 1, colorHex: 0)
        let name = ManagementDetail.displayValue("INSTALLED")
        XCTAssertEqual(UpdatesView.statusSpoken(slice, of: 0, format),
                       "\(name) update status, 1 update status")
        XCTAssertEqual(UpdatesView.statusSpoken(slice, of: 4, format),
                       "\(name) update status, 25 percent, 1 update status")
    }

    func testFailuresSnapshotReportsScanAvailable() throws {
        let json = """
        [
          {
            "total": 100,
            "status_summary": [{"status": "INSTALLED", "count": 100}],
            "error_devices": [],
            "plan_total": 5,
            "plan_state_summary": [{"state": "PlanCompleted", "count": 5}],
            "failed_plans": []
          }
        ]
        """
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("scan-available-\(UUID().uuidString).json")
        try Data(json.utf8).write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let snapshot = try XCTUnwrap(UpdateStatusService.load(from: tmp))

        // Scan ran and found nothing — "0" is now a true statement.
        XCTAssertTrue(snapshot.scanFailuresAvailable)
        XCTAssertEqual(snapshot.plansFailedFromStates, 0)
        XCTAssertTrue(snapshot.errorDevices.isEmpty)
    }

    /// 2.9 visual pass: jamf-cli prints an empty Go slice as `null`, and a real server's scan
    /// has `"error_devices": null` on every run. A strict array made the whole scan
    /// undecodable, the loader fell back to the summary shape, and the screen said
    /// "Failure scan not run" with the chip on "never".
    func testScanWithNullErrorDevicesStillReadsAsAScan() throws {
        let json = """
        [{"total": 100, "status_summary": [{"status": "IDLE", "count": 100}],
          "error_devices": null,
          "plan_total": 5, "plan_state_summary": [{"state": "PlanFailed", "count": 2}],
          "failed_plans": [
            {"name": "Mac-1", "serial": "S1", "device_type": "Computer",
             "os_version": "15.2.1", "username": "", "state": "PlanFailed",
             "action": "DOWNLOAD_INSTALL_RESTART", "version": "LATEST_MINOR",
             "error": "SOME_ERROR", "last_event": "PlanFailed"},
            {"name": "Mac-2", "serial": "S2", "device_type": "Computer",
             "os_version": "15.2.1", "username": "u", "state": "PlanException",
             "action": "DOWNLOAD_INSTALL_SCHEDULE", "version": "LATEST_MAJOR",
             "error": "SOME_ERROR", "last_event": "PlanException"}]}]
        """
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("udf-null-\(UUID().uuidString).json")
        try Data(json.utf8).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }

        let snapshot = try XCTUnwrap(UpdateStatusService.load(from: url))
        XCTAssertTrue(snapshot.scanFailuresAvailable)
        XCTAssertEqual(snapshot.failedPlans.count, 2)
        XCTAssertTrue(snapshot.errorDevices.isEmpty)
        XCTAssertNotNil(snapshot.sourceDates["update-device-failures"])
    }

    /// A file with no `plan_total` and no `plan_state_summary` reports nothing about plans: the
    /// 0 the decoder falls back to is no figure, so the plan tiles and the empty screen must
    /// not read it as "no plans".
    func testAFileThatDoesNotReportPlansIsNotSaidToHaveNone() throws {
        func load(_ json: String) throws -> UpdateStatusService.Snapshot {
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("us-plans-\(UUID().uuidString).json")
            try Data(json.utf8).write(to: url)
            addTeardownBlock { try? FileManager.default.removeItem(at: url) }
            return try XCTUnwrap(UpdateStatusService.load(from: url))
        }
        let silent = try load(#"[{"total": 0, "status_summary": []}]"#)
        XCTAssertFalse(silent.planTotalReported)
        XCTAssertNil(silent.plansCompletedFromStates, "no plan figures: unknown, not 0")
        XCTAssertNil(silent.plansFailedFromStates)
        XCTAssertFalse(silent.collectedWithNoData, "a file silent about plans is not 'no data'")

        let none = try load(#"[{"total": 0, "status_summary": [], "plan_total": 0,"#
            + #" "plan_state_summary": []}]"#)
        XCTAssertTrue(none.planTotalReported)
        XCTAssertEqual(none.plansCompletedFromStates, 0, "a reported 0 is a true 0")
        XCTAssertTrue(none.collectedWithNoData)

        let scan = try load(#"[{"total": 3, "status_summary": [], "error_devices": [],"#
            + #" "failed_plans": []}]"#)
        XCTAssertTrue(scan.scanFailuresAvailable)
        XCTAssertFalse(scan.planTotalReported, "a scan file with no plan_total is silent too")

        XCTAssertEqual(UpdatesView.totalPlansText(silent), "—", "unreported: a dash, not 0")
        XCTAssertEqual(UpdatesView.totalPlansText(none), "0", "reported as 0: a true 0")
        XCTAssertEqual(UpdatesView.totalStatusesText(none), "0")

        // The scan is an older file than a summary of none: 0 above the failures it lists
        // would contradict them.
        let listed = try load(#"[{"total": 0, "plan_total": 0, "status_summary": [],"#
            + #" "error_devices": [{"name": "Mac-1", "serial": "S1", "device_type": "COMPUTER","#
            + #" "os_version": "26.0", "username": "", "status": "ERROR", "product_key": "k","#
            + #" "updated": ""}], "failed_plans": [{"name": "Mac-1", "serial": "S1","#
            + #" "device_type": "COMPUTER", "os_version": "26.0", "username": "","#
            + #" "state": "PlanFailed", "action": "a", "version": "26.1", "error": "e","#
            + #" "last_event": ""}]}]"#)
        XCTAssertFalse(listed.failedPlans.isEmpty || listed.errorDevices.isEmpty)
        XCTAssertEqual(UpdatesView.totalPlansText(listed), "—")
        XCTAssertEqual(UpdatesView.totalStatusesText(listed), "—")
        func device(_ n: Int) -> String {
            #"{"name": "Mac-\#(n)", "serial": "S\#(n)", "device_type": "COMPUTER","#
                + #" "os_version": "26.0", "username": "", "status": "ERROR","#
                + #" "product_key": "k", "updated": ""}"#
        }
        let fewer = try load(#"[{"total": 1, "plan_total": 0, "status_summary": [],"#
            + #" "error_devices": [\#(device(1)), \#(device(2))], "failed_plans": []}]"#)
        XCTAssertEqual(fewer.errorDevices.count, 2)
        XCTAssertNil(UpdatesView.subtitle(fewer), "the total the tile shows as a dash")
        XCTAssertNotNil(UpdatesView.subtitle(total: fewer.total))

        // The body each file gets: silent about plans is data with dashes, a reported 0 with
        // no statuses is "collected nothing", and no file at all is "never collected".
        XCTAssertEqual(UpdatesView.screenState(silent), .data)
        XCTAssertEqual(UpdatesView.screenState(none), .collectedNothing)
        XCTAssertEqual(UpdatesView.screenState(.empty), .neverCollected)
        XCTAssertEqual(UpdatesView.screenState(scan), .data)

        // The exported donut's footnote names the source and no count for a silent file.
        XCTAssertEqual(
            UpdatesView.planStateFootnote(hasTotal: false, planTotal: 0, demo: false),
            "Source: pro report update-status")
        XCTAssertEqual(
            UpdatesView.planStateFootnote(hasTotal: true, planTotal: 0, demo: false),
            "Source: pro report update-status · 0 plans tracked")
    }

    /// With no summary file the scan is the only file there is. Unreadable, it still dates the
    /// chip and still says so, as it does beside a readable summary.
    func testAnUnreadableScanAloneIsDatedAndFlagged() throws {
        let scanURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("udf-alone-\(UUID().uuidString).json")
        try Data("not json".utf8).write(to: scanURL)
        addTeardownBlock { try? FileManager.default.removeItem(at: scanURL) }

        let snapshot = UpdateStatusService.load(statusURL: nil, failuresURL: scanURL)
        XCTAssertTrue(snapshot.scanFailuresUnreadable)
        XCTAssertFalse(snapshot.scanFailuresAvailable)
        XCTAssertNotNil(snapshot.sourceDates["update-device-failures"])
        XCTAssertEqual(UpdatesView.screenState(snapshot), .neverCollected,
                       "no summary file: the screen says no status data, as before")
    }

    /// A data folder holding a readable summary and a readable scan, for the folder rule below.
    private func dataDirWithScan() throws -> (dir: URL, scan: URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-udf-\(UUID().uuidString)", isDirectory: true)
        let status = dir.appendingPathComponent("update-status", isDirectory: true)
        let scan = dir.appendingPathComponent("update-device-failures", isDirectory: true)
        for folder in [status, scan] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        try Data("""
        [{"total": 10, "status_summary": [], "plan_total": 0, "plan_state_summary": []}]
        """.utf8).write(to: status.appendingPathComponent("update-status_20261111T120000.json"))
        try Data("""
        [{"total": 10, "status_summary": [], "error_devices": [], "failed_plans": [],
          "plan_total": 0, "plan_state_summary": []}]
        """.utf8).write(
            to: scan.appendingPathComponent("update-device-failures_20261111T120000.json"))
        return (dir, scan)
    }

    func testAScanFolderThatIsPlantedIsUnreadableNotUnrun() throws {
        let (dir, scan) = try dataDirWithScan()
        XCTAssertTrue(UpdateStatusService.load(dataDir: dir).scanFailuresAvailable, "baseline")

        // A newer entry that is a link: the picker would drop it and the older scan would
        // stand in as the newest one.
        let target = dir.appendingPathComponent("elsewhere.json")
        try Data("[]".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(
            at: scan.appendingPathComponent("update-device-failures_20261112T120000.json"),
            withDestinationURL: target)
        let linked = UpdateStatusService.load(dataDir: dir)
        XCTAssertTrue(linked.scanFailuresUnreadable)
        XCTAssertFalse(linked.scanFailuresAvailable, "the older scan does not stand in")
        XCTAssertEqual(linked.total, 10, "the summary still reads")

        // The folder itself a link.
        try FileManager.default.removeItem(at: scan)
        let folder = dir.appendingPathComponent("a-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: scan, withDestinationURL: folder)
        XCTAssertTrue(UpdateStatusService.load(dataDir: dir).scanFailuresUnreadable)

        // No scan folder at all is a scan never run.
        try FileManager.default.removeItem(at: scan)
        let unrun = UpdateStatusService.load(dataDir: dir)
        XCTAssertFalse(unrun.scanFailuresUnreadable)
        XCTAssertFalse(unrun.scanFailuresAvailable)
    }

    /// The summary's folder is read through the same folder rule as the scan's: a newer link in
    /// it must not let an older summary stand in, and a link where the folder should be is not
    /// "never collected".
    func testASummaryFolderThatIsPlantedIsUnreadableNotUnrunNorOlder() throws {
        let (dir, scan) = try dataDirWithScan()
        try FileManager.default.removeItem(at: scan)
        let status = dir.appendingPathComponent("update-status", isDirectory: true)
        let baseline = UpdateStatusService.load(dataDir: dir)
        XCTAssertFalse(baseline.summaryUnreadable, "baseline")
        XCTAssertEqual(baseline.total, 10)

        let target = dir.appendingPathComponent("elsewhere.json")
        try Data("[]".utf8).write(to: target)
        try FileManager.default.createSymbolicLink(
            at: status.appendingPathComponent("update-status_20261112T120000.json"),
            withDestinationURL: target)
        let linked = UpdateStatusService.load(dataDir: dir)
        XCTAssertTrue(linked.summaryUnreadable)
        XCTAssertEqual(linked.total, 0, "the older summary does not stand in")
        XCTAssertEqual(
            UpdatesView.unreadableSummaryNote(linked), "Status summary could not be read")

        try FileManager.default.removeItem(at: status)
        let folder = dir.appendingPathComponent("a-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: status, withDestinationURL: folder)
        XCTAssertTrue(UpdateStatusService.load(dataDir: dir).summaryUnreadable)

        try FileManager.default.removeItem(at: status)
        let unrun = UpdateStatusService.load(dataDir: dir)
        XCTAssertFalse(unrun.summaryUnreadable, "no summary folder at all is a collect never run")
        XCTAssertNil(UpdatesView.unreadableSummaryNote(unrun))
    }

    /// A kind that could not be read and has no file date is left out of the chips, not drawn
    /// as "never" beside the note that says it could not be read; a dated one keeps its chip.
    func testTheChipsLeaveOutWhatCouldNotBeReadAndHasNoDate() {
        let both = ["update-status", "update-device-failures"]
        var snapshot = UpdateStatusService.Snapshot.empty
        XCTAssertEqual(UpdatesView.expectedKinds(snapshot), both)
        snapshot.scanFailuresUnreadable = true
        XCTAssertEqual(UpdatesView.expectedKinds(snapshot), ["update-status"])
        snapshot.summaryUnreadable = true
        XCTAssertEqual(UpdatesView.expectedKinds(snapshot), [])
        snapshot.sourceDates["update-device-failures"] = Date()
        XCTAssertEqual(UpdatesView.expectedKinds(snapshot), ["update-device-failures"])
    }

    /// With a scan that reads, the screen shows tiles from the scan, which is not the summary:
    /// the note says the summary could not be read, and the summary's chip is not dated from the
    /// scan file that stands in for it.
    func testTheSummaryNoteShowsBesideTilesAndItsChipIsNotDatedFromTheScan() throws {
        let (dir, _) = try dataDirWithScan()
        let status = dir.appendingPathComponent("update-status", isDirectory: true)
        try FileManager.default.removeItem(at: status)
        let folder = dir.appendingPathComponent("a-folder", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: status, withDestinationURL: folder)
        let snapshot = UpdateStatusService.load(dataDir: dir)
        XCTAssertTrue(snapshot.summaryUnreadable)
        XCTAssertTrue(snapshot.scanFailuresAvailable)
        XCTAssertEqual(UpdatesView.screenState(snapshot), .data)
        XCTAssertEqual(
            UpdatesView.unreadableSummaryNote(snapshot), "Status summary could not be read")
        XCTAssertEqual(UpdatesView.unreadableNotes(snapshot), ["Status summary could not be read"])
        XCTAssertNil(snapshot.sourceDates["update-status"], "the scan's date is not the summary's")
        XCTAssertNotNil(snapshot.sourceDates["update-device-failures"])
        XCTAssertEqual(UpdatesView.expectedKinds(snapshot), ["update-device-failures"])
    }

    /// A scan with failing plans or devices is data even when both of its totals are zero: its rows
    /// are on the screen, beside the note, whether the summary was unreadable or never collected.
    func testFailureRowsAreShownWhateverTheTotalsSay() throws {
        let (dir, scan) = try dataDirWithScan()
        let file = scan.appendingPathComponent("update-device-failures_20261112T120000.json")
        let plan = #"{"name": "Mac-1", "serial": "S1", "device_type": "computer", "#
            + #""os_version": "15.1", "username": "", "state": "PlanFailed", "action": "x", "#
            + #""version": "15.2", "error": "e", "last_event": ""}"#
        let status = dir.appendingPathComponent("update-status", isDirectory: true)
        for total in ["", #""plan_total": 0, "#] {
            let text = #"[{"total": 0, "status_summary": [], "error_devices": [], \#(total)"#
                + #""failed_plans": [\#(plan)]}]"#
            try Data(text.utf8).write(to: file)
            try Data("not json".utf8).write(
                to: status.appendingPathComponent("update-status_20261112T120000.json"))
            let unread = UpdateStatusService.load(dataDir: dir)
            XCTAssertTrue(unread.summaryUnreadable)
            XCTAssertEqual(unread.failedPlans.count, 1)
            XCTAssertEqual(UpdatesView.screenState(unread), .data, total)
            XCTAssertEqual(
                UpdatesView.unreadableNotes(unread), ["Status summary could not be read"], total)
        }
        try FileManager.default.removeItem(at: status)
        let scanOnly = UpdateStatusService.load(dataDir: dir)
        XCTAssertEqual(scanOnly.failedPlans.count, 1)
        XCTAssertEqual(UpdatesView.screenState(scanOnly), .data, "no summary collected")
    }

    /// The devices half of the same rule: error devices a scan listed are not hidden behind an
    /// empty state because the totals read zero.
    func testListedErrorDevicesAreShownWhenTheTotalsReadZero() throws {
        let (dir, scan) = try dataDirWithScan()
        let zero = #""total": 0, "status_summary": [], "plan_total": 0, "plan_state_summary": []"#
        let device = #"{"name": "Mac-1", "serial": "S1", "device_type": "Computer", "#
            + #""os_version": "15.1", "username": "", "status": "ERROR", "#
            + #""product_key": "15.2", "updated": ""}"#
        try Data("[{\(zero)}]".utf8).write(
            to: dir.appendingPathComponent("update-status/update-status_20261112T120000.json"))
        try Data("[{\(zero), \"error_devices\": [\(device)], \"failed_plans\": []}]".utf8).write(
            to: scan.appendingPathComponent("update-device-failures_20261112T120000.json"))

        let snapshot = UpdateStatusService.load(dataDir: dir)

        XCTAssertEqual(snapshot.errorDevices.count, 1)
        XCTAssertEqual(snapshot.total, 0)
        XCTAssertEqual(snapshot.planTotal, 0)
        XCTAssertEqual(UpdatesView.screenState(snapshot), .data)
    }

    /// The card of a summary that could not be read has its own title, never the one that says
    /// nothing was collected. Read from the source: the card is not hosted in a test.
    func testTheUnreadableCardHasItsOwnTitle() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/Views/UpdatesView.swift"),
            encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "static func unreadableSummaryCard("))
        let card = source[start.upperBound...].prefix(700)
        XCTAssertTrue(
            card.contains(#"title: L("Update status could not be read"),"#), "\(card)")
        XCTAssertFalse(card.contains("No update status data yet"))
    }

    /// A summary file that is there and cannot be read (it does not decode) is not "never
    /// collected", whether or not a scan stands in; a report of no updates reads fine.
    func testASummaryFileThatCannotBeReadIsUnreadableNotUnrun() throws {
        let (dir, scan) = try dataDirWithScan()
        let status = dir.appendingPathComponent("update-status", isDirectory: true)
        // Newer than the readable summary and the scan, so the unread file is the one picked.
        let file = status.appendingPathComponent("update-status_20261112T120000.json")
        XCTAssertFalse(UpdateStatusService.load(dataDir: dir).summaryUnreadable, "baseline")

        try Data("not json".utf8).write(to: file)
        let standingIn = UpdateStatusService.load(dataDir: dir)
        XCTAssertTrue(standingIn.summaryUnreadable)
        let fileDate = FileManager.snapshotDate(of: file)
        XCTAssertNotNil(fileDate)
        let scanFile = scan.appendingPathComponent("update-device-failures_20261111T120000.json")
        XCTAssertNotEqual(
            fileDate, FileManager.snapshotDate(of: scanFile), "so the next line can tell them apart")
        XCTAssertEqual(
            standingIn.sourceDates["update-status"], fileDate, "the unread file's own date")
        XCTAssertEqual(
            UpdatesView.unreadableNotes(standingIn), ["Status summary could not be read"])

        try FileManager.default.removeItem(at: scan)
        let alone = UpdateStatusService.load(dataDir: dir)
        XCTAssertTrue(alone.summaryUnreadable)
        XCTAssertEqual(UpdatesView.screenState(alone), .summaryUnreadable)
        XCTAssertEqual(UpdatesView.unreadableNotes(alone), ["Status summary could not be read"])
        XCTAssertFalse(alone.cacheSource.shouldDisplayBanner,
                       "no date to age: not 'no live data fetched yet' above the note")

        // What the app saves when Jamf Pro reports no updates is a report, not an empty list.
        try Data("""
        [{"total": 0, "status_summary": [], "plan_total": 0, "plan_state_summary": []}]
        """.utf8).write(to: file)
        let nothing = UpdateStatusService.load(dataDir: dir)
        XCTAssertFalse(nothing.summaryUnreadable, "a report of nothing is not an unreadable one")
        XCTAssertEqual(UpdatesView.screenState(nothing), .collectedNothing)
    }

    /// The notes the screen draws: the summary's under every state, the scan's only where no tile
    /// says it, so nothing is said twice.
    func testTheNotesTheScreenDraws() {
        var snapshot = UpdateStatusService.Snapshot.empty
        XCTAssertEqual(UpdatesView.unreadableNotes(snapshot), [])
        snapshot.summaryUnreadable = true
        snapshot.scanFailuresUnreadable = true
        XCTAssertEqual(
            UpdatesView.unreadableNotes(snapshot),
            ["Status summary could not be read", "Failure scan could not be read"])
        let withTiles = UpdateStatusService.Snapshot(
            total: 4, planTotal: 0, statusBreakdown: [], planStateBreakdown: [], errorDevices: [],
            failedPlans: [], sourceFile: URL(fileURLWithPath: "/x"), snapshotDate: nil,
            scanFailuresUnreadable: true, summaryUnreadable: true)
        XCTAssertEqual(UpdatesView.screenState(withTiles), .data)
        XCTAssertEqual(
            UpdatesView.unreadableNotes(withTiles), ["Status summary could not be read"])
    }

    /// A summary that could not be read is its own state under both empty ones: a scan that
    /// stands in with zero totals is not "Jamf Pro reports no managed software updates", and a
    /// summary read as nothing still is.
    func testAnUnreadableSummaryIsItsOwnStateBesideTheEmptyOnes() {
        func empty(unreadable: Bool) -> UpdateStatusService.Snapshot {
            UpdateStatusService.Snapshot(
                total: 0, planTotal: 0, statusBreakdown: [], planStateBreakdown: [],
                errorDevices: [], failedPlans: [], sourceFile: URL(fileURLWithPath: "/x"),
                snapshotDate: nil, summaryUnreadable: unreadable)
        }
        XCTAssertEqual(UpdatesView.screenState(empty(unreadable: false)), .collectedNothing)
        XCTAssertEqual(UpdatesView.screenState(empty(unreadable: true)), .summaryUnreadable)
        var never = UpdateStatusService.Snapshot.empty
        XCTAssertEqual(UpdatesView.screenState(never), .neverCollected)
        never.summaryUnreadable = true
        XCTAssertEqual(UpdatesView.screenState(never), .summaryUnreadable)

        // A scan that stands in and reports no plan_total is still no totals on the screen: not
        // a dash-filled data state under a banner.
        let silent = UpdateStatusService.Snapshot(
            total: 0, planTotal: 0, statusBreakdown: [], planStateBreakdown: [],
            errorDevices: [], failedPlans: [], sourceFile: URL(fileURLWithPath: "/x"),
            snapshotDate: nil, summaryUnreadable: true, planTotalReported: false)
        XCTAssertEqual(UpdatesView.screenState(silent), .summaryUnreadable)
        var readSilent = silent
        readSilent.summaryUnreadable = false
        XCTAssertEqual(UpdatesView.screenState(readSilent), .data, "a read file with no plan_total")
    }

    /// `==` tells a snapshot that could not be read from the empty one.
    func testASnapshotThatCouldNotBeReadIsNotTheEmptyOne() {
        var snapshot = UpdateStatusService.Snapshot.empty
        snapshot.summaryUnreadable = true
        XCTAssertNotEqual(snapshot, .empty)
    }

    /// `error_devices` of the wrong type makes the scan undecodable as a scan; the same file
    /// still decodes as a status report, which used to make it "not unreadable, not available".
    func testAScanWithAMalformedFailureListIsUnreadable() throws {
        let tmp = FileManager.default.temporaryDirectory
        let scanURL = tmp.appendingPathComponent("udf-malformed-\(UUID().uuidString).json")
        try Data("""
        [{"total": 10, "status_summary": [], "plan_total": 0, "plan_state_summary": [],
          "error_devices": "not a list", "failed_plans": []}]
        """.utf8).write(to: scanURL)
        addTeardownBlock { try? FileManager.default.removeItem(at: scanURL) }

        let alone = UpdateStatusService.load(statusURL: nil, failuresURL: scanURL)
        XCTAssertTrue(alone.scanFailuresUnreadable)
        XCTAssertFalse(alone.scanFailuresAvailable)
        XCTAssertNotNil(alone.sourceDates["update-device-failures"])
        // The summary the file also carries is the only data there is, so the screen draws its
        // tiles and the Error Devices caption says the scan could not be read.
        XCTAssertEqual(UpdatesView.screenState(alone), .data)
        XCTAssertNil(UpdatesView.unreadableScanNote(alone))
    }

    /// Under a state with tiles the Error Devices caption says it; under one without, the note.
    func testTheUnreadableScanNoteShowsOnlyWhereNoTileSaysIt() {
        var snapshot = UpdateStatusService.Snapshot.empty
        XCTAssertNil(UpdatesView.unreadableScanNote(snapshot), "no scan file: nothing to say")
        snapshot.scanFailuresUnreadable = true
        XCTAssertEqual(UpdatesView.screenState(snapshot), .neverCollected)
        XCTAssertEqual(UpdatesView.unreadableScanNote(snapshot), "Failure scan could not be read")

        let none = UpdateStatusService.Snapshot(
            total: 0, planTotal: 0, statusBreakdown: [], planStateBreakdown: [], errorDevices: [],
            failedPlans: [], sourceFile: URL(fileURLWithPath: "/x"), snapshotDate: nil,
            scanFailuresUnreadable: true)
        XCTAssertEqual(UpdatesView.screenState(none), .collectedNothing)
        XCTAssertEqual(UpdatesView.unreadableScanNote(none), "Failure scan could not be read")

        let data = UpdateStatusService.Snapshot(
            total: 4, planTotal: 0, statusBreakdown: [], planStateBreakdown: [], errorDevices: [],
            failedPlans: [], sourceFile: URL(fileURLWithPath: "/x"), snapshotDate: nil,
            scanFailuresUnreadable: true)
        XCTAssertEqual(UpdatesView.screenState(data), .data)
        XCTAssertNil(UpdatesView.unreadableScanNote(data), "the Error Devices tile says it")
    }

    /// The card and the notes under it announced at once and cut each other off.
    func testAnUnreadSummaryIsOneAnnouncementWithTheRecovery() {
        var snapshot = UpdateStatusService.Snapshot.empty
        snapshot.summaryUnreadable = true
        snapshot.scanFailuresUnreadable = true
        let spoken = UpdatesView.unreadableSummaryAnnouncement(snapshot)
        XCTAssertTrue(spoken.contains(UpdatesView.unreadableSummaryMessage), spoken)
        XCTAssertTrue(spoken.hasSuffix(" Failure scan could not be read"), spoken)
        XCTAssertFalse(spoken.contains("Status summary could not be read"), spoken)
        XCTAssertNil(UpdatesView.notesAnnouncement(snapshot))

        // With figures on screen the notes speak for themselves.
        var figures = UpdateStatusService.Snapshot(
            total: 3, planTotal: 0, statusBreakdown: [], planStateBreakdown: [],
            errorDevices: [], failedPlans: [], sourceFile: nil, snapshotDate: nil)
        figures.summaryUnreadable = true
        XCTAssertEqual(
            UpdatesView.notesAnnouncement(figures), "Status summary could not be read")
        // Never collected: the note is the only report of an unread failure scan.
        var unrun = UpdateStatusService.Snapshot.empty
        unrun.scanFailuresUnreadable = true
        XCTAssertEqual(UpdatesView.notesAnnouncement(unrun), "Failure scan could not be read")
    }

    /// The note functions above are tested alone, so removing the places that draw them would
    /// leave them green. The screen draws the notes under the two states that show no tile and
    /// above the tiles of the third, the chips take the kinds from `expectedKinds`, and the notes
    /// view draws what `unreadableNotes` returns; the pins read the source, since the view itself
    /// is not rendered here (the preview draws the notes).
    func testTheUpdatesScreenDrawsTheNotesAndTakesItsChipsFromTheRules() throws {
        let source = try String(
            contentsOf: URL(fileURLWithPath: #filePath)
                .deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent()
                .appendingPathComponent("Sources/JamfReports/Views/UpdatesView.swift"),
            encoding: .utf8)
        let note = #"UnreadableScanNote\(snapshot: snapshot\)"#
        for (state, content) in [("collectedNothing", "noUpdateDataState"),
                                 ("neverCollected", "emptyState"),
                                 ("summaryUnreadable", "unreadableSummaryState")] {
            let pinned = #"case \."# + state + #":\s*"# + content + #"\s*"# + note
            XCTAssertNotNil(source.range(of: pinned, options: .regularExpression), state)
        }
        let data = #"case \.data:\s*"# + note + #"\s*kpiGrid"#
        XCTAssertNotNil(source.range(of: data, options: .regularExpression), "data")
        for pinned in [#"expectedKinds:\s*Self\.expectedKinds\(snapshot\)"#,
                       #"let notes = UpdatesView\.unreadableNotes\(snapshot\)\s*ForEach\(notes,"#] {
            XCTAssertNotNil(source.range(of: pinned, options: .regularExpression), pinned)
        }
    }

    func testAFailureScanThatCannotBeReadIsNotSaidToBeUnrun() throws {
        let tmp = FileManager.default.temporaryDirectory
        let statusURL = tmp.appendingPathComponent("us-ok-\(UUID().uuidString).json")
        let scanURL = tmp.appendingPathComponent("udf-bad-\(UUID().uuidString).json")
        try Data("""
        [{"total": 10, "status_summary": [], "plan_total": 0, "plan_state_summary": []}]
        """.utf8).write(to: statusURL)
        try Data("not json".utf8).write(to: scanURL)
        addTeardownBlock {
            try? FileManager.default.removeItem(at: statusURL)
            try? FileManager.default.removeItem(at: scanURL)
        }

        let snapshot = UpdateStatusService.load(statusURL: statusURL, failuresURL: scanURL)
        XCTAssertFalse(snapshot.scanFailuresAvailable)
        XCTAssertTrue(snapshot.scanFailuresUnreadable)
        XCTAssertNotNil(
            snapshot.sourceDates["update-device-failures"],
            "the freshness chip shows the newest file on disk, read or not")
        XCTAssertEqual(
            UpdatesView.errorDevicesCaption(available: false, unreadable: true),
            "Failure scan could not be read")
        XCTAssertEqual(
            UpdatesView.errorDevicesCaption(available: false, unreadable: false),
            "Failure scan not run")
        XCTAssertEqual(
            UpdatesView.errorDevicesCaption(available: true, unreadable: false),
            "Device-level failures")

        let unrun = UpdateStatusService.load(statusURL: statusURL, failuresURL: nil)
        XCTAssertFalse(unrun.scanFailuresUnreadable, "no failure file at all is not unreadable")
        XCTAssertNil(unrun.sourceDates["update-device-failures"], "no file, no date")
    }

    func testScanWithBothListsNullIsAScanWithNoFailures() throws {
        let json = """
        [{"total": 10, "status_summary": [], "error_devices": null,
          "plan_total": 0, "plan_state_summary": null, "failed_plans": null}]
        """
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("udf-nulls-\(UUID().uuidString).json")
        try Data(json.utf8).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }

        let snapshot = try XCTUnwrap(UpdateStatusService.load(from: url))
        XCTAssertTrue(snapshot.scanFailuresAvailable, "null lists are 'scanned, none found'")
        XCTAssertTrue(snapshot.failedPlans.isEmpty)
    }

    func testSummaryWithoutFailureKeysIsNotMistakenForAScan() throws {
        let json = """
        [{"total": 10, "status_summary": [], "plan_total": 0, "plan_state_summary": []}]
        """
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("us-plain-\(UUID().uuidString).json")
        try Data(json.utf8).write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }

        let snapshot = try XCTUnwrap(UpdateStatusService.load(from: url))
        XCTAssertFalse(snapshot.scanFailuresAvailable)
    }

    // MARK: - CacheSource derivation

    func testCacheSourceWithNilSnapshotDate() {
        let snapshot = UpdateStatusService.Snapshot(
            total: 0,
            planTotal: 0,
            statusBreakdown: [],
            planStateBreakdown: [],
            errorDevices: [],
            failedPlans: [],
            sourceFile: nil,
            snapshotDate: nil
        )
        XCTAssertEqual(snapshot.cacheSource, .neverFetchedLive)
    }

    func testCacheSourceWithFreshSnapshotDate() {
        let recent = Date(timeIntervalSinceNow: -1800) // 30 minutes ago
        let snapshot = UpdateStatusService.Snapshot(
            total: 0,
            planTotal: 0,
            statusBreakdown: [],
            planStateBreakdown: [],
            errorDevices: [],
            failedPlans: [],
            sourceFile: nil,
            snapshotDate: recent
        )
        XCTAssertEqual(snapshot.cacheSource, .fresh)
    }

    func testCacheSourceWithStaleSnapshotDate() {
        let stale = Date(timeIntervalSinceNow: -7 * 86_400) // past the inventory tier's 6 days
        let snapshot = UpdateStatusService.Snapshot(
            total: 0,
            planTotal: 0,
            statusBreakdown: [],
            planStateBreakdown: [],
            errorDevices: [],
            failedPlans: [],
            sourceFile: nil,
            snapshotDate: stale
        )
        XCTAssertEqual(snapshot.cacheSource, .stale(at: stale))
    }

    // MARK: - Snapshot equality

    /// `==` must include `snapshotDate`: two snapshots identical except for the
    /// date drive different `cacheSource` states, so equality that ignored the
    /// date would suppress a stale->fresh banner flip.
    func testSnapshotEqualityDistinguishesSnapshotDate() {
        func make(_ date: Date?) -> UpdateStatusService.Snapshot {
            UpdateStatusService.Snapshot(
                total: 1,
                planTotal: 1,
                statusBreakdown: [],
                planStateBreakdown: [],
                errorDevices: [],
                failedPlans: [],
                sourceFile: nil,
                snapshotDate: date
            )
        }
        let fresh = Date(timeIntervalSinceNow: -1800)
        let stale = Date(timeIntervalSinceNow: -48 * 3600)
        XCTAssertNotEqual(make(fresh), make(stale))
        XCTAssertEqual(make(fresh), make(fresh))
    }

    func testUpdateStatusServiceReturnsEmptyForMissingFile() throws {
        let snapshot = UpdateStatusService.load(profile: "nonexistent-profile")
        XCTAssertEqual(snapshot, .empty)
        XCTAssertEqual(snapshot.total, 0)
        XCTAssertEqual(snapshot.planTotal, 0)
        XCTAssertTrue(snapshot.statusBreakdown.isEmpty)
        XCTAssertTrue(snapshot.planStateBreakdown.isEmpty)
        XCTAssertTrue(snapshot.errorDevices.isEmpty)
        XCTAssertTrue(snapshot.failedPlans.isEmpty)
    }
}