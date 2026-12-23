import XCTest
@testable import JamfReports

final class EnvironmentDoctorRowsTests: XCTestCase {
    private func env(
        _ yaml: String, ws: String = "ws"
    ) throws -> (EnvironmentProfiles, ReportConfig) {
        let config = try ConfigLoader.loadFromString(yaml)
        return (EnvironmentProfiles.resolve(config: config, workspace: ws), config)
    }

    func testTwoMDMsFail() throws {
        let (e, _) = try env("profiles:\n  jamf_pro: ws\n  jamf_school: ws\n")
        XCTAssertEqual(
            ConfigDoctorService.cannotRunRows(environment: e, workspace: "ws").map(\.id),
            ["environment.two_mdms"])
        let (one, _) = try env("profiles:\n  jamf_pro: ws\n")
        XCTAssertTrue(ConfigDoctorService.cannotRunRows(environment: one, workspace: "ws").isEmpty)
    }

    /// The other two blocks nothing runs under. What to do depends on whose login the slot is.
    func testABlockWithNoLoginOrAnotherWorkspacesFails() throws {
        func row(_ yaml: String) throws -> DoctorRow {
            let (e, _) = try env(yaml)
            let rows = ConfigDoctorService.cannotRunRows(environment: e, workspace: "ws")
            XCTAssertEqual(rows.map(\.severity), [.fail], yaml)
            return try XCTUnwrap(rows.first)
        }
        for yaml in ["profiles: {}\n", "profiles:\n  platform: ws-API\n"] {
            XCTAssertEqual(try row(yaml).id, "environment.no_login", yaml)
        }
        let protect = try row("profiles:\n  protect: protect\n")
        XCTAssertEqual(protect.id, "environment.other_login")
        XCTAssertTrue(protect.title.contains("profiles.protect"))
        // Whether it is a Protect-only workspace or lost its Jamf Pro line, the file cannot say.
        XCTAssertTrue(protect.hint?.contains("Data Sources") == true, "\(protect)")
        XCTAssertTrue(protect.hint?.contains("`profiles.jamf_pro`") == true, "\(protect)")
        let pro = try row("profiles:\n  jamf_pro: other\n  protect: p\n")
        XCTAssertTrue(pro.hint?.contains("Set `profiles.jamf_pro` to ws") == true, "\(pro)")
        XCTAssertTrue(pro.detail.contains("'other'"))
    }

    func testOldKeysUnderABlockAreNamed() throws {
        let (e, c) = try env("profiles:\n  jamf_pro: ws\nprotect:\n  enabled: true\n  profile: p\n")
        let rows = ConfigDoctorService.oldKeyRows(environment: e, config: c)
        XCTAssertEqual(rows.map(\.id), ["environment.old_keys"])
        XCTAssertTrue(rows[0].detail.contains("protect.profile"))
        let (legacy, lc) = try env("protect:\n  enabled: true\n  profile: p\n")
        XCTAssertTrue(ConfigDoctorService.oldKeyRows(environment: legacy, config: lc).isEmpty,
                      "without a block the old keys are live")
    }

    func testASlotProfileJamfCLIDoesNotListWarns() throws {
        let (e, _) = try env("profiles:\n  jamf_pro: ws\n  platform: ws-API\n")
        XCTAssertEqual(ConfigDoctorService.unknownSlotProfileRows(
            environment: e, listed: ["ws"]).map(\.id), ["environment.unknown_profile"])
        XCTAssertTrue(ConfigDoctorService.unknownSlotProfileRows(
            environment: e, listed: ["ws", "ws-API"]).isEmpty)
        XCTAssertTrue(ConfigDoctorService.unknownSlotProfileRows(
            environment: e, listed: nil).isEmpty, "could not ask: no row")
    }

    func testAProfileInTwoEnvironmentsFails() throws {
        let (e, _) = try env("profiles:\n  jamf_pro: ws\n  protect: shared-P\n")
        let (o, _) = try env("profiles:\n  jamf_pro: other\n  protect: shared-P\n", ws: "other")
        XCTAssertEqual(ConfigDoctorService.profileSharedRows(
            profile: "ws", environment: e, others: [("other", o)],
            confirmed: { _, _, _ in true }).map(\.id),
            ["environment.profile_shared"])
        XCTAssertTrue(ConfigDoctorService.profileSharedRows(
            profile: "ws", environment: e, others: [],
            confirmed: { _, _, _ in true }).isEmpty)
    }

    func testAnUnconfirmedSlotNamesNoOtherWorkspace() throws {
        let (e, _) = try env("profiles:\n  jamf_pro: ws\n  protect: shared-P\n")
        let (o, _) = try env("profiles:\n  jamf_pro: other\n  protect: shared-P\n", ws: "other")
        for unconfirmed in ["ws", "other"] {
            XCTAssertTrue(ConfigDoctorService.profileSharedRows(
                profile: "ws", environment: e, others: [("other", o)],
                confirmed: { workspace, _, _ in workspace != unconfirmed }).isEmpty)
        }
    }

    func testAPlatformSlotOnAnotherJamfProNamesBothHosts() throws {
        let (e, _) = try env("profiles:\n  jamf_pro: ws\n  platform: ws-API\n")
        let rows = ConfigDoctorService.platformHostRows(
            profile: "ws", environment: e,
            hosts: ("https://a.jamfcloud.com", "https://b.jamfcloud.com"))
        XCTAssertEqual(rows.map(\.id), ["environment.platform_host"])
        XCTAssertTrue(rows[0].detail.contains("a.jamfcloud.com"))
        XCTAssertTrue(rows[0].detail.contains("b.jamfcloud.com"))
        XCTAssertTrue(ConfigDoctorService.platformHostRows(
            profile: "ws", environment: e,
            hosts: ("https://a.jamfcloud.com", "https://a.jamfcloud.com")).isEmpty)
        XCTAssertTrue(ConfigDoctorService.platformHostRows(
            profile: "ws", environment: e, hosts: nil).isEmpty)
    }

    func testTheProtectSlotIsCheckedToo() throws {
        let (e, _) = try env("profiles:\n  jamf_pro: ws\n  protect: ws-P\n")
        let rows = ConfigDoctorService.unknownSlotProfileRows(environment: e, listed: ["ws"])
        XCTAssertEqual(rows.map(\.id), ["environment.unknown_profile"])
        XCTAssertTrue(rows[0].detail.contains("Jamf Protect"))
    }

    func testASecurityCloudProfileInTwoEnvironmentsFails() throws {
        let (e, _) = try env("profiles:\n  jamf_pro: ws\n  security_cloud: sc\n")
        let (o, _) = try env("profiles:\n  jamf_pro: other\n  security_cloud: sc\n", ws: "other")
        XCTAssertEqual(ConfigDoctorService.profileSharedRows(
            profile: "ws", environment: e, others: [("other", o)],
            confirmed: { _, _, _ in true }).map(\.id),
            ["environment.profile_shared"])
    }

    func testAJamfProSlotNamingAnotherLoginIsNeverProbed() throws {
        let (own, _) = try env("profiles:\n  jamf_pro: ws\n  platform: ws-API\n")
        XCTAssertEqual(ConfigDoctorService.platformProbeTarget(profile: "ws", environment: own),
                       "ws-API")
        let (peer, _) = try env("profiles:\n  jamf_pro: other\n  platform: ws-API\n")
        XCTAssertNil(ConfigDoctorService.platformProbeTarget(profile: "ws", environment: peer))
    }

    func testPlatformEqualToJamfProGivesNoHostRow() throws {
        let (e, _) = try env("profiles:\n  jamf_pro: ws\n  platform: ws\n")
        XCTAssertTrue(ConfigDoctorService.platformHostRows(
            profile: "ws", environment: e,
            hosts: ("https://a.jamfcloud.com", "https://b.jamfcloud.com")).isEmpty)
    }

    func testProbesOffAsksJamfCLINothing() throws {
        let (_, c) = try env("profiles:\n  jamf_pro: ws\n  platform: ws-API\n  protect: ws-P\n")
        XCTAssertTrue(ConfigDoctorService.platformHostRows(
            profile: "ws", config: c, includeProbes: false).isEmpty)
        XCTAssertTrue(ConfigDoctorService.unknownSlotProfileRows(
            profile: "ws", config: c, includeProbes: false).isEmpty)
    }

    func testAnotherLocalWorkspaceNameIsRedactedFromARunLogLine() throws {
        let line = "[fail] environment.profile_shared: it is profiles.protect in 'Fabrikam'"
        let out = LogRedactor.redactedForSharing(
            line, profile: "ws", scopeIDs: { _ in [] }, serverHosts: { _ in [] },
            localWorkspaces: { ["Fabrikam"] })
        XCTAssertFalse(out.contains("Fabrikam"), out)
    }

    func testOnlyLongEnoughOtherWorkspaceNamesAreSeeded() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("jrc-seed-\(UUID().uuidString)")
        for name in ["dev", "Fabri"] {
            try fm.createDirectory(
                at: root.appendingPathComponent(name), withIntermediateDirectories: true)
            fm.createFile(
                atPath: root.appendingPathComponent("\(name)/config.yaml").path, contents: Data())
        }
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT"); try? fm.removeItem(at: root) }
        let out = LogRedactor.redactedForSharing(
            "dev failed; Fabri failed", profile: "ws", scopeIDs: { _ in [] },
            serverHosts: { _ in [] })
        XCTAssertTrue(out.contains("dev"), "3 characters would mask a common word: \(out)")
        XCTAssertFalse(out.contains("Fabri"), out)
    }

    func testTheRealScanSeedsOnlyFoldersWithAConfig() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-seed-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(
            at: root.appendingPathComponent("Fabrikam"), withIntermediateDirectories: true)
        try fm.createDirectory(
            at: root.appendingPathComponent("datafolder"), withIntermediateDirectories: true)
        fm.createFile(
            atPath: root.appendingPathComponent("Fabrikam/config.yaml").path, contents: Data())
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT"); try? fm.removeItem(at: root) }
        let forms = LogRedactor.localWorkspaceNameForms()
        XCTAssertTrue(forms.contains("Fabrikam"))
        XCTAssertFalse(forms.contains("datafolder"))
    }

    func testTheScanCapsAfterFilteringToWorkspaces() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("jrc-cap-\(UUID().uuidString)")
        for index in 0..<3000 {
            try fm.createDirectory(
                at: root.appendingPathComponent("data\(index)"), withIntermediateDirectories: true)
        }
        try fm.createDirectory(
            at: root.appendingPathComponent("zzzcorp"), withIntermediateDirectories: true)
        fm.createFile(
            atPath: root.appendingPathComponent("zzzcorp/config.yaml").path, contents: Data())
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT"); try? fm.removeItem(at: root) }
        XCTAssertTrue(LogRedactor.localWorkspaceNameForms().contains("zzzcorp"))
    }

    func testTheFilePrefixIsSeededAndTheDefaultIsNot() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("jrc-prefix-\(UUID().uuidString)")
        try fm.createDirectory(
            at: root.appendingPathComponent("Fabrikam"), withIntermediateDirectories: true)
        try "output:\n  file_prefix: acmecorp\n".write(
            to: root.appendingPathComponent("Fabrikam/config.yaml"), atomically: true, encoding: .utf8)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT"); try? fm.removeItem(at: root) }
        let shared = LogRedactor.redactedForSharing(
            "wrote acmecorp_report_Fabrikam_2026.xlsx", profile: "Fabrikam",
            scopeIDs: { _ in [] }, serverHosts: { _ in [] }, localWorkspaces: { [] })
        XCTAssertFalse(shared.contains("acmecorp"), shared)
        XCTAssertFalse(LogRedactor.profileNameForms(
            of: "Other", environment: EnvironmentProfiles()).contains("jamf"))
    }

    /// A bundle made to debug a config the full decode rejects must still scrub the prefix.
    func testTheFilePrefixIsSeededFromAConfigTheFullDecodeRejects() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("jrc-prefix-\(UUID().uuidString)")
        try fm.createDirectory(
            at: root.appendingPathComponent("Fabrikam"), withIntermediateDirectories: true)
        let config = root.appendingPathComponent("Fabrikam/config.yaml")
        try "output:\n  file_prefix: acmecorp\nnotify: \"not a mapping\"\n"
            .write(to: config, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try ConfigLoader.load(from: config), "the full decode must reject it")
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT"); try? fm.removeItem(at: root) }
        let shared = LogRedactor.redactedForSharing(
            "wrote acmecorp_report_Fabrikam_2026.xlsx", profile: "Fabrikam",
            scopeIDs: { _ in [] }, serverHosts: { _ in [] }, localWorkspaces: { [] })
        XCTAssertFalse(shared.contains("acmecorp"), shared)
        XCTAssertEqual(ExportNaming.filePrefix(profile: "Fabrikam"), "acmecorp")
    }

    /// A config.yaml no reader can use (here a link) names no login; the pin this Mac made
    /// when the file could be read still holds the Protect login it named, and a bundle made to
    /// debug that file hides it.
    func testTheLoginsThisMacPinnedAreSeededForAConfigNoReaderCanUse() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("jrc-pinlogin-\(UUID().uuidString)")
        try fm.createDirectory(
            at: root.appendingPathComponent("Fabrikam"), withIntermediateDirectories: true)
        let elsewhere = root.appendingPathComponent("elsewhere.yaml")
        try "protect:\n  profile: fabrikam-protect\n".write(
            to: elsewhere, atomically: true, encoding: .utf8)
        try fm.createSymbolicLink(
            at: root.appendingPathComponent("Fabrikam/config.yaml"), withDestinationURL: elsewhere)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        // After the root is set: the app's support folder moves with it under a test.
        let appSupport = AppSupport.resolved(home: fm.homeDirectoryForCurrentUser)
        var pin = try JSONDecoder().decode(SharedConfigPin.self, from: Data("{}".utf8))
        pin.protectProfile = "fabrikam-protect"
        pin.platformProfile = "fabrikam-platform"
        let store = try XCTUnwrap(
            SharedConfigPin.storeURL(workspace: "Fabrikam", appSupport: appSupport))
        try fm.createDirectory(
            at: store.deletingLastPathComponent(), withIntermediateDirectories: true)
        try SharedConfigPin.save(pin, profile: "Fabrikam", appSupport: appSupport)
        defer {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? fm.removeItem(at: root)
        }
        XCTAssertNotNil(EnvironmentProfiles.read(workspace: "Fabrikam").unreadable)
        XCTAssertEqual(
            SharedConfigPin.load(profile: "Fabrikam", appSupport: appSupport)?.protectProfile,
            "fabrikam-protect")
        let forms = LogRedactor.profileNameForms(of: "Fabrikam")
        XCTAssertTrue(forms.contains("fabrikam-protect"), "\(forms)")
        XCTAssertTrue(forms.contains("fabrikam-platform"), "\(forms)")
    }

    /// The seed matches whole words in any case, so a prefix spelled like the default, a year or a
    /// date, or a word the logs are made of is not seeded: it would mask that text everywhere.
    func testAFilePrefixThatWouldMaskOrdinaryTextSeedsNothing() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("jrc-prefix-\(UUID().uuidString)")
        try fm.createDirectory(
            at: root.appendingPathComponent("Fabrikam"), withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT"); try? fm.removeItem(at: root) }
        let line = "Jamf Pro: report failed on 2026-12-20 for 2026"
        for typed in ["JAMF", "2026", "2026-12-20", "Report", "failed"] {
            try "output:\n  file_prefix: \"\(typed)\"\n".write(
                to: root.appendingPathComponent("Fabrikam/config.yaml"),
                atomically: true, encoding: .utf8)
            XCTAssertEqual(ExportNaming.filePrefix(profile: "Fabrikam"), typed)
            let shared = LogRedactor.redactedForSharing(
                line, profile: "Fabrikam", scopeIDs: { _ in [] }, serverHosts: { _ in [] },
                localWorkspaces: { [] })
            XCTAssertEqual(shared, line, "a prefix \(typed) masked ordinary text")
        }
        try "output:\n  file_prefix: q4acme\n".write(
            to: root.appendingPathComponent("Fabrikam/config.yaml"),
            atomically: true, encoding: .utf8)
        let masked = LogRedactor.redactedForSharing(
            "wrote q4acme_report_Fabrikam.xlsx", profile: "Fabrikam", scopeIDs: { _ in [] },
            serverHosts: { _ in [] }, localWorkspaces: { [] })
        XCTAssertFalse(masked.contains("q4acme"), masked)
    }

    func testNoProfileSeedsNoLocalWorkspaces() {
        let out = LogRedactor.redactedForSharing(
            "Fabrikam", profiles: [], scopeIDs: { _ in [] }, serverHosts: { _ in [] },
            localWorkspaces: { ["Fabrikam"] })
        XCTAssertEqual(out, "Fabrikam")
    }

    /// A workspace named like a word the logs use is not masked, so `[partial]` stays readable.
    func testAWorkspaceNamedLikeALogWordDoesNotMaskThatWord() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("jrc-seed-\(UUID().uuidString)")
        for name in ["Test", "partial", "Fabri"] {
            try fm.createDirectory(
                at: root.appendingPathComponent(name), withIntermediateDirectories: true)
            fm.createFile(
                atPath: root.appendingPathComponent("\(name)/config.yaml").path, contents: Data())
        }
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT"); try? fm.removeItem(at: root) }
        let forms = LogRedactor.localWorkspaceNameForms()
        XCTAssertFalse(forms.contains("Test") || forms.contains("partial"), "\(forms)")
        XCTAssertTrue(forms.contains("Fabri"))
        let out = LogRedactor.redactedForSharing(
            "[partial] test failed; Fabri failed", profile: "ws", scopeIDs: { _ in [] },
            serverHosts: { _ in [] })
        XCTAssertTrue(out.contains("[partial] test failed"), out)
        XCTAssertFalse(out.contains("Fabri"), out)
    }

    // MARK: - environment.protect_match

    private func matchRows(_ yaml: String, _ met: Int?, of: Int = 0) throws -> [DoctorRow] {
        let (e, _) = try env(yaml)
        return ConfigDoctorService.protectMatchRows(
            environment: e, matched: met.map { MobileSummary.Share(met: $0, of: of) })
    }

    func testProtectMatchRowMatrix() throws {
        let pro = "profiles:\n  jamf_pro: ws\n  protect: ws-P\n"
        XCTAssertTrue(try matchRows("profiles:\n  jamf_pro: ws\n", 0, of: 10).isEmpty, "no Protect")
        XCTAssertTrue(try matchRows(pro, nil).isEmpty, "pair absent")
        XCTAssertTrue(try matchRows(pro, 0, of: 4).isEmpty, "too few")
        XCTAssertEqual(try matchRows(pro, 2, of: 5).map(\.id), ["environment.protect_match"])
        XCTAssertEqual(try matchRows(pro, 2, of: 5).map(\.severity), [.warn])
        XCTAssertTrue(try matchRows(pro, 5, of: 10).isEmpty, "exactly half")
        XCTAssertEqual(try matchRows(pro, 999, of: 2000).count, 1, "49.95% is not 50%")
        XCTAssertTrue(try matchRows(pro, Int.max, of: Int.max).isEmpty, "no overflow")
        XCTAssertEqual(try matchRows(pro, 1, of: Int.max).count, 1, "no overflow")
        XCTAssertTrue(try matchRows("profiles:\n  protect: ws-P\n", 0, of: 10).isEmpty,
                      "Protect-only")
    }

    /// The rule moved to `Share.isLowMatch`; the row answers as it did at every edge.
    func testProtectMatchRowUnchangedAtEveryEdge() throws {
        let pro = "profiles:\n  jamf_pro: ws\n  protect: ws-P\n"
        for (met, of, warns) in [(0, 4, false), (4, 4, false), (5, 5, false), (2, 5, true),
                                 (3, 5, false), (5, 10, false), (4, 10, true), (0, 5, true)] {
            XCTAssertEqual(try matchRows(pro, met, of: of).count, warns ? 1 : 0, "\(met) of \(of)")
            XCTAssertEqual(MobileSummary.Share(met: met, of: of).isLowMatch, warns, "\(met) of \(of)")
        }
    }

    /// `check` hides the logins these rows are about, so each one names the key to open.
    func testTheRowsAboutAWrongLoginNameTheKeyToOpen() throws {
        let block = "profiles:\n  jamf_pro: ws\n  protect: ws-P\n"
        let (e, _) = try env(block)
        let unknown = try XCTUnwrap(
            ConfigDoctorService.unknownSlotProfileRows(environment: e, listed: ["ws"]).first)
        XCTAssertTrue(unknown.title.contains("profiles.protect"), unknown.title)
        let match = try XCTUnwrap(matchRows(block, 1, of: 8).first)
        XCTAssertTrue(match.hint?.contains("Check profiles.protect in config.yaml.") == true,
                      match.hint ?? "")
        let old = try XCTUnwrap(
            matchRows("protect:\n  enabled: true\n  profile: ws-P\n", 1, of: 8).first)
        XCTAssertTrue(old.hint?.contains("Check protect.profile in config.yaml.") == true,
                      old.hint ?? "")
        let (_, legacy) = try env("jamf_cli:\n  profile: other\n")
        let owner = try XCTUnwrap(
            ConfigDoctorService.profileOwnerRows(profile: "ws", config: legacy).first)
        XCTAssertTrue(owner.title.contains("jamf_cli.profile"), owner.title)
    }

    func testProtectMatchRowNamesCountsProfileAndProductWithoutIdentifiers() throws {
        let row = try XCTUnwrap(matchRows(
            "profiles:\n  jamf_school: ws\n  protect: ws-P\n", 1, of: 8).first)
        XCTAssertTrue(row.detail.contains("1 of 8"))
        XCTAssertTrue(row.detail.contains("ws-P"))
        XCTAssertTrue(row.detail.contains("Jamf School"))
        XCTAssertTrue(row.hint?.contains("another environment") ?? false)
    }

    /// The live wrapper reads the newest summary; one older than a week is not a current figure.
    func testProtectMatchRowIsSilentOnAStaleSummary() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("match-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: root.appendingPathComponent("ws"), withIntermediateDirectories: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", root.path, 1)
        defer { unsetenv("JRC_TEST_WORKSPACES_ROOT"); try? FileManager.default.removeItem(at: root) }
        let config = try ConfigLoader.loadFromString(
            "profiles:\n  jamf_pro: ws\n  protect: ws-P\n")
        let dir = try WorkspacePaths.summariesDir(for: "ws")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func write(daysAgo: Int) throws {
            for file in try FileManager.default.contentsOfDirectory(atPath: dir.path) {
                try FileManager.default.removeItem(at: dir.appendingPathComponent(file))
            }
            let day = SummaryJSONParser.dateFormatter.string(
                from: Date().addingTimeInterval(Double(-daysAgo) * 86_400))
            let summary = DailySummary(
                date: day, totalDevices: 10, fileVaultPct: nil, compliancePct: nil,
                staleCount: nil, osCurrentPct: nil, crowdstrikePct: nil, patchPct: nil,
                source: "jamf-cli"
            ).withEnvironment(
                products: nil,
                protect: .init(computers: .init(count: 5, matched: .init(met: 2, of: 5))))
            XCTAssertTrue(ReportEngine.writeSummaryFile(
                summary, to: dir.appendingPathComponent("summary_\(day).json"), onLine: nil))
        }
        try write(daysAgo: 0)
        XCTAssertEqual(
            ConfigDoctorService.protectMatchRows(profile: "ws", config: config).map(\.id),
            ["environment.protect_match"])
        try write(daysAgo: 30)
        XCTAssertTrue(ConfigDoctorService.protectMatchRows(profile: "ws", config: config).isEmpty)
        // A future-dated summary a peer wrote is neither newest nor read.
        try write(daysAgo: -3_000)
        XCTAssertNil(SummaryJSONParser.newestSummaryDay(profile: "ws"))
        XCTAssertTrue(ConfigDoctorService.protectMatchRows(profile: "ws", config: config).isEmpty)
    }
}
