import XCTest
@testable import JamfReports

/// A secret stays while a field still needs correcting and goes when the binary is refused. The
/// stub is a shell script that must never run in these cases (it counts its calls).
/// The success path (secret cleared before the credential check) is not driven here: it needs
/// the PTY launch gate, which has no test seam.
@MainActor
final class OnboardingSecretLifecycleTests: XCTestCase {
    nonisolated(unsafe) private var scratch: URL!

    override func setUpWithError() throws {
        scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("secret-lifecycle-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: scratch)
    }

    private func stub() throws -> URL {
        let marker = scratch.appendingPathComponent("calls")
        let url = scratch.appendingPathComponent("setup-stub")
        let body = """
            #!/bin/sh
            echo x >> '\(marker.path)'
            """
        try body.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }

    private func calls() -> Int {
        let text = try? String(
            contentsOf: scratch.appendingPathComponent("calls"), encoding: .utf8)
        return text?.split(separator: "\n").count ?? 0
    }

    /// What a setup the name guard admits ends with here: the launch itself verifies the
    /// binary's signature and the stub has none, so the stub never runs.
    private var unsignedStubRefusal: String {
        "jamf-cli signature verification failed — binary may be untrusted"
    }

    private func makeFlow(
        binary: URL?, gatePasses: Bool = true, login: OnboardingFlow.NamedLogin = .free
    ) -> OnboardingFlow {
        OnboardingFlow(
            profileLister: { [] }, loginNamed: { _ in login }, binaryLocator: { binary },
            binaryGate: { _ in
                if !gatePasses { throw OnboardingFlow.FlowError.processFailed("untrusted") }
            })
    }

    private func fillProtect(_ flow: OnboardingFlow) {
        flow.protectProfileName = "prot-lifecycle"
        flow.protectURL = "https://acme.protect.jamfcloud.com"
        flow.protectClientID = "client-id"
        flow.protectClientSecret = Data("protect-secret".utf8)
    }

    private func fillSchool(_ flow: OnboardingFlow) {
        flow.schoolProfileName = "school-lifecycle"
        flow.schoolURL = "https://acme.jamfschool.com"
        flow.schoolNetworkID = "4242"
        flow.schoolAPIKey = Data("school-key".utf8)
    }

    func test_aBinaryThatFailsTheSignatureGateIsNotHandedAnySecret() async throws {
        let binary = try stub()
        let protect = makeFlow(binary: binary, gatePasses: false)
        fillProtect(protect)
        await protect.registerProtectProfile()
        XCTAssertNotNil(protect.protectConnectionError)
        XCTAssertTrue(protect.protectClientSecret.isEmpty)

        let school = makeFlow(binary: binary, gatePasses: false)
        fillSchool(school)
        await school.registerSchoolProfile()
        XCTAssertNotNil(school.schoolConnectionError)
        XCTAssertTrue(school.schoolAPIKey.isEmpty)
        XCTAssertEqual(calls(), 0)
    }

    func test_validationFailuresKeepTheTypedSecret() async throws {
        let protect = makeFlow(binary: try stub())
        fillProtect(protect)
        protect.protectURL = "http://acme.protect.jamfcloud.com"
        await protect.registerProtectProfile()
        XCTAssertNotNil(protect.protectConnectionError)
        XCTAssertEqual(protect.protectClientSecret, Data("protect-secret".utf8))

        let school = makeFlow(binary: try stub())
        fillSchool(school)
        school.schoolURL = "http://acme.jamfschool.com"
        await school.registerSchoolProfile()
        XCTAssertNotNil(school.schoolConnectionError)
        XCTAssertEqual(school.schoolAPIKey, Data("school-key".utf8))
        XCTAssertEqual(calls(), 0, "no secret reached a binary")
    }

    /// Refused before jamf-cli saves the login, not after, when the config write would refuse it.
    func test_aLoginAProtectOnlyWorkspaceCannotRunOnNeverReachesTheBinary() async throws {
        setenv("JRC_TEST_WORKSPACES_ROOT", scratch.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT") }
        let folder = scratch.appendingPathComponent("only-protect", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try "profiles:\n  protect: only-protect\n".write(
            to: folder.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let flow = makeFlow(binary: try stub())
        fillProtect(flow)
        flow.profileName = "only-protect"
        await flow.registerProtectProfile()
        XCTAssertEqual(
            flow.protectConnectionError,
            ProfilesConfigWriter.WriteError.otherLoginCannotRun(
                name: "prot-lifecycle", workspace: "only-protect").localizedDescription)
        XCTAssertEqual(flow.protectClientSecret, Data("protect-secret".utf8))
        XCTAssertEqual(calls(), 0)
    }

    /// Setup may write over the login that has the name, so another product's is never named to it.
    func test_theNameOfAnotherProductsLoginNeverReachesTheBinary() async throws {
        let protect = makeFlow(binary: try stub(), login: .taken(spelled: "prot-lifecycle", product: .pro))
        fillProtect(protect)
        await protect.registerProtectProfile()
        XCTAssertEqual(
            protect.protectConnectionError,
            OnboardingFlow.FlowError.loginTaken(
                name: "prot-lifecycle", by: .pro, product: .protect).localizedDescription)
        XCTAssertEqual(protect.protectClientSecret, Data("protect-secret".utf8))

        let school = makeFlow(binary: try stub(), login: .taken(spelled: "school-lifecycle", product: .protect))
        fillSchool(school)
        await school.registerSchoolProfile()
        XCTAssertEqual(
            school.schoolConnectionError,
            OnboardingFlow.FlowError.loginTaken(
                name: "school-lifecycle", by: .protect, product: .school).localizedDescription)
        XCTAssertEqual(school.schoolAPIKey, Data("school-key".utf8))
        XCTAssertEqual(calls(), 0)

        let own = makeFlow(binary: try stub(), login: .taken(spelled: "prot-lifecycle", product: .protect))
        fillProtect(own)
        await own.registerProtectProfile()
        XCTAssertEqual(
            own.protectConnectionError, unsignedStubRefusal, "its own is set up again")
    }

    /// The two Jamf Pro setups run `config add-profile`, which writes over the login.
    func test_jamfProSetupLeavesAnotherProductsLoginAlone() async throws {
        for type in [OnboardingFlow.ProConnectionType.oauth2, .platformGateway] {
            let flow = makeFlow(
                binary: try stub(), login: .taken(spelled: "acme", product: .protect))
            flow.proConnectionType = type
            flow.profileName = "acme"
            flow.jamfURL = "https://acme.jamfcloud.com"
            flow.platformScope = .environment
            flow.platformScopeID = "3f2b8c1e-5d4a-4e7b-9c10-a1b2c3d4e5f6"
            do {
                try await flow.registerJamfCLIProfile()
                XCTFail("\(type) set up over a Jamf Protect login")
            } catch {
                XCTAssertEqual(
                    error.localizedDescription,
                    OnboardingFlow.FlowError.loginTaken(
                        name: "acme", by: .protect, product: .pro).localizedDescription, "\(type)")
            }
        }
        XCTAssertEqual(calls(), 0)
    }

    /// "Set up Jamf School" after a Jamf Pro attempt goes on under the login that attempt made.
    func test_schoolSetupMayReplaceTheLoginItsJamfProAttemptMade() async throws {
        let login = OnboardingFlow.NamedLogin.taken(spelled: "school-lifecycle", product: .pro)
        let refusal = OnboardingFlow.FlowError.loginTaken(
            name: "school-lifecycle", by: .pro, product: .school).localizedDescription
        let pro = makeFlow(binary: try stub())
        for made in [false, true] {
            if made { pro.noteCreatedProfile("school-lifecycle") }
            let school = makeFlow(binary: try stub(), login: login)
            school.takeOver(from: pro)
            fillSchool(school)
            await school.registerSchoolProfile()
            XCTAssertEqual(school.schoolConnectionError, made ? unsignedStubRefusal : refusal)
        }
    }

    /// Not being able to tell is a stop, and so is a name that differs only by letter case.
    func test_aLoginThatCannotBeToldIsNotSetUpOver() async throws {
        for login in [OnboardingFlow.NamedLogin.notRead,
                      .taken(spelled: "prot-lifecycle", product: .unknown),
                      .taken(spelled: "Prot-Lifecycle", product: .protect)] {
            let flow = makeFlow(binary: try stub(), login: login)
            fillProtect(flow)
            await flow.registerProtectProfile()
            let refusals = [
                OnboardingFlow.FlowError.loginNotChecked(name: "prot-lifecycle"),
                .loginTaken(name: "Prot-Lifecycle", by: .protect, product: .protect),
            ].map(\.localizedDescription)
            XCTAssertTrue(
                refusals.contains(flow.protectConnectionError ?? ""),
                "\(login): \(flow.protectConnectionError ?? "nil")")
            XCTAssertEqual(flow.protectClientSecret, Data("protect-secret".utf8))
        }
        XCTAssertEqual(calls(), 0)
    }

    func test_theLoginIsFoundByNameThenByLetterCase() throws {
        func listed(_ name: String, _ product: JamfCLIProduct) -> JamfCLIProfile {
            var profile = JamfCLIProfile(name: name, url: "", schedules: 0, status: .ok)
            profile.product = product
            return profile
        }
        let logins = [listed("ACME", .pro), listed("acme", .protect)]
        func look(_ name: String, _ list: [JamfCLIProfile]?, file: URL? = nil)
            -> OnboardingFlow.NamedLogin {
            .look(for: name, listed: list, configFile: file)
        }
        XCTAssertEqual(look("acme", logins), .taken(spelled: "acme", product: .protect))
        XCTAssertEqual(look("Acme", logins), .taken(spelled: "ACME", product: .pro))
        XCTAssertEqual(look("other", logins), .free)
        let file = scratch.appendingPathComponent("config.yaml")
        XCTAssertEqual(look("acme", nil, file: file), .free, "a first setup")
        try Data("x".utf8).write(to: file)
        XCTAssertEqual(look("acme", nil, file: file), .notRead)
    }

    func test_aMissingBinaryKeepsTheTypedSecret() async {
        let flow = makeFlow(binary: nil)
        fillProtect(flow)
        await flow.registerProtectProfile()
        XCTAssertEqual(flow.protectClientSecret, Data("protect-secret".utf8))
    }

    func test_schoolPlatformOnWithBlankTenantStopsBeforeTheBinary() async throws {
        let flow = makeFlow(binary: try stub())
        fillSchool(flow)
        flow.schoolPlatformEnabled = true
        flow.schoolPlatformTenantID = ""
        await flow.registerSchoolProfile()
        XCTAssertEqual(flow.schoolConnectionError, OnboardingFlow.scopeIDProblemText)
        XCTAssertEqual(calls(), 0)
        XCTAssertEqual(flow.schoolAPIKey, Data("school-key".utf8))
    }
}
