import WebKit
import XCTest
@testable import JamfReports

/// Fulfils its expectation when the web view finishes (or fails) loading.
private final class LoadSignal: NSObject, WKNavigationDelegate {
    private let loaded: XCTestExpectation
    init(_ loaded: XCTestExpectation) { self.loaded = loaded }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded.fulfill() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        loaded.fulfill()
    }
}

/// The report defects the HTML persona review found on the committed fixtures: a share with no
/// stated base, a patching summary that read "not measured" as 0, a mobile family that vanished
/// from the cards, colours below AA, and a blank cell.
@MainActor
final class HtmlReportPersonaFixesTests: XCTestCase {
    /// The nine fixture kinds `verify` stages, as a report's data folder.
    private func fixtureReport(config: String = "") throws -> HtmlReport {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("HtmlPersonaFixes-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let dataDir = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
        for (kind, folder) in [
            ("overview", "overview"), ("security", "security"), ("patch-status", "patch-status"),
            ("policy-status", "policy-status"), ("computers-list", "computers"),
            ("mobile-devices-list", "mobile-devices-list"),
        ] {
            try TestFixtures.copyDir(
                "jamf-cli-data/\(kind)", to: dataDir.appendingPathComponent(folder))
        }
        return HtmlReport(config: try ConfigLoader.loadFromString(config), dataDir: dataDir)
    }

    private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    // MARK: - A share names its base

    func testAShareWithUnreportedMacsNamesItsBaseAndThem() throws {
        let report = try fixtureReport()
        let inputs = report.loadInputs(for: Set(SectionID.allCases))
        let html = report.buildSecurityControls(inputs).html
        XCTAssertTrue(html.contains("on for 1 of 101 Macs"), html)
        XCTAssertTrue(html.contains("not reported: 100"), html)
    }

    /// With no Mac reporting a control there is no share to name a base for: no figure, no
    /// colour and no "on for 0 of N" line, only how many did not report.
    func testATileNoMacReportedHasNoFigureColourOrBaseLine() throws {
        let report = HtmlReport(
            config: ReportConfig().withDefaults(),
            dataDir: URL(fileURLWithPath: "/tmp/nonexistent"))
        let fleet = SecurityFleetCounts(
            totalDevices: 10,
            controls: [
                .sip: .init(level: .fail, on: 0, fail: 0, warning: 0, notReported: 10),
                .firewall: .init(level: .fail, on: 4, fail: 5, warning: 0, notReported: 1),
            ],
            fileVaultOffHardwareEncrypted: 0)
        let html = report.buildSummaryTiles(
            total: 10, fileVaultPct: nil, sipPct: nil, firewallPct: 40, gatekeeperPct: nil,
            fleet: fleet)
        let tiles = html.components(separatedBy: "<div class=\"tile ").dropFirst()
        let sip = try XCTUnwrap(tiles.first { $0.contains(">SIP<") })
        XCTAssertTrue(sip.hasPrefix("\">"), "no colour class: \(sip)")
        XCTAssertTrue(sip.contains("tile-value\">\u{2014}<"), sip)
        XCTAssertTrue(sip.contains("not reported: 10"), sip)
        XCTAssertFalse(sip.contains("on for"), sip)
        let firewall = try XCTUnwrap(tiles.first { $0.contains(">Firewall<") })
        XCTAssertTrue(firewall.contains("on for 4 of 10 Macs"), firewall)
        XCTAssertTrue(firewall.contains("not reported: 1"), firewall)
    }

    /// A control most Macs did not report is not "on track" however clean the few that did
    /// are; failures and warnings that were measured still show, and exactly half is not most.
    func testATileMostMacsLeftUnreportedIsNeverOnTrack() throws {
        let report = HtmlReport(
            config: ReportConfig().withDefaults(),
            dataDir: URL(fileURLWithPath: "/tmp/nonexistent"))
        let fleet = SecurityFleetCounts(
            totalDevices: 100,
            controls: [
                .sip: .init(level: .fail, on: 1, fail: 0, warning: 0, notReported: 99),
                .firewall: .init(level: .fail, on: 50, fail: 0, warning: 0, notReported: 50),
                .gatekeeper: .init(level: .fail, on: 1, fail: 0, warning: 1, notReported: 98),
                .fileVault: .init(level: .fail, on: 0, fail: 40, warning: 0, notReported: 60),
            ],
            fileVaultOffHardwareEncrypted: 0)
        let html = report.buildSummaryTiles(
            total: 100, fileVaultPct: 0, sipPct: 1, firewallPct: 50, gatekeeperPct: 1,
            fleet: fleet)
        let tiles = html.components(separatedBy: "<div class=\"tile ").dropFirst()
        func tile(_ label: String) throws -> String {
            try XCTUnwrap(tiles.first { $0.contains(">\(label)<") })
        }
        let sip = try tile("SIP")
        XCTAssertTrue(sip.hasPrefix("\">"), "no colour class: \(sip)")
        XCTAssertFalse(sip.contains("On track"), sip)
        XCTAssertTrue(sip.contains("tile-value\">1.0%<"), sip)
        XCTAssertTrue(sip.contains("not reported: 99"), sip)
        XCTAssertTrue(try tile("Firewall").hasPrefix("ok\""), "half is not most")
        XCTAssertTrue(try tile("Firewall").contains("On track"))
        XCTAssertTrue(try tile("Gatekeeper").hasPrefix("warn\""), "a measured warning stays")
        let fileVault = try tile("FileVault")
        XCTAssertTrue(fileVault.hasPrefix("bad\""), "a measured failure stays: \(fileVault)")
        XCTAssertTrue(fileVault.contains("Needs action"), fileVault)
    }

    func testTheFixtureSIPTileMostlyUnreportedHasNoStatus() throws {
        let report = try fixtureReport()
        let inputs = report.loadInputs(for: Set(SectionID.allCases))
        let html = report.buildSecurityControls(inputs).html
        let tiles = html.components(separatedBy: "<div class=\"tile ").dropFirst()
        let sip = try XCTUnwrap(tiles.first { $0.contains(">SIP<") })
        XCTAssertTrue(sip.hasPrefix("\">"), "no colour class: \(sip)")
        XCTAssertFalse(sip.contains("On track"), sip)
        XCTAssertTrue(sip.contains("not reported: 100"), sip)
    }

    func testATileStatesItsStatusInWordsAsWellAsColour() {
        let report = HtmlReport(
            config: ReportConfig().withDefaults(),
            dataDir: URL(fileURLWithPath: "/tmp/nonexistent"))
        let html = report.buildSummaryTiles(
            total: 10, fileVaultPct: 100, sipPct: 85, firewallPct: 40, gatekeeperPct: nil,
            fleet: nil)
        XCTAssertTrue(html.contains("On track"), html)
        XCTAssertTrue(html.contains("Check"), html)
        XCTAssertTrue(html.contains("Needs action"), html)
        XCTAssertEqual(html.components(separatedBy: "On track").count, 2, "one tile only")
    }

    // MARK: - Two sources, two figures

    func testTheHeaderNamesTheSourceWhenTheMacCountsDiffer() throws {
        let report = try fixtureReport()
        let inputs = report.loadInputs(for: Set(SectionID.allCases))
        XCTAssertTrue(inputs.macCountsDiffer, "3 computers rows against 101 in the security report")
        let facts = report.headerFacts(inputs, profile: "")
        XCTAssertEqual(facts.first { $0.label == "Macs" }?.value, "3 (computers list)")
        XCTAssertTrue(
            report.buildSecurityControls(inputs).html.contains("from the security report"))
    }

    func testTheP0SentenceNamesTheMacsBehindTheGaps() throws {
        let report = try fixtureReport()
        var inputs = report.loadInputs(for: Set(SectionID.allCases))
        let text = report.attentionItems(inputs, shown: Set(SectionID.allCases))
            .map(\.text).first { $0.contains("P0 security gap") }
        XCTAssertNotNil(text)
        XCTAssertTrue(text?.hasPrefix("102 P0 security gaps on 101 Macs in the security report")
                        == true, text ?? "")
        // With one Mac count in the report there is nothing to tell apart.
        inputs.totalDevices = inputs.macRows.count
        XCTAssertFalse(inputs.macCountsDiffer)
        let same = report.attentionItems(inputs, shown: Set(SectionID.allCases))
            .map(\.text).first { $0.contains("P0 security gap") }
        XCTAssertTrue(same?.contains(" Macs need action") == true, same ?? "")
        XCTAssertFalse(same?.contains("security report") == true, same ?? "")
    }

    // MARK: - A source older than the cache limit is not shown as collected with the rest

    func testASecuritySnapshotOlderThanTheCacheLimitIsNamedInTheHeaderAndTheSection() throws {
        var report = try fixtureReport()
        report.now = date("2026-12-20T12:00:00Z")
        let inputs = report.loadInputs(for: Set(SectionID.allCases))
        // The mobile list carries the same April stamp; it used to be judged by the copy's
        // modification time and so never flagged.
        XCTAssertEqual(inputs.staleSources.map(\.kind), ["security", "mobile-devices-list"])
        let older = try XCTUnwrap(
            report.headerFacts(inputs, profile: "").first { $0.label == "Older data" })
        XCTAssertTrue(older.value.hasPrefix("Security report, Apr 13, 2026"), older.value)
        let html = report.buildSecurityControls(inputs).html
        XCTAssertTrue(html.contains("The security report is from Apr 13, 2026"), html)
        XCTAssertTrue(html.contains("more than 7 days before this report"), html)
    }

    /// The mobile list and profiles that do not read date nothing: the older inventory the rows
    /// came from does, for the snapshot and for the report's source line.
    func testAnUnreadMobileListDatesNeitherTheSnapshotNorTheReportSource() throws {
        let dataDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HtmlMobileDate-\(UUID().uuidString)", isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dataDir) }
        let rows = #"[{"general": {"udid": "u1", "displayName": "Pad", "managed": true}}]"#
        for (kind, stamp, json) in [
            (MobileFleetService.legacyInventoryKind, "20261001T120000", rows),
            (MobileFleetService.deviceKind, "20261222T120000", "{"),
            ("classic-ios-profiles", "20261223T120000", "{"),
        ] {
            let folder = dataDir.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(json.utf8).write(to: folder.appendingPathComponent("\(kind)_\(stamp).json"))
        }
        let day = { (date: Date?) -> String in
            guard let date else { return "none" }
            let parts = Calendar(identifier: .gregorian).dateComponents([.month, .day], from: date)
            return "\(parts.month ?? 0)-\(parts.day ?? 0)"
        }
        XCTAssertEqual(day(MobileFleetService.load(dataDir: dataDir).snapshotDate), "10-1")
        let report = HtmlReport(config: ReportConfig().withDefaults(), dataDir: dataDir)
        let source = report.loadInputs(for: Set(SectionID.allCases)).sources
            .first { $0.label == "Mobile devices" }
        XCTAssertEqual(day(try XCTUnwrap(source).date), "10-1")
    }

    /// Leaving unmanaged devices out keeps the date the rows came with, so the mobile source
    /// stays dated and an old collection still says so.
    func testAScopedMobileSnapshotKeepsItsDateAndStillWarnsThatItIsOld() throws {
        var report = try fixtureReport(config: "devices:\n  exclude_unmanaged: true\n")
        report.now = date("2026-12-20T12:00:00Z")
        let kind = MobileFleetService.deviceKind
        let folder = report.dataDir.appendingPathComponent(kind)
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            try FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        let rows = #"[{"mobileDeviceId": "1", "general": {"udid": "u1", "managed": true}},"#
            + #" {"mobileDeviceId": "2", "general": {"udid": "u2", "managed": false}}]"#
        try Data(rows.utf8)
            .write(to: folder.appendingPathComponent("\(kind)_20261001T120000.json"))
        let inputs = report.loadInputs(for: [.mobileFleet])
        XCTAssertEqual(inputs.mobileLeftOut, 1, "the scope took a device out")
        XCTAssertNotNil(inputs.sources.first { $0.kind == kind }?.date)
        XCTAssertTrue(inputs.staleSources.map(\.kind).contains(kind))
    }

    func testASnapshotInsideTheCacheLimitOrWithNoLimitIsNotFlagged() throws {
        var fresh = try fixtureReport()
        fresh.now = date("2026-04-14T12:00:00Z")
        var inputs = fresh.loadInputs(for: Set(SectionID.allCases))
        XCTAssertTrue(inputs.staleSources.isEmpty)
        XCTAssertNil(fresh.headerFacts(inputs, profile: "").first { $0.label == "Older data" })
        XCTAssertFalse(fresh.buildSecurityControls(inputs).html.contains("is from"))

        for limit in [0, -1] {
            var unlimited = try fixtureReport(
                config: "jamf_cli:\n  max_cache_age_hours: \(limit)\n")
            unlimited.now = date("2026-12-20T12:00:00Z")
            inputs = unlimited.loadInputs(for: Set(SectionID.allCases))
            XCTAssertTrue(inputs.staleSources.isEmpty, "\(limit) is the keep-forever setting")
        }
    }

    /// A weekly scan-tier file is as old as the limit on a healthy schedule, so it is judged by
    /// three of its own intervals, like every freshness chip: 8 days old is current, 30 is not.
    func testASourceOnTheWeeklyScanTierIsJudgedByItsOwnCadence() throws {
        for (daysOld, flagged) in [(8.0, false), (30.0, true)] {
            var report = try fixtureReport()
            report.now = date("2026-12-20T12:00:00Z")
            let folder = report.dataDir.appendingPathComponent("patch-device-failures")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let stamp = GoldenFleetClock.stamp(report.now.addingTimeInterval(-86_400 * daysOld))
            try Data(#"[{"device":"a"}]"#.utf8)
                .write(to: folder.appendingPathComponent("patch-device-failures_\(stamp).json"))
            let kinds = report.loadInputs(for: Set(SectionID.allCases)).staleSources.map(\.kind)
            XCTAssertEqual(kinds.contains("patch-device-failures"), flagged, "\(daysOld) days")
            XCTAssertTrue(kinds.contains("security"), "the refresh-tier source is still judged by the limit")
        }
    }

    /// The mobile source's date comes from the stamp in its file name, as every other source's
    /// does, so a sync that rewrote the file's modification time neither hides an old snapshot
    /// nor flags a recent one.
    func testAMobileSnapshotIsJudgedByItsStampNotByItsModificationTime() throws {
        var report = try fixtureReport()
        report.now = date("2026-12-20T12:00:00Z")
        let folder = report.dataDir.appendingPathComponent("mobile-devices-list")
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.contains("_2026-04-13T") }.sorted()
        let kept = try Data(contentsOf: folder.appendingPathComponent(try XCTUnwrap(names.last)))
        // The fixture is stamped April 13 and was just copied, so its modification time is new.
        XCTAssertTrue(
            report.loadInputs(for: [.mobileFleet]).staleSources.map(\.kind)
                .contains("mobile-devices-list"))

        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) {
            try FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
        let recent = folder.appendingPathComponent(
            "mobile-devices-list_\(GoldenFleetClock.stamp(report.now.addingTimeInterval(-86_400))).json")
        try kept.write(to: recent)
        try FileManager.default.setAttributes(
            [.modificationDate: report.now.addingTimeInterval(-86_400 * 60)],
            ofItemAtPath: recent.path)
        let inputs = report.loadInputs(for: [.mobileFleet])
        XCTAssertTrue(inputs.sources.contains { $0.kind == "mobile-devices-list" })
        XCTAssertFalse(inputs.staleSources.map(\.kind).contains("mobile-devices-list"))
    }

    func testStaleSourcesAreListedOldestFirstAndTheHeaderCountsTheRest() throws {
        var report = try fixtureReport()
        report.now = date("2026-12-20T12:00:00Z")
        let all = (1...5).map {
            HtmlReport.DataSource(
                label: "Source \($0)", kind: "overview",
                date: date("2026-0\($0)-01T12:00:00Z"))
        }
        XCTAssertEqual(report.staleSources(in: all.reversed()).map(\.label),
                       ["Source 1", "Source 2", "Source 3", "Source 4", "Source 5"])
        var inputs = report.loadInputs(for: [])
        inputs.staleSources = all
        let older = try XCTUnwrap(
            report.headerFacts(inputs, profile: "").first { $0.label == "Older data" })
        XCTAssertTrue(older.value.hasPrefix("Source 1, "), older.value)
        XCTAssertTrue(older.value.contains("; Source 2, ") && older.value.contains("; Source 3, "))
        XCTAssertTrue(older.value.hasSuffix(" and 2 more sources"), older.value)
        XCTAssertFalse(older.value.contains("Source 4"), older.value)
    }

    func testTheCacheLimitReadsInTheLargestWholeUnit() {
        XCTAssertEqual(HtmlReport.ageLimitText(hours: 168), "7 days")
        XCTAssertEqual(HtmlReport.ageLimitText(hours: 24), "1 day")
        XCTAssertEqual(HtmlReport.ageLimitText(hours: 36), "36 hours")
        XCTAssertEqual(HtmlReport.ageLimitText(hours: 1), "1 hour")
    }

    // MARK: - Not measured is not zero

    func testPatchingSaysNoTitleMeasuredWhereNoTitleHasAShare() throws {
        let report = try fixtureReport()
        let inputs = report.loadInputs(for: Set(SectionID.allCases))
        XCTAssertTrue(inputs.patchStatus.allSatisfy { report.patchTitlePct($0) == nil })
        XCTAssertEqual(report.groupSummary(.patching, shown: [], inputs: inputs),
                       "no title measured")
        let queue = report.buildPatchQueue(patchStatus: inputs.patchStatus)
        XCTAssertEqual(queue.omission, "no patch title has a measured share")
    }

    func testPatchingCountsOnlyTheTitlesThatHaveAShare() throws {
        let report = try fixtureReport()
        var inputs = report.loadInputs(for: [.patchQueue])
        inputs.patchStatus = [
            ["title": "A", "total": 10, "on_latest": 4, "on_other": 6],
            ["title": "B", "total": 10, "on_latest": 10, "on_other": 0],
            ["title": "C", "total": 0, "compliance_pct": "N/A"],
        ]
        XCTAssertEqual(report.groupSummary(.patching, shown: [], inputs: inputs),
                       "1 title behind · 1 under 50%")
        // A title behind with no share is counted as behind, and no "under 50%" is claimed.
        inputs.patchStatus = [["title": "X", "on_other": 3]]
        XCTAssertEqual(report.groupSummary(.patching, shown: [], inputs: inputs), "1 title behind")
        let allCurrent: [[String: Any]] = [
            ["title": "B", "total": 10, "on_latest": 10, "on_other": 0],
            ["title": "C", "total": 0, "compliance_pct": "N/A"],
        ]
        XCTAssertEqual(report.buildPatchQueue(patchStatus: allCurrent).omission,
                       "every measured patch title is on its latest version")
    }

    // MARK: - A family that is not named

    func testADeviceNoFamilyNamesIsCountedAsOther() throws {
        let report = try fixtureReport()
        let snapshot = try XCTUnwrap(report.loadInputs(for: [.mobileFleet]).mobile)
        XCTAssertEqual(
            snapshot.iPadCount + snapshot.iPhoneCount + snapshot.appleTVCount
                + snapshot.visionProCount + snapshot.otherCount, snapshot.totalDevices)
        XCTAssertGreaterThan(snapshot.otherCount, 0, "the fixture holds two Android rows")
        XCTAssertTrue(report.mobileHeadline(snapshot).contains("\(snapshot.otherCount) other"))
        XCTAssertTrue(report.buildMobileFleet(snapshot).html.contains(">Other<"))
    }

    // MARK: - Colours

    private let reportCSS = HtmlReport(
        config: ReportConfig().withDefaults(),
        dataDir: URL(fileURLWithPath: "/tmp/nonexistent")).buildCSS(accentColor: "#2D5EA2")

    /// `--bg`, `--bg2` and `--card` of the theme block opened by `opener`, read from the page's
    /// own CSS so a changed background cannot slip past the contrast guarantee.
    private func backgrounds(opening opener: String) throws -> [UInt32] {
        let start = try XCTUnwrap(reportCSS.range(of: opener))
        let block = reportCSS[start.upperBound...].prefix { $0 != "}" }
        return try ["--bg", "--bg2", "--card"].map { name in
            let match = try XCTUnwrap(
                block.range(of: "\(name): #[0-9a-fA-F]{6}", options: .regularExpression), name)
            return try XCTUnwrap(HtmlAccentText.rgb(ofHex: String(block[match].suffix(7))), name)
        }
    }

    func testTheRatioFormulaGivesTheKnownValues() {
        XCTAssertEqual(HtmlAccentText.ratio(0x000000, 0xFFFFFF), 21, accuracy: 0.001)
        XCTAssertEqual(HtmlAccentText.ratio(0x767676, 0xFFFFFF), 4.54, accuracy: 0.01)
    }

    func testTheAccentAsTextClearsAAOnEveryBackgroundOfItsTheme() throws {
        let backgrounds: [(dark: Bool, hex: [UInt32])] = [
            (false, try backgrounds(opening: ":root {")),
            (true, try backgrounds(opening: "[data-theme=\"dark\"] {")),
        ]
        for accent in ["#2D5EA2", "#000000", "#FFFFFF", "#FFD400", "#F00", "#123"] {
            for (dark, hexes) in backgrounds {
                for minimum in [HtmlAccentText.aa, HtmlAccentText.enhanced] {
                    let text = HtmlAccentText.text(accentHex: accent, dark: dark, minimum: minimum)
                    let rgb = HtmlAccentText.rgb(ofHex: text)
                    XCTAssertNotNil(rgb, text)
                    for background in hexes {
                        let ratio = HtmlAccentText.ratio(rgb ?? 0, background)
                        XCTAssertGreaterThanOrEqual(
                            ratio, minimum, "\(accent) \(dark ? "dark" : "light") \(text)")
                    }
                }
            }
        }
    }

    func testAnAccentThatIsAlreadyReadableStaysAsChosen() {
        XCTAssertEqual(
            HtmlAccentText.text(accentHex: "#1B3A6B", dark: false, minimum: HtmlAccentText.aa),
            "#1B3A6B")
    }

    func testTextRulesUseTheTextAccentAndNoRuleLeavesAFillAsText() throws {
        let css = reportCSS
        XCTAssertTrue(css.contains("--accent-text:"))
        XCTAssertNil(
            css.range(of: "(^|[^-])color: var\\(--accent\\)", options: .regularExpression),
            "text uses --accent-text")
        XCTAssertTrue(css.contains("tr.row-warn td { color: #b84700; }"))
        XCTAssertTrue(css.contains("@media (max-width: 700px) { table th, table td { padding"))
        XCTAssertTrue(css.contains(
            "@media (prefers-contrast: more) {\n  :root[data-theme=\"light\"] { --accent-text:"))
        XCTAssertTrue(css.contains("--accent-text: #2D5EA2 !important"),
                      "print is the light page, so it takes the light accent text")
    }

    /// At 320 px the page must not scroll sideways (header buttons, the footer's 64-character
    /// hash) and a link in the attention list is a 24 px target (WCAG 2.5.8). Measured in a real
    /// web view on the fixture report below; this pins the rules that did it.
    func testTheHeaderWrapsTheFooterHashBreaksAndAttentionLinksReach24Px() {
        let css = reportCSS
        XCTAssertTrue(css.contains(".header-content > :first-child { flex: 1 1 18rem; min-width: 0; }"))
        XCTAssertTrue(css.contains(".header-actions { display: flex; flex-wrap: wrap;"))
        XCTAssertTrue(css.contains("footer code { overflow-wrap: anywhere; }"))
        XCTAssertTrue(css.contains("align-items: center; min-height: 24px; }"))
    }

    /// The layout the rules above are for, measured: the fixture report in a 320 px web view does
    /// not scroll sideways, and a link in the attention list is at least 24 px high.
    func testTheFixtureReportFitsA320PixelScreenWithReachableAttentionLinks() async throws {
        let report = try fixtureReport()
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("narrow-\(UUID().uuidString).html")
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        try await report.generate(outputURL: file)
        let metrics = try await measure(
            html: String(contentsOf: file, encoding: .utf8), width: 320,
            script: """
            JSON.stringify({scrollWidth: document.documentElement.scrollWidth,
              link: (document.querySelector('.attention-list a') || {getBoundingClientRect:
                () => ({height: -1})}).getBoundingClientRect().height})
            """)
        XCTAssertLessThanOrEqual(try XCTUnwrap(metrics["scrollWidth"]), 320, "\(metrics)")
        XCTAssertGreaterThanOrEqual(
            try XCTUnwrap(metrics["link"]), 24, "an attention link, or none found: \(metrics)")
    }

    /// A long organization name (the title) and a long profile name (a header fact) with no
    /// space or hyphen to break at: the header breaks them inside the word, so the page fits
    /// 320, 560 and 1100 px wide and no header text is cut off.
    func testALongOrganizationAndProfileNameWrapAtEveryWidth() async throws {
        let org = "ExampleRegionalEducationServiceAgencyDistrictNineOperationsGroupUnit"
        let profile = "exampleregionaleducationserviceagencytenantoperations0000000001"
        let report = try fixtureReport(config: "branding:\n  org_name: \(org)\n")
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("long-names-\(UUID().uuidString).html")
        addTeardownBlock { try? FileManager.default.removeItem(at: file) }
        try await report.generate(outputURL: file, profileName: profile)
        let html = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(html.contains(org) && html.contains(profile), "the names reach the header")
        for width in [320.0, 560.0, 1_100.0] {
            let metrics = try await measure(
                html: html, width: width,
                script: """
                JSON.stringify({scrollWidth: document.documentElement.scrollWidth,
                  h1: document.querySelector('h1').getBoundingClientRect().right,
                  h1sw: document.querySelector('h1').scrollWidth,
                  fact: document.querySelector('.header-facts strong').getBoundingClientRect().right,
                  vw: window.innerWidth})
                """)
            XCTAssertLessThanOrEqual(try XCTUnwrap(metrics["scrollWidth"]), width, "\(width)")
            XCTAssertLessThanOrEqual(try XCTUnwrap(metrics["h1"]), width, "title at \(width)")
            XCTAssertLessThanOrEqual(try XCTUnwrap(metrics["fact"]), width, "fact at \(width)")
        }
    }

    /// Loads `html` in a web view `width` points wide and returns the numbers `script` prints as
    /// a JSON object.
    private func measure(html: String, width: Double, script: String) async throws -> [String: Double] {
        let loaded = expectation(description: "report loaded")
        let delegate = LoadSignal(loaded)
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: width, height: 900))
        web.navigationDelegate = delegate
        web.loadHTMLString(html, baseURL: nil)
        await fulfillment(of: [loaded], timeout: 30)
        let raw = try await web.evaluateJavaScript(script)
        let json = try XCTUnwrap(raw as? String)
        withExtendedLifetime(delegate) {}
        return try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Double])
    }

    /// Dark `--red` is drawn as text on the cards and page backgrounds.
    func testTheDarkRedClearsAAAsTextOnItsBackgrounds() throws {
        let start = try XCTUnwrap(reportCSS.range(of: "[data-theme=\"dark\"] {"))
        let block = reportCSS[start.upperBound...].prefix { $0 != "}" }
        let match = try XCTUnwrap(
            block.range(of: "--red: #[0-9a-fA-F]{6}", options: .regularExpression))
        let red = try XCTUnwrap(HtmlAccentText.rgb(ofHex: String(block[match].suffix(7))))
        for background in try backgrounds(opening: "[data-theme=\"dark\"] {") {
            XCTAssertGreaterThanOrEqual(HtmlAccentText.ratio(red, background), HtmlAccentText.aa)
        }
    }

    func testTheVerifyFooterIsNotFadedBelowAA() throws {
        let report = try fixtureReport()
        let document = report.buildDocument(
            outputURL: URL(fileURLWithPath: "/tmp/report.html"), mainBody: "<p>x</p>",
            inputs: report.loadInputs(for: []), profile: "p", glance: nil)
        let footer = try XCTUnwrap(
            document.components(separatedBy: "class=\"verify-footer\"").dropFirst().first)
        XCTAssertFalse(footer.prefix(120).contains("opacity"), "the footer text keeps its contrast")
    }

    // MARK: - A blank cell

    func testABlankCellIsADash() {
        let html = HtmlSectionFormatters.renderTable(
            headers: ["Name", "Serial"], rows: [["A", ""], ["B", "  "], ["C", "X1"]])
        XCTAssertEqual(html.components(separatedBy: "<td>\u{2014}</td>").count, 3, html)
        XCTAssertTrue(html.contains("<td>X1</td>"))
    }

    /// The defect as the persona saw it: the fixture's P0 table has serials that are "".
    func testTheP0TableShowsADashForABlankSerial() throws {
        let report = try fixtureReport()
        let inputs = report.loadInputs(for: Set(SectionID.allCases))
        let html = report.buildSecurityControls(inputs).html
        XCTAssertTrue(html.contains("<td>\u{2014}</td>"), "a blank serial is a dash")
        XCTAssertFalse(html.contains("<td></td>"))
    }
}
