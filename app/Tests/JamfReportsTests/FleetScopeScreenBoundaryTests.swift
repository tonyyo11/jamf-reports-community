import Foundation
import XCTest
@testable import JamfReports

/// The screens' side of the scope (unmanaged-exclusion design, Decisions 4 and 6): the one read a
/// screen makes of the saved setting, the note a whole-fleet screen draws from it, and a screen
/// walked across a flip of the switch, a profile change and an unreadable config.yaml.
@MainActor
final class FleetScopeScreenBoundaryTests: XCTestCase {

    private nonisolated(unsafe) var fixture: FleetScopeWorkspace!
    private let profile = "fleetscopeboundary"

    override func setUpWithError() throws {
        try super.setUpWithError()
        fixture = try FleetScopeWorkspace(profile: profile, test: self)
    }

    private func liveStore() -> WorkspaceStore {
        let store = WorkspaceStore()
        store.profile = profile
        store.demoMode = false
        return store
    }

    private func setConfig(_ text: String) throws {
        try text.write(
            to: fixture.workspace.appendingPathComponent("config.yaml"),
            atomically: true, encoding: .utf8)
    }

    // MARK: The note a whole-fleet screen draws

    func testAWholeFleetScreenSaysItsFiguresCountEveryDeviceOnlyWithTheSwitchOn() throws {
        let note = FleetScopeNote.wholeFleetScreen(scope: FleetScopeWorkspace.on)
        XCTAssertEqual(
            note?.sentences, ["This screen counts every device, unmanaged ones included."],
            "a screen of whole-fleet figures says so of the screen and names no figure")
        XCTAssertEqual(try XCTUnwrap(note).countsEveryDevice, true)
        XCTAssertEqual(ScopeFootnote.symbol([note]), "eye", "nothing was left out")
        XCTAssertNil(FleetScopeNote.wholeFleetScreen(scope: .whole))
    }

    func testAWholeFleetScreenSaysTheMacsCouldNotBeCountedWhenConfigCouldNotBeRead() {
        var unreadable = FleetScope.whole
        unreadable.unreadable = true
        XCTAssertEqual(
            FleetScopeNote.wholeFleetScreen(scope: unreadable)?.sentences,
            ["Unmanaged Macs could not be counted this run."])
    }

    // MARK: The one read a screen makes

    func testTheScopeAScreenReadsIsTheSavedSetting() async throws {
        let store = liveStore()
        let on = await ScreenLoad.scope(of: store, stillCurrent: { true })
        XCTAssertEqual(on?.excludesUnmanaged, true)
        try setConfig("")
        let off = await ScreenLoad.scope(of: store, stillCurrent: { true })
        XCTAssertEqual(off?.excludesUnmanaged, false)
    }

    func testAnUnreadableConfigIsReadAsTheWholeFleetWithTheFlagSet() async throws {
        // A config.yaml the loader refuses (bigger than it reads) is unreadable, never "off".
        try setConfig(
            "devices:\n  exclude_unmanaged: true\n#"
                + String(repeating: "x", count: ConfigLoader.maxConfigBytes))
        let scope = await ScreenLoad.scope(of: liveStore(), stillCurrent: { true })
        XCTAssertEqual(scope?.unreadable, true)
        XCTAssertEqual(scope?.excludesUnmanaged, false)
    }

    func testAReadThatOutlivedItsScreenIsDropped() async {
        let store = liveStore()
        let result = await ScreenLoad.scope(of: store, stillCurrent: { false })
        XCTAssertNil(result, "the profile moved on while the file was read")
    }

    // MARK: Every screen goes through that read

    private static let paintedReaders: Set<String> = [
        "OutreachView.swift", "AuditView.swift", "SecurityPostureView.swift",
        "ConfigScoreFactorsCard.swift",
    ]

    /// The class guard: a screen that read the scope itself would assign it after the await with
    /// no check that its profile is still the one it asked for.
    func testNoScreenReadsTheScopeOutsideTheOneStaleCheckedRead() throws {
        let views = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views")
        var offenders: [String] = []
        for case let url as URL in try XCTUnwrap(FileManager.default.enumerator(
            at: views, includingPropertiesForKeys: nil)) where url.pathExtension == "swift" {
            let text = try String(contentsOf: url, encoding: .utf8)
            if text.contains(".fleetScopeForDevices()") { offenders.append(url.lastPathComponent) }
            // A screen that loads the file itself skips the check; these read it inside a
            // `ScreenLoad.paint` read that checks its own key, or are a loader.
            if text.contains("FleetScope.load("), !Self.paintedReaders.contains(url.lastPathComponent) {
                offenders.append(url.lastPathComponent)
            }
        }
        XCTAssertEqual(offenders, [], "read the scope through ScreenLoad.scope(of:stillCurrent:)")
    }

    /// Each screen that reads the saved scope, and the statements that restart its read when a
    /// save or a collect may have moved it: the key sits inside the `.task(id:)` or `.onChange`
    /// that runs the read (or, for the three that build the id elsewhere, in the helper the id
    /// names). A screen keyed on its profile alone shows the old setting until a tab switch.
    private static let restartingStatements: [String: [String]] = [
        "AuditView.swift": [#"\.onChange\(of: workspace\.savedScopeLoadKey\(\)\)"#],
        "CompliancePostureView.swift": [
            #"\.task\(id: workspace\.savedScopeLoadKey\(reloads: reloads\)\)"#],
        "OutreachView.swift": [
            #"\.task\(id: workspace\.savedScopeLoadKey\(reloads: reloads\)\)"#],
        "SecurityPostureView.swift": [
            #"\.task\(id: workspace\.savedScopeLoadKey\(reloads: reloads\)\)"#],
        "TrendsView.swift": [
            #"\.task\(id: workspaceStore\.savedScopeLoadKey\(reloads: reloadCount\)\)"#],
        "ConfigScoreFactorsCard.swift": [
            #"\.task\(id: reloadKey\(factors\)\)"#,
            #"\[workspace\.savedScopeLoadKey\(\)\] \+ factors"#],
        "OverviewView+Layout.swift": [#"health: workspace\.overviewHealthLoadKey"#],
        "SchoolOverviewView.swift": [
            #"\.task\(id: "\\\(dataSource\)\|\\\(reloads\)\|\\\(scopeKey\)"\)"#,
            #""\\\(workspace\.overviewReloadCount\)""#],
        "WholeFleetCaption.swift": [#"loadKey: workspace\.overviewHealthLoadKey"#],
    ]

    /// Code only: whole-line comments and trailing comments dropped, so a comment that names
    /// the key cannot satisfy the scan.
    private func codeOnly(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> String in
                let text = String(line)
                guard let comment = text.range(of: " //") else { return text }
                return String(text[..<comment.lowerBound])
            }
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    func testEveryScreenThatReadsTheSavedScopeReloadsItOnASaveOrACollect() throws {
        let views = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views")
        var readers: Set<String> = []
        for case let url as URL in try XCTUnwrap(FileManager.default.enumerator(
            at: views, includingPropertiesForKeys: nil)) where url.pathExtension == "swift" {
            // Not the line that loads the Mac list (`loadFleetDevices`), which keys on the same
            // store key for a read that is not the scope's. `FleetScope(config:)` is the card
            // that decodes config.yaml once and builds its scope from that decode.
            let text = try codeOnly(url).split(separator: "\n")
                .filter { !$0.contains("loadFleetDevices") }.joined(separator: "\n")
            guard text.contains("FleetScope.load(") || text.contains("ScreenLoad.scope(")
                || text.contains("FleetScope(config:") else { continue }
            readers.insert(url.lastPathComponent)
            let wanted = Self.restartingStatements[url.lastPathComponent]
            XCTAssertNotNil(wanted, "\(url.lastPathComponent) reads the saved scope: name how its "
                + "read restarts in restartingStatements")
            for pattern in wanted ?? [] {
                XCTAssertNotNil(
                    text.range(of: pattern, options: .regularExpression),
                    "\(url.lastPathComponent): no code line matches \(pattern)")
            }
        }
        XCTAssertEqual(readers, Set(Self.restartingStatements.keys),
                       "a listed screen no longer reads the saved scope, or a reader is unlisted")
    }

    /// The save leg of the key: a config save raises the count the key reads, and the read the
    /// screens then make sees the saved setting.
    func testASavedConfigMovesTheKeyAndTheScopeReadSeesTheNewSetting() async throws {
        let store = WorkspaceStore(
            demoMode: false, tickerRegistrar: StubTickerRegistrar(),
            jamfCLIProfileNames: { [] }, discoverProfiles: { [] }, jamfCLIInstallation: { nil })
        store.profile = profile
        try await store.loadConfig()
        XCTAssertTrue(store.configState.excludeUnmanaged, "set up: the fixture has the switch on")
        let before = store.savedScopeLoadKey()
        store.configState.excludeUnmanaged = false
        try await store.saveConfig()
        XCTAssertNotEqual(before, store.savedScopeLoadKey(), "a save restarts the screens' reads")
        let scope = await ScreenLoad.scope(of: store, stillCurrent: { true })
        XCTAssertEqual(scope?.excludesUnmanaged, false)
    }

    /// The Security Posture fixes live at their call sites in the view: the empty state asks the
    /// service's rule before it draws Action Items, and the exposure headline and the chart's
    /// export footnote both count against `versionRowsTotal`, and a row's list is told when its
    /// count is a floor.
    func testSecurityPostureCallsTheHelpersThatCarryItsScopeFixes() throws {
        let view = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports/Views/SecurityPostureView.swift")
        // Code only: a call that is commented out must not satisfy the scan.
        let source = try String(contentsOf: view, encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
        for call in [
            #"if Self\.showsActionItemsWithNoKeptMac\(snapshot\) \{ actionItemsCard \}"#,
            #"Self\.exposureHeadline\(exposure, total: Self\.versionRowsTotal\(snapshot\)\)"#,
            #"let total = Self\.versionRowsTotal\(snapshot\)"#,
            #"total: total, demo: workspace\.demoMode"#,
            #"Self\.cveList\(row\.cves, isFloor: row\.countIsFloor\)"#,
        ] {
            XCTAssertNotNil(
                source.range(of: call, options: .regularExpression), "no call site: \(call)")
        }
    }

    func testTheSavedScopeKeyMovesWithASaveACollectAndARefresh() throws {
        let store = liveStore()
        let first = store.savedScopeLoadKey()
        XCTAssertNotEqual(first, store.savedScopeLoadKey(reloads: 1), "Refresh")
        store.noteBackgroundRunEnded(for: profile)
        XCTAssertNotEqual(first, store.savedScopeLoadKey(), "a run or collect ending")
    }

    /// Overview reads the saved scope inside its live-sections read, so the end of a config save
    /// or a collect (each raises `overviewReloadCount`) has to restart that read, as it does for
    /// Trends, Fleet and the School overview. This covers the key the read restarts on, with
    /// `noteBackgroundRunEnded` standing in for the bump; the save raising it is
    /// `testASavedConfigMovesTheKeyAndTheScopeReadSeesTheNewSetting`.
    func testOverviewReadsItsSavedScopeAgainWhenTheReloadCountMoves() throws {
        let store = liveStore()
        let before = OverviewView.liveTaskKey(
            health: store.overviewHealthLoadKey, loaded: true, sections: "devices")
        store.noteBackgroundRunEnded(for: profile)
        XCTAssertNotEqual(
            before,
            OverviewView.liveTaskKey(
                health: store.overviewHealthLoadKey, loaded: true, sections: "devices"))
        // The wiring: the id is built from that key, and the live read restarts on the id.
        func code(_ file: String) throws -> String {
            try String(
                contentsOf: URL(fileURLWithPath: #filePath)
                    .deletingLastPathComponent().deletingLastPathComponent()
                    .deletingLastPathComponent()
                    .appendingPathComponent("Sources/JamfReports/Views/\(file)"),
                encoding: .utf8)
                .split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
                .joined(separator: "\n")
        }
        let body = try XCTUnwrap(code("OverviewView+Layout.swift")
            .components(separatedBy: "var liveTaskID").last?
            .components(separatedBy: "static func liveTaskKey").first)
        XCTAssertTrue(
            body.contains("health: workspace.overviewHealthLoadKey"),
            "the live task's id is built from the key every other screen reloads on")
        XCTAssertTrue(try code("OverviewView.swift").contains(".task(id: liveTaskID)"))
    }

    // MARK: Links from whole-fleet figures

    /// A figure that counts every device opens a list that does too: the list's own switch
    /// ("Include unmanaged devices") starts on, so the list shows the figure's devices.
    func testALinkFromAWholeFleetFigureOpensTheListWithUnmanagedDevicesIncluded() throws {
        let row = OSDistribution(version: "macOS 15.4", count: 3, pct: 60, colorHex: 0,
                                 current: true, release: "15.4")
        let osRow = try XCTUnwrap(OverviewView.osReleaseQuery(row, opensDeviceList: true))
        XCTAssertTrue(osRow.listsWholeFleet)
        XCTAssertTrue(PatchView.failuresQuery(4).listsWholeFleet)
    }

    /// A figure the scope already narrowed keeps the list scoped, as before.
    func testALinkFromAScopedFigureKeepsTheListScoped() {
        XCTAssertFalse(DeviceQuery().listsWholeFleet)
        XCTAssertFalse(DeviceQuery(shown: ShownFigure(count: 2, figure: .fleet)).listsWholeFleet)
    }

    /// The Open Devices row follows the P0 and P1 counts, which the Security Posture note names as
    /// whole fleet; those count failures, not Macs, so the link carries no figure to compare.
    func testTheSecurityGapLinkOpensTheListWithUnmanagedDevicesIncluded() {
        let query = SecurityPostureView.securityGapQuery
        XCTAssertTrue(query.listsWholeFleet)
        XCTAssertNil(query.shown)
    }

    /// The exposure rows count the `os_version` rows of `security`, which the Security Posture
    /// note names as whole fleet.
    func testAnExposureRowLinkOpensTheListWithUnmanagedDevicesIncluded() {
        let row = ExploitedExposure.Version(
            version: "15.3", macs: 4, cves: ["CVE-2026-0001"], fixedIn: "15.7")
        let query = SecurityPostureView.exposureQuery(row)
        XCTAssertTrue(query.listsWholeFleet)
        XCTAssertEqual(query.shown?.count, 4)
    }

    /// Every figure on these links counts every device (or every Mac a product reports) whatever
    /// the switch says, so each opens the list with unmanaged devices in, and the list takes that
    /// from the link. A link from a figure the scope narrowed does not.
    func testEveryLinkFromAWholeFleetFigureOpensTheListWithUnmanagedDevicesIncluded() throws {
        XCTAssertEqual(OverviewView.allMacsQuery(opensDeviceList: true)?.listsWholeFleet, true)
        let finding = ProtectAgentHealth.Finding(
            share: MobileSummary.Share(met: 2, of: 9), baseline: nil, notEvaluated: nil)
        let protect = try XCTUnwrap(
            ProtectAgentsCard.query(finding, .agentDisconnected, opensDeviceList: true))
        XCTAssertTrue(protect.listsWholeFleet)
        // The Trends cards: a Devices link is whole fleet exactly where the figure counts every
        // device, and `scopeReach` is where that is said.
        var devicesLinks = 0
        for metric in TrendSeries.Metric.allCases {
            for link in OverviewView.relatedDestinations(for: metric, shown: 3) where link.tab == .devices {
                let query = try XCTUnwrap(link.query, "\(metric)")
                XCTAssertEqual(query.listsWholeFleet, metric.scopeReach == .none, "\(metric)")
                devicesLinks += 1
            }
        }
        XCTAssertGreaterThanOrEqual(devicesLinks, 10)
        // The Security Posture tiles count every Mac unless the scope recounted their shares.
        XCTAssertTrue(SecurityPostureView.tileQuery(recounted: false).listsWholeFleet)
        XCTAssertFalse(SecurityPostureView.tileQuery(
            .reading(.fileVault, .off), recounted: true).listsWholeFleet)
        XCTAssertTrue(DeviceListView.includesUnmanaged(opening: protect))
        XCTAssertFalse(DeviceListView.includesUnmanaged(opening: DeviceQuery(platforms: [.macOS])))
    }

    // MARK: The School Overview's note

    func testTheSchoolOverviewNoteFollowsTheSwitchAndSaysWhenConfigCouldNotBeRead() {
        let snapshot = DemoData.schoolSnapshot
        XCTAssertNil(SchoolOverviewView.scopeNote(snapshot: snapshot, scope: .whole))
        XCTAssertNotNil(SchoolOverviewView.scopeNote(snapshot: snapshot, scope: FleetScopeWorkspace.on))
        var unreadable = FleetScope.whole
        unreadable.unreadable = true
        let note = SchoolOverviewView.scopeNote(snapshot: snapshot, scope: unreadable)
        XCTAssertEqual(
            note?.sentences,
            ["Unmanaged Macs could not be counted this run.",
             "Unmanaged mobile devices could not be counted this run."])
    }

    /// A district with no Macs is not told its unmanaged Macs could not be counted, and one with
    /// no mobile devices is not told of mobile ones; Present reads the same snapshot the same way.
    /// The caption modifier every whole-fleet screen carries reads the saved setting again when
    /// the workspace, a collect or config save, or Refresh moves its key, and clears first when the
    /// workspace changes (screens review, the modifier's real triggers).
    func testTheWholeFleetCaptionReadsAgainOnEveryTriggerAndClearsOnAWorkspaceChange() {
        let store = liveStore()
        let source = WholeFleetCaption.dataSource(demoMode: store.demoMode, profile: store.profile)
        let base = WholeFleetCaption.readKey(
            dataSource: source, loadKey: store.overviewHealthLoadKey, refreshes: 0)
        XCTAssertEqual(
            base, WholeFleetCaption.readKey(
                dataSource: source, loadKey: store.overviewHealthLoadKey, refreshes: 0),
            "nothing moved, so the setting is not read again")
        XCTAssertNotEqual(
            base, WholeFleetCaption.readKey(
                dataSource: source, loadKey: store.overviewHealthLoadKey, refreshes: 1), "Refresh")
        XCTAssertNotEqual(
            base, WholeFleetCaption.readKey(
                dataSource: source, loadKey: store.overviewHealthLoadKey + "|saved", refreshes: 0),
            "a collect or a config save")
        let other = WholeFleetCaption.dataSource(demoMode: store.demoMode, profile: "another")
        XCTAssertNotEqual(source, other, "another workspace clears the caption")
        XCTAssertNotEqual(
            source, WholeFleetCaption.dataSource(demoMode: !store.demoMode, profile: store.profile),
            "demo mode on or off clears it")
        XCTAssertNotEqual(
            base, WholeFleetCaption.readKey(
                dataSource: other, loadKey: store.overviewHealthLoadKey, refreshes: 0))
    }

    func testAnUnreadableConfigNamesOnlyThePopulationsTheDistrictHas() {
        var unreadable = FleetScope.whole
        unreadable.unreadable = true
        var mobileOnly = DemoData.schoolSnapshot
        mobileOnly.devices = mobileOnly.devices.filter { $0.platform != "macOS" }
        XCTAssertFalse(mobileOnly.devices.isEmpty)
        XCTAssertEqual(
            SchoolOverviewView.scopeNote(snapshot: mobileOnly, scope: unreadable)?.sentences,
            ["Unmanaged mobile devices could not be counted this run."])
        var macsOnly = DemoData.schoolSnapshot
        macsOnly.devices = macsOnly.devices.filter { $0.platform == "macOS" }
        XCTAssertFalse(macsOnly.devices.isEmpty)
        XCTAssertEqual(
            SchoolOverviewView.scopeNote(snapshot: macsOnly, scope: unreadable)?.sentences,
            ["Unmanaged Macs could not be counted this run."])
        XCTAssertEqual(mobileOnly.unreadableScopeNote, SchoolOverviewView.scopeNote(
            snapshot: mobileOnly, scope: unreadable), "one note for both surfaces")
    }

    func testAnUnreadableConfigWithNoDevicesReadCountsBothPopulationsAsUncounted() {
        var unreadable = FleetScope.whole
        unreadable.unreadable = true
        let both = ["Unmanaged Macs could not be counted this run.",
                    "Unmanaged mobile devices could not be counted this run."]
        let none = SchoolFleetService.Snapshot.empty
        XCTAssertEqual(
            SchoolOverviewView.scopeNote(snapshot: none, scope: unreadable)?.sentences, both,
            "no devices snapshot is unknown inventory, not a district with no Macs")
        var cutOff = DemoData.schoolSnapshot
        cutOff.devices = []
        cutOff.unreadable = [SchoolFleetService.devicesKind]
        XCTAssertEqual(
            SchoolOverviewView.scopeNote(snapshot: cutOff, scope: unreadable)?.sentences, both,
            "a devices snapshot that could not be read is the same")
        var readEmpty = DemoData.schoolSnapshot
        readEmpty.devices = []
        XCTAssertEqual(
            SchoolOverviewView.scopeNote(snapshot: readEmpty, scope: unreadable)?.sentences, [],
            "a snapshot read with no device is a district with none")
    }

    func testTheDemoReadsTheLiveSettingNotAFile() async {
        let store = WorkspaceStore(demoMode: true)
        store.configState.excludeUnmanaged = true
        let scope = await ScreenLoad.scope(of: store, stillCurrent: { true })
        XCTAssertEqual(scope?.excludesUnmanaged, true)
    }
}
