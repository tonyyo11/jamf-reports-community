import Foundation
import UniformTypeIdentifiers
import XCTest
@testable import JamfReports

/// A reveal/open of a path outside the allow-list must not fail silently — it
/// posts `.systemActionDenied` so ContentView can toast it.
final class SystemActionsDenialTests: XCTestCase {

    func testRevealOutsideAllowListReturnsFalseAndPostsNotification() {
        // /etc/hosts is real but outside the Jamf-Reports allow-list.
        let outside = URL(fileURLWithPath: "/etc/hosts")
        let expectation = expectation(forNotification: .systemActionDenied, object: nil) { note in
            (note.userInfo?["message"] as? String)?.contains("hosts") == true
        }
        let allowed = SystemActions.reveal(outside)
        XCTAssertFalse(allowed, "a path outside the allow-list must be refused")
        wait(for: [expectation], timeout: 2.0)
    }

    func testOpenNonWebSchemeIsRefusedWithNotification() {
        let bogus = URL(string: "javascript:alert(1)")!
        let expectation = expectation(forNotification: .systemActionDenied, object: nil)
        SystemActions.open(bogus)
        wait(for: [expectation], timeout: 2.0)
    }

    /// A folder the app creates on first use — run logs before the first run —
    /// is inside the allow-list; the toast used to say it was outside.
    func testOpenMissingFolderInsideAllowListSaysItDoesNotExistYet() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let missing = home.appendingPathComponent(
            "Jamf-Reports/jrc-missing-\(UUID().uuidString)/automation/logs", isDirectory: true)
        let expectation = expectation(forNotification: .systemActionDenied, object: nil) { note in
            let message = note.userInfo?["message"] as? String ?? ""
            return message.contains("does not exist yet") && !message.contains("outside")
        }
        SystemActions.openFolder(missing)
        wait(for: [expectation], timeout: 2.0)
    }

    func testOpenFolderOutsideAllowListStillSaysOutside() {
        let outside = URL(fileURLWithPath: "/etc", isDirectory: true)
        let expectation = expectation(forNotification: .systemActionDenied, object: nil) { note in
            (note.userInfo?["message"] as? String)?.contains("outside the app's allowed") == true
        }
        SystemActions.openFolder(outside)
        wait(for: [expectation], timeout: 2.0)
    }

    /// `open` launches whatever is at the path, so Open Folder takes a folder only.
    /// A Copy or Export made while a workspaces folder could not be read says so.
    func testASharingGapIsSaidAndOnlyThen() {
        let said = expectation(forNotification: .systemActionDenied, object: nil) {
            ($0.userInfo?["message"] as? String)?.contains("may not be hidden") == true
        }
        SystemActions.warnOfSharingGap(isListed: false)
        wait(for: [said], timeout: 2)

        let quiet = expectation(forNotification: .systemActionDenied, object: nil)
        quiet.isInverted = true
        SystemActions.warnOfSharingGap(isListed: true)
        wait(for: [quiet], timeout: 0.2)
    }

    func testOpenFolderRefusesAFileOrAnAppWhereAFolderBelongs() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-openfolder-\(UUID().uuidString)", isDirectory: true)
        let file = root.appendingPathComponent("ws/automation/logs")
        let app = root.appendingPathComponent("ws/Tool.app", isDirectory: true)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try Data().write(to: file)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT") }

        for planted in [file, app] {
            let refused = expectation(forNotification: .systemActionDenied, object: nil) { note in
                (note.userInfo?["message"] as? String)?.contains("is not a folder") == true
            }
            SystemActions.openFolder(planted)
            wait(for: [refused], timeout: 2.0)
        }
    }

    private func workspaceFolder() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-open-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent("ws", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        return workspace
    }

    /// Runs `open` on `url` and waits for the message that names it.
    private func assertRefused(_ url: URL, open: (URL) -> Void) {
        let name = url.lastPathComponent
        let said = expectation(forNotification: .systemActionDenied, object: nil) { note in
            (note.userInfo?["message"] as? String)?.contains(name) == true
        }
        open(url)
        wait(for: [said], timeout: 2.0)
    }

    /// Open takes a report, a CSV folder or config.yaml, and says so when it is given anything
    /// else.
    func testOpenTakesReportsAndConfigOnly() throws {
        let workspace = try workspaceFolder()
        func file(_ name: String) throws -> URL {
            let url = workspace.appendingPathComponent(name)
            try Data("x".utf8).write(to: url)
            return url
        }
        func folder(_ name: String) throws -> URL {
            let url = workspace.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            return url
        }
        func link(_ name: String, to target: URL) throws -> URL {
            let url = workspace.appendingPathComponent(name)
            try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
            return url
        }
        var opened: [String] = []
        func open(_ url: URL) {
            SystemActions.open(url, appForType: { _ in workspace }) { item, _ in
                opened.append(item.lastPathComponent)
            }
        }

        var package = try folder("packaged_csv")
        var values = URLResourceValues()
        values.isPackage = true
        try package.setResourceValues(values)
        let notes = try file("notes.txt")
        let plain = try folder("plain")
        for refused in [
            notes, plain, package, try file("no-extension"),
            try link("other.xlsx", to: notes), try link("other.html", to: plain),
            try link("week_csv", to: package), workspace.appendingPathComponent("gone.xlsx"),
        ] { assertRefused(refused, open: open) }
        XCTAssertEqual(opened, [])

        let report = try file("weekly.xlsx")
        for url in [
            report, try file("weekly.HTML"), try file("weekly.pdf"), try file("devices.csv"),
            try file("config.yaml"), try folder("weekly_csv"), try link("latest.xlsx", to: report),
        ] { open(url) }
        open(try XCTUnwrap(URL(string: "https://example.com/report")))
        XCTAssertEqual(opened, [
            "weekly.xlsx", "weekly.HTML", "weekly.pdf", "devices.csv", "config.yaml",
            "weekly_csv", "weekly.xlsx", "report",
        ])
    }

    func testAnItemThatOnlyPointsAtAnotherIsRefused() throws {
        let workspace = try workspaceFolder()
        let notes = workspace.appendingPathComponent("notes.txt")
        try Data("x".utf8).write(to: notes)
        let pointer = try notes.bookmarkData(options: .suitableForBookmarkFile)
        var opened: [String] = []
        for name in ["weekly.xlsx", "config.yaml"] {
            let url = workspace.appendingPathComponent(name)
            try URL.writeBookmarkData(pointer, to: url)
            assertRefused(url) {
                SystemActions.open($0, appForType: { _ in workspace }) { item, _ in
                    opened.append(item.lastPathComponent)
                }
            }
        }
        XCTAssertEqual(opened, [])
    }

    /// The app is the default one for the kind of file; with none, a message says so.
    func testAReportOpensInTheDefaultAppForItsType() throws {
        let workspace = try workspaceFolder()
        let report = workspace.appendingPathComponent("devices.csv")
        try Data("x".utf8).write(to: report)
        let app = URL(fileURLWithPath: "/Applications/Example.app")
        var opened: [URL?] = []
        SystemActions.open(report, appForType: { $0 == .commaSeparatedText ? app : nil }) {
            opened.append($1)
        }
        XCTAssertEqual(opened, [app])

        assertRefused(report) {
            SystemActions.open($0, appForType: { _ in nil }) { opened.append($1) }
        }
        XCTAssertEqual(opened, [app])
    }

    func testRefusalMessagesNameTheirCause() {
        let logs = URL(fileURLWithPath: "/Users/admin/Jamf-Reports/acme/automation/logs")
        XCTAssertEqual(
            SystemActions.refusalMessage(.missingFolder, url: logs, verb: "open"),
            "Can't open \"logs\" — the folder does not exist yet.")
        XCTAssertTrue(
            SystemActions.refusalMessage(.outsideAllowedFolders, url: logs, verb: "reveal")
                .hasPrefix("Can't reveal \"logs\" — it's outside the app's allowed folders"))
    }

    /// A moved workspaces folder is named as it is, not as the default.
    func testTheOutsideRefusalNamesTheWorkspacesFolderInUse() {
        let moved = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-moved-reports", isDirectory: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", moved.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT") }

        for verb in ["reveal", "open"] {
            let said = SystemActions.refusalMessage(
                .outsideAllowedFolders, url: URL(fileURLWithPath: "/etc/hosts"), verb: verb)

            XCTAssertTrue(said.contains("jrc-moved-reports, LaunchAgents, Logs"), said)
            XCTAssertFalse(said.contains("~/Jamf-Reports"), said)
        }
    }

    /// A folder under the home folder is shown with `~`, so the toast names no account.
    func testTheOutsideRefusalAbbreviatesAFolderUnderHome() {
        let under = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("jrc-never-made-reports", isDirectory: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", under.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT") }

        let said = SystemActions.refusalMessage(
            .outsideAllowedFolders, url: URL(fileURLWithPath: "/etc/hosts"), verb: "open")

        XCTAssertTrue(said.contains("(~/jrc-never-made-reports, "), said)
    }

    func testAllowedPathDoesNotPostDenial() {
        // A path inside ~/Jamf-Reports canonicalizes; reveal returns true and
        // must NOT post a denial. (It may activate Finder; harmless in CI.)
        let home = FileManager.default.homeDirectoryForCurrentUser
        let inside = home.appendingPathComponent("Jamf-Reports")
        let denial = expectation(forNotification: .systemActionDenied, object: nil)
        denial.isInverted = true
        _ = SystemActions.reveal(inside)
        wait(for: [denial], timeout: 0.5)
    }
}
