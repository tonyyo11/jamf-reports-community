import XCTest

/// A jamf-cli child gets `JAMF_CLI_TIMEOUT_RETRIES=0` when its limit is shorter than jamf-cli's
/// own retry wait, and the one place that decides is `CLIBridge.limiting(retriesFor:in:)`. A
/// file that launches a `Process` without it would let a fifth short-limit call run mid-retry,
/// so the launch sites are counted: a new `Process()` must go through the seam, or be added here
/// with the reason it has no limit to match. A count must equal its baseline.
final class CLIBridgeRetryBudgetScanTests: XCTestCase {
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Sources/JamfReports", isDirectory: true)

    /// Per file: its `Process()` launches, how many of them go through the seam, and why the
    /// rest do not.
    private static let launches: [String: (processes: Int, seamed: Int, why: String)] = [
        "Services/CLIBridge.swift": (2, 2, "`run` and `runAndCapture`, every limited child."),
        "Services/JamfCLIProbe.swift": (1, 1, "The probe and the device detail lookup."),
        "Services/JamfCLIInstaller.swift": (1, 0, "Runs the installer, not jamf-cli."),
        "Services/OnboardingFlow.swift": (1, 1, "The login on a terminal, with its own 120 s limit."),
    ]

    private func count(_ pattern: String, in file: String) throws -> Int {
        let text = try String(
            contentsOf: Self.sources.appendingPathComponent(file), encoding: .utf8)
        let code = text.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.drop { $0 == " " }.hasPrefix("//") }.joined(separator: "\n")
        return try NSRegularExpression(pattern: pattern).numberOfMatches(
            in: code, range: NSRange(location: 0, length: code.utf16.count))
    }

    func testEveryProcessLaunchIsAccountedFor() throws {
        let walker = try XCTUnwrap(FileManager.default.enumerator(atPath: Self.sources.path))
        var found: [String: Int] = [:]
        for case let relative as String in walker where relative.hasSuffix(".swift") {
            let hits = try count(#"\bProcess\(\)"#, in: relative)
            if hits > 0 { found[relative] = hits }
        }
        XCTAssertEqual(found, Self.launches.mapValues(\.processes), "a Process() launch changed: "
            + "route its environment through CLIBridge.limiting(retriesFor:in:) and list it here")
    }

    /// `JamfCLIInstaller.runProcess` and `runProcessSync` start a child with no retry setting. Each
    /// call site runs something other than jamf-cli (ditto, mdutil, launchctl, brew, tar, unzip,
    /// the archive listing). A new one is counted here, so a jamf-cli call cannot slip through them.
    private static let helperCalls: [String: Int] = [
        "Services/DiagnosticBundleService.swift": 1,  // ditto
        "Services/WorkspaceMigration.swift": 1,  // mdutil
        "Services/LaunchAgentService.swift": 1,  // launchctl
        "Services/JamfCLIInstaller.swift": 8,  // brew (5), tar, unzip, the archive listing
    ]

    func testNoJamfCLICallUsesTheInstallerLaunchers() throws {
        let walker = try XCTUnwrap(FileManager.default.enumerator(atPath: Self.sources.path))
        var found: [String: Int] = [:]
        for case let relative as String in walker where relative.hasSuffix(".swift") {
            let hits = try count(#"(?<!func )\brunProcess(Sync)?\(\s*executable:"#, in: relative)
            if hits > 0 { found[relative] = hits }
        }
        XCTAssertEqual(found, Self.helperCalls, "a runProcess call changed: a jamf-cli call must go "
            + "through CLIBridge with its limit, not these launchers, which never turn retries off")
    }

    func testTheSeamedLaunchesCallTheSeam() throws {
        for (file, site) in Self.launches where site.seamed > 0 {
            let calls = try count(#"limiting\(\s*retriesFor:\s*timeout,"#, in: file)
            XCTAssertEqual(calls, site.seamed, "\(file): \(site.why)")
        }
    }
}
