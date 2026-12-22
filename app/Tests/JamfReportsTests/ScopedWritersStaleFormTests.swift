import XCTest
@testable import JamfReports

/// The Notifications card, Customize and the AI panel write the whole block from values they
/// read when they opened. A block another Mac changed since is not theirs to overwrite with those
/// older values: each scoped writer takes the block the form was built from and refuses with
/// `changedOnDisk` when the file's block differs, and writes nothing.
@MainActor
final class ScopedWritersStaleFormTests: XCTestCase {
    private let profile = "stale-form"
    private let original = """
        notify:
          enabled: true
          provider: teams
          url: https://example.invalid/mine
          detail: full
        charts:
          save_pngs: true
        html:
          with_workbook: false
        display:
          percent_decimals: 2
        ai:
          enabled: false
        retention:
          enabled: false

        """

    private func workspaceFile(containing text: String?) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-stale-form-\(UUID().uuidString)", isDirectory: true)
        let workspace = root.appendingPathComponent(profile, isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        addTeardownBlock {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: root)
        }
        let url = workspace.appendingPathComponent("config.yaml")
        if let text { try text.write(to: url, atomically: true, encoding: .utf8) }
        return url
    }

    private func assertChangedOnDisk(
        _ error: Error, file: StaticString = #filePath, line: UInt = #line
    ) {
        guard case ConfigService.ConfigError.changedOnDisk = error else {
            return XCTFail("expected changedOnDisk, got \(error)", file: file, line: line)
        }
    }

    /// Each writer with the block it owns, and the text a peer changes that block to.
    private func writers(
        _ bases: [String: ConfigBlockBase?]
    ) -> [(key: String, peer: String, write: () throws -> Void)] {
        let profile = self.profile
        return [
            ("notify", "notify:\n  enabled: true\n  url: https://example.invalid/theirs\n",
             { try NotifyConfigWriter.save(
                enabled: false, provider: "teams", url: "https://example.invalid/mine",
                detail: "full", profile: profile, ifBlockUnchangedFrom: bases["notify"] ?? nil) }),
            ("charts", "charts:\n  save_pngs: false\n",
             { try ChartsConfigWriter.save(
                ChartsOptions(savePNGs: true, perMajorCharts: false), profile: profile,
                ifBlockUnchangedFrom: bases["charts"] ?? nil) }),
            ("html", "html:\n  with_workbook: true\n",
             { try HTMLReportConfigWriter.save(
                withWorkbook: false, profile: profile,
                ifBlockUnchangedFrom: bases["html"] ?? nil) }),
            ("display", "display:\n  percent_decimals: 0\n",
             { try DisplayConfigWriter.save(
                percentDecimals: 2, profile: profile,
                ifBlockUnchangedFrom: bases["display"] ?? nil) }),
            ("ai", "ai:\n  enabled: true\n",
             { try AIConfigWriter.save(
                AIConfig(), profile: profile, ifBlockUnchangedFrom: bases["ai"] ?? nil) }),
        ]
    }

    func testEveryScopedWriterRefusesABlockAPeerChangedSinceTheFormRead() throws {
        let url = try workspaceFile(containing: original)
        var bases: [String: ConfigBlockBase?] = [:]
        for key in ["notify", "charts", "html", "display", "ai"] {
            let base = ConfigService.blockBase(key: key, profile: profile)
            XCTAssertTrue(base.readable, key)
            XCTAssertNotNil(base.value, "\(key): the fixture holds the block")
            bases[key] = base
        }
        for entry in writers(bases) {
            try original.write(to: url, atomically: true, encoding: .utf8)
            let peer = original.replacingOccurrences(
                of: try block(entry.key, in: original), with: entry.peer)
            try peer.write(to: url, atomically: true, encoding: .utf8)
            XCTAssertThrowsError(try entry.write(), entry.key) { self.assertChangedOnDisk($0) }
            XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), peer,
                           "\(entry.key): the peer's text is left exactly as it was")
        }
    }

    func testAPeerEditToAnotherBlockIsKeptAndTheSaveGoesThrough() throws {
        let url = try workspaceFile(containing: original)
        let base = ConfigService.blockBase(key: "notify", profile: profile)
        let peer = original.replacingOccurrences(
            of: "retention:\n  enabled: false\n", with: "retention:\n  enabled: true\n")
        try peer.write(to: url, atomically: true, encoding: .utf8)
        try NotifyConfigWriter.save(
            enabled: false, provider: "teams", url: "https://example.invalid/mine",
            detail: "full", profile: profile, ifBlockUnchangedFrom: base)
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("retention:\n  enabled: true"), text)
        XCTAssertTrue(try block("notify", in: text).contains("enabled: false"), text)
    }

    func testTheBlockASaveReturnsIsTheBaseForTheNextOne() throws {
        _ = try workspaceFile(containing: original)
        let base = ConfigService.blockBase(key: "notify", profile: profile)
        let first = try NotifyConfigWriter.save(
            enabled: false, provider: "teams", url: "https://example.invalid/mine",
            detail: "full", profile: profile, ifBlockUnchangedFrom: base)
        XCTAssertEqual(
            ConfigService.blockBase(key: "notify", profile: profile),
            ConfigBlockBase(value: first.block))
        XCTAssertNoThrow(try NotifyConfigWriter.save(
            enabled: true, provider: "teams", url: "https://example.invalid/second",
            detail: "full", profile: profile,
            ifBlockUnchangedFrom: ConfigBlockBase(value: first.block)))
        XCTAssertThrowsError(try NotifyConfigWriter.save(
            enabled: true, provider: "teams", url: "https://example.invalid/mine",
            detail: "full", profile: profile, ifBlockUnchangedFrom: base)) {
            self.assertChangedOnDisk($0)
        }
    }

    func testABlockThatWasAbsentWhenTheFormReadIsRefusedOnceAPeerAddsIt() throws {
        let url = try workspaceFile(containing: "retention:\n  enabled: false\n")
        let base = ConfigService.blockBase(key: "display", profile: profile)
        XCTAssertEqual(base, ConfigBlockBase(value: nil))
        XCTAssertNoThrow(try DisplayConfigWriter.save(
            percentDecimals: 0, profile: profile, ifBlockUnchangedFrom: base))
        try "retention:\n  enabled: false\ndisplay:\n  percent_decimals: 3\n"
            .write(to: url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try DisplayConfigWriter.save(
            percentDecimals: 0, profile: profile, ifBlockUnchangedFrom: base)) {
            self.assertChangedOnDisk($0)
        }
    }

    func testAFileThatWasAbsentWhenTheFormReadIsRefusedOnceAPeerCreatesIt() throws {
        let url = try workspaceFile(containing: nil)
        let base = ConfigService.blockBase(key: "notify", profile: profile)
        XCTAssertEqual(base, ConfigBlockBase(value: nil))
        try original.write(to: url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try NotifyConfigWriter.save(
            enabled: false, provider: "teams", url: "", detail: "full", profile: profile,
            ifBlockUnchangedFrom: base)) { self.assertChangedOnDisk($0) }
    }

    func testNoBaseKeepsTheWriteAsItWas() throws {
        let url = try workspaceFile(containing: original)
        try "notify:\n  enabled: true\n  url: https://example.invalid/theirs\n"
            .write(to: url, atomically: true, encoding: .utf8)
        XCTAssertNoThrow(try NotifyConfigWriter.save(
            enabled: false, provider: "teams", url: "", detail: "full", profile: profile))
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(try block("notify", in: text).contains("enabled: false"), text)
        XCTAssertFalse(text.contains("example.invalid/theirs"), "this write is the file's now")
    }

    /// A save that changes nothing still hands back the block as the file holds it, so the next
    /// save from the same form is compared with the file, not with nil.
    func testASaveThatChangesNothingHandsBackTheBlockAsTheNextBase() throws {
        _ = try workspaceFile(containing: original)
        let base = ConfigService.blockBase(key: "notify", profile: profile)
        let same = try NotifyConfigWriter.save(
            enabled: true, provider: "teams", url: "https://example.invalid/mine",
            detail: "full", profile: profile, ifBlockUnchangedFrom: base)
        XCTAssertEqual(same.block, base.value, "nothing changed, so the block is the base's")
        XCTAssertNotNil(same.block)
        XCTAssertNoThrow(try NotifyConfigWriter.save(
            enabled: false, provider: "teams", url: "https://example.invalid/mine",
            detail: "full", profile: profile,
            ifBlockUnchangedFrom: ConfigBlockBase(value: same.block)))
    }

    /// Customize writes three blocks in one Apply. A block a peer changed stops the Apply there:
    /// the blocks written before it are the file's now and the bases say so, so the next Apply
    /// does not refuse its own earlier write, and the blocks after it are not written.
    func testApplyStopsAtAChangedBlockAndKeepsTheBasesOfWhatItWrote() throws {
        let url = try workspaceFile(containing: original)
        var bases = CustomizeView.OptionBases.read(profile: profile)
        let peer = original.replacingOccurrences(
            of: "html:\n  with_workbook: false\n", with: "html:\n  with_workbook: true\n")
        try peer.write(to: url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try CustomizeView.writeOptions(
            ChartsOptions(savePNGs: false, perMajorCharts: false), withWorkbook: false,
            percentDecimals: 0, profile: profile, bases: &bases, noting: { _ in })) { error in
            // The charts block was written first, so the refusal at the html block arrives as a
            // partial apply that says nothing of the html or display settings was kept.
            guard let partial = error as? CustomizeView.PartialApply else {
                return XCTFail("expected PartialApply, got \(error)")
            }
            XCTAssertFalse(partial.htmlKept)
            self.assertChangedOnDisk(partial.underlying)
        }
        let text = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(text.contains("with_workbook: true"), "the peer's html block is kept")
        XCTAssertTrue(text.contains("percent_decimals: 2"), "the display block is not written")
        XCTAssertEqual(bases.charts, ConfigService.blockBase(key: "charts", profile: profile))
        XCTAssertNotEqual(bases.html, ConfigService.blockBase(key: "html", profile: profile))
    }

    func testApplyOnAnUnchangedFileWritesAllThreeAndAdvancesTheBases() throws {
        _ = try workspaceFile(containing: original)
        var bases = CustomizeView.OptionBases.read(profile: profile)
        try CustomizeView.writeOptions(
            ChartsOptions(savePNGs: false, perMajorCharts: false), withWorkbook: true,
            percentDecimals: 0, profile: profile, bases: &bases, noting: { _ in })
        XCTAssertEqual(bases.charts, ConfigService.blockBase(key: "charts", profile: profile))
        XCTAssertEqual(bases.html, ConfigService.blockBase(key: "html", profile: profile))
        XCTAssertEqual(bases.display, ConfigService.blockBase(key: "display", profile: profile))
        XCTAssertNoThrow(try CustomizeView.writeOptions(
            ChartsOptions(savePNGs: true, perMajorCharts: false), withWorkbook: false,
            percentDecimals: 1, profile: profile, bases: &bases, noting: { _ in }))
    }

    /// A form that opens on a file that does not load shows defaults. A save once a peer has
    /// fixed the file must not put those defaults over the block the file holds: the base of
    /// such a read refuses, even though the block itself never changed.
    func testAFileThatDoesNotLoadWhenTheFormReadGivesABaseThatRefuses() throws {
        let broken = "thresholds: not-a-mapping\n" + original
        let url = try workspaceFile(containing: broken)
        let base = ConfigService.blockBase(key: "notify", profile: profile)
        XCTAssertEqual(base.readable, false)
        // Repaired with no notify block: an absent block equals the unreadable base's nil, so
        // only the unreadable flag refuses this save.
        let repaired = "retention:\n  enabled: false\n"
        try repaired.write(to: url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try NotifyConfigWriter.save(
            enabled: false, provider: "teams", url: "", detail: "full", profile: profile,
            ifBlockUnchangedFrom: base)) { self.assertChangedOnDisk($0) }
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), repaired)
    }

    func testAFileThatIsNotYAMLWhenTheFormReadGivesABaseThatRefuses() throws {
        let url = try workspaceFile(containing: "display: [unclosed\n")
        let base = ConfigService.blockBase(key: "display", profile: profile)
        XCTAssertEqual(base.readable, false)
        let repaired = "retention:\n  enabled: false\n"
        try repaired.write(to: url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try DisplayConfigWriter.save(
            percentDecimals: 0, profile: profile, ifBlockUnchangedFrom: base)) {
            self.assertChangedOnDisk($0)
        }
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), repaired)
    }

    func testAFileThatStillDoesNotLoadAtSaveSaysSoNotThatItChanged() throws {
        _ = try workspaceFile(containing: "thresholds: not-a-mapping\n" + original)
        let base = ConfigService.blockBase(key: "notify", profile: profile)
        XCTAssertThrowsError(try NotifyConfigWriter.save(
            enabled: false, provider: "teams", url: "", detail: "full", profile: profile,
            ifBlockUnchangedFrom: base)) {
            guard case ConfigService.ConfigError.doesNotLoad = $0 else {
                return XCTFail("expected doesNotLoad, got \($0)")
            }
        }
    }

    func testCustomizeBasesBelongToTheProfileTheyWereReadFor() throws {
        _ = try workspaceFile(containing: original)
        XCTAssertTrue(CustomizeView.OptionBases.read(profile: profile).isFor(profile))
        XCTAssertFalse(CustomizeView.OptionBases.read(profile: profile).isFor("another"))
        XCTAssertFalse(CustomizeView.OptionBases().isFor(profile), "nothing read yet")
    }

    /// The text of top-level block `key` in `text`, through its last indented line.
    private func block(_ key: String, in text: String) throws -> String {
        let lines = text.components(separatedBy: "\n")
        let start = try XCTUnwrap(lines.firstIndex { $0 == "\(key):" })
        var end = start + 1
        while end < lines.count, lines[end].hasPrefix("  ") { end += 1 }
        return lines[start..<end].joined(separator: "\n") + "\n"
    }
}
