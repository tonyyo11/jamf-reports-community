import Foundation

/// What the server-health snapshots say about the Jamf Pro server's own credentials: one
/// reader, so the Health Audit card, the workbook tab and the HTML report agree. The built-in
/// CA, volume purchasing and Jamf Pro's notifications so far; the others join as their kinds land.
struct ServerHealth: Sendable, Equatable {

    enum Fact: Sendable, Equatable {
        case credential(CredentialExpiry)
        case notifications(Notifications)
        /// Volume purchasing locations, in the snapshot's order; empty when the server has none.
        case licences([Licences])
        /// The newest sync of each ADE instance, newest first; empty when the server has none.
        case adeSyncs([ADESync])
        case lapsPending(Int)
        case accounts(Accounts)
        case apiClients(APIClients)
        /// The mass-action log as counts of action type by status (opt-in).
        case actionLogs(ActionLogs)
        /// One management-settings group's saved values (`ManagementSettings`).
        case settings(ManagementSettings.Values)
        /// The enrollment safety net's device list or prestage scope (`EnrollmentSafetyNet`).
        case enrollment(EnrollmentSafetyNet.Input)
    }

    /// One ADE instance's newest sync, as the reduction saved it.
    struct ADESync: Sendable, Equatable {
        let instanceId: String
        /// From the `device-enrollment-instances` snapshot, through `displayText`.
        let name: String?
        /// Jamf's state as given (through `displayText`); nil when not reported.
        let state: String?
        let newest: Date?

        /// Anything but `SUCCESSFUL` is failing; a state not reported (absent or blank) is not
        /// counted.
        var isFailing: Bool { Self.isFailing(state: state) }

        /// The one failing rule, which the reduction also sorts by.
        static func isFailing(state: String?) -> Bool {
            guard let trimmed = state?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !trimmed.isEmpty else { return false }
            return trimmed.uppercased() != "SUCCESSFUL"
        }
    }

    /// One volume purchasing location's licences; a count nil when Jamf did not report it.
    struct Licences: Sendable, Equatable {
        /// Through `ConfigSchema.displayText`; nil when the location has no name.
        let name: String?
        let used: Int?
        let purchased: Int?
    }

    /// Console accounts as counts, never names (opt-in; the reduction saves nothing else).
    struct Accounts: Sendable, Equatable {
        let total: Int
        let fullAccessLocal: Int
        let fullAccessFederated: Int
        let withFailedLogins: Int
        let passwordOlderThanYear: Int
        let passwordAgeUnknown: Int
        /// Accounts whose `failedLoginAttempts` was missing or not a whole number.
        var failedLoginsUnknown: Int = 0
    }

    /// API clients as counts, never names or client IDs (opt-in).
    struct APIClients: Sendable, Equatable {
        let total: Int
        let disabled: Int
        let enabledWithTokenOverOneDay: Int
        /// Enabled clients with no readable token lifetime.
        var tokenLifetimeUnknown: Int = 0
        /// Clients with no readable `enabled`; they are in neither the disabled nor the
        /// token count.
        var enabledUnknown: Int = 0
    }

    /// The Jamf Pro log of mass actions as counts, never a requestor, target or id (opt-in).
    struct ActionLogs: Sendable, Equatable {
        static let types = ["DELETE", "WIPE", "LOCK", "UNMANAGE"]
        /// Jamf's eight action statuses (`ActionLogStatusV1`); a device outcome has no MIXED.
        static let statuses = ["PENDING", "PROCESSING", "COMPLETED", "FAILED", "MIXED", "CANCELED",
                               "AWAITING_APPROVAL", "NOT_EXECUTED"]
        /// Statuses of an action not yet over, counted at any age.
        static let waiting: Set<String> = ["PENDING", "PROCESSING", "AWAITING_APPROVAL"]
        /// Finished actions older than this are not counted.
        static let windowDays = 30

        /// The sheet's label for the count the window never cuts: an unknown status may be a
        /// waiting one, so the row says it holds rows of any age.
        static let notRecognisedLabel = "Not recognised, any age"

        /// Action type, then status, then how many.
        let counts: [String: [String: Int]]
        /// Entries of a type or status this build does not know, or with no readable date.
        let notRecognised: Int

        /// The reduction writes only buckets that hold a row, so an absent bucket in a snapshot that
        /// decoded is a measured zero.
        func count(type: String, status: String) -> Int { counts[type]?[status] ?? 0 }
        func total(type: String) -> Int { counts[type]?.values.reduce(0, +) ?? 0 }
        var total: Int { Self.types.map(total(type:)).reduce(0, +) + notRecognised }

        /// The saved document, or nil for one this reader did not write: a type, a status or a
        /// count it does not know, so a damaged or planted snapshot is "could not be read".
        static func decode(_ object: Any) -> ActionLogs? {
            guard let saved = object as? [String: Any],
                  wholeCount(saved["windowDays"]) == windowDays,
                  let unknown = wholeCount(saved["notRecognised"]),
                  let byType = saved["byTypeStatus"] as? [String: Any] else { return nil }
            var counts: [String: [String: Int]] = [:]
            // A peer-written count near Int.max would trap the totals; the whole sum is bounded.
            var sum = unknown
            for (type, value) in byType {
                guard types.contains(type), let row = value as? [String: Any] else { return nil }
                for (status, number) in row {
                    guard statuses.contains(status), let count = wholeCount(number) else { return nil }
                    let (next, overflow) = sum.addingReportingOverflow(count)
                    guard !overflow else { return nil }
                    sum = next
                    counts[type, default: [:]][status] = count
                }
            }
            return ActionLogs(counts: counts, notRecognised: unknown)
        }
    }

    /// One opt-in admin-hygiene source: its kind, what it is called on the card and its state.
    struct HygieneRow: Sendable, Equatable {
        let kind: String
        let label: String
        let fact: FactState
        var asOf: Date? = nil
    }

    /// The notifications this login sees, counted by the type Jamf names. Jamf filters them by
    /// user and site, so zero means none visible to this login, not none on the server.
    struct Notifications: Sendable, Equatable {
        struct TypeCount: Sendable, Equatable {
            let name: String
            let count: Int
        }
        let total: Int
        /// Every type, most common first, then by name; names pass `ConfigSchema.displayText`
        /// because the snapshot can be written by a peer.
        let types: [TypeCount]

        static let maxShownTypes = 5
        var shown: [TypeCount] { Array(types.prefix(Self.maxShownTypes)) }

        init(types rawTypes: [String?]) {
            total = rawTypes.count
            // Group by the raw type; the translated "Unknown type" is only what is shown, so a
            // type with that very name cannot merge with it.
            let names = rawTypes.map { $0.map(ConfigSchema.displayText) ?? "" }
            types = Dictionary(grouping: names, by: { $0 })
                .map { TypeCount(name: $0.key.isEmpty ? L("Unknown type") : $0.key,
                                 count: $0.value.count) }
                .sorted { ($1.count, $0.name) < ($0.count, $1.name) }
        }
    }

    /// Where one fact stands. A refusal or a missing feature is not a failure.
    enum FactState: Sendable, Equatable {
        /// Never attempted; the row is hidden.
        case notCollected
        /// The server has the feature unset (exit 4).
        case notConfigured
        /// The API role lacks the privilege; `names` are jamf-cli's, else the app's supplement,
        /// or empty.
        case notPermitted([String])
        /// Attempted, never landed, and not a refusal; the text is the cause.
        case failed(String)
        /// The newest snapshot exists and cannot be read.
        case unreadable
        /// Landed; `stale` is the snapshot's date when the kind has failed since.
        case value(Fact, stale: Date?)
    }

    struct CredentialRow: Sendable, Equatable {
        let key: String
        /// English: the report and the workbook use it as written; the card translates.
        let label: String
        let fact: FactState
        /// The newest snapshot's date, when one exists.
        var asOf: Date? = nil
        /// The location name of a volume purchasing token (through `displayText`).
        var name: String? = nil

        /// The row's title in the report and the workbook (English).
        var reportTitle: String {
            ServerHealth.isVolumePurchasingKey(key)
                ? "\(label): \(name ?? "Unknown location")" : label
        }
    }

    let credentials: [CredentialRow]
    var notifications: FactState = .notCollected
    var notificationsAsOf: Date? = nil
    /// Volume purchasing licences; its tokens are in `credentials` once the kind has landed.
    var volumePurchasing: FactState = .notCollected
    var volumePurchasingAsOf: Date? = nil
    /// The newest sync of each ADE instance.
    var adeSyncs: FactState = .notCollected
    var adeSyncsAsOf: Date? = nil
    /// The sources turned on in `collect_opt_in`, in card order; empty with none on.
    var adminHygiene: [HygieneRow] = []

    /// True once any source has been attempted, so the card has something to say.
    var hasAttempt: Bool {
        credentials.contains { $0.fact != .notCollected } || notifications != .notCollected
            || volumePurchasing != .notCollected || adeSyncs != .notCollected
            || adminHygiene.contains { $0.fact != .notCollected }
    }

    /// Rotations waiting, when that kind has landed.
    var lapsPendingFigure: Int? {
        for row in adminHygiene {
            if case .value(.lapsPending(let count), _) = row.fact { return count }
        }
        return nil
    }

    /// ADE instances whose newest sync is failing, when that kind has landed.
    var adeSyncFailingFigure: Int? {
        if case .value(.adeSyncs(let syncs), _) = adeSyncs {
            return syncs.filter(\.isFailing).count
        }
        return nil
    }

    /// The notifications figure, when that kind has landed.
    var notificationFigure: (value: Notifications, stale: Date?)? {
        if case .value(.notifications(let figure), let stale) = notifications {
            return (figure, stale)
        }
        return nil
    }

    /// The credentials that are expired or inside the warning window, soonest first; a value no
    /// longer measured is not a current warning.
    var expiringCredentials: [CredentialExpiry] {
        credentials.compactMap { row -> CredentialExpiry? in
            guard case .value(.credential(let credential), nil) = row.fact,
                  credential.state == .expired || credential.state == .expiring else { return nil }
            return credential
        }.sorted { ($0.daysLeft ?? 0) < ($1.daysLeft ?? 0) }
    }

    static let caKind = "certificate-authority"
    static let ssoKind = "sso-certificate"
    static let ssoLabel = "SSO signing certificate"
    static let notificationsKind = "jamf-pro-notifications"
    static let vppKind = ReportEngine.volumePurchasingKind
    static let adeSyncsKind = "device-enrollment-syncs"
    /// A volume purchasing token's credential key: `vpp:<location id>`.
    static let vppKeyPrefix = "vpp:"
    static let vppLabel = "Volume purchasing token"
    /// A volume purchasing token's row: `vpp:<id>`, or `vpp#<row>` for an id no key may hold.
    static func isVolumePurchasingKey(_ key: String) -> Bool {
        key.hasPrefix(vppKeyPrefix) || key.hasPrefix("vpp#")
    }
    static let lapsKind = "laps-pending-rotations"
    static let accountsKind = "admin-accounts"
    static let apiClientsKind = "api-integrations"
    static let actionLogsKind = ReportEngine.actionLogsKind

    /// The Data Sources line under an opt-in source: what it needs and why it is off by default.
    static func optInLabel(_ kind: String) -> String? {
        switch kind {
        case lapsKind:
            L("LAPS rotations pending (needs View Local Admin Password, which can also read LAPS passwords)")
        case accountsKind: L("Admin accounts (needs Read Accounts; counts only)")
        case apiClientsKind: L("API clients (needs Read API Integrations; counts only)")
        case actionLogsKind:
            L("Action logs (needs View Event Logs and jamf-cli 1.40.0; counts only)")
        default: nil
        }
    }

    /// What a source is called in a sentence about it.
    static func sourceName(_ kind: String) -> String {
        switch kind {
        case caKind: L("the built-in certificate authority")
        case notificationsKind: L("Jamf Pro notifications")
        case vppKind: L("volume purchasing locations")
        case adeSyncsKind: L("ADE syncs")
        case lapsKind: L("LAPS rotations pending")
        case accountsKind: L("Admin accounts")
        case apiClientsKind: L("API clients")
        case actionLogsKind: L("Action logs")
        case ssoKind: L("the SSO signing certificate")
        case "sso-settings": L("SSO settings")
        case "client-check-in": L("Check-in settings")
        case "re-enrollment": L("Re-enrollment settings")
        case "log-flushing": L("Log retention")
        case "patch-title-configurations": L("Patch title configurations")
        case ReportEngine.adeDevicesKind: L("ADE device list")
        case ReportEngine.prestageScopeKind: L("Computer prestage scope")
        case ReportEngine.restrictedSoftwareKind: L("Restricted software")
        default: kind
        }
    }

    static func load(
        dataDir: URL, warningDays: Int, now: Date = Date(), calendar: Calendar = .current,
        optIn: Set<String> = [], maxAgeHours: Int? = nil
    ) -> ServerHealth {
        func read(
            _ kind: String, _ decode: (Any, Date?) -> FactState?
        ) -> (FactState, asOf: Date?) {
            loadFact(kind: kind, dataDir: dataDir, now: now, maxAgeHours: maxAgeHours, decode: decode)
        }
        let (fact, asOf) = read(caKind) { object, landed in
            guard let row = object as? [String: Any] else { return nil }
            let credential = CredentialExpiry(
                key: "ca", label: "Built-in CA", raw: row["notAfter"], warningDays: warningDays,
                now: now, calendar: calendar)
            return .value(.credential(credential), stale: landed)
        }
        let ca = CredentialRow(key: "ca", label: "Built-in CA", fact: fact, asOf: asOf)
        let (ssoFact, ssoAsOf) = read(ssoKind) { object, landed in
            guard let row = object as? [String: Any] else { return nil }
            let credential = CredentialExpiry(
                key: "sso", label: ssoLabel, raw: row["expiration"], warningDays: warningDays,
                now: now, calendar: calendar)
            return .value(.credential(credential), stale: landed)
        }
        let sso = CredentialRow(key: "sso", label: ssoLabel, fact: ssoFact, asOf: ssoAsOf)
        let (notices, noticesAsOf) = read(notificationsKind) { object, landed in
            guard let rows = ReportEngine.recordRows(of: object) else { return nil }
            let types = rows.map { $0["type"] as? String }
            return .value(.notifications(Notifications(types: types)), stale: landed)
        }
        var tokens: [CredentialRow] = []
        let (licences, licencesAsOf) = read(vppKind) { object, landed in
            guard let rows = ReportEngine.recordRows(of: object) else { return nil }
            var figures: [Licences] = []
            for (index, row) in rows.enumerated() {
                let name = (row["locationName"] as? String).map(ConfigSchema.displayText)
                figures.append(Licences(
                    name: name, used: wholeCount(row["totalUsedLicenses"]),
                    purchased: wholeCount(row["totalPurchasedLicenses"])))
                // A key is a summary key only for a safe id; any other row is still shown.
                let id = ReportEngine.idText(row["id"])
                let key = id.flatMap { ReportEngine.isSafeKeyPart($0) ? vppKeyPrefix + $0 : nil }
                    ?? "vpp#\(index)"
                let credential = CredentialExpiry(
                    key: key, label: vppLabel, name: name, raw: row["tokenExpiration"],
                    warningDays: warningDays, now: now, calendar: calendar)
                tokens.append(CredentialRow(
                    key: key, label: vppLabel, fact: .value(.credential(credential), stale: landed),
                    name: name))
            }
            return .value(.licences(figures), stale: landed)
        }
        tokens = tokens.map {
            var row = $0
            row.asOf = licencesAsOf
            return row
        }
        var health = ServerHealth(
            credentials: [ca, sso] + tokens, notifications: notices, notificationsAsOf: noticesAsOf)
        health.volumePurchasing = licences
        health.volumePurchasingAsOf = licencesAsOf
        let (syncs, syncsAsOf) = read(adeSyncsKind) { object, landed in
            guard let rows = ReportEngine.recordRows(of: object) else { return nil }
            let names = Dictionary(
                EnrollmentTokenSnapshot.load(
                    dataDir: dataDir, warningDays: warningDays, now: now, calendar: calendar)
                    .tokens.compactMap { token in token.id.map { ($0, token.name) } },
                uniquingKeysWith: { first, _ in first })
            let figures = rows.compactMap { row -> ADESync? in
                guard let id = ReportEngine.idText(row["instanceId"]) else { return nil }
                return ADESync(
                    instanceId: id, name: names[id]?.map(ConfigSchema.displayText),
                    state: (row["syncState"] as? String).map(ConfigSchema.displayText),
                    newest: (row["timestamp"] as? String).flatMap(ISO8601Time.parse))
            }
            return .value(.adeSyncs(figures), stale: landed)
        }
        health.adeSyncs = syncs
        health.adeSyncsAsOf = syncsAsOf
        health.adminHygiene = [lapsKind, accountsKind, apiClientsKind]
            .filter(optIn.contains).map { kind in
                let (fact, asOf) = read(kind) { object, landed in
                    hygieneFact(kind: kind, object: object).map { .value($0, stale: landed) }
                }
                return HygieneRow(kind: kind, label: sourceName(kind), fact: fact, asOf: asOf)
            }
        return health
    }

    private static func hygieneFact(kind: String, object: Any) -> Fact? {
        guard let counts = object as? [String: Any] else { return nil }
        func count(_ key: String) -> Int? { wholeCount(counts[key]) }
        switch kind {
        case lapsKind: return count("totalCount").map(Fact.lapsPending)
        case accountsKind:
            guard let total = count("total"), let local = count("fullAccessLocal"),
                  let federated = count("fullAccessFederated"),
                  let failed = count("withFailedLogins"),
                  let older = count("passwordOlderThanYear"),
                  let unknown = count("passwordAgeUnknown"),
                  let failedUnknown = count("failedLoginsUnknown") else { return nil }
            // Every producer writes the unknown tallies; a snapshot without one is damaged, and
            // a missing tally must not read as "all measured".
            return .accounts(Accounts(
                total: total, fullAccessLocal: local, fullAccessFederated: federated,
                withFailedLogins: failed, passwordOlderThanYear: older,
                passwordAgeUnknown: unknown, failedLoginsUnknown: failedUnknown))
        default:
            guard let total = count("total"), let disabled = count("disabled"),
                  let long = count("enabledWithTokenOverOneDay"),
                  let lifetimeUnknown = count("tokenLifetimeUnknown"),
                  let enabledUnknown = count("enabledUnknown") else { return nil }
            return .apiClients(APIClients(
                total: total, disabled: disabled, enabledWithTokenOverOneDay: long,
                tokenLifetimeUnknown: lifetimeUnknown, enabledUnknown: enabledUnknown))
        }
    }

    /// The state of one kind from its newest snapshot and its state files. A server that has
    /// the feature unset wins over an older snapshot; a refusal after a landing keeps the value.
    static func loadFact(
        kind: String, dataDir: URL, now: Date, maxAgeHours: Int?,
        decode: (Any, Date?) -> FactState?
    ) -> (FactState, asOf: Date?) {
        let store = StateFileStore(directory: dataDir.appendingPathComponent("state"))
        let failed = store.failures(report: kind) != nil
        let cause = failed ? store.cause(for: kind) : nil
        let kindDir = dataDir.appendingPathComponent(kind, isDirectory: true)
        // A planted file reads as no snapshot, after a recorded refusal and "not configured".
        let planted = newestIsPlanted(dataDir: dataDir, kind: kind)
        let newest = planted ? nil : FileManager.newestJSONFile(in: kindDir)
        if newest == nil, !planted { AttentionLog.noteNone([kind], in: dataDir) }
        // A stamp planted far ahead dates nothing; an unstamped file takes its mtime. A zone-skewed
        // stamp is capped at now, as Protect does.
        let asOf = newest.flatMap { FileManager.snapshotDate(of: $0, now: now) }.map { min($0, now) }
        // Only a value that was read has a date: a file's name dates nothing else.
        if cause?.kind == .notConfiguredOnServer { return (.notConfigured, nil) }
        if let url = newest {
            // No trusted date, so no way to say how old the value is: not read as current.
            guard asOf != nil else {
                BoundedFile.noteOtherRefusal(kind: kind, reason: BoundedFile.undatedReason)
                return (.unreadable, nil)
            }
            guard let data = BoundedFile.readNewestSnapshotLogged(
                url, kind: [kind], inside: dataDir)
            else { return (.unreadable, nil) }
            guard let object = try? JSONSerialization.jsonObject(
                      with: data, options: [.fragmentsAllowed]),
                  let state = decode(object, staleDate(
                      failed: failed, asOf: asOf, store: store, kind: kind, now: now,
                      maxAgeHours: maxAgeHours))
            else {
                BoundedFile.noteOtherRefusal(
                    kind: kind, reason: BoundedFile.unexpectedShapeReason)
                return (.unreadable, nil)
            }
            AttentionLog.noteReadable([kind])
            return (state, asOf)
        }
        guard failed else { return (planted ? .unreadable : .notCollected, nil) }
        if store.isAdvisory(kind: kind) {
            // A Classic row lists no privilege, so a refusal may name none: the supplement does.
            let named = cause?.names ?? []
            let names = named.isEmpty ? CommandCatalog.supplementalNames(forKind: kind) : named
            return (.notPermitted(privilegeNames(names)), nil)
        }
        return (.failed(cause?.label ?? L("unknown cause")), nil)
    }
}

extension ServerHealth {
    /// The snapshot's date when its value is no longer current: the kind has failed since, or
    /// the snapshot is older than `max_cache_age_hours` (0 or less keeps cache forever, as
    /// `TrendStore.within` reads it). The date is the snapshot's own stamp.
    fileprivate static func staleDate(
        failed: Bool, asOf: Date?, store: StateFileStore, kind: String, now: Date,
        maxAgeHours: Int?
    ) -> Date? {
        if failed { return asOf ?? store.lastRun(report: kind) }
        guard let asOf, let hours = maxAgeHours else { return nil }
        return TrendStore.within(hours, from: asOf, to: now) ? nil : asOf
    }

    /// Privilege names come from a cause file another Mac can write (read through `BoundedFile`,
    /// so the list is bounded by the file): filtered, all kept so a screen can say how many it
    /// left out.
    static func privilegeNames(_ names: [String]) -> [String] {
        names.map(ConfigSchema.displayText)
    }

    /// A kind folder that is a link, a plain file, a folder that cannot be listed or leaves
    /// `dataDir`, or a link or non-regular file at the newest stamp: the picker would drop it and
    /// the kind would read as never collected. A true answer is recorded, as a refused read is,
    /// so a report opens the kind's Needs attention item.
    static func newestIsPlanted(dataDir: URL, kind: String) -> Bool {
        let dir = try? WorkspacePaths.confinedFolder([kind], under: dataDir)
        if let dir, !FileManager.isUnreadableSnapshotFolder(dir) { return false }
        let entry = dir.flatMap {
            FileManager.plantedNewestSnapshot(in: $0, fileExtension: "json")
        }
        BoundedFile.noteOtherRefusal(
            kind: kind,
            reason: entry == nil ? BoundedFile.folderNotUsedReason
                : BoundedFile.Failure.notRegular.refusalReason)
        return true
    }

    /// `newestIsPlanted` for a reader that picks across layouts (the kind's own folder and flat
    /// files beside it): the folder test as above, and the non-regular test on the file the picker
    /// SELECTED. The folder's own newest entry may be an older file than the pick, and a planted
    /// one there hides nothing the pick reads.
    static func pickIsPlanted(dataDir: URL, kind: String, picked: URL?) -> Bool {
        guard let dir = try? WorkspacePaths.confinedFolder([kind], under: dataDir),
              FileManager.kindFolderProblem(dir) == nil else { return true }
        return picked.map { !FileManager.isRegularFile($0) } ?? false
    }

    /// The names a line shows (at most `maxShownTypes`) with "N of M shown" when some are left out.
    static func privilegeText(_ names: [String]) -> String {
        let all = privilegeNames(names)
        let shown = all.prefix(Notifications.maxShownTypes)
        let list = shown.joined(separator: ", ")
        return all.count > shown.count ? list + " " + L("(\(shown.count) of \(all.count) shown)") : list
    }
}

/// The words for a fact; the card and the tab share them, so they cannot disagree.
extension ServerHealth {
    static func text(for state: FactState) -> String {
        switch state {
        case .notCollected: return ""
        case .notConfigured: return L("Not set up on this server")
        case .notPermitted(let names):
            return names.isEmpty
                ? L("Not permitted for this login")
                : L("Not permitted: ") + privilegeText(names)
        case .failed(let cause): return L("Could not be collected: ") + cause
        case .unreadable: return L("Could not be read")
        case .value(let fact, let stale):
            let text: String
            switch fact {
            case .credential(let credential): text = credentialText(credential)
            case .notifications(let figure): text = notificationsText(figure)
            case .licences(let figures): text = licencesText(figures)
            case .adeSyncs(let syncs): text = adeSyncsText(syncs)
            case .lapsPending(let count): text = count == 0 ? L("None pending") : "\(count)"
            case .accounts, .apiClients: text = figuresText(fact)
            case .actionLogs(let figure): text = actionLogsText(figure)
            case .settings, .enrollment: text = ""
            }
            return stale.map { text + " " + L("(as of \(Self.day($0)), no longer measured)") }
                ?? text
        }
    }

    /// The labelled counts of an admin-hygiene fact; each label is a whole phrase.
    static func figures(of fact: Fact) -> [(label: String, count: Int)] {
        switch fact {
        case .accounts(let figure):
            var rows = [(L("Total"), figure.total),
                        (L("Full access, local"), figure.fullAccessLocal),
                        (L("Full access, federated"), figure.fullAccessFederated),
                        (L("With failed logins"), figure.withFailedLogins),
                        (L("Password over a year old"), figure.passwordOlderThanYear),
                        (L("Password age unknown"), figure.passwordAgeUnknown)]
            if figure.failedLoginsUnknown > 0 {
                rows.append((L("Failed logins not reported"), figure.failedLoginsUnknown))
            }
            return rows
        case .apiClients(let figure):
            var rows = [(L("Total"), figure.total), (L("Disabled"), figure.disabled),
                        (L("Enabled, token over 1 day"), figure.enabledWithTokenOverOneDay)]
            if figure.tokenLifetimeUnknown > 0 {
                rows.append((L("Token lifetime not reported"), figure.tokenLifetimeUnknown))
            }
            if figure.enabledUnknown > 0 {
                rows.append((L("Enabled state not reported"), figure.enabledUnknown))
            }
            return rows
        case .lapsPending(let count): return [(sourceName(lapsKind), count)]
        case .credential, .notifications, .licences, .adeSyncs, .settings, .enrollment,
             .actionLogs: return []
        }
    }

    /// "Total: 12 · Full access, local: 3 · ...".
    static func figuresText(_ fact: Fact) -> String {
        figures(of: fact).map { "\($0.label): \($0.count)" }.joined(separator: " · ")
    }

    /// "12 in the last 30 days", or "No action logs in the last 30 days": a measured zero.
    static func actionLogsText(_ figure: ActionLogs) -> String {
        figure.total == 0
            ? L("No action logs in the last 30 days") : L("\(figure.total) in the last 30 days")
    }

    /// The newest `pro action-logs list` snapshot, with its date and whether the kind has
    /// failed or aged since.
    static func loadActionLogs(
        dataDir: URL, now: Date = Date(), maxAgeHours: Int? = nil
    ) -> (FactState, asOf: Date?) {
        loadFact(kind: actionLogsKind, dataDir: dataDir, now: now, maxAgeHours: maxAgeHours) {
            object, landed in
            ActionLogs.decode(object).map { .value(.actionLogs($0), stale: landed) }
        }
    }

    /// What the Action Logs tab says when it has no counts. A refusal is a missing privilege or,
    /// since the API turns a request made in a site context away, a login limited to some
    /// sites; the stored site verdict says which, and an unjudged one names both.
    static func actionLogsStateText(_ state: FactState, siteScope: SiteScope) -> String {
        switch state {
        case .notCollected:
            return L("Not collected yet. It needs jamf-cli 1.40.0 or later and a classic Jamf Pro login, not a Platform API profile.")
        case .notPermitted(let named):
            let names = named.isEmpty ? ["View Event Logs"] : named
            switch siteScope {
            case .limited:
                return L("Not available: this login is limited to some sites, and action logs need a full administrator with View Event Logs.")
            case .unknown:
                return L("Not permitted: \(privilegeText(names)), or this login is limited to some sites, which action logs refuse. jamf-cli does not say which.")
            case .whole, .notApplicable:
                return text(for: .notPermitted(names))
            }
        default:
            return text(for: state)
        }
    }

    /// "1 of 3 failing", "None failing", or "No ADE instances".
    static func adeSyncsText(_ syncs: [ADESync]) -> String {
        guard !syncs.isEmpty else { return L("No ADE instances") }
        let failing = syncs.filter(\.isFailing).count
        return failing == 0 ? L("None failing") : L("\(failing) of \(syncs.count) failing")
    }

    /// "Main: 80 of 100 used, Schools: 12 of 50 used", five locations with "5 of M locations".
    /// The cap keeps the locations that need action: exhausted ones, then ones that report no
    /// licences, then fewest left.
    static func licencesText(_ figures: [Licences]) -> String {
        guard !figures.isEmpty else { return L("No volume purchasing locations") }
        let ordered = figures.sorted(by: needsActionFirst)
        let shown = ordered.prefix(Notifications.maxShownTypes).map { figure in
            let name = figure.name ?? L("Unknown location")
            guard let used = figure.used, let purchased = figure.purchased else {
                return name + ": " + L("licences not reported")
            }
            return name + ": " + L("\(used) of \(purchased) used")
        }
        let more = figures.count > shown.count
            ? " · " + L("\(shown.count) of \(figures.count) locations") : ""
        return shown.joined(separator: ", ") + more
    }

    private static func needsActionFirst(_ lhs: Licences, _ rhs: Licences) -> Bool {
        // Exhausted, then not reported, then the rest by fewest left, then by name.
        func rank(_ figure: Licences) -> (Int, Int) {
            guard let used = figure.used, let purchased = figure.purchased else { return (1, 0) }
            let left = purchased - used
            return left <= 0 ? (0, 0) : (2, left)
        }
        let (a, b) = (rank(lhs), rank(rhs))
        if a != b { return a < b }
        return (lhs.name ?? "").localizedStandardCompare(rhs.name ?? "") == .orderedAscending
    }

    /// "3 (A: 2, B: 1)", the five most common types with "5 of M types" when there are more.
    static func notificationsText(_ figure: Notifications) -> String {
        guard figure.total > 0 else { return L("None visible to this login") }
        let list = figure.shown.map { "\(notificationTypeLabel($0.name)): \($0.count)" }
            .joined(separator: ", ")
        let more = figure.types.count > figure.shown.count
            ? " · " + L("\(figure.shown.count) of \(figure.types.count) types") : ""
        return "\(figure.total) (\(list))" + more
    }

    /// Jamf Pro's notification type in words: "PUSH_CERT_EXPIRED" reads "Push cert expired".
    /// Acronyms stay capitals and Jamf's two misspellings are corrected; anything else that is
    /// not a SCREAMING_SNAKE key is shown as given. The words are Jamf's, so they stay English.
    static func notificationTypeLabel(_ raw: String) -> String {
        let words = raw.split(separator: "_").map(String.init)
        guard words.count > 1 || raw.uppercased() == raw,
              raw.allSatisfy({ $0.isUppercase || $0.isNumber || $0 == "_" }) else { return raw }
        let acronyms: Set<String> = ["AD", "APNS", "CA", "DEP", "GSX", "HCL", "ID", "IDP", "JIM",
                                     "LDAP", "MAID", "MDM", "MII", "PSSO", "SAML", "SSL", "SSO",
                                     "URL", "VPP"]
        let fixes = ["EXTENTION": "extension", "UNATHORIZED": "unauthorized"]
        var parts = words.map { word -> String in
            if acronyms.contains(word) { return word }
            return fixes[word] ?? word.lowercased()
        }
        // "T_C" is terms and conditions.
        if let t = parts.firstIndex(of: "t"), t + 1 < parts.count, parts[t + 1] == "c" {
            parts.replaceSubrange(t...(t + 1), with: ["T&C"])
        }
        guard let first = parts.first else { return raw }
        parts[0] = acronyms.contains(first) || first == "T&C"
            ? first : first.prefix(1).uppercased() + first.dropFirst()
        var text = " " + parts.joined(separator: " ") + " "
        for (plain, name) in Self.notificationProductNames {
            text = text.replacingOccurrences(of: " \(plain) ", with: " \(name) ")
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// Product and feature names inside Jamf's notification types, as their makers write them.
    private static let notificationProductNames: [(String, String)] = [
        ("Apple school manager", "Apple School Manager"), ("Jamf connect", "Jamf Connect"),
        ("Jamf protect", "Jamf Protect"), ("App installers", "App Installers"),
        ("Device enrollment program", "Device Enrollment Program"),
        ("Azure AD", "Azure AD"), ("Beyond corp", "BeyondCorp"), ("Tomcat", "Tomcat")
    ]

    /// An empty `sso-certificate` snapshot: none is uploaded, which is not a missing expiry.
    static func noSSOCertificate(_ credential: CredentialExpiry) -> Bool {
        credential.key == "sso" && credential.source == nil
    }

    static func credentialText(_ credential: CredentialExpiry) -> String {
        guard let left = credential.daysLeft, let day = expiryDay(credential) else {
            return noSSOCertificate(credential)
                ? L("No certificate uploaded") : L("Expiry not reported")
        }
        switch credential.state {
        case .expired:
            let ago = -left
            return ago <= 0 ? L("Expired (\(day))")
                : ago == 1 ? L("Expired 1 day ago (\(day))") : L("Expired \(ago) days ago (\(day))")
        case .expiring, .ok:
            return left == 1
                ? L("Expires in 1 day (\(day))") : L("Expires in \(left) days (\(day))")
        case .notReported: return L("Expiry not reported")
        }
    }

    /// The expiry as the Mac's own calendar day, to match `daysLeft`.
    static func expiryDay(_ credential: CredentialExpiry) -> String? {
        switch credential.source {
        case .day(let text)?: return text
        case .instant(let date)?:
            let local = Date.ISO8601FormatStyle(timeZone: .current).year().month().day()
            return date.formatted(local)
        case nil: return nil
        }
    }

    /// `yyyy-MM-dd` in this Mac's time zone.
    static func day(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
    }
}
