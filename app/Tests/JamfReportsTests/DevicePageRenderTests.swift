import AppKit
import SwiftUI
import XCTest
@testable import JamfReports

/// The device page: its decisions (live actions, links, the Now rows) and its renders at the
/// minimum page width in demo mode. `JRC_PREVIEW_OUT=<folder>` saves each render as a PNG.
@MainActor
final class DevicePageRenderTests: XCTestCase {
    private let dec9 = Date(timeIntervalSince1970: 1_796_774_400)

    // MARK: - Decisions

    func testLiveActionsAreJamfProOnlyAndNeverInDemoMode() {
        XCTAssertEqual(DevicePageView.liveAction(source: .jamfSchool, demoMode: false, refusal: ""),
                       .hidden)
        XCTAssertEqual(
            DevicePageView.liveAction(source: .jamfProComputer, demoMode: true, refusal: ""),
            .disabled(DemoData.liveOnlyHelp))
        XCTAssertNotEqual(
            DevicePageView.liveAction(source: .jamfProMobile, demoMode: false, refusal: nil),
            .enabled, "not offered until the gate has answered")
        XCTAssertEqual(
            DevicePageView.liveAction(source: .jamfProMobile, demoMode: false, refusal: "no"),
            .disabled("no"))
        XCTAssertEqual(
            DevicePageView.liveAction(source: .jamfProComputer, demoMode: false, refusal: ""),
            .enabled)
    }

    func testRefreshNeedsAJamfProID() {
        var device = FleetDevice(key: "p", source: .jamfProMobile, platform: .iOS, name: "Pad",
                                 sourceID: "12", collected: DemoData.referenceDate)
        XCTAssertEqual(DevicePageView.refreshAction(device, demoMode: false, refusal: ""),
                       .enabled)
        device.sourceID = ""
        XCTAssertEqual(DevicePageView.refreshAction(device, demoMode: false, refusal: ""),
                       .disabled("This device has no Jamf Pro ID"))
        XCTAssertEqual(DevicePageView.refreshAction(device, demoMode: true, refusal: ""),
                       .disabled(DemoData.liveOnlyHelp), "demo mode says why first")
    }

    func testTheDemoGateRefusesWithoutAskingJamfCLI() async {
        let refusal = await DevicePageView.gate(profile: "anything", demoMode: true)
        XCTAssertEqual(refusal, DemoData.liveOnlyHelp)
    }

    func testOpenInJamfProBuildsTheMobileAndComputerRecords() throws {
        let workspace = WorkspaceStore(demoMode: true)
        let mobile = try XCTUnwrap(
            DevicePageView.consoleURL(source: .jamfProMobile, id: "7", in: workspace))
        XCTAssertTrue(mobile.path.hasSuffix("mobileDevices.html"), mobile.absoluteString)
        XCTAssertTrue(mobile.query?.contains("id=7") == true, mobile.absoluteString)
        let mac = try XCTUnwrap(
            DevicePageView.consoleURL(source: .jamfProComputer, id: "12", in: workspace))
        XCTAssertTrue(mac.path.hasSuffix("computers.html"), mac.absoluteString)
        XCTAssertNil(DevicePageView.consoleURL(source: .jamfSchool, id: "7", in: workspace))
        XCTAssertNil(DevicePageView.consoleURL(source: .jamfProMobile, id: "x", in: workspace),
                     "an ID that is not a number builds no link")
    }

    func testNowRowsSayWhereEachReadingCameFrom() {
        var mac = FleetDevice(key: "m", source: .jamfProComputer, platform: .macOS, name: "Mac",
                              sourceID: "1", collected: dec9.addingTimeInterval(-86_400))
        mac.readings[.fileVault] = .value(FleetDevice.on)
        mac.readings[.protectAgent] = .notReported
        mac.readings[.patchFailures] = .notCollected(.neverCollected)
        let rows = DevicePageView.nowRows(mac, collected: [.jamfProComputer: dec9])
        XCTAssertEqual(rows.map(\.title), [
            DeviceFact.fileVault.title, DeviceFact.patchFailures.title,
            DeviceFact.protectAgent.title,
        ])
        XCTAssertEqual(rows[0].source, "Jamf Pro computers")
        XCTAssertEqual(rows[0].collected, dec9, "the store's date for the source")
        XCTAssertNil(rows[1].collected, "patch readings come from another snapshot")
        XCTAssertEqual(rows[1].state, "Not collected: never collected", "says why")
        XCTAssertEqual(rows[1].source, "Patch status", "not the inventory it is listed with")
        XCTAssertEqual(rows[2].source, "Jamf Protect")
        XCTAssertNil(rows[2].collected)
        XCTAssertEqual(DevicePageView.nowRows(mac, collected: [:])[0].collected,
                       mac.collected, "the device's own date when the store has none")
    }

    func testNowRowsShareOneCaptionPerRunOfTheSameSource() {
        var mac = FleetDevice(key: "m", source: .jamfProComputer, platform: .macOS, name: "Mac",
                              sourceID: "1", collected: dec9)
        mac.readings[.fileVault] = .value(FleetDevice.on)
        mac.readings[.gatekeeper] = .value(FleetDevice.on)
        mac.readings[.protectAgent] = .notReported
        let groups = DevicePageView.nowGroups(DevicePageView.nowRows(mac, collected: [:]))
        XCTAssertEqual(groups.map(\.rows.count), [2, 1], "the Jamf Pro line is not repeated")
        XCTAssertEqual(groups[1].caption, "Jamf Protect")
    }

    func testCommandNamesReadAsWords() {
        XCTAssertEqual(ManagementDetail.commandValue("DeviceInformation"), "Device information")
        XCTAssertEqual(ManagementDetail.commandValue("DECLARATIVEMANAGEMENT"),
                       "Declarative management")
        XCTAssertEqual(ManagementDetail.commandValue("INSTALL_PROFILE"), "Install profile")
        XCTAssertEqual(ManagementDetail.commandValue("XYZ"), "XYZ", "unknown all caps kept")
        XCTAssertEqual(ManagementDetail.commandValue("ENABLELOSTMODE"), "Enable lost mode")
        XCTAssertEqual(ManagementDetail.detailText("Uncategorised"), "Uncategorized")
    }

    func testGroupsSkipWhatIsNotSet() {
        let rows = DevicePageView.groupRows(
            DeviceGroups(department: "Lab", building: "", site: nil, location: "North"))
        XCTAssertEqual(rows.map(\.value), ["Lab", "North"])
    }

    func testALookedUpRecordIsNamedFromItsRows() {
        let named = DeviceDetail(
            lookupID: "42", title: "42",
            sections: [DeviceDetailSection(title: "General", items: [
                DeviceDetailItem(label: "Serial", value: "C1"),
                DeviceDetailItem(label: "Computer Name", value: "Lab Mac"),
            ])], warnings: [])
        XCTAssertEqual(DevicePageView.title(of: named), "Lab Mac")
        let bare = DeviceDetail(lookupID: "42", title: "42", sections: [], warnings: [])
        XCTAssertEqual(DevicePageView.title(of: bare), "42")
    }

    func testTheFailureCommandNamesTheRightKind() {
        XCTAssertEqual(DevicePageView.cliCommand(source: .jamfProMobile, profile: "lab", id: "7"),
                       "jamf-cli -p lab pro mobile-devices get 7")
        XCTAssertEqual(
            DevicePageView.cliCommand(source: .jamfProComputer, profile: "lab", id: "-7"),
            "jamf-cli -p lab pro device -- -7")
    }

    func testOnlyANumberIsLookedUpOnTheServer() {
        XCTAssertTrue(DevicePageView.isServerID("42"))
        for text in ["", "mac-lab", "-7", "4 2", "４２", "C02X"] {
            XCTAssertFalse(DevicePageView.isServerID(text), text)
        }
    }

    func testAFailureSaysWhatJamfCLISaidWithoutItsMarker() {
        let command = "jamf-cli -p lab pro device 7"
        XCTAssertEqual(DevicePageView.failureText("[error] 404 not found", profile: "lab",
                                                  command: command), "404 not found")
        XCTAssertEqual(DevicePageView.failureText("denied", profile: "lab", command: command),
                       "denied")
        for line in [nil, "[error] "] as [String?] {
            let text = DevicePageView.failureText(line, profile: "lab", command: command)
            XCTAssertTrue(text.contains(command), "\(String(describing: line)): \(text)")
        }
    }

    func testLookUpTriesAComputerThenAMobileDeviceAndKeepsTheFirstFailure() async {
        let detail = DeviceDetail(lookupID: "7", title: "7", sections: [], warnings: [])
        var asked: [DeviceSource] = []
        let (found, failure) = await DevicePageView.lookUp { source in
            asked.append(source)
            return source == .jamfProMobile ? .loaded(detail, staleSince: nil) : .failed("no Mac")
        }
        XCTAssertEqual(asked, [.jamfProComputer, .jamfProMobile])
        XCTAssertNil(failure)
        guard case .lookedUp(_, let source, _)? = found else { return XCTFail("no page") }
        XCTAssertEqual(source, .jamfProMobile)

        asked = []
        let (none, first) = await DevicePageView.lookUp { source in
            asked.append(source)
            return .failed(source == .jamfProComputer ? "first" : "second")
        }
        XCTAssertNil(none)
        XCTAssertEqual(first, "first")
        XCTAssertEqual(asked.count, 2)

        let (mac, _) = await DevicePageView.lookUp { _ in .loaded(detail, staleSince: nil) }
        guard case .lookedUp(_, let macSource, _)? = mac else { return XCTFail("no page") }
        XCTAssertEqual(macSource, .jamfProComputer, "a computer answer ends the lookup")
    }

    func testAReloadShowsTheDeviceAsItNowIsOrClosesItsPage() {
        let old = FleetDevice(key: "k", source: .jamfProComputer, platform: .macOS, name: "Old",
                              sourceID: "1", collected: dec9)
        var new = old
        new.name = "New"
        guard case .device(let reopened)? = DevicePageView.reopened(.device(old), in: [new]) else {
            return XCTFail("the device is still listed")
        }
        XCTAssertEqual(reopened.name, "New")
        XCTAssertNil(DevicePageView.reopened(.device(old), in: []), "gone: back to the list")
        XCTAssertNil(DevicePageView.reopened(nil, in: [new]))
        let detail = DeviceDetail(lookupID: "1", title: "1", sections: [], warnings: [])
        guard case .lookedUp? = DevicePageView.reopened(
            .lookedUp(detail, .jamfProComputer, staleSince: nil), in: []) else {
            return XCTFail("a looked-up record is not in the store and stays")
        }
    }

    func testOpeningAGroupHeaderOpensNothing() {
        let mac = FleetDevice(key: "k", source: .jamfProComputer, platform: .macOS,
                              sourceID: "1", collected: dec9)
        let result = DeviceQueryResult(rows: [mac], groups: nil, total: 1)
        XCTAssertEqual(DeviceTable.device(DeviceTableRow.device(mac).id, in: result)?.key, "k")
        XCTAssertNil(DeviceTable.device(DeviceTableRow.notSetID, in: result))
    }

    func testPageIdsDifferByKind() {
        let mac = FleetDevice(key: "udid:a", source: .jamfProComputer, platform: .macOS,
                              sourceID: "1", collected: dec9)
        let detail = DeviceDetail(lookupID: "1", title: "1", sections: [], warnings: [])
        let lookedUp = DevicePageInput.lookedUp(detail, .jamfProComputer, staleSince: nil)
        XCTAssertNotEqual(DeviceListView.pageID(.device(mac)), DeviceListView.pageID(lookedUp))
        XCTAssertNotEqual(
            DeviceListView.pageID(.lookedUp(detail, .jamfProComputer, staleSince: nil)),
            DeviceListView.pageID(.lookedUp(detail, .jamfProMobile, staleSince: nil)))
    }

    // MARK: - Renders

    func testAMacPage() async throws {
        try await render(school: false, "mac") { $0.source == .jamfProComputer }
    }

    func testAMobilePage() async throws {
        try await render(school: false, "mobile") { $0.source == .jamfProMobile }
    }

    func testAJamfSchoolPage() async throws {
        try await render(school: true, "school") { $0.source == .jamfSchool }
    }

    /// The same demo Mac with and without its Security Cloud row and layer state: the section
    /// is what makes the page taller.
    func testTheSecurityCloudSectionAddsToAMacPage() async throws {
        let workspace = WorkspaceStore(demoMode: true)
        await workspace.loadFleetDevices()
        let device = try XCTUnwrap(workspace.fleetDevices.devices.first {
            $0.source == .jamfProComputer && $0.securityCloud != nil
        }, "the demo has no Mac with a Security Cloud row")
        var bare = device
        bare.securityCloud = nil
        bare.layers = [:]
        let with = try await host(.device(device), workspace, "mac-security-cloud")
        let without = try await host(.device(bare), workspace, "mac-without-layers")
        XCTAssertGreaterThan(with, without + 100, "\(with) pt with the section, \(without) without")
    }

    /// The Timeline is part of a listed device's page: the same demo Mac under its own key
    /// (with history) and under one the log has never seen (the header line only).
    func testTheTimelineAddsToADemoMacPage() async throws {
        try await expectTheTimelineToAdd(readDelay: 0)
    }

    /// The Timeline lands after the page is hosted, and a busy machine lands it late: the page
    /// is measured once it has, however long the change log's read takes.
    func testASlowTimelineStillAddsToTheMeasuredPage() async throws {
        try await expectTheTimelineToAdd(readDelay: 0.2)
    }

    private func expectTheTimelineToAdd(readDelay: TimeInterval) async throws {
        let workspace = WorkspaceStore(demoMode: true)
        await workspace.loadFleetDevices()
        if readDelay > 0 {
            let slow = Self.slowChangeLog(workspace, by: readDelay)
            XCTAssertTrue(workspace.changeLogReader() === slow, "the slow reader is not in use")
        }
        let device = try XCTUnwrap(workspace.fleetDevices.devices.first {
            $0.name == "MERIDIAN-JS-MBP"
        })
        var unseen = device
        unseen.key = "udid:no-history"
        let with = try await host(.device(device), workspace, "mac-timeline")
        let without = try await host(.device(unseen), workspace, "mac-without-timeline")
        XCTAssertGreaterThan(with, without + 30, "\(with) pt with history, \(without) without")
    }

    /// The demo's change log with every month read taking `delay`, installed as the workspace's
    /// reader the way `changeLogReader()` would have built it.
    private static func slowChangeLog(
        _ workspace: WorkspaceStore, by delay: TimeInterval
    ) -> ChangeLogReader {
        let demo = DemoData.changeLogProvider(school: false)
        var slow = demo
        slow.lines = { month in
            Thread.sleep(forTimeInterval: delay)
            return demo.lines(month)
        }
        let reader = ChangeLogReader(provider: slow)
        workspace.changeLogReaderCache = (
            ChangeLogReaderKey(profile: workspace.profile, demo: true, school: false), reader)
        return reader
    }

    func testALookedUpPage() async throws {
        let detail = DeviceDetail(
            lookupID: "42", title: "42",
            sections: [DeviceDetailSection(title: "General", items: [
                DeviceDetailItem(label: "Computer Name", value: "Lab Mac"),
                DeviceDetailItem(label: "Serial Number", value: "C02LAB0001"),
            ])], warnings: [])
        let workspace = WorkspaceStore(demoMode: true)
        let height = try await host(
            .lookedUp(detail, .jamfProComputer, staleSince: dec9), workspace, "lookup")
        XCTAssertGreaterThan(height, 200, "header, banner and the record's section")
    }

    /// The first demo device `pick` accepts, rendered on its page, which must draw its header
    /// and a Now row for each reading (an empty page would be short).
    private func render(
        school: Bool, _ name: String, pick: (FleetDevice) -> Bool
    ) async throws {
        let workspace = WorkspaceStore(demoMode: true)
        if school { workspace.setProfile(DemoData.schoolWorkspace) }
        await workspace.loadFleetDevices()
        let device = try XCTUnwrap(workspace.fleetDevices.devices.first(where: pick),
                                   "\(name): the demo has no such device")
        XCTAssertFalse(device.readings.isEmpty, name)
        let height = try await host(.device(device), workspace, name)
        // Header and Now card, with about 37 pt for each reading's two lines.
        XCTAssertGreaterThan(height, 150 + 30 * Double(device.readings.count),
                             "\(name): \(device.readings.count) readings in \(Int(height)) pt")
    }

    /// Renders the page at the minimum width and returns the height of its scrolled content.
    private func host(
        _ input: DevicePageInput, _ workspace: WorkspaceStore, _ name: String
    ) async throws -> Double {
        let width = PageScaffold<EmptyView>.minSupportedWidth
        let page = DevicePageView(input: input, onBack: {})
            .environment(workspace)
            .environment(\.colorScheme, .dark)
            .background(Theme.Colors.winBG)
        let controller = NSHostingController(rootView: AnyView(page))
        controller.sizingOptions = []
        let view = controller.view
        view.frame = NSRect(x: 0, y: 0, width: width, height: 1100)
        let window = NSWindow(contentRect: view.frame, styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.contentViewController = controller
        defer { window.contentViewController = nil }
        view.layoutSubtreeIfNeeded()
        let scroll = try XCTUnwrap(Self.scrollView(in: view), "\(name): no scroll view")
        var listed = false
        if case .device = input { listed = true }
        let height = try await Self.settledHeight(
            of: scroll, in: view, growsOnLoad: listed, name: name)
        let needed = controller.sizeThatFits(
            in: NSSize(width: width, height: .greatestFiniteMagnitude)).width
        if let folder = ProcessInfo.processInfo.environment["JRC_PREVIEW_OUT"],
           let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
            view.cacheDisplay(in: view.bounds, to: rep)
            try rep.representation(using: .png, properties: [:])?.write(
                to: URL(fileURLWithPath: folder).appendingPathComponent("device-page-\(name).png"))
        }
        XCTAssertLessThanOrEqual(needed, width + 1, "\(name): the page needs \(Int(needed)) pt")
        return height
    }

    /// A listed device's page loads its Timeline (and more) in `.task`s after it is hosted, each
    /// adding a section, so a fixed wait measured it without them whenever the machine was busy:
    /// 1500 pt for the Mac with history against 1683 pt for the same Mac without. Polls until a
    /// device page has grown from its first layout and then held for `quietPolls`; a page with no
    /// loads is read after the same quiet polls. Fails after `limit`, naming the page, instead of
    /// measuring half of it.
    private static func settledHeight(
        of scroll: NSScrollView, in view: NSView, growsOnLoad: Bool, name: String,
        quietPolls: Int = 8, limit: Duration = .seconds(30)
    ) async throws -> Double {
        func height() -> Double {
            view.layoutSubtreeIfNeeded()
            return Double(scroll.documentView?.frame.height ?? 0)
        }
        let first = height()
        var last = first
        var quiet = 0
        let deadline = ContinuousClock.now + limit
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
            let now = height()
            quiet = now == last ? quiet + 1 : 0
            last = now
            if quiet >= quietPolls, !growsOnLoad || last != first { return last }
        }
        XCTFail("\(name): the page held at \(Int(first)) pt for \(limit) "
                + (growsOnLoad ? "and never grew from its first layout" : "without settling"))
        return last
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for child in view.subviews { if let scroll = scrollView(in: child) { return scroll } }
        return nil
    }

    /// A failure naming a known cause reads in plain words; any other keeps jamf-cli's line.
    func testAFailureWithAKnownCauseReadsInPlainWords() {
        let command = "jamf-cli pro computers get 7"
        XCTAssertEqual(DevicePageView.failureText("[error] HTTP 401 Unauthorized", profile: "lab",
                                                  command: command),
                       "Authentication failed — check your jamf-cli profile token.\n"
                           + "HTTP 401 Unauthorized", "the cause, then jamf-cli's own line")
        let refusedClient = "Error: OAuth2 token exchange failed: invalid client credentials"
        XCTAssertTrue(
            DevicePageView.plainCause(refusedClient).hasPrefix("Authentication failed"),
            "a refused client is a refused sign-in")
        for line in ["dial tcp: connection refused", "read tcp: i/o timeout",
                     "the server did not answer in time"] {
            XCTAssertEqual(DevicePageView.plainCause(line),
                           "Network unreachable — check your connection to Jamf Pro.", line)
        }
        for line in ["device 4012 not found", "device 401 not found (HTTP 404)",
                     "could not decode the response", "404 not found"] {
            XCTAssertEqual(DevicePageView.plainCause(line), line, line)
        }
    }

    func testTheFailureCommandQuotesWhatReachesTheShell() {
        XCTAssertEqual(
            DevicePageView.cliCommand(source: .jamfProComputer, profile: "prod", id: "1234"),
            "jamf-cli -p prod pro device 1234")
        XCTAssertEqual(
            DevicePageView.cliCommand(
                source: .jamfProComputer, profile: "prod", id: "$(touch pwned); `id` it's"),
            "jamf-cli -p prod pro device '$(touch pwned); `id` it'\\''s'")
        XCTAssertEqual(
            DevicePageView.cliCommand(source: .jamfProMobile, profile: "my prod", id: "a b"),
            "jamf-cli -p 'my prod' pro mobile-devices get 'a b'")
        XCTAssertEqual(
            DevicePageView.cliCommand(source: .jamfProMobile, profile: "prod", id: "--help x"),
            "jamf-cli -p prod pro mobile-devices get -- '--help x'")
    }

    /// Ownership shows only for a Jamf Pro mobile device, in Jamf Pro's words.
    func testOwnershipIsAJamfProMobileDevicesEnrollmentLabel() {
        var pad = FleetDevice(key: "p", source: .jamfProMobile, platform: .iPadOS,
                              sourceID: "1", collected: Date())
        XCTAssertNil(DevicePageView.ownershipText(pad), "no enrollment method, no row")
        pad.enrollmentMethod = "Institutional"
        XCTAssertEqual(DevicePageView.ownershipText(pad), "ADE / Institutional")
        var school = pad
        school.source = .jamfSchool
        XCTAssertNil(DevicePageView.ownershipText(school))
    }

    /// Last inventory shows beside a check-in only; without one Last contact is that date.
    func testLastInventoryShowsOnlyBesideACheckIn() {
        var record = DeviceInventoryRecord.empty(id: "1", source: "t")
        record.inventoryDate = Date(timeIntervalSince1970: 1_788_000_000)
        XCTAssertNil(DevicePageView.lastInventoryText(record))
        record.checkInDate = Date(timeIntervalSince1970: 1_788_100_000)
        XCTAssertEqual(DevicePageView.lastInventoryText(record), record.inventoryDate
            .map(DeviceListText.day))
        XCTAssertNil(DevicePageView.lastInventoryText(nil))
    }

    /// The School ADE table dashes a blank value and copies only what a row has.
    func testTheSchoolADETableDashesBlanksAndCopiesWhatItHas() {
        XCTAssertEqual(SchoolADECard.cell(""), "—")
        XCTAssertEqual(SchoolADECard.cell("iPad13,1"), "iPad13,1")
        XCTAssertEqual(SchoolADECard.statusText("empty"), "No profile")
        XCTAssertEqual(SchoolADECard.statusText("assigned"), "Profile assigned")
        XCTAssertEqual(SchoolADECard.statusText("Unknown"), "Unknown")
        XCTAssertEqual(SchoolADECard.statusText(""), "—")
        XCTAssertEqual(SchoolCopyItems.items(serial: "S1", name: "").map(\.label),
                       ["Copy Serial Number"])
        XCTAssertEqual(SchoolCopyItems.items(serial: "S1", name: "Cart 3").map(\.value),
                       ["S1", "Cart 3"])
    }
}
