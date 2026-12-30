import XCTest
@testable import JamfReports

@MainActor
final class FleetDeviceStoreTests: XCTestCase {
    private let pro = EnvironmentProducts.demo
    private let school = DemoData.environmentProducts(for: DemoData.schoolWorkspace)
    private var proOnly: EnvironmentProducts {
        var products = EnvironmentProducts.demo
        products.products = [.jamfPro]
        return products
    }
    private func rules(
        days: Int = 30, agent: String? = nil, basis: [StaleBasis] = StaleBasis.default
    ) -> DeviceRules {
        DeviceRules(
            staleRule: StaleRule(days: days, basis: basis), contactGapDays: 7,
            securityPolicy: .default,
            certWarningDays: 30, diskLevels: .defaults,
            securityAgent: agent.map { .init(column: $0, connectedValue: "Yes") })
    }

    /// A workspace under a temporary root with one `computers` snapshot; returns a writer for
    /// more snapshots.
    @discardableResult
    private func makeWorkspace(
        _ profile: String, computers: String?
    ) throws -> (String, String, String) throws -> Void {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("JRC-FleetStore-\(UUID().uuidString)", isDirectory: true)
        let workspaces = root.appendingPathComponent("Jamf-Reports", isDirectory: true)
        let data = workspaces.appendingPathComponent("\(profile)/jamf-cli-data", isDirectory: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", workspaces.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        let write = { (json: String, kind: String, stamp: String) throws in
            let dir = data.appendingPathComponent(kind, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try Data(json.utf8).write(to: dir.appendingPathComponent("\(kind)_\(stamp).json"))
        }
        if let computers { try write(computers, "computers", "20261101T060000") }
        return write
    }

    /// A refused kind folder leaves no file stamp, so removing what refused it must still be a
    /// change: the next load reads the facts again.
    func testRemovingAPlantedNewerLinkIsReadOnTheNextLoad() async throws {
        let profile = "fleetplantedstamp"
        let write = try makeWorkspace(profile, computers: nil)
        let kind = SchoolFleetService.devicesKind
        try write(SchoolRows.json([SchoolRows.device(1)]), kind, "20261101T060000")
        try write("[]", "elsewhere", "20261102T060000")
        let data = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
            .appendingPathComponent("jamf-cli-data", isDirectory: true)
        let link = data.appendingPathComponent("\(kind)/\(kind)_20261102T060000.json")
        try FileManager.default.createSymbolicLink(
            at: link, withDestinationURL: data.appendingPathComponent(
                "elsewhere/elsewhere_20261102T060000.json"))
        let store = FleetDeviceStore()
        await store.load(workspace: profile, rules: rules(), demoMode: false, products: school)
        XCTAssertEqual(store.devices.count, 0)
        try FileManager.default.removeItem(at: link)
        await store.load(workspace: profile, rules: rules(), demoMode: false, products: school)
        XCTAssertEqual(store.devices.count, 1)
    }

    /// A refused data folder still gives a stamp, so naming a usable one is a change.
    func testARefusedDataFolderIsItsOwnStamp() throws {
        let profile = "fleetrefusedstamp"
        _ = try makeWorkspace(profile, computers: nil)
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        XCTAssertEqual(FleetDeviceStore.stamps(workspace: profile), [:])
        try "jamf_cli:\n  data_dir: \"/etc\"\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        XCTAssertEqual(Array(FleetDeviceStore.stamps(workspace: profile).keys), ["refused:data"])
    }

    /// A newest mobile or School list that cannot be read gives its source no collected date;
    /// one that reads does.
    func testAnUnreadMobileOrSchoolListDatesNothing() throws {
        let profile = "fleetunreaddate"
        let write = try makeWorkspace(profile, computers: nil)
        let lists: [(Bool, DeviceSource, String)] = [
            (false, .jamfProMobile, MobileFleetService.deviceKind),
            (true, .jamfSchool, SchoolFleetService.devicesKind),
        ]
        for (school, source, kind) in lists {
            let facts = {
                FleetDeviceStore.readFacts(
                    source: .init(
                        workspace: profile, demoMode: false, school: school, protect: false),
                    stamps: [:])
            }
            try write("{", kind, "20261101T060000")
            XCTAssertNotNil(facts().unreadable[source], "\(source)")
            XCTAssertNil(facts().collected[source], "\(source)")
            XCTAssertNil(facts().judgedAt[source], "\(source): nothing judged by an unread file")

            try write("[]", kind, "20261102T060000")
            XCTAssertNil(facts().unreadable[source], "\(source)")
            XCTAssertNotNil(facts().collected[source], "\(source)")
            let read = URL(fileURLWithPath: "/\(kind)_20261102T060000.json")
            XCTAssertEqual(
                facts().judgedAt[source], CloudStorage.snapshotTimestamp(of: read), "\(source)")
        }
    }

    /// The list supplies the devices and a planted newer link leaves the source no date of its
    /// own: the empty inventory file must not lend it one.
    func testAnEmptyInventoryFileNeverDatesTheListsDevices() throws {
        let profile = "fleetlistsupplies"
        let write = try makeWorkspace(profile, computers: nil)
        let kind = MobileFleetService.deviceKind
        try write(#"[{"id":"1","name":"iPad","type":"ios"}]"#, kind, "20261101T060000")
        try write("[]", MobileFleetService.legacyInventoryKind, "20261103T060000")
        // Read and newer, and no device list either.
        try write("[]", "classic-ios-profiles", "20261105T060000")
        try write("[]", "elsewhere", "20261104T060000")
        let data = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
            .appendingPathComponent("jamf-cli-data", isDirectory: true)
        try FileManager.default.createSymbolicLink(
            at: data.appendingPathComponent("\(kind)/\(kind)_20261104T060000.json"),
            withDestinationURL: data.appendingPathComponent(
                "elsewhere/elsewhere_20261104T060000.json"))
        let facts = FleetDeviceStore.readFacts(
            source: .init(workspace: profile, demoMode: false, school: false, protect: false),
            stamps: [:])
        let list = CloudStorage.snapshotTimestamp(
            of: URL(fileURLWithPath: "/\(kind)_20261101T060000.json"))
        XCTAssertEqual(facts.mobile.count, 1)
        XCTAssertEqual(facts.collected[.jamfProMobile], list)
        XCTAssertEqual(facts.mobile.first?.collected, list)
    }

    /// An older mobile inventory file that reads dates the source and its ages, not a newer
    /// list that does not; a profiles file beside an unread list dates nothing.
    func testOnlyTheReadMobileFileDatesTheSource() throws {
        let profile = "fleetmixedmobile"
        let write = try makeWorkspace(profile, computers: nil)
        let facts = {
            FleetDeviceStore.readFacts(
                source: .init(
                    workspace: profile, demoMode: false, school: false, protect: false),
                stamps: [:])
        }
        let day = { (date: Date?) -> String in
            guard let date else { return "none" }
            let parts = Calendar(identifier: .gregorian).dateComponents([.month, .day], from: date)
            return "\(parts.month ?? 0)-\(parts.day ?? 0)"
        }
        try write("{", MobileFleetService.deviceKind, "20261222T120000")
        try write("[]", "classic-ios-profiles", "20261223T120000")
        XCTAssertEqual(day(facts().collected[.jamfProMobile]), "none")

        try write(
            #"[{"general": {"udid": "u1", "displayName": "Pad", "managed": true}}]"#,
            MobileFleetService.legacyInventoryKind, "20261001T120000")
        XCTAssertEqual(facts().mobile.map(\.name), ["Pad"])
        XCTAssertEqual(day(facts().judgedAt[.jamfProMobile]), "10-1")
        XCTAssertEqual(day(facts().collected[.jamfProMobile]), "10-1")
    }

    /// `{noBinary}`: Macs with no Jamf binary that the stale rule alone calls stale, judged at
    /// the snapshot date. A stale Mac with its binary is not one of them.
    /// What reading the Mac inventory skipped reaches the store, after the unreadable sources,
    /// in the lines both the Devices list and Fleet show.
    func testInventoryWarningsReachTheListsLines() {
        let source = FleetDeviceStore.Source(
            workspace: "t", demoMode: false, school: false, protect: false)
        var facts = FleetDeviceStore.Facts(source: source, stamps: [:])
        var inventory = DeviceInventorySnapshot(
            devices: [], patchTitles: [], sourceFiles: [],
            warnings: ["Could not parse computers.json", "computers.json is too large"],
            generatedDate: nil, isDemo: false)
        inventory.unreadable = ["computers": "computers.json is too large"]
        FleetDeviceStore.jamfProFacts(
            into: &facts, inventory: inventory, patchCollected: true, mobile: .empty, sites: [:],
            protect: .empty)
        XCTAssertEqual(facts.readWarnings, ["Could not parse computers.json"],
                       "the refusal is said once, by the unreadable line")
        let lines = DeviceListText.problemLines(
            unreadable: facts.unreadable, warnings: facts.readWarnings)
        XCTAssertEqual(lines, ["Jamf Pro computers could not be read: computers.json is too large",
                               "Could not parse computers.json"])
        XCTAssertEqual(FleetCounts(devices: [], isSchool: false, unreadable: facts.unreadable,
                                   warnings: facts.readWarnings).unreadable, lines)
    }

    /// The unreadable line shows one reason, the computers list's or else the compliance
    /// list's: every other refused file keeps its own line.
    func testEachUnreadInventoryFileKeepsItsReason() {
        let source = FleetDeviceStore.Source(
            workspace: "t", demoMode: false, school: false, protect: false)
        var facts = FleetDeviceStore.Facts(source: source, stamps: [:])
        let reasons = ["computers": "Could not parse computers.json",
                       "device-compliance": "Could not parse compliance.json",
                       "patch-device-failures": "Could not parse failures.json"]
        var inventory = DeviceInventorySnapshot(
            devices: [], patchTitles: [], sourceFiles: [], warnings: reasons.values.sorted(),
            generatedDate: nil, isDemo: false)
        inventory.unreadable = reasons
        FleetDeviceStore.jamfProFacts(
            into: &facts, inventory: inventory, patchCollected: true, mobile: .empty, sites: [:],
            protect: .empty)
        XCTAssertEqual(facts.readWarnings,
                       ["Could not parse compliance.json", "Could not parse failures.json"])

        var compliance = DeviceInventorySnapshot(
            devices: [], patchTitles: [], sourceFiles: [],
            warnings: ["Could not parse compliance.json"], generatedDate: nil, isDemo: false)
        compliance.unreadable = ["device-compliance": "Could not parse compliance.json"]
        var alone = FleetDeviceStore.Facts(source: source, stamps: [:])
        FleetDeviceStore.jamfProFacts(
            into: &alone, inventory: compliance, patchCollected: true, mobile: .empty, sites: [:],
            protect: .empty)
        XCTAssertEqual(alone.readWarnings, [], "its reason is the unreadable line's")
        XCTAssertEqual(alone.unreadable[.jamfProComputer], "Could not parse compliance.json")
    }

    /// The names file is read for the sites, the one name the Mac section needs, so an unreadable
    /// one is said once: by the load that reads it when there are no computers, and by the
    /// inventory's own load, not again, when there are.
    func testAnUnreadableSitesFileIsSaidOnceWithOrWithoutComputers() throws {
        let line = "Could not parse sites_20261101T060000.json"
        let source = FleetDeviceStore.Source(
            workspace: "fleetsiteswarn", demoMode: false, school: false, protect: false)
        let write = try makeWorkspace("fleetsiteswarn", computers: nil)
        try write("{", "sites", "20261101T060000")
        let none = FleetDeviceStore.readFacts(source: source, stamps: [:])
        XCTAssertEqual(none.readWarnings.filter { $0 == line }.count, 1, "\(none.readWarnings)")

        let mac = #"[{"id":"1","general":{"name":"A1","remoteManagement":{"managed":true}},"#
            + #""hardware":{"serialNumber":"A1"}}]"#
        try write(mac, "computers", "20261101T060000")
        XCTAssertTrue(
            DeviceInventoryService.load(profile: "fleetsiteswarn", demoMode: false)
                .warnings.contains(line), "the inventory reports it too once computers exist")
        let both = FleetDeviceStore.readFacts(source: source, stamps: [:])
        XCTAssertEqual(both.readWarnings.filter { $0 == line }.count, 1, "\(both.readWarnings)")
    }

    /// The sentences the Devices list shows go through the catalog; the log lines made from the
    /// same reads stay English. Pseudo-localization marks what went through `L`.
    func testDevicesSentencesAreTranslatableAndTheirLogLinesStayEnglish() throws {
        let mark = "\u{27E6}"
        let excluding = FleetScope(raw: ["devices": ["exclude_unmanaged": true]])
        let folder = { (profile: String, path: String) throws -> URL in
            try XCTUnwrap(ProfileService.workspaceURL(for: profile)).appendingPathComponent(path)
        }
        /// The Devices list's lines for `profile`, each marked, after a match read of the same.
        let shown = { (profile: String) -> [String] in
            Localization.$isPseudo.withValue(true) {
                let inventory = DeviceInventoryService.load(profile: profile, demoMode: false)
                _ = DeviceInventoryService.readComputerRecordsSplit(
                    profile: profile, scope: excluding)
                let lines = inventory.warnings + inventory.unreadable.values
                // The data folder's refusal is `WorkspacePaths`' wording and stays English.
                for line in lines where !line.hasPrefix("jamf_cli.data_dir is not used") {
                    XCTAssertTrue(line.hasPrefix(mark), line)
                }
                return lines
            }
        }

        // Unread files, a linked file and a plain file where a kind folder belongs.
        var write = try makeWorkspace("wordsunread", computers: "{")
        try write("{", "buildings", "20261107T060000")
        try Data("x".utf8).write(to: folder("wordsunread", "jamf-cli-data/patch-device-failures"))
        try FileManager.default.createDirectory(
            at: folder("wordsunread", "jamf-cli-data/device-compliance"),
            withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            at: folder("wordsunread",
                       "jamf-cli-data/device-compliance/device-compliance_20261107T060000.json"),
            withDestinationURL: folder("wordsunread",
                                       "jamf-cli-data/buildings/buildings_20261107T060000.json"))
        XCTAssertGreaterThanOrEqual(shown("wordsunread").count, 6)

        // Two Macs one compliance row fits, and a names file that does not read.
        let pair = #"[{"id":"1","general":{"name":"A1","remoteManagement":{"managed":true}}},"#
            + #"{"id":"2","general":{"name":"A1","remoteManagement":{"managed":true}}}]"#
        write = try makeWorkspace("wordspair", computers: pair)
        try write(#"[{"name":"A1"}]"#, "device-compliance", "20261101T060000")
        try write("{", "buildings", "20261108T060000")
        XCTAssertGreaterThanOrEqual(shown("wordspair").count, 2)

        // A config.yaml that is not text, not a settings mapping and a link.
        for (profile, bytes) in [
            ("wordsbinary", Data([0xFF, 0xFE, 0x00])), ("wordsyaml", Data("- a list, not settings\n".utf8)),
            ("wordslink", nil as Data?),
        ] {
            write = try makeWorkspace(profile, computers: "[]")
            let config = try folder(profile, "config.yaml")
            if let bytes {
                try bytes.write(to: config)
            } else {
                try FileManager.default.createSymbolicLink(
                    at: config, withDestinationURL: folder(profile, "jamf-cli-data"))
            }
            let lines = shown(profile)
            XCTAssertTrue(lines.contains { $0.contains("config.yaml") }, "\(profile): \(lines)")
        }

        // A computers folder that is a plain file, and a compliance folder that is one.
        write = try makeWorkspace("wordsfolder", computers: nil)
        try FileManager.default.createDirectory(
            at: folder("wordsfolder", "jamf-cli-data"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: folder("wordsfolder", "jamf-cli-data/computers"))
        XCTAssertGreaterThanOrEqual(shown("wordsfolder").count, 2)
        write = try makeWorkspace("wordscompliance", computers: pair)
        try Data("x".utf8).write(to: folder("wordscompliance", "jamf-cli-data/device-compliance"))
        XCTAssertGreaterThanOrEqual(shown("wordscompliance").count, 2)

        XCTAssertFalse(shown("wordsnoworkspace").isEmpty)

        Localization.$isPseudo.withValue(true) {
            _ = ManagementReport.merged(
                computers: [["general": ["name": "A1"], "id": "1"],
                            ["general": ["name": "A1"], "id": "2"]],
                compliance: [["name": "A1"]], complianceDate: nil, now: Date(), onLine: nil)
        }

        let logged = LogBuffer.shared.snapshot(minLevel: .debug, limit: 2000).map(\.message)
            .filter { $0.hasPrefix("device inventory:") || $0.hasPrefix("management health:") }
        for part in [
            "could not read computers_20261101T060000.json for the match",
            "Could not parse buildings_20261108T060000.json; its names are blank",
            "the computers snapshot could not be read for the match: its folder is a link",
            "could not read device-compliance for the left-out Macs (its folder is a link",
            "management health: ",
        ] {
            XCTAssertTrue(logged.contains { $0.contains(part) }, "not logged: \(part)")
        }
        XCTAssertFalse(logged.contains { $0.contains(mark) },
                       "\(logged.filter { $0.contains(mark) })")
        _ = write
    }

    /// The read the match makes builds the same records, so an unreadable names file is logged
    /// there too, where the Devices list's own warnings do not reach.
    func testTheMatchReadLogsAnUnreadableNamesFile() throws {
        let write = try makeWorkspace("matchnameslog", computers:
            #"[{"id":"1","general":{"name":"A1","remoteManagement":{"managed":true}},"#
            + #""hardware":{"serialNumber":"A1"}}]"#)
        try write("{", "buildings", "20261101T060000")
        guard case .read(let kept, _, _) = DeviceInventoryService.readComputerRecordsSplit(
            profile: "matchnameslog") else { return XCTFail("the computers read") }
        XCTAssertEqual(kept.count, 1, "the Macs still read")
        let line = "device inventory: Could not parse buildings_20261101T060000.json; "
            + "its names are blank on the records for the match"
        XCTAssertTrue(
            LogBuffer.shared.snapshot(minLevel: .debug, limit: 2000)
                .contains { $0.message == line })
    }

    /// With no readable computers file there are no records to be blank, so the blank-names line
    /// is not logged; the line that says the inventory could not be read is.
    func testAnUnreadableComputersFileLogsNoBlankNamesLine() throws {
        let write = try makeWorkspace("matchnamesorder", computers: "{")
        // A stamp no other test uses, so the shared log holds only this test's lines for it.
        try write("{", "buildings", "20261101T070000")
        guard case .unreadable = DeviceInventoryService.readComputerRecordsSplit(
            profile: "matchnamesorder") else { return XCTFail("the computers file must not read") }
        let lines = LogBuffer.shared.snapshot(minLevel: .debug, limit: 2000).map(\.message)
        XCTAssertTrue(
            lines.contains { $0.contains("computers_20261101T060000") },
            "the unreadable inventory was logged")
        XCTAssertFalse(
            lines.contains { $0.contains("buildings_20261101T070000") },
            "no records exist, so no names are blank on them")
    }

    /// A names file's name is written by whichever Mac synced the data folder, and the warning
    /// is shown and logged, so a line break in it must not split or forge a line.
    func testAWarningAboutAFileNamedWithALineBreakStaysOneLine() throws {
        let write = try makeWorkspace("matchnamesbreak", computers:
            #"[{"id":"1","general":{"name":"A1","remoteManagement":{"managed":true}},"#
            + #""hardware":{"serialNumber":"A1"}}]"#)
        try write("{", "buildings", "20261101T060000\n[error] forged")
        guard case .read = DeviceInventoryService.readComputerRecordsSplit(
            profile: "matchnamesbreak") else { return XCTFail("the computers read") }
        let lines = LogBuffer.shared.snapshot(minLevel: .debug, limit: 2000)
            .map(\.message).filter { $0.contains("forged") }
        XCTAssertFalse(lines.isEmpty, "the unreadable names file was logged")
        XCTAssertTrue(lines.allSatisfy { !$0.contains("\n") }, "\(lines)")
        var warnings: [String] = []
        _ = LocationNames.load(
            dataDir: ProfileService.workspaceURL(for: "matchnamesbreak")?
                .appendingPathComponent("jamf-cli-data", isDirectory: true),
            root: ProfileService.workspaceURL(for: "matchnamesbreak")!, warnings: &warnings)
        XCTAssertFalse(warnings.isEmpty, "the unreadable names file gave a warning")
        XCTAssertTrue(warnings.allSatisfy { !$0.contains("\n") }, "\(warnings)")
    }

    /// A Mac whose FileVault is off on hardware-encrypted storage that the policy counts lower
    /// reads "Off (hardware-encrypted)" in its cell, on its page and in the CSV, while the
    /// FileVault-off link still lists it: the text changes, the reading and the count do not.
    func testHardwareEncryptedFileVaultOffIsNotedWithoutChangingTheLinksCount() async throws {
        let profile = "fleethardwarenote"
        func mac(_ id: String, _ serial: String, silicon: Bool, model: String) -> String {
            """
            {"id":"\(id)","general":{"name":"\(serial)","lastCheckIn":"2026-10-30T06:00:00Z",\
            "reportDate":"2026-10-30T06:00:00Z","remoteManagement":{"managed":true}},\
            "hardware":{"serialNumber":"\(serial)","appleSilicon":\(silicon),\
            "modelIdentifier":"\(model)"},"diskEncryption":{"bootPartitionEncryptionDetails":\
            {"partitionFileVault2State":"UNENCRYPTED"}}}
            """
        }
        _ = try makeWorkspace(profile, computers: "[" + mac("1", "AS1", silicon: true,
            model: "Mac14,2") + "," + mac("2", "IN1", silicon: false, model: "MacBookPro14,1")
            + "]")
        var warning = rules()
        warning.securityPolicy = SecurityControlPolicy(fileVaultOffHardwareEncrypted: .warning)
        let store = FleetDeviceStore()
        await store.load(workspace: profile, rules: warning, demoMode: false, products: proOnly)
        let silicon = try XCTUnwrap(store.devices.first { $0.serial == "AS1" })
        let intel = try XCTUnwrap(store.devices.first { $0.serial == "IN1" })
        XCTAssertEqual(store.fileVaultNoted(), [silicon.key])

        let off = DeviceQuery(predicates: [.reading(.fileVault, .off)])
        let inputs = await store.resolve(off)
        XCTAssertEqual(off.apply(to: store.devices, resolved: inputs).rows.count, 2,
                       "the note leaves the reading off, so the link lists both")
        let column = DeviceColumn.fact(.fileVault)
        XCTAssertEqual(DeviceColumns.text(column, of: silicon, fileVaultNoted: true),
                       "Off (hardware-encrypted)")
        XCTAssertEqual(DeviceColumns.text(column, of: intel, fileVaultNoted: store
            .fileVaultNoted().contains(intel.key)), "Off", "the Intel Mac is not hardware-encrypted")
        XCTAssertEqual(DevicePageView.state(silicon.readings[.fileVault], .fileVault,
                                            of: silicon, fileVaultNoted: true),
                       "Off (hardware-encrypted)")
        let csv = DeviceExport.csv(devices: store.devices, query: DeviceQuery(),
                                   resolved: .none, fileVaultNoted: store.fileVaultNoted())
        XCTAssertEqual(csv.components(separatedBy: "Off (hardware-encrypted)").count, 2)

        await store.load(workspace: profile, rules: rules(), demoMode: false, products: proOnly)
        XCTAssertEqual(store.fileVaultNoted(), [], "the default policy counts it as off")
    }

    /// The page's guidance rates each Mac with the list's own risk function, shows for a Mac
    /// with no binary, is absent for a Mac with nothing to do, and is gone with the load.
    func testMacGuidanceMatchesTheListsRiskAndShowsOnlyWithSomethingToDo() async throws {
        let profile = "fleetguidance"
        _ = try makeWorkspace(profile, computers: """
            [{"id":"1","general":{"name":"Ghost","lastCheckIn":null,"reportDate":null,\
            "remoteManagement":{"managed":false}},"hardware":{"serialNumber":"C1"}},
            {"id":"2","general":{"name":"Old","lastCheckIn":"2026-09-01T06:00:00Z",\
            "reportDate":"2026-09-01T06:00:00Z","remoteManagement":{"managed":true}},\
            "hardware":{"serialNumber":"C2"}},
            {"id":"3","general":{"name":"New","lastCheckIn":"2026-10-30T06:00:00Z",\
            "reportDate":"2026-10-30T06:00:00Z","remoteManagement":{"managed":true}},\
            "hardware":{"serialNumber":"C3"}}]
            """)
        let store = FleetDeviceStore()
        XCTAssertNil(store.macGuidance(sourceID: "1"), "nothing loaded")
        await store.load(workspace: profile, rules: rules(), demoMode: false, products: proOnly)
        for mac in store.devices {
            let guidance = try XCTUnwrap(store.macGuidance(sourceID: mac.sourceID))
            XCTAssertEqual(guidance.risk.score, mac.riskScore, mac.name ?? "")
            XCTAssertEqual(guidance.risk.level, mac.riskLevel, mac.name ?? "")
        }
        let ghost = try XCTUnwrap(store.macGuidance(sourceID: "1"))
        XCTAssertTrue(DevicePageView.hasGuidance(ghost), "no binary: the steps show")
        let old = try XCTUnwrap(store.macGuidance(sourceID: "2"))
        XCTAssertFalse(old.risk.triggered.isEmpty, "the stale Mac has a factor to compare")
        XCTAssertTrue(DevicePageView.hasGuidance(old), "a risk factor shows the section")
        let new = try XCTUnwrap(store.macGuidance(sourceID: "3"))
        var record = new.record
        record.management = nil
        let quiet = FleetDeviceStore.MacGuidance(
            record: record, risk: DeviceRisk(score: 0, level: .clean, triggered: []),
            certWarningDays: new.certWarningDays, now: new.now)
        XCTAssertFalse(DevicePageView.hasGuidance(quiet), "no factor, a binary, no management")
        XCTAssertTrue(DevicePageView.hasActions(ghost))
        XCTAssertTrue(DevicePageView.hasActions(old))
        XCTAssertFalse(DevicePageView.hasActions(quiet))
        // A clean Mac with management facts shows the card, with nothing to do in it.
        var facts = ManagementFacts(item: [:])
        facts.jamfBinaryVersion = "11.33.1"
        record.management = facts
        let clean = FleetDeviceStore.MacGuidance(
            record: record, risk: DeviceRisk(score: 0, level: .clean, triggered: []),
            certWarningDays: new.certWarningDays, now: new.now)
        XCTAssertTrue(DevicePageView.hasGuidance(clean), "management rows show the card")
        XCTAssertFalse(DevicePageView.hasActions(clean), "a fact is not a step to take")
        XCTAssertNil(store.macGuidance(sourceID: "9"), "not a listed Mac")
        store.clear()
        XCTAssertNil(store.macGuidance(sourceID: "1"), "gone with the load")
    }

    func testStaleWithoutBinaryCountsOnlyMacsWithNoBinary() async throws {
        let profile = "fleetnobinary"
        _ = try makeWorkspace(profile, computers: """
            [{"id":"1","general":{"name":"Ghost","lastCheckIn":null,"reportDate":null,\
            "remoteManagement":{"managed":false}},"hardware":{"serialNumber":"C1"}},
            {"id":"2","general":{"name":"Old","lastCheckIn":"2026-09-01T06:00:00Z",\
            "reportDate":"2026-09-01T06:00:00Z","remoteManagement":{"managed":true}},\
            "hardware":{"serialNumber":"C2"}},
            {"id":"3","general":{"name":"New","lastCheckIn":"2026-10-30T06:00:00Z",\
            "reportDate":"2026-10-30T06:00:00Z","remoteManagement":{"managed":true}},\
            "hardware":{"serialNumber":"C3"}}]
            """)
        let store = FleetDeviceStore()
        XCTAssertEqual(store.staleWithoutBinaryCount(), 0, "nothing loaded")
        await store.load(workspace: profile, rules: rules(), demoMode: false, products: proOnly)
        XCTAssertEqual(store.devices.count, 3)
        XCTAssertEqual(store.staleWithoutBinaryCount(), 1)
        XCTAssertFalse(try XCTUnwrap(store.devices.first { $0.name == "Ghost" })
            .reasons.contains(.stale), "the list leaves it out of Stale")
        store.clear()
        XCTAssertEqual(store.staleWithoutBinaryCount(), 0, "the count of the cleared load is gone")
    }

    func testTheDemoFillsEveryJamfProSourceWithTheScreensCounts() async {
        let store = FleetDeviceStore()
        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: pro)
        XCTAssertEqual(store.state, .loaded)
        let bySource = Dictionary(grouping: store.devices, by: \.source)
        XCTAssertEqual(bySource[.jamfProComputer]?.count, DemoData.fleetInventory.devices.count)
        XCTAssertEqual(bySource[.jamfProMobile]?.count, DemoData.mobileDeviceCount)
        XCTAssertEqual(store.macRecords.count, DemoData.fleetInventory.devices.count)
        XCTAssertTrue(store.devices.contains { !$0.reasons.isEmpty })
        XCTAssertTrue(store.devices.filter { $0.source == .jamfProComputer }
            .allSatisfy { $0.riskLevel != nil })
        // The score beside the level is the scorer's, for the risk badge.
        let record = DemoData.deviceSnapshot.devices[0]
        let risk = RiskScoringService.risk(
            for: FleetDeviceStore.judged(record), agentCheck: nil, policy: .default,
            staleRule: StaleRule(days: 30), now: DemoData.referenceDate)
        let first = store.devices.first { $0.key == FleetDeviceConverters.key(mac: record) }
        XCTAssertEqual(first?.riskScore, risk.score)
    }

    func testTheSchoolDemoHasSchoolDevicesOnly() async {
        let store = FleetDeviceStore()
        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: school)
        XCTAssertEqual(store.devices.count, DemoData.schoolSnapshot.devices.count)
        XCTAssertTrue(store.devices.allSatisfy { $0.source == .jamfSchool })
    }

    /// Same source and stamps read nothing again; a rules change derives verdicts again from
    /// the kept facts; a new agent column reads only its lookup.
    func testRulesChangesReadNoFiles() async {
        let store = FleetDeviceStore()
        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: pro)
        XCTAssertEqual(store.factReads, 1)
        let before = store.devices
        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: pro)
        XCTAssertEqual(store.factReads, 1)
        XCTAssertEqual(store.devices, before)

        await store.load(workspace: "demo", rules: rules(days: 1), demoMode: true, products: pro)
        XCTAssertEqual(store.factReads, 1)
        let stale = { (devices: [FleetDevice]) in devices.filter { $0.reasons.contains(.stale) } }
        XCTAssertGreaterThan(stale(store.devices).count, stale(before).count)

        await store.load(workspace: "demo", rules: rules(days: 1, agent: "EDR"),
                         demoMode: true, products: pro)
        XCTAssertEqual(store.factReads, 1)

        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: school)
        XCTAssertEqual(store.factReads, 2, "another source reads again")
    }

    /// The store's stale verdicts are the screens' own calculators: in demo mode both judge at
    /// the reference date, so the counts match. On disk they differ by date only: the screens
    /// judge at today, the store at the snapshot date (`testMacsAreJudgedAtTheirSnapshotDate`).
    func testStaleVerdictsMatchTheScreens() async {
        let rule = StaleRule(days: 30)
        let now = DemoData.referenceDate
        let store = FleetDeviceStore()
        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: pro)
        let macs = store.devices.filter { $0.source == .jamfProComputer }
        XCTAssertEqual(macs.filter { $0.reasons.contains(.stale) }.count,
                       DemoData.fleetInventory.devices.filter { $0.isStale(rule, now: now) }.count)

        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: school)
        XCTAssertEqual(store.devices.filter { $0.reasons.contains(.stale) }.count,
                       DemoData.schoolSnapshot.devices.filter {
                           $0.isStale(atDays: rule.days, now: now) }.count)
    }

    /// On disk: a new snapshot reads the facts again; a new agent column reads only its lookup.
    func testAColumnChangeReadsOnlyTheLookup() async throws {
        let profile = "fleetstoreprof"
        let write = try makeWorkspace(profile, computers: #"[{"id":"1","general":{"name":"Lab"}}]"#)
        try write(#"[{"computer_id":"1","ea_name":"EDR","value":"Yes"}]"#, "ea-results",
                  "20261101T060000")

        let store = FleetDeviceStore()
        await store.load(workspace: profile, rules: rules(agent: "EDR"), demoMode: false,
                         products: proOnly)
        XCTAssertEqual(store.devices.count, 1)
        XCTAssertEqual([store.factReads, store.lookupReads], [1, 1])
        await store.load(workspace: profile, rules: rules(agent: "Other"), demoMode: false,
                         products: proOnly)
        XCTAssertEqual([store.factReads, store.lookupReads], [1, 2])
        await store.load(workspace: profile, rules: rules(days: 5, agent: "Other"),
                         demoMode: false, products: proOnly)
        XCTAssertEqual([store.factReads, store.lookupReads], [1, 2])

        try write(#"[{"id":"1","general":{"name":"Lab"}},{"id":"2","general":{"name":"B"}}]"#,
                  "computers", "20261102T060000")
        await store.load(workspace: profile, rules: rules(days: 5, agent: "Other"),
                         demoMode: false, products: proOnly)
        XCTAssertEqual(store.factReads, 2)
        XCTAssertEqual(store.devices.count, 2)
    }

    /// Every file a loader reads is watched: a loose snapshot in the data folder, which the
    /// inventory loader also reads, and a SOFA cache, whose name never changes.
    func testFilesOutsideTheKindFoldersReadAgain() async throws {
        let profile = "fleetloosefiles"
        _ = try makeWorkspace(profile, computers: #"[{"id":"1","general":{"name":"Lab"}}]"#)
        let data = try WorkspacePaths.dataDir(for: profile)
        let store = FleetDeviceStore()
        await store.load(workspace: profile, rules: rules(), demoMode: false, products: proOnly)
        XCTAssertEqual(store.devices.count, 1)

        try Data(#"[{"id":"1","general":{"name":"Lab"}},{"id":"2","general":{"name":"Two"}}]"#
            .utf8).write(to: data.appendingPathComponent("computers_20261102T060000.json"))
        await store.load(workspace: profile, rules: rules(), demoMode: false, products: proOnly)
        XCTAssertEqual(store.factReads, 2)
        XCTAssertEqual(store.devices.count, 2)

        let sofa = data.appendingPathComponent("sofa", isDirectory: true)
        try FileManager.default.createDirectory(at: sofa, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: sofa.appendingPathComponent("ios_data_feed.json"))
        await store.load(workspace: profile, rules: rules(), demoMode: false, products: proOnly)
        XCTAssertEqual(store.factReads, 3)
    }

    /// On disk, a Mac is judged at its `computers` snapshot's collect date, not today: a
    /// check-in a week before the collect is 7 days old however long ago the collect ran.
    func testMacsAreJudgedAtTheirSnapshotDate() async throws {
        let profile = "fleetsnapshotdate"
        // The stamp below is 06:00 on 1 November on this Mac; so is the check-in's 25 October.
        let weekBefore = try utcText(ofLocal: 2026, 10, 25, hour: 6)
        let write = try makeWorkspace(profile, computers: """
            [{"id":"1","general":{"name":"Lab","serialNumber":"C1",\
            "lastCheckIn":"\(weekBefore)","reportDate":"\(weekBefore)"}}]
            """)
        let store = FleetDeviceStore()
        await store.load(workspace: profile, rules: rules(days: 5), demoMode: false,
                         products: proOnly)
        let mac = try XCTUnwrap(store.devices.first)
        XCTAssertEqual(mac.staleAge, .days(7))
        // The file was just written, so its modified time is today: the stamp is shown instead.
        let stamp = try XCTUnwrap(FileManager.snapshotDate(
            of: URL(fileURLWithPath: "computers_20261101T060000.json")))
        XCTAssertEqual(mac.collected, stamp, "the date the list shows")
        XCTAssertEqual(store.collected[.jamfProComputer], stamp)
        XCTAssertTrue(mac.reasons.contains(.stale))
        XCTAssertNotNil(mac.riskScore)

        // A compliance snapshot collected later with a day count for the same Mac: the dated
        // check-in still decides, counted to the newer file's day.
        try write(#"[{"id":"1","name":"Lab","serial":"C1","days_since_contact":20}]"#,
                  "device-compliance", "20261105T060000")
        await store.load(workspace: profile, rules: rules(days: 5), demoMode: false,
                         products: proOnly)
        XCTAssertEqual(store.devices.count, 1)
        XCTAssertEqual(store.devices.first?.staleAge, .days(11))
    }

    /// The Audit card's contact-gap count and the list it opens use one date, the snapshot's:
    /// a snapshot older than the stale limit still shows its gap.
    func testTheContactGapCardCountsWhatItsListShows() async throws {
        let profile = "fleetcontactgapdate"
        let write = try makeWorkspace(profile, computers: nil)
        // MDM reached the Mac the day before the collect; its binary had been silent for weeks.
        try write("""
            [{"id":"1","general":{"name":"Lab","serialNumber":"C1",\
            "lastContact":"2026-02-28T12:00:00Z","lastCheckIn":"2026-01-10T12:00:00Z",\
            "reportDate":"2026-02-28T12:00:00Z"}}]
            """, "computers", "20260301T060000")
        let store = FleetDeviceStore()
        await store.load(workspace: profile, rules: rules(), demoMode: false, products: proOnly)

        let findings = auditContactGapFindings(
            DeviceInventoryService.load(profile: profile, demoMode: false))

        let query = try XCTUnwrap(
            auditActionQuery(for: try XCTUnwrap(findings.first), isSchool: false))
        let listed = query.apply(to: store.devices, resolved: await store.resolve(query)).total
        XCTAssertEqual(listed, 1)
        XCTAssertEqual(findings.reduce(0) { $0 + $1.affected }, listed, "the card against its list")
    }

    /// The School Overview's stale tile and the list it opens use one date, the device file's.
    func testTheSchoolStaleTileCountsWhatItsListShows() async throws {
        let profile = "fleetschooltiledate"
        let write = try makeWorkspace(profile, computers: nil)
        try write(SchoolRows.json([
            SchoolRows.device(1, ["lastCheckin": "2026-02-28 12:00:00"]),
            SchoolRows.device(2, ["lastCheckin": "2025-12-01 12:00:00"]),
        ]), SchoolFleetService.devicesKind, "20260301T060000")
        let store = FleetDeviceStore()
        await store.load(workspace: profile, rules: rules(), demoMode: false, products: school)

        let values = try XCTUnwrap(schoolOverviewTileValues(
            SchoolFleetService.load(profile: profile), staleDays: 30, demoMode: false,
            scope: .whole))

        let query = values.query(.stale)
        let listed = query.apply(to: store.devices, resolved: await store.resolve(query)).total
        XCTAssertEqual(listed, 1)
        XCTAssertEqual(values.stale, listed, "the tile against its list")
    }

    /// The Audit screen's mobile stale finding and the list it opens use one date, that of the
    /// file the devices came from. The screen passes the time of its own read.
    func testTheMobileStaleFindingCountsWhatItsListShows() async throws {
        let profile = "fleetmobilefindingdate"
        let write = try makeWorkspace(profile, computers: nil)
        let rows = ["2026-02-28T12:00:00Z", "2025-12-01T12:00:00Z"].enumerated().map {
            index, seen in
            """
            {"mobileDeviceId":"\(index + 1)","deviceType":"iOS",\
            "general":{"udid":"U\(index + 1)","displayName":"Pad \(index + 1)",\
            "lastInventoryUpdateDate":"\(seen)"}}
            """
        }
        try write("[\(rows.joined(separator: ","))]",
                  MobileFleetService.legacyInventoryKind, "20260301T060000")
        let store = FleetDeviceStore()
        await store.load(workspace: profile, rules: rules(), demoMode: false, products: proOnly)

        let card = mobileDevicesFindings(profile: profile, staleDays: 30, now: Date())

        let finding = try XCTUnwrap(card.findings.first {
            $0.mobileFilter == MobileFinding.stale.rawValue
        })
        let query = try XCTUnwrap(auditActionQuery(for: finding, isSchool: false))
        let listed = query.apply(to: store.devices, resolved: await store.resolve(query)).total
        XCTAssertEqual(listed, 1)
        XCTAssertEqual(finding.affected, listed, "the card against its list")
    }

    /// The Audit screen's Management card and the list a row opens judge at the same dates:
    /// expiry today, check-ins at the snapshot's date.
    func testTheManagementCardCountsWhatItsListShows() async throws {
        let profile = "fleetmanagementdate"
        let write = try makeWorkspace(profile, computers: nil)
        let soon = ISO8601DateFormatter().string(from: Date().addingTimeInterval(10 * 86_400))
        // Both Macs checked in the day before the collect. One profile ran out after it; the
        // other runs out within the warning days of today.
        try write("""
            [{"id":"1","general":{"name":"Lab","serialNumber":"C1",\
            "lastCheckIn":"2026-02-28T12:00:00Z","reportDate":"2026-02-28T12:00:00Z",\
            "mdmProfileExpiration":"2026-03-20T12:00:00Z"}},\
            {"id":"2","general":{"name":"Desk","serialNumber":"C2",\
            "lastCheckIn":"2026-02-28T12:00:00Z","reportDate":"2026-02-28T12:00:00Z",\
            "mdmProfileExpiration":"\(soon)"}}]
            """, "computers", "20260301T060000")
        // The first Mac's identity certificate ran out after the collect too.
        try write("""
            [{"id":"1","certificates":[{"identity":true,\
            "expirationDate":"2026-03-20T12:00:00Z"}]}]
            """, "computer-certificates", "20260301T060000")
        let store = FleetDeviceStore()
        await store.load(workspace: profile, rules: rules(), demoMode: false, products: proOnly)

        let card = try XCTUnwrap(ManagementCard.load(
            profile: profile,
            inventory: DeviceInventoryService.load(profile: profile, demoMode: false),
            warningDays: 30, diskLevels: .defaults))

        for finding in [
            ManagementHealth.Finding.profileExpired, .profileExpiringCheckingIn,
            .identityCertExpired,
        ] {
            let id = "finding.\(finding.rawValue)"
            let row = try XCTUnwrap((card.gaps + card.warnings).first { $0.id == id }, id)
            let query = try XCTUnwrap(row.opens, "\(id) opens its Macs")
            let listed = query.apply(to: store.devices, resolved: await store.resolve(query)).total
            XCTAssertEqual(listed, 1, id)
            XCTAssertEqual(query.shown?.count, listed, "\(id): the card against its list")
        }
    }

    /// The page of a Mac the list calls expired says so too: it judges expiry today.
    func testAMacListedAsExpiredOpensAPageThatSaysExpired() async throws {
        let profile = "fleetexpiredpage"
        let write = try makeWorkspace(profile, computers: nil)
        try write("""
            [{"id":"1","general":{"name":"Lab","serialNumber":"C1",\
            "lastCheckIn":"2026-02-28T12:00:00Z","reportDate":"2026-02-28T12:00:00Z",\
            "mdmProfileExpiration":"2026-03-20T12:00:00Z"}}]
            """, "computers", "20260301T060000")
        let store = FleetDeviceStore()
        await store.load(workspace: profile, rules: rules(), demoMode: false, products: proOnly)

        XCTAssertEqual(store.devices.first?.managementFindings, [.profileExpired])
        let guidance = try XCTUnwrap(store.macGuidance(sourceID: "1"))
        let steps = ManagementDetail.remediation(
            try XCTUnwrap(guidance.record.management),
            warningDays: guidance.certWarningDays, now: guidance.now)
        XCTAssertEqual(steps, [L("The MDM profile has expired. Re-enroll the Mac.")])
    }

    /// Two Macs of a collect taken months ago: one current then, one already stale.
    private let oldCollectMacs = """
        [{"id":"1","general":{"name":"Lab","serialNumber":"C1",\
        "lastCheckIn":"2026-02-19T12:00:00Z","reportDate":"2026-02-19T12:00:00Z"}},\
        {"id":"2","general":{"name":"Desk","serialNumber":"C2",\
        "lastCheckIn":"2025-12-01T12:00:00Z","reportDate":"2025-12-01T12:00:00Z"}}]
        """

    /// With one collect, the Overview's recent Macs are marked, aged and ordered as Devices does.
    func testTheOverviewMarksStaleAsDevicesDoes() async throws {
        let profile = "fleetoverviewstale"
        let write = try makeWorkspace(profile, computers: nil)
        // Rack has no check-in date, only jamf-cli's day count.
        try write(String(oldCollectMacs.dropLast()) + """
            ,{"id":"3","general":{"name":"Rack","serialNumber":"C3",\
            "reportDate":"2026-02-19T12:00:00Z"}}]
            """, "computers", "20260301T060000")
        try write(#"[{"name":"Rack","serial":"C3","managed":true,"days_since_contact":"40"}]"#,
                  "device-compliance", "20260301T060000")
        let store = FleetDeviceStore()
        await store.load(workspace: profile, rules: rules(), demoMode: false, products: proOnly)
        let live = try await OverviewLiveDataLoader.load(
            profile: profile, sections: [.recentActivity])

        XCTAssertEqual(live.recentDevices.map(\.name), ["Lab", "Rack", "Desk"])
        for row in live.recentDevices {
            let device = try XCTUnwrap(store.devices.first { $0.sourceID == row.jamfID })
            XCTAssertEqual(row.isStale, device.reasons.contains(.stale), row.name)
            guard case .days(let days)? = device.staleAge else { return XCTFail("no age") }
            XCTAssertEqual(row.lastSeen, L("\(days) days"), row.name)
        }
    }

    /// The snapshot file stamp for `date`: local time, as a collect names its files.
    private func fileStamp(_ date: Date) -> String {
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd'T'HHmmss"
        return stamp.string(from: date)
    }

    /// Posture's "Checked in" under an inventory basis, for one Mac inventoried at `inventoried`.
    private func checkedInShare(
        _ profile: String, computers: Date, compliance: Date, inventoried: Date
    ) throws -> (passing: Int, evaluated: Int) {
        let write = try makeWorkspace(profile, computers: nil)
        let seen = ISO8601DateFormatter().string(from: inventoried)
        try write("""
            [{"id":"1","general":{"name":"Lab","serialNumber":"C1",\
            "lastCheckIn":"\(seen)","reportDate":"\(seen)"}}]
            """, "computers", fileStamp(computers))
        try write("""
            [{"name":"Lab","serial":"C1","managed":true,"days_since_contact":"10"}]
            """, "device-compliance", fileStamp(compliance))
        try write(#"[{"section":"summary","data":{"total_devices":1}}]"#,
                  "security", fileStamp(compliance))
        let root = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try Data("thresholds:\n  stale_basis: [inventory]\n".utf8)
            .write(to: root.appendingPathComponent("config.yaml"))
        let measure = try XCTUnwrap(SecurityPostureService.load(profile: profile)
            .scoreMeasures[SecurityScoreFactor.Kind.checkedIn.rawValue])
        return (measure.passing, measure.evaluated)
    }

    func testANewerComplianceFileDatesTheCheckedInShare() throws {
        let compliance = Date().addingTimeInterval(-3_600)
        let computers = compliance.addingTimeInterval(-6 * 86_400)
        let share = try checkedInShare(
            "fleetnewershare", computers: computers, compliance: compliance,
            inventoried: computers.addingTimeInterval(-29.25 * 86_400))
        XCTAssertEqual(share.evaluated, 1)
        XCTAssertEqual(share.passing, 0, "inventoried 35 days before the newer file")
    }

    func testAStampAheadOfNowDoesNotAgeTheCheckedInShare() throws {
        let now = Date()
        let share = try checkedInShare(
            "fleetaheadshare", computers: now.addingTimeInterval(-6 * 86_400),
            compliance: now.addingTimeInterval(20 * 3_600),
            inventoried: now.addingTimeInterval(-30.5 * 86_400))
        XCTAssertEqual(share.passing, 1, "30 days at now, 31 at the stamp")
    }

    /// The Overview row and the card's "also stale" split for one Mac that both Mac files last
    /// saw at `seen`, its MDM profile expiring within the warning days.
    private func overviewAndCard(
        _ profile: String, computers: Date, compliance: Date, seen: Date
    ) async throws -> (lastSeen: String, stale: Bool, alsoStale: String, checkingIn: String) {
        let write = try makeWorkspace(profile, computers: nil)
        let iso = ISO8601DateFormatter()
        let soon = iso.string(from: Date().addingTimeInterval(10 * 86_400))
        try write("""
            [{"id":"1","general":{"name":"Lab","serialNumber":"C1",\
            "lastCheckIn":"\(iso.string(from: seen))","reportDate":"\(iso.string(from: seen))",\
            "mdmProfileExpiration":"\(soon)"}}]
            """, "computers", fileStamp(computers))
        try write("""
            [{"id":"1","name":"Lab","serial":"C1","managed":true,\
            "last_contact":"\(iso.string(from: seen))"}]
            """, "device-compliance", fileStamp(compliance))
        let live = try await OverviewLiveDataLoader.load(
            profile: profile, sections: [.recentActivity])
        let row = try XCTUnwrap(live.recentDevices.first)
        let card = try XCTUnwrap(ManagementCard.load(
            profile: profile,
            inventory: DeviceInventoryService.load(profile: profile, demoMode: false),
            warningDays: 30, diskLevels: .defaults))
        let rows = card.gaps + card.warnings + card.counts
        func value(_ finding: ManagementHealth.Finding) throws -> String {
            try XCTUnwrap(rows.first { $0.id == "finding.\(finding.rawValue)" }).value
        }
        return (row.lastSeen, row.isStale, try value(.profileExpiringStale),
                try value(.profileExpiringCheckingIn))
    }

    /// A collect that refreshed the compliance report and not the computer inventory: check-ins
    /// are counted to the newer file's day.
    func testANewerComplianceFileDatesTheOverviewAndTheCard() async throws {
        let compliance = Date().addingTimeInterval(-3_600)
        let shown = try await overviewAndCard(
            "fleetnewercompliance",
            computers: compliance.addingTimeInterval(-6 * 86_400), compliance: compliance,
            seen: compliance.addingTimeInterval(-31.25 * 86_400))
        XCTAssertEqual(shown.lastSeen, L("\(31) days"), "Overview days")
        XCTAssertTrue(shown.stale, "Overview stale mark")
        XCTAssertEqual(shown.alsoStale, L("\(1) of \(1) Macs"), "card: also stale")
        XCTAssertEqual(shown.checkingIn, L("\(0) of \(1) Macs"), "card: still checking in")
    }

    /// A stamp from a Mac in a zone ahead reads later than now: the count stops at now.
    func testAStampAheadOfNowCountsNoFurtherThanNow() async throws {
        let now = Date()
        let shown = try await overviewAndCard(
            "fleetstampahead",
            computers: now.addingTimeInterval(-6 * 86_400),
            compliance: now.addingTimeInterval(20 * 3_600),
            seen: now.addingTimeInterval(-30.5 * 86_400))
        XCTAssertEqual(shown.lastSeen, L("\(30) days"))
        XCTAssertFalse(shown.stale)
        XCTAssertEqual(shown.alsoStale, L("\(0) of \(1) Macs"))
    }

    /// A `computers` stamp too far ahead to date the file leaves the card at today, not at an
    /// older compliance date.
    func testAnUndatedInventoryKeepsTheCardAtNow() async throws {
        let now = Date()
        let shown = try await overviewAndCard(
            "fleetundated",
            computers: now.addingTimeInterval(2 * 86_400),
            compliance: now.addingTimeInterval(-6 * 86_400),
            seen: now.addingTimeInterval(-31.25 * 86_400))
        XCTAssertEqual(shown.alsoStale, L("\(1) of \(1) Macs"))
    }

    /// Both files from one collect, read days later: counted to the collect, as before.
    func testOneCollectReadLaterStillCountsToTheCollect() async throws {
        let collect = Date().addingTimeInterval(-5 * 86_400)
        let shown = try await overviewAndCard(
            "fleetonecollect", computers: collect, compliance: collect,
            seen: collect.addingTimeInterval(-31.25 * 86_400))
        XCTAssertEqual(shown.lastSeen, L("\(31) days"))
        XCTAssertEqual(shown.alsoStale, L("\(1) of \(1) Macs"))
    }

    /// Under a basis that reads inventory dates, "Checked in" is judged at the collect date, so
    /// it counts the Macs the Devices list calls current.
    func testTheCheckedInFactorCountsTheMacsDevicesCallsCurrent() async throws {
        let profile = "fleetcheckedin"
        let write = try makeWorkspace(profile, computers: nil)
        try write(oldCollectMacs, "computers", "20260301T060000")
        try write("""
            [{"name":"Lab","serial":"C1","managed":true,"days_since_contact":"10"},\
            {"name":"Desk","serial":"C2","managed":true,"days_since_contact":"90"}]
            """, "device-compliance", "20260301T060000")
        try write(#"[{"section":"summary","data":{"total_devices":2}}]"#,
                  "security", "20260301T060000")
        let root = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try Data("thresholds:\n  stale_basis: [inventory]\n".utf8)
            .write(to: root.appendingPathComponent("config.yaml"))
        let store = FleetDeviceStore()
        await store.load(workspace: profile, rules: rules(basis: [.inventory]), demoMode: false,
                         products: proOnly)
        let current = store.devices.filter { !$0.reasons.contains(.stale) }.count
        XCTAssertEqual(current, 1)

        let posture = SecurityPostureService.load(profile: profile)
        let measure = posture.scoreMeasures[SecurityScoreFactor.Kind.checkedIn.rawValue]
        XCTAssertEqual(measure?.evaluated, 2)
        XCTAssertEqual(measure?.passing, current, "the factor against the list")
    }

    /// A Mac known only by jamf-cli's day count keeps that count: it was counted at its own
    /// collect, so it needs no date to be judged at.
    func testADayCountWithNoDateIsKept() async throws {
        let profile = "fleetdaycount"
        let write = try makeWorkspace(profile, computers: "[]")
        try write(#"[{"id":"2","name":"B","serial":"S2","days_since_contact":12}]"#,
                  "device-compliance", "20261105T060000")
        let store = FleetDeviceStore()
        await store.load(workspace: profile, rules: rules(), demoMode: false, products: proOnly)
        XCTAssertEqual(store.devices.first?.staleAge, .days(12))
    }

    /// A snapshot over the read limit is unreadable, with the loader's own refusal, and the
    /// other snapshots still list their devices.
    func testAnOversizeSnapshotIsUnreadableAndTheOthersStillList() async throws {
        let profile = "fleetoversize"
        let write = try makeWorkspace(profile, computers: "[]")
        try write(#"[{"id":"2","name":"B","serial":"S2","days_since_contact":3}]"#,
                  "device-compliance", "20261101T060000")
        let computers = try WorkspacePaths.dataDir(for: profile)
            .appendingPathComponent("computers/computers_20261101T060000.json")
        // A sparse file one byte past the inventory limit, so the test writes almost nothing.
        let handle = try FileHandle(forWritingTo: computers)
        try handle.truncate(atOffset: UInt64(BoundedFile.inventoryLimit) + 1)
        try handle.close()

        let store = FleetDeviceStore()
        await store.load(workspace: profile, rules: rules(), demoMode: false, products: proOnly)
        let why = try XCTUnwrap(store.unreadable[.jamfProComputer])
        XCTAssertTrue(why.contains("larger than"), why)
        XCTAssertEqual(store.devices.map(\.serial), ["S2"])
    }

    /// The change comparison and its Macs not in today's list are kept beside the keys, for
    /// the banner.
    func testResolveKeepsTheChangeResultAndTheMacsNotInTheList() async {
        let store = FleetDeviceStore()
        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: pro)
        let record = DemoData.deviceSnapshot.devices[0]
        let gone = MacKey(jamfID: "999999", serial: "GONE")
        let result = ChangeFilterResult(outcome: .macs([
            MacKey(jamfID: record.jamfID, serial: record.serial), gone]))
        store.resolveChange = { _, _, _ in result }
        let filter = ChangeFilter(
            kind: .joined, currentStamp: "20261102T060000", baselineStamp: "20261101T060000")
        let inputs = await store.resolve(DeviceQuery(predicates: [.change(filter)]))
        XCTAssertEqual(inputs.changeResults[filter], result)
        XCTAssertEqual(inputs.notInList[filter], 1)
        XCTAssertEqual(inputs.changeKeys[filter], [FleetDeviceConverters.key(mac: record)])
    }

    /// The rules order each device's reasons: a reason over its level comes first.
    func testReasonsFollowTheRulesOrder() async {
        var over = rules()
        over.overLevel = [.staleMacs]
        let store = FleetDeviceStore()
        await store.load(workspace: "demo", rules: over, demoMode: true, products: pro)
        let order = over.reasonOrder
        XCTAssertEqual(order.first, .stale)
        for device in store.devices {
            XCTAssertEqual(device.reasons, order.filter(Set(device.reasons).contains), device.key)
        }
        // The demo has no Mac both stale and with another reason, so check the pair directly.
        let mac = FleetDevice(
            key: "k", source: .jamfProComputer, platform: .macOS, sourceID: "1",
            collected: DemoData.referenceDate)
        XCTAssertEqual(
            AttentionReason.reasons(for: mac, checks: [.contactGap, .stale], order: order),
            [.stale, .contactGap])
        XCTAssertEqual(
            AttentionReason.reasons(for: mac, checks: [.contactGap, .stale]),
            [.contactGap, .stale])
        let inputs = await store.resolve(DeviceQuery())
        XCTAssertEqual(inputs.reasonOrder.first, .stale)
    }

    /// Each source is judged at its own date: moving one source's date moves only its ages.
    func testEachSourceIsJudgedAtItsOwnDate() {
        let source = FleetDeviceStore.Source(
            workspace: "demo", demoMode: false, school: false, protect: false)
        var facts = DemoData.fleetDeviceFacts(
            school: false, into: FleetDeviceStore.Facts(source: source, stamps: [:]))
        let day = DemoData.referenceDate
        facts.judgedAt = [.jamfProComputer: day, .jamfProMobile: day]
        let before = FleetDeviceStore.derive(facts, rules: rules())
        facts.judgedAt[.jamfProMobile] = day.addingTimeInterval(10 * 86_400)
        let after = FleetDeviceStore.derive(facts, rules: rules())

        func ages(_ devices: [FleetDevice], _ platform: DeviceSource) -> [Int] {
            devices.filter { $0.source == platform }.compactMap {
                if case .days(let days) = $0.staleAge { return days }
                return nil
            }
        }
        XCTAssertEqual(ages(after, .jamfProComputer), ages(before, .jamfProComputer))
        XCTAssertFalse(ages(before, .jamfProMobile).isEmpty)
        XCTAssertEqual(ages(after, .jamfProMobile), ages(before, .jamfProMobile).map { $0 + 10 })

        // A source with no snapshot date is judged when the facts were read.
        facts.judgedAt = [:]
        XCTAssertEqual(FleetDeviceStore.judgedAt(.jamfProMobile, in: facts), facts.readAt)
    }

    /// A School workspace without Jamf Protect records no Protect facts, so its list says
    /// nothing about Protect; a Jamf Pro workspace without it still says "needs Jamf Protect".
    func testSchoolWithoutProtectListsNoProtectFacts() {
        let empty = ProtectDashboardService.Snapshot.empty
        func facts(school: Bool) -> FleetDeviceStore.Facts {
            var facts = FleetDeviceStore.Facts(source: .init(
                workspace: "w", demoMode: false, school: school, protect: false), stamps: [:])
            FleetDeviceStore.attachProtectFacts(
                &facts, protect: empty, correlation: { _ in ProtectProCorrelation() })
            return facts
        }
        XCTAssertTrue(facts(school: true).notCollected.isEmpty)
        XCTAssertEqual(facts(school: false).notCollected[.protectAgent],
                       .needsProduct("Jamf Protect"))
    }

    /// Absent Protect readings say why: no Jamf Protect in the workspace, or Protect with no
    /// collect yet. On disk, so the demo's own Protect data is not read.
    func testProtectAbsenceFollowsTheWorkspaceProducts() async throws {
        let profile = "fleetprotectprof"
        let write = try makeWorkspace(
            profile, computers: #"[{"id":"1","general":{"name":"Lab"}}]"#)
        let store = FleetDeviceStore()
        await store.load(workspace: profile, rules: rules(), demoMode: false, products: proOnly)
        XCTAssertEqual(store.devices.first?.readings[.protectConnection],
                       .notCollected(.needsProduct("Jamf Protect")))
        var withProtect = proOnly
        withProtect.products.insert(.protect)
        await store.load(workspace: profile, rules: rules(), demoMode: false, products: withProtect)
        XCTAssertEqual(store.devices.first?.readings[.protectConnection],
                       .notCollected(.neverCollected))
        XCTAssertEqual(store.notCollected[.protectAgent], .neverCollected)

        try write("{not json", "protect-computers", "20261101T060000")
        await store.load(workspace: profile, rules: rules(), demoMode: false, products: withProtect)
        XCTAssertEqual(store.notCollected[.protectAgent],
                       .unreadable("The Jamf Protect computer snapshot could not be read"))
    }

    /// A `data_dir` the path rules refuse reads nothing, not the default folder's Macs.
    func testARefusedDataFolderIsUnreadableNotEmpty() async throws {
        let profile = "fleetrefusedprof"
        _ = try makeWorkspace(profile, computers: #"[{"id":"1","general":{"name":"Lab"}}]"#)
        let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
        try "jamf_cli:\n  data_dir: \"/etc\"\n".write(
            to: workspace.appendingPathComponent("config.yaml"), atomically: true, encoding: .utf8)
        let store = FleetDeviceStore()
        await store.load(workspace: profile, rules: rules(), demoMode: false, products: proOnly)
        XCTAssertTrue(store.devices.isEmpty)
        guard case .unreadable = store.notCollected[.fileVault] else {
            return XCTFail("a folder that cannot be read is not a fleet with no Macs")
        }
    }

    /// Every Mac and mobile verdict is the existing function's, device by device.
    func testEveryVerdictIsTheExistingFunctions() async {
        let rule = StaleRule(days: 30)
        let now = DemoData.referenceDate
        let store = FleetDeviceStore()
        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: pro)
        let records = store.macRecords
        let macs = store.devices.filter { $0.source == .jamfProComputer }
        XCTAssertEqual(macs.count, records.count)
        let health = ManagementHealth(
            records: records, rule: rule, warningDays: 30, now: now,
            sections: DemoData.macSections, diskLevels: .defaults)
        for (record, device) in zip(records, macs) {
            XCTAssertEqual(device.reasons.contains(.contactGap),
                           record.contactGap(rule: rule, gapDays: 7, now: now) != nil, record.id)
            XCTAssertEqual(device.reasons.contains(.neverInventoried), record.neverInventoried)
            XCTAssertEqual(device.reasons.contains(.noJamfBinary), record.isBinaryMissing)
            let expected = Set(health.figures.filter { $0.value.records.contains {
                $0.id == record.id } }.map(\.key))
            XCTAssertEqual(Set(device.managementFindings), expected, record.id)
        }
        let mobile = store.devices.filter { $0.source == .jamfProMobile }
        XCTAssertFalse(mobile.isEmpty)
        for device in mobile {
            let stale = device.lastContact.map {
                MobileSummary.isStale(lastSeen: $0.date, staleDays: rule.days, now: now)
            } ?? false
            XCTAssertEqual(device.reasons.contains(.stale), stale, device.key)
        }
        XCTAssertTrue(mobile.contains { $0.reasons.contains { $0 != .stale } },
                      "the demo's mobile findings reach the reasons")
    }

    /// The change log's stale line is the Devices list's Stale reason, device by device, for
    /// Macs, mobile and School: both ask the one verdict (`StaleRule.isStale(_:binaryMissing:)`,
    /// `MobileSummary.isStale`, `SchoolFleetService.isStale`).
    func testTheChangeLogStaleVerdictIsTheDevicesListsStaleReason() async throws {
        let rule = StaleRule(days: 30)
        let now = DemoData.referenceDate
        let proStore = FleetDeviceStore()
        await proStore.load(workspace: "demo", rules: rules(), demoMode: true, products: pro)
        let macs = proStore.devices.filter { $0.source == .jamfProComputer }
        XCTAssertFalse(macs.isEmpty)
        for (record, device) in zip(proStore.macRecords, macs) {
            let inputs = DayStaleInputs.mac(
                FleetDeviceStore.judged(record).staleInputs, binaryMissing: record.isBinaryMissing)
            XCTAssertEqual(ChangeLogCompare.isStale(inputs, rule: rule, at: now),
                           device.reasons.contains(.stale), record.id)
        }
        let mobile = proStore.devices.filter { $0.source == .jamfProMobile }
        XCTAssertFalse(mobile.isEmpty)
        for device in mobile {
            let inputs = DayStaleInputs.mobile(lastSeen: device.lastContact?.date)
            XCTAssertEqual(ChangeLogCompare.isStale(inputs, rule: rule, at: now) ?? false,
                           device.reasons.contains(.stale), device.key)
        }
        let schoolStore = FleetDeviceStore()
        await schoolStore.load(workspace: "demo", rules: rules(), demoMode: true, products: school)
        let devices = schoolStore.devices
        let rows = DemoData.schoolSnapshot.devices
        XCTAssertEqual(devices.count, rows.count)
        for (row, device) in zip(rows, devices) {
            let verdict = ChangeLogCompare.isStale(
                .school(lastCheckin: row.lastCheckin), rule: rule, at: now) ?? false
            XCTAssertEqual(verdict, device.reasons.contains(.stale), row.id)
        }
        XCTAssertTrue(devices.contains { $0.reasons.contains(.stale) }
                      && devices.contains { !$0.reasons.contains(.stale) },
                      "the demo has both stale and fresh School devices")
    }

    /// The first load is held after its read until a second load, or a clear, has landed:
    /// the order a screen's quick rules changes can finish in.
    func testALoadThatLandsLateIsDropped() async throws {
        let store = FleetDeviceStore()
        let gate = LoadGate()
        store.beforeLanding = { await gate.pass() }
        let late = Task { await store.load(
            workspace: "demo", rules: rules(days: 1), demoMode: true, products: pro) }
        try await gate.waitUntilHeld()
        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: pro)
        let latest = store.devices
        XCTAssertFalse(latest.isEmpty)
        gate.release()
        await late.value
        XCTAssertEqual(store.devices, latest, "the earlier load does not overwrite the later")

        store.clear()
        let cleared = LoadGate()
        store.beforeLanding = { await cleared.pass() }
        let dropped = Task { await store.load(
            workspace: "demo", rules: rules(), demoMode: true, products: pro) }
        try await cleared.waitUntilHeld()
        store.clear()
        cleared.release()
        await dropped.value
        XCTAssertTrue(store.devices.isEmpty)
        XCTAssertEqual(store.state, .idle)
    }

    /// Each change filter keeps its own set, so two filters in one query both have to match.
    func testEachChangeFilterResolvesToItsOwnSet() async throws {
        let store = FleetDeviceStore()
        let joined = ChangeFilter(kind: .joined, currentStamp: "20261019T080000",
                                  baselineStamp: "20261012T080000")
        var left = joined
        left.kind = .left
        let unsettled = await store.resolve(DeviceQuery(predicates: [.change(joined)]))
        XCTAssertEqual(unsettled.changeKeys[joined], [], "no rules yet settles to nothing")

        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: pro)
        let records = store.macRecords
        let first = try XCTUnwrap(records.first)
        let last = try XCTUnwrap(records.last)
        store.resolveChange = { filter, _, _ in
            let record = filter == joined ? first : last
            return ChangeFilterResult(
                outcome: .macs([MacKey(jamfID: record.jamfID, serial: record.serial)]))
        }
        let inputs = await store.resolve(
            DeviceQuery(predicates: [.change(joined), .change(left)]))
        XCTAssertEqual(inputs.changeKeys[joined], [FleetDeviceConverters.key(mac: first)])
        XCTAssertEqual(inputs.changeKeys[left], [FleetDeviceConverters.key(mac: last)])
        XCTAssertNil(inputs.noPrestageKeys, "a set no predicate asks for stays absent")
    }

    func testResolveFillsTheChangedSetFromTheChangeLog() async {
        let store = FleetDeviceStore()
        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: pro)
        var asked: [(ChangeWindow, ChangeFact?)] = []
        store.resolveChangeLog = { window, fact in
            asked.append((window, fact))
            return ChangeLogMatch(
                keys: ["udid:a"], firstDay: [.jamfProComputer: "2026-11-02"])
        }
        let predicate = DevicePredicate.changed(.days7, .os)
        let inputs = await store.resolve(DeviceQuery(predicates: [.anyOf([predicate, predicate])]))
        XCTAssertEqual(inputs.changeLogMatches[predicate]?.keys, ["udid:a"])
        XCTAssertEqual(inputs.changeLogMatches[predicate]?.firstDay[.jamfProComputer], "2026-11-02")
        XCTAssertEqual(asked.count, 1, "one predicate, one question")
        XCTAssertNil(inputs.noPrestageKeys, "a set no predicate asks for stays absent")
        store.resolveChangeLog = nil
        let none = await store.resolve(DeviceQuery(predicates: [predicate]))
        XCTAssertEqual(none.changeLogMatches[predicate], ChangeLogMatch(),
                       "without a log the set is settled and empty")
    }

    func testClearDropsEverything() async {
        let store = FleetDeviceStore()
        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: pro)
        store.clear()
        XCTAssertTrue(store.devices.isEmpty)
        XCTAssertTrue(store.macRecords.isEmpty)
        XCTAssertEqual(store.state, .idle)
    }

    func testTheNoPrestageSetComesFromTheDemoSafetyNet() async {
        let store = FleetDeviceStore()
        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: pro)
        let stamps = EnrollmentSafetyNet.Stamps(devices: nil, scope: nil, computers: nil)
        let inputs = await store.resolve(DeviceQuery(predicates: [.noPrestage(stamps)]))
        let expected = Set(store.macRecords.filter { record in
            HardwareEncryption.serialKey(record.serial)
                .map(DemoData.safetyNet.noPrestageKeys.contains) ?? false
        }.map(FleetDeviceConverters.key(mac:)))
        XCTAssertEqual(inputs.noPrestageKeys, expected)
        XCTAssertTrue(inputs.changeKeys.isEmpty, "a set no predicate asks for stays absent")
    }

    /// A safety net that cannot be loaded is "not available", never an empty "no prestage" list.
    func testAnUnloadableSafetyNetIsUnavailableNotEmpty() async throws {
        let profile = "fleetnoprestage"
        _ = try makeWorkspace(profile, computers: #"[{"id":"1","name":"A","serial":"S1"}]"#)
        let store = FleetDeviceStore()
        await store.load(workspace: profile, rules: rules(), demoMode: false, products: proOnly)
        let stamps = EnrollmentSafetyNet.Stamps(devices: nil, scope: nil, computers: nil)
        let inputs = await store.resolve(DeviceQuery(predicates: [.noPrestage(stamps)]))
        XCTAssertTrue(inputs.noPrestageUnavailable)
        XCTAssertEqual(inputs.noPrestageKeys, [])

        let demo = FleetDeviceStore()
        await demo.load(workspace: "demo", rules: rules(), demoMode: true, products: pro)
        let judged = await demo.resolve(DeviceQuery(predicates: [.noPrestage(stamps)]))
        XCTAssertFalse(judged.noPrestageUnavailable)
    }

    /// A net that judged nothing is "not available" too, not "no Mac without a prestage": with
    /// the Mac inventory unread, or no prestage scope collected, the net answers nothing. The
    /// same workspace with both read is judged and available.
    func testANetThatDidNotJudgeIsUnavailableNotEmpty() async throws {
        let ade = ReportEngine.adeDevicesKind
        let stamp = GoldenFleetClock.stamp(Date().addingTimeInterval(-60))
        let stamps = EnrollmentSafetyNet.Stamps(devices: nil, scope: nil, computers: nil)
        let cases: [(computers: String, prestageScope: Bool, available: Bool)] = [
            (#"{"truncated"#, true, false),
            ("null", true, false),
            (#"[{"id":"1","name":"A","serial":"S1"}]"#, false, false),
            (#"[{"id":"1","name":"A","serial":"S1"}]"#, true, true)]
        for item in cases {
            let profile = "fleetnojudge"
            let write = try makeWorkspace(profile, computers: nil)
            try write(#"{"instances":1,"rows":[]}"#, ade, stamp)
            try write(item.computers, "computers", stamp)
            if item.prestageScope {
                try write(#"{"serialsByPrestageId":{}}"#, ReportEngine.prestageScopeKind, stamp)
            }
            try SiteScopeRecord(scope: .notApplicable, collectedAt: Date(), profile: "p")
                .save(stateDir: WorkspacePaths.dataDir(for: profile)
                    .appendingPathComponent("state", isDirectory: true))
            let store = FleetDeviceStore()
            await store.load(workspace: profile, rules: rules(), demoMode: false, products: proOnly)
            let inputs = await store.resolve(DeviceQuery(predicates: [.noPrestage(stamps)]))
            XCTAssertEqual(inputs.noPrestageUnavailable, !item.available, "\(item)")
            XCTAssertEqual(inputs.noPrestageKeys, [], "\(item)")
        }
    }

    /// A change link with no comparison to run says it could not be read, not "no Macs".
    func testAChangeFilterWithNoResolverIsUnreadableNotEmpty() async {
        let store = FleetDeviceStore()
        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: pro)
        let filter = ChangeFilter(
            kind: .joined, currentStamp: "20261102T060000", baselineStamp: "20261101T060000")
        let inputs = await store.resolve(DeviceQuery(predicates: [.change(filter)]))
        XCTAssertEqual(inputs.changeResults[filter]?.outcome, .unreadable(.readError))
        XCTAssertEqual(inputs.changeKeys[filter], [])
    }

    func testSkipReasonsMapToWhyAFactIsMissing() {
        XCTAssertEqual(FleetDeviceStore.reason(for: .platformOnly(authMethod: "oauth2")),
                       .needsPlatformAPI)
        XCTAssertEqual(FleetDeviceStore.reason(for: .notConfigured), .neverCollected)
        XCTAssertEqual(FleetDeviceStore.reason(for: .collectSkip), .turnedOff)
        XCTAssertEqual(FleetDeviceStore.reason(for: .notOptedIn), .turnedOff)
    }

    /// A change list keeps the Macs its keys name, by Jamf ID or serial: a Mac whose name is
    /// another's serial is not kept.
    func testAChangeListKeepsOnlyItsMacs() async throws {
        let profile = "fleetchangelist"
        _ = try makeWorkspace(profile, computers: """
            [{"id":"100","general":{"name":"A","serialNumber":"C0"}},
            {"id":"2","general":{"name":"B","serialNumber":"C2"}},
            {"id":"3","general":{"name":"C1","serialNumber":"C3"}},
            {"id":"4","general":{"name":"D","serialNumber":"C1"}},
            {"id":"5","general":{"name":"E","serialNumber":"C5"}}]
            """)
        let store = FleetDeviceStore()
        await store.load(workspace: profile, rules: rules(), demoMode: false, products: proOnly)
        let filter = ChangeFilter(
            kind: .joined, currentStamp: "20261102T060000", baselineStamp: "20261101T060000")
        let query = DeviceQuery(predicates: [.change(filter)])
        func serials(_ result: ChangeFilterResult?) async -> [String] {
            store.resolveChange = { _, _, _ in
                result ?? ChangeFilterResult(outcome: .macs([]))
            }
            let inputs = await store.resolve(query)
            return query.apply(to: store.devices, resolved: inputs).rows.compactMap(\.serial).sorted()
        }
        let keys = ChangeFilterResult(outcome: .macs([
            MacKey(jamfID: "100"), MacKey(serial: "c2"), MacKey(serial: "C1")]))
        let kept = await serials(keys)
        XCTAssertEqual(kept, ["C0", "C1", "C2"], "C3 is named C1 and is not kept")
        let left = await serials(ChangeFilterResult(outcome: .left([])))
        XCTAssertEqual(left, [])
        let gone = await serials(ChangeFilterResult(outcome: .fileGone))
        XCTAssertEqual(gone, [])
        let unreadable = await serials(ChangeFilterResult(outcome: .unreadable(.tooLarge)))
        XCTAssertEqual(unreadable, [])
        let inputs = await store.resolve(query)
        XCTAssertEqual(inputs.changeKeys[filter], [], "no key left, so no Mac")
    }

    /// Each School tile opens a list of the same devices the School snapshot counts for it.
    func testEachSchoolTileOpensItsSnapshotsDevices() async throws {
        let snapshot = DemoData.schoolSnapshot
        let now = DemoData.referenceDate
        let store = FleetDeviceStore()
        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: school)
        let values = SchoolTileValues.make(snapshot: snapshot, staleDays: 30, now: now)
        func ids(_ matching: (SchoolFleetService.Device) -> Bool) -> Set<String> {
            Set(snapshot.devices.filter(matching).map(\.id))
        }
        let expected: [SchoolDeviceFilter: Set<String>] = [
            .all: ids { _ in true }, .managed: ids { $0.isManaged == true },
            .supervised: ids { $0.isSupervised == true },
            .stale: ids { $0.isStale(atDays: 30, now: now) },
        ]
        for filter in SchoolDeviceFilter.allCases {
            let query = values.query(filter)
            let listed = query.apply(to: store.devices, resolved: .none)
            XCTAssertEqual(Set(listed.rows.map(\.sourceID)), expected[filter], filter.rawValue)
            if let shown = query.shown {
                XCTAssertEqual(shown.count, listed.total, "\(filter.rawValue): the tile's figure")
            }
        }
        XCTAssertLessThan(expected[.managed]?.count ?? 0, snapshot.devices.count)
        var search = values.query(.all)
        search.search = "ipad"
        XCTAssertEqual(
            Set(search.apply(to: store.devices, resolved: .none).rows.map(\.sourceID)),
            ids { [$0.name, $0.serial].contains { $0.lowercased().contains("ipad") } })
    }

    /// A list left open judges a profile that has expired since it was read when it is
    /// refreshed, or on a new day. A plain reload keeps the day it has, and check-in ages
    /// never move with it.
    func testARefreshedListJudgesExpiryAgain() async throws {
        let profile = "fleetexpiryclock"
        try writeExpiringMac(profile)
        let store = FleetDeviceStore()
        await store.load(workspace: profile, rules: rules(), demoMode: false, products: proOnly)
        let read = try XCTUnwrap(store.macGuidance(sourceID: "1")).now
        let age = store.devices.first?.staleAge
        let reads = store.factReads
        XCTAssertEqual(store.devices.first?.managementFindings, [.profileExpiringCheckingIn])

        await store.load(
            workspace: profile, rules: rules(), demoMode: false, products: proOnly,
            now: read.addingTimeInterval(1))
        XCTAssertEqual(store.macGuidance(sourceID: "1")?.now, read, "a reload keeps the day")

        let later = read.addingTimeInterval(7_200)
        await store.load(
            workspace: profile, rules: rules(), demoMode: false, products: proOnly,
            refresh: true, now: later)
        XCTAssertEqual(store.macGuidance(sourceID: "1")?.now, later)
        XCTAssertEqual(store.devices.first?.managementFindings, [.profileExpired])
        XCTAssertEqual(store.devices.first?.staleAge, age, "check-in ages do not move")
        XCTAssertEqual(store.factReads, reads, "no file is read again")

        let tomorrow = later.addingTimeInterval(2 * 86_400)
        await store.load(
            workspace: profile, rules: rules(), demoMode: false, products: proOnly, now: tomorrow)
        XCTAssertEqual(store.macGuidance(sourceID: "1")?.now, tomorrow, "a new day")
        XCTAssertEqual(store.factReads, reads)
    }

    /// A plain reload that overtakes a Refresh does not lose it.
    func testARefreshOvertakenByAReloadStillJudgesExpiryAgain() async throws {
        let profile = "fleetexpiryovertaken"
        try writeExpiringMac(profile)
        let store = FleetDeviceStore()
        await store.load(workspace: profile, rules: rules(), demoMode: false, products: proOnly)
        let read = try XCTUnwrap(store.macGuidance(sourceID: "1")).now
        let gate = LoadGate()
        store.beforeLanding = { await gate.pass() }
        let refreshed = Task { await store.load(
            workspace: profile, rules: rules(), demoMode: false, products: proOnly,
            refresh: true, now: read.addingTimeInterval(7_200)) }
        try await gate.waitUntilHeld()

        await store.load(
            workspace: profile, rules: rules(), demoMode: false, products: proOnly,
            now: read.addingTimeInterval(7_201))
        gate.release()
        await refreshed.value

        XCTAssertEqual(store.devices.first?.managementFindings, [.profileExpired])
    }

    /// A Mac that checked in yesterday, whose MDM profile runs out an hour from now.
    private func writeExpiringMac(_ profile: String) throws {
        let iso = ISO8601DateFormatter()
        let seen = iso.string(from: Date().addingTimeInterval(-86_400))
        let soon = iso.string(from: Date().addingTimeInterval(3_600))
        _ = try makeWorkspace(profile, computers: """
            [{"id":"1","general":{"name":"Lab","serialNumber":"C1","managed":true,\
            "lastCheckIn":"\(seen)","reportDate":"\(seen)",\
            "mdmProfileExpiration":"\(soon)","remoteManagement":{"managed":true}}}]
            """)
    }

    /// A changed certificate warning window reaches the Macs' management findings without a
    /// new read.
    func testAChangedCertWarningWindowReachesTheManagementFindings() async throws {
        let profile = "fleetcertwindow"
        // Expiry is judged today, so the profile's date is set from today.
        let soon = ISO8601DateFormatter().string(from: Date().addingTimeInterval(10 * 86_400))
        _ = try makeWorkspace(profile, computers: """
            [{"id":"1","general":{"name":"Lab","serialNumber":"C1","managed":true,\
            "lastCheckIn":"2026-10-31T06:00:00Z","reportDate":"2026-10-31T06:00:00Z",\
            "mdmProfileExpiration":"\(soon)","remoteManagement":{"managed":true}}}]
            """)
        let store = FleetDeviceStore()
        var wide = rules()
        wide.certWarningDays = 30
        await store.load(workspace: profile, rules: wide, demoMode: false, products: proOnly)
        let reads = store.factReads
        XCTAssertEqual(store.devices.first?.managementFindings, [.profileExpiringCheckingIn])
        var narrow = rules()
        narrow.certWarningDays = 5
        await store.load(workspace: profile, rules: narrow, demoMode: false, products: proOnly)
        XCTAssertEqual(store.factReads, reads, "a rules change reads no files")
        XCTAssertEqual(store.devices.first?.managementFindings, [])
    }

    // MARK: - Security layers

    private var layerProducts: EnvironmentProducts {
        var products = proOnly
        products.products.formUnion([.protect, .securityCloud])
        return products
    }

    /// Two Macs, the Security Cloud and Protect fixtures dated with the inventory, and the
    /// config text when a test sets one.
    private func layerWorkspace(
        _ profile: String, config: String? = nil
    ) throws -> (String, String, String) throws -> Void {
        let write = try makeWorkspace(profile, computers: """
            [{"id":"1","udid":"A1B2C3D4-0001-4AAA-8BBB-000000000001","general":{"name":"One"},\
            "hardware":{"serialNumber":"S1"}},{"id":"2","udid":"OTHER-UDID",\
            "general":{"name":"Two"},"hardware":{"serialNumber":"S2"}}]
            """)
        let risk = try String(
            contentsOf: TestFixtures.dir("security-cloud/risk-list.json"), encoding: .utf8)
        try write(risk, "security-risk", "20261101T060000")
        try writeProtect(write, stamp: "20261101T060000")
        if let config {
            let workspace = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
            try config.write(
                to: workspace.appendingPathComponent("config.yaml"), atomically: true,
                encoding: .utf8)
        }
        return write
    }

    private func writeProtect(
        _ write: (String, String, String) throws -> Void, stamp: String
    ) throws {
        try write(
            try String(
                contentsOf: TestFixtures.dir(
                    "jamf-cli-data/protect-computers/computers_happy.json"),
                encoding: .utf8),
            "protect-computers", stamp)
    }

    /// The Protect list dated 96 hours after the Mac inventory.
    private let protectNinetySixHoursLater = "20261105T060000"
    private let protectTwoHundredSixteenHoursLater = "20261110T060000"

    func testNilLimitIsResolvedFromConfigInsideTheLoad() async throws {
        let profile = "fleetlayerconfig"
        let write = try layerWorkspace(profile, config: "jamf_cli:\n  max_cache_age_hours: 48\n")
        try writeProtect(write, stamp: protectNinetySixHoursLater)
        let store = FleetDeviceStore()
        await store.load(
            workspace: profile, rules: rules(), demoMode: false, products: layerProducts)
        XCTAssertEqual(store.layerWithheld, [.protect: 48])
        XCTAssertEqual(store.devices.first?.layers[.protect],
                       .notCollected(.inventoryOlderThanSource(hours: 48)))

        await store.load(
            workspace: profile, rules: rules(), demoMode: false, products: layerProducts,
            maxCacheAgeHours: 168)
        XCTAssertEqual(store.layerWithheld, [:], "a limit passed in wins over the config")
    }

    func testLoadWithNoLimitJudgesAt168Hours() async throws {
        let profile = "fleetlayerdefault"
        let write = try layerWorkspace(profile)
        try writeProtect(write, stamp: protectNinetySixHoursLater)
        let store = FleetDeviceStore()
        await store.load(
            workspace: profile, rules: rules(), demoMode: false, products: layerProducts)
        XCTAssertEqual(store.layerWithheld, [:], "96 hours is inside 168")
        try writeProtect(write, stamp: protectTwoHundredSixteenHoursLater)
        await store.load(
            workspace: profile, rules: rules(), demoMode: false, products: layerProducts)
        XCTAssertEqual(store.layerWithheld, [.protect: 168])
    }

    func testJamfCliBlockWithNoLimitReads168NotZero() async throws {
        let profile = "fleetlayerblock"
        let write = try layerWorkspace(profile, config: "jamf_cli:\n  use_cached_data: true\n")
        try writeProtect(write, stamp: protectTwoHundredSixteenHoursLater)
        let store = FleetDeviceStore()
        await store.load(
            workspace: profile, rules: rules(), demoMode: false, products: layerProducts)
        XCTAssertEqual(store.layerWithheld, [.protect: 168],
                       "a missing limit is 168; read as 0 it would withhold nothing")
    }

    func testStampChangeAndRaisedLimitGiveANewRevision() async throws {
        let profile = "fleetlayerrevision"
        let write = try layerWorkspace(profile, config: "jamf_cli:\n  max_cache_age_hours: 48\n")
        try writeProtect(write, stamp: protectNinetySixHoursLater)
        let store = FleetDeviceStore()
        await store.load(
            workspace: profile, rules: rules(), demoMode: false, products: layerProducts)
        let first = (store.revision, store.factReads)
        XCTAssertEqual(store.layerWithheld, [.protect: 48])

        await store.load(
            workspace: profile, rules: rules(), demoMode: false, products: layerProducts,
            maxCacheAgeHours: 500)
        XCTAssertEqual(store.factReads, first.1 + 1, "a changed limit reads the facts again")
        XCTAssertGreaterThan(store.revision, first.0)
        XCTAssertEqual(store.layerWithheld, [:])

        let second = (store.revision, store.factReads)
        await store.load(
            workspace: profile, rules: rules(), demoMode: false, products: layerProducts,
            maxCacheAgeHours: 500)
        XCTAssertEqual(store.factReads, second.1, "nothing changed")
        XCTAssertEqual(store.revision, second.0)

        try writeProtect(write, stamp: protectTwoHundredSixteenHoursLater)
        await store.load(
            workspace: profile, rules: rules(), demoMode: false, products: layerProducts,
            maxCacheAgeHours: 500)
        XCTAssertEqual(store.factReads, second.1 + 1, "a new Protect file reads the facts again")
        XCTAssertGreaterThan(store.revision, second.0)
    }

    /// The Protect reader also takes a file flat in the data folder; the date is that file's.
    func testTheProtectDateIsTheFileItsReaderPicked() async throws {
        let profile = "fleetlayerflat"
        _ = try layerWorkspace(profile)
        let flat = try XCTUnwrap(ProfileService.workspaceURL(for: profile))
            .appendingPathComponent(
                "jamf-cli-data/protect-computers_\(protectNinetySixHoursLater).json")
        try TestFixtures.copyFile(
            TestFixtures.dir("jamf-cli-data/protect-computers/computers_happy.json"), to: flat)
        let store = FleetDeviceStore()
        await store.load(
            workspace: profile, rules: rules(), demoMode: false, products: layerProducts)
        XCTAssertEqual(store.layerDates[.protect], FileManager.snapshotDate(of: flat))
    }

    /// The Protect and Security Cloud headers are dated by these.
    func testAnUnreadLayerListDatesNothing() async throws {
        let profile = "fleetlayerunread"
        let write = try layerWorkspace(
            profile, config: "jamf_cli:\n  max_cache_age_hours: 500\n")
        try writeProtect(write, stamp: protectNinetySixHoursLater)
        let store = FleetDeviceStore()
        await store.load(
            workspace: profile, rules: rules(), demoMode: false, products: layerProducts)
        XCTAssertEqual(Set(store.layerDates.keys), [.protect, .securityCloud])
        try write("{", "protect-computers", protectTwoHundredSixteenHoursLater)
        try write("{", ReportEngine.securityRiskKind, protectTwoHundredSixteenHoursLater)
        await store.load(
            workspace: profile, rules: rules(), demoMode: false, products: layerProducts)
        XCTAssertEqual(store.layerDates, [:])
    }

    func testClearEmptiesTheNewMembers() async throws {
        let profile = "fleetlayerclear"
        let write = try layerWorkspace(profile, config: "jamf_cli:\n  max_cache_age_hours: 48\n")
        try writeProtect(write, stamp: protectNinetySixHoursLater)
        let store = FleetDeviceStore()
        await store.load(
            workspace: profile, rules: rules(), demoMode: false, products: layerProducts)
        XCTAssertNotNil(store.protectCorrelation)
        XCTAssertNotNil(store.securityCloudCorrelation)
        guard case .rows? = store.securityCloudRead else { return XCTFail("the risk list is read") }
        XCTAssertEqual(Set(store.layerDates.keys), [.protect, .securityCloud])
        XCTAssertEqual(store.layerWithheld, [.protect: 48])

        store.clear()
        XCTAssertNil(store.protectCorrelation)
        XCTAssertNil(store.securityCloudCorrelation)
        XCTAssertNil(store.securityCloudRead)
        XCTAssertEqual(store.layerDates, [:])
        XCTAssertEqual(store.layerWithheld, [:])
    }

    func testStoreSecurityCloudLayerEqualsLayerCorrelationsResult() async throws {
        let profile = "fleetlayerequal"
        _ = try layerWorkspace(profile)
        let store = FleetDeviceStore()
        await store.load(
            workspace: profile, rules: rules(), demoMode: false, products: layerProducts)
        guard case .rows(let rows)? = store.securityCloudRead else {
            return XCTFail("the risk list is read")
        }
        let correlations = FleetDeviceConverters.layerCorrelations(
            protect: store.protectCorrelation, securityRead: store.securityCloudRead,
            macRecords: store.macRecords, mobileUDIDs: [], school: false,
            withheld: store.layerWithheld, mobileUnreadable: false)
        var macs = store.macRecords.map {
            FleetDeviceConverters.device(
                mac: $0, collected: .distantPast, policy: .default, patchCollected: true)
        }
        FleetDeviceConverters.attachLayers(
            &macs, correlations: correlations,
            inputs: LayerInputs(
                present: [.protect, .securityCloud], unavailable: [:], securityRows: rows),
            recordOffset: 0)
        XCTAssertEqual(store.devices.map(\.layers), macs.map(\.layers))
        XCTAssertEqual(store.devices.map(\.securityCloud), macs.map(\.securityCloud))
        XCTAssertEqual(store.devices.first?.layers[.securityCloud], .record)
        XCTAssertEqual(store.devices.first?.securityCloud?.riskCategory, "HIGH")
        XCTAssertEqual(store.devices.last?.layers[.securityCloud], .noRecord)
    }

    // MARK: - An unreadable mobile list

    private func loadWithDamagedMobileFile(
        _ profile: String, kind: String
    ) async throws -> FleetDeviceStore {
        let write = try layerWorkspace(profile)
        try write("not json", kind, "20261101T060000")
        let store = FleetDeviceStore()
        await store.load(
            workspace: profile, rules: rules(), demoMode: false, products: layerProducts)
        return store
    }

    /// A mobile file on disk that cannot be read is not "no mobile devices": the Devices list
    /// says so and the Security Cloud match is not built over the Macs alone, which would read
    /// every iPhone and iPad row as unmatched. Either kind: the list, or the legacy inventory.
    func testAnUnreadableMobileListIsFlaggedAndHoldsNoSecurityCloudMatch() async throws {
        for (profile, kind) in [
            ("fleetmobilebadlist", MobileFleetService.deviceKind),
            ("fleetmobilebadlegacy", MobileFleetService.legacyInventoryKind),
        ] {
            let store = try await loadWithDamagedMobileFile(profile, kind: kind)
            let why = "The mobile device snapshot could not be read"
            XCTAssertEqual(store.unreadable[.jamfProMobile], why, kind)
            XCTAssertNil(store.securityCloudCorrelation, kind)
            XCTAssertEqual(
                store.devices.first?.layers[.securityCloud],
                .notCollected(.mobileSnapshotUnreadable), kind)
            let coverage = SecurityCoverage.compute(
                devices: store.devices, counted: [.securityCloud], inventory: .jamfPro,
                protect: nil, securityCloud: store.securityCloudCorrelation,
                withheld: store.layerWithheld, dates: SecurityCoverage.Dates(), layerHistory: [])
            XCTAssertEqual(
                SecurityCoverageText.leadText(try XCTUnwrap(coverage.macs)),
                "Not combined: the mobile device snapshot could not be read", kind)
        }
    }

    func testAReadableEmptyMobileFileKeepsTheSecurityCloudMatch() async throws {
        let profile = "fleetmobileempty"
        let write = try layerWorkspace(profile)
        try write("[]", MobileFleetService.legacyInventoryKind, "20261101T060000")
        let store = FleetDeviceStore()
        await store.load(
            workspace: profile, rules: rules(), demoMode: false, products: layerProducts)
        XCTAssertNil(store.unreadable[.jamfProMobile])
        XCTAssertNotNil(store.securityCloudCorrelation)
    }

    /// The demo's largest workspace has the risk list and both layers' dates, so the demo
    /// coverage row has its three dates and no layer is withheld (`DemoData+SecurityCloud`).
    func testDemoFactsCarrySecurityCloudReadAndBothLayerStamps() async throws {
        let source = FleetDeviceStore.Source(
            workspace: "demo", demoMode: true, school: false, protect: true, securityCloud: true)
        let facts = FleetDeviceStore.readFacts(source: source, stamps: [:])
        guard case .rows(let rows)? = facts.securityCloudRead else {
            return XCTFail("the demo reads its risk list")
        }
        XCTAssertEqual(rows, DemoData.securityRiskRows)
        XCTAssertEqual(facts.layerStamps,
                       [.protect: DemoData.referenceDate, .securityCloud: DemoData.referenceDate])
        XCTAssertEqual(facts.layerWithheld, [:])
        XCTAssertEqual(facts.mobileUDIDs.count, DemoData.mobileDeviceCount)
        XCTAssertNotNil(facts.securityCloud, "the Security Cloud match is built from the demo UDIDs")

        let store = FleetDeviceStore()
        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: pro)
        XCTAssertEqual(Set(store.layerDates.keys), [.protect, .securityCloud])
        XCTAssertEqual(store.layerWithheld, [:])
        let macs = store.devices.filter { $0.source == .jamfProComputer }
        XCTAssertTrue(macs.contains { $0.layers[.securityCloud] == .record })
        XCTAssertTrue(macs.contains { $0.layers[.securityCloud] == .noRecord })
        XCTAssertEqual(macs.first?.securityCloud?.riskCategory, "HIGH")
        let mobile = store.devices.filter { $0.source == .jamfProMobile }
        XCTAssertTrue(mobile.contains { $0.layers[.securityCloud] == .record })
        XCTAssertTrue(mobile.contains { $0.layers[.securityCloud] == .noRecord })
    }

    /// A demo workspace without the product has no Security Cloud layer at all.
    func testDemoWithoutSecurityCloudHasNoSecurityCloudLayer() async {
        let store = FleetDeviceStore()
        await store.load(workspace: "demo", rules: rules(), demoMode: true, products: proOnly)
        XCTAssertNil(store.securityCloudRead)
        XCTAssertTrue(store.devices.allSatisfy { $0.layers[.securityCloud] == nil })
    }

    /// An inventory row whose own fields name no model is judged with the list row of the same id
    /// (`MobileSummary.device(_:listRow:)`) on the Devices list, as the Health Audit card judges
    /// it: an Apple TV is tvOS there and on the card, not iOS.
    func testAMobileRowWithNoModelIsJudgedWithItsListRowAsTheCardDoes() throws {
        let rich = try MobileFleetService.inventoryRows(decoding: Data((
            #"[{"mobileDeviceId":"7","deviceType":"iOS","#
                + #""general":{"osVersion":"26.6.1","managed":true}}]"#).utf8))
        let list = try MobileFleetService.listRows(decoding: Data(
            #"[{"id":"7","hardware":{"modelIdentifier":"AppleTV14,1"}}]"#.utf8))
        let snapshot = MobileFleetService.Snapshot(
            isDetected: true, lightDevices: list, richDevices: rich,
            profiles: [], sourceFile: nil, snapshotDate: nil, inventoryCollected: true)
        let card = MobileSummary.device(rich[0], listRow: snapshot.lightDevicesByID["7"])
        XCTAssertEqual(card.platform, "tvOS", "set up: the card reads the list row")

        let shown = FleetDeviceStore.mobileDevices(
            snapshot, collected: Date(timeIntervalSince1970: 1_800_000_000), sites: [:])
        XCTAssertEqual(shown.map { $0.device.platform }, [DevicePlatform.tvOS])
    }

    /// A repeated UDID: the change log counts the repeats before `unique` suffixes them, and the
    /// device list still shows each one, the second as `#2`.
    func testMobileDevicesBeforeUniqueKeepsRepeatedKeys() async throws {
        let fixture = TestFixtures.dir(
            "jamf-cli-data/mobile-device-inventory-details/mobile-device-inventory-details.json")
        let all = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: fixture)) as? [[String: Any]])
        let first = try XCTUnwrap(all.first { ($0["general"] as? [String: Any])?["udid"] != nil })
        let udid = try XCTUnwrap((first["general"] as? [String: Any])?["udid"] as? String)
        let rows = [first, first]
        let json = String(decoding: try JSONSerialization.data(withJSONObject: rows), as: UTF8.self)
        let snapshot = MobileFleetService.Snapshot(
            isDetected: true, lightDevices: [],
            richDevices: try MobileFleetService.inventoryRows(decoding: Data(json.utf8)),
            profiles: [], sourceFile: nil, snapshotDate: nil, inventoryCollected: true)

        let before = FleetDeviceStore.mobileDevices(
            snapshot, collected: Date(timeIntervalSince1970: 1_800_000_000), sites: [:])
        let key = "udid:\(udid.lowercased())"
        XCTAssertEqual(before.map(\.device.key), [key, key])
        XCTAssertNotNil(before.first?.findings)

        let profile = "fleetmobilerepeat"
        let write = try makeWorkspace(profile, computers: "[]")
        try write(json, MobileFleetService.legacyInventoryKind, "20261101T060000")
        let store = FleetDeviceStore()
        await store.load(workspace: profile, rules: rules(), demoMode: false, products: proOnly)
        XCTAssertEqual(
            store.devices.filter { $0.source == .jamfProMobile }.map(\.key).sorted(),
            [key, key + "#2"])
    }

    /// A results file that cannot be read, or is cut off and so lacks some Macs: no score counts
    /// the agent from it, and the lists say so; the next whole file brings it back.
    func testACutOffResultsFileLeavesTheAgentOutOfTheScoreAndSaysSo() async throws {
        let profile = "fleetstorecut"
        let write = try makeWorkspace(profile, computers: #"[{"id":"1","general":{"name":"Lab"}}]"#)
        try write(#"[{"computer_id":"1","ea_name":"EDR","value":"No"},{"computer_id":"2","ea_na"#,
                  "ea-results", "20261101T060000")
        let store = FleetDeviceStore()
        for (index, results) in [nil, #"[{"computer_id":"1","ea_na"#, "5"].enumerated() {
            if let results {
                try write(results, "ea-results", "20261101T06000\(index)")
            }
            XCTAssertNil(RiskScoringService.agentStatusLookup(profile: profile, eaColumn: "EDR"))
            await store.load(workspace: profile, rules: rules(agent: "EDR"), demoMode: false,
                             products: proOnly)
            XCTAssertEqual(
                store.readWarnings.filter { $0.contains("could not be read") }.count, 1,
                "\(index): \(store.readWarnings)")
        }

        try write(#"[{"computer_id":"1","ea_name":"EDR","value":"No"}]"#, "ea-results",
                  "20261102T060000")
        await store.load(workspace: profile, rules: rules(agent: "EDR"), demoMode: false,
                         products: proOnly)
        XCTAssertEqual(store.readWarnings.filter { $0.contains("could not be read") }, [])
    }
}

/// Holds the first load that reaches it until `release()`; later loads pass straight through.
@MainActor
private final class LoadGate {
    private var held: CheckedContinuation<Void, Never>?
    private let reached = TestFlag()
    private var calls = 0

    func pass() async {
        calls += 1
        guard calls == 1 else { return }
        await withCheckedContinuation { continuation in
            held = continuation
            reached.set()
        }
    }

    /// Throws when no load reaches the gate within `limit`, so a load that never gets here fails
    /// the test instead of hanging it.
    func waitUntilHeld(limit: Duration = .seconds(30)) async throws {
        try await reached.wait(limit: limit)
    }

    func release() {
        held?.resume()
        held = nil
    }
}
