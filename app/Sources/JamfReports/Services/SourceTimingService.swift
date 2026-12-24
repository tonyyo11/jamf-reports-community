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
        /// Whether the shared-config pin still lets this Mac use `login` for `product`, asked
        /// again before each row, as collect asks at each step: a peer can edit the shared
        /// config.yaml while an earlier row runs.
        var loginAllowed: @Sendable (_ profile: String, _ product: CollectSourcesPlan.Product,
                                     _ login: String) -> Bool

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
            localWorkspaces: { LogRedactor.localWorkspaceNameForms() },
            loginAllowed: { profile, product, login in
                switch product {
                case .protect: SharedConfigPin.protectAllowed(profile: profile, name: login)
                case .securityCloud:
                    SharedConfigPin.securityCloudAllowed(profile: profile, name: login)
                case .jamfPro, .school, .platformAPI, .other: true
                }
            })
    }

    struct Progress: Equatable, Sendable {
        /// 1-based position among the commands that run, and how many run.
        var position: Int
        var total: Int
        var command: String
    }

    enum Saved: Equatable, Sendable {
        case file(URL)
        /// Nothing was kept: no command measured anything (every one was refused, failed to
        /// start or was stopped before it began), or the record read out of bounds. The last
        /// good result stays on disk.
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
        // The save is inside the hold: a second run cannot take the lock, measure and write
        // before this one's write lands, so the file is always the last run's.
        return try await CLIBridge.holdingTickLock(purpose: .timing) {
            var results: [String: SourceTiming.Command] = [:]
            var heldReasons: [String: String] = [:]
            for (offset, source) in rows.enumerated() {
                guard let login = current.login(for: source, workspace: profile) else { continue }
                if Task.isCancelled {
                    results[source.kind] = empty(source, outcome: .cancelled)
                    continue
                }
                guard dependencies.loginAllowed(profile, source.product, login) else {
                    results[source.kind] = empty(source, outcome: .skipped)
                    heldReasons[source.kind] = loginChangedReason
                    continue
                }
                onProgress(Progress(
                    position: offset + 1, total: rows.count, command: source.command))
                var timed = await time(
                    source, login: login, staleDays: current.staleDays, at: now,
                    executor: executor,
                    basePaths: dependencies.basePaths(login),
                    start: .of(source.product), redact: { redactor.redact($0) })
                // A launch failure was never started as the login, so its row names none.
                timed.login = timed.outcome == .launchFailed
                    ? nil : SourceTiming.storable(login: login)
                results[source.kind] = timed
            }
            return finish(
                kinds: kinds, timed: results, heldReasons: heldReasons, current: current,
                version: version, now: now, profile: profile, dependencies: dependencies)
        }
    }

    private static var loginChangedReason: String {
        L("""
            the login changed in the shared config.yaml while the run was going and is not \
            confirmed on this Mac
            """)
    }

    /// The record of one run in `kinds` order, saved unless it measured nothing.
    private static func finish(
        kinds: [String], timed: [String: SourceTiming.Command], heldReasons: [String: String],
        current: Current, version: String?, now: Date, profile: String,
        dependencies: Dependencies
    ) -> Result {
        var skipReasons = heldReasons
        let commands = kinds.map { kind -> SourceTiming.Command in
            if let command = timed[kind] { return command }
            let source = current.plan.sources.first { $0.kind == kind }
            if let reason = source?.skipReason { skipReasons[kind] = reason }
            return empty(source, kind: kind, outcome: .skipped)
        }
        let record = SourceTiming(
            startedAt: now, jamfCLIVersion: version, commands: commands)
        // A command that read no call and was not stopped at its limit measured nothing, so it
        // does not replace the last good result. Nor does a record `load` would refuse: a
        // hostile wait line can add up past any time a run could last.
        let measured = record.commands.contains {
            $0.callsSeen > 0 || $0.outcome == .stoppedAtLimit
        }
        let saved = measured && record.isWithinBounds
            ? save(record, profile: profile, dependencies: dependencies) : .notKept
        log(record, saved: saved)
        return Result(record: record, saved: saved, skipReasons: skipReasons)
    }

    /// One command under `-v`, at the limit collect gives its kind. A launch failure is the
    /// outcome, not a throw: the run goes on to the next command.
    private static func time(
        _ source: CollectSourcesPlan.Source, login: String, staleDays: Int, at runTime: Date,
        executor: any CLIExecutor, basePaths: [[String]], start: SourceTimingParser.PathStart,
        redact: @Sendable (String) -> String
    ) async -> SourceTiming.Command {
        let command = CLICommand.timing(
            kind: source.kind, profile: login, staleDays: staleDays, at: runTime)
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
        let parsed = SourceTimingParser.parse(
            lines: capture.stderr, basePaths: basePaths, start: start)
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

    /// The second layer after the parser's templating and cut (which have already taken the
    /// configured server URL's own path and everything before the API's root off the front):
    /// `redactedForSharing` over each stored path, seeded once with every login the run used,
    /// since one call builds a redactor.
    final class PathRedactor: @unchecked Sendable {
        private let profiles: [String]
        private let scopeIDs: [String: [String]]
        private let serverHosts: [String: [String]]
        private let localWorkspaces: [String]
        private let seededWhole: Bool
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
            // A workspace linked to another's folder shows that folder's results, and
            // `redactedForSharing` asks for each of those names too.
            let (found, listed) = LogRedactor.noticingGaps {
                let seeded = Set(names.flatMap { LogRedactor.workspacesSharingFolder(with: $0) })
                let ids = seeded.map { ($0, dependencies.scopeIDs($0)) }
                let hosts = seeded.map { ($0, dependencies.serverHosts($0)) }
                return (
                    Dictionary(uniqueKeysWithValues: ids),
                    Dictionary(uniqueKeysWithValues: hosts),
                    dependencies.localWorkspaces())
            }
            (scopeIDs, serverHosts, localWorkspaces) = found
            seededWhole = listed
        }

        func redact(_ text: String) -> String {
            if let known = cache.withLock({ seen[text] }) { return known }
            let (value, listed) = LogRedactor.noticingGaps {
                LogRedactor.redactedForSharing(
                    text, profiles: profiles,
                    scopeIDs: { scopeIDs[$0] ?? [] }, serverHosts: { serverHosts[$0] ?? [] },
                    localWorkspaces: { localWorkspaces },
                    // The run's own logins are in `profiles`; the last result's file is not
                    // read once per distinct path.
                    savedLogins: { _ in [] })
            }
            let shown = seededWhole && listed ? value : AttentionItem.withheldText
            cache.withLock { seen[text] = shown }
            return shown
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

    /// Removes the saved result of `profile`. A missing file is a removal that worked; any other
    /// failure throws, so a workspace removal or a merge step that can run again stays open.
    static func remove(profile: String, dependencies: Dependencies = .live) throws {
        do {
            try FileManager.default.removeItem(
                at: try fileURL(profile: profile, dependencies: dependencies))
        } catch let error as NSError
            where error.domain == NSCocoaErrorDomain && error.code == NSFileNoSuchFileError {
            return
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
            return SourceTiming.validated(from: data).map(Loaded.result) ?? .unreadable
        }
    }

    /// Every login `profile`'s saved result names, as typed and in its folder and label forms,
    /// for the log redactor: a run log prints a login (`[plan] profile <login>`) that config.yaml
    /// may no longer name and that the config seed leaves out under its 4-character and log-word
    /// rules, so the two-character rule is the only length rule left. A login that is a log word
    /// (`warn`, `info`) is left out, as the config seed leaves it out, so no `[warn]` marker
    /// turns into a placeholder; the plan lines that print a login mask it by position. The file
    /// is this Mac's own and holds only names the launcher accepted. A file that is there and not
    /// read adds nothing, which is noted as a redaction gap; it is not logged here, since this
    /// runs per redaction.
    static func loginForms(profile: String, dependencies: Dependencies = .live) -> [String] {
        guard let url = try? fileURL(profile: profile, dependencies: dependencies)
        else { return [] }
        guard let data = try? BoundedFile.read(
                url, limit: BoundedFile.documentLimit, followSymlinks: false),
              let record = SourceTiming.validated(from: data) else {
            if ConfigLoader.isPresent(url) { LogRedactor.noteGap() }
            return []
        }
        return Set(record.commands.compactMap(\.login))
            .filter { !LogRedactor.commonLogWords.contains($0.lowercased()) }
            .flatMap {
            [$0, ProfileName.pathComponent($0), ProfileName.labelComponent($0)]
        }
    }

    // MARK: - Live plan

    /// The refusal and the plan from the workspace's config as it is now. Runs `jamf-cli config
    /// list` (cached per profile) and reads snapshot folders, so the caller is off the main actor.
    static func liveCurrent(
        profile: String, installedVersion: String?, appSupport: URL = AppSupport.directory()
    ) -> (refusal: String?, current: Current) {
        // The routing read, as collect makes it: a config.yaml that does not decode would route a
        // School login as Jamf Pro and start the run with the default settings.
        let config: ReportConfig?
        let loadRefusal: String?
        do {
            config = try routingConfig(profile: profile)
            loadRefusal = nil
        } catch {
            config = nil
            loadRefusal = ConfigLoader.undecodableText(error)
        }
        let refusal = loadRefusal ?? CollectRouter.runRefusal(
            profile: profile, operation: "Source timing", config: config, appSupport: appSupport)
        let assembled = CollectSourcesPlanAssembly.build(
            profile: profile, config: config, installedVersion: installedVersion,
            skipExpensive: AppSupport.defaults.bool(forKey: "skipExpensiveCollections"),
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

extension SourceTimingParser.PathStart {
    /// The roots a product's own API uses. A word that is another product's root, in front of
    /// the API, is the server's, so no table borrows another's. Security Cloud also has a call
    /// with no root (`/v1/login`) and starts that one at its version; every other product's
    /// calls all have a root, so one with none is the server's own path and stores as `/{id}`.
    static func of(_ product: CollectSourcesPlan.Product) -> Self {
        switch product {
        case .jamfPro, .other: Self(roots: ["api", "uapi", "JSSResource"], versionFallback: false)
        // No Platform row is timed (`timeableSources` leaves them out), so `.platformAPI` is not
        // reached; it shares School's table.
        case .platformAPI, .school: Self(roots: ["api"], versionFallback: false)
        case .protect: Self(roots: ["app", "graphql"], versionFallback: false)
        case .securityCloud: Self(roots: ["risk"], versionFallback: true)
        }
    }
}
