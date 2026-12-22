import Foundation

/// Per-machine app state that is NOT workspace data: the schedule store, the
/// tick stamps and lock. Never inside a workspace — a workspace may be a synced
/// team folder, and schedules belong to one Mac.
enum AppSupport {
    static func directory(
        fileManager: FileManager = .default,
        home: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        let dir = resolved(home: home)
        try? fileManager.createDirectory(
            at: dir, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try? fileManager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        return dir
    }

    /// Where the store actually lives. A test root wins in DEBUG so a test can
    /// never write the developer's real store: the schedule records, the tick
    /// stamps and the lock all live here, and a test that took the lock would
    /// block a real ticker wake. A test that sets no root still gets a
    /// directory of its own rather than the real one, in every build: only the
    /// environment variable is DEBUG-only.
    static func resolved(home: URL) -> URL {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        if let root = environment["JRC_TEST_WORKSPACES_ROOT"], !root.isEmpty {
            return URL(fileURLWithPath: root, isDirectory: true)
                .appendingPathComponent(".app-support", isDirectory: true)
        }
        #endif
        if NSClassFromString("XCTestCase") != nil,
           home.standardizedFileURL
               == FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL {
            return testProcessDirectory
        }
        return home.appendingPathComponent(
            "Library/Application Support/JamfReports", isDirectory: true)
    }

    /// The preferences the app and its tick share on one Mac: the stored automation policy, the
    /// schedule-import flag and every setting the app keeps. The standard preferences in the
    /// app. A test process gets its own, held in memory (`InMemoryDefaults`): every `swift test`
    /// on a Mac shares the test tool's preferences domain, so a run in another checkout could set
    /// a value under a test that is running, and a file of the process's own was read back stale
    /// on CI. Every read and write the code makes by name goes through this one
    /// (`DefaultsClassScanTests` pins it); the views' `@AppStorage` properties read the standard
    /// preferences without naming them.
    /// `nonisolated(unsafe)`: UserDefaults is documented thread-safe, but the SDK has not
    /// marked it Sendable.
    nonisolated(unsafe) static let defaults = makeDefaults(
        underTest: NSClassFromString("XCTestCase") != nil)

    /// Split from `defaults` so a test can reach the branch the app takes.
    static func makeDefaults(underTest: Bool) -> UserDefaults {
        guard underTest else { return .standard }
        // The suite name only binds what `InMemoryDefaults` does not override, and a name that is
        // an absolute path keeps even that file out of the user's Preferences folder.
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("jrc-defaults-\(UUID().uuidString)").path
        // Stops rather than falls back: a test on the standard preferences reads and removes the
        // Mac's real values, and a filtered run skips the scan that would notice.
        guard let suite = InMemoryDefaults(suiteName: path) else {
            preconditionFailure("InMemoryDefaults(suiteName:) returned nil under test")
        }
        // A Mac that has launched the app has run the legacy import. A test that wants it clears
        // the flag and names its own agents folder, so none reads or removes the real one.
        suite.set(true, forKey: ScheduleImport.defaultsKey)
        return suite
    }

    /// One per test process, so state written early in a run is read back later in it.
    private static let testProcessDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("jrc-app-support-\(UUID().uuidString)", isDirectory: true)
}
