import XCTest
@testable import JamfReports

final class ConnectionCardStateTests: XCTestCase {

    private func store() throws -> ConnectionStore {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("connection-card-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return ConnectionStore(url: dir.appendingPathComponent("connections.json"))
    }

    private let connection = Connection(
        name: "Acme", region: .us, level: .environment,
        members: [.init(profile: "acme-prod", scopeID: "env-prod", product: .pro)])

    // MARK: Which card

    func testAMemberShowsItsConnectionWhateverItsAuthMethod() {
        XCTAssertEqual(
            ConnectionCardState.resolve(
                profile: "acme-prod", authMethod: "oauth2", connections: [connection],
                unreadable: false),
            .member(connection))
    }

    func testAPlatformProfileInNoConnectionOffersToStartOne() {
        XCTAssertEqual(
            ConnectionCardState.resolve(
                profile: "solo", authMethod: "platform", connections: [], unreadable: false),
            .canStart)
    }

    /// The file is there and could not be read: the card says so, not "in no connection", and a
    /// profile that uses no Platform API still has no card.
    func testAnUnreadableListIsSaidOnThePlatformCardOnly() {
        XCTAssertEqual(
            ConnectionCardState.resolve(
                profile: "solo", authMethod: "platform", connections: [], unreadable: true),
            .unreadable)
        XCTAssertEqual(
            ConnectionCardState.resolve(
                profile: "solo", authMethod: "oauth2", connections: [], unreadable: true),
            .hidden)
    }

    func testAnOAuth2ProfileInNoConnectionShowsNoCard() {
        XCTAssertEqual(
            ConnectionCardState.resolve(
                profile: "solo", authMethod: "oauth2", connections: [], unreadable: false),
            .hidden)
        XCTAssertEqual(
            ConnectionCardState.resolve(
                profile: "solo", authMethod: "", connections: [], unreadable: false),
            .hidden)
    }

    // MARK: Starting a connection

    private let config = """
    profiles:
      solo:
        url: https://eu.api.jamfcloud.com
        auth-method: platform
        environment-id: env-solo
      legacy:
        url: https://us.api.jamfcloud.com
        auth-method: platform
        tenant-id: tenant-legacy
    """

    func testStartingTakesRegionIDAndLevelFromTheProfile() throws {
        let store = try store()
        let started = try ConnectionStarter.start(
            profile: "solo", storedURL: "eu.api.jamfcloud.com", configText: config, store: store)
        XCTAssertEqual(started.name, "solo")
        XCTAssertEqual(started.region, .eu)
        XCTAssertEqual(started.level, .environment)
        XCTAssertEqual(started.members.map(\.scopeID), ["env-solo"])
        XCTAssertEqual(store.load().map(\.id), [started.id])
    }

    func testStartingAFileTenantProfileRecordsTenantLevel() throws {
        let started = try ConnectionStarter.start(
            profile: "legacy", storedURL: "us.api.jamfcloud.com", configText: config,
            store: try store())
        XCTAssertEqual(started.level, .tenant)
        XCTAssertEqual(started.members.map(\.scopeID), ["tenant-legacy"])
    }

    func testStartingWithoutTheConfigLeavesTheIDBlank() throws {
        let started = try ConnectionStarter.start(
            profile: "solo", storedURL: "(jamf-cli profile)", configText: nil,
            store: try store())
        XCTAssertEqual(started.region, .other)
        XCTAssertEqual(started.members.map(\.scopeID), [""])
    }

    /// Starting one is the repair the card offers for a damaged list: it works, and the old file
    /// is kept beside the new one, owner-only.
    func testStartingReplacesADamagedListAndKeepsIt() throws {
        let store = try store()
        try "{ not json".write(to: store.url, atomically: true, encoding: .utf8)
        try ConnectionStarter.start(
            profile: "solo", storedURL: "eu.api.jamfcloud.com", configText: config, store: store)
        XCTAssertEqual(store.load().map(\.name), ["solo"])
        let folder = store.url.deletingLastPathComponent()
        let kept = try XCTUnwrap(try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .first { $0.hasPrefix("connections.json.broken-") })
        let copy = folder.appendingPathComponent(kept)
        XCTAssertEqual(try String(contentsOf: copy, encoding: .utf8), "{ not json")
        let attrs = try FileManager.default.attributesOfItem(atPath: copy.path)
        XCTAssertEqual((attrs[.posixPermissions] as? NSNumber)?.int16Value, 0o600)
    }

    /// The card reads the warning from the workspace: at launch, after each reload, and never in
    /// demo mode, whose connections come from no file.
    @MainActor
    func testTheCardWarnsAtLaunchAndAfterAReloadAndNeverInDemoMode() throws {
        let list = try store()
        func damage() throws {
            try "{ not json".write(to: list.url, atomically: true, encoding: .utf8)
        }
        try damage()
        let workspace = WorkspaceStore(
            demoMode: false, tickerRegistrar: StubTickerRegistrar(), jamfCLIProfileNames: { [] },
            discoverProfiles: {
                [JamfCLIProfile(
                    name: "solo", url: "", schedules: 0, status: .idle, authMethod: "platform")]
            },
            jamfCLIInstallation: { nil }, connectionStore: list)
        workspace.profile = "solo"
        XCTAssertEqual(ConnectionCard.state(in: workspace), .unreadable, "launch")
        try "[]".write(to: list.url, atomically: true, encoding: .utf8)
        workspace.reloadConnections()
        XCTAssertEqual(ConnectionCard.state(in: workspace), .canStart)
        try damage()
        workspace.reloadConnections()
        XCTAssertEqual(ConnectionCard.state(in: workspace), .unreadable, "reload")
        workspace.demoMode = true
        XCTAssertFalse(workspace.activeConnectionsUnreadable, "demo")
    }

    // MARK: Store edits

    func testRenameChangesDisplayNamesOnly() throws {
        let store = try store()
        try store.upsert(connection)
        try store.rename(
            id: connection.id, name: " Acme Cloud ", labels: ["acme-prod": "Production"])
        let renamed = try XCTUnwrap(store.load().first)
        XCTAssertEqual(renamed.name, "Acme Cloud")
        XCTAssertEqual(renamed.members[0].label, "Production")
        XCTAssertEqual(renamed.members[0].profile, "acme-prod")
    }

    func testRenameIgnoresBlankNamesAndLabels() throws {
        let store = try store()
        try store.upsert(connection)
        try store.rename(id: connection.id, name: "  ", labels: ["acme-prod": ""])
        let kept = try XCTUnwrap(store.load().first)
        XCTAssertEqual(kept.name, "Acme")
        XCTAssertEqual(kept.members[0].label, "acme-prod")
    }

    func testAddMemberSkipsAProfileAlreadyInAConnection() throws {
        let store = try store()
        try store.upsert(connection)
        let duplicate = Connection.Member(profile: "acme-prod", scopeID: "other", product: .pro)
        let fresh = Connection.Member(profile: "acme-new", scopeID: "env-new", product: .pro)
        try store.addMember(duplicate, toConnection: connection.id)
        try store.addMember(fresh, toConnection: connection.id)
        XCTAssertEqual(store.load().first?.members.map(\.profile), ["acme-prod", "acme-new"])
        XCTAssertEqual(store.load().first?.members.first?.scopeID, "env-prod")
    }
}
