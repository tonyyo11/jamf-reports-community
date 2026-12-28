import XCTest
@testable import JamfReports

/// The upgrade from the old app name, against a temp folder standing in for /Applications.
final class RenameUpgradeTests: XCTestCase {
    private var apps: URL!
    private var old: URL!
    private var new: URL!
    private var defaults: UserDefaults!
    private var lock: TickLock!

    override func setUpWithError() throws {
        apps = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("rename-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: apps, withIntermediateDirectories: true)
        old = apps.appendingPathComponent("JamfReports.app", isDirectory: true)
        new = apps.appendingPathComponent("Junco.app", isDirectory: true)
        try makeApp(new)
        defaults = try XCTUnwrap(InMemoryDefaults(suiteName: "rename-\(UUID().uuidString)"))
        lock = TickLock(url: apps.appendingPathComponent("tick.lock"))
        try FileManager.default.createDirectory(at: homes, withIntermediateDirectories: true)
    }

    /// Stands in for `/usr/local/bin/jamf-reports`, which no test touches.
    private var commandLink: URL { apps.appendingPathComponent("jamf-reports") }

    /// Stands in for `~/Library/LaunchAgents`.
    private var agents: URL { apps.appendingPathComponent("LaunchAgents", isDirectory: true) }

    /// Stands in for `/Users`, which each test fills.
    private var homes: URL { apps.appendingPathComponent("Users", isDirectory: true) }

    private func makeHome(_ name: String, usedTheApp: Bool) throws {
        let folder = usedTheApp ? "\(name)/Jamf-Reports" : name
        try FileManager.default.createDirectory(
            at: homes.appendingPathComponent(folder), withIntermediateDirectories: true)
    }

    /// The temp folder is reached through the `/var` link, which no copy to be moved may be.
    private func useRealFolders() throws {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let path = try XCTUnwrap(realpath(apps.path, &buffer).map { String(cString: $0) })
        apps = URL(fileURLWithPath: path, isDirectory: true)
        old = apps.appendingPathComponent("JamfReports.app", isDirectory: true)
        new = apps.appendingPathComponent("Junco.app", isDirectory: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: apps)
    }

    private func makeApp(_ app: URL, identifier: String = "com.tonyyo.jamfreports") throws {
        let macOS = app.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try (["CFBundleIdentifier": identifier] as NSDictionary)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
    }

    private func leaveLink() throws {
        try FileManager.default.createSymbolicLink(
            atPath: old.path, withDestinationPath: new.lastPathComponent)
    }

    private var linkExists: Bool {
        (try? FileManager.default.destinationOfSymbolicLink(atPath: old.path)) != nil
    }

    private func move(
        _ registrar: StubTickerRegistrar, from executable: URL? = nil,
        wanted: () -> Bool? = { true }
    ) {
        let running = new.resolvingSymlinksInPath()
        RenameUpgrade.moveTickerRecord(
            running: running,
            launchedFrom: (executable ?? running.appendingPathComponent("Contents/MacOS/x")).path,
            oldApp: old, homes: homes, agents: agents, commandLink: commandLink,
            registrar: registrar, defaults: defaults,
            lock: lock, wanted: wanted)
    }

    private var storedPath: String? { defaults.string(forKey: RenameUpgrade.recordPathKey) }

    /// Registering an item nothing wants would start a background item out of nowhere.
    func testAnItemNothingWantsIsNotRegisteredAgainAndTheLinkStays() throws {
        try leaveLink()
        let registrar = StubTickerRegistrar(status: .enabled)
        move(registrar, wanted: { false })
        XCTAssertEqual(registrar.unregisterCalls + registrar.registerCalls, 0)
        XCTAssertTrue(linkExists)
        XCTAssertNil(storedPath)

        move(registrar, wanted: { nil })
        XCTAssertEqual(registrar.registerCalls, 1, "unknown reads as wanted")
    }

    /// The claim and the read of what is wanted take time, and only an item that still reads
    /// as it did may be unregistered.
    func testAStatusThatChangedBeforeTheRegistrationStopsIt() throws {
        try leaveLink()
        let registrar = StubTickerRegistrar(status: .enabled)
        move(registrar, wanted: { registrar.status = .requiresApproval; return true })
        XCTAssertEqual(registrar.unregisterCalls + registrar.registerCalls, 0)
        XCTAssertTrue(linkExists)
    }

    func testAnEnabledItemIsRegisteredAgainAndTheLinkRemoved() throws {
        try leaveLink()
        let registrar = StubTickerRegistrar(status: .enabled)
        move(registrar)
        XCTAssertEqual(registrar.unregisterCalls, 1)
        XCTAssertEqual(registrar.registerCalls, 1)
        XCTAssertFalse(linkExists)
        XCTAssertEqual(storedPath, new.resolvingSymlinksInPath().path)

        move(registrar)
        XCTAssertEqual(registrar.registerCalls, 1, "once per account")
        XCTAssertEqual(storedPath, new.resolvingSymlinksInPath().path, "still on record")
    }

    /// Moving the record unregisters and registers: the time silence is counted from stays,
    /// and an item that has none gets one.
    func testMovingTheRecordKeepsTheRegistrationTime() throws {
        try leaveLink()
        let earlier = Date(timeIntervalSinceNow: -3_600)
        defaults.set(earlier, forKey: TickerWakeCheck.registeredKey)
        let registrar = StubTickerRegistrar(status: .enabled)
        move(registrar)
        XCTAssertEqual([registrar.unregisterCalls, registrar.registerCalls], [1, 1])
        XCTAssertEqual(TickerWakeCheck.registeredAt(defaults), earlier)

        defaults.removeObject(forKey: TickerWakeCheck.registeredKey)
        defaults.removeObject(forKey: RenameUpgrade.recordPathKey)
        try leaveLink()
        move(registrar)
        XCTAssertNotNil(TickerWakeCheck.registeredAt(defaults))
    }

    /// Another account's runs start by the old name until it opens the app, and it cannot be
    /// asked: the link stays.
    func testTheLinkStaysWhileAnotherAccountHasUsedTheApp() throws {
        try leaveLink()
        try makeHome("other", usedTheApp: true)
        let registrar = StubTickerRegistrar(status: .enabled)
        move(registrar)
        XCTAssertEqual(registrar.registerCalls, 1, "this account's record still moves")
        XCTAssertTrue(linkExists)
        move(registrar)
        XCTAssertEqual(registrar.registerCalls, 1, "once per account")
    }

    func testOnlyAnotherAccountThatMayUseTheAppKeepsTheLink() throws {
        let manager = FileManager.default
        func answer(managed: Bool = false) -> Bool {
            RenameUpgrade.otherAccountsMayUseTheApp(
                homes: homes, ownHome: homes.appendingPathComponent("me"), rootIsManaged: managed)
        }
        func link(_ name: String, to target: String) throws {
            try manager.createSymbolicLink(
                atPath: homes.appendingPathComponent(name).path, withDestinationPath: target)
        }
        for name in ["me", "Shared", "Guest"] { try makeHome(name, usedTheApp: true) }
        try link("alias", to: "me")
        try Data().write(to: homes.appendingPathComponent("notes"))
        XCTAssertFalse(answer(), "this account by either name, the shared folders and a file")
        XCTAssertFalse(answer(managed: true), "no other account")
        // A home with a dot name is an account too: a hidden administrator.
        try makeHome(".admin", usedTheApp: true)
        XCTAssertTrue(answer())
        try manager.removeItem(at: homes.appendingPathComponent(".admin"))

        try makeHome("unused", usedTheApp: false)
        XCTAssertFalse(answer(), "an account that never used the app")
        XCTAssertTrue(answer(managed: true), "a profile puts every account's folder elsewhere")

        // A home kept somewhere else, and one that is not there to look into.
        try makeHome("me/elsewhere", usedTheApp: true)
        try link("moved", to: "me/elsewhere")
        XCTAssertTrue(answer())
        try manager.removeItem(at: homes.appendingPathComponent("moved"))
        try link("away", to: "/nowhere/home")
        XCTAssertTrue(answer(), "a home that is not mounted")
        try manager.removeItem(at: homes.appendingPathComponent("away"))
        XCTAssertFalse(answer())

        try makeHome("closed", usedTheApp: false)
        let closed = homes.appendingPathComponent("closed").path
        try manager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: closed)
        defer { try? manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: closed) }
        XCTAssertTrue(answer(), "a home that cannot be looked into")
        XCTAssertTrue(
            RenameUpgrade.otherAccountsMayUseTheApp(
                homes: apps.appendingPathComponent("none"), ownHome: homes, rootIsManaged: false),
            "no list of homes")
    }

    func testASwitchedOffItemIsLeftWithItsLink() throws {
        try leaveLink()
        let registrar = StubTickerRegistrar(status: .requiresApproval)
        move(registrar)
        XCTAssertEqual(registrar.unregisterCalls, 0)
        XCTAssertEqual(registrar.registerCalls, 0)
        XCTAssertTrue(linkExists)
        XCTAssertNil(storedPath)
    }

    func testWithNoRegisteredItemOnlyTheLinkGoes() throws {
        try leaveLink()
        let registrar = StubTickerRegistrar(status: .notRegistered)
        move(registrar)
        XCTAssertEqual(registrar.registerCalls, 0)
        XCTAssertFalse(linkExists)
    }

    func testAFailedRegistrationKeepsTheLinkForTheNextLaunch() throws {
        try leaveLink()
        let registrar = StubTickerRegistrar(status: .enabled)
        registrar.registerError = CocoaError(.fileWriteNoPermission)
        move(registrar)
        XCTAssertTrue(linkExists)
        XCTAssertNil(storedPath)
    }

    func testAFailedRegistrationIsTriedAgainAtTheNextLaunch() throws {
        try leaveLink()
        let registrar = StubTickerRegistrar(status: .enabled)
        registrar.registerError = CocoaError(.fileWriteNoPermission)
        move(registrar)

        // The item now reads as not registered, which must not count as moved.
        move(registrar)
        XCTAssertEqual(registrar.registerCalls, 2)
        XCTAssertTrue(linkExists)
        XCTAssertNil(storedPath)

        registrar.registerError = nil
        move(registrar)
        XCTAssertEqual(registrar.registerCalls, 3)
        XCTAssertEqual(registrar.unregisterCalls, 1, "nothing is left to unregister")
        XCTAssertFalse(linkExists)
        XCTAssertEqual(storedPath, new.resolvingSymlinksInPath().path)

        move(registrar)
        XCTAssertEqual(registrar.registerCalls, 3)

        // Switched off since: a package run again must not turn it back on.
        registrar.status = .notRegistered
        try leaveLink()
        move(registrar)
        XCTAssertEqual(registrar.registerCalls, 3)
    }

    /// Unregistering kills a tick that is running.
    func testARunUnderWayKeepsTheBackgroundItem() throws {
        try leaveLink()
        let registrar = StubTickerRegistrar(status: .enabled)
        guard case .acquired(let run) = lock.claim() else { return XCTFail("the lock") }
        move(registrar)
        XCTAssertEqual(registrar.unregisterCalls, 0)
        XCTAssertTrue(linkExists)
        XCTAssertNil(storedPath)

        run.release()
        move(registrar)
        XCTAssertEqual(registrar.registerCalls, 1)
        XCTAssertFalse(linkExists)
    }

    /// An administrator reads this key before removing a kept link (wiki page 15), so it may
    /// not outlive the move it recorded: here a later install made the link anew.
    func testAMoveThatWaitsForgetsAnEarlierOne() throws {
        XCTAssertEqual(RenameUpgrade.recordPathKey, "tickerRecordPath")
        try leaveLink()
        defaults.set(new.resolvingSymlinksInPath().path, forKey: RenameUpgrade.recordPathKey)
        defaults.set(1.0, forKey: RenameUpgrade.recordLinkKey)
        guard case .acquired(let run) = lock.claim() else { return XCTFail("the lock") }

        move(StubTickerRegistrar(status: .enabled))

        XCTAssertTrue(linkExists)
        XCTAssertNil(storedPath)
        XCTAssertTrue(
            RenameUpgrade.mayStartScheduledRuns(
                URL(fileURLWithPath: "/tmp/elsewhere/JamfReports.app"),
                running: new.resolvingSymlinksInPath(), status: .enabled, defaults: defaults),
            "a record not made yet is not this app's")

        // With the record gone, a link removed by hand does not read as moved.
        run.release()
        try FileManager.default.removeItem(at: old)
        let later = StubTickerRegistrar(status: .enabled)
        move(later)
        XCTAssertEqual(later.registerCalls, 1)
        XCTAssertEqual(storedPath, new.resolvingSymlinksInPath().path)
    }

    /// Every way a launch can go, with a move due and an earlier answer on file. An
    /// administrator reads that answer before removing the old-name link (wiki page 15), so it
    /// is there afterwards only where this launch registered the item. The tick moves nothing
    /// (`testOnlyALaunchAPersonMadeMovesTheRecord`).
    func testNoWayOfStartingKeepsAnEarlierAnswer() throws {
        let running = new.resolvingSymlinksInPath()
        let own = running.appendingPathComponent("Contents/MacOS/x")
        let oldPath = old.appendingPathComponent("Contents/MacOS/JamfReports")
        let elsewhere = apps.appendingPathComponent("Downloads/Junco.app", isDirectory: true)
        try makeApp(elsewhere)
        struct Refused: Error {}
        func launch(
            _ name: String, copyAtOldName: Bool = false, running app: URL? = nil,
            from executable: URL? = nil, status: TickerStatus = .enabled, fails: Bool = false,
            held: Bool = false, keeps: Bool = false
        ) throws {
            try? FileManager.default.removeItem(at: old)
            if copyAtOldName { try makeApp(old) } else { try leaveLink() }
            let fresh = try XCTUnwrap(InMemoryDefaults(suiteName: "start-\(UUID().uuidString)"))
            fresh.set(running.path, forKey: RenameUpgrade.recordPathKey)
            fresh.set(1.0, forKey: RenameUpgrade.recordLinkKey)
            let registrar = StubTickerRegistrar(status: status)
            if fails { registrar.registerError = Refused() }
            var run: TickLock.Claim?
            if held { run = lock.claim() }
            defer { if case .acquired(let hold)? = run { hold.release() } }

            RenameUpgrade.moveTickerRecord(
                running: app ?? running, launchedFrom: (executable ?? own).path, oldApp: old,
                homes: homes, agents: agents, commandLink: commandLink,
            registrar: registrar, defaults: fresh, lock: lock, wanted: { true })

            XCTAssertEqual(
                fresh.string(forKey: RenameUpgrade.recordPathKey), keeps ? running.path : nil,
                name)
            XCTAssertEqual(registrar.registerCalls > 0, keeps || fails, name)
        }
        try launch("by its own name", keeps: true)
        try launch("by the old-name link", from: oldPath)
        try launch("while a run holds the lock", held: true)
        try launch("with a registration that fails", fails: true)
        try launch("with the item switched off", status: .requiresApproval)
        try launch("with the item unreadable", status: .unavailable)
        try launch("from another folder", running: elsewhere, from: elsewhere)
        try launch("with a copy at the old name", copyAtOldName: true)
        try launch(
            "as a copy under the old name", copyAtOldName: true, running: old, from: oldPath)
    }

    func testAnItemThatCannotBeReadIsNotCountedAsMoved() throws {
        try leaveLink()
        let registrar = StubTickerRegistrar(status: .unavailable)
        move(registrar)
        XCTAssertTrue(linkExists)
        XCTAssertNil(storedPath)
    }

    /// The link is gone once one account removes it; another account's record still holds the
    /// old path until it is registered again.
    func testASecondAccountIsMovedAfterTheLinkIsGone() {
        let registrar = StubTickerRegistrar(status: .enabled)
        move(registrar)
        XCTAssertEqual(registrar.unregisterCalls, 1)
        XCTAssertEqual(registrar.registerCalls, 1)
    }

    /// The old app put back and renamed again leaves a new link: the old app registered the
    /// item from the old path in between.
    func testAPackageRunAgainMovesTheRecordAgain() throws {
        try leaveLink()
        let registrar = StubTickerRegistrar(status: .enabled)
        move(registrar)
        try leaveLink()
        move(registrar)
        XCTAssertEqual(registrar.registerCalls, 2)
        XCTAssertFalse(linkExists)
    }

    /// A standard account cannot remove the link, and must not register at every launch.
    func testALinkThatStaysIsNotRegisteredAgainAtEveryLaunch() throws {
        try leaveLink()
        let folder = apps.path
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        addTeardownBlock {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o755], ofItemAtPath: folder)
        }
        let registrar = StubTickerRegistrar(status: .enabled)
        move(registrar)
        move(registrar)
        XCTAssertEqual(registrar.registerCalls, 1)
        XCTAssertTrue(linkExists)

        // An old window since then: the link stays and the item is made again, once.
        defaults.set("2.12.0", forKey: WorkspaceMigration.sentinelKey)
        move(registrar)
        move(registrar)
        XCTAssertEqual(registrar.unregisterCalls, 2)
        XCTAssertEqual(registrar.registerCalls, 2)
        XCTAssertNil(defaults.string(forKey: WorkspaceMigration.sentinelKey))
        XCTAssertTrue(linkExists)
    }

    func testACopyBackAtTheOldNameMakesTheMoveDueAgain() throws {
        let registrar = StubTickerRegistrar(status: .enabled)
        move(registrar)
        try makeApp(old)
        move(registrar)
        XCTAssertEqual(registrar.registerCalls, 1)
        try FileManager.default.removeItem(at: old)
        move(registrar)
        XCTAssertEqual(registrar.registerCalls, 2)
    }

    // MARK: - An old window since the record was made

    private var version: String? { defaults.string(forKey: WorkspaceMigration.sentinelKey) }

    /// The record as a launch of this app left it, then a 2.x window: it writes its version.
    private func openAnOldWindowAfterTheMove() {
        defaults.set(new.resolvingSymlinksInPath().path, forKey: RenameUpgrade.recordPathKey)
        defaults.set("2.12.0", forKey: WorkspaceMigration.sentinelKey)
    }

    /// That window may have taken the background item and been removed since, which
    /// `register()` alone does not bring back until a restart. A working item is made again
    /// too: the two cannot be told apart.
    func testAnItemAnOldWindowMayHaveHadIsMadeAgainOnce() {
        openAnOldWindowAfterTheMove()
        let registrar = StubTickerRegistrar(status: .enabled)

        move(registrar)
        move(registrar)

        XCTAssertEqual(registrar.unregisterCalls, 1)
        XCTAssertEqual(registrar.registerCalls, 1)
        XCTAssertEqual(storedPath, new.resolvingSymlinksInPath().path)
        XCTAssertNil(version)
    }

    func testWithNoOldWindowTheRecordAndTheVersionStay() {
        for written in [nil, "3.0.0"] {
            defaults.set(new.resolvingSymlinksInPath().path, forKey: RenameUpgrade.recordPathKey)
            defaults.set(written, forKey: WorkspaceMigration.sentinelKey)
            let registrar = StubTickerRegistrar(status: .enabled)

            move(registrar)

            XCTAssertEqual(registrar.unregisterCalls + registrar.registerCalls, 0)
            XCTAssertEqual(storedPath, new.resolvingSymlinksInPath().path)
            XCTAssertEqual(version, written)
        }
    }

    /// A workspace sweep in another process ends as the record is read: it forgets the record,
    /// then writes its own version over the old window's.
    private final class SweepEndingAtTheRead: InMemoryDefaults {
        override func object(forKey key: String) -> Any? {
            let value = super.object(forKey: key)
            if key == RenameUpgrade.recordPathKey, value != nil {
                removeObject(forKey: key)
                set("3.0.0", forKey: WorkspaceMigration.sentinelKey)
            }
            return value
        }
    }

    func testASweepThatEndsBetweenTheTwoReadsDoesNotLoseTheReload() throws {
        defaults = try XCTUnwrap(SweepEndingAtTheRead(suiteName: "rename-\(UUID().uuidString)"))
        openAnOldWindowAfterTheMove()
        let registrar = StubTickerRegistrar(status: .enabled)

        move(registrar)

        XCTAssertEqual(registrar.registerCalls, 1)
    }

    func testACopyStillAtTheOldNamePutsOffTheReload() throws {
        openAnOldWindowAfterTheMove()
        try makeApp(old)
        let registrar = StubTickerRegistrar(status: .enabled)

        move(registrar)

        XCTAssertEqual(registrar.unregisterCalls + registrar.registerCalls, 0)
        XCTAssertNil(storedPath)
        XCTAssertEqual(version, "2.12.0")

        try FileManager.default.removeItem(at: old)
        move(registrar)

        XCTAssertEqual(registrar.registerCalls, 1)
        XCTAssertNil(version)
    }

    func testARunUnderWayPutsOffTheReload() throws {
        openAnOldWindowAfterTheMove()
        let registrar = StubTickerRegistrar(status: .enabled)
        guard case .acquired(let run) = lock.claim() else { return XCTFail("the lock") }

        move(registrar)
        XCTAssertEqual(registrar.unregisterCalls + registrar.registerCalls, 0)
        XCTAssertNil(storedPath)

        run.release()
        move(registrar)
        XCTAssertEqual(registrar.unregisterCalls, 1)
        XCTAssertEqual(storedPath, new.resolvingSymlinksInPath().path)
    }

    func testASwitchedOffItemIsReloadedOnlyOnceItIsOnAgain() {
        openAnOldWindowAfterTheMove()
        let registrar = StubTickerRegistrar(status: .requiresApproval)

        move(registrar)
        XCTAssertEqual(registrar.unregisterCalls + registrar.registerCalls, 0)
        XCTAssertNil(storedPath)

        // This app's window has written its own version since.
        defaults.set("3.0.0", forKey: WorkspaceMigration.sentinelKey)
        registrar.status = .enabled
        move(registrar)
        XCTAssertEqual(registrar.unregisterCalls, 1)
        XCTAssertEqual(registrar.registerCalls, 1)
    }

    func testAReloadThatCannotRegisterIsTriedAgain() {
        openAnOldWindowAfterTheMove()
        let registrar = StubTickerRegistrar(status: .enabled)
        registrar.registerError = CocoaError(.fileWriteNoPermission)

        move(registrar)
        XCTAssertTrue(defaults.bool(forKey: RenameUpgrade.pendingKey))
        XCTAssertNil(storedPath)

        registrar.registerError = nil
        defaults.set("3.0.0", forKey: WorkspaceMigration.sentinelKey)
        move(registrar)
        XCTAssertEqual(registrar.unregisterCalls, 1, "nothing is left to unregister")
        XCTAssertEqual(registrar.registerCalls, 2)
        XCTAssertEqual(storedPath, new.resolvingSymlinksInPath().path)
    }

    func testTheReloadAfterATrashIsNotRepeatedAtTheNextLaunch() {
        openAnOldWindowAfterTheMove()
        let registrar = StubTickerRegistrar(status: .enabled)

        XCTAssertTrue(RenameUpgrade.registerAfterRemoval(
            running: new.resolvingSymlinksInPath(), registrar: registrar, defaults: defaults))
        XCTAssertNil(version)

        move(registrar)
        XCTAssertEqual(registrar.registerCalls, 1)
    }

    func testACopyAtTheOldNameCanStillStartTheRunsUntilTheRecordIsThisApps() {
        let other = URL(fileURLWithPath: "/Applications/JamfReports.app")
        let running = URL(fileURLWithPath: "/Applications/Junco.app")
        func says(_ copy: URL, _ status: TickerStatus = .enabled) -> Bool {
            RenameUpgrade.mayStartScheduledRuns(
                copy, running: running, status: status, defaults: defaults)
        }
        XCTAssertTrue(says(other))
        XCTAssertFalse(says(other, .notRegistered), "nothing starts a run")
        XCTAssertFalse(says(other, .requiresApproval), "nothing starts a run")
        XCTAssertFalse(says(URL(fileURLWithPath: "/Applications/JamfReports 2.app")))
        XCTAssertTrue(says(other, .unavailable), "a status not read yet is not known to be off")
        XCTAssertTrue(
            says(URL(fileURLWithPath: "/tmp/elsewhere/JamfReports.app")),
            "any copy at the old name")
        XCTAssertTrue(
            RenameUpgrade.mayStartScheduledRuns(
                other, running: nil, status: .enabled, defaults: defaults),
            "this app's own path is unknown")
        defaults.set("/Applications/Elsewhere.app", forKey: RenameUpgrade.recordPathKey)
        XCTAssertTrue(says(other), "the record was made for another path")
        defaults.set(running.path, forKey: RenameUpgrade.recordPathKey)
        XCTAssertFalse(says(other), "the record is this app's")
    }

    func testACopyStillAtTheOldNameKeepsTheRecord() throws {
        try makeApp(old)
        let registrar = StubTickerRegistrar(status: .enabled)
        move(registrar)
        XCTAssertEqual(registrar.unregisterCalls, 0)
        XCTAssertNil(storedPath)
    }

    func testALinkAtTheOldNameToSomethingElseIsLeft() throws {
        try FileManager.default.createSymbolicLink(
            atPath: old.path, withDestinationPath: "/usr/bin")
        let registrar = StubTickerRegistrar(status: .enabled)
        move(registrar)
        XCTAssertEqual(registrar.unregisterCalls, 0)
        XCTAssertTrue(linkExists)
    }

    /// The link is read again before it is removed: the item is made again in between.
    func testALinkChangedWhileTheItemWasMadeAgainIsLeft() throws {
        try leaveLink()
        let link: URL = old
        let registrar = SwappingRegistrar {
            try? FileManager.default.removeItem(at: link)
            try? FileManager.default.createSymbolicLink(
                atPath: link.path, withDestinationPath: "/usr/bin")
        }
        let running = new.resolvingSymlinksInPath()
        RenameUpgrade.moveTickerRecord(
            running: running,
            launchedFrom: running.appendingPathComponent("Contents/MacOS/x").path,
            oldApp: old, homes: homes, agents: agents, commandLink: commandLink,
            registrar: registrar, defaults: defaults,
            lock: lock, wanted: { true })
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: old.path), "/usr/bin")
    }

    /// A schedule file from before 2.8 that starts the app by its old name runs only while the
    /// link is there, and the app may not run its times.
    func testTheLinkStaysWhileAnOldScheduleFileStartsTheAppByIt() throws {
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        let file = agents.appendingPathComponent("com.github.tonyyo11.weekly.plist")
        let program = old.appendingPathComponent("Contents/MacOS/JamfReports").path
        let jobs: [NSDictionary] = [
            ["ProgramArguments": [program, "generate"]],
            ["Program": program],
            ["ProgramArguments": ["/bin/zsh", "-c", "'\(program)' collect"]],
            ["ProgramArguments": ["/usr/bin/open", "-a", old.path]],
            ["ProgramArguments": [program, 1]],
        ]
        for job in jobs {
            try? FileManager.default.removeItem(at: old)
            try leaveLink()
            try job.write(to: file)
            move(StubTickerRegistrar(status: .enabled))
            XCTAssertTrue(linkExists, "\(job)")
        }

        // One launchd does not load holds nothing.
        try FileManager.default.moveItem(at: file, to: file.appendingPathExtension("bak"))

        // A folder by a job's name starts nothing.
        try FileManager.default.createDirectory(
            at: agents.appendingPathComponent("folder.plist"), withIntermediateDirectories: false)

        // One that names the app as it is now needs no link.
        let now = new.appendingPathComponent("Contents/MacOS/JamfReports").path
        try (["ProgramArguments": [now]] as NSDictionary).write(to: file)
        // A job link that leads nowhere is not a job.
        let gone = agents.appendingPathComponent("gone.plist")
        try FileManager.default.createSymbolicLink(
            atPath: gone.path, withDestinationPath: "nowhere")
        move(StubTickerRegistrar(status: .enabled))
        XCTAssertFalse(linkExists)

        // A hidden job is loaded like any other.
        try FileManager.default.removeItem(at: gone)
        try? FileManager.default.removeItem(at: old)
        try leaveLink()
        try (["ProgramArguments": [program]] as NSDictionary)
            .write(to: agents.appendingPathComponent(".weekly.plist"))
        move(StubTickerRegistrar(status: .enabled))
        XCTAssertTrue(linkExists, "a hidden job")
    }

    /// What cannot be read may be what starts the app by its old name.
    func testTheLinkStaysWhileAScheduleFileCannotBeRead() throws {
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        let file = agents.appendingPathComponent("com.github.tonyyo11.weekly.plist")
        let now = new.appendingPathComponent("Contents/MacOS/JamfReports").path
        try (["ProgramArguments": [now]] as NSDictionary).write(to: file)
        for (item, mode) in [(file, 0o644), (agents, 0o755)] {
            try? FileManager.default.removeItem(at: old)
            try leaveLink()
            try FileManager.default.setAttributes(
                [.posixPermissions: 0], ofItemAtPath: item.path)
            move(StubTickerRegistrar(status: .enabled))
            XCTAssertTrue(linkExists, item.lastPathComponent)
            try FileManager.default.setAttributes(
                [.posixPermissions: mode], ofItemAtPath: item.path)
        }
        // Past the read limit it is not read either.
        try Data(count: BoundedFile.documentLimit + 1).write(to: file)
        try? FileManager.default.removeItem(at: old)
        try leaveLink()
        move(StubTickerRegistrar(status: .enabled))
        XCTAssertTrue(linkExists, "a job over the read limit")

        // The same file, readable again, names the app as it is now.
        try (["ProgramArguments": [now]] as NSDictionary).write(to: file)
        move(StubTickerRegistrar(status: .enabled))
        XCTAssertFalse(linkExists)

        // A folder link that leads nowhere may lead somewhere at the next login.
        try FileManager.default.removeItem(at: agents)
        try FileManager.default.createSymbolicLink(
            atPath: agents.path, withDestinationPath: "unmounted")
        try leaveLink()
        move(StubTickerRegistrar(status: .enabled))
        XCTAssertTrue(linkExists, "a folder link that leads nowhere")
    }

    /// The package re-points the command link; a link it could not, or one an administrator's
    /// script left, works only while the old name does.
    func testTheLinkStaysWhileTheCommandLinkReadsThroughIt() throws {
        try leaveLink()
        let executable = "Contents/MacOS/JamfReports"
        try FileManager.default.createSymbolicLink(
            atPath: commandLink.path,
            withDestinationPath: old.appendingPathComponent(executable).path)
        move(StubTickerRegistrar(status: .enabled))
        XCTAssertTrue(linkExists)

        try FileManager.default.removeItem(at: commandLink)
        try FileManager.default.createSymbolicLink(
            atPath: commandLink.path,
            withDestinationPath: new.appendingPathComponent(executable).path)
        move(StubTickerRegistrar(status: .enabled))
        XCTAssertFalse(linkExists)
    }

    func testAProcessStartedByTheOldPathDoesNothing() throws {
        try leaveLink()
        let registrar = StubTickerRegistrar(status: .enabled)
        move(registrar, from: old.appendingPathComponent("Contents/MacOS/JamfReports"))
        XCTAssertEqual(registrar.unregisterCalls, 0)
        XCTAssertTrue(linkExists)
    }

    func testACopyRunningFromAnotherFolderDoesNothing() throws {
        let elsewhere = apps.appendingPathComponent("Downloads/Junco.app", isDirectory: true)
        try makeApp(elsewhere)
        let registrar = StubTickerRegistrar(status: .enabled)
        RenameUpgrade.moveTickerRecord(
            running: elsewhere, launchedFrom: elsewhere.path, oldApp: old,
            registrar: registrar, defaults: defaults, lock: lock, wanted: { true })
        XCTAssertEqual(registrar.unregisterCalls, 0)
    }

    func testTheBundleOfAnExecutable() {
        XCTAssertEqual(
            RenameUpgrade.bundle(holding: new.appendingPathComponent("Contents/MacOS/x"))?
                .lastPathComponent, "Junco.app")
        XCTAssertNil(RenameUpgrade.bundle(holding: URL(fileURLWithPath: "/usr/bin/true")))
        XCTAssertNil(RenameUpgrade.bundle(holding: nil))
    }

    // MARK: - A second copy

    func testOnlyAnotherCopySignedAsThisOneIsReported() throws {
        try makeApp(old)
        let other = apps.appendingPathComponent("Other.app", isDirectory: true)
        try makeApp(other, identifier: "com.example.other")
        let unsigned = apps.appendingPathComponent("Unsigned.app", isDirectory: true)
        try makeApp(unsigned)
        let gone = apps.appendingPathComponent("Gone.app", isDirectory: true)
        let alias = apps.appendingPathComponent("Alias.app")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: new)

        let trashed = apps.appendingPathComponent(".Trash/JamfReports.app", isDirectory: true)
        try makeApp(trashed)
        // The same folder on a case-insensitive disk, which is the usual one.
        let spelled = apps.appendingPathComponent("JUNCO.APP", isDirectory: true)

        let found = RenameUpgrade.otherCopies(
            running: new, teamID: "TEAMABCDEF",
            among: [old, new, alias, spelled, other, unsigned, trashed, gone, old],
            installFolders: [apps],
            verify: { url, team in
                team == "TEAMABCDEF" && url.lastPathComponent != "Unsigned.app"
            })
        XCTAssertEqual(found, [old])
    }

    /// Any account can put a copy in a shared folder, and that one is not this account's to hear
    /// about. Into an Applications folder only an administrator can, so one there is listed.
    func testAnotherAccountsCopyOutsideApplicationsIsNotListed() throws {
        let applications = apps.appendingPathComponent("Applications", isDirectory: true)
        let running = applications.appendingPathComponent("Junco.app", isDirectory: true)
        let installed = applications.appendingPathComponent("JamfReports.app", isDirectory: true)
        let shared = apps.appendingPathComponent("Shared/JamfReports.app", isDirectory: true)
        for app in [running, installed, shared] { try makeApp(app) }
        func found(_ account: uid_t) -> [URL] {
            RenameUpgrade.otherCopies(
                running: running, teamID: "T", among: [installed, shared],
                installFolders: [applications], account: account, verify: { _, _ in true })
        }
        // No account given: the one running.
        XCTAssertEqual(RenameUpgrade.otherCopies(
            running: running, teamID: "T", among: [installed, shared],
            installFolders: [applications], verify: { _, _ in true }),
            [installed, shared], "this account's own, anywhere")
        XCTAssertEqual(found(getuid() + 1), [installed], "another's, only in Applications")
    }

    /// The package's copy is every account's, so a copy run from elsewhere never offers it.
    func testTheCopyThePackageInstallsIsNeverOfferedForRemoval() throws {
        try makeApp(old)
        let own = apps.appendingPathComponent("User/Junco.app", isDirectory: true)
        try makeApp(own)
        XCTAssertEqual(RenameUpgrade.otherCopies(
            running: own, teamID: "T", among: [old, new], packaged: new,
            installFolders: [apps], verify: { _, _ in true }), [old])
    }

    /// One run from a disk image or Downloads would offer the installed app for removal.
    func testACopyThatIsNotInstalledReportsNothing() throws {
        try makeApp(old)
        let folder = apps.appendingPathComponent("Applications", isDirectory: true)
        XCTAssertEqual(RenameUpgrade.otherCopies(
            running: new, teamID: "T", among: [old], installFolders: [folder],
            verify: { _, _ in true }), [])
    }

    func testAMountedImageAndTheTrashAreNotCopies() {
        for path in ["/Volumes/Junco/Junco.app", "/Users/a/.Trash/JamfReports.app"] {
            XCTAssertTrue(RenameUpgrade.isPassing(URL(fileURLWithPath: path)), path)
        }
        XCTAssertFalse(RenameUpgrade.isPassing(RenameUpgrade.oldApp))
    }

    // MARK: - Removing it

    @MainActor
    func testRemovingTheOldCopyMovesTheBackgroundItem() async throws {
        try useRealFolders()
        try makeApp(old)
        let registrar = StubTickerRegistrar(status: .enabled)
        move(registrar)
        XCTAssertEqual(registrar.registerCalls, 0, "the old copy owns the record")
        let running = new.resolvingSymlinksInPath()
        let store: UserDefaults = defaults
        let removed = try await RenameUpgrade.remove(
            old, teamID: "T", lock: lock, verify: { _, _ in true },
            recycle: { try FileManager.default.removeItem(at: $0) },
            afterRemoval: {
                RenameUpgrade.registerAfterRemoval(
                    running: running, registrar: registrar, defaults: store)
            })
        XCTAssertEqual(removed, .removed)
        XCTAssertEqual(registrar.unregisterCalls, 1)
        XCTAssertEqual(registrar.registerCalls, 1)
        XCTAssertEqual(storedPath, running.path)
        move(registrar)
        XCTAssertEqual(registrar.registerCalls, 1, "once")
    }

    /// Trashed while a run holds the lock, the item could not be made again from this copy.
    @MainActor
    func testARunUnderWayKeepsTheOtherCopy() async throws {
        try makeApp(old)
        guard case .acquired(let run) = lock.claim() else { return XCTFail("the lock") }
        defer { run.release() }
        var calls = 0
        let result = try await RenameUpgrade.remove(
            old, teamID: "T", lock: lock, verify: { _, _ in true },
            recycle: { _ in calls += 1 }, afterRemoval: { calls += 1; return true })
        XCTAssertEqual(result, .busy)
        XCTAssertEqual(calls, 0)
    }

    /// A Login Items call that never answers must not keep every tick out.
    func testTheLockForARegistrationIsGivenBack() async throws {
        // Held on to: a claim let go frees the lock by itself, timer or no timer.
        let claim = RenameUpgrade.claimForRegistration(lock, limit: 0.05)
        try await Task.sleep(for: .milliseconds(500))
        guard case .acquired(let next) = lock.claim() else { return XCTFail("still held") }
        next.release()
        withExtendedLifetime(claim) {}
    }

    /// A move between folders writes the folder left and the bundle's own `..` entry.
    func testOnlyACopyThisAccountCanWriteCanBeTrashed() throws {
        let throughVar = old!
        try useRealFolders()
        try makeApp(old)
        let manager = FileManager.default
        XCTAssertTrue(RenameUpgrade.canTrash(old))
        XCTAssertTrue(
            RenameUpgrade.canTrash(old.deletingLastPathComponent().appendingPathComponent("gone")),
            "one already gone keeps its button")
        XCTAssertFalse(
            RenameUpgrade.canTrash(old, account: getuid() + 1),
            "a folder on the way belongs to another account")
        let linked = apps.appendingPathComponent("linked-apps")
        try manager.createSymbolicLink(at: linked, withDestinationURL: apps)
        XCTAssertFalse(
            RenameUpgrade.canTrash(linked.appendingPathComponent(old.lastPathComponent)),
            "a link on the way that is not root's")
        try manager.setAttributes([.posixPermissions: 0o757], ofItemAtPath: apps.path)
        XCTAssertFalse(RenameUpgrade.canTrash(old), "a folder on the way is open to everyone")
        try manager.setAttributes([.posixPermissions: 0o1777], ofItemAtPath: apps.path)
        XCTAssertTrue(RenameUpgrade.canTrash(old), "the sticky bit keeps each entry its owner's")
        try manager.setAttributes(
            [.posixPermissions: 0o775, .groupOwnerAccountID: 20], ofItemAtPath: apps.path)
        XCTAssertFalse(RenameUpgrade.canTrash(old), "every account is in the staff group")
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: apps.path)
        let reached = RenameUpgrade.isReachedThroughOurFolders
        // Each right that changes a folder, on its own.
        for right in ["add_file", "add_subdirectory", "delete_child"] {
            try chmod(["+a", "everyone allow \(right)"], apps)
            XCTAssertFalse(reached(old, getuid()), "an ACL lets others \(right)")
            try chmod(["-N"], apps)
        }
        try chmod(["+a", "everyone deny delete"], apps)
        try chmod(["+a", "group:staff allow add_subdirectory"], apps)
        XCTAssertFalse(reached(old, getuid()), "the entry behind a deny one allows")
        try chmod(["-N"], apps)
        try chmod(["+a", "everyone deny add_file"], apps)
        XCTAssertTrue(reached(old, getuid()), "a deny entry opens nothing")
        try chmod(["-N"], apps)
        XCTAssertFalse(reached(throughVar, getuid()), "root's own link is a link")
        XCTAssertFalse(
            reached(URL(fileURLWithPath: "\(apps.path)/../\(apps.lastPathComponent)/a.app"),
                    getuid()),
            "`..` names another path than the one walked")
        XCTAssertTrue(
            reached(URL(fileURLWithPath: "/Applications/a.app"), getuid()),
            "root's and the admin group's")
        for locked in [old.path, apps.path] {
            try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked)
            XCTAssertFalse(RenameUpgrade.canTrash(old), locked)
            try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked)
        }
    }

    private func chmod(_ arguments: [String], _ url: URL) throws {
        let run = try Process.run(
            URL(fileURLWithPath: "/bin/chmod"), arguments: arguments + [url.path])
        run.waitUntilExit()
        XCTAssertEqual(run.terminationStatus, 0, "chmod \(arguments)")
    }

    /// A copy that cannot be looked at is not one that is gone.
    @MainActor
    func testACopyThatCannotBeLookedAtIsNotCalledRemoved() async throws {
        try useRealFolders()
        let held = apps.appendingPathComponent("held", isDirectory: true)
        let copy = held.appendingPathComponent("Copy.app", isDirectory: true)
        try makeApp(copy)
        let manager = FileManager.default
        try manager.setAttributes([.posixPermissions: 0o000], ofItemAtPath: held.path)
        defer { try? manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: held.path) }
        XCTAssertFalse(RenameUpgrade.canTrash(copy))
        var recycled = 0
        let result = try await RenameUpgrade.remove(
            copy, teamID: "T", lock: lock, verify: { _, _ in true },
            recycle: { _ in recycled += 1 }, afterRemoval: { true })
        XCTAssertEqual(result, .changed)
        XCTAssertEqual(recycled, 0)
    }

    /// A check that never answers must not hold the tick lock: the copy stays, unverified.
    @MainActor
    func testASignatureCheckThatDoesNotAnswerLeavesTheCopyAndTheLock() async throws {
        try useRealFolders()
        try makeApp(old)
        var recycled = 0
        let answer = DispatchSemaphore(value: 0)
        defer { answer.signal() }
        let result = try await RenameUpgrade.remove(
            old, teamID: "T", lock: lock, checkLimit: 0.05,
            verify: { _, _ in
                _ = answer.wait(timeout: .now() + 5)
                return true
            },
            recycle: { _ in recycled += 1 }, afterRemoval: { true })
        XCTAssertEqual(result, .unverified)
        XCTAssertEqual(recycled, 0)
        guard case .acquired(let hold) = lock.claim() else { return XCTFail("the lock is held") }
        hold.release()
    }

    /// The signature check takes time and the Trash goes by path.
    @MainActor
    func testACopySwappedDuringTheSignatureCheckStays() async throws {
        try useRealFolders()
        try makeApp(old)
        var recycled = 0
        let aside = apps.appendingPathComponent("aside.app")
        let result = try await RenameUpgrade.remove(
            old, teamID: "T", lock: lock,
            verify: { copy, _ in
                try? FileManager.default.moveItem(at: copy, to: aside)
                try? FileManager.default.createDirectory(
                    at: copy, withIntermediateDirectories: false)
                return true
            },
            recycle: { _ in recycled += 1 }, afterRemoval: { true })
        XCTAssertEqual(result, .changed)
        XCTAssertEqual(recycled, 0)
    }

    @MainActor
    func testOnlyTheCheckedCopyIsRemovedAndOneAlreadyGoneStillCounts() async throws {
        try useRealFolders()
        try makeApp(old)
        var recycled = 0
        var after = 0
        let changed = try await RenameUpgrade.remove(
            old, teamID: "T", lock: lock, verify: { _, _ in false },
            recycle: { _ in recycled += 1 }, afterRemoval: { after += 1; return true })
        XCTAssertEqual(changed, .changed)
        XCTAssertEqual([recycled, after], [0, 0])
        let others = try await RenameUpgrade.remove(
            old, teamID: "T", lock: lock, account: getuid() + 1, verify: { _, _ in true },
            recycle: { _ in recycled += 1 }, afterRemoval: { after += 1; return true })
        XCTAssertEqual(others, .changed, "a folder on the way belongs to another account")
        XCTAssertEqual([recycled, after], [0, 0])

        do {
            _ = try await RenameUpgrade.remove(
                old, teamID: "T", lock: lock, verify: { _, _ in true },
                recycle: { _ in throw CocoaError(.fileWriteNoPermission) },
                afterRemoval: { after += 1; return true })
            XCTFail("the failure is thrown")
        } catch {}
        XCTAssertEqual(after, 0)

        try FileManager.default.removeItem(at: old)
        let gone = try await RenameUpgrade.remove(
            old, teamID: "T", lock: lock, recycle: { _ in recycled += 1 },
            afterRemoval: { after += 1; return true })
        XCTAssertEqual(gone, .removed)
        XCTAssertEqual([recycled, after], [0, 1])
    }

    /// Trashed or not, the item is made again while no tick can start: the lock is this
    /// removal's from before the Trash until after the registration.
    @MainActor
    func testTheLockIsHeldAcrossTheTrashAndTheRegistration() async throws {
        try useRealFolders()
        try makeApp(old)
        let lock = try XCTUnwrap(self.lock)
        func held(_ step: String) {
            guard case .heldElsewhere = lock.claim() else { return XCTFail("free at \(step)") }
        }
        let result = try await RenameUpgrade.remove(
            old, teamID: "T", lock: lock, verify: { _, _ in true },
            recycle: { _ in held("the Trash") },
            afterRemoval: { held("the registration"); return true })
        XCTAssertEqual(result, .removed)
        guard case .acquired(let next) = lock.claim() else { return XCTFail("still held") }
        next.release()
    }

    /// The timed release is for a Login Items call that never answers. A signature check or a
    /// Trash slower than that limit keeps the lock, so this test is as slow as the limit.
    @MainActor
    func testTheRemovalKeepsTheLockPastTheLoginItemsLimit() async throws {
        try useRealFolders()
        try makeApp(old)
        let lock = try XCTUnwrap(self.lock)
        let result = try await RenameUpgrade.remove(
            old, teamID: "T", lock: lock, verify: { _, _ in true },
            recycle: { _ in
                try await Task.sleep(for: .seconds(LoginItemsCall.limit + 1))
                guard case .heldElsewhere = lock.claim() else { return XCTFail("given back") }
            },
            afterRemoval: { true })
        XCTAssertEqual(result, .removed)
    }

    @MainActor
    func testARemovalWhoseItemCannotBeMadeAgainSaysSo() async throws {
        let gone = try await RenameUpgrade.remove(
            old, teamID: "T", lock: lock, afterRemoval: { false })
        XCTAssertEqual(gone, .removedNotRegistered)

        let registrar = StubTickerRegistrar(status: .enabled)
        registrar.registerError = NSError(domain: "SMAppService", code: 1)
        defaults.set("/Applications/Junco.app", forKey: RenameUpgrade.recordPathKey)
        XCTAssertFalse(RenameUpgrade.registerAfterRemoval(
            running: new, registrar: registrar, defaults: defaults))
        XCTAssertNil(storedPath, "the next launch tries again")
        XCTAssertTrue(defaults.bool(forKey: RenameUpgrade.pendingKey))

        registrar.registerError = nil
        XCTAssertTrue(RenameUpgrade.registerAfterRemoval(
            running: new, registrar: registrar, defaults: defaults))
        XCTAssertEqual(storedPath, new.path)

        // Forgotten before the call, which may never return.
        nonisolated(unsafe) let store = defaults!
        XCTAssertTrue(RenameUpgrade.registerAfterRemoval(
            running: new, registrar: SwappingRegistrar(whileRegistering: {
                XCTAssertNil(store.string(forKey: RenameUpgrade.recordPathKey))
            }), defaults: defaults))
    }

    /// Retry registers and nothing else: it is given no path, so no copy is touched.
    @MainActor
    func testMovingTheItemAfterTheTrashTouchesNoFile() async throws {
        var after = 0
        let lock = try XCTUnwrap(self.lock)
        guard case .acquired(let run) = lock.claim() else { return XCTFail("the lock") }
        let busy = await RenameUpgrade.moveAfterTrash(
            lock: lock, afterRemoval: { after += 1; return true })
        XCTAssertEqual(busy, .busy)
        XCTAssertEqual(after, 0)
        run.release()

        let moved = await RenameUpgrade.moveAfterTrash(lock: lock, afterRemoval: {
            guard case .heldElsewhere = lock.claim() else { XCTFail("free"); return false }
            after += 1
            return true
        })
        let notMoved = await RenameUpgrade.moveAfterTrash(lock: lock, afterRemoval: { false })
        XCTAssertEqual([moved, notMoved], [.removed, .removedNotRegistered])
        XCTAssertEqual(after, 1)
    }

    /// It would record the old name, so it says it could not and leaves the move for later.
    @MainActor
    func testAProcessStartedByTheOldNameCannotMoveTheItem() async {
        defaults.set(new.path, forKey: RenameUpgrade.recordPathKey)
        let made = await RenameUpgrade.registerFromRunningBundle(
            executable: RenameUpgrade.oldApp.appendingPathComponent("Contents/MacOS/JamfReports"),
            defaults: defaults)
        XCTAssertFalse(made)
        XCTAssertNil(storedPath)
    }

    func testAProcessStartedByTheOldNameIsKnown() throws {
        for (path, old) in [
            ("/Applications/JamfReports.app/Contents/MacOS/JamfReports", true),
            ("/Applications/Junco.app/Contents/MacOS/JamfReports", false),
            ("/Applications/JamfReports.appx/Contents/MacOS/JamfReports", false),
        ] {
            XCTAssertEqual(RenameUpgrade.startedFromOldName(
                executable: URL(fileURLWithPath: path)), old, path)
        }
        XCTAssertFalse(RenameUpgrade.startedFromOldName(executable: nil))
    }

    // MARK: - What it is wired to

    private func projectFile(_ path: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }

    /// The source without its comment lines: a call that was commented out is not a call.
    private func code(_ path: String) throws -> String {
        try projectFile(path).components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    /// Nothing else notices a launch that stopped moving the record, or a scheduled run that
    /// started to.
    func testOnlyALaunchAPersonMadeMovesTheRecord() throws {
        let source = try code("Sources/JamfReports/App/HeadlessRun.swift")
        let call = "RenameUpgrade.finishAtLaunch()"
        XCTAssertEqual(source.components(separatedBy: call).count - 1, 2)
        let unattended = try XCTUnwrap(source.range(of: #"cliArgs[1] == "--tick" {"#))
        let cli = try XCTUnwrap(source.range(of: "JamfReportsCLI.routesToCLI(cliArgs[1]) {",
                                             options: .backwards))
        XCTAssertFalse(source[unattended.upperBound..<cli.lowerBound].contains(call))
        // A harness run reaches no Login Items, from either way in.
        let service = try code("Sources/JamfReports/Services/RenameUpgrade.swift")
        for marker in ["func finishAtLaunch()", "func registerFromRunningBundle("] {
            let start = try XCTUnwrap(service.range(of: marker), marker)
            XCTAssertTrue(service[start.upperBound...].prefix(600)
                .contains("!WorkspaceRootStore.isIsolatedTestRun()"), marker)
        }
    }

    /// What no test runs: the real Login Items call, the search and the registrar's guard.
    func testTheDefaultsDoTheRealWork() throws {
        let service = try code("Sources/JamfReports/Services/RenameUpgrade.swift")
        // Twice: the move to the Trash and Retry each have this default.
        XCTAssertEqual(
            service.components(separatedBy: "{ await registerFromRunningBundle() }").count, 3)
        for line in [
            "afterRemoval: @MainActor () async -> Bool = { await registerFromRunningBundle() }",
            "moveTickerRecord(running: running, launchedFrom: launchedFrom)",
            // The default's body; naming its type here trips `MainActorSetUpScanTests`.
            ".currentWantsTicker() }",
            "oldApp: URL = oldApp, homes: URL = homesFolder,",
            "agents: URL = LaunchAgentService.agentsDir,",
            "commandLink: URL = CLIInstaller.defaultTargetDir",
            ".appendingPathComponent(CLIInstaller.linkName),",
            "rootIsManaged: Bool = ManagedPreference.isForced(WorkspaceRootStore.defaultsKey)",
            "LoginItemsCall.run { registerAfterRemoval(running: running) } ?? false",
            "guard !startedFromOldName(executable: executable) else {",
            "executable: URL? = Bundle.main.executableURL, "
                + "defaults: UserDefaults = AppSupport.defaults",
            "return (otherCopies(running: running, teamID: teamID, among: candidates()), teamID)",
            "[oldApp] + NSWorkspace.shared.urlsForApplications("
                + "withBundleIdentifier: identifier)",
        ] {
            XCTAssertTrue(service.contains(line), line)
        }
        let registrar = try code("Sources/JamfReports/Services/TickerRegistrar.swift")
        let guarded = try XCTUnwrap(registrar.range(
            of: "guard !RenameUpgrade.startedFromOldName(executable: Bundle.main.executableURL)"))
        let call = try XCTUnwrap(registrar.range(of: "try service.register()"))
        XCTAssertLessThan(guarded.lowerBound, call.lowerBound)
        // Refused out loud: a plain return would read as registered.
        XCTAssertTrue(registrar.contains("else {\n            throw OldNameStart()"))
    }

    func testThePackageRenamesThePathsTheAppKnows() throws {
        let script = try projectFile("scripts/pkg-scripts/preinstall")
        XCTAssertTrue(script.contains(
            "\(RenameUpgrade.oldApp.path) \(RenameUpgrade.packagedApp.path) "))
    }

    func testABuildWithNoTeamIDReportsNothing() throws {
        try makeApp(old)
        XCTAssertEqual(RenameUpgrade.otherCopies(
            running: new, teamID: nil, among: [old], installFolders: [apps],
            verify: { _, _ in true }), [])
    }

    func testALinkOrAnotherIdentifierIsNeverOurCopy() throws {
        let link = apps.appendingPathComponent("Link.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: new)
        XCTAssertFalse(RenameUpgrade.isOurCopy(link, teamID: "T", verify: { _, _ in true }))
        try makeApp(old, identifier: "com.example.other")
        XCTAssertFalse(RenameUpgrade.isOurCopy(old, teamID: "T", verify: { _, _ in true }))
        XCTAssertTrue(RenameUpgrade.isOurCopy(new, teamID: "T", verify: { _, _ in true }))
    }
}

/// Runs `whileRegistering` where Login Items would take its time.
private struct SwappingRegistrar: TickerRegistrar {
    let whileRegistering: @Sendable () -> Void
    var status: TickerStatus { .enabled }
    func register() throws { whileRegistering() }
    func unregister() throws {}
    func openLoginItems() {}
}
