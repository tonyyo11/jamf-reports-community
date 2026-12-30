import XCTest
@testable import JamfReports

/// The Config screen's "Keep what the app could read" for the sections other screens write.
@MainActor
final class ConfigKeepReadableTests: XCTestCase {
    private typealias Case = (typed: String, names: [String], kept: String)

    /// The section as typed, what the confirmation names, and the section afterwards.
    private static let cases: [Case] = [
        ("notify:\n  enabled: true\n  url: https://h/x\n  heartbeat: maybe\n", ["notify.heartbeat"],
         "notify:\n  enabled: true\n  url: \"https://h/x\"\n"),
        // The loader names one value at a time; the confirmation names each.
        ("notify:\n  enabled: maybe\n  heartbeat: maybe\n  provider: pager\n  detail: full\n",
         ["notify.heartbeat", "notify.provider", "notify.enabled"], "notify:\n  detail: full\n"),
        ("notify:\n  enabled: true\n  url https://h/x\n", ["notify.url"],
         "notify:\n  enabled: true\n"),
        ("ai:\n  enabled: true\n  tier: privat\n", ["ai.tier"], "ai:\n  enabled: true\n"),
        ("html:\n  sections: [a, b\n  with_workbook: false\n", ["html.sections"],
         "html:\n  with_workbook: false\n"),
        ("charts:\n  save_png: true\n  words\n  story: loud\n", ["line 3", "charts.story"],
         "charts:\n  save_png: true\n"),
        ("display:\n  percent_decimals: 7\n", ["display.percent_decimals"], ""),
        ("profiles:\n  jamf_pro: main\n  protect pr\n", ["profiles.protect"],
         "profiles:\n  jamf_pro: main\n"),
        ("protect:\n  enabled: true\n  backup_on_synced_storage: maybe\n",
         ["protect.backup_on_synced_storage"], "protect:\n  enabled: true\n"),
        ("school_cli:\n  enabled: true\n  words\n", ["line 3"],
         "school_cli:\n  enabled: true\n"),
        ("security_policy:\n  words\n  weights:\n    filevault: 5\n", ["line 2"],
         "security_policy:\n  weights:\n    filevault: 5\n"),
        ("html:\n  # the summary\n  with_workbook: true\n  words\n", ["line 4"],
         "html:\n  with_workbook: true\n"),
        ("backup\n  keep: 5\n", ["backup"], ""),
        ("backup: yes\n", ["backup"], ""),
    ]
    private static let above = "thresholds:\n  stale_device_days: 45 # ours\n"
        + "mystuff:\n  a: [1,\n   2]\n"
    private static let below = "# below\noutput:\n  output_dir: Reports\n  words\n"

    func testKeepRemovesWhatItNamedAndNothingElse() async throws {
        for (typed, names, kept) in Self.cases {
            let whole = Self.above + typed + Self.below
            let (store, config) = try await makeStore(whole)
            let section = try XCTUnwrap(store.heldSections().first, typed)
            let shift = Self.above.components(separatedBy: "\n").count - 1
            XCTAssertEqual(section.keys, names.map { name in
                guard name.hasPrefix("line "), let line = Int(name.dropFirst(5))
                else { return name }
                return "line \(line + shift)"
            }, typed)

            // What the confirmation says of the rest: nothing stays, or comments go.
            XCTAssertEqual(section.readsNothing, kept.isEmpty, typed)
            XCTAssertEqual(section.hasComment, typed.contains("#"), typed)

            let report = try await store.keepReadable(in: section.block)

            let text = try String(contentsOf: config, encoding: .utf8)
            XCTAssertTrue(text.hasPrefix(Self.above), "\(typed)\n→ \(text)")
            XCTAssertTrue(text.hasSuffix(Self.below), "\(typed)\n→ \(text)")
            XCTAssertEqual(
                String(text.dropFirst(Self.above.count).dropLast(Self.below.count)), kept, typed)
            XCTAssertEqual(store.heldSections(), [], typed)
            let notice = try XCTUnwrap(ConfigView.saveNotice(changedOnDisk: false, report: report))
            XCTAssertEqual(notice.title, "Saved with notes", typed)
            // `below` holds an unread line too, and a write says so first.
            XCTAssertTrue(notice.lines[0].hasSuffix("output was left as typed. The Config screen "
                + "can replace it."), notice.lines[0])
            XCTAssertEqual(notice.lines.dropFirst().first, """
                \(section.block) now holds only what the app could read. A copy of the file as it \
                was is at \(report.backupName ?? "").
                """, typed)
            XCTAssertEqual(
                notice.lines.dropFirst(2).map { $0.hasPrefix("The copy leaves out the webhook URL") },
                typed.contains("https://") ? [true] : [], "\(typed)\n\(notice.lines)")
            let copy = config.deletingLastPathComponent()
                .appendingPathComponent(try XCTUnwrap(report.backupName, typed))
            // The copy leaves out web addresses, and nothing else.
            let copied = Set(try String(contentsOf: copy, encoding: .utf8)
                .components(separatedBy: "\n"))
            for line in whole.components(separatedBy: "\n") where !line.contains("https://") {
                XCTAssertTrue(copied.contains(line), "\(line) is not in the copy of \(typed)")
            }
        }
    }

    /// Whatever was typed: a setting that goes was named, the rest of the file is as it was, and
    /// the section can be written again. The seed is fixed.
    func testKeepOverGeneratedSections() throws {
        let lines = [
            "  enabled: true", "  enabled: maybe", "  heartbeat: true", "  heartbeat: maybe",
            "  detail: full", "  detail: [a,", "   b]", "\t- tabbed", "  words", "  url https://h/x",
            "  provider: teams", "  provider: \"pag", "    deep: 1", "  mine:", "    - a", "  - b",
            "# note", "", "  with_workbook: false", "  sections: {a: b}", "  jamf_pro: main",
            "  protect: 5", "  pro_on_synced_storage: yes", "  percent_decimals: 1", "https://h/y",
            "  weights:", "    filevault: x", "  detail: summary",
        ]
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-keep-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("ws", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let config = folder.appendingPathComponent("config.yaml")
        var seed: UInt64 = 20_261_230
        func next(_ count: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(count))
        }
        var tried = 0
        for _ in 0..<1_500 {
            let block = ConfigService.keepBlocks[next(ConfigService.keepBlocks.count)]
            let body = (0...next(6)).map { _ in lines[next(lines.count)] }
            let header = next(8) == 0 ? block : block + ":"
            let whole = Self.above + ([header] + body).joined(separator: "\n") + "\n" + Self.below
            guard let document = try? YAMLCodec.decode(whole),
                  let held = ConfigService.heldForWriting(block, in: document) else { continue }
            tried += 1
            try whole.write(to: config, atomically: true, encoding: .utf8)
            var stamp = ConfigFileStamp.of(config)
            stamp.digest = ConfigFileStamp.digest(whole)
            let saved = try ConfigService.keepReadable(
                in: block, profile: "ws", workspaceRoot: root, ifUnchangedSince: stamp)

            XCTAssertTrue(saved.encoded.hasPrefix(Self.above), "\(whole)\n→ \(saved.encoded)")
            XCTAssertTrue(saved.encoded.hasSuffix(Self.below), "\(whole)\n→ \(saved.encoded)")
            XCTAssertNil(
                ConfigService.heldForWriting(block, in: saved.document),
                "\(whole)\n→ \(saved.encoded)")
            guard !held.isWhole else { continue }
            let before = document.root.mapping?.value(for: block)?.mapping
            let after = saved.document.root.mapping?.value(for: block)?.mapping
            for key in Set(before?.entries.map(\.key) ?? [])
            where after?.value(for: key) != before?.value(for: key) {
                // `url https://h/x` reads as the key `url https`, and is named by its first word.
                let name = key.components(separatedBy: " ")[0]
                XCTAssertTrue(
                    held.keys.contains { $0.hasPrefix("\(block).\(name)") },
                    "\(key) went unnamed: \(held.keys)\n\(whole)\n→ \(saved.encoded)")
            }
        }
        XCTAssertGreaterThan(tried, 700)
    }

    /// An earlier copy of a section is not in use, and does not come into use.
    func testKeepLeavesAnEarlierCopyOutOfUse() async throws {
        let earlier = "backup:\n  pro_on_synced_storage: true\n"
        let (store, config) = try await makeStore(earlier + "backup: maybe\n")
        _ = try await store.keepReadable(in: "backup")
        let text = try String(contentsOf: config, encoding: .utf8)
        XCTAssertTrue(text.hasPrefix(earlier), text)
        XCTAssertEqual(
            try YAMLCodec.decode(text).root.mapping?.value(for: "backup"), .scalar(.null), text)
        XCTAssertEqual(store.heldSections(), [])
    }

    /// Another Mac writes the file between a Keep's write and its reload.
    func testASaveAfterAKeepIsRefusedWhenAnotherMacWroteInBetween() async throws {
        let (store, config) = try await makeStore(
            Self.above + "notify:\n  heartbeat: maybe\n  detail: full\n")
        store.readConfigSources = { name in
            if let text = try? String(contentsOf: config, encoding: .utf8) {
                try? text.replacingOccurrences(of: "days: 45", with: "days: 14")
                    .write(to: config, atomically: true, encoding: .utf8)
            }
            return WorkspaceConfigRead.read(profile: name)
        }

        _ = try await store.keepReadable(in: "notify")
        let theirs = try String(contentsOf: config, encoding: .utf8)
        XCTAssertTrue(theirs.contains("stale_device_days: 14"), theirs)

        do {
            try await store.saveConfig()
            XCTFail("saved over the other Mac's change")
        } catch ConfigService.ConfigError.changedOnDisk {}
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), theirs)
    }

    func testKeepWritesNoEditOfTheScreenAndLeavesItThere() async throws {
        let (store, config) = try await makeStore(
            Self.above + "notify:\n  heartbeat: maybe\n  detail: full\n")
        store.configState.staleDeviceDays = "60"

        let report = try await store.keepReadable(in: "notify")

        let notice = try XCTUnwrap(ConfigView.saveNotice(changedOnDisk: false, report: report))
        XCTAssertEqual(notice.title, "Partly saved")
        XCTAssertEqual(
            notice.lines.last, "Your other changes on this screen are not saved yet.")
        XCTAssertTrue(try String(contentsOf: config, encoding: .utf8).hasPrefix(Self.above))
        XCTAssertEqual(store.configState.staleDeviceDays, "60")
        XCTAssertTrue(store.hasUnsavedChanges)
        // The next Save is not refused as a change on disk.
        try await store.saveConfig()
        XCTAssertTrue(try String(contentsOf: config, encoding: .utf8)
            .contains("stale_device_days: 60"))
    }

    /// The same for a Replace, which writes one block as the screen shows it.
    func testAReplaceSaysWhatElseOnTheScreenIsNotSaved() async throws {
        let (store, _) = try await makeStore("devices:\n  words\n" + Self.above)
        store.configState.excludeUnmanaged = true
        let alone = try await store.saveConfig(replacing: "devices")
        XCTAssertEqual(
            ConfigView.saveNotice(changedOnDisk: false, report: alone)?.title, "Saved with notes")

        let (other, _) = try await makeStore("devices:\n  words\n" + Self.above)
        other.configState.staleDeviceDays = "60"
        let report = try await other.saveConfig(replacing: "devices")
        let notice = try XCTUnwrap(ConfigView.saveNotice(changedOnDisk: false, report: report))
        XCTAssertEqual(notice.title, "Partly saved")
        XCTAssertEqual(
            notice.lines.last, "Your other changes on this screen are not saved yet.")
        XCTAssertTrue(other.hasUnsavedChanges)
    }

    /// A save on another card moves lines; the confirmation numbers them as the file has them.
    func testTheNamesFollowASaveOfAnotherSection() async throws {
        let (store, _) = try await makeStore(
            "security_policy:\n  controls:\n    sip: fail\nschool_cli:\n  words\n")
        XCTAssertEqual(store.heldSections().map(\.keys), [["line 5"]])
        try store.saveSecurityLevel(.warning, for: .gatekeeper)
        XCTAssertEqual(store.heldSections().map(\.keys), [["line 6"]])
        let report = try await store.keepReadable(in: "school_cli")
        XCTAssertEqual(report.keptReadable, "school_cli")
        XCTAssertEqual(store.heldSections(), [])
        XCTAssertEqual(store.securityPolicy.gatekeeper, .warning, "the level stays")
    }

    func testKeepIsRefusedOnAFileChangedSinceItWasRead() async throws {
        let (store, config) = try await makeStore("notify:\n  heartbeat: maybe\n")
        let now = "notify:\n  heartbeat: true\n"
        try now.write(to: config, atomically: true, encoding: .utf8)
        do {
            _ = try await store.keepReadable(in: "notify")
            XCTFail("wrote over a newer file")
        } catch ConfigService.ConfigError.changedOnDisk {}
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), now)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(
            atPath: config.deletingLastPathComponent().path), ["config.yaml"])
    }

    func testTheConfirmationSaysWhatGoes() {
        let login = "A login on a line that goes is not in use now and will not be used later"
        let some = ConfigView.keepText(ConfigHeldBlock(
            block: "profiles", keys: ["profiles.protect", "line 9"], hasComment: true))
        XCTAssertTrue(some.contains("could not read: profiles.protect, line 9."), some)
        XCTAssertTrue(some.contains("Everything else in profiles stays."), some)
        XCTAssertTrue(some.contains("Comments in profiles are not kept."), some)
        XCTAssertTrue(some.contains(login), some)
        let none = ConfigView.keepText(
            ConfigHeldBlock(block: "backup", keys: ["backup"], readsNothing: true))
        XCTAssertTrue(none.contains("the whole section is removed"), none)
        XCTAssertFalse(none.contains("stays") || none.contains(login), none)
    }

    /// Each section has one way out on the Config screen, and a refusal names it.
    func testEveryRefusalNamesItsWayOut() {
        XCTAssertTrue(Set(ConfigService.keepBlocks).isDisjoint(with: ConfigService.screenBlocks))
        for block in ConfigService.keepBlocks {
            XCTAssertTrue(ConfigHeldBlock(block: block, keys: [block]).note
                .hasSuffix("Open Config to fix it."), block)
        }
        for block in ConfigService.screenBlocks {
            XCTAssertTrue(ConfigHeldBlock(block: block, keys: [block]).note
                .hasSuffix("The Config screen can replace it."), block)
        }
    }

    private func makeStore(_ yaml: String) async throws -> (store: WorkspaceStore, config: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-keep-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("keep-acme", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let config = folder.appendingPathComponent("config.yaml")
        try yaml.write(to: config, atomically: true, encoding: .utf8)
        let previousRoot = ProcessInfo.processInfo.environment["JRC_TEST_WORKSPACES_ROOT"]
        let sentinel = AppSupport.defaults.string(forKey: WorkspaceMigration.sentinelKey)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            if let previousRoot {
                setenv("JRC_TEST_WORKSPACES_ROOT", previousRoot, 1)
            } else {
                unsetenv("JRC_TEST_WORKSPACES_ROOT")
            }
            AppSupport.defaults.set(sentinel, forKey: WorkspaceMigration.sentinelKey)
            try? FileManager.default.removeItem(at: root)
        }
        let store = WorkspaceStore(
            demoMode: false, tickerRegistrar: StubTickerRegistrar(),
            discoverProfiles: { [] }, jamfCLIInstallation: { nil })
        store.profile = "keep-acme"
        try await store.loadConfig()
        return (store, config)
    }
}
