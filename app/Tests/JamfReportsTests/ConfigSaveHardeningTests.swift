import Foundation
import XCTest
@testable import JamfReports

/// What a config save does to the file around it: the copy it keeps reads config.yaml as a regular
/// file only (class 5), keeps a copy before a rewrite drops any typed line (class 13), writes a
/// key the reader gets back whole (class 11), and costs time in proportion to the file, not to
/// its square (class 7).
final class ConfigSaveHardeningTests: XCTestCase {

    // MARK: - Fixtures

    private func workspaceRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("JamfReportsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func newProfile() -> String { "harden-\(UUID().uuidString.lowercased())" }

    private func configURL(_ profile: String, _ root: URL) throws -> URL {
        try ConfigService.configURL(for: profile, workspaceRoot: root)
    }

    private func write(_ text: String, profile: String, root: URL) throws {
        let url = try configURL(profile, root)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func text(_ profile: String, _ root: URL) throws -> String {
        try String(contentsOf: configURL(profile, root), encoding: .utf8)
    }

    private func copies(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.contains(".bak-") }
    }

    /// Loads the file, turns the scope switch off and saves.
    private func switchOff(profile: String, root: URL) throws -> SavedConfig {
        let loaded = try ConfigService.load(profile: profile, workspaceRoot: root)
        var state = loaded.state
        state.excludeUnmanaged = false
        return try ConfigService.save(
            profile: profile, state: state, existingDocument: loaded.document, workspaceRoot: root)
    }

    // MARK: - Cost grows with the file, not its square (review entry 7)

    /// Every unread line was checked against every rewritten range, and each repeated `devices:`
    /// line is a range of its own once the block is emptied. The unread lines sit after the last
    /// block, so none of them ends the search early. The guard is the growth: ten times the lines
    /// must cost under about twenty times as much (a square costs a hundred).
    func testASaveOverManyRepeatedDevicesLinesRunsInLinearTime() throws {
        let root = try workspaceRoot()
        try CostGrowth.assertLinear(small: 2_000, large: 20_000, "repeated devices lines:") { lines in
            let profile = newProfile()
            try write(
                String(repeating: "devices:\n", count: lines)
                    + "devices:\n  exclude_unmanaged: true\n"
                    + String(repeating: "stray\n", count: lines),
                profile: profile, root: root)

            let elapsed = try CostGrowth.seconds { _ = try switchOff(profile: profile, root: root) }

            let after = try text(profile, root)
            XCTAssertFalse(after.contains("devices"), "the emptied block goes with every copy of it")
            XCTAssertTrue(after.contains("stray"), "a line outside every rewritten block stays")
            return elapsed
        }
    }

    // MARK: - The copy before a save reads a regular file only (review entry 8)

    private func linkedConfig(
        _ profile: String, _ root: URL, secret: String = "SECRET-OF-ANOTHER-FILE\n"
    ) throws -> (config: URL, target: URL) {
        let folder = try configURL(profile, root).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = root.appendingPathComponent("elsewhere-\(UUID().uuidString).txt")
        try secret.write(to: target, atomically: true, encoding: .utf8)
        let config = folder.appendingPathComponent("config.yaml")
        try FileManager.default.createSymbolicLink(at: config, withDestinationURL: target)
        return (config, target)
    }

    func testTheCopyBeforeASaveRefusesALinkAndCopiesNothingOfItsTarget() throws {
        let root = try workspaceRoot()
        let (config, target) = try linkedConfig(newProfile(), root)
        XCTAssertThrowsError(try ConfigService.backUp(config)) { error in
            guard case ConfigLoader.LoadError.linked = error else {
                return XCTFail("expected LoadError.linked, got \(error)")
            }
        }
        XCTAssertEqual(try copies(in: config.deletingLastPathComponent()), [])
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "SECRET-OF-ANOTHER-FILE\n")
    }

    func testTheCopyBeforeASaveRefusesAFileWithAnotherHardLink() throws {
        let root = try workspaceRoot()
        let profile = newProfile()
        try write("thresholds:\n  stale_device_days: 61\n", profile: profile, root: root)
        let config = try configURL(profile, root)
        let other = root.appendingPathComponent("other-name.yaml")
        try FileManager.default.linkItem(at: config, to: other)

        XCTAssertThrowsError(try ConfigService.backUp(config)) { error in
            guard case ConfigLoader.LoadError.linked = error else {
                return XCTFail("expected LoadError.linked, got \(error)")
            }
        }
        XCTAssertEqual(try copies(in: config.deletingLastPathComponent()), [])
    }

    /// A hard link is not a link the lstat guard in `save` can see, so the read has to.
    func testASaveAndAScopedWriteRefuseAHardLinkedFileAndLeaveItAlone() throws {
        let root = try workspaceRoot()
        let profile = newProfile()
        let typed = "devices:\n  # a note\n  exclude_unmanaged: true\n"
        try write(typed, profile: profile, root: root)
        let config = try configURL(profile, root)
        try FileManager.default.linkItem(at: config, to: root.appendingPathComponent("twin.yaml"))

        XCTAssertThrowsError(try switchOff(profile: profile, root: root))
        XCTAssertThrowsError(try ConfigService.saveBlock(
            key: "charts", profile: profile, workspaceRoot: root
        ) { $0.set("x", value: .scalar(.int(1))) })
        XCTAssertEqual(try text(profile, root), typed)
        XCTAssertEqual(try copies(in: config.deletingLastPathComponent()), [])
    }

    /// A second hard link makes the digest read fail, which a stamped save read as a changed
    /// file; it says what the file is.
    func testAStampedSaveOverAHardLinkedFileSaysLinkedNotChanged() throws {
        let root = try workspaceRoot()
        let profile = newProfile()
        try write("devices:\n  exclude_unmanaged: true\n", profile: profile, root: root)
        let loaded = try ConfigService.load(profile: profile, workspaceRoot: root)
        var state = loaded.state
        state.excludeUnmanaged = false
        let config = try configURL(profile, root)
        try FileManager.default.linkItem(at: config, to: root.appendingPathComponent("twin.yaml"))
        // The date moves, as a sync provider's restamp moves it.
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_700_000_000)],
            ofItemAtPath: config.path)

        XCTAssertThrowsError(try ConfigService.save(
            profile: profile, state: state, existingDocument: loaded.document,
            workspaceRoot: root, ifUnchangedSince: loaded.stamp)
        ) { error in
            guard case ConfigLoader.LoadError.linked = error else { return XCTFail("\(error)") }
        }
    }

    /// The command-line scaffold keeps a copy of the file it replaces; at a link there is no
    /// file of its own to keep, and nothing is written.
    func testScaffoldAtALinkedOutputWritesNothingAndKeepsNoCopyOfTheTarget() async throws {
        let dir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("jrc-harden-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let target = dir.appendingPathComponent("elsewhere.txt")
        try "SECRET-OF-ANOTHER-FILE\n".write(to: target, atomically: true, encoding: .utf8)
        let out = dir.appendingPathComponent("config.yaml")
        try FileManager.default.createSymbolicLink(at: out, withDestinationURL: target)

        do {
            try await Scaffold.parse(["--out", out.path]).run()
            XCTFail("scaffold over a link should refuse")
        } catch {}

        XCTAssertEqual(try copies(in: dir), [])
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "SECRET-OF-ANOTHER-FILE\n")
        XCTAssertNotNil(try? FileManager.default.destinationOfSymbolicLink(atPath: out.path),
                        "the link itself is untouched")
    }

    // MARK: - An earlier copy of `devices` is not dropped without a copy of the file (entry 21)

    func testTurningTheSwitchOffKeepsACopyWhenAnEarlierDevicesBlockGoesToo() throws {
        let root = try workspaceRoot()
        let profile = newProfile()
        let typed = "devices:\n  hand_typed: keep me\ndevices:\n  exclude_unmanaged: true\n"
        try write(typed, profile: profile, root: root)

        let result = try switchOff(profile: profile, root: root)

        XCTAssertFalse(try text(profile, root).contains("devices"))
        let name = try XCTUnwrap(result.report.backupName, "a copy of the file as it was")
        let folder = try configURL(profile, root).deletingLastPathComponent()
        XCTAssertEqual(
            try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8), typed)
        XCTAssertTrue(result.report.notes.contains { $0.contains(name) && $0.contains("devices") },
                      "the copy is named in a note: \(result.report.notes)")
    }

    /// The copy leaves out the webhook URL (it can carry a token), so the notice that names the
    /// copy says what a restore would not bring back (one sentence, however many things were
    /// dropped).
    func testTheNoticeForADroppedDuplicateBlockNamesWhatTheCopyLeavesOut() throws {
        let root = try workspaceRoot()
        let profile = newProfile()
        try write(
            "devices:\n  hand_typed: keep me\ndevices:\n  exclude_unmanaged: true\n"
                + "notify:\n  enabled: true\n"
                + "  url: \"https://hooks.example.com/services/T0/B0/secret-token\"\n",
            profile: profile, root: root)

        let result = try switchOff(profile: profile, root: root)

        let name = try XCTUnwrap(result.report.backupName)
        let folder = try configURL(profile, root).deletingLastPathComponent()
        let copy = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
        XCTAssertFalse(copy.contains("secret-token"), "the copy holds no webhook URL")
        XCTAssertEqual(result.report.backupOmitted, ["notify.url"])
        let sentences = result.report.notes.filter { $0.contains("leaves out the webhook URL") }
        XCTAssertEqual(sentences.count, 1, "\(result.report.notes)")
        XCTAssertTrue(try text(profile, root).contains("secret-token"), "the live file keeps it")
    }

    /// A webhook URL inside `{…}` is replaced in place, with no comment line; the notice still
    /// says the copy leaves it out. (A quoted key such as `"url":` is not the setting the app
    /// reads, so it is no omission.)
    func testTheNoticeNamesAWebhookURLWrittenInBraces() throws {
        let root = try workspaceRoot()
        let profile = newProfile()
        try write(
            "devices:\n  hand_typed: keep me\ndevices:\n  exclude_unmanaged: true\n"
                + "notify: {enabled: true, url: \"https://hooks.example.com/services/T0/B0/secret-token\"}\n",
            profile: profile, root: root)

        let result = try switchOff(profile: profile, root: root)

        let name = try XCTUnwrap(result.report.backupName)
        let folder = try configURL(profile, root).deletingLastPathComponent()
        let copy = try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
        XCTAssertFalse(copy.contains("secret-token"), copy)
        XCTAssertEqual(result.report.backupOmitted, ["notify.url"], copy)
    }

    func testTurningTheSwitchOffFromOneBlockWithNothingToLoseMakesNoCopy() throws {
        let root = try workspaceRoot()
        let profile = newProfile()
        try write("devices:\n  exclude_unmanaged: true\n", profile: profile, root: root)
        let result = try switchOff(profile: profile, root: root)
        XCTAssertNil(result.report.backupName)
        XCTAssertEqual(result.report.notes, [])
    }

    // MARK: - The note for a devices block left as typed is true (finding 12)

    /// The save wrote the other keys, so "nothing was written" is wrong; a scoped writer that
    /// throws the same error wrote nothing, and its sentence says so.
    func testTheNoteForADevicesBlockLeftAsTypedNamesOnlyThatBlock() throws {
        let notes = ConfigSaveReport(
            held: [ConfigHeldBlock(block: "devices", keys: ["devices"])]).notes
        XCTAssertEqual(notes.count, 1)
        let note = try XCTUnwrap(notes.first)
        XCTAssertFalse(note.contains("nothing was written"), note)
        XCTAssertTrue(note.contains("devices was left as typed"), note)
        XCTAssertTrue(
            ConfigService.ConfigError.heldBlock(
                .init(block: "charts", keys: ["charts"])).errorDescription?
                .contains("nothing was written") == true)
    }

    // MARK: - A key is written so that it reads back whole (entry 24)

    private func devicesDocument(keys: [String]) -> YAMLCodec.YAMLDocument {
        var document = YAMLCodec.emptyDocument()
        let entries = keys.map { YAMLCodec.YAMLEntry(key: $0, value: .scalar(.int(1))) }
        document.root = .mapping(YAMLCodec.YAMLMapping(entries: [
            .init(key: "devices", value: .mapping(.init(entries: entries)))]))
        return document
    }

    func testAKeyThatWouldSplitOrCommentItselfIsWrittenAsOneEntryAndStaysPut() throws {
        let keys = [
            "a: b", "c #d", "a\\", "- x", "#x", "{x}", "[x]", " lead", "trail ", "Bob's",
            "say \"hi\"", "both ' and \"", "Mac:Name", "",
        ]
        for key in keys {
            let first = try YAMLCodec.encode(
                devicesDocument(keys: [key]), replacingTopLevelKeys: ["devices"])
            let read = try YAMLCodec.decode(first)
            let entries = try XCTUnwrap(read.root.mapping?.value(for: "devices")?.mapping?.entries)
            XCTAssertEqual(entries.count, 1, "key \(key.debugDescription) wrote \(first)")
            XCTAssertEqual(entries.first?.value, .scalar(.int(1)), key.debugDescription)
            XCTAssertEqual(read.root.mapping?.entries.count, 1, key.debugDescription)
            // The same document written again is the same text: a second save re-quotes nothing.
            let second = try YAMLCodec.encode(read, replacingTopLevelKeys: ["devices"])
            XCTAssertEqual(second, first, key.debugDescription)
        }
    }

    /// Every short key over the characters that steer the reader's quote and comment tracking,
    /// with values that carry the same characters. A key reads back as itself or, when written
    /// quoted, as itself in single quotes (the reader keeps a quoted key's quotes), never as
    /// another key, and its value never moves.
    func testAKeyReadsBackAsItselfOrInQuotesWhateverTheValueIs() throws {
        let alphabet = [
            "a", " ", "'", "\"", "#", ":", "\\", "-", "{", "'\u{301}", "\"\u{FE0F}",
        ]
        var keys = [""]
        var level = [""]
        for _ in 1...4 {
            level = level.flatMap { prefix in alphabet.map { prefix + $0 } }
            keys += level
        }
        let values: [YAMLCodec.YAMLScalar] = [.int(1), .string("x"), .string("#c"), .string("a: b")]
        for key in keys {
            let quoted = "'" + key.replacingOccurrences(of: "'", with: "''") + "'"
            for value in values {
                var document = YAMLCodec.emptyDocument()
                document.root = .mapping(.init(entries: [.init(
                    key: "devices",
                    value: .mapping(.init(entries: [.init(key: key, value: .scalar(value))])))]))
                let text = try YAMLCodec.encode(document, replacingTopLevelKeys: ["devices"])
                let read = try YAMLCodec.decode(text)
                let entries = read.root.mapping?.value(for: "devices")?.mapping?.entries ?? []
                guard entries.count == 1, let entry = entries.first else {
                    return XCTFail("key \(key.debugDescription) wrote \(text.debugDescription)")
                }
                guard entry.key == key || entry.key == quoted else {
                    return XCTFail("key \(key.debugDescription) read back as "
                        + "\(entry.key.debugDescription) from \(text.debugDescription)")
                }
                guard entry.value == .scalar(value) else {
                    return XCTFail("value \(value) of key \(key.debugDescription) read back as "
                        + "\(entry.value) from \(text.debugDescription)")
                }
            }
        }
    }

    /// The text a key is written as is pinned, not only that it reads back as one entry: a key
    /// the reader cannot split on is single-quoted, and a quote left open in a key must not
    /// carry into the value's comment scan on the same line.
    func testTheWrittenTextOfAKeyIsPinned() throws {
        let cases: [(key: String, written: String)] = [
            ("{x}", "'{x}'"), ("[x]", "'[x]'"), ("a: b", "'a: b'"), ("c #d", "'c #d'"),
            ("x\"a: 'b", "'x\"a: ''b'"), ("it's", "'it''s'"), ("Battery Cycle Count", "Battery Cycle Count"),
            ("a'b", "'a''b'"), ("x\"a", "'x\"a'"), ("a\\", "a\\"),
        ]
        for (key, written) in cases {
            for value in [YAMLCodec.YAMLScalar.string("it's #1"), .string("a \"#b\" c")] {
                var document = YAMLCodec.emptyDocument()
                document.root = .mapping(.init(entries: [.init(
                    key: "devices",
                    value: .mapping(.init(entries: [.init(key: key, value: .scalar(value))])))]))
                let text = try YAMLCodec.encode(document, replacingTopLevelKeys: ["devices"])
                XCTAssertTrue(text.hasPrefix("devices:\n  \(written): "),
                              "key \(key.debugDescription) wrote \(text.debugDescription)")
                let read = try YAMLCodec.decode(text)
                let entry = try XCTUnwrap(
                    read.root.mapping?.value(for: "devices")?.mapping?.entries.first)
                XCTAssertEqual(entry.value, .scalar(value), key.debugDescription)
            }
        }
    }

    /// A line break in a key would end its line; both kinds are written as a space.
    func testALineBreakInAKeyStartsNoEntryAndNoBlock() throws {
        for key in ["x\ry", "x\ny: 1", "a\r\nnotify:", "k\nnotify:\n  url: https://h/x"] {
            let text = try YAMLCodec.encode(
                devicesDocument(keys: [key]), replacingTopLevelKeys: ["devices"])
            XCTAssertEqual(text.components(separatedBy: .newlines).filter { !$0.isEmpty }.count, 2,
                           "key \(key.debugDescription) wrote \(text.debugDescription)")
            let read = try YAMLCodec.decode(text)
            XCTAssertEqual(read.root.mapping?.entries.count, 1, key.debugDescription)
            XCTAssertEqual(
                read.root.mapping?.value(for: "devices")?.mapping?.entries.count, 1,
                key.debugDescription)
        }
    }

    func testAKeyTheReaderGetsBackWholeIsWrittenAsItIs() throws {
        for key in ["Battery Cycle Count", "Mac-OS 15", "a.b/c (d)"] {
            let text = try YAMLCodec.encode(
                devicesDocument(keys: [key]), replacingTopLevelKeys: ["devices"])
            XCTAssertEqual(text, "devices:\n  \(key): 1\n")
        }
    }

    func testAListItemsFirstKeyThatLooksLikeAFlowMappingIsOneEntry() throws {
        var document = YAMLCodec.emptyDocument()
        let item = YAMLCodec.YAMLValue.mapping(.init(entries: [
            .init(key: "{x}", value: .scalar(.int(1))), .init(key: "name", value: .scalar(.int(2)))]))
        document.root = .mapping(.init(entries: [
            .init(key: "security_agents", value: .sequence([item]))]))
        let text = try YAMLCodec.encode(document, replacingTopLevelKeys: ["security_agents"])
        let read = try YAMLCodec.decode(text)
        let items = try XCTUnwrap(read.root.mapping?.value(for: "security_agents")?.sequence)
        XCTAssertEqual(items.count, 1, text)
        XCTAssertEqual(items.first?.mapping?.entries.count, 2, text)
    }

    func testAFlowKeyWithAColonAndAHashSavesAsEntriesThatReadBackWhole() throws {
        let root = try workspaceRoot()
        let profile = newProfile()
        try write(
            "devices: {\"a: b\": 1, \"c #d\": 2, exclude_unmanaged: true}\n",
            profile: profile, root: root)
        let loaded = try ConfigService.load(profile: profile, workspaceRoot: root)
        var state = loaded.state
        state.excludeUnmanaged = false
        for _ in 0..<2 {
            _ = try ConfigService.save(
                profile: profile, state: state, existingDocument: loaded.document,
                workspaceRoot: root)
        }
        let once = try text(profile, root)
        let read = try YAMLCodec.decode(once)
        XCTAssertEqual(
            read.root.mapping?.value(for: "devices")?.mapping?.entries.count, 2, once)
        _ = try ConfigService.save(
            profile: profile, state: state, existingDocument: read, workspaceRoot: root)
        XCTAssertEqual(try text(profile, root), once, "saving again changes nothing")
    }

    // MARK: - A scoped write makes the workspace folder owner-only (entry 24)

    func testAScopedWriteThatCreatesTheWorkspaceFolderMakesItOwnerOnly() throws {
        let root = try workspaceRoot()
        let profile = newProfile()
        _ = try ConfigService.saveBlock(
            key: "charts", profile: profile, workspaceRoot: root
        ) { $0.set("x", value: .scalar(.int(1))) }
        let folder = try configURL(profile, root).deletingLastPathComponent()
        let mode = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions]
        XCTAssertEqual((mode as? NSNumber)?.intValue, 0o700)
    }
}
