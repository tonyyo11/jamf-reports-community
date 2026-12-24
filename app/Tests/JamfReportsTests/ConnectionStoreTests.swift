import XCTest
@testable import JamfReports

final class ConnectionStoreTests: XCTestCase {

    private static let prodID = "7c1e5a90-3b2d-4f68-9a14-d2e8b6f05c37"
    private static let stageID = "a41b9c27-0d65-4e83-b7f2-18c4d93e6a50"

    private static let both = [("prod", prodID), ("stage", stageID)]

    private func tempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("connection-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func store() throws -> ConnectionStore {
        ConnectionStore(url: try tempDir().appendingPathComponent("connections.json"))
    }

    private func connection(
        _ name: String, profiles: [(String, String)], created: TimeInterval = 100
    ) -> Connection {
        Connection(
            name: name, region: .eu, level: .environment,
            members: profiles.map { .init(profile: $0.0, scopeID: $0.1, product: .pro) },
            createdAt: Date(timeIntervalSince1970: created))
    }

    // MARK: Store

    /// A save as "Start a connection" makes it, the one that may replace a damaged list.
    @discardableResult
    private func start(_ profile: String, in store: ConnectionStore) throws -> Connection {
        try store.recordMember(
            profile: profile, scopeID: Self.prodID, product: .pro, region: .eu,
            level: .environment, replacingInvalid: true, now: Date(timeIntervalSince1970: 100))
    }

    func testConnectionRoundTrip() throws {
        let store = try store()
        let first = try start("prod", in: store)
        let second = try start("stage", in: store)
        XCTAssertEqual(store.load(), [first, second])
    }

    func testConnectionFileIsOwnerOnly() throws {
        let store = try store()
        try start("prod", in: store)
        let attrs = try FileManager.default.attributesOfItem(atPath: store.url.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.int16Value, 0o600)
    }

    func testAConnectionFileWithoutUnconfirmedProfilesStillDecodes() throws {
        let store = try store()
        let id = UUID().uuidString
        let json = """
            [{"id": "\(id)", "name": "Acme", "region": "eu", "level": "environment",
              "createdAt": "2026-10-01T00:00:00Z",
              "members": [{"profile": "prod", "scopeID": "x", "product": "pro"}]}]
            """
        try json.write(to: store.url, atomically: true, encoding: .utf8)
        let loaded = store.load()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].unconfirmedProfiles, [])

        let bad = """
            [{"id": "\(id)", "name": "Acme", "unconfirmedProfiles": {"a": 1}, "members": []}]
            """
        try bad.write(to: store.url, atomically: true, encoding: .utf8)
        XCTAssertEqual(store.load().first?.unconfirmedProfiles, [],
                       "a wrong shape costs the field, not the file")
    }

    func testAnUnconfirmedProfileIsRecordedOnceAndClearedWhenItJoins() throws {
        let store = try store()
        let acme = connection("Acme", profiles: [("prod", Self.prodID)])
        try store.upsert(acme)

        try store.noteUnconfirmedProfile("stage", inConnection: acme.id)
        try store.noteUnconfirmedProfile("stage", inConnection: acme.id)
        try store.noteUnconfirmedProfile("prod", inConnection: acme.id)
        try store.noteUnconfirmedProfile("elsewhere", inConnection: UUID())
        XCTAssertEqual(store.load().first?.unconfirmedProfiles, ["stage"],
                       "a member and an unknown connection record nothing")

        try store.addMember(.init(profile: "stage", scopeID: Self.stageID), toConnection: acme.id)
        XCTAssertEqual(store.load().first?.unconfirmedProfiles, [])
        XCTAssertEqual(store.load().first?.members.map(\.profile), ["prod", "stage"])
    }

    func testConnectionDecodeIgnoresUnknownFieldsAndValues() throws {
        let store = try store()
        let id = UUID().uuidString
        let json = """
            [{"id": "\(id)", "name": "Acme", "region": "mars", "level": "galaxy",
              "createdAt": "not a date", "futureField": {"a": 1},
              "members": [{"profile": "prod", "scopeID": "x", "product": "quantum",
                           "extra": true}]}]
            """
        try json.write(to: store.url, atomically: true, encoding: .utf8)
        let loaded = store.load()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].region, .other)
        XCTAssertEqual(loaded[0].level, .environment)
        XCTAssertEqual(loaded[0].members[0].product, .unknown)
        XCTAssertEqual(loaded[0].members[0].label, "prod")
    }

    private func copies(of store: ConnectionStore) throws -> [URL] {
        let folder = store.url.deletingLastPathComponent()
        return try FileManager.default.contentsOfDirectory(
            at: folder, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("connections.json.broken-") }
    }

    /// Reading an invalid file changes nothing on disk: it stays at its name and is said unread,
    /// at every read. A file that is not there, or that holds `[]`, is a list of none.
    func testConnectionReadingAnInvalidFileSaysSoAndLeavesIt() throws {
        let store = try store()
        XCTAssertFalse(store.read().unreadable, "no file yet")
        try "[]".write(to: store.url, atomically: true, encoding: .utf8)
        XCTAssertFalse(store.read().unreadable, "none")
        try "{ not json".write(to: store.url, atomically: true, encoding: .utf8)
        for _ in 0..<2 {
            XCTAssertEqual(store.load(), [])
            XCTAssertTrue(store.read().unreadable)
        }
        XCTAssertEqual(try String(contentsOf: store.url, encoding: .utf8), "{ not json")
        XCTAssertEqual(try copies(of: store), [])
    }

    /// Each read of a damaged list is a redaction gap, not only the one that logs it.
    func testConnectionEveryReadOfADamagedListIsARedactionGap() throws {
        let store = try store()
        try "[]".write(to: store.url, atomically: true, encoding: .utf8)
        XCTAssertTrue(LogRedactor.noticingGaps { store.load() }.listed)
        try "{ not json".write(to: store.url, atomically: true, encoding: .utf8)
        for _ in 0..<2 { XCTAssertFalse(LogRedactor.noticingGaps { store.load() }.listed) }
    }

    /// Only starting a connection replaces a damaged list. Recording a member (a refresh after
    /// new credentials, setup) would leave a list of that member alone.
    func testConnectionRecordingAMemberNeverReplacesADamagedList() throws {
        let store = try store()
        try "{ not json".write(to: store.url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try store.recordMember(
            profile: "prod", scopeID: Self.prodID, product: .pro, region: .eu, level: .environment
        )) { XCTAssertEqual($0 as? ConnectionStore.WriteFailure, .unreadable) }
        XCTAssertEqual(try String(contentsOf: store.url, encoding: .utf8), "{ not json")
        XCTAssertEqual(try copies(of: store), [])
        try store.recordMember(
            profile: "prod", scopeID: Self.prodID, product: .pro, region: .eu,
            level: .environment, replacingInvalid: true)
        XCTAssertEqual(store.load().map(\.name), ["prod"])
        XCTAssertEqual(try copies(of: store).count, 1)
    }

    /// A link to a file that is not there now is a list nobody can read, not a list of none: no
    /// change is reported as made, and no save puts a file in the link's place.
    func testConnectionADanglingLinkIsUnreadAndStays() throws {
        let store = try store()
        let target = store.url.deletingLastPathComponent().appendingPathComponent("elsewhere.json")
        try FileManager.default.createSymbolicLink(at: store.url, withDestinationURL: target)
        XCTAssertTrue(store.read().unreadable)
        XCTAssertThrowsError(try store.rename(id: UUID(), name: "x", labels: [:]))
        XCTAssertThrowsError(try start("One", in: store))
        XCTAssertEqual(
            try FileManager.default.destinationOfSymbolicLink(atPath: store.url.path), target.path)
    }

    /// The first save after it keeps one copy with the old bytes and then replaces the file; the
    /// next save finds a list and keeps none.
    func testConnectionSaveCopiesAnInvalidFileAsideOnceThenReplacesIt() throws {
        let store = try store()
        try "{ not json".write(to: store.url, atomically: true, encoding: .utf8)
        try start("One", in: store)
        try start("Two", in: store)
        XCTAssertEqual(store.load().map(\.name), ["One", "Two"])
        XCTAssertFalse(store.read().unreadable)
        let kept = try copies(of: store)
        XCTAssertEqual(kept.count, 1)
        let copy = try XCTUnwrap(kept.first)
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "{ not json")
    }

    /// A change to a record the file may hold is refused while it cannot be read, and says so: it
    /// neither starts a new list nor reports a change that was not made.
    func testConnectionChangesToAnUnreadableListThrowAndLeaveIt() throws {
        let store = try store()
        try "{ not json".write(to: store.url, atomically: true, encoding: .utf8)
        let member = Connection.Member(profile: "lab", scopeID: "x", product: .pro)
        let changes: [(String, () throws -> Void)] = [
            ("remove", { try store.remove(id: UUID()) }),
            ("removeMember", { try store.removeMember(profile: "prod") }),
            ("addMember", { try store.addMember(member, toConnection: UUID()) }),
            ("note", { try store.noteUnconfirmedProfile("lab", inConnection: UUID()) }),
            ("rename", { try store.rename(id: UUID(), name: "New", labels: [:]) }),
            ("url", { try store.recordJamfProURL(profile: "prod", url: "https://a.example") }),
        ]
        for (name, change) in changes {
            XCTAssertThrowsError(try change(), name) {
                XCTAssertEqual($0 as? ConnectionStore.WriteFailure, .unreadable, name)
            }
        }
        XCTAssertEqual(try String(contentsOf: store.url, encoding: .utf8), "{ not json")
        XCTAssertEqual(try copies(of: store), [])
    }

    /// A save that fails after the copy was made leaves the old file and no copy.
    func testConnectionSaveThatFailsAfterTheCopyLeavesNoCopy() throws {
        let store = try store()
        try "{ not json".write(to: store.url, atomically: true, encoding: .utf8)
        func lock(_ on: Bool) throws {
            try FileManager.default.setAttributes([.immutable: on], ofItemAtPath: store.url.path)
        }
        try lock(true)
        defer { try? lock(false) }
        XCTAssertThrowsError(try start("One", in: store)) {
            XCTAssertNil($0 as? ConnectionStore.WriteFailure, "the write's own error")
        }
        XCTAssertEqual(try String(contentsOf: store.url, encoding: .utf8), "{ not json")
        XCTAssertEqual(try copies(of: store), [])
    }

    /// A copy that cannot be made refuses the save, and the file is as it was. So does a file
    /// that could not be read at all: there are no bytes to keep.
    func testConnectionSaveThatCannotKeepACopyThrowsAndLeavesTheFile() throws {
        let store = try store()
        try "{ not json".write(to: store.url, atomically: true, encoding: .utf8)
        let folder = store.url.deletingLastPathComponent()
        func set(_ mode: Int, _ url: URL) throws {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        }
        func refused(_ why: String) {
            XCTAssertThrowsError(try start("One", in: store), why) {
                XCTAssertEqual($0 as? ConnectionStore.WriteFailure, .notReplaced, why)
            }
        }
        try set(0o500, folder)
        defer { try? set(0o700, folder) }
        refused("a folder that takes no copy")
        try set(0o700, folder)
        try set(0o000, store.url)
        refused("a file that cannot be read")
        try set(0o600, store.url)
        XCTAssertEqual(try String(contentsOf: store.url, encoding: .utf8), "{ not json")
        XCTAssertEqual(try copies(of: store), [])
    }

    /// The reader refuses a list past its limit, so one that would pass it is not saved, and
    /// neither a sound list nor a damaged one is touched.
    func testConnectionSaveThatWouldNotReadBackIsRefusedAndKeepsTheFile() throws {
        let store = try store()
        let huge = String(repeating: "x", count: ScheduleStore.readLimit)
        for old in ["[]", "{ not json"] {
            try Data(old.utf8).write(to: store.url)
            XCTAssertThrowsError(try start(huge, in: store), old) {
                XCTAssertEqual($0 as? ConnectionStore.WriteFailure, .tooLarge)
                XCTAssertTrue($0.localizedDescription.hasSuffix("The old list is kept."))
            }
            XCTAssertEqual(try String(contentsOf: store.url, encoding: .utf8), old)
            XCTAssertEqual(try copies(of: store), [])
        }
    }

    func testConnectionRemoveMemberDropsAnEmptyConnection() throws {
        let store = try store()
        try store.upsert(connection("One", profiles: Self.both))
        try store.removeMember(profile: "prod")
        XCTAssertEqual(store.load()[0].members.map(\.profile), ["stage"])
        try store.removeMember(profile: "stage")
        XCTAssertEqual(store.load(), [])
    }

    func testConnectionRecordMemberKeepsAnExistingLabelAndConnection() throws {
        let store = try store()
        var existing = connection("Acme", profiles: [("prod", "old")])
        existing.members[0].label = "Production"
        try store.upsert(existing)
        let updated = try store.recordMember(
            profile: "prod", scopeID: Self.prodID, product: .unknown, region: .us, level: .tenant)
        XCTAssertEqual(updated.id, existing.id)
        let member = try XCTUnwrap(store.load().first?.members.first)
        XCTAssertEqual(member.label, "Production")
        XCTAssertEqual(member.scopeID, Self.prodID)
        XCTAssertEqual(member.product, .unknown)
        XCTAssertEqual(store.load().count, 1)
    }

    func testConnectionRegionComesFromTheGatewayHost() {
        func region(_ url: String) -> Connection.Region { .region(forGatewayURL: url) }
        XCTAssertEqual(region("https://eu.api.jamfcloud.com"), .eu)
        XCTAssertEqual(region("https://apac.api.jamfcloud.com"), .apac)
        XCTAssertEqual(region("https://gov.example.com"), .other)
        XCTAssertEqual(region("not a url"), .other)
    }

    // MARK: Grouping

    private func profiles(_ names: String...) -> [JamfCLIProfile] {
        names.map { JamfCLIProfile(name: $0, url: "", schedules: 0, status: .ok) }
    }

    func testConnectionGroupingSplitsGroupedFromUngrouped() {
        let result = ProfileService.connectionGrouping(
            profiles: profiles("prod", "solo", "stage"),
            connections: [connection("Acme", profiles: [("prod", "a"), ("stage", "b")])])
        XCTAssertEqual(result.sections.count, 1)
        XCTAssertEqual(result.sections[0].entries.map(\.profile.name), ["prod", "stage"])
        XCTAssertEqual(result.ungrouped.map(\.name), ["solo"])
    }

    func testConnectionGroupingDropsMembersWithNoProfileAndEmptyConnections() {
        let gone = connection("Gone", profiles: [("deleted", "a")], created: 50)
        let acme = connection("Acme", profiles: [("deleted", "b"), ("prod", "c")])
        let result = ProfileService.connectionGrouping(
            profiles: profiles("prod"), connections: [gone, acme])
        XCTAssertEqual(result.sections.map(\.connection.name), ["Acme"])
        XCTAssertEqual(result.sections[0].entries.map(\.profile.name), ["prod"])
        // The store is not touched by grouping.
        XCTAssertEqual(acme.members.count, 2)
    }

    func testConnectionGroupingOrdersTwoConnectionsByAgeAndUsesMemberLabels() {
        var newer = connection("Newer", profiles: [("b", "1")], created: 300)
        newer.members[0].label = "Beta"
        let older = connection("Older", profiles: [("a", "2")], created: 100)
        let result = ProfileService.connectionGrouping(
            profiles: profiles("a", "b"), connections: [newer, older])
        XCTAssertEqual(result.sections.map(\.connection.name), ["Older", "Newer"])
        XCTAssertEqual(result.sections[1].entries.map(\.label), ["Beta"])
        XCTAssertTrue(result.ungrouped.isEmpty)
    }

    func testConnectionGroupingPlacesAProfileInOneSectionOnly() {
        let first = connection("First", profiles: [("p", "1")], created: 100)
        let second = connection("Second", profiles: [("p", "2")], created: 200)
        let result = ProfileService.connectionGrouping(
            profiles: profiles("p"), connections: [second, first])
        XCTAssertEqual(result.sections.map(\.connection.name), ["First"])
    }

    func testConnectionGroupingWithNoConnectionsListsEverythingUngrouped() {
        let result = ProfileService.connectionGrouping(
            profiles: profiles("a", "b"), connections: [])
        XCTAssertFalse(result.hasConnections)
        XCTAssertEqual(result.ungrouped.map(\.name), ["a", "b"])
    }

    // MARK: Demo mode

    @MainActor
    func testConnectionDemoModeReadsNoStoreAndGroupsDemoProfiles() throws {
        let store = try store()
        try store.upsert(connection("Real", profiles: [("meridian-prod", Self.prodID)]))
        let workspace = WorkspaceStore(demoMode: true, connectionStore: store)
        XCTAssertTrue(workspace.connections.isEmpty)
        XCTAssertEqual(workspace.activeConnections, DemoData.connections)
        let grouping = workspace.connectionGrouping
        XCTAssertEqual(grouping.sections.count, 1)
        XCTAssertEqual(
            grouping.sections[0].entries.map(\.profile.name), ["meridian-prod"])
        XCTAssertEqual(grouping.ungrouped.count, DemoData.cliProfiles.count - 1)
    }

    // MARK: Diagnostic bundle

    func testConnectionScopeIDsOfSiblingsSeedTheBundleRedactor() throws {
        let store = try store()
        try store.upsert(connection("Acme", profiles: Self.both))
        let missingConfig = try tempDir().appendingPathComponent("none.yaml")
        let ids = DiagnosticBundleService.scopeIDs(
            profile: "prod", configURL: missingConfig, connections: store)
        XCTAssertEqual(Set(ids), [Self.prodID, Self.stageID])
        XCTAssertEqual(
            DiagnosticBundleService.scopeIDs(
                profile: "unlisted", configURL: missingConfig, connections: store), [])
    }

    func testConnectionBundleHoldsNeitherTheFileNorItsScopeIDs() throws {
        let store = try store()
        try store.upsert(connection("Acme", profiles: Self.both))
        let root = try tempDir()
        let logs = root.appendingPathComponent("logs", isDirectory: true)
        let summaries = root.appendingPathComponent("summaries", isDirectory: true)
        let data = root.appendingPathComponent("data", isDirectory: true)
        for dir in [logs, summaries, data] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        try "Environment '\(Self.stageID)' not found.".write(
            to: logs.appendingPathComponent("collect.log"), atomically: true, encoding: .utf8)
        try "profile: prod\n".write(
            to: root.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        var sources = DiagnosticBundleService.Sources(
            workspaceName: "prod", workspaceRoot: root, logsDir: logs, summariesDir: summaries,
            configURL: root.appendingPathComponent("config.yaml"), dataDir: data)
        sources.scopeIDs = DiagnosticBundleService.scopeIDs(
            profile: "prod", configURL: root.appendingPathComponent("none.yaml"),
            connections: store)

        let out = try tempDir()
        let zip = try DiagnosticBundleService.buildBundle(
            sources: sources, outputDir: out, profileSlug: "prod", options: .init(), now: Date())
        let extracted = try tempDir()
        let ditto = Process()
        ditto.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        ditto.arguments = ["-x", "-k", zip.path, extracted.path]
        try ditto.run()
        ditto.waitUntilExit()
        XCTAssertEqual(ditto.terminationStatus, 0)

        let files = try XCTUnwrap(FileManager.default.enumerator(
            at: extracted, includingPropertiesForKeys: [.isRegularFileKey]))
        var checked = 0
        for case let url as URL in files where (try? url.resourceValues(
            forKeys: [.isRegularFileKey]).isRegularFile) == true {
            XCTAssertNotEqual(url.lastPathComponent, "connections.json")
            let text = try String(contentsOf: url, encoding: .utf8)
            XCTAssertFalse(text.contains(Self.prodID), "\(url.lastPathComponent) holds an ID")
            XCTAssertFalse(text.contains(Self.stageID), "\(url.lastPathComponent) holds an ID")
            checked += 1
        }
        XCTAssertGreaterThan(checked, 0)
    }
}

@MainActor
final class OnboardingConnectionRecordTests: XCTestCase {

    private func flow(store: ConnectionStore) -> OnboardingFlow {
        let flow = OnboardingFlow()
        flow.connectionStore = store
        flow.proConnectionType = .platformGateway
        flow.profileName = "acme-prod"
        flow.gatewayURL = "https://eu.api.jamfcloud.com"
        flow.platformScope = .environment
        flow.platformScopeID = "7c1e5a90-3b2d-4f68-9a14-d2e8b6f05c37"
        return flow
    }

    private func store() throws -> ConnectionStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("connection-onboarding-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return ConnectionStore(url: dir.appendingPathComponent("connections.json"))
    }

    func testAcceptedPlatformProfileIsRecordedAsAProMember() throws {
        let store = try store()
        let flow = flow(store: store)
        flow.applyConnectionCheck(.accepted(jamfProVersion: "11.25.0"))
        let saved = try XCTUnwrap(store.load().first)
        XCTAssertEqual(saved.name, "acme-prod")
        XCTAssertEqual(saved.region, .eu)
        XCTAssertEqual(saved.level, .environment)
        XCTAssertEqual(saved.members, [
            .init(profile: "acme-prod", scopeID: flow.platformScopeID,
                  label: "acme-prod", product: .pro)
        ])
    }

    /// An environment with no Jamf Pro does not validate: onboarding sends it to the Jamf
    /// School path instead, so it is not recorded as a member of the connection.
    func testNoJamfProRecordsNothing() throws {
        let store = try store()
        let flow = flow(store: store)
        flow.applyConnectionCheck(.noJamfPro)
        XCTAssertEqual(store.load(), [])
    }

    func testTenantLevelIsRecordedOnTheConnection() throws {
        let store = try store()
        let flow = flow(store: store)
        flow.platformScope = .tenant
        flow.applyConnectionCheck(.accepted(jamfProVersion: "11.31.0"))
        let saved = try XCTUnwrap(store.load().first)
        XCTAssertEqual(saved.members.first?.product, .pro)
        XCTAssertEqual(saved.level, .tenant)
    }

    func testRejectedAndUndecidedChecksRecordNothing() throws {
        let store = try store()
        let flow = flow(store: store)
        flow.applyConnectionCheck(.rejectedID(.unknownEnvironment))
        flow.applyConnectionCheck(.undecided(exitCode: 1))
        XCTAssertEqual(store.load(), [])
    }

    func testOAuth2ProfilesAreNeverRecorded() throws {
        let store = try store()
        let flow = flow(store: store)
        flow.proConnectionType = .oauth2
        flow.applyConnectionCheck(.accepted(jamfProVersion: nil))
        XCTAssertEqual(store.load(), [])
    }
}

extension ConnectionStore {
    /// Test setup: writes the file with `connection` after what it holds. The app has no such
    /// call; a test of what a save does goes through one it has (`recordMember`).
    func upsert(_ connection: Connection) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(load().filter { $0.id != connection.id } + [connection])
            .write(to: url, options: .atomic)
    }
}
