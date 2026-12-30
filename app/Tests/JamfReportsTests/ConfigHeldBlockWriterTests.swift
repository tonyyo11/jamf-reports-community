import XCTest
@testable import JamfReports

/// The other ways config.yaml is written: a file that changed under a save, a number typed on the
/// screen, the scoped writers, and the copy made before a write.
extension ConfigHeldBlockTests {
    /// Another Mac's text of the same size and date passes the stamp check, not the digest.
    func testTextThatChangedUnderTheSameDateAndSizeIsRefused() throws {
        let (root, url) = try workspace("thresholds:\n  stale_device_days: 45\n")
        let loaded = try ConfigService.load(profile: Self.profile, workspaceRoot: root)
        let date = try XCTUnwrap(loaded.stamp.modified)
        let theirs = "thresholds:\n  stale_device_days: 61\n"
        try theirs.write(to: url, atomically: false, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
        XCTAssertThrowsError(try ConfigService.save(
            profile: Self.profile, state: loaded.state, existingDocument: loaded.document,
            workspaceRoot: root, ifUnchangedSince: loaded.stamp)) {
            guard case ConfigService.ConfigError.changedOnDisk = $0 else { return XCTFail("\($0)") }
        }
        XCTAssertEqual(try read(url), theirs)
    }

    func testANumberFieldOfAnExtensionAttributeIsChecked() throws {
        let (root, url) = try workspace(Self.attribute + "    type: percentage\n")
        let before = try read(url)
        XCTAssertThrowsError(try save(root) { $0.customEAs[0].warningThreshold = "80%" }) {
            guard case ConfigService.ConfigError.notAWholeNumber(let key, let value) = $0
            else { return XCTFail("\($0)") }
            XCTAssertEqual(key, "custom_eas[0].warning_threshold")
            XCTAssertEqual(value, "80%")
        }
        XCTAssertEqual(try read(url), before)
        XCTAssertNoThrow(try save(root) {
            $0.customEAs[0].type = "text"
            $0.customEAs[0].warningThreshold = "80%"
        }, "a text attribute writes no threshold")
    }

    // MARK: The scoped writers

    /// A writer's edit to `key` of `block`.
    private func write(
        _ block: String, _ key: String, _ value: YAMLCodec.YAMLValue, in root: URL
    ) throws -> ConfigSaveReport {
        try ConfigService.saveBlock(
            key: block, profile: Self.profile, workspaceRoot: root) { root in
            var settings = root.value(for: block)?.mapping ?? .init(entries: [])
            settings.set(key, value: value)
            root.set(block, value: .mapping(settings))
        }.report
    }

    /// Each writer's block with something the app did not read, the key written, and the names.
    private static let held: [(typed: String, key: String, names: [String])] = [
        ("charts:\n  save_png: true\n  words\n", "save_png", ["line 3"]),
        ("charts:\n  story: loud\n", "save_png", ["charts.story"]),
        ("charts:\n  palette: [a]\n", "save_png", ["charts.palette"]),
        ("charts: true\n", "save_png", ["charts"]),
        ("charts\n  save_png: true\n", "save_png", ["charts"]),
        ("html:\n  with_workbook: maybe\n", "track_history", ["html.with_workbook"]),
        ("html:\n  track_history true\n", "with_workbook", ["html.track_history"]),
        ("display:\n  percent_decimals: [1]\n", "percent_decimals",
         ["display.percent_decimals"]),
        ("notify:\n  detail: [a, b]\n", "enabled", ["notify.detail"]),
        ("notify:\n  provider: pager\n", "enabled", ["notify.provider"]),
        ("notify:\n  heartbeat: daily\n", "enabled", ["notify.heartbeat"]),
        ("notify:\n  enabled: maybe\n", "detail", ["notify.enabled"]),
        ("ai:\n  tier: clever\n", "enabled", ["ai.tier"]),
        ("ai:\n  reasoning_level: hard\n", "enabled", ["ai.reasoning_level"]),
        ("backup:\n  pro_on_synced_storage: maybe\n", "keep", ["backup.pro_on_synced_storage"]),
        ("backup: yes\n", "pro_on_synced_storage", ["backup"]),
        ("protect:\n  backup_on_synced_storage: often\n", "enabled",
         ["protect.backup_on_synced_storage"]),
        ("jamf_cli:\n  use_cached_data: maybe\n", "profile", ["jamf_cli.use_cached_data"]),
        ("jamf_cli:\n\tcollect_skip: [a]\n", "profile", ["jamf_cli.collect_skip"]),
        ("security_policy:\n  controls:\n    sip: warn\n  words\n", "edr_agent", ["line 4"]),
        ("profiles:\n  jamf_pro: main\n\tprotect: pr\n", "pro", ["line 3"]),
        ("profiles:\n  platform other\n  pro: main\n", "pro", ["profiles.platform"]),
    ]

    func testEveryWriterLeavesABlockItCouldNotReadAsTyped() throws {
        for (typed, key, names) in Self.held {
            for ending in ["\n", "\r\n"] {
                let after = typed.hasPrefix("html") ? "exceptions: []\n" : Self.after
                let text = (typed + after).replacingOccurrences(of: "\n", with: ending)
                let (root, url) = try workspace(text)
                let block = String(typed.prefix { $0 != ":" && $0 != "\n" })
                let value = YAMLCodec.YAMLValue.scalar(.bool(false))
                XCTAssertThrowsError(try write(block, key, value, in: root), typed) {
                    guard case ConfigService.ConfigError.heldBlock(let held) = $0 else {
                        return XCTFail("\(typed): \($0)")
                    }
                    XCTAssertEqual(held.keys, names, typed)
                    let note = $0.localizedDescription
                    XCTAssertTrue(note.contains("\(block) was left as typed"), note)
                    XCTAssertEqual(
                        note.contains("Config screen"),
                        ConfigService.screenBlocks.contains(block) || held.tabLine != nil)
                }
                XCTAssertEqual(try read(url), text)
                XCTAssertEqual(try copies(url), [])
            }
        }
    }

    /// An edit that sets what the file holds is no write, so a held block does not refuse it.
    func testAnEditThatChangesNothingIsNotRefused() throws {
        let typed = "charts:\n  save_png: true\n  words\n"
        let (root, url) = try workspace(typed)
        XCTAssertNoThrow(try write("charts", "save_png", .scalar(.bool(true)), in: root))
        XCTAssertEqual(try read(url), typed)
    }

    /// What each writer takes: known words in any case, an unknown key, a repeated key, a tier the
    /// app once wrote.
    func testAWriterTakesABlockItReads() throws {
        for (typed, key) in [
            ("charts:\n  story: Plain\n  palette: color-blind-safe\n  mine: 1\n", "save_png"),
            ("notify:\n  provider: Slack\n  detail: minimal\n  heartbeat: true\n", "enabled"),
            ("ai:\n  tier: pcc\n  reasoning_level: deep\n", "enabled"),
            ("html:\n  track_history: false\n  track_history: true\n", "with_workbook"),
            ("output:\n  allow_absolute_paths: yes\n  keep_latest_runs: 80%\n", "csv_folder"),
            ("security_policy:\n  controls:\n    sip: warn\n  mine: 1\n",
             "filevault_off_hardware_encrypted"),
        ] {
            let (root, _) = try workspace(typed)
            let block = String(typed.prefix { $0 != ":" })
            XCTAssertNoThrow(try write(block, key, .scalar(.bool(true)), in: root), typed)
        }
    }

    /// A log is shared: it names the app's own keys and line numbers, not the file's words.
    func testALogNamesNoWordFromTheFile() throws {
        let (root, _) = try workspace(
            "jamf_cli:\n  mine: |\n    x\n  use_cached_data: maybe\nmystuff\n  a: 1\n")
        XCTAssertThrowsError(try write("jamf_cli", "profile", .scalar(.string("A")), in: root)) {
            let error = $0
            XCTAssertTrue(error.localizedDescription.contains("jamf_cli.mine"), "\(error)")
            XCTAssertTrue(error.localizedDescription.contains("lines 5 to 6, from \"mystuff\""))
            let logged = Localization.english { error.localizedDescription }
            XCTAssertEqual(logged, """
                Keys in config.yaml the app could not read: jamf_cli.use_cached_data, line 2, \
                lines 5 to 6. jamf_cli was left as typed and nothing was written.
                """)
        }
    }

    /// Customize writes three blocks: one that is held refuses them all, before the first write.
    func testCustomizeWritesNoneOfItsBlocksWhenOneIsHeld() throws {
        let typed = "charts:\n  save_png: false\nhtml:\n  with_workbook: maybe\n"
        let (root, url) = try workspace(typed)
        let charts: (inout YAMLCodec.YAMLMapping) -> Void = {
            ChartsConfigWriter.apply(.defaults, to: &$0)
        }
        XCTAssertThrowsError(try ConfigService.requireNoneHeld([
            ("charts", charts),
            ("html", { HTMLReportConfigWriter.apply(withWorkbook: true, to: &$0) }),
        ], profile: Self.profile, workspaceRoot: root))
        XCTAssertNoThrow(try ConfigService.requireNoneHeld(
            [("charts", charts)], profile: Self.profile, workspaceRoot: root))
        XCTAssertEqual(try read(url), typed)
    }

    // MARK: The copy

    func testACopyOfABlockThatWasNotReadLeavesTheAddressOut() throws {
        let address = "https://tsa.example.com/abc123"
        for typed in [
            "output: {timestamp_authority: \(address),\n  keep_latest_runs: 5}\n",
            "output: {timestamp_authority:\n\(address)}\n",
            "output:\n  - timestamp_authority: \(address)\n",
            "output:\n  timestamp_authority:\n\(address)\n",
            "output:\n  timestamp_authority:  # note\n\n\(address)\n",
            "notify:\n  url:\n\(address)\n",
            "notify:\n  url:\n\"\(address)\"\n",
            "notify:\n  url:\n    \(address)\n",
            "output:\n\ttimestamp_authority: \(address)\n",
            "output:\n  timestamp_authority: |\n    \(address)\n",
            "output:\n  timestamp_authority: [\(address)]\n",
            "notify: {url: \(address),\n  enabled: true}\n",
            "notify:\n\turl: \(address)\n",
        ] {
            let (root, url) = try workspace(
                typed + "thresholds:\n  # note\n  stale_device_days: 9\n")
            let report = try save(root).report
            let copy = try XCTUnwrap(report.backupName)
            let text = try read(url.deletingLastPathComponent().appendingPathComponent(copy))
            XCTAssertFalse(text.contains("abc123"), text)
            XCTAssertEqual(
                report.backupOmitted,
                [typed.hasPrefix("notify") ? "notify.url" : "output.timestamp_authority"], typed)
        }
    }
}
