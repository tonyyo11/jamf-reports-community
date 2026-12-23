import XCTest
import os
@testable import JamfReports

/// A shared workspace whose record of the settings this Mac accepted (the pin) cannot be read
/// holds every key, as `check` always did. Outside Config Doctor a person finds out from the
/// banner, a run log that says it once and a Needs attention item, and the run itself goes on:
/// the product follows the shared file meanwhile (decision log 2026-12-20: a damaged local
/// file is outside the app's job; the alert is what the app owes).
final class SharedConfigPinUnreadableAlertTests: XCTestCase {

    private let workspaceName = "pinalert"
    private var root: URL!
    private var support: URL!
    private var config: URL!

    override func setUpWithError() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-pinalert-\(UUID().uuidString)", isDirectory: true)
        self.root = root
        support = root.appendingPathComponent(".support", isDirectory: true)
        let workspace = root.appendingPathComponent(workspaceName, isDirectory: true)
        // The sync tool's marker makes the root shared, so the workspace has a pin.
        for folder in [root.appendingPathComponent(".stfolder"), workspace, support!] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        config = workspace.appendingPathComponent("config.yaml")
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        try writeConfig("profiles:\n  jamf_pro: \(workspaceName)\n")
    }

    private func writeConfig(_ text: String) throws {
        try text.write(to: config, atomically: true, encoding: .utf8)
    }

    /// The pin as the first sight wrote it.
    private func pinTheWorkspace() throws {
        let check = SharedConfigPin.check(profile: workspaceName, appSupport: support)
        XCTAssertNotNil(check.pinned)
        XCTAssertTrue(check.drifts.isEmpty)
    }

    /// What a damaged pin file, or a stop that did not finish, leaves at the pin's name.
    private func pinURL() throws -> URL {
        try XCTUnwrap(SharedConfigPin.storeURL(workspace: workspaceName, appSupport: support))
    }

    private func damageThePin(_ text: String = "not a pin") throws {
        let url = try pinURL()
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private final class Lines: Sendable {
        private let store = OSAllocatedUnfairLock(initialState: [String]())
        func append(_ line: CLIBridge.LogLine) { store.withLock { $0.append(line.text) } }
        var texts: [String] { store.withLock { $0 } }
    }

    private func checkpointOnce(_ log: AttentionLog? = nil) -> [String] {
        let lines = Lines()
        let run = { SharedConfigPin.checkpoint(
            profile: self.workspaceName, appSupport: self.support, onLine: { lines.append($0) }) }
        if let log { AttentionLog.$current.withValue(log, operation: { _ = run() }) } else { _ = run() }
        return lines.texts
    }

    // MARK: - What a person sees

    /// Today's baseline, unchanged by the alert: every key is held and the banner lists them.
    func testAnUnreadablePinHoldsEveryKeyAndTheBannerNamesThem() throws {
        try pinTheWorkspace()
        try damageThePin()
        let check = SharedConfigPin.check(profile: workspaceName, appSupport: support)
        XCTAssertNil(check.pinned)
        XCTAssertEqual(check.drifts.count, SharedConfigPin.Key.allCases.count)
        XCTAssertTrue(check.drifts.allSatisfy { $0.pinned == SharedConfigPin.unreadableNote })
        XCTAssertEqual(
            WorkspaceStore.sharedConfigBanner(check: check).held.count,
            SharedConfigPin.Key.allCases.count)
    }

    /// One line a run, that says what is true: nothing changed, the record cannot be read.
    func testAnUnreadablePinIsSaidOnceInTheRunLog() async throws {
        try pinTheWorkspace()
        for damage in ["not a pin", "removal pending: this is not a pin\n"] {
            try damageThePin(damage)
            let lines = Lines()
            await SharedConfigPin.announcingOnce {
                for _ in 0..<2 {
                    SharedConfigPin.checkpoint(
                        profile: workspaceName, appSupport: support, onLine: { lines.append($0) })
                }
            }
            let warns = lines.texts.filter { $0.hasPrefix("[warn]") }
            XCTAssertEqual(warns.count, 1, "\(damage.debugDescription): \(warns)")
            let text = try XCTUnwrap(warns.first)
            XCTAssertTrue(text.contains("cannot read its record of the shared settings"), text)
            XCTAssertTrue(text.contains("product follows the shared config.yaml"), text)
            XCTAssertTrue(text.contains("Confirm in Config Doctor"), text)
            XCTAssertFalse(text.contains("changed"), "nothing changed; the record cannot be read")
        }
    }

    func testAnUnreadablePinRaisesOneNeedsAttentionItem() throws {
        try pinTheWorkspace()
        try damageThePin()
        let log = AttentionLog(profile: workspaceName, usesAppRecord: false)
        _ = checkpointOnce(log)
        guard case .raised(let message)? = log.changes[.sharedConfigPinUnreadable]
        else { return XCTFail("\(log.changes)") }
        XCTAssertTrue(message.contains("This Mac cannot read its record"), message)
        XCTAssertTrue(message.contains("follows the shared file"), message)
        XCTAssertTrue(message.contains("Confirm in Config Doctor"), message)
        XCTAssertLessThanOrEqual(message.count, AttentionItem.maxMessageLength)
        XCTAssertEqual(log.changes.count, 1, "the run raised this item and nothing else")
        XCTAssertEqual(AttentionCode.sharedConfigPinUnreadable.destination, .runHistory)
    }

    /// The item goes when this Mac's record reads again, and a clean workspace never raises it.
    func testAReadablePinClearsTheItemAndRaisesNone() throws {
        try pinTheWorkspace()
        let clean = AttentionLog(profile: workspaceName, usesAppRecord: false)
        XCTAssertEqual(checkpointOnce(clean), [])
        XCTAssertEqual(clean.changes[.sharedConfigPinUnreadable], .cleared)

        try damageThePin()
        let url = try pinURL()
        try FileManager.default.removeItem(at: url)
        try pinTheWorkspace()
        let after = AttentionLog(profile: workspaceName, usesAppRecord: false)
        _ = checkpointOnce(after)
        XCTAssertEqual(after.changes[.sharedConfigPinUnreadable], .cleared)
    }

    /// The record is gone and the folder is not shared any more, so there is no pin to read.
    func testARecordThatIsGoneClearsTheItem() throws {
        try pinTheWorkspace()
        try FileManager.default.removeItem(at: try pinURL())
        try FileManager.default.removeItem(at: root.appendingPathComponent(".stfolder"))
        let log = AttentionLog(profile: workspaceName, usesAppRecord: false)
        XCTAssertEqual(checkpointOnce(log), [])
        XCTAssertEqual(log.changes[.sharedConfigPinUnreadable], .cleared)
    }

    /// While config.yaml does not read, nothing was learned about the record.
    func testAConfigThatDoesNotReadLeavesTheItemAsItWas() throws {
        try pinTheWorkspace()
        try damageThePin()
        try FileManager.default.removeItem(at: config)
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        let log = AttentionLog(profile: workspaceName, usesAppRecord: false)
        XCTAssertEqual(checkpointOnce(log).count, 1)
        XCTAssertNil(log.changes[.sharedConfigPinUnreadable])
    }

    // MARK: - What the run does

    /// Decided 2026-12-20: with no pin to read, the product is the file's own, as before the
    /// pin existed, so a damaged local file does not stop the unattended runs. Every other key
    /// stays held (the first test). A later change to this is deliberate: it breaks here.
    func testWithAnUnreadablePinTheRunFollowsTheFileForTheProduct() throws {
        try pinTheWorkspace()
        let school = try ConfigLoader.loadFromString("profiles:\n  jamf_school: \(workspaceName)\n")
        func product() -> EnvironmentProfiles.Product? {
            EnvironmentProfiles.resolve(
                config: school, workspace: workspaceName, appSupport: support).product
        }
        XCTAssertEqual(product(), .jamfPro, "control: a readable pin holds the product")

        try damageThePin()
        XCTAssertNil(SharedConfigPin.pinnedProduct(profile: workspaceName, appSupport: support))
        XCTAssertEqual(product(), .jamfSchool, "an unreadable pin holds nothing: the file stands")
    }
}
