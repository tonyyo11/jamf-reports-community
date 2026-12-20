import XCTest
@testable import JamfReports

/// The Add sheet's Platform API Connect new, with jamf-cli and the config.yaml write injected.
@MainActor
final class PlatformSlotConnectModelTests: XCTestCase {
    private final class Spy: @unchecked Sendable {
        var registered: [String] = []
        var written: [(String, String)] = []
        var existing: [String] = []
        var check: ConnectionCheck.Verdict = .accepted(jamfProVersion: "11.9")
        var host: PlatformHostCheck.Verdict = .same
        var registerError: Error?
        var writeError: Error?
        var gate: (@Sendable () async -> Void)?
    }

    private struct Boom: LocalizedError { var errorDescription: String? { "boom" } }

    private func model(_ spy: Spy) -> PlatformSlotConnectModel {
        let deps = PlatformSlotConnectModel.Dependencies(
            jamfCLI: { URL(fileURLWithPath: "/bin/echo") },
            register: { _, profile, _, _, _, _, _ in
                spy.registered.append(profile)
                await spy.gate?()
                if let error = spy.registerError { throw error }
            },
            check: { _, _ in spy.check },
            hostVerdict: { _, _, _ in spy.host },
            writeSlot: { workspace, platform in
                if let error = spy.writeError { throw error }
                spy.written.append((workspace, platform))
            },
            existingProfiles: { spy.existing })
        let model = PlatformSlotConnectModel(workspace: "Example", dependencies: deps)
        model.scopeID = "env-123"
        model.clientID = "client-abc"
        model.setSecret(Data("s3cret-value".utf8))
        return model
    }

    func testAcceptedAddsTheSlot() async {
        let spy = Spy()
        let model = model(spy)
        await model.connect()
        XCTAssertEqual(spy.written.count, 1)
        XCTAssertEqual(spy.written.first?.1, "Example-API")
        guard case .added = model.outcome else {
            return XCTFail("\(String(describing: model.outcome))")
        }
    }

    func testRejectedIDRefusesAndNamesRemoveProfile() async {
        let spy = Spy()
        spy.check = .rejectedID(.unknownEnvironment)
        let model = model(spy)
        await model.connect()
        XCTAssertTrue(spy.written.isEmpty)
        guard case .refused(let text) = model.outcome else { return XCTFail("no refusal") }
        XCTAssertTrue(text.contains("jamf-cli config remove-profile -- Example-API"))
    }

    func testDifferentHostRefuses() async {
        let spy = Spy()
        spy.host = .different(jamfPro: "a.example.com", platform: "b.example.com")
        let model = model(spy)
        await model.connect()
        XCTAssertTrue(spy.written.isEmpty)
        guard case .refused(let text) = model.outcome else { return XCTFail("no refusal") }
        XCTAssertTrue(text.contains("remove-profile"))
    }

    func testUndecidedContinuesAndAdds() async {
        let spy = Spy()
        spy.check = .undecided(exitCode: 1)
        let model = model(spy)
        await model.connect()
        XCTAssertEqual(spy.written.count, 1)
    }

    func testRegisterFailureWritesNothing() async {
        let spy = Spy()
        spy.registerError = Boom()
        let model = model(spy)
        await model.connect()
        XCTAssertTrue(spy.written.isEmpty)
        guard case .failed(let text) = model.outcome else { return XCTFail("not failed") }
        XCTAssertTrue(text.hasPrefix("boom"))
        XCTAssertEqual(model.secretByteCount, 0)
    }

    // A spy can't observe the zeroing itself; this proves the bytes left the model.
    func testSecretIsMovedOutOfTheModelOnConnect() async {
        let model = model(Spy())
        XCTAssertGreaterThan(model.secretByteCount, 0)
        await model.connect()
        XCTAssertEqual(model.secretByteCount, 0)
    }

    func testExistingProfileNameCannotConnect() {
        let spy = Spy()
        spy.existing = ["example-api"]
        XCTAssertFalse(model(spy).canConnect)
    }

    func testBadScopeIDCannotConnect() {
        let model = model(Spy())
        model.scopeID = "--evil"
        XCTAssertFalse(model.canConnect)
    }

    func testNoJamfProRefusesAndWritesNothing() async {
        let spy = Spy()
        spy.check = .noJamfPro
        let model = model(spy)
        await model.connect()
        XCTAssertTrue(spy.written.isEmpty)
        guard case .refused(let text) = model.outcome else { return XCTFail("no refusal") }
        XCTAssertTrue(text.contains("remove-profile"))
    }

    func testMissingPermissionAddsItsNote() async {
        let spy = Spy()
        spy.check = .missingPermission(names: ["jss-url:read"])
        let model = model(spy)
        await model.connect()
        XCTAssertEqual(spy.written.count, 1)
        guard case .added(let text) = model.outcome else { return XCTFail("not added") }
        XCTAssertTrue(text.contains("jss-url:read"))
    }

    func testWriteFailureKeepsTheRemoveProfileLine() async {
        let spy = Spy()
        spy.writeError = Boom()
        let model = model(spy)
        await model.connect()
        guard case .failed(let text) = model.outcome else { return XCTFail("not failed") }
        XCTAssertTrue(text.contains("jamf-cli config remove-profile -- Example-API"))
    }

    func testRegisterFailureNamesRemoveProfile() async {
        let spy = Spy()
        spy.registerError = Boom()
        let model = model(spy)
        await model.connect()
        guard case .failed(let text) = model.outcome else { return XCTFail("not failed") }
        XCTAssertTrue(text.contains("remove-profile -- Example-API"))
    }

    func testSecondConnectWhileRunningRegistersOnce() async {
        let spy = Spy()
        // A second connect that got past the running check would park here too; the wait is
        // bounded, so it ends the test with two registrations instead of hanging it.
        let release = TestFlag()
        let gateTimedOut = TestFlag()
        spy.gate = {
            do { try await release.wait(limit: .seconds(15)) } catch { gateTimedOut.set() }
        }
        let model = model(spy)
        let first = Task { await model.connect() }
        let end = ContinuousClock.now + .seconds(30)
        while !model.isRunning, ContinuousClock.now < end { await Task.yield() }
        guard model.isRunning else {
            release.set()
            await first.value
            return XCTFail("the first connect did not start within 30 s")
        }
        await model.connect()
        release.set()
        await first.value
        XCTAssertFalse(gateTimedOut.isSet, "a connect waited at the gate for 15 s")
        XCTAssertEqual(spy.registered.count, 1)
    }
}

/// The check Connect new and the listing's Add share.
@MainActor
final class PlatformSlotGateTests: XCTestCase {
    private func run(
        _ check: ConnectionCheck.Verdict, host: PlatformHostCheck.Verdict = .unknown
    ) async -> PlatformSlotGate.Result {
        await PlatformSlotGate.evaluate(
            profile: "Example-API", tenantLevel: false, check: { check }, hostVerdict: { host })
    }

    func testRejectedIDAndNoJamfProRefuse() async {
        for verdict in [ConnectionCheck.Verdict.rejectedID(.unknownEnvironment), .noJamfPro] {
            let result = await run(verdict)
            guard case .refused = result else { return XCTFail("\(verdict)") }
        }
    }

    func testUndecidedGoesAheadWithANote() async {
        let result = await run(.undecided(exitCode: nil))
        guard case .proceed(let note) = result else { return XCTFail("refused") }
        XCTAssertFalse(note.isEmpty)
    }

    func testDifferentHostRefusesAfterAnAcceptedCheck() async {
        let result = await run(
            .accepted(jamfProVersion: nil), host: .different(jamfPro: "a.example", platform: "b.example"))
        guard case .refused(let text) = result else { return XCTFail("proceeded") }
        XCTAssertTrue(text.contains("b.example"))
    }
}
