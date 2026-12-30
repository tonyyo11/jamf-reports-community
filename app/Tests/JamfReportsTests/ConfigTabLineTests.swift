import XCTest
@testable import JamfReports

/// A line led by a tab that carries a section's name is taken for that section. The section is then
/// held, and its one way out is a Keep that removes the tab, or the line when the app uses no
/// setting from it, and leaves the rest as typed.
@MainActor
final class ConfigTabLineTests: XCTestCase {
    private typealias Case = (typed: String, block: String, line: Int, onlyTab: Bool)

    private static let real = "output:\n  output_dir: Real\n"
    private static let stuff = "mystuff:\n  a: 1\n"

    private static let cases: [Case] = [
        (real + stuff + "\toutput: x\n", "output", 5, false),
        (real + stuff + "\toutput:\n  b: 2\n", "output", 5, false),
        (real + stuff + "\toutput: {output_dir: Tab}\n", "output", 5, true),
        (stuff + "\toutput: x\n" + real, "output", 3, true),
        ("thresholds:\n  stale_device_days: 45\n" + stuff + "\tthresholds: x\n", "thresholds", 5, false),
        ("platform:\n  compliance_benchmarks: [A]\n" + stuff + "\tplatform: x\n", "platform", 5, false),
        ("protect:\n  enabled: true\nprofiles:\n  jamf_pro: main\n\tprotect: pr\n", "protect", 5, false),
        (stuff + "\tnotify: x\n", "notify", 3, false),
        (stuff + "\tnotify: {enabled: true}\n  b: 2\n", "notify", 3, true),
        // In the section's own lines, above the first section, and after the end of one.
        (real + "\toutput:\n", "output", 3, false),
        ("\tnotify: x\n" + stuff, "notify", 1, false),
        (stuff + "---\n\tnotify: x\n", "notify", 4, false),
    ]

    func testTheSectionIsHeldAndKeepChangesTheOneLine() async throws {
        for (typed, block, line, onlyTab) in Self.cases {
            for ending in ["\n", "\r\n"] {
                let (store, config) = try await makeStore(
                    typed.replacingOccurrences(of: "\n", with: ending))
                let held = try XCTUnwrap(
                    store.heldSections().first { $0.block == block }, typed)
                XCTAssertEqual(held.keys, ["line \(line)"], typed)
                XCTAssertFalse(held.readsNothing || held.hasComment, typed)

                // A save writes the other sections and keeps each line of this one.
                store.configState.orgName = "Edited"
                let saved = try await store.saveConfig()
                let before = try read(config)
                XCTAssertTrue(before.hasPrefix(typed), "\(typed)became\n\(before)")
                XCTAssertTrue(before.contains("org_name: Edited"), typed)

                // Replace is refused, and nothing is written or copied.
                do {
                    _ = try await store.saveConfig(replacing: block)
                    XCTFail("replaced \(typed)")
                } catch ConfigService.ConfigError.heldBlock(let held) {
                    XCTAssertEqual(held.tabLine, line, typed)
                }
                XCTAssertEqual(try read(config), before, typed)
                XCTAssertEqual(try copies(config), [], typed)
                if ConfigService.screenBlocks.contains(block) {
                    XCTAssertTrue(saved.keptBlocks.contains(block), typed)
                }

                let report = try await store.keepReadable(in: block)
                var lines = before.components(separatedBy: "\n")
                if onlyTab {
                    lines[line - 1].removeFirst()
                } else {
                    lines.remove(at: line - 1)
                }
                XCTAssertEqual(try read(config), lines.joined(separator: "\n"), typed)
                XCTAssertNil(store.heldSections().first { $0.tabLine != nil }, typed)
                let copy = try XCTUnwrap(report.backupName, typed)
                XCTAssertTrue(try read(config.deletingLastPathComponent()
                    .appendingPathComponent(copy)).contains(before), typed)
            }
        }
    }

    /// The screen shows the section as the file has it, not the values the line gave it, and the
    /// next save does not write those over it.
    func testTheScreenTakesTheSectionFromTheFileAfterwards() async throws {
        for line in ["\toutput: x\n", "\toutput:\n"] {
            let (store, config) = try await makeStore(Self.real + Self.stuff + line)
            XCTAssertNotEqual(store.configState.outputDir, "Real", line)
            store.configState.staleDeviceDays = "60"
            store.configState.filePrefix = "typed on the wrong values"
            _ = try await store.keepReadable(in: "output")
            XCTAssertEqual(store.configState.outputDir, "Real", line)
            XCTAssertEqual(store.configState.filePrefix, "", line)
            XCTAssertEqual(store.configState.staleDeviceDays, "60", "another section's edit stays")
            XCTAssertTrue(store.hasUnsavedChanges)
            try await store.saveConfig()
            XCTAssertTrue(try read(config).contains("output_dir: Real"), line)
            XCTAssertFalse(store.hasUnsavedChanges)
        }
    }

    // MARK: Other sections

    private func roots(_ text: String) throws -> [YAMLCodec.YAMLEntry] {
        try XCTUnwrap(YAMLCodec.decode(text).root.mapping).entries
    }

    /// A tab typed before a real section: its settings stay its own.
    func testNoSectionGainsOrLosesASetting() async throws {
        for (typed, block) in [
            ("protect:\n  enabled: true\n\tnotify:\n  enabled: false\n  provider: slack\n",
             "notify"),
            ("school_cli:\n  enabled: false\n  profile: sc\n\tprotect:\n  enabled: true\n"
                + "  profile: pr\n", "protect"),
            ("thresholds:\n  stale_device_days: 45\n\toutput:\n  output_dir: Real\n"
                + "  keep_latest_runs: 7\n", "output"),
            // The section typed below is the one in use.
            ("protect:\n  enabled: true\n\tnotify:\n  enabled: false\nnotify:\n"
                + "  enabled: true\n", "notify"),
            ("thresholds:\n  stale_device_days: 45\n\texceptions:\n  - id: a\n", "exceptions"),
            ("thresholds:\n  stale_device_days: 45\n\tretention:\n  enabled: true\n",
             "retention"),
        ] {
            let (store, config) = try await makeStore(typed)
            let before = try roots(typed)
            guard store.heldSections().contains(where: { $0.block == block }) else {
                XCTFail("no way out of\n\(typed)")
                continue
            }
            _ = try await store.keepReadable(in: block)
            let written = try read(config)
            XCTAssertEqual(written, typed.replacingOccurrences(of: "\t", with: ""))
            XCTAssertEqual(try roots(written), before, typed)
            XCTAssertEqual(store.heldSections(), [], typed)
            try await store.saveConfig()
            let saved = try read(config)
            if block == "output" { XCTAssertTrue(saved.contains("output_dir: Real"), saved) }
            XCTAssertTrue(saved.contains("stale_device_days: 45") || block == "notify"
                || block == "protect", saved)
        }
    }

    /// The section the line stands in gets no Replace and no Keep before the line is dealt with.
    func testTheSectionAroundTheLineWaitsForIt() async throws {
        let sentence = "Line 5 of config.yaml starts with a tab, so thresholds was left as typed. "
            + "The Config screen can fix that line."
        let typed = Self.real + "thresholds:\n  cert_warning_days: 9\n\toutput:\n"
            + "  keep_latest_runs: 7\n"
        let (store, config) = try await makeStore(typed)
        do {
            _ = try await store.saveConfig(replacing: "thresholds")
            XCTFail("wrote \(try read(config))")
        } catch {
            XCTAssertEqual(error.localizedDescription, sentence)
        }
        XCTAssertEqual(try read(config), typed)
        let saved = try await store.saveConfig()
        XCTAssertEqual(Set(saved.keptBlocks), ["thresholds", "output"])
        XCTAssertTrue(saved.notes.contains(sentence), "\(saved.notes)")

        let kept = Self.real + "profiles:\n  jamf_pro: main\n\toutput: x\n"
        let (other, file) = try await makeStore(kept)
        do {
            _ = try await other.keepReadable(in: "profiles")
            XCTFail("wrote \(try read(file))")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Line 5 of config.yaml"), "\(error)")
        }
        XCTAssertEqual(try read(file), kept)
        XCTAssertEqual(try copies(file), [])
        XCTAssertEqual(other.heldSections().filter { !$0.isBlocked }.map(\.block), ["output"])
        _ = try await other.keepReadable(in: "output")
        XCTAssertEqual(other.heldSections(), [])
        XCTAssertEqual(try read(file), Self.real + "profiles:\n  jamf_pro: main\n")
    }

    /// Lines under a removed one count for the section above it again, so the screen takes that
    /// section from the file too, and the question names the unsaved changes that go.
    func testTheScreenTakesEachSectionTheKeepChanged() async throws {
        let typed = "thresholds:\n  stale_device_days: 45\n\toutput: x\n"
            + "  cert_warning_days: 9\nbranding:\n  org_name: A\n"
        let (store, config) = try await makeStore(typed)
        XCTAssertEqual(store.heldSections().first { $0.block == "output" }?.editsLost, [])
        store.configState.orgName = "Edited"
        XCTAssertEqual(store.heldSections().first { $0.block == "output" }?.editsLost, [])
        store.configState.staleDeviceDays = "60"
        let one = try XCTUnwrap(store.heldSections().first { $0.block == "output" })
        XCTAssertTrue(ConfigView.keepText(one).contains(
            "Your unsaved changes to thresholds on this screen go too."), "\(one)")
        store.configState.filePrefix = "P"
        let two = try XCTUnwrap(store.heldSections().first { $0.block == "output" })
        XCTAssertTrue(ConfigView.keepText(two).contains(
            "Your unsaved changes to thresholds and output on this screen go too."), "\(two)")
        let report = try await store.keepReadable(in: "output")
        XCTAssertEqual(report.keptReadable, "output")
        XCTAssertEqual(store.configState.certWarningDays, "9")
        XCTAssertEqual(store.configState.staleDeviceDays, "45")
        XCTAssertEqual(store.configState.filePrefix, "")
        XCTAssertEqual(store.configState.orgName, "Edited")
        try await store.saveConfig()
        let saved = try read(config)
        XCTAssertTrue(saved.contains("cert_warning_days: 9"), saved)
        XCTAssertTrue(saved.contains("org_name: Edited"), saved)
    }

    /// Only the tab goes: the screen shows the same values, and an edit stays on it, unsaved.
    func testAnEditStaysWhenOnlyTheTabGoes() async throws {
        let (store, config) = try await makeStore(
            Self.stuff + "\toutput:\n  output_dir: Real\n")
        store.configState.filePrefix = "P"
        let held = try XCTUnwrap(store.heldSections().first)
        XCTAssertFalse(ConfigView.keepText(held).contains("Your unsaved changes"))
        _ = try await store.keepReadable(in: "output")
        XCTAssertEqual(store.configState.filePrefix, "P")
        XCTAssertEqual(store.configState.outputDir, "Real")
        XCTAssertTrue(store.hasUnsavedChanges)
        try await store.saveConfig()
        XCTAssertTrue(try read(config).contains("file_prefix: P"))
    }

    /// With two such lines the one the reader takes goes first, and the other is named next.
    func testEachOfTwoLinesIsNamedInTurn() async throws {
        let (store, config) = try await makeStore(
            Self.real + Self.stuff + "\toutput: x\n\toutput: y\n")
        XCTAssertEqual(store.heldSections().map(\.keys), [["line 6"]])
        _ = try await store.keepReadable(in: "output")
        XCTAssertEqual(store.heldSections().map(\.keys), [["line 5"]])
        _ = try await store.keepReadable(in: "output")
        XCTAssertEqual(try read(config), Self.real + Self.stuff)
    }

    func testAWriterOfAnotherScreenIsRefused() async throws {
        let typed = "protect:\n  enabled: true\n" + Self.stuff + "\tprotect: {enabled: false}\n"
        let (store, config) = try await makeStore(typed)
        XCTAssertThrowsError(try ConfigService.saveBlock(
            key: "protect", profile: store.profile) { root in
            root.set("protect", value: .mapping(.init(entries: [])))
        }) {
            XCTAssertEqual($0.localizedDescription, """
                Line 5 of config.yaml starts with a tab, so protect was left as typed. The \
                Config screen can fix that line.
                """)
        }
        XCTAssertEqual(try read(config), typed)
    }

    /// A write that would leave a file the app cannot open is refused before the copy.
    func testAWriteThatWouldNotOpenIsRefused() async throws {
        let typed = "notify:\n  enabled true\n---\n- a\n"
        let (store, config) = try await makeStore(typed)
        do {
            _ = try await store.keepReadable(in: "notify")
            XCTFail("wrote \(try read(config))")
        } catch {
            XCTAssertEqual(error.localizedDescription, """
                Nothing was saved. With this change the app could no longer open config.yaml, \
                because of line 4. The file has not changed.
                """)
        }
        XCTAssertEqual(try read(config), typed)
        XCTAssertEqual(try copies(config), [])

        let screen = "devices:\n  words\n# note\n---\n# note\n- a\n"
        let (other, file) = try await makeStore(screen)
        do {
            _ = try await other.saveConfig(replacing: "devices")
            XCTFail("wrote \(try read(file))")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("because of line 6."), "\(error)")
        }
        XCTAssertEqual(try read(file), screen)
        XCTAssertEqual(try copies(file), [])
    }

    // MARK: What the confirmation says

    private func keepText(_ typed: String, _ block: String) async throws -> String {
        let (store, _) = try await makeStore(typed)
        return ConfigView.keepText(
            try XCTUnwrap(store.heldSections().first { $0.block == block }, typed))
    }

    func testTheConfirmationSaysWhenSettingsInUseGo() async throws {
        let inUse = "that the app uses now go too, and go back to their defaults."
        for (typed, block, key) in [
            ("security_policy:\n  controls:\n    sip: warning\n    gatekeeper ignore\n",
             "security_policy", "security_policy.controls"),
            ("security_policy:\n  score_factors:\n    - {factor: sip, weight: 9}\n    words\n",
             "security_policy", "security_policy.score_factors"),
            ("html:\n  section_limits:\n    protect_alerts: 5\n    words\n", "html",
             "html.section_limits"),
            ("charts:\n  os_adoption:\n    per_major_charts: false\n    words\n", "charts",
             "charts.os_adoption"),
            ("charts:\n  compliance_trend:\n    enabled: false\n    words\n", "charts",
             "charts.compliance_trend"),
            ("charts:\n  device_state_trend:\n    enabled: false\n    words\n", "charts",
             "charts.device_state_trend"),
            ("security_policy:\n  on_values:\n    sip: Up\n    words\n", "security_policy",
             "security_policy.on_values"),
            ("security_policy:\n  off_values:\n    sip: Down\n    words\n", "security_policy",
             "security_policy.off_values"),
        ] {
            let text = try await keepText(typed, block)
            XCTAssertTrue(text.contains("The settings under \(key) \(inUse)"), text)
            XCTAssertFalse(text.contains("could read nothing"), text)
        }
        // A key that holds nothing the app uses is not said to.
        for (typed, block) in [
            ("security_policy:\n  controls\n    sip: warning\n", "security_policy"),
            ("notify:\n  heartbeat: maybe\n  detail: full\n", "notify"),
            // The app reads no `sections` under `html`.
            ("html:\n  sections:\n    - overview\n    words\n", "html"),
        ] {
            let text = try await keepText(typed, block)
            XCTAssertFalse(text.contains(inUse), text)
        }

        let (store, _) = try await makeStore(
            "jamf_cli:\n  collect_skip:\n    - patch\n    words\n  profile: tab-acme\n")
        let saved = try await store.saveConfig()
        let held = try XCTUnwrap(saved.held.first)
        let replace = ConfigView.replaceText(held, entriesShown: nil)
        XCTAssertTrue(
            replace.contains("The settings under jamf_cli.collect_skip \(inUse)"), replace)
        // Not said of a value of the wrong shape, a key the app does not read, or a list the
        // screen shows and writes.
        for typed in [
            "thresholds:\n  cert_warning_days: [9]\n",
            "jamf_cli:\n  collect_timeouts:\n    patch: 600\n    words\n",
            "platform:\n  compliance_benchmarks:\n    - A\n    words\n",
        ] {
            let (other, _) = try await makeStore(typed)
            let saved = try await other.saveConfig()
            let held = try XCTUnwrap(saved.held.first, typed)
            XCTAssertFalse(
                ConfigView.replaceText(held, entriesShown: nil).contains(inUse), typed)
        }
    }

    func testTheConfirmationForATabLine() async throws {
        let used = """
            Line 5 of config.yaml starts with a tab. Only that tab is removed, so output keeps \
            the settings the app uses now. Every other line stays as typed. A copy of config.yaml \
            is made first.
            """
        let unused = """
            Line 5 of config.yaml starts with a tab and takes the place of output. That line is \
            removed, and the lines under it count for the section above it again. Every other line \
            stays as typed. A copy of config.yaml is made first. After this, the app reads output \
            from the rest of the file, or uses the defaults.
            """
        for (line, wanted) in [
            ("\toutput: x\n", unused), ("\toutput: {output_dir: Tab}\n", used),
            ("\toutput:\n  output_dir: Tab\n", used),
        ] {
            let text = try await keepText(Self.real + Self.stuff + line, "output")
            XCTAssertEqual(text, wanted)
        }
        let above = try await keepText(
            Self.real + Self.stuff + "\toutput: x\n" + Self.real, "output")
        XCTAssertEqual(above, used)
        // Where the line stands in no section, the lines under it have none to go back to.
        for (typed, line) in [
            ("\toutput: x\n  words\n", 1), (Self.stuff + "---\n\toutput: x\n", 4),
        ] {
            let text = try await keepText(typed, "output")
            XCTAssertEqual(text, """
                Line \(line) of config.yaml starts with a tab and takes the place of output. That \
                line is removed. Every other line stays as typed. A copy of config.yaml is made \
                first. After this, the app reads output from the rest of the file, or uses the \
                defaults.
                """)
        }
    }

    /// Without its first line this file would start with a list, which the app does not open.
    func testAFileThatWouldStartWithAListStaysAsItIs() async throws {
        let typed = "\toutput: x\n- a\n"
        let (store, config) = try await makeStore(typed)
        do {
            _ = try await store.keepReadable(in: "output")
            XCTFail("written")
        } catch ConfigService.ConfigError.wouldNotOpen(let line) {
            XCTAssertEqual(line, 2)
        }
        XCTAssertEqual(try read(config), typed)
        XCTAssertEqual(try copies(config), [])
        store.configState.staleDeviceDays = "61"
        let saved = try await store.saveConfig()
        XCTAssertEqual(saved.held.map(\.block), ["output"])
        let after = try read(config)
        XCTAssertTrue(after.hasPrefix(typed), after)
        XCTAssertTrue(after.contains("stale_device_days: 61"), after)
    }

    /// What the confirmation says of the copy is what the note says after the write.
    func testTheConfirmationSaysWhatTheCopyLeavesOut() async throws {
        let webhook = "The copy leaves out the webhook URL, so enter it again after a restore."
        let stamp = "The copy leaves out the timestamp authority address, so enter it again after "
            + "a restore."
        for (typed, block, wanted) in [
            ("notify:\n  url https://h/x\n", "notify", webhook),
            (Self.stuff + "\tnotify: {url: https://h/x}\n", "notify", webhook),
            ("notify:\n  heartbeat: maybe\n", "notify", nil),
        ] as [(String, String, String?)] {
            let (store, _) = try await makeStore(typed)
            let text = ConfigView.keepText(try XCTUnwrap(store.heldSections().first, typed))
            let report = try await store.keepReadable(in: block)
            XCTAssertEqual(report.backupOmissionNote, wanted, typed)
            XCTAssertEqual(report.notes.last == wanted, wanted != nil, "\(report.notes)")
            XCTAssertEqual(text.contains("The copy leaves out"), wanted != nil, text)
            if let wanted { XCTAssertTrue(text.contains(wanted), text) }
        }
        let (store, _) = try await makeStore("output:\n  timestamp_authority https://t/x\n")
        let saved = try await store.saveConfig()
        let held = try XCTUnwrap(saved.held.first)
        XCTAssertTrue(ConfigView.replaceText(held, entriesShown: nil).contains(stamp))
        let report = try await store.saveConfig(replacing: "output")
        XCTAssertEqual(report.backupOmissionNote, stamp)
    }

    /// A Replace or a Keep of a section whose address is typed where the app does not read it.
    func testTheNoteNamesAnAddressTheCopyLeavesOut() async throws {
        for (block, key) in [("notify", "url"), ("output", "timestamp_authority")] {
            for typed in [
                "\(block):\r\n  words\r\n  https://h/x\r\n", "\(block)\n  \(key): https://h/x\n",
                "\"\(block)\":\n  \(key): https://h/x\n",
            ] {
                let (store, _) = try await makeStore(typed)
                let report = block == "notify" ? try await store.keepReadable(in: block)
                    : try await store.saveConfig(replacing: block)
                XCTAssertEqual(report.backupOmitted, ["\(block).\(key)"], typed)
            }
        }
    }

    /// The example file names addresses only in its comments, so a copy of it lacks no setting.
    func testACopyOfTheExampleFileLacksNoAddress() async throws {
        let example = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("config.example.yaml"),
            encoding: .utf8)
        for block in ["notify", "output"] {
            let typed = example.replacingOccurrences(
                of: "\n\(block):\n", with: "\n\(block):\n  words\n")
            XCTAssertNotEqual(typed, example)
            let (store, config) = try await makeStore(typed)
            let report = block == "notify" ? try await store.keepReadable(in: block)
                : try await store.saveConfig(replacing: block)
            let copy = config.deletingLastPathComponent()
                .appendingPathComponent(try XCTUnwrap(report.backupName))
            XCTAssertTrue(try read(copy).contains("<removed>"), "the comments' addresses")
            XCTAssertEqual(report.backupOmitted, [], block)
        }
    }

    func testTheNoteAfterATabLineWent() async throws {
        for (line, start) in [
            ("\toutput: x\n", "Line 5 was removed from config.yaml."),
            ("\toutput: {output_dir: Tab}\n",
             "The tab at the start of line 5 was removed from config.yaml."),
        ] {
            let (store, _) = try await makeStore(Self.real + Self.stuff + line)
            let report = try await store.keepReadable(in: "output")
            XCTAssertEqual(report.notes, [
                "\(start) A copy of the file as it was is at \(report.backupName ?? "").",
            ])
        }
    }

    // MARK: Settings of another section

    private static let attribute = "- name: One\n  column: A\n  type: text\n"
    private static let agent = "- name: One\n  column: A\n  connected_value: Up\n"
    private static let exception = "  - id: a\n    description: b\n    signed_off_by: c\n"
        + "    signed_off_date: 2026-03-01\n"

    /// The sections with settings in use that a Replace or a Keep of `block` would take.
    private static let shared: [(typed: String, block: String, losing: [String])] = [
        ("exceptions:\nai\n" + exception, "ai", ["exceptions"]),
        ("exceptions: []\nai words\n" + exception, "ai", ["exceptions"]),
        ("exceptions:\noutput\n" + exception, "output", ["exceptions"]),
        // The app refuses the second entry, and with it the list.
        ("exceptions:\nai\n" + exception + "  - id: d\n", "ai", ["exceptions"]),
        ("custom_eas:\nai\n" + attribute, "ai", ["custom_eas"]),
        ("custom_eas: []\noutput\n" + attribute, "output", ["custom_eas"]),
        ("security_agents:\nai\n" + agent, "ai", ["security_agents"]),
        ("security_agents:\noutput\n" + agent, "output", ["security_agents"]),
        ("exceptions:\nai\n- id: a\ncustom_eas:\nai\n" + attribute, "ai",
         ["custom_eas"]),
        ("jamf_cli:\n  collect_skip:\nai\n    - patch\n", "ai", []),
        ("compliance:\n  baselines:\nai\n    - name: B\n", "ai", []),
        ("security_policy:\n  controls:\nai\n    sip: warning\n", "ai", []),
        ("retention:\nai\n  enabled: true\n", "ai", []),
        ("thresholds:\n  stale_device_days: 45\nai\n  cert_warning_days: 9\n", "ai", []),
    ]

    func testNoWriteTakesSettingsOfAnotherSection() async throws {
        for (typed, block, losing) in Self.shared {
            let (store, config) = try await makeStore(typed)
            let known = ConfigSchema.knownKeys(at: []) ?? []
            let before = try roots(typed).filter { known.contains($0.key) && $0.key != block }
            var refused: [String] = []
            do {
                if block == "ai" {
                    _ = try await store.keepReadable(in: block)
                } else {
                    _ = try await store.saveConfig(replacing: block)
                }
                let after = try roots(try read(config))
                for entry in before where entry.value != .scalar(.null) {
                    XCTAssertEqual(
                        after.first { $0.key == entry.key }?.value, entry.value,
                        "\(entry.key) of\n\(typed)")
                }
            } catch ConfigService.ConfigError.wouldDropSettings(let sections) {
                refused = sections
                XCTAssertEqual(try read(config), typed)
                XCTAssertEqual(try copies(config), [])
            }
            XCTAssertEqual(refused, losing, typed)
        }
    }

    /// An ordinary save writes the two lists of the screen in their own place, so the button then
    /// goes through. No screen writes `exceptions`: they stay in use and the button stays refused.
    func testASaveMakesRoomForTheButtonButForExceptions() async throws {
        for (typed, name, isRefused) in [
            ("custom_eas:\noutput\n" + Self.attribute, "custom_eas", false),
            ("security_agents:\noutput\n" + Self.agent, "security_agents", false),
            ("exceptions:\noutput\n" + Self.exception, "exceptions", true),
        ] {
            let (store, config) = try await makeStore(typed)
            func entries() throws -> YAMLCodec.YAMLValue? {
                try YAMLCodec.decode(try read(config)).root.mapping?.value(for: name)
            }
            store.configState.staleDeviceDays = "61"
            _ = try await store.saveConfig()
            XCTAssertTrue(try read(config).contains("stale_device_days: 61"), typed)
            let saved = try entries()
            XCTAssertEqual(saved?.sequence?.count, 1, typed)
            do {
                _ = try await store.saveConfig(replacing: "output")
                XCTAssertFalse(isRefused, typed)
            } catch ConfigService.ConfigError.wouldDropSettings(let sections) {
                XCTAssertTrue(isRefused, typed)
                XCTAssertEqual(sections, [name])
                XCTAssertEqual(
                    ConfigService.ConfigError.wouldDropSettings(sections).errorDescription, """
                        Nothing was saved. This change would also take settings away from \
                        exceptions. The file has not changed.
                        """)
            }
            XCTAssertEqual(try entries(), saved, typed)
            XCTAssertNoThrow(try ConfigLoader.loadFromString(try read(config)), typed)
        }
    }

    /// The entries are not exceptions, and the file does not load until they are gone.
    func testAReplaceStillRepairsAListUnderAnotherName() async throws {
        let typed = "exceptions:\ncustom_eas\n" + Self.attribute
        XCTAssertThrowsError(try ConfigLoader.loadFromString(typed))
        let (store, config) = try await makeStore(typed)
        _ = try await store.saveConfig(replacing: "custom_eas")
        XCTAssertNoThrow(try ConfigLoader.loadFromString(try read(config)))
    }

    // MARK: Generated files

    /// Both buttons, pressed in a fixed random order until nothing is held: each section is
    /// released, each file still opens, and no other section reads differently, but for the lines
    /// under a removed one.
    func testEachSectionIsReleasedWhateverWasTyped() throws {
        let pieces = [
            "output:", "output", "notify:", "thresholds:", "platform:", "profiles:", "jamf_cli:",
            "mystuff:", "\toutput: x", "\toutput:", "\toutput: {output_dir: Tab}", "\tnotify: x",
            "\tnotify:", "\tplatform:", "\tprotect: pr", "\tprofiles: {jamf_pro: main}", "---",
            "exceptions:\noutput\n  - id: a", "\texceptions:", "  - id: a", "\tretention:", "  enabled: true", "protect:",
            "  output_dir: Real", "  url: https://h/x", "  heartbeat: maybe", "  words", "words",
            "  jamf_pro: main", "  stale_device_days: 45", "  compliance_benchmarks: [A, {b: c}]",
            "  collect_skip: [a, [b]]", "\u{A0}\u{A0}keep_latest_runs: 7", "\u{A0}platform:",
            "\u{3000}output:", "\u{A0}- item", "    - item", "- item", "\t- item", "# note", "",
        ]
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-tab-\(UUID().uuidString)", isDirectory: true)
        let config = root.appendingPathComponent("ws/config.yaml")
        try FileManager.default.createDirectory(
            at: config.deletingLastPathComponent(), withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        var seed: UInt64 = 20_261_231
        func next(_ count: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(count))
        }
        var tried = 0, refused = 0, onlyTabs = 0, kept = 0
        for _ in 0..<2_000 {
            let typed = (0...next(8)).map { _ in pieces[next(pieces.count)] }
                .joined(separator: "\n") + "\n"
            guard (try? YAMLCodec.decode(typed)) != nil else { continue }
            try typed.write(to: config, atomically: true, encoding: .utf8)
            var clicks = 0
            while true {
                let loaded = try ConfigService.load(profile: "ws", workspaceRoot: root)
                let replaces = ConfigService.heldBlocks(in: loaded.document)
                    .filter { $0.tabLine == nil }
                let sections = ConfigService.heldSections(in: loaded.document)
                let keeps = sections.filter { !$0.isBlocked }
                guard !(replaces.isEmpty && keeps.isEmpty) else {
                    XCTAssertEqual(sections, [], "no way out of\n\(typed)")
                    XCTAssertEqual(ConfigService.heldBlocks(in: loaded.document), [], typed)
                    break
                }
                tried += clicks == 0 ? 1 : 0
                clicks += 1
                guard clicks < 30 else { XCTFail("never released\n\(typed)"); break }
                let pick = next(replaces.count + keeps.count)
                let before = try read(config)
                do {
                    if pick < replaces.count {
                        _ = try ConfigService.save(
                            profile: "ws", state: loaded.state, existingDocument: loaded.document,
                            workspaceRoot: root, ifUnchangedSince: loaded.stamp,
                            replacing: replaces[pick].block)
                    } else {
                        _ = try ConfigService.keepReadable(
                            in: keeps[pick - replaces.count].block, profile: "ws",
                            workspaceRoot: root, ifUnchangedSince: loaded.stamp)
                    }
                } catch ConfigService.ConfigError.wouldNotOpen(let line?) {
                    XCTAssertEqual(try read(config), before)
                    let named = before.components(separatedBy: "\n")[line - 1]
                    XCTAssertTrue(YAMLCodec.isListItem(
                        named.trimmingCharacters(in: .whitespaces)), "line \(line) of\n\(before)")
                    refused += 1
                    break
                } catch ConfigService.ConfigError.wouldDropSettings(let sections) {
                    XCTAssertFalse(sections.isEmpty)
                    XCTAssertEqual(try read(config), before)
                    kept += 1
                    break
                }
                let after = try read(config)
                guard (try? YAMLCodec.decode(after)) != nil else {
                    XCTFail("does not open:\n\(after)")
                    break
                }
                let isReplace = pick < replaces.count
                let held = isReplace ? replaces[pick] : keeps[pick - replaces.count]
                // A list with no key of its own goes to whichever empty key is above it.
                guard held.losesOnlyTab || held.tabLine == nil else { continue }
                onlyTabs += held.losesOnlyTab ? 1 : 0
                let known = ConfigSchema.knownKeys(at: []) ?? []
                func others(_ text: String) throws -> [YAMLCodec.YAMLEntry] {
                    // The app reads the last copy of a section.
                    let read = Dictionary(try roots(text).map { ($0.key, $0) }) { $1 }.values
                    return read.filter {
                        known.contains($0.key) && (held.losesOnlyTab || $0.key != held.block)
                            && $0.value != .scalar(.null)
                    }.sorted { $0.key < $1.key }
                }
                let (old, new) = (try others(before), try others(after))
                let lost = old.filter { entry in
                    // A list is in use where the section is one and knows a key of an entry.
                    let keys = ConfigSchema.knownKeys(at: [entry.key]) ?? []
                    return !new.contains(entry) && (entry.value.sequence.map { items in
                        ConfigSchema.listSections.contains(entry.key) && items.contains {
                            $0.mapping?.entries.contains { keys.contains($0.key) } == true
                        }
                    } ?? true)
                }
                XCTAssertEqual(lost, [], "\(held.block) of\n\(before)")
                let gained = new.filter { !old.contains($0) && $0.value.sequence == nil }
                XCTAssertEqual(gained, [], "\(held.block) of\n\(before)")
            }
        }
        XCTAssertGreaterThan(tried, 1_000)
        XCTAssertGreaterThan(refused, 0)
        XCTAssertGreaterThan(onlyTabs, 100)
        XCTAssertGreaterThan(kept, 0)
    }

    // MARK: Helpers

    private func read(_ url: URL) throws -> String {
        try String(contentsOf: url, encoding: .utf8)
            .replacingOccurrences(of: "\r\n", with: "\n")
    }

    private func copies(_ config: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(
            atPath: config.deletingLastPathComponent().path)
            .filter { ConfigService.isBackupName($0) }
    }

    private func makeStore(_ yaml: String) async throws -> (store: WorkspaceStore, config: URL) {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-tab-\(UUID().uuidString)", isDirectory: true)
        let folder = root.appendingPathComponent("tab-acme", isDirectory: true)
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
        store.profile = "tab-acme"
        try await store.loadConfig()
        return (store, config)
    }
}
