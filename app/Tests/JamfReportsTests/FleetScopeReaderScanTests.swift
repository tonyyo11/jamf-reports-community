import Foundation
import XCTest
@testable import JamfReports

/// The guard against a reader that never calls `FleetScope` (spec Risk 1). Every source file that
/// names a device snapshot kind, by its quoted name or through `computersKinds` or
/// `complianceKinds`, is listed here, tagged: `unfiltered` for a reader that must see
/// every device (collect planning, history, enrollment findings, name-only mentions), `scoped`
/// for a reader whose figures follow the scope, or `pending` for one that should and does not
/// yet (empty since Step 10). A new reader fails this test until someone classifies it.
final class FleetScopeReaderScanTests: XCTestCase {

    private static let unfiltered: [String: String] = [
        "Engine/ReportEngine+ManagementSummary.swift": "Management Health figures already leave unmanaged Macs out (Decision 2)",
        "Services/MSCPComplianceService.swift": "class A: mSCP results come from the ea-results rows, a whole-fleet count over a whole-fleet denominator (Decision 4)",
        "Engine/CoreDashboard+ManagementHealth.swift": "Management Health already leaves unmanaged Macs out (Decision 2)",
        "Engine/DeviceScanPasses.swift": "device-scan targets (Decision 7)",
        "Engine/HtmlReport+Glance.swift": "names ea-results to ask whether its file was read in part; reads no rows",
        "Engine/HtmlReport+Layout.swift": "names ea-results to ask whether its file was read in part; reads no rows",
        "Engine/JamfCLIDecoder.swift": "decodes the ea-results rows a caller hands it (device name only, whole fleet), naming the kind to record the read (Decision 4)",
        "Engine/EASheets.swift": "class A: EA tabs are ea-results rows (device name only, no ID or serial), whole fleet; computers is read only to look up a serial by name (Decision 4)",
        "Services/CompliancePostureService.swift": "the compliance proxy: summary.json records it whole fleet (`complianceIsProxy` reads whole in `scopeBasis`), so the screen counts the same security rows (Decision 4)",
        "Services/ExtensionAttributeService.swift": "class A: ea-results rows carry the device name only, so no row joins to the managed flag (Decision 4)",
        "Engine/MSCPChartDataBuilder.swift": "class A: reads dated ea-results snapshots only (Decision 4)",
        "Engine/ReportEngine+AccountNameReduce.swift": "collect-time snapshot rewrite",
        "Engine/ReportEngine+AccountNameReducers.swift": "collect-time snapshot rewrite",
        "Engine/ReportEngine+ChangeLog.swift": "records history; reads the unfiltered rows",
        "Engine/ReportEngine+CollectPlan.swift": "collect planning (Decision 7)",
        "Engine/ReportEngine+CollectSkip.swift": "collect planning (Decision 7)",
        "Engine/ReportEngine+DeviceScan.swift": "device-scan targets (Decision 7)",
        "Engine/ReportEngine+FleetSides.swift": "which sides a collect skips (Decision 7)",
        "Engine/ReportEngine+SecurityCloud.swift": "a jamf-cli command, not a snapshot read",
        "Engine/ReportEngine+SiteScope.swift": "SiteScope compares the unfiltered rows",
        "Services/ComputerDates.swift": "decodes the computers rows a caller hands it, naming the kind only so a null file is unreadable; the callers read the file and apply the scope",
        "Models/DemoData+Security.swift": "the demo audit findings name the category \"security\"; it reads no snapshot; the demo fleet is scoped in `DemoData+FleetScope`",
        "Models/HardwareEncryption.swift": "an index of every Mac's hardware-encryption answer by serial or name; the readers that count Macs look their rows up in it after they keep them",
        "Services/ConfigDoctorService.swift": "diagnostics: compares the whole `computers` and `ea-results` lists with each other, never a figure the scope changes",
        "Services/DDMDeviceStatusService.swift": "the DDM screen's enabled and total sit beside the per-device scan lists, which Decision 7 keeps over every Mac; a kept total would disagree with its own list",
        "Services/EAParseHealthService.swift": "class A: ea-results rows carry the device name only, whole fleet (Decision 4)",
        "Services/PeriodEAReader.swift": "class A: dated ea-results snapshots, whole fleet (Decision 4)",
        "Services/RiskScoringService.swift": "class A: ea-results agent rows, whole fleet; the per-device score reads one record, not a count (Decision 4)",
        "Models/DemoData+Admin.swift": "names the kinds for the Sources demo",
        "Models/JamfCLIAuthMethod.swift": "names an auth method",
        "Models/ManagementCard.swift": "names the compliance file's date key; reads no rows",
        "Models/Models.swift": "names the loader's unreadable key for the computers file in one accessor (`computersUnreadable`); it reads no rows",
        "Models/ManagementFacts.swift": "a JSON section name",
        "Models/ProtectAgentHealth.swift": "a display noun",
        "Services/BoundedFile.swift": "file size limits by kind",
        "Services/ChangeLogFacts.swift": "records history; reads the unfiltered rows",
        "Services/CollectedEACandidates.swift": "offers EA names to configure, not a figure",
        "Services/CollectionTier.swift": "refresh tier by kind",
        "Services/EnvironmentCardState.swift": "names the kind a card needs",
        "Services/ProfileService.swift": "names an auth method",
        "Services/SnapshotArchiveService.swift": "names what a kind feeds",
        "Services/TrendStore+AgentBackfill.swift": "history: a day that records a fleet scope is skipped (its figures are not a whole-fleet snapshot's)",
        "Services/TrendStore+StaleRecount.swift": "history: a day that records a fleet scope keeps its own scoped ages and is never measured from a snapshot",
        "Theme/ProvenanceBadge.swift": "a preview",
        "Views/AuditView.swift": "names a screen",
        "Views/DDMBlueprintView.swift": "names the kinds a freshness chip lists",
        "Views/ExistingCLISetupView.swift": "a preview of an auth method",
        "Views/ExtensionAttributesView.swift": "names the kinds a freshness chip lists",
        "Views/OutreachView.swift": "a preview names an unread list's key; it reads no rows",
        "Views/SecurityPostureView.swift": "names the kinds a freshness chip lists",
        "Views/CompliancePostureView.swift": "names the kinds a freshness chip lists",
        "Views/SourcesView.swift": "lists snapshots by kind",
        "Views/UnassignedProfilesCard.swift": "names an auth method",
    ]

    /// Readers routed through `FleetScope` for the daily summary (Design 2.1). A reader that also
    /// feeds a screen or a report stays `pending` until that path routes too.
    private static let scoped: [String: String] = [
        "Engine/ReportEngine.swift": "the summary writer reads every snapshot raw and routes them through `ReportEngine+FleetScope`",
        "Engine/ChangeFilterResolver.swift": "rebuilds a change list under the scope its count was taken with",
        "Engine/CoreDashboard+FleetScope.swift": "the workbook's scope run, kept rows and security basis",
        "Engine/CoreDashboard.swift": "workbook tabs read kept rows; EA, mSCP, Inventory, Hardware, Patch, Management Health stay whole fleet (Decision 4)",
        "Engine/ReportEngine+FleetScope.swift": "the summary writer's scope: keys, kept rows, the marker",
        "Engine/ReportEngine+EnvironmentFinalize.swift": "matched shares count the inventory the day's marker counted",
        "Engine/ReportEngine+FleetChanges.swift": "drift counts take the setting's scope",
        "Engine/SnapshotFleetDrift.swift": "each day's rows by the summary's rule: UnmanagedKeys from the day's computers file and its same-day device-compliance file",
        "Services/MobileFleetService.swift": "the snapshot a caller scopes with `Snapshot.scoped(by:)` (the Audit card, the HTML report); the Devices list keeps every device",
        "Services/OverviewLiveData.swift": "Recent Activity lists the kept Macs; the OS distribution, failing rules and agent cards stay whole fleet (Decision 4)",
        "Services/SecurityPostureService.swift": "the shares and the score count the kept Macs where the rows recount them; P0 and P1 stay whole fleet",
        "Services/SecurityScoreInputs.swift": "the kept Macs' rows and check-ins under a scope; mSCP and agents read ea-results, whole fleet",
        "Engine/HtmlReport+FleetScope.swift": "the report's scope run, kept lists and the security basis",
        "Engine/HtmlReport+Inputs.swift": "loads every snapshot raw and the kept lists beside them; the binary-missing count, safety net and Management Health read the raw list (Decisions 6, 7)",
        "Engine/HtmlReport+Sections.swift": "names a source label only; each builder counts the list its caller passes",
        "Models/DemoData+FleetScope.swift": "the demo fleet through the same partition the writer uses (Decision 13)",
        "Engine/HtmlReport.swift": "the security tiles and compliance hero count the kept lists; P0 stays whole fleet",
        "Services/SummaryDeviceMaps.swift": "maps count the kept Macs and mobile devices",
        "Services/DeviceInventoryService.swift": "loads every record and reads the managed flag in one place; its callers apply the scope, and the Protect and Security Cloud match splits the Macs by UnmanagedKeys (cachedComputerRecordsSplit)",
        "Services/FleetDeviceStore.swift": "keeps every device; the rules carry the scope the list, counts and no-binary figures follow",
        "Services/StaleDeviceService.swift": "the Outreach tiers take the scope; the binary-missing count stays over every record",
    ]

    /// Readers whose figures are meant to follow the scope and do not yet route through it. Empty:
    /// a new reader is routed (`scoped`) or listed with a reason (`unfiltered`) before it lands.
    private static let pending: Set<String> = []

    private static let kinds = [
        "\"computers\"", "\"computers-list\"", "\"computers_list\"", "\"computers-inventory\"",
        "\"device-compliance\"", "\"ea-results\"", "\"mobile-devices-list\"", "\"security\"",
        // The name sets of those kinds: a reader that takes its kind from one names no literal.
        "computersKinds", "complianceKinds",
    ]

    private var sources: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/JamfReports", isDirectory: true)
    }

    private func readers() throws -> Set<String> {
        let walker = try XCTUnwrap(FileManager.default.enumerator(atPath: sources.path))
        var found: Set<String> = []
        for case let relative as String in walker where relative.hasSuffix(".swift") {
            let text = try String(
                contentsOf: sources.appendingPathComponent(relative), encoding: .utf8)
            if Self.kinds.contains(where: text.contains) { found.insert(relative) }
        }
        return found
    }

    func testEveryReaderOfADeviceKindIsClassified() throws {
        let classified = Set(Self.unfiltered.keys).union(Self.scoped.keys).union(Self.pending)
        let found = try readers()
        XCTAssertEqual(found.subtracting(classified).sorted(), [],
                       "classify the new reader: unfiltered with a reason, or route it through FleetScope")
        XCTAssertEqual(classified.subtracting(found).sorted(), [],
                       "no longer reads a device kind: drop it from the list")
    }

    /// Every `MobileSummary.device(` call reads a device's managed state through the one reader
    /// (`MobileSummary.managedFlag(of:)`); each is tagged by who applies the scope to the
    /// devices it reads. A new call fails until it is classified.
    private static let mobileDeviceReaders: [String: (calls: Int, why: String)] = [
        "Engine/CoreDashboard.swift": (1, "scoped: reads the rows of the workbook's kept partition"),
        "Engine/ReportEngine+SchoolSummary.swift": (1, "scoped: reads the devices `Snapshot.scoped(by:)` kept"),
        "Models/DemoData+FleetScope.swift": (1, "scoped: reads the devices `Snapshot.scoped(by:)` kept"),
        "Models/SiteScope.swift": (1, "raw: site presence compares every device"),
        "Services/FleetDeviceConverters.swift": (1, "raw: the Devices list keeps every device; its rules carry the scope"),
        "Services/MobileFleetService+Findings.swift": (1, "scoped: over the snapshot the caller scoped"),
        "Services/MobileFleetService.swift": (2, "scoped: over the snapshot the caller scoped"),
    ]

    func testEveryMobileDeviceReadingIsClassified() throws {
        let walker = try XCTUnwrap(FileManager.default.enumerator(atPath: sources.path))
        var found: [String: Int] = [:]
        for case let relative as String in walker where relative.hasSuffix(".swift") {
            let text = try String(
                contentsOf: sources.appendingPathComponent(relative), encoding: .utf8)
            let calls = text.components(separatedBy: "MobileSummary.device(").count - 1
            if calls > 0 { found[relative] = calls }
        }
        XCTAssertEqual(found, Self.mobileDeviceReaders.mapValues(\.calls),
                       "classify the new MobileSummary.device( call: scoped, raw or pending")
    }

    func testNoReaderIsPending() {
        XCTAssertEqual(Self.pending.sorted(), [],
                       "route the reader through FleetScope, or list it as unfiltered with a reason")
    }

    func testAFileIsOnOneListOnly() {
        let lists = [Set(Self.unfiltered.keys), Set(Self.scoped.keys), Self.pending]
        let all = lists.flatMap { $0 }
        XCTAssertEqual(all.count, Set(all).count, "a file is on two lists")
    }

    /// Every `partitionFleet(` call of a Jamf School list, tagged by what the list holds (spec
    /// Decision 11). A device list that follows the scope calls `partitionDevices(`, which wraps
    /// it; the rest read it as it is, each for the reason given.
    private static let partitionFleetCallers: [String: (calls: Int, why: String)] = [
        "Engine/SchoolDashboard.swift": (1, "users: the Users tab keeps every user"),
        "Engine/ReportEngine+SchoolDeviceScan.swift": (1, "devices, unfiltered: scan targets (Decision 7)"),
        "Services/SchoolFleetService.swift": (4, "the definition; `partitionDevices` (devices, partition); the user list (users); the loader's device list (devices, raw: callers scope it with `Snapshot.scoped(by:)`)"),
    ]

    private func occurrences(of needle: String) throws -> [String: Int] {
        let walker = try XCTUnwrap(FileManager.default.enumerator(atPath: sources.path))
        var found: [String: Int] = [:]
        for case let relative as String in walker where relative.hasSuffix(".swift") {
            let text = try String(
                contentsOf: sources.appendingPathComponent(relative), encoding: .utf8)
            let calls = text.components(separatedBy: needle).count - 1
            if calls > 0 { found[relative] = calls }
        }
        return found
    }

    func testEveryPartitionFleetCallerIsClassified() throws {
        XCTAssertEqual(
            try occurrences(of: "partitionFleet("), Self.partitionFleetCallers.mapValues(\.calls),
            "classify the new partitionFleet( caller: users, devices through partitionDevices, or unfiltered")
        XCTAssertEqual(
            try occurrences(of: "scopedDevices()"), ["Engine/SchoolDashboard.swift": 5],
            "the four device tabs and the helper's definition")
        XCTAssertEqual(
            try occurrences(of: "partitionDevices("), [
                "Engine/SchoolDashboard.swift": 1, "Services/SchoolFleetService.swift": 1,
                "Services/SchoolFleetService+Scope.swift": 1,
            ],
            "the workbook's helper, the definition and the tab note's counts: a new device list goes through one of them")
    }
}
