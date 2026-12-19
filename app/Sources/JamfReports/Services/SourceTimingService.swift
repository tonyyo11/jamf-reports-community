import Foundation

/// Runs chosen Data Sources rows one at a time under `jamf-cli -v`, reads each command's per-call
/// timing from its stderr (`SourceTimingParser`) and keeps the newest run per Mac and workspace in
/// the per-user diagnostics folder, outside the workspace, so the next diagnostic bundle can
/// include it. Nothing here writes a snapshot, a `state/` file or a run record: a timing run
/// must not feed the timeout hold, the slow-last order or the due check.
enum SourceTimingService {
    static let fileName = "source-timing.json"

    /// Why a run did not start. The messages are shown on the card.
    enum Refusal: Error, Equatable {
        /// jamf-cli is older than `-v`'s lines (nil: not found).
        case needsNewerJamfCLI(installed: String?)
        /// `CollectRouter.runRefusal`'s answer for the workspace.
        case blocked(String)
        /// None of the ticked rows is in the plan rebuilt now.
        case nothingToTime
        case tooManyCommands
    }

    /// What the plan rebuilt at run start says about the workspace.
    struct Current: Sendable {
        var plan: CollectSourcesPlan
        /// The logins collect uses for the Protect and Security Cloud rows.
        var protectLogin: String?
        var securityCloudLogin: String?
        var staleDays: Int

        func login(for source: CollectSourcesPlan.Source, workspace: String) -> String? {
            switch source.product {
            case .jamfPro, .school: workspace
            case .protect: protectLogin
            case .securityCloud: securityCloudLogin
            case .platformAPI, .other: nil
            }
        }
    }

    /// The run's reads of the outside world, so a test supplies its own.
    struct Dependencies: Sendable {
        var installedVersion: @Sendable () async -> String?
        /// The workspace as the config is now: the run refusal (nil when the run may start) and
        /// the plan, given the version just read.
        var current: @Sendable (_ profile: String, _ installedVersion: String?)
            -> (refusal: String?, current: Current)
        var directory: @Sendable (_ profile: String) throws -> URL
        /// Every server host and tenant ID the redactor must hide for `profile`.
        var scopeIDs: @Sendable (_ profile: String) -> [String]
        var serverHosts: @Sendable (_ profile: String) -> [String]
        /// The path components of `profile`'s configured server URL (`/acmecorp` of a self-hosted
        /// `https://host/acmecorp`), which jamf-cli puts in front of every request path.
        var basePaths: @Sendable (_ profile: String) -> [[String]]
        var localWorkspaces: @Sendable () -> [String]

        static let live = Dependencies(
            installedVersion: {
                guard let binary = ExecutableLocator.locate("jamf-cli") else { return nil }
                return await JamfCLIInstaller.installedVersionOffMain(at: binary)
            },
            current: { profile, version in
                liveCurrent(profile: profile, installedVersion: version)
            },
            directory: { try WorkspacePaths.diagnosticsDir(for: $0) },
            scopeIDs: { DiagnosticBundleService.scopeIDs(profile: $0) },
            serverHosts: { DiagnosticBundleService.serverHosts(profile: $0) },
            basePaths: { DiagnosticBundleService.serverBasePaths(profile: $0) },
            localWorkspaces: { LogRedactor.localWorkspaceNameForms() })
    }

    struct Progress: Equatable, Sendable {
        /// 1-based position among the commands that run, and how many run.
        var position: Int
        var total: Int
        var command: String
    }

    enum Saved: Equatable, Sendable {
        case file(URL)
        /// Nothing was measured (every command was refused, failed to start or was stopped
        /// before it began), so the last good result stays on disk.
        case notKept
        /// The write failed (logged).
        case failed
    }

    struct Result: Sendable {
        var record: SourceTiming
        var saved: Saved
        /// For a ticked kind the rebuilt plan no longer runs, the plan's reason, when it has one.
        var skipReasons: [String: String]
    }

    // MARK: - Run

    /// Times `kinds` (at most `SourceTiming.commandCap`), in order. Checks the gate again here:
    /// the binary, the config and the attached logins can change while the card is open. A kind
    /// that is no longer in the plan is recorded as `skipped` and never run; each other kind runs
    /// as the login the rebuilt plan names for it. Cancelling the task stops the command running
    /// and records the rest as `cancelled`.
    static func run(
        profile: String, kinds requested: [String], executor: any CLIExecutor,
        dependencies: Dependencies = .live, now: Date = Date(),
        onProgress: @escaping @Sendable (Progress) -> Void = { _ in }
    ) async throws -> Result {
        guard requested.count <= SourceTiming.commandCap else { throw Refusal.tooManyCommands }
        // One command per kind: a repeated kind would run twice and keep one of the two.
        let kinds = requested.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        let version = await dependencies.installedVersion()
        guard JamfCLIInstaller.supports(SourceTiming.minimumJamfCLI, installed: version) else {
            throw Refusal.needsNewerJamfCLI(installed: version)
        }
        let (refusal, current) = dependencies.current(profile, version)
        if let refusal { throw Refusal.blocked(refusal) }
        let timeable = Dictionary(
            current.plan.timeableSources.map { ($0.kind, $0) },
            uniquingKeysWith: { first, _ in first })
        let rows = kinds.compactMap { timeable[$0] }
        guard !rows.isEmpty else { throw Refusal.nothingToTime }

        let redactor = PathRedactor(profile: profile, current: current, rows: rows,
                                    dependencies: dependencies)
        let timed: [String: SourceTiming.Command] = try await CLIBridge.holdingTickLock(
            purpose: .timing
        ) {
            var results: [String: SourceTiming.Command] = [:]
            for (offset, source) in rows.enumerated() {
                guard let login = current.login(for: source, workspace: profile) else { continue }
                if Task.isCancelled {
                    results[source.kind] = empty(source, outcome: .cancelled)
                    continue
                }
                onProgress(Progress(
                    position: offset + 1, total: rows.count, command: source.command))
                results[source.kind] = await time(
                    source, login: login, staleDays: current.staleDays, executor: executor,
                    redact: { redactor.redact($0, login: login) })
            }
            return results
        }

        var skipReasons: [String: String] = [:]
        let commands = kinds.map { kind -> SourceTiming.Command in
            if let command = timed[kind] { return command }
            let source = current.plan.sources.first { $0.kind == kind }
            if let reason = source?.skipReason { skipReasons[kind] = reason }
            return empty(source, kind: kind, outcome: .skipped)
        }
        let record = SourceTiming(
            startedAt: now, jamfCLIVersion: version, commands: commands)
        // A command that read no call and was not stopped at its limit measured nothing, so it
        // does not replace the last good result.
        let measured = record.commands.contains {
            $0.callsSeen > 0 || $0.outcome == .stoppedAtLimit
        }
        let saved = measured ? save(record, profile: profile, dependencies: dependencies) : .notKept
        log(record, saved: saved)
        return Result(record: record, saved: saved, skipReasons: skipReasons)
    }

    /// One command under `-v`, at the limit collect gives its kind. A launch failure is the
    /// outcome, not a throw: the run goes on to the next command.
    private static func time(
        _ source: CollectSourcesPlan.Source, login: String, staleDays: Int,
        executor: any CLIExecutor, redact: @Sendable (String) -> String
    ) async -> SourceTiming.Command {
        let command = CLICommand.timing(kind: source.kind, profile: login, staleDays: staleDays)
        let limit = ReportEngine.callTimeout(
            for: source.kind, kindTimeout: ReportEngine.collectKindTimeout)
        let started = ContinuousClock.now
        let capture: CLICapture
        do {
            capture = try await executor.executeCapturingStderr(command, timeout: limit)
        } catch {
            AppLogger.event(
                .collect, .error,
                "Source timing: \(source.kind) did not start: \(error.englishDescription)")
            return empty(source, outcome: .launchFailed)
        }
        let wall = started.duration(to: .now)
        let parsed = SourceTimingParser.parse(lines: capture.stderr)
        let timedOut = capture.exitCode == CLIBridge.exitCodeTimedOut
        var entry = empty(source, outcome: Task.isCancelled ? .cancelled
                          : timedOut ? .stoppedAtLimit : .finished)
        // The code is jamf-cli's only when it finished by itself: a stop or a cancel is ours.
        entry.exitCode = entry.outcome == .finished ? Int(capture.exitCode) : nil
        entry.wallSeconds = Double(wall.components.seconds)
            + Double(wall.components.attoseconds) / 1e18
        entry.callsSeen = parsed.callsSeen
        entry.droppedLines = parsed.droppedLines + capture.droppedLines
        entry.throttleWaitSeconds = parsed.throttleWaitSeconds
        entry.approxBytesTotal = parsed.approxBytesTotal
        entry.nonSuccessCalls = parsed.nonSuccessCalls
        entry.retriedCalls = parsed.retriedCalls
        entry.callsWithoutResponse = parsed.callsWithoutResponse
        entry.calls = parsed.calls.map { call in
            var call = call
            call.path = call.path.map(redact)
            return call
        }
        return entry
    }

    private static func empty(
        _ source: CollectSourcesPlan.Source?, kind: String? = nil, outcome: SourceTiming.Outcome
    ) -> SourceTiming.Command {
        SourceTiming.Command(
            kind: source?.kind ?? kind ?? "", product: source?.product.rawValue ?? "",
            command: source?.command ?? kind ?? "", outcome: outcome, exitCode: nil,
            wallSeconds: nil, callsSeen: 0, droppedLines: 0, throttleWaitSeconds: nil,
            approxBytesTotal: nil, nonSuccessCalls: nil, retriedCalls: nil,
            callsWithoutResponse: nil, calls: [])
    }

    // MARK: - Redaction

    /// The second layer after the parser's templating: the configured server URL's own path
    /// removed from the front, then `redactedForSharing` over each stored path, seeded once with
    /// every login the run used, since one call builds a redactor.
    final class PathRedactor: @unchecked Sendable {
        private let profiles: [String]
        private let scopeIDs: [String: [String]]
        private let serverHosts: [String: [String]]
        /// Per login, the templated form of its server URL's path, longest first.
        private let basePrefixes: [String: [String]]
        /// Logins whose configured server URL was read. For any other the path in front of the
        /// API is unknown, and a self-hosted context such as `/acmecorp` would pass for a word,
        /// so only what follows a known API root is kept.
        private let urlRead: Set<String>
        private let localWorkspaces: [String]
        private let cache = NSLock()
        private var seen: [String: String] = [:]

        init(profile: String, current: Current, rows: [CollectSourcesPlan.Source],
             dependencies: Dependencies) {
            var names = [profile]
            for source in rows {
                if let login = current.login(for: source, workspace: profile),
                   !names.contains(login) {
                    names.append(login)
                }
            }
            profiles = names
            scopeIDs = Dictionary(
                uniqueKeysWithValues: names.map { ($0, dependencies.scopeIDs($0)) })
            serverHosts = Dictionary(
                uniqueKeysWithValues: names.map { ($0, dependencies.serverHosts($0)) })
            let basePaths = Dictionary(
                uniqueKeysWithValues: names.map { ($0, dependencies.basePaths($0)) })
            urlRead = Set(basePaths.filter { !$0.value.isEmpty }.keys)
            basePrefixes = basePaths.mapValues { paths in
                let prefixes = Set(paths.filter { !$0.isEmpty }.map {
                    SourceTimingParser.templated($0.map { Substring($0) })
                })
                return prefixes.sorted { $0.count > $1.count }
            }
            localWorkspaces = dependencies.localWorkspaces()
            if urlRead.count < names.count {
                AppLogger.event(
                    .collect, .info,
                    "Source timing: a server URL was not read, so its stored paths keep only "
                        + "what follows a known API root")
            }
        }

        func redact(_ text: String, login: String) -> String {
            let key = login + "\u{0}" + text
            if let known = cache.withLock({ seen[key] }) { return known }
            let stripped = Self.strippingBase(text, prefixes: basePrefixes[login] ?? [])
            let value = LogRedactor.redactedForSharing(
                urlRead.contains(login) ? stripped : Self.fromKnownRoot(stripped),
                profiles: profiles,
                scopeIDs: { scopeIDs[$0] ?? [] }, serverHosts: { serverHosts[$0] ?? [] },
                localWorkspaces: { localWorkspaces })
            cache.withLock { seen[key] = value }
            return value
        }

        /// The API roots jamf-cli requests start with (the Classic root, `/api`, the Protect and
        /// Security Cloud roots, a bare version).
        private static let knownRoots: Set<String> = [
            "api", "app", "risk", "graphql", "uapi", "JSSResource",
        ]

        /// `path` from its first known API root, or `/{id}` when it has none: the segments in
        /// front are the server's own, whatever they read like.
        static func fromKnownRoot(_ path: String) -> String {
            let segments = path.split(separator: "/", omittingEmptySubsequences: true)
            guard !segments.isEmpty else { return path }
            guard let start = segments.firstIndex(where: {
                knownRoots.contains(String($0)) || SourceTimingParser.isVersion($0)
            }) else { return "/{id}" }
            return "/" + segments[start...].joined(separator: "/")
        }

        /// jamf-cli builds each request as the configured URL plus the path, so the URL's own
        /// path (a self-hosted context such as `/acmecorp`) leads every one and names the server.
        static func strippingBase(_ path: String, prefixes: [String]) -> String {
            for prefix in prefixes where path == prefix || path.hasPrefix(prefix + "/") {
                let rest = String(path.dropFirst(prefix.count))
                return rest.isEmpty ? "/" : rest
            }
            return path
        }
    }

    // MARK: - Save and load

    static func fileURL(profile: String, dependencies: Dependencies = .live) throws -> URL {
        try dependencies.directory(profile).appendingPathComponent(fileName)
    }

    /// Owner-only, newest run only. A failure is logged and returned, so the card can say the
    /// result was not kept.
    private static func save(
        _ record: SourceTiming, profile: String, dependencies: Dependencies
    ) -> Saved {
        do {
            let folder = try dependencies.directory(profile)
            try WorkspacePaths.makeOwnerOnlyFolder(folder)
            let url = folder.appendingPathComponent(fileName)
            let fitted = try record.fitting(limit: BoundedFile.documentLimit)
            try AtomicInstall.write(
                SourceTiming.encoder().encode(fitted), to: url, mode: 0o600, sweeping: nil)
            return .file(url)
        } catch {
            AppLogger.event(
                .collect, .error, "Source timing result not saved: \(error.englishDescription)")
            return .failed
        }
    }

    /// One English line: counts and outcomes, no path, host or command.
    private static func log(_ record: SourceTiming, saved: Saved) {
        let counts = Dictionary(grouping: record.commands, by: \.outcome).mapValues(\.count)
        let words = counts.sorted { $0.key.rawValue < $1.key.rawValue }
            .map { "\($0.value) \($0.key.rawValue)" }.joined(separator: ", ")
        let kept = switch saved {
        case .failed: "not saved"
        case .notKept: "not kept"
        case .file: "saved"
        }
        AppLogger.event(
            .collect, .info,
            "Source timing: \(record.commands.count) commands (\(words)); \(kept)")
    }

    /// Removes the saved result of `profile`, for a workspace that is removed. A missing file is
    /// fine; any other failure is logged and the removal stands.
    static func forget(profile: String, dependencies: Dependencies = .live) {
        do {
            try FileManager.default.removeItem(
                at: try fileURL(profile: profile, dependencies: dependencies))
        } catch let error as NSError
            where error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError {
            return
        } catch {
            AppLogger.event(
                .collect, .error, "Source timing result not removed: \(error.englishDescription)")
        }
    }

    enum Loaded: Equatable, Sendable {
        case none
        case result(SourceTiming)
        /// The file is there and was not read: a link, over the limit, damaged or another schema.
        case unreadable
    }

    /// The saved record for `profile`, read through `BoundedFile`. A missing file is `.none`; a
    /// file that is not read is `.unreadable`, never "no result".
    static func load(profile: String, dependencies: Dependencies = .live) -> Loaded {
        guard let url = try? fileURL(profile: profile, dependencies: dependencies) else {
            return .unreadable
        }
        switch BoundedFile.readLoggedResult(url, limit: BoundedFile.documentLimit) {
        case .failure(let failure):
            return failure == .unreadable(ENOENT) ? .none : .unreadable
        case .success(let data):
            guard let record = try? SourceTiming.decoder().decode(SourceTiming.self, from: data),
                  record.schema == SourceTiming.schema else { return .unreadable }
            return .result(record)
        }
    }

    // MARK: - Live plan

    /// The refusal and the plan from the workspace's config as it is now. Runs `jamf-cli config
    /// list` (cached per profile) and reads snapshot folders, so the caller is off the main actor.
    static func liveCurrent(
        profile: String, installedVersion: String?, appSupport: URL = AppSupport.directory()
    ) -> (refusal: String?, current: Current) {
        let config = ProfileService.workspaceURL(for: profile).flatMap {
            try? ConfigLoader.load(from: $0.appendingPathComponent("config.yaml"))
        }
        let refusal = CollectRouter.runRefusal(
            profile: profile, operation: "Source timing", config: config, appSupport: appSupport)
        let assembled = CollectSourcesPlanAssembly.build(
            profile: profile, config: config, installedVersion: installedVersion,
            skipExpensive: UserDefaults.standard.bool(forKey: "skipExpensiveCollections"),
            authResolver: { ProfileAuthMethod.resolve(profile: $0) },
            advisoryCauses: { StateFileStore.advisoryCauses(profile: $0) },
            fleetState: { FleetState.load(dataDir: try? WorkspacePaths.dataDir(for: profile)) },
            appSupport: appSupport)
        return (refusal, Current(
            plan: assembled.plan, protectLogin: assembled.environment.protect,
            securityCloudLogin: assembled.environment.securityCloud,
            staleDays: config?.thresholds?.resolvedStaleDays ?? 30))
    }
}
