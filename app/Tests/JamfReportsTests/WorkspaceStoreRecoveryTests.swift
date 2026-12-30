import XCTest
@testable import JamfReports

/// `runFirstCollect` exit-code triage/run-recording and `restoreDefaultConfig`
/// preservation guarantees (post-2.2.1 review batch — both shipped untested).
@MainActor
final class WorkspaceStoreRecoveryTests: XCTestCase {

    /// The tick lock is a temporary file: these tests run against the real workspaces
    /// root, and the real lock is the background item's.
    private func makeStore(slug: String) -> WorkspaceStore {
        let store = WorkspaceStore()
        store.demoMode = false
        store.profile = slug
        _ = useTemporaryTickLock()
        return store
    }

    private func temporarySlug(_ stem: String) throws -> (slug: String, root: URL) {
        let slug = "jrc-test-\(stem)-\(UUID().uuidString.prefix(8))".lowercased()
        guard let root = ProfileService.workspaceURL(for: slug) else {
            throw XCTSkip("workspace root unavailable for test profile")
        }
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return (slug, root)
    }

    // MARK: - firstCollectToast triage

    func testFirstCollectToastTriage() {
        let success = WorkspaceStore.firstCollectToast(exitCode: 0)
        XCTAssertTrue(success.message.contains("complete"))

        let auth = WorkspaceStore.firstCollectToast(exitCode: CLIBridge.exitCodeUnauthorized)
        XCTAssertTrue(auth.message.contains("credentials expired"))

        // The #181 misattribution regression guard: exit 1 must NOT blame auth.
        let partial = WorkspaceStore.firstCollectToast(exitCode: 1)
        XCTAssertFalse(partial.message.contains("credentials"))
        XCTAssertTrue(partial.message.contains("Run History"))

        // When the run was not recorded, point at the app log — not a run log
        // that does not exist for this run.
        let unrecorded = WorkspaceStore.firstCollectToast(exitCode: 1, runRecorded: false)
        XCTAssertFalse(unrecorded.message.contains("Run History"))
        XCTAssertTrue(unrecorded.message.contains("app log"))
    }

    // MARK: - runTierRefresh

    /// 2.8.0 field pass: Refresh all collected every tier, yet the Overview scan
    /// prompt kept its launch-time verdict because only the prompt's own button
    /// re-probed `staleHeavyTiers`.
    func testRunTierRefreshReprobesTheHeavyTierPrompt() async throws {
        let (slug, root) = try temporarySlug("tierrefresh")
        pinSkipExpensiveCollectionsOff(self)
        let store = makeStore(slug: slug)
        let dataDir = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
        let computersDir = dataDir.appendingPathComponent("computers", isDirectory: true)
        try FileManager.default.createDirectory(at: computersDir, withIntermediateDirectories: true)
        let old = computersDir.appendingPathComponent("computers_old.json")
        try "[]".write(to: old, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -8 * 86_400)], ofItemAtPath: old.path
        )

        await store.checkHeavyTierStaleness()
        XCTAssertEqual(store.staleHeavyTiers, [.inventory, .scan], "precondition: prompt is up")

        await store.runTierRefresh(Set(CollectionTier.allCases)) { _, _, _ in
            try landHeavyTierSnapshots(in: dataDir)
            return 0
        }

        XCTAssertEqual(store.staleHeavyTiers, [],
                       "a refresh that landed every heavy-tier kind must clear the prompt")
    }

    // MARK: - runHeavyTierRefresh

    /// The prompt's own button cleared `staleHeavyTiers` on any exit 0, so a run whose
    /// scan kind failed while other kinds landed hid the prompt anyway. It now
    /// re-probes from disk like `runTierRefresh`. Runs under a temporary workspaces root,
    /// so nothing lands in the real one.
    func testRunHeavyTierRefreshKeepsATierWhoseKindDidNotLand() async throws {
        let temp = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("JRC-HeavyRefresh-\(UUID().uuidString)", isDirectory: true)
        setenv("JRC_TEST_WORKSPACES_ROOT", temp.path, 1)
        defer {
            unsetenv("JRC_TEST_WORKSPACES_ROOT")
            try? FileManager.default.removeItem(at: temp)
        }
        let slug = "heavyrefresh"
        let root = try XCTUnwrap(ProfileService.workspaceURL(for: slug))
        pinSkipExpensiveCollectionsOff(self)
        let store = makeStore(slug: slug)
        let dataDir = root.appendingPathComponent("jamf-cli-data", isDirectory: true)
        let computersDir = dataDir.appendingPathComponent("computers", isDirectory: true)
        try FileManager.default.createDirectory(at: computersDir, withIntermediateDirectories: true)
        let old = computersDir.appendingPathComponent("computers_old.json")
        try "[]".write(to: old, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -8 * 86_400)], ofItemAtPath: old.path
        )

        await store.checkHeavyTierStaleness()
        XCTAssertEqual(store.staleHeavyTiers, [.inventory, .scan], "precondition: prompt is up")

        // Exit 0, and every heavy-tier kind landed but `update-device-failures`, which the
        // collect records as failed.
        await store.runHeavyTierRefresh { _, _, _ in
            try landHeavyTierSnapshots(in: dataDir, skipping: ["update-device-failures"])
            StateFileStore(directory: try WorkspacePaths.stateDir(for: slug))
                .record(.failed(exitCode: 1), report: "update-device-failures", at: Date())
            return 0
        }

        XCTAssertEqual(store.staleHeavyTiers, [.scan],
                       "only the tier whose kinds all landed may leave the prompt")
    }

    // MARK: - runFirstCollect

    func testRunFirstCollectRecordsRunAndReportsPartialFailure() async throws {
        let (slug, root) = try temporarySlug("firstcollect")
        let store = makeStore(slug: slug)

        await store.runFirstCollect { _, onLine in
            onLine(.init(timestamp: Date(), level: .warn, text: "[warn] patch-status: exit 1"))
            return 1
        }

        let toast = try XCTUnwrap(store.toast)
        XCTAssertTrue(toast.message.contains("Run History"))
        XCTAssertFalse(toast.message.contains("credentials"))

        // "see Run History" must be true: the run log exists and holds the line.
        let logsDir = root.appendingPathComponent("automation/logs")
        let logs = (try? FileManager.default.contentsOfDirectory(atPath: logsDir.path)) ?? []
        let runLog = try XCTUnwrap(
            logs.first { $0.hasPrefix(WorkspaceStore.appCollectRunLabel + ".") },
            "first collect must record a Run History log"
        )
        let contents = try String(contentsOf: logsDir.appendingPathComponent(runLog), encoding: .utf8)
        XCTAssertTrue(contents.contains("[warn] patch-status: exit 1"))
    }

    func testRunFirstCollectSuccessToast() async throws {
        let (slug, _) = try temporarySlug("firstcollect-ok")
        let store = makeStore(slug: slug)

        await store.runFirstCollect { _, _ in 0 }

        XCTAssertTrue(store.toast?.message.contains("complete") ?? false)
    }

    func testRunFirstCollectThrownErrorSurfacesToast() async throws {
        let (slug, _) = try temporarySlug("firstcollect-throw")
        let store = makeStore(slug: slug)

        await store.runFirstCollect { _, _ in
            throw CLIBridgeError.executableNotFound
        }

        let toast = try XCTUnwrap(store.toast)
        XCTAssertTrue(toast.message.contains("Collect failed"))
    }

    func testRunFirstCollectBailIsNotSilent() async {
        let store = WorkspaceStore()
        store.demoMode = false
        store.profile = "INVALID\nSLUG"

        await store.runFirstCollect { _, _ in
            XCTFail("collect must not run for an invalid profile")
            return 0
        }

        XCTAssertNotNil(store.toast, "a refused button click must say something")
    }

    // MARK: - restoreDefaultConfig

    func testRestoreDefaultConfigPreservesBrokenFileAndReseeds() async throws {
        let (slug, root) = try temporarySlug("restore")
        let store = makeStore(slug: slug)

        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let config = root.appendingPathComponent("config.yaml")
        let brokenContent = "{{{{ not yaml at all"
        try Data(brokenContent.utf8).write(to: config)

        let failure = await store.restoreDefaultConfig()
        XCTAssertNil(failure)
        XCTAssertEqual(store.toast?.style, .success, store.toast?.message ?? "no toast")

        let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
        let backupName = try XCTUnwrap(
            names.first { $0.hasPrefix("config.yaml.broken-") },
            "the broken file must be preserved, never deleted"
        )
        let preserved = try String(
            contentsOf: root.appendingPathComponent(backupName), encoding: .utf8
        )
        XCTAssertEqual(preserved, brokenContent, "backup must be byte-identical")

        XCTAssertTrue(FileManager.default.fileExists(atPath: config.path))
        XCTAssertNoThrow(try ConfigLoader.load(from: config),
                         "the reseeded config must parse with the app's own loader")
    }

    private struct NoSpace: LocalizedError {
        var errorDescription: String? { "The disk is full." }
    }

    /// A store over a broken config.yaml, with what its folder holds under each name.
    private func brokenConfig(_ stem: String) throws -> (store: WorkspaceStore, root: URL) {
        let (slug, root) = try temporarySlug(stem)
        let store = makeStore(slug: slug)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("{{{{ mine".utf8).write(to: root.appendingPathComponent("config.yaml"))
        return (store, root)
    }

    private func configFiles(_ root: URL) throws -> [String: String] {
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
            .filter { $0.hasPrefix("config.yaml") }
        return Dictionary(uniqueKeysWithValues: try names.map {
            ($0.hasPrefix("config.yaml.broken-") ? "broken" : $0,
             try String(contentsOf: root.appendingPathComponent($0), encoding: .utf8))
        })
    }

    /// No default was written: the user's file is back under its own name, and the message says
    /// so with the reason.
    func testAResetThatWritesNothingPutsTheOldConfigBack() async throws {
        // Nil throws; a write that reports success and left no file is no default either.
        for wrote in [nil, false, true] as [Bool?] {
            let (store, root) = try brokenConfig("putback")
            let failure = await store.restoreDefaultConfig(reseed: { _ in
                guard let wrote else { throw NoSpace() }
                return wrote
            })
            XCTAssertEqual(
                failure, (wrote == nil ? "The disk is full." : "Could not write the default config.")
                    + " Your old config.yaml was put back.")
            XCTAssertEqual(try configFiles(root), ["config.yaml": "{{{{ mine"])
        }
    }

    /// Something is at config.yaml by then (a half-written default, another Mac's file): it is
    /// not replaced, and the message names where the old file stays.
    func testAResetNeverPutsTheOldConfigOverAFileThatIsThere() async throws {
        let (store, root) = try brokenConfig("taken")
        let config = root.appendingPathComponent("config.yaml")
        let failure = await store.restoreDefaultConfig(reseed: { _ in
            try Data("theirs".utf8).write(to: config)
            throw NoSpace()
        })
        XCTAssertEqual(try configFiles(root), ["config.yaml": "theirs", "broken": "{{{{ mine"])
        XCTAssertTrue(
            failure?.hasPrefix(
                "The disk is full. A config.yaml is there now, so your old one stays as "
                    + "config.yaml.broken-") == true, failure ?? "nil")
    }

    /// A share without a rename that never replaces: a look and a rename could put the old file
    /// over one another Mac just wrote, so it stays where it is and the message names it.
    func testAResetOnAShareWithoutTheExclusiveRenameLeavesTheOldConfigAside() async throws {
        let (store, root) = try brokenConfig("share")
        let failure = await AtomicInstall.$renameExclusive.withValue({ _, _ in ENOTSUP }) {
            await store.restoreDefaultConfig(reseed: { _ in throw NoSpace() })
        }
        XCTAssertEqual(try configFiles(root), ["broken": "{{{{ mine"])
        let kept = try XCTUnwrap(try FileManager.default.contentsOfDirectory(atPath: root.path)
            .first { $0.hasPrefix("config.yaml.broken-") })
        XCTAssertEqual(
            failure, "The disk is full. Your old config.yaml was moved aside as \(kept) and could "
                + "not be put back.")
    }

    /// Another Mac's config.yaml lands before the default is written: it is kept as it is, and
    /// the toast says that, never that the default was restored.
    func testAResetThatFindsAnotherConfigSaysItWasKept() async throws {
        let (store, root) = try brokenConfig("peer")
        let theirs = "jamf_cli:\n  profile: theirs\n  data_dir: jamf-cli-data\n"
        let failure = await store.restoreDefaultConfig(reseed: { profile in
            try Data(theirs.utf8).write(to: root.appendingPathComponent("config.yaml"))
            return try await WorkspaceStore.writeDefaultConfig(profile: profile)
        })
        XCTAssertNil(failure)
        XCTAssertEqual(try configFiles(root)["broken"], "{{{{ mine")
        XCTAssertEqual(try configFiles(root)["config.yaml"], theirs, "not one byte changed")
        let toast = try XCTUnwrap(store.toast)
        XCTAssertTrue(
            toast.message.hasPrefix("Another config.yaml was already in the workspace"),
            toast.message)
        XCTAssertTrue(toast.message.contains("config.yaml.broken-"), toast.message)
        XCTAssertEqual(toast.style, .warning)
    }

    /// The kept file cannot be put back (here it is gone): the message says that, and never that
    /// something else is at config.yaml.
    func testAResetThatCannotPutTheOldConfigBackSaysSo() async throws {
        let (store, root) = try brokenConfig("stuck")
        let failure = await store.restoreDefaultConfig(reseed: { _ in
            for name in try FileManager.default.contentsOfDirectory(atPath: root.path)
            where name.hasPrefix("config.yaml.broken-") {
                try FileManager.default.removeItem(at: root.appendingPathComponent(name))
            }
            throw NoSpace()
        })
        XCTAssertTrue(
            failure?.hasSuffix("and could not be put back.") == true, failure ?? "nil")
    }

    /// With no config.yaml to move, a failed reset names no old file.
    func testAResetWithNoOldConfigSaysOnlyWhyItFailed() async throws {
        let (store, root) = try brokenConfig("none")
        try FileManager.default.removeItem(at: root.appendingPathComponent("config.yaml"))
        let failure = await store.restoreDefaultConfig(reseed: { _ in false })
        XCTAssertEqual(failure, "Could not write the default config.")
        XCTAssertEqual(try configFiles(root), [:])
    }

    func testRestoreDefaultConfigIsNoOpInDemoMode() async {
        let store = WorkspaceStore()
        store.demoMode = true

        let failure = await store.restoreDefaultConfig()
        XCTAssertNil(failure)
    }
}
