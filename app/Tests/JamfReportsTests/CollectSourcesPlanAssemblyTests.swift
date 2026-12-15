import XCTest
@testable import JamfReports

/// The one assembly of `CollectSourcesPlan.Inputs` that Data Sources and the Security Cloud
/// part share. The expected values are written here from the plan's rules, not read back from
/// the code the assembly replaced. Every reader is injected: no jamf-cli is asked and no
/// state file is read.
final class CollectSourcesPlanAssemblyTests: XCTestCase {
    private typealias Assembly = CollectSourcesPlanAssembly

    private func build(
        _ yaml: String, profile: String = "ws",
        resolve: @escaping (String) -> ProfileAuthMethod.Resolved? = { _ in nil },
        fleet: @escaping () -> FleetState = { .unknown }
    ) throws -> Assembly.Result {
        Assembly.build(
            profile: profile, config: try ConfigLoader.loadFromString(yaml),
            installedVersion: "1.38.0", skipExpensive: false, authResolver: resolve,
            advisoryCauses: { _ in [:] }, fleetState: fleet)
    }

    private func source(_ result: Assembly.Result, _ kind: String) -> CollectSourcesPlan.Source? {
        result.plan.sources.first { $0.kind == kind }
    }

    private func login(_ product: JamfCLIProduct) -> ProfileAuthMethod.Resolved {
        .init(authMethod: "oauth2", isTenantLevel: false, product: product)
    }

    func testAJamfProWorkspaceListsTheSecurityRiskSourceRunning() throws {
        let result = try build("profiles:\n  jamf_pro: ws\n  security_cloud: ws-sc\n")
        XCTAssertEqual(result.product, .jamfPro)
        XCTAssertEqual(result.environment.securityCloud, "ws-sc")
        let risk = try XCTUnwrap(source(result, "security-risk"))
        XCTAssertEqual(risk.product, .securityCloud)
        XCTAssertNil(risk.skipReason)
        XCTAssertEqual(risk.command, "security risk list")
        XCTAssertNotNil(source(result, "computers"), "the Jamf Pro matrix is in the same plan")
    }

    func testCollectSkipTurnsTheSecurityRiskSourceOff() throws {
        let result = try build(
            "profiles:\n  jamf_pro: ws\n  security_cloud: ws-sc\n"
                + "jamf_cli:\n  collect_skip:\n    - security-risk\n")
        XCTAssertEqual(source(result, "security-risk")?.skipReason, "listed in jamf_cli.collect_skip")
    }

    func testAnotherProductsLoginRefusesTheSecurityRiskSource() throws {
        let result = try build(
            "profiles:\n  jamf_pro: ws\n  security_cloud: ws-sc\n",
            resolve: { $0 == "ws-sc" ? self.login(.pro) : nil })
        XCTAssertEqual(
            source(result, "security-risk")?.skipReason,
            "'ws-sc' is a Jamf Pro profile, not a Jamf Security Cloud profile")
    }

    func testNoSecurityCloudProfileListsNoSecurityRiskSource() throws {
        XCTAssertNil(source(try build("profiles:\n  jamf_pro: ws\n"), "security-risk"))
    }

    func testASchoolWorkspaceCollectsSchoolKindsAndTheSecurityRiskSource() throws {
        let result = try build(
            "profiles:\n  jamf_school: ws\n  security_cloud: ws-sc\n",
            resolve: { $0 == "ws" ? self.login(.school) : nil }, fleet: {
                XCTFail("fleet state is a Jamf Pro read")
                return .unknown
            })
        XCTAssertEqual(result.product, .jamfSchool)
        XCTAssertEqual(result.workspaceAuth?.product, .school)
        XCTAssertTrue(result.plan.sources.contains { $0.product == .school })
        XCTAssertNil(source(result, "computers"), "no Jamf Pro command on a School workspace")
        XCTAssertNil(source(result, "security-risk")?.skipReason)
    }

    func testAProtectOnlyWorkspaceCollectsOnlyProtect() throws {
        let result = try build("profiles:\n  protect: ws-protect\n  security_cloud: ws-sc\n")
        XCTAssertTrue(result.plan.protectOnly)
        XCTAssertTrue(result.plan.sources.allSatisfy { $0.product == .protect })
        XCTAssertNil(source(result, "security-risk"), "nothing but Protect runs there")
    }

    func testTheFleetStateIsReadOnlyForJamfPro() throws {
        var reads = 0
        _ = try build("profiles:\n  jamf_pro: ws\n", fleet: { reads += 1; return .unknown })
        XCTAssertEqual(reads, 1)
    }

    func testEveryLoginIsResolvedThroughTheInjectedResolver() throws {
        var asked: Set<String> = []
        _ = try build(
            "profiles:\n  jamf_pro: ws\n  protect: ws-p\n  security_cloud: ws-sc\n",
            resolve: { asked.insert($0); return nil })
        XCTAssertTrue(asked.isSuperset(of: ["ws", "ws-p", "ws-sc"]), "\(asked)")
    }
}
