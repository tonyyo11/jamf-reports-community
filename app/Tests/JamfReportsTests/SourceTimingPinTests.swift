import XCTest
@testable import JamfReports

/// A peer on a shared workspace can rewrite `profiles.protect` or `profiles.security_cloud` in
/// the config.yaml every Mac reads. Collect holds the new name until it is confirmed on this Mac;
/// the plan Data Sources shows and Source timing runs from must hold it the same way, so no
/// `jamf-cli -p <that login>` goes out for a row collect would not run.
@MainActor
final class SourceTimingPinTests: XCTestCase {
    private typealias Assembly = CollectSourcesPlanAssembly

    private let profile = "lab"
    nonisolated(unsafe) private var root: URL!
    nonisolated(unsafe) private var appSupport: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-timing-pin-\(UUID().uuidString)", isDirectory: true)
        appSupport = root.appendingPathComponent(".app-support", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent(profile, isDirectory: true),
            withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: appSupport, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        _ = useTemporaryTickLock()
    }

    override func tearDownWithError() throws {
        unsetenv("JRC_TEST_WORKSPACES_ROOT")
        try? FileManager.default.removeItem(at: root)
    }

    private var configURL: URL {
        root.appendingPathComponent(profile).appendingPathComponent("config.yaml")
    }

    private func write(protect: String, securityCloud: String) throws {
        try """
        shared_workspace:
          enabled: true
        profiles:
          jamf_pro: \(profile)
          protect: \(protect)
          security_cloud: \(securityCloud)
        """.write(to: configURL, atomically: true, encoding: .utf8)
    }

    /// First sight holds a Security Cloud login whatever it names; the Doctor's Confirm pins the
    /// values in the file as they are now.
    private func pinTheFile() throws {
        try SharedConfigPin.confirm(
            profile: profile,
            drifts: SharedConfigPin.check(profile: profile, appSupport: appSupport).drifts,
            appSupport: appSupport)
    }

    private func assembled() throws -> Assembly.Result {
        Assembly.build(
            profile: profile, config: try ConfigLoader.load(from: configURL),
            installedVersion: "1.38.0", skipExpensive: false, authResolver: { _ in nil },
            advisoryCauses: { _ in [:] }, fleetState: { .unknown }, appSupport: appSupport)
    }

    private func addOnRows(_ plan: CollectSourcesPlan) -> [CollectSourcesPlan.Source] {
        plan.sources.filter { $0.product == .protect || $0.product == .securityCloud }
    }

    func testAConfirmedLoginsRowsAreRunnable() throws {
        try write(protect: "protect-a", securityCloud: "sc-a")
        try pinTheFile()
        let plan = try assembled().plan
        XCTAssertFalse(addOnRows(plan).isEmpty)
        XCTAssertTrue(addOnRows(plan).allSatisfy { $0.skipReason == nil })
        XCTAssertTrue(plan.timeableSources.contains { $0.product == .protect })
        XCTAssertTrue(plan.timeableSources.contains { $0.product == .securityCloud })
    }

    func testALoginAPeerChangedHasNoRunnableRow() throws {
        try write(protect: "protect-a", securityCloud: "sc-a")
        try pinTheFile()
        try write(protect: "someone-elses", securityCloud: "another-tenant")
        let plan = try assembled().plan
        let protect = plan.sources.filter { $0.product == .protect }
        let security = plan.sources.filter { $0.product == .securityCloud }
        XCTAssertFalse(protect.isEmpty)
        XCTAssertFalse(security.isEmpty)
        XCTAssertTrue(protect.allSatisfy {
            $0.skipReason?.contains("profiles.protect in the shared config.yaml is not confirmed") == true
        }, "\(protect.map(\.skipReason))")
        XCTAssertTrue(security.allSatisfy {
            $0.skipReason?.contains("profiles.security_cloud in the shared config.yaml is not confirmed")
                == true
        }, "\(security.map(\.skipReason))")
        XCTAssertTrue(plan.timeableSources.allSatisfy { $0.product == .jamfPro },
                      "only the workspace's own login stays timeable")
        XCTAssertFalse(plan.timeableSources.isEmpty)
    }

    /// A config.yaml that does not decode is a refusal, not "no config": read as nil it would
    /// start the run with default settings, and route a School login as Jamf Pro.
    func testAConfigThatDoesNotDecodeRefusesTheRunAndAMissingOneDoesNot() throws {
        try "profiles: [unclosed\n".write(to: configURL, atomically: true, encoding: .utf8)
        let refused = SourceTimingService.liveCurrent(
            profile: profile, installedVersion: "1.38.0", appSupport: appSupport)
        XCTAssertEqual(refused.refusal?.contains("does not decode"), true, "\(refused.refusal)")
        try FileManager.default.removeItem(at: configURL)
        let missing = SourceTimingService.liveCurrent(
            profile: profile, installedVersion: "1.38.0", appSupport: appSupport)
        XCTAssertEqual(missing.refusal?.contains("does not decode") ?? false, false)
    }

    /// The run asks the workspace as it is now: a peer's change after the card was drawn is
    /// held at run start, no command goes out for it, and the row is recorded as not run.
    func testARunNeverSendsACommandToALoginAPeerChanged() async throws {
        try write(protect: "protect-a", securityCloud: "sc-a")
        try pinTheFile()
        try write(protect: "someone-elses", securityCloud: "another-tenant")
        let support = appSupport!
        let dependencies = timingDependencies(directory: try timingTempFolder())
        let live = SourceTimingService.Dependencies(
            installedVersion: { "1.38.0" },
            current: { profile, version in
                SourceTimingService.liveCurrent(
                    profile: profile, installedVersion: version, appSupport: support)
            },
            directory: dependencies.directory, scopeIDs: dependencies.scopeIDs,
            serverHosts: dependencies.serverHosts, basePaths: dependencies.basePaths,
            localWorkspaces: dependencies.localWorkspaces,
            loginAllowed: dependencies.loginAllowed)
        let plan = try assembled().plan
        let protectKind = try XCTUnwrap(plan.sources.first { $0.product == .protect }).kind
        let securityKind = ReportEngine.securityRiskKind
        let executor = StubTimingExecutor()
        let result = try await SourceTimingService.run(
            profile: profile, kinds: ["computers", protectKind, securityKind],
            executor: executor, dependencies: live)
        XCTAssertEqual(executor.asks.map(\.kind), ["computers"])
        XCTAssertEqual(executor.asks.map(\.profile), [profile])
        XCTAssertEqual(result.record.commands.map(\.outcome), [.finished, .skipped, .skipped])
        XCTAssertNotNil(result.skipReasons[protectKind])
        XCTAssertNotNil(result.skipReasons[securityKind])
    }
}
