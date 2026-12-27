import CryptoKit
import Foundation
import os

/// Per-Mac record of the config.yaml values a shared workspace's peers could use against this Mac.
///
/// On a shared (synced) workspace every Mac that can write the folder writes config.yaml, and
/// three things in it are obeyed by every other Mac: where reports and snapshots are written
/// (`output.*`, `jamf_cli.data_dir`, with `allow_absolute_paths`), whether snapshots are deleted
/// (`retention`), and where the webhook goes (`notify.url`). Those keys stay in config.yaml, since
/// every Mac sharing the folder must agree on them, but each Mac pins the values it was set up
/// with in `AppSupport` and does not follow a later change until its operator confirms it.
///
/// A local workspace is never pinned. Pinning applies when `shared_workspace.enabled` is true,
/// the folder is on shared storage (`CloudStorage.isSharedStorage`), or a pin already exists; an
/// opt-out written into the shared file never turns an existing pin off, since a peer could
/// write it.
struct SharedConfigPin: Codable, Sendable, Equatable {
    var allowAbsolutePaths: Bool
    var outputDir: String
    var archiveDir: String
    var dataDir: String
    var retentionEnabled: Bool
    var retentionMode: String
    var retentionArchiveDir: String
    /// `shared_workspace.enabled` as typed: "true", "false" or "" when absent.
    var sharedEnabled: String
    var historicalDir: String
    var protectProfile: String
    /// `notify.detail` lowercased; "full" when absent.
    var notifyDetail: String
    /// Keys (`Key.rawValue`) pinned at first sight that this Mac's operator has not yet
    /// confirmed: an absolute folder outside the workspace, and `retention.mode: delete`.
    var unconfirmed: [String] = []
    /// Keys (`Key.rawValue`) a person's first sight of this workspace took from config.yaml and
    /// kept working: the webhook, its detail level and heartbeat, a Protect login other than the
    /// workspace's own and the logo, each only while set to something other than its default.
    /// Config Doctor lists them until one acknowledgement. Not `unconfirmed`: nothing here is
    /// held, and a key that is held shows only as its held row.
    var firstSightReview: [String] = []
    /// The part of `unconfirmed` held only because the workspace's first sight on this Mac
    /// happened in an unattended run (`FirstSightOrigin`): the webhook and a Protect login
    /// other than the workspace's own. A key counts only while it is also in `unconfirmed`.
    var heldAtUnattendedFirstSight: [String] = []
    /// Keys (`Key.rawValue`) this pin holds a value for. A key missing from it, because the app
    /// learned it after the pin was written, is pinned at its first sight rather than read as
    /// changed, so an upgrade does not stop every Mac's webhook.
    var pinnedKeys: [String] = Key.allCases.map(\.rawValue)
    /// `host` or `host:port` of the webhook URL. The URL itself is a credential and never
    /// leaves config.yaml; `notifyURLHash` is its SHA-256, so a changed path or token drifts too.
    var notifyURLHost: String
    var notifyURLHash: String = ""
    /// `html.history_file` as typed, tilde expanded: a file the HTML report appends to.
    var htmlHistoryFile: String = ""
    /// `branding.logo_path` as typed, tilde expanded: a file the workbook embeds.
    var brandingLogoPath: String = ""
    /// `notify.heartbeat`: whether the tick posts its daily card to the pinned webhook.
    var notifyHeartbeat: Bool = false
    /// `protect.backup_on_synced_storage`: whether a backup on shared storage includes Protect.
    var protectBackupOnSyncedStorage: Bool = false
    /// `backup.pro_on_synced_storage`: whether a backup on shared storage includes Jamf Pro.
    /// An absent key pins as false; whether it was absent is read from config.yaml, not the pin.
    var proBackupOnSyncedStorage: Bool = false
    /// `jamf_cli.keep_account_names`: whether saved snapshots keep account names. Pinned like the
    /// backup opt-ins: only a confirmed true keeps them.
    var keepAccountNames: Bool = false
    /// `output.timestamp_authority`, pinned as the webhook is: `host[:port]` and the SHA-256 of
    /// the URL, which can carry a token.
    var timestampAuthorityHost: String = ""
    var timestampAuthorityHash: String = ""
    /// `profiles.platform` as the decoder reads it; "" without a `profiles:` block.
    var platformProfile: String = ""
    /// `profiles.security_cloud` as the decoder reads it; "" without a `profiles:` block.
    var securityCloudProfile: String = ""
    /// `jamf_cli.collect_skip` as every typed name, normalized, sorted and comma-joined; narrowed
    /// to the optional kinds only when read, so a change to the kinds or the core set is no drift.
    var collectSkip: String = ""
    /// `jamf_cli.collect_opt_in` in the same form. Pinned as the CONFIRMED set: a source is on
    /// only while the file lists it and this holds it, so an addition waits for a Confirm.
    var collectOptIn: String = ""
    /// `output.file_prefix` as `ExportNaming.validFilePrefix` reads it; "" when absent or unusable.
    /// The log redactor keeps hiding it while config.yaml holds another value.
    var filePrefix: String = ""
    /// The workspace's product as `EnvironmentProfiles.Product` codes it (`jamf_pro`,
    /// `jamf_school`, `protect_only`), "" when config.yaml names none. Not a config key: the
    /// product is derived from the `profiles:` block or `school_cli` (`Key.product`).
    var product: String = ""
    /// What `retention.mode: delete` deletes by, recorded with the mode: a Confirm of `delete`
    /// accepts these too. Nil in a record saved by an app that does not know them.
    var retentionLimits: RetentionLimits?

    /// In `pinnedKeys` once the limits were recorded, in any mode. An older app that saves the
    /// record drops the field and keeps this, so limits it dropped are not taken from config.yaml
    /// a second time.
    private static let limitsEntry = "retention.limits"

    /// `retention`'s limits as `RetentionConfig` reads them.
    struct RetentionLimits: Codable, Sendable, Equatable {
        /// 0 for no age rule.
        let days: Int
        let count: Int
        let summaries: Bool

        init(_ config: RetentionConfig) {
            days = max(0, config.keepDays)
            count = config.keepCount
            summaries = config.includesSummaries
        }

        fileprivate var text: String {
            let age = days == 0 ? "any age" : "older than \(days) \(days == 1 ? "day" : "days")"
            // `Policy.isActive`: with neither limit set nothing is swept.
            let snapshots = days == 0 && count == 0
                ? "no limit set, so nothing is deleted" : "\(age), newest \(count) of a kind kept"
            return snapshots + ", summaries " + (summaries ? "too" : "kept")
        }
    }

    /// The mode as a row shows it and a Confirm compares it: `delete` with its limits.
    private var retentionText: String {
        guard retentionMode == RetentionConfig.Mode.delete.rawValue else { return retentionMode }
        return "\(retentionMode) (\(retentionLimits?.text ?? "limits not recorded"))"
    }

    /// Whether `config` has the recorded mode and, for `delete`, the recorded limits.
    private func accepts(_ config: RetentionConfig) -> Bool {
        config.resolvedMode.rawValue == retentionMode
            && (config.resolvedMode != .delete || RetentionLimits(config) == retentionLimits)
    }

    /// Archives in place of deleting: by the accepted limits, so what is moved is what this Mac
    /// would have deleted.
    private func archiveInstead(_ config: inout RetentionConfig) {
        config.mode = RetentionConfig.Mode.archive.rawValue
        guard retentionMode == RetentionConfig.Mode.delete.rawValue,
              let limits = retentionLimits else { return }
        config.snapshotKeepDays = limits.days
        config.snapshotKeepCount = limits.count
        config.includeSummaries = limits.summaries
    }

    /// One pinned key, named as it is written in config.yaml.
    enum Key: String, CaseIterable, Sendable {
        case allowAbsolutePaths = "output.allow_absolute_paths"
        case outputDir = "output.output_dir"
        case archiveDir = "output.archive_dir"
        case dataDir = "jamf_cli.data_dir"
        case retentionEnabled = "retention.enabled"
        case retentionMode = "retention.mode"
        case retentionArchiveDir = "retention.archive_dir"
        case sharedEnabled = "shared_workspace.enabled"
        case historicalDir = "charts.historical_csv_dir"
        case protectProfile = "protect.profile"
        case platformProfile = "profiles.platform"
        case securityCloudProfile = "profiles.security_cloud"
        case notifyDetail = "notify.detail"
        case notifyURL = "notify.url"
        case notifyHeartbeat = "notify.heartbeat"
        case htmlHistoryFile = "html.history_file"
        case brandingLogoPath = "branding.logo_path"
        case protectBackupOnSyncedStorage = "protect.backup_on_synced_storage"
        case proBackupOnSyncedStorage = "backup.pro_on_synced_storage"
        case keepAccountNames = "jamf_cli.keep_account_names"
        case timestampAuthority = "output.timestamp_authority"
        case collectSkip = "jamf_cli.collect_skip"
        case collectOptIn = "jamf_cli.collect_opt_in"
        case filePrefix = "output.file_prefix"
        /// Named for what Config Doctor and the banner show; the config keys it comes from are
        /// the `profiles:` block and `school_cli`, never a key of this name.
        case product = "product"

        /// `text(of:)` with everything a comparison needs: a URL's full hash.
        fileprivate func token(of pin: SharedConfigPin) -> String {
            switch self {
            case .notifyURL: "\(pin.notifyURLHost) \(pin.notifyURLHash)"
            case .timestampAuthority:
                "\(pin.timestampAuthorityHost) \(pin.timestampAuthorityHash)"
            case .product: pin.product
            default: text(of: pin)
            }
        }

        /// The keys that name a folder or file the app reads or writes.
        var isFolder: Bool {
            switch self {
            case .outputDir, .archiveDir, .dataDir, .historicalDir, .retentionArchiveDir,
                 .htmlHistoryFile, .brandingLogoPath: true
            default: false
            }
        }

        /// Place in `allCases`, which orders the rows and warnings.
        fileprivate var position: Int { Key.allCases.firstIndex(of: self) ?? Int.max }

        fileprivate func text(of pin: SharedConfigPin) -> String {
            switch self {
            case .allowAbsolutePaths: String(pin.allowAbsolutePaths)
            case .outputDir: pin.outputDir
            case .archiveDir: pin.archiveDir
            case .dataDir: pin.dataDir
            case .retentionEnabled: String(pin.retentionEnabled)
            case .retentionMode: pin.retentionText
            case .retentionArchiveDir: pin.retentionArchiveDir
            case .sharedEnabled: pin.sharedEnabled
            case .historicalDir: pin.historicalDir
            case .protectProfile: pin.protectProfile
            case .platformProfile: pin.platformProfile
            case .securityCloudProfile: pin.securityCloudProfile
            case .notifyDetail: pin.notifyDetail
            case .notifyHeartbeat: String(pin.notifyHeartbeat)
            case .htmlHistoryFile: pin.htmlHistoryFile
            case .brandingLogoPath: pin.brandingLogoPath
            case .protectBackupOnSyncedStorage: String(pin.protectBackupOnSyncedStorage)
            case .proBackupOnSyncedStorage: String(pin.proBackupOnSyncedStorage)
            case .keepAccountNames: String(pin.keepAccountNames)
            case .collectSkip: pin.collectSkip
            case .collectOptIn: pin.collectOptIn
            case .filePrefix: pin.filePrefix
            case .product:
                EnvironmentProfiles.Product(rawValue: pin.product)?.displayName ?? pin.product
            case .notifyURL: Self.urlText(pin.notifyURLHost, pin.notifyURLHash)
            case .timestampAuthority:
                Self.urlText(pin.timestampAuthorityHost, pin.timestampAuthorityHash)
            }
        }

        private static func urlText(_ host: String, _ hash: String) -> String {
            hash.isEmpty ? host : "\(host) (URL fingerprint \(hash.prefix(8)))"
        }

        fileprivate func copy(from source: SharedConfigPin, into pin: inout SharedConfigPin) {
            switch self {
            case .allowAbsolutePaths: pin.allowAbsolutePaths = source.allowAbsolutePaths
            case .outputDir: pin.outputDir = source.outputDir
            case .archiveDir: pin.archiveDir = source.archiveDir
            case .dataDir: pin.dataDir = source.dataDir
            case .retentionEnabled: pin.retentionEnabled = source.retentionEnabled
            case .retentionMode:
                pin.retentionMode = source.retentionMode
                pin.retentionLimits = source.retentionLimits
            case .retentionArchiveDir: pin.retentionArchiveDir = source.retentionArchiveDir
            case .sharedEnabled: pin.sharedEnabled = source.sharedEnabled
            case .historicalDir: pin.historicalDir = source.historicalDir
            case .protectProfile: pin.protectProfile = source.protectProfile
            case .platformProfile: pin.platformProfile = source.platformProfile
            case .securityCloudProfile:
                pin.securityCloudProfile = source.securityCloudProfile
            case .notifyDetail: pin.notifyDetail = source.notifyDetail
            case .notifyHeartbeat: pin.notifyHeartbeat = source.notifyHeartbeat
            case .htmlHistoryFile: pin.htmlHistoryFile = source.htmlHistoryFile
            case .brandingLogoPath: pin.brandingLogoPath = source.brandingLogoPath
            case .protectBackupOnSyncedStorage:
                pin.protectBackupOnSyncedStorage = source.protectBackupOnSyncedStorage
            case .proBackupOnSyncedStorage:
                pin.proBackupOnSyncedStorage = source.proBackupOnSyncedStorage
            case .keepAccountNames: pin.keepAccountNames = source.keepAccountNames
            case .collectSkip: pin.collectSkip = source.collectSkip
            case .collectOptIn: pin.collectOptIn = source.collectOptIn
            case .filePrefix: pin.filePrefix = source.filePrefix
            case .product: pin.product = source.product
            case .notifyURL:
                pin.notifyURLHost = source.notifyURLHost
                pin.notifyURLHash = source.notifyURLHash
            case .timestampAuthority:
                pin.timestampAuthorityHost = source.timestampAuthorityHost
                pin.timestampAuthorityHash = source.timestampAuthorityHash
            }
        }
    }

    struct Drift: Sendable, Equatable {
        let key: Key
        let pinned: String
        /// True when `pinned` is a note (first sight, unreadable pin) rather than a pinned value,
        /// so a value that merely looks like a note is still shown as a value.
        let pinnedIsNote: Bool
        /// What the row shows. The webhook shows host, port and a short fingerprint.
        let current: String
        /// What Confirm compares: the whole value, including the full URL hash.
        let currentToken: String

        init(
            key: Key, pinned: String, current: String, currentToken: String? = nil,
            pinnedIsNote: Bool = false
        ) {
            self.key = key
            self.pinned = pinned
            self.pinnedIsNote = pinnedIsNote
            self.current = current
            self.currentToken = currentToken ?? current
        }
    }

    /// A key that is answered leaves every list that waits on an answer for it.
    fileprivate mutating func release(_ key: Key) {
        unconfirmed.removeAll { $0 == key.rawValue }
        firstSightReview.removeAll { $0 == key.rawValue }
        heldAtUnattendedFirstSight.removeAll { $0 == key.rawValue }
        if key == .retentionMode { noteLimitsRecorded() }
    }

    private var hasLimitsEntry: Bool { pinnedKeys.contains(Self.limitsEntry) }

    private mutating func noteLimitsRecorded() {
        if !hasLimitsEntry { pinnedKeys.append(Self.limitsEntry) }
    }

    /// Each key whose value differs, in `Key.allCases` order.
    static func diff(pinned: SharedConfigPin, current: SharedConfigPin) -> [Drift] {
        Key.allCases.compactMap { key in
            let was = key.text(of: pinned)
            let now = key.text(of: current)
            // A file that names no product leaves the pinned one in force (`pinnedProduct`), so it
            // is no change to confirm: confirming it would empty the pin and let the next edit in
            // as a first sight.
            if key == .product, current.product.isEmpty, !pinned.product.isEmpty { return nil }
            return key.token(of: pinned) == key.token(of: current)
                ? nil
                : Drift(key: key, pinned: was, current: now, currentToken: key.token(of: current))
        }
    }

    /// One first-sight value awaiting its acknowledgement: what Config Doctor shows for it, and
    /// the whole value the acknowledgement compares.
    struct ReviewEntry: Sendable, Equatable {
        let key: Key
        let current: String
        let currentToken: String

        /// Whether `current` can be shown whole and as typed. One with hidden characters or past
        /// the display limit would be confirmed without being seen, so it is never answered.
        var isShownWhole: Bool { SharedConfigPin.canBeShownWhole(current) }
    }

    /// The one rule for what a row may ask a person to confirm: text with no hidden characters
    /// that fits the display limit, so what was read is all of what is stored.
    static func canBeShownWhole(_ text: String) -> Bool {
        !ConfigSchema.hasHiddenCharacters(text) && !ConfigSchema.fullDisplayText(text).truncated
    }

    static let firstSightNote = "(first seen, not confirmed)"
    static let unreadableNote = "(pin unreadable)"
    static let pinNotSavedNote = "(pin not saved)"
    static let configUnreadableNote = "(config.yaml unreadable)"

    /// The pin for a workspace seen for the first time. A folder or file outside the workspace
    /// (the logo included), a `delete` retention, Protect backups on synced storage turned on,
    /// a timestamp authority, a Platform profile other than the workspace's own, a Security
    /// Cloud login and a Protect login naming the workspace are pinned as unconfirmed: every
    /// run uses the safe value for them until one Confirm. The webhook, its detail level and
    /// heartbeat, a Protect login other than the workspace's own and the logo, when set, keep
    /// working and are listed in `firstSightReview` until one acknowledgement. When the first
    /// sight happens in an unattended run (`firstSightOrigin`), the webhook and a Protect login
    /// other than the workspace's own are held as well, and the pin records that in
    /// `heldAtUnattendedFirstSight`. The remaining keys are pinned as found.
    static func firstPin(
        current: SharedConfigPin, workspace: URL, profile: String,
        origin: FirstSightOrigin? = nil
    ) -> SharedConfigPin {
        var pin = current
        // Nothing is opted in until a Confirm, whatever the shared file already lists.
        pin.collectOptIn = ""
        pin.pinnedKeys = Key.allCases.map(\.rawValue)
        pin.noteLimitsRecorded()
        let held = unconfirmedKeys(
            current: current, workspace: workspace, profile: profile, among: Set(Key.allCases))
        // The one read of the origin: an unattended first sight also holds what nobody on this
        // Mac chose to take.
        let unattended = (origin ?? firstSightOrigin) == .unattended
            ? unattendedHeldKeys(current: current, profile: profile).filter { !held.contains($0) }
            : []
        pin.unconfirmed = (held + unattended).map(\.rawValue)
        pin.heldAtUnattendedFirstSight = unattended.map(\.rawValue)
        pin.firstSightReview = reviewKeys(current: current, profile: profile)
            .map(\.rawValue).filter { !pin.unconfirmed.contains($0) }
        return pin
    }

    /// What an unattended first sight holds beyond `unconfirmedKeys`: the webhook, and a Protect
    /// login other than the workspace's own (a login naming the workspace is always held).
    private static func unattendedHeldKeys(current: SharedConfigPin, profile: String) -> [Key] {
        var keys: [Key] = []
        if !current.protectProfile.isEmpty, current.protectProfile != profile {
            keys.append(.protectProfile)
        }
        if !current.notifyURLHash.isEmpty { keys.append(.notifyURL) }
        return keys
    }

    /// The keys a first sight keeps working and lists for one acknowledgement: a webhook and,
    /// with it, the two keys that say what it receives (the `full` detail level, the heartbeat
    /// on); a Protect login other than the workspace's own; a logo. Without a webhook neither
    /// notify key sends anything, so neither is listed, and `minimal` is the safe level.
    /// A Protect login naming the workspace is held instead (`unconfirmedKeys`).
    private static func reviewKeys(current: SharedConfigPin, profile: String) -> [Key] {
        var keys: [Key] = []
        if !current.notifyURLHash.isEmpty {
            keys.append(.notifyURL)
            if current.notifyDetail == NotifyConfig.Detail.full.rawValue {
                keys.append(.notifyDetail)
            }
            if current.notifyHeartbeat { keys.append(.notifyHeartbeat) }
        }
        if !current.protectProfile.isEmpty, current.protectProfile != profile {
            keys.append(.protectProfile)
        }
        if !current.brandingLogoPath.isEmpty { keys.append(.brandingLogoPath) }
        return keys.sorted { $0.position < $1.position }
    }

    /// Of `keys`, those whose value in `current` must wait for a Confirm.
    private static func unconfirmedKeys(
        current: SharedConfigPin, workspace: URL, profile: String, among keys: Set<Key>
    ) -> [Key] {
        let root = workspace.resolvingSymlinksInPath().standardizedFileURL.path
        func outside(_ value: String) -> Bool {
            guard value.hasPrefix("/") else { return false }
            let path = URL(fileURLWithPath: value)
                .resolvingSymlinksInPath().standardizedFileURL.path
            return path != root && !path.hasPrefix(root + "/")
        }
        let folders: [(Key, String)] = [
            (.outputDir, current.outputDir), (.archiveDir, current.archiveDir),
            (.dataDir, current.dataDir), (.historicalDir, current.historicalDir),
            (.retentionArchiveDir, current.retentionArchiveDir),
            (.htmlHistoryFile, current.htmlHistoryFile),
            (.brandingLogoPath, current.brandingLogoPath),
        ]
        var waiting = folders.filter { outside($0.1) }.map(\.0)
        if current.retentionMode == RetentionConfig.Mode.delete.rawValue {
            waiting.append(.retentionMode)
        }
        if current.protectBackupOnSyncedStorage { waiting.append(.protectBackupOnSyncedStorage) }
        if current.proBackupOnSyncedStorage { waiting.append(.proBackupOnSyncedStorage) }
        if current.keepAccountNames { waiting.append(.keepAccountNames) }
        if !current.collectOptIn.isEmpty { waiting.append(.collectOptIn) }
        // An address this Mac would send to is never taken on first sight.
        if !current.timestampAuthorityHash.isEmpty { waiting.append(.timestampAuthority) }
        // D18: a Platform profile other than the workspace's own is held until confirmed.
        // Compared exactly: a case variant of the workspace's name is held, which fails closed.
        if !current.platformProfile.isEmpty, current.platformProfile != profile {
            waiting.append(.platformProfile)
        }
        // D18: the Security Cloud login is held the same way, whatever it names.
        if !current.securityCloudProfile.isEmpty { waiting.append(.securityCloudProfile) }
        // A Protect login naming the workspace itself is a Protect-only environment, which a peer
        // can plant as a folder; it runs only after this Mac confirms it.
        if !current.protectProfile.isEmpty, current.protectProfile == profile {
            waiting.append(.protectProfile)
        }
        return waiting.filter(keys.contains)
    }

    /// `pin` with a first-sight pin for each key it holds no value for, nil when it holds them
    /// all. The same unconfirmed rule applies to those keys as at a workspace's first sight.
    /// A pin that holds no product (config.yaml named none when it was taken) takes the one the
    /// file names now as a first sight, listed once in `firstSightReview`: a product a peer
    /// completes there is seen, not drift, and every later edit is held against it.
    /// `only` limits the adoption to the keys a person was shown (a Confirm): a key outside it
    /// is not pinned at a value nobody saw, and the next look takes it at its own first sight.
    static func adoptingMissingKeys(
        _ pin: SharedConfigPin, current: SharedConfigPin, workspace: URL, profile: String,
        only shown: Set<Key>? = nil
    ) -> SharedConfigPin? {
        let missing = Set(Key.allCases.filter {
            !pin.pinnedKeys.contains($0.rawValue) && shown?.contains($0) ?? true
        })
        var upgraded = pin
        for key in missing {
            key.copy(from: current, into: &upgraded)
            upgraded.pinnedKeys.append(key.rawValue)
        }
        if missing.contains(.collectSkip) {
            upgraded.collectSkip = collectSkipText(
                collectSkipNames(current.collectSkip).filter(legacyCollectSkipKinds.contains))
        }
        if missing.contains(.collectOptIn) { upgraded.collectOptIn = "" }
        // The limits alone, never the mode beside them, and only those this Mac was using: beside
        // another mode they wait for a Confirm of the mode, which records them itself.
        if shown == nil, !pin.hasLimitsEntry {
            if current.retentionMode == pin.retentionMode {
                upgraded.retentionLimits = current.retentionLimits
            }
            upgraded.noteLimitsRecorded()
        }
        upgraded.unconfirmed += unconfirmedKeys(
            current: current, workspace: workspace, profile: profile, among: missing
        ).map(\.rawValue)
        if upgraded.product.isEmpty, !current.product.isEmpty, shown?.contains(.product) ?? true {
            Key.product.copy(from: current, into: &upgraded)
            if !upgraded.firstSightReview.contains(Key.product.rawValue) {
                upgraded.firstSightReview.append(Key.product.rawValue)
            }
        }
        return upgraded == pin ? nil : upgraded
    }

    // MARK: - Reading config.yaml

    /// The pinned values as config.yaml holds them now, read the way `WorkspacePaths`,
    /// `RetentionConfig` and `NotifyConfig` read them, or why they could not be read: the one
    /// reader of the file for the pin, and the answer a person is told the reason from.
    /// `profile` is the workspace's name, which the product depends on (`school_cli.profile` is
    /// the workspace's own or another login). A caller that reads one other field passes nil and
    /// gets an empty product, so a read that diffs or pins every key must pass the name.
    static func reading(
        workspace: URL, profile: String?
    ) -> Result<SharedConfigPin, ConfigLoader.LoadError> {
        let url = workspace.appendingPathComponent("config.yaml")
        return ConfigLoader.loadedText(from: url).flatMap { text in
            Result { try ConfigLoader.rawMapping(fromYAML: text) }
                .mapError { ConfigLoader.LoadError.decodeError(url.lastPathComponent, $0) }
        }.map { current(fromRoot: $0, profile: profile) }
    }

    /// `reading(workspace:profile:)` for a caller that needs no reason: nil when the file is
    /// missing or unreadable.
    static func current(workspace: URL, profile: String?) -> SharedConfigPin? {
        try? reading(workspace: workspace, profile: profile).get()
    }

    /// The pinned values `text` holds, read as `current(workspace:)` reads the file.
    static func current(fromYAML text: String, profile: String?) -> SharedConfigPin? {
        guard let root = try? ConfigLoader.rawMapping(fromYAML: text) else { return nil }
        return current(fromRoot: root, profile: profile)
    }

    private static func current(
        fromRoot root: [String: Any], profile: String?
    ) -> SharedConfigPin {
        func raw(_ section: String, _ key: String) -> Any? {
            ConfigLoader.rawValue(at: [section, key], in: root)
        }
        func path(_ section: String, _ key: String) -> String {
            let typed = (raw(section, key) as? String) ?? ""
            return WorkspacePaths.expandTilde(
                typed.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let mode = ((raw("retention", "mode") as? String) ?? "").lowercased()
        let detail = ((raw("notify", "detail") as? String) ?? "")
            .trimmingCharacters(in: .whitespaces).lowercased()
        let notifyDetail = detail.isEmpty ? "full" : detail
        let typedURL = ((raw("notify", "url") as? String) ?? "")
            .trimmingCharacters(in: .whitespaces)
        let authority = ((raw("output", "timestamp_authority") as? String) ?? "")
            .trimmingCharacters(in: .whitespaces)
        // The Protect login is `profiles.protect` once that block exists, as `EnvironmentProfiles`
        // reads it, so the one pin key covers both forms and a peer cannot add the block unseen.
        // Read as the decoder reads it, so the pinned name is the one jamf-cli receives.
        let protectProfile = ConfigLoader.rawValue(at: ["profiles"], in: root) is [String: Any]
            ? raw("profiles", "protect") : raw("protect", "profile")
        let platformProfile = ConfigLoader.rawValue(at: ["profiles"], in: root) is [String: Any]
            ? raw("profiles", "platform") : nil
        let securityCloudProfile =
            ConfigLoader.rawValue(at: ["profiles"], in: root) is [String: Any]
            ? raw("profiles", "security_cloud") : nil
        return SharedConfigPin(
            allowAbsolutePaths: WorkspacePaths.optIn(raw("output", "allow_absolute_paths")) == true,
            outputDir: path("output", "output_dir"),
            archiveDir: path("output", "archive_dir"),
            dataDir: path("jamf_cli", "data_dir"),
            retentionEnabled: (raw("retention", "enabled") as? Bool) ?? false,
            retentionMode: RetentionConfig.Mode(rawValue: mode)?.rawValue ?? "archive",
            retentionArchiveDir: path("retention", "archive_dir"),
            sharedEnabled: (raw("shared_workspace", "enabled") as? Bool).map { String($0) } ?? "",
            historicalDir: path("charts", "historical_csv_dir"),
            protectProfile: (ConfigLoader.textValue(protectProfile) ?? "")
                .trimmingCharacters(in: .whitespaces),
            notifyDetail: notifyDetail,
            notifyURLHost: webhookHost(typedURL),
            notifyURLHash: typedURL.isEmpty ? "" : SharedConfigPin.sha256Hex(typedURL),
            htmlHistoryFile: path("html", "history_file"),
            brandingLogoPath: path("branding", "logo_path"),
            notifyHeartbeat: (raw("notify", "heartbeat") as? Bool) ?? false,
            protectBackupOnSyncedStorage:
                (raw("protect", "backup_on_synced_storage") as? Bool) ?? false,
            proBackupOnSyncedStorage:
                (raw("backup", "pro_on_synced_storage") as? Bool) ?? false,
            keepAccountNames: (raw("jamf_cli", "keep_account_names") as? Bool) ?? false,
            timestampAuthorityHost: webhookHost(authority),
            timestampAuthorityHash: authority.isEmpty ? "" : SharedConfigPin.sha256Hex(authority),
            platformProfile: (ConfigLoader.textValue(platformProfile) ?? "")
                .trimmingCharacters(in: .whitespaces),
            securityCloudProfile: (ConfigLoader.textValue(securityCloudProfile) ?? "")
                .trimmingCharacters(in: .whitespaces),
            collectSkip: collectSkipText(raw("jamf_cli", "collect_skip")),
            collectOptIn: collectOptInText(raw("jamf_cli", "collect_opt_in")),
            filePrefix: ExportNaming.validFilePrefix(
                ConfigLoader.textValue(raw("output", "file_prefix"))) ?? "",
            product: profile.flatMap {
                EnvironmentProfiles.product(fromRaw: root, workspace: $0)?.rawValue
            } ?? "",
            retentionLimits: retentionLimits(fromRoot: root)
        )
    }

    /// Through the decoder, so the recorded limits are the ones a sweep would use, and without the
    /// block's other keys, which the whole file's load reads less strictly. Nil when a limit does
    /// not decode, which turns retention off: no number stands in for it.
    private static func retentionLimits(fromRoot root: [String: Any]) -> RetentionLimits? {
        let names = [RetentionConfig.CodingKeys.snapshotKeepDays, .snapshotKeepCount,
                     .includeSummaries].map(\.rawValue)
        let block = (ConfigLoader.rawValue(at: ["retention"], in: root) as? [String: Any] ?? [:])
            .filter { names.contains($0.key) }
        guard let data = try? JSONSerialization.checkedData(withJSONObject: block),
              let config = try? JSONDecoder().decode(RetentionConfig.self, from: data)
        else { return nil }
        return RetentionLimits(config)
    }

    /// The pinned form of a `collect_skip` or `collect_opt_in` value: every typed name
    /// normalized, sorted, joined.
    static func collectSkipText(_ raw: Any?) -> String {
        let names = (raw as? [Any])?.compactMap { $0 as? String } ?? []
        return Set(names.map(ReportEngine.normalizedKind).filter { !$0.isEmpty })
            .sorted().joined(separator: ", ")
    }

    /// `collectSkipText` narrowed to the opt-in kinds that exist, so a name no build reads is
    /// never pinned and a kind a later build adds always needs its own Confirm.
    static func collectOptInText(_ raw: Any?) -> String {
        collectSkipNames(collectSkipText(raw))
            .filter(ReportEngine.serverHealthOptInKinds.contains).joined(separator: ", ")
    }

    private struct CachedProduct: Sendable {
        let stamp: FileStamp?
        let product: EnvironmentProfiles.Product?
    }

    /// By pin file path: `EnvironmentProfiles.resolve` asks on every read, from dozens of
    /// places, so a call stats the pin and reads it only when it changed.
    private static let productCache = OSAllocatedUnfairLock(
        initialState: [String: CachedProduct]())

    /// The product this Mac pinned for `profile`, or nil when it holds none to apply: no pin
    /// yet (`check` writes the first one, a look never does), a pin from before the key
    /// existed (the next `check` adopts it), a pin that names no product, or a pin that cannot
    /// be read, where the file's own product stands as before. A pin file that exists makes the
    /// shared-config rules apply to the workspace (`appliesTo`), so no sharing switch is read.
    static func pinnedProduct(profile: String, appSupport: URL) -> EnvironmentProfiles.Product? {
        guard let url = storeURL(workspace: profile, appSupport: appSupport) else { return nil }
        let stamp = FileStamp(of: url)
        // The product a look that could not save its pin saw.
        let unsaved = unsavedLook(profile: profile, appSupport: appSupport)
            .flatMap { EnvironmentProfiles.Product(rawValue: $0.pin.product) }
        if let cached = productCache.withLock({ $0[url.path] }), cached.stamp == stamp {
            return cached.product ?? unsaved
        }
        let product = read(profile: profile, appSupport: appSupport).pin.flatMap { pin in
            pin.pinnedKeys.contains(Key.product.rawValue)
                ? EnvironmentProfiles.Product(rawValue: pin.product) : nil
        }
        productCache.withLock { $0[url.path] = CachedProduct(stamp: stamp, product: product) }
        return product ?? unsaved
    }

    /// Whether the product of a workspace whose file says Protect-only is settled on this Mac:
    /// it is the pinned one, or the pin cannot be read and the product follows the file. A
    /// Protect-only workspace names itself as its Protect login, so a pin with no login, or with
    /// another one (an add-on's), took that product from the file later than its own values: this
    /// Mac never had the workspace as Protect-only, and it stays as it was.
    static func runsAsProtectOnly(profile: String, appSupport: URL) -> Bool {
        let stored = read(profile: profile, appSupport: appSupport)
        if case .unreadable = stored { return true }
        let held = stored.pin ?? unsavedLook(profile: profile, appSupport: appSupport)?.pin
        return held?.protectProfile == profile
            && pinnedProduct(profile: profile, appSupport: appSupport) == .protectOnly
    }

    /// Whether this Mac's pin for `profile` is there and cannot be read.
    static func isUnreadable(profile: String, appSupport: URL) -> Bool {
        if case .unreadable = read(profile: profile, appSupport: appSupport) { return true }
        return false
    }

    /// Why a held `key` is not used, for a log line or a skip reason. It claims no change: the key
    /// can wait since this Mac first saw it, and with a record that cannot be read nobody knows.
    static func notConfirmedText(
        _ key: String, profile: String, appSupport: URL = AppSupport.directory()
    ) -> String {
        notConfirmedText(
            key, recordUnreadable: isUnreadable(profile: profile, appSupport: appSupport))
    }

    static func notConfirmedText(_ key: String, recordUnreadable: Bool) -> String {
        recordUnreadable
            ? "\(key) is not confirmed: this Mac cannot read its record of the shared settings "
                + "it accepted"
            : "\(key) in the shared config.yaml is not confirmed on this Mac"
    }

    static func collectSkipNames(_ text: String) -> [String] {
        text.isEmpty ? [] : text.components(separatedBy: ", ")
    }

    /// What builds before 2.12 honoured in `collect_skip`. A pin learning the key takes only
    /// these at first sight: any other entry was ignored then, so it must not come alive unseen.
    static let legacyCollectSkipKinds: Set<String> = [
        "patch-status", "patch-device-failures", "profile-status", "update-status",
        "update-device-failures", "sofa", "security-risk", "school-device-detail",
        ReportEngine.dashboardKind,
    ]

    private static func webhookHost(_ url: String) -> String {
        guard let parsed = URL(string: url), let host = parsed.host?.lowercased() else { return "" }
        return parsed.port.map { "\(host):\($0)" } ?? host
    }

    private static func sha256Hex(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Store

    /// `<AppSupport>/shared-config-pin-<WorkspaceID.pathComponent>.json`, 0600: the name a pin
    /// had before 2.12, when the workspace ID was its profile. Nil for a name that is no
    /// workspace ID, which has no pin.
    static func storeURL(workspace: String, appSupport: URL) -> URL? {
        WorkspaceID(workspace).map {
            appSupport.appendingPathComponent("shared-config-pin-\($0.pathComponent).json")
        }
    }

    /// What the store holds. Only a missing file is a first sight: a pin that exists but
    /// cannot be read is `unreadable`, never a reason to pin the file's current contents.
    enum Stored: Sendable {
        case absent
        case unreadable
        case pin(SharedConfigPin)

        var pin: SharedConfigPin? {
            if case .pin(let pin) = self { return pin }
            return nil
        }
    }

    /// Set while a run record gathers what to hide (`RunRecordLogins`), where this Mac's
    /// unreadable record is no gap: unlike config.yaml, its logins were never in the app's hands,
    /// so no line of a run can print one.
    @TaskLocal static var unreadRecordIsNoGap = false

    static func read(profile: String, appSupport: URL) -> Stored {
        // `isPresent` does not follow a link: one with nothing behind it is a pin that cannot be
        // read, not a first sight, which an exclusive first pin could never replace. A name that
        // cannot be looked at is one too.
        guard let url = storeURL(workspace: profile, appSupport: appSupport),
              ConfigLoader.isPresent(url) else { return .absent }
        return decoded(at: url)
    }

    /// The pin file at `url`, which exists: its pin, or `unreadable`. The one place a pin file is
    /// read, so a pin taken aside by `removePin` is read the way `read` reads it.
    private static func decoded(at url: URL) -> Stored {
        guard let data = bytes(at: url),
              let pin = try? JSONDecoder().decode(SharedConfigPin.self, from: data)
        else {
            // The logins and file prefix it pins are then not added to what gets hidden.
            if !unreadRecordIsNoGap { LogRedactor.noteGap() }
            return .unreadable
        }
        return .pin(pin)
    }

    /// The one raw read of a file in this Mac's own settings folder (the pin, the removal marker),
    /// not of a workspace file.
    private static func bytes(at url: URL) -> Data? { try? Data(contentsOf: url) }

    static func load(profile: String, appSupport: URL) -> SharedConfigPin? {
        read(profile: profile, appSupport: appSupport).pin
    }

    /// The file is created owner-only: `AtomicInstall` sets the mode on the staged file before it
    /// is installed, so the pin is never readable by others, even for a moment, and a failure
    /// publishes nothing. `exclusive` never replaces a pin that is there and throws
    /// `CocoaError.fileWriteFileExists` instead.
    static func save(
        _ pin: SharedConfigPin, profile: String, appSupport: URL, exclusive: Bool = false
    ) throws {
        guard let url = storeURL(workspace: profile, appSupport: appSupport) else {
            throw CocoaError(.fileWriteInvalidFileName)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try AtomicInstall.write(
            try encoder.encode(pin), to: url, mode: 0o600, exclusive: exclusive)
        productCache.withLock { _ = $0.removeValue(forKey: url.path) }
        dropUnsavedLook(ifHeldBy: pin, at: url)
    }

    /// The write after a read that found no pin: the first pin of a workspace. A pin another
    /// process wrote since (a catch-up, the app and a tick looking at once) stands, and the
    /// caller learns it as `alreadyPinned`; two first looks never overwrite each other.
    static func saveFirst(_ pin: SharedConfigPin, profile: String, appSupport: URL) throws {
        do {
            try save(pin, profile: profile, appSupport: appSupport, exclusive: true)
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            throw ConfirmError.alreadyPinned
        }
    }

    /// The write after a read: a pin that read as absent is only created (`saveFirst`, refused as
    /// `changedSinceShown` when another process's came first); any other state is replaced.
    static func save(
        _ pin: SharedConfigPin, after read: Stored, profile: String, appSupport: URL
    ) throws {
        guard case .absent = read else {
            return try save(pin, profile: profile, appSupport: appSupport)
        }
        do {
            try saveFirst(pin, profile: profile, appSupport: appSupport)
        } catch ConfirmError.alreadyPinned {
            throw ConfirmError.changedSinceShown
        }
    }

    /// What stands at the pin's name while a removal is under way. It does not decode as a pin,
    /// so every reader finds an unreadable one and holds every key `check` holds, and a removal
    /// that cannot finish leaves the workspace held, not released. A Confirm in Config Doctor
    /// replaces it.
    private static let removalMarker = Data("removal pending: this is not a pin\n".utf8)

    /// Removes the pin at `url` only if it is `shown`. The pin and a marker trade places in one
    /// step, so what is compared is the very file taken away (a pin written since the preview is
    /// put back, not deleted unread) and no reader finds the workspace with no
    /// pin (which reads as local, and lets values and a webhook another Mac wrote take effect)
    /// while the pin is checked, and a stop that stops half way, or whose put-back fails, still
    /// holds every value. States of the pin's name: the pin; the marker, with the pin aside; no
    /// entry, once the marker is moved aside to be deleted. A pin saved between the last read of
    /// the marker and that move leaves the name empty only until it is put back.
    /// `notPinned` for no file; `pinUnreadable` and
    /// `changedSinceShown` put the pin back as it was, and `pinNotRestored` says it could not be
    /// put back. `whileAside` runs with the pin aside and `beforeRemoval` after the marker is
    /// read, for a test that stands in for another process.
    static func removePin(
        at url: URL, ifEqualTo shown: SharedConfigPin,
        whileAside: (URL) -> Void = { _ in }, beforeRemoval: () -> Void = {}
    ) throws {
        let aside = keptName(for: url)
        try AtomicInstall.write(removalMarker, to: aside, mode: 0o600, exclusive: true)
        do {
            try AtomicInstall.exchange(aside, url)
        } catch {
            drop(aside)
            throw (error as? POSIXError)?.code == .ENOENT ? ConfirmError.notPinned : error
        }
        // Another stop on this Mac got here first: what was taken is its marker, and the one now
        // at the name is the same bytes, so that stop finishes as if this one never ran.
        if bytes(at: aside) == removalMarker {
            drop(aside)
            throw ConfirmError.changedSinceShown
        }
        whileAside(aside)
        guard let taken = decoded(at: aside).pin else {
            try putBack(aside, at: url)
            throw ConfirmError.pinUnreadable
        }
        guard taken == shown else {
            try putBack(aside, at: url)
            throw ConfirmError.changedSinceShown
        }
        // Only the marker is removed. Another process's pin at the name stands, and the aside is
        // dropped; anything else (the name unreadable or gone, bytes that are no pin) is not a
        // pin that replaced this one, so the pin this Mac held goes back.
        let standing = bytes(at: url)
        guard standing == removalMarker else {
            if standing != nil, decoded(at: url).pin != nil {
                drop(aside)
            } else {
                try putBack(aside, at: url)
            }
            throw ConfirmError.changedSinceShown
        }
        beforeRemoval()
        // Moved aside before it is deleted, so what is deleted is the entry that was read: a pin
        // another process saved since the read above goes back. A marker that cannot be moved
        // leaves the workspace held, and the pin goes back where it was.
        let last = keptName(for: url)
        do {
            try FileManager.default.moveItem(at: url, to: last)
        } catch {
            let gone = !AtomicInstall.isEntry(url)
            try putBack(aside, at: url)
            throw gone ? ConfirmError.changedSinceShown : error
        }
        guard bytes(at: last) == removalMarker else {
            if decoded(at: last).pin != nil {
                try putBackNewer(last, orOlder: aside, at: url)
            } else {
                noteKept(last, ConfirmError.pinUnreadable)
                try putBack(aside, at: url)
            }
            throw ConfirmError.changedSinceShown
        }
        drop(last)
        drop(aside)
    }

    /// Removes a copy a finished removal needs no more, and says where one that stays is.
    private static func drop(_ copy: URL) {
        do { try FileManager.default.removeItem(at: copy) } catch {
            AppLogger.collect.error(
                "SharedConfigPin: a copy no longer needed is still at \(copy.path, privacy: .private): \(error.englishDescription, privacy: .private)")
        }
    }

    /// Returns the pin another process saved to its place, unless a newer one stands there, and
    /// drops the older one. When it cannot go back the older one does, so the name does not stay
    /// empty, which reads as no pin.
    static func putBackNewer(_ newer: URL, orOlder aside: URL, at url: URL) throws {
        do {
            try restore(newer, at: url)
        } catch {
            noteKept(newer, error)
            return try putBack(aside, at: url)
        }
        drop(aside)
    }

    /// Puts `copy` at the pin's name unless a pin stands there: one saved in the meantime is, but
    /// for two stops at once, the newer statement of what this Mac accepted, so it stays and
    /// `copy` keeps its own name, or goes when its bytes are the same. The marker and anything
    /// else that is no pin are replaced in one step, so the name is never empty, and what comes
    /// out is looked at: a pin saved between the look and the swap gets the name back.
    /// `beforeSwap` runs in that gap, for a test that stands in for another process.
    static func restore(_ copy: URL, at url: URL, beforeSwap: () -> Void = {}) throws {
        var last = POSIXError(.EEXIST)
        for _ in 0..<3 {
            if decoded(at: url).pin != nil { return setAside(copy, for: url) }
            // A swap would take a folder and what is in it.
            if AtomicInstall.isRealFolder(url) { throw POSIXError(.EISDIR) }
            do {
                guard AtomicInstall.isEntry(url) else {
                    return try AtomicInstall.installExclusive(copy, at: url)
                }
                beforeSwap()
                try AtomicInstall.exchange(copy, url)
                guard decoded(at: copy).pin != nil else { return drop(copy) }
                // shortcut: a pin saved between these two swaps comes out here and is the one kept
                // aside. No pin is lost; rank the two if that ever happens.
                try AtomicInstall.exchange(copy, url)
            } catch let error as POSIXError where [.EEXIST, .ENOENT].contains(error.code)
                && AtomicInstall.isEntry(copy) {
                last = error  // the name was taken or went in between: look again
            }
        }
        throw last
    }

    private static func setAside(_ copy: URL, for standing: URL) {
        if let held = bytes(at: copy), held == bytes(at: standing) { return drop(copy) }
        AppLogger.collect.notice(
            "SharedConfigPin: another pin stands; the one not put back is at \(copy.path, privacy: .private)")
    }

    /// No entry at the pin's name reads as no pin, which releases what the pin held: a name a
    /// failed put-back left empty gets the marker again.
    private static func holdEmptyName(_ url: URL) {
        guard !AtomicInstall.isEntry(url) else { return }
        do {
            try AtomicInstall.write(removalMarker, to: url, mode: 0o600, exclusive: true)
        } catch {
            AppLogger.collect.error(
                "SharedConfigPin: the pin's name stays empty: \(error.englishDescription, privacy: .private)")
        }
    }

    /// Returns a pin taken aside to its place, over the marker but not over a pin saved in the
    /// meantime (`restore`). A pin that cannot go back stays under `keptName`, the log says where,
    /// and the caller is told, not left to report the pin as unchanged. The marker stays at the
    /// pin's name, so the workspace is held until a Confirm.
    private static func putBack(_ aside: URL, at url: URL) throws {
        do {
            try restore(aside, at: url)
        } catch {
            noteKept(aside, error)
            holdEmptyName(url)
            throw ConfirmError.pinNotRestored
        }
    }

    /// The name a pin is moved aside to: one the staging sweep never matches, from the start,
    /// since whatever stops a pin going back can stop a rename to a kept name too. A stop that
    /// is killed half way leaves it there, and the marker holds the workspace.
    private static func keptName(for url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(
            "\(url.lastPathComponent).recovered-\(UUID().uuidString)")
    }

    private static func noteKept(_ pin: URL, _ error: any Error) {
        AppLogger.collect.error(
            "SharedConfigPin: a pin could not be put back; it is at \(pin.path, privacy: .private): \(error.englishDescription, privacy: .private)")
    }

    // MARK: - Who caused a first sight

    /// Who caused a workspace's first sight on this Mac. The app, the included CLI and every CLI
    /// command are a `person`; the scheduled tick (`--tick`, `--scheduled-run`) is `unattended`.
    enum FirstSightOrigin: Sendable, Equatable {
        case person, unattended
    }

    private static let originState = OSAllocatedUnfairLock(
        initialState: FirstSightOrigin.person)

    /// Read in one place, `firstPin`, so every path that can write a first pin (`check`, both
    /// `confirm` overloads) gets the same answer, and `adoptingMissingKeys` never reads it.
    static var firstSightOrigin: FirstSightOrigin { originState.withLock { $0 } }

    /// For a collect the app starts on its own (the daily catch-up over every runnable
    /// workspace): writes the first pin of a shared workspace this Mac has none for as an
    /// unattended first sight, before anything in the collect reads it, since nobody on this
    /// Mac chose that workspace. Nothing for a local workspace or one that already has a pin.
    /// Not the process origin: a person's action in the same process stays a person's. The hold
    /// exists only once the pin is on disk: the collect's own check runs as a person's, so with
    /// no pin saved it would write a person's first pin and take the values in unreviewed.
    enum AutomaticRunPin: Equatable, Sendable {
        /// A pin holds the values, or none applies (a local workspace). A pin file nobody can
        /// read counts: the collect's own check fails closed on it.
        case ready
        /// No first pin is on disk: the collect must not run on this pass.
        case notHeld(NotHeld)

        enum NotHeld: Equatable, Sendable {
            /// The first pin could not be written; `detail` is the write error, which can name a
            /// folder on this Mac, so it goes to the private log and nowhere else.
            case couldNotSave(detail: String)
            /// config.yaml cannot be read, so no first pin was written. `reason` is
            /// `ConfigLoader.unreadableText`: English, with no path.
            case configUnreadable(reason: String)

            /// Fixed words with no path, fit for a Run History log kept in the workspace folder
            /// (which can be shared storage).
            var summary: String {
                switch self {
                case .couldNotSave:
                    "the Mac running the catch-up could not save its first look at the "
                        + "workspace's settings"
                case .configUnreadable(let reason):
                    reason
                }
            }

            var detail: String {
                if case .couldNotSave(let detail) = self { return detail }
                return summary
            }
        }
    }

    static func pinForAutomaticRun(
        profile: String, appSupport: URL = AppSupport.directory()
    ) -> AutomaticRunPin {
        automaticRunPin(
            after: check(profile: profile, appSupport: appSupport, origin: .unattended),
            stored: read(profile: profile, appSupport: appSupport))
    }

    /// `pinForAutomaticRun`'s answer from the check and the pin store as read after it.
    static func automaticRunPin(after result: Check, stored: Stored) -> AutomaticRunPin {
        guard !result.isLocal, case .absent = stored else { return .ready }
        // No first pin is written for a config.yaml nobody can read, and it can become readable
        // before the collect's own check, which would write a person's first pin.
        if let unreadable = result.unreadableConfig {
            return .notHeld(.configUnreadable(reason: ConfigLoader.unreadableText(for: unreadable)))
        }
        return .notHeld(.couldNotSave(detail: result.notes.first ?? "no pin on this Mac"))
    }

    /// The origin a process entry has: only the scheduled tick is unattended.
    static func firstSightOrigin(forArguments arguments: [String]) -> FirstSightOrigin {
        arguments.count > 1 && (arguments[1] == "--tick" || arguments[1] == "--scheduled-run")
            ? .unattended : .person
    }

    /// Called once by the process entry, above the first pin read. It only ever turns the
    /// origin to unattended, so nothing in the process clears it.
    static func adoptProcessFirstSightOrigin(arguments: [String]) {
        guard firstSightOrigin(forArguments: arguments) == .unattended else { return }
        originState.withLock { $0 = .unattended }
    }

    #if DEBUG
    /// Runs `body` with the origin set and puts the previous one back afterwards, also when
    /// `body` throws. The only way a test sets the origin.
    static func withFirstSightOrigin<T>(
        _ origin: FirstSightOrigin, _ body: () throws -> T
    ) rethrows -> T {
        let previous = originState.withLock { state -> FirstSightOrigin in
            defer { state = origin }
            return state
        }
        defer { originState.withLock { $0 = previous } }
        return try body()
    }

    /// `withFirstSightOrigin` for an async body. `T` is `Sendable` as in `AttentionLog.recording`:
    /// Swift 6.1 refuses a result sent back out of the isolation the body ran in.
    static func withFirstSightOrigin<T: Sendable>(
        _ origin: FirstSightOrigin,
        isolation: isolated (any Actor)? = #isolation,
        _ body: () async throws -> T
    ) async rethrows -> T {
        let previous = originState.withLock { state -> FirstSightOrigin in
            defer { state = origin }
            return state
        }
        defer { originState.withLock { $0 = previous } }
        return try await body()
    }
    #endif

    // MARK: - Check

    /// What `check` found. `drifts` is empty for a local workspace, a first sight that was saved
    /// and a clean one; a first sight that could not be saved holds every key (`pinNotSavedNote`).
    struct Check: Sendable {
        let workspace: URL?
        let pinned: SharedConfigPin?
        let drifts: [Drift]
        /// Lines for the run log about the check itself, such as a pin that could not be saved.
        var notes: [String] = []
        /// No pin applies: the workspace is not shared and this Mac holds no pin for it (or the
        /// profile has no workspace). Only then is a nil `pinned` with no drifts a clean answer.
        var isLocal = false
        /// The first-sight values still waiting for an acknowledgement (`ReviewEntry`).
        var review: [ReviewEntry] = []
        /// Why config.yaml could not be read, when that is what `drifts` stands for: every key
        /// is drifted (fail closed), and a Confirm cannot answer a file nobody can read.
        var unreadableConfig: ConfigLoader.LoadError?
        /// This Mac's pin exists and cannot be read (damaged, or a stop's marker stands), which
        /// is why every key is held; nothing changed. The run says so (`checkpoint`).
        var pinUnreadable = false

        func isDrifted(_ key: Key) -> Bool { drifts.contains { $0.key == key } }

        /// Whether `key` waits for a Confirm: it differs from the pin and the file reads. An
        /// unreadable config.yaml holds every key and offers no Confirm; Config Doctor says why.
        func awaitsConfirm(_ key: Key) -> Bool { unreadableConfig == nil && isDrifted(key) }
    }

    /// The token an unreadable config.yaml's drifts carry: no real value has it, so a Confirm shown
    /// while the file could not be read never matches an unset key once it can.
    static let unreadableToken = "\u{0}unreadable"

    /// The first look of this process that could not save what it had to pin, by pin file path:
    /// why, and the pin it would have written. It stands in for that pin, so every reader holds
    /// the same keys and a change made since reads as a change once a pin is saved, not as a
    /// first sight. Dropped once a pin on disk, whoever saved it, lists every key it holds, and
    /// by a stop.
    private struct UnsavedLook: Sendable {
        var why: String
        let pin: SharedConfigPin
    }

    private static let unsavedLooks = OSAllocatedUnfairLock(
        initialState: [String: UnsavedLook]())

    private static func unsavedLook(profile: String, appSupport: URL) -> UnsavedLook? {
        storeURL(workspace: profile, appSupport: appSupport).flatMap { url in
            unsavedLooks.withLock { $0[url.path] }
        }
    }

    private static func dropUnsavedLook(ifHeldBy pin: SharedConfigPin, at url: URL) {
        unsavedLooks.withLock { looks in
            if let look = looks[url.path], adoptedKeys(stored: pin, upgraded: look.pin).isEmpty {
                looks.removeValue(forKey: url.path)
            }
        }
    }

    /// Keeps the earliest look: a later one that cannot save either changes only the reason.
    private static func remember(
        _ pin: SharedConfigPin, why: String, profile: String, appSupport: URL
    ) {
        guard let url = storeURL(workspace: profile, appSupport: appSupport) else { return }
        unsavedLooks.withLock {
            $0[url.path, default: UnsavedLook(why: why, pin: pin)].why = why
        }
    }

    /// Compares config.yaml with this Mac's pin. A shared workspace with no pin yet pins what it
    /// holds now (the values the operator set up with) and reports no drift, unless it cannot
    /// save that pin: then every key is held until it can. `persist: false`
    /// writes nothing: the pin a first sight or an upgrade would write is only compared against.
    static func check(
        profile: String, appSupport: URL = AppSupport.directory(), persist: Bool = true,
        origin: FirstSightOrigin? = nil, syncProbe: CloudStorage.SyncProbe = .live,
        treatingAsShared: Bool = false
    ) -> Check {
        guard let workspace = ProfileService.workspaceURL(for: profile) else {
            return Check(workspace: nil, pinned: nil, drifts: [], isLocal: true)
        }
        let current: SharedConfigPin
        switch sharedCurrent(
            profile: profile, workspace: workspace, appSupport: appSupport, syncProbe: syncProbe,
            treatingAsShared: treatingAsShared) {
        case .local:
            return Check(workspace: workspace, pinned: nil, drifts: [], isLocal: true)
        case .unreadable(let reason):
            // Fail closed: a pinned or shared workspace whose config.yaml cannot be read now (gone,
            // oversized, not a file) has no value to compare, so every key reads as changed.
            let drifts = Key.allCases.map {
                Drift(key: $0, pinned: configUnreadableNote, current: configUnreadableNote,
                      currentToken: unreadableToken, pinnedIsNote: true)
            }
            return Check(
                workspace: workspace, pinned: nil, drifts: drifts, unreadableConfig: reason)
        case .readable(let read): current = read
        }
        switch read(profile: profile, appSupport: appSupport) {
        case .absent:
            // Nil: a pin is on disk now, and this look is judged against it.
            return firstLook(
                current: current, workspace: workspace, profile: profile, appSupport: appSupport,
                persist: persist, origin: origin)
                ?? check(
                    profile: profile, appSupport: appSupport, persist: persist,
                    origin: origin, syncProbe: syncProbe, treatingAsShared: treatingAsShared)
        case .unreadable:
            // Fail closed: with no pin to compare against, every key reads as changed.
            return Check(
                workspace: workspace, pinned: nil,
                drifts: Key.allCases.map { held($0, unreadableNote, current: current) },
                pinUnreadable: true)
        case .pin(let stored):
            var notes: [String] = []
            var pinned = stored
            if let url = storeURL(workspace: profile, appSupport: appSupport) {
                dropUnsavedLook(ifHeldBy: stored, at: url)
            }
            // A key an earlier look adopted and could not save is adopted as that look saw it.
            let earlier = unsavedLook(profile: profile, appSupport: appSupport)
            let upgraded = adoptingMissingKeys(
                stored, current: earlier?.pin ?? current, workspace: workspace, profile: profile)
            if let upgraded { pinned = upgraded }
            let optedOut = repinningBackupOptOuts(&pinned, current: current)
            var unsaved: [Key] = []
            // The keys this look took at first sight are not pinned either; an opt-out that could
            // not be re-pinned is the safe value and needs no hold.
            func holdAdopted(_ why: String) {
                notes.append(notPinnedNote(why))
                if upgraded != nil { unsaved = adoptedKeys(stored: stored, upgraded: pinned) }
            }
            if persist, upgraded != nil || optedOut {
                do {
                    try save(pinned, profile: profile, appSupport: appSupport)
                } catch {
                    let why = error.englishDescription
                    holdAdopted(why)
                    if let upgraded {
                        remember(upgraded, why: why, profile: profile, appSupport: appSupport)
                    }
                }
            } else if let earlier, upgraded != nil {
                holdAdopted(earlier.why)
            }
            let changed = diff(pinned: pinned, current: current)
            let drifts = unconfirmedDrifts(pin: pinned, current: current, among: changed)
            // The values the consumers take as the safe ones for a held key are the pin's: a
            // key whose adoption was not saved keeps the value the stored pin had for it.
            var shown = pinned
            for key in unsaved { key.copy(from: stored, into: &shown) }
            return Check(workspace: workspace, pinned: shown,
                         drifts: (drifts.filter { !unsaved.contains($0.key) }
                            + unsaved.map { held($0, pinNotSavedNote, current: current) })
                            .sorted { $0.key.position < $1.key.position },
                         notes: notes,
                         review: reviewEntries(pin: pinned, current: current)
                            .filter { !unsaved.contains($0.key) })
        }
    }

    /// `check` for a workspace this Mac holds no pin for. The first pin is the first sight of
    /// this process: one an earlier look could not save is the one saved and compared here, so a
    /// change made since reads as a change. Nil when a pin is on disk now to judge against:
    /// that one, or one another process saved first.
    private static func firstLook(
        current: SharedConfigPin, workspace: URL, profile: String, appSupport: URL,
        persist: Bool, origin: FirstSightOrigin?
    ) -> Check? {
        let earlier = unsavedLook(profile: profile, appSupport: appSupport)
        let first = earlier?.pin ?? firstPin(
            current: current, workspace: workspace, profile: profile, origin: origin)
        // A first sight that is not written is not one that happened. It is held as an unreadable
        // pin is, and a Confirm tries the write again.
        func notSaved(_ why: String) -> Check {
            Check(workspace: workspace, pinned: nil,
                  drifts: Key.allCases.map { held($0, pinNotSavedNote, current: current) },
                  notes: [notPinnedNote(why)])
        }
        if persist {
            var why: String?
            do {
                try saveFirst(first, profile: profile, appSupport: appSupport)
            } catch ConfirmError.alreadyPinned {
                // A pin that was removed again since reads as none and is not looked at again,
                // so this cannot loop.
                guard case .absent = read(profile: profile, appSupport: appSupport) else {
                    return nil
                }
                why = "a pin appeared and went again"
            } catch {
                why = error.englishDescription
            }
            if let why {
                remember(first, why: why, profile: profile, appSupport: appSupport)
                return notSaved(why)
            }
            // The pin saved is the earlier look's: this one is judged against it as any pin is.
            if earlier != nil { return nil }
        } else if let earlier {
            return notSaved(earlier.why)
        }
        return Check(workspace: workspace, pinned: first,
                     drifts: unconfirmedDrifts(pin: first, current: current, among: []),
                     review: reviewEntries(pin: first, current: current))
    }

    /// A key held because this Mac has no pin to compare it with: `note` says why.
    private static func held(_ key: Key, _ note: String, current: SharedConfigPin) -> Drift {
        Drift(key: key, pinned: note, current: key.text(of: current),
              currentToken: key.token(of: current), pinnedIsNote: true)
    }

    private static func notPinnedNote(_ why: String) -> String {
        "[warn] shared config could not be pinned on this Mac: " + why
    }

    /// The keys an upgrade took from config.yaml at first sight: the ones the stored pin did not
    /// list, the product when the stored pin had none, and the mode when it lacked the limits.
    private static func adoptedKeys(stored: SharedConfigPin, upgraded: SharedConfigPin) -> [Key] {
        Key.allCases.filter {
            !stored.pinnedKeys.contains($0.rawValue)
                || ($0 == .product && stored.product.isEmpty && !upgraded.product.isEmpty)
                || ($0 == .retentionMode && !stored.hasLimitsEntry)
        }
    }

    /// Re-pins the opt-ins (`protect.backup_on_synced_storage`, `backup.pro_on_synced_storage`,
    /// `jamf_cli.keep_account_names`) to false when config.yaml no longer says true, and drops
    /// from `collect_opt_in` what the file no longer lists: moving to the safe value needs no
    /// Confirm, and a later true is then drift again.
    private static func repinningBackupOptOuts(
        _ pin: inout SharedConfigPin, current: SharedConfigPin
    ) -> Bool {
        let optIns: [(Key, WritableKeyPath<SharedConfigPin, Bool>)] = [
            (.protectBackupOnSyncedStorage, \.protectBackupOnSyncedStorage),
            (.proBackupOnSyncedStorage, \.proBackupOnSyncedStorage),
            (.keepAccountNames, \.keepAccountNames),
        ]
        var changed = false
        // A removal from collect_opt_in leaves the confirmed set at once, with no Confirm; an
        // addition stays drift. A first-sight hold ends when nothing is listed any more.
        let listed = Set(collectSkipNames(current.collectOptIn))
        let kept = collectSkipNames(pin.collectOptIn).filter(listed.contains)
        if kept != collectSkipNames(pin.collectOptIn) {
            pin.collectOptIn = kept.joined(separator: ", ")
            changed = true
        }
        if current.collectOptIn.isEmpty, pin.unconfirmed.contains(Key.collectOptIn.rawValue) {
            pin.unconfirmed.removeAll { $0 == Key.collectOptIn.rawValue }
            changed = true
        }
        for (key, field) in optIns {
            guard !current[keyPath: field],
                  pin[keyPath: field] || pin.unconfirmed.contains(key.rawValue) else { continue }
            pin[keyPath: field] = false
            pin.release(key)
            changed = true
        }
        return changed
    }

    /// `changed` plus the first-sight keys still awaiting a Confirm, in `Key.allCases` order.
    private static func unconfirmedDrifts(
        pin: SharedConfigPin, current: SharedConfigPin, among changed: [Drift]
    ) -> [Drift] {
        let waiting = pin.unconfirmed.compactMap(Key.init(rawValue:))
            .filter { key in !changed.contains { $0.key == key } }
            .map {
                Drift(key: $0, pinned: firstSightNote, current: $0.text(of: current),
                      currentToken: $0.token(of: current), pinnedIsNote: true)
            }
        return (changed + waiting).sorted { $0.key.position < $1.key.position }
    }

    /// The first-sight keys still waiting for an acknowledgement: listed, not held, and still
    /// at the value the pin took. A key that changed since shows only as drift.
    private static func reviewEntries(
        pin: SharedConfigPin, current: SharedConfigPin
    ) -> [ReviewEntry] {
        pin.firstSightReview.compactMap(Key.init(rawValue:))
            .filter {
                !pin.unconfirmed.contains($0.rawValue) && $0.token(of: pin) == $0.token(of: current)
            }
            .sorted { $0.position < $1.position }
            .map {
                ReviewEntry(
                    key: $0, current: $0.text(of: current), currentToken: $0.token(of: current))
            }
    }

    /// Whether a workspace is pinned. Unlike `SharedWorkspace.isEffectivelyShared`, which
    /// coordination uses, `shared_workspace.enabled: false` does not opt out: the file is
    /// writable by every peer, so an opt-out beside hostile values would switch pinning off.
    static func appliesTo(sharedEnabled: Bool?, onSharedStorage: Bool, pinExists: Bool) -> Bool {
        sharedEnabled == true || onSharedStorage || pinExists
    }

    private enum SharedRead {
        case local
        /// The reason config.yaml could not be read.
        case unreadable(ConfigLoader.LoadError)
        case readable(SharedConfigPin)

        var readable: SharedConfigPin? {
            if case .readable(let pin) = self { return pin }
            return nil
        }
    }

    /// `reading(workspace:)` for a workspace that is pinned; `.local` for a local one, and
    /// `.unreadable` with the reason for a pinned or shared one whose config.yaml cannot be read.
    private static func sharedCurrent(
        profile: String, workspace: URL, appSupport: URL, syncProbe: CloudStorage.SyncProbe = .live,
        treatingAsShared: Bool = false
    ) -> SharedRead {
        // Read as `BackupMaintenance` and `AccountNameReduceGate` read it: a file the full decode
        // rejects still says `enabled: true` as its text does, and one that cannot be read
        // applies the pin, so `reading` below fails and every key reads as drifted.
        let sharedEnabled = ConfigLoader.sharedWorkspaceSwitch(workspace: workspace)
            .map { $0 != .disabled }
        let applies = appliesTo(
            sharedEnabled: sharedEnabled,
            onSharedStorage: CloudStorage.isSharedStorage(workspace, syncProbe: syncProbe),
            pinExists: hasPin(profile: profile, appSupport: appSupport))
        // Nothing says shared, and a folder that cannot be listed cannot say so: held, and never
        // pinned from such a look. Only these two folders: a local workspace can lie for good
        // under a parent that may be entered and not listed.
        if !applies, storageUnread(workspace) { return .unreadable(.folderNotListed) }
        guard treatingAsShared || applies else { return .local }
        switch reading(workspace: workspace, profile: profile) {
        case .success(let pin): return .readable(pin)
        case .failure(let reason): return .unreadable(reason)
        }
    }

    enum ConfirmError: Error, LocalizedError, Equatable {
        case changedSinceShown
        /// config.yaml cannot be read now, so there is no value to confirm; Config Doctor says why.
        case configUnreadable
        /// The workspace's folder cannot be listed, so nothing can be checked, or pinned, now.
        case folderNotListed
        /// The first-sight review cannot clear this key: its value is not the one shown, it is
        /// held or has drifted, or it is not listed.
        case reviewChanged(Key)
        /// A row's Confirm cannot answer this key: its value has hidden characters or is too
        /// long to be shown whole.
        case notShownWhole(Key)
        /// This Mac already holds a pin for the workspace, so there is no first pin to save.
        case alreadyPinned
        /// This Mac holds no pin for the workspace, so there is none to stop.
        case notPinned
        /// This Mac's pin cannot be read, so what stopping would release cannot be listed.
        case pinUnreadable
        /// The app sees this folder as shared, so a pin there comes back at the next look.
        case seenAsShared
        /// A stop found this Mac's pin changed and could not put it back.
        case pinNotRestored
        /// `shared_workspace.enabled` in config.yaml no longer says what this Mac pinned (it was
        /// true): a peer can switch it off to make the folder look local, so stopping would
        /// release every value held since, with the change itself unconfirmed.
        case sharedSwitchChanged

        /// English under `Localization.english` (`englishDescription`: the CLI and the log); the
        /// app shows it in its language, as a toast does through `localizedDescription`.
        var errorDescription: String? {
            switch self {
            case .changedSinceShown:
                L("config.yaml changed since the row was shown; reload Config Doctor and check again.")
            case .configUnreadable:
                L("config.yaml cannot be read, so nothing was confirmed; Config Doctor says why.")
            case .folderNotListed:
                ConfigLoader.screenText(for: ConfigLoader.LoadError.folderNotListed)
            case .reviewChanged(let key):
                L("\(key.rawValue) changed since the review was shown; reload Config Doctor and check again.")
            case .notShownWhole(let key):
                L("\(key.rawValue) has a value that cannot be shown whole; retype it in the app.")
            case .alreadyPinned:
                L("this Mac already pins this workspace; nothing was changed.")
            case .notPinned:
                L("this Mac holds no pin for this workspace; nothing was changed.")
            case .pinUnreadable:
                L("this Mac's pin for this workspace cannot be read, so it was not stopped; Config Doctor says why.")
            case .seenAsShared:
                L("the app sees this folder as shared, so its pin stays.")
            case .pinNotRestored:
                L("this Mac's pin for this workspace could not be put back, so it was kept under another name in the app's folder; until a Confirm in Config Doctor saves a new pin, every value in the workspace stays held except which Jamf product it uses, which follows config.yaml.")
            case .sharedSwitchChanged:
                L("shared_workspace.enabled in config.yaml changed since this Mac pinned the workspace; Confirm that change or put it back first, so it is not stopped.")
            }
        }
    }


    /// The Config Doctor row's Confirm: `confirm`, after refusing a key whose value in config.yaml
    /// now cannot be shown whole (hidden characters, past the display limit), whatever text the
    /// row carried. A save typed in the app goes to `confirm` through `confirmWritten`, not here.
    static func confirmShown(
        profile: String, drifts: [Drift], appSupport: URL = AppSupport.directory()
    ) throws {
        if let workspace = ProfileService.workspaceURL(for: profile),
           let current = sharedCurrent(
            profile: profile, workspace: workspace, appSupport: appSupport).readable {
            for drift in drifts where !canBeShownWhole(drift.key.text(of: current)) {
                throw ConfirmError.notShownWhole(drift.key)
            }
        }
        try confirm(profile: profile, drifts: drifts, appSupport: appSupport)
    }

    /// Whether the workspace's folder, or the one it is in, cannot be listed, so that a look for
    /// what marks it as shared proves nothing.
    private static func storageUnread(_ workspace: URL) -> Bool {
        [workspace, ProfileService.workspacesRoot()]
            .contains { CloudStorage.isUnlisted($0.resolvingSymlinksInPath()) }
    }

    private static func unread(_ reason: ConfigLoader.LoadError) -> ConfirmError {
        if case .folderNotListed = reason { return .folderNotListed }
        return .configUnreadable
    }

    /// Re-pins the drifts a person was shown, each only while config.yaml still holds the value
    /// that was shown: a peer's second edit after the row loaded stays drifted. A pin that cannot
    /// be read is replaced only when every key still matches. A local workspace is left alone.
    static func confirm(
        profile: String, drifts: [Drift], appSupport: URL = AppSupport.directory()
    ) throws {
        guard let workspace = ProfileService.workspaceURL(for: profile) else { return }
        let shared = sharedCurrent(profile: profile, workspace: workspace, appSupport: appSupport)
        // No value to compare with what the row showed, so nothing is confirmed.
        if case .unreadable(let reason) = shared, !drifts.isEmpty { throw unread(reason) }
        guard let current = shared.readable else { return }
        var pin: SharedConfigPin
        // The pin about to be written takes every key as the file holds it now, so a Confirm for
        // a pin that is not there must find every key as the row showed it.
        var needsEveryKey = false
        let stored = read(profile: profile, appSupport: appSupport)
        switch stored {
        case .absent:
            // The first look's pin when it could not be saved: a save that confirms one key does
            // not take the others as the file holds them now.
            pin = unsavedLook(profile: profile, appSupport: appSupport)?.pin
                ?? firstPin(current: current, workspace: workspace, profile: profile)
            // One row from a pin that could not be saved or read is enough: a list that mixes it
            // with another is not the whole of what the person was shown.
            needsEveryKey = drifts.contains {
                $0.pinnedIsNote && ($0.pinned == pinNotSavedNote || $0.pinned == unreadableNote)
            }
        case .pin(let held):
            // Only a row the person was shown, at the value it showed: another missing key is
            // not pinned here at a value nobody saw, and the next look takes it at its first sight.
            let shown = Set(drifts.filter { $0.key.token(of: current) == $0.currentToken }
                .map(\.key))
            pin = adoptingMissingKeys(
                held, current: current, workspace: workspace, profile: profile, only: shown)
                ?? held
        case .unreadable:
            pin = firstPin(current: current, workspace: workspace, profile: profile)
            needsEveryKey = true
        }
        var confirmed = 0
        for drift in drifts where drift.key.token(of: current) == drift.currentToken {
            drift.key.copy(from: current, into: &pin)
            pin.release(drift.key)
            confirmed += 1
        }
        if needsEveryKey, confirmed < Key.allCases.count { throw ConfirmError.changedSinceShown }
        // Nothing still matched what the row showed: say so rather than report a confirmation.
        if confirmed == 0, !drifts.isEmpty { throw ConfirmError.changedSinceShown }
        try save(pin, after: stored, profile: profile, appSupport: appSupport)
        invalidateOverrides(for: workspace)
    }

    /// What "Treat this workspace as shared on this Mac" would hold and list, as shown before it
    /// is saved: the keys that wait for a Confirm and the ones kept in use for one
    /// acknowledgement (`firstSightReview`).
    struct TreatAsShared: Sendable, Equatable {
        let held: [Drift]
        let review: [ReviewEntry]
        /// The whole pin that would be saved, so a value the lists do not show (a collect-skip
        /// list, a file prefix, a relative folder) that changes before the save is refused too.
        /// Nil only for a preview screen built without one.
        var pin: SharedConfigPin?
    }

    /// The first pin of a workspace the app does not see as shared (File Sharing from this Mac, a
    /// sync tool that leaves no marker), for a preview: nothing is saved. Nil when this Mac holds a
    /// pin for it already. Throws `configUnreadable` when config.yaml cannot be read, since a pin
    /// would hold a value nobody saw.
    static func previewTreatAsShared(
        profile: String, appSupport: URL = AppSupport.directory()
    ) throws -> TreatAsShared? {
        try firstPinForTreatAsShared(profile: profile, appSupport: appSupport)?.shown
    }

    /// Saves the first pin for a workspace that looks local, so every run, screen and report on
    /// this Mac holds what a first sight holds from now on. It writes this Mac's pin only:
    /// config.yaml is not touched, nothing is confirmed, and the pin stays until
    /// `stopTreatingAsShared`. Refused when what would be held differs from `shown`.
    static func treatAsShared(
        profile: String, shown: TreatAsShared, appSupport: URL = AppSupport.directory()
    ) throws {
        guard let first = try firstPinForTreatAsShared(profile: profile, appSupport: appSupport)
        else { throw ConfirmError.alreadyPinned }
        guard first.shown == shown else { throw ConfirmError.changedSinceShown }
        try saveFirst(first.pin, profile: profile, appSupport: appSupport)
        if let workspace = ProfileService.workspaceURL(for: profile) {
            invalidateOverrides(for: workspace)
        }
    }

    /// What "Stop treating this workspace as shared on this Mac" would release: the values
    /// config.yaml holds that wait for a Confirm and would take effect on the next run. `pin` is
    /// the stored pin as it was shown, so one that changes before the removal is refused.
    struct StopTreatingAsShared: Sendable, Equatable {
        let released: [Drift]
        let pin: SharedConfigPin
    }

    /// What stopping would release, for a preview: nothing is changed. Nil when this Mac holds
    /// no pin. Throws `pinUnreadable` for a pin that cannot be read, `seenAsShared` for a folder
    /// the app sees as shared (its pin would come back at the next look), `configUnreadable`
    /// when config.yaml cannot be read, since what resumes could not be listed, `notShownWhole`
    /// for a value that cannot be shown whole (it would be released without being read) and
    /// `sharedSwitchChanged` while a peer's switch-off of `shared_workspace.enabled` is unconfirmed.
    static func previewStopTreatingAsShared(
        profile: String, appSupport: URL = AppSupport.directory()
    ) throws -> StopTreatingAsShared? {
        guard let workspace = ProfileService.workspaceURL(for: profile) else { return nil }
        let pin: SharedConfigPin
        switch read(profile: profile, appSupport: appSupport) {
        case .absent: return nil
        case .unreadable: throw ConfirmError.pinUnreadable
        case .pin(let stored): pin = stored
        }
        let switchState = ConfigLoader.sharedWorkspaceSwitch(workspace: workspace)
        if switchState == .unreadable { throw ConfirmError.configUnreadable }
        if storageUnread(workspace) { throw ConfirmError.folderNotListed }
        if appliesTo(
            sharedEnabled: switchState.map { $0 != .disabled },
            onSharedStorage: CloudStorage.isSharedStorage(workspace), pinExists: false) {
            throw ConfirmError.seenAsShared
        }
        let now = check(profile: profile, appSupport: appSupport, persist: false)
        if let reason = now.unreadableConfig { throw unread(reason) }
        if pin.sharedEnabled == "true", now.drifts.contains(where: { $0.key == .sharedEnabled }) {
            throw ConfirmError.sharedSwitchChanged
        }
        if let hidden = now.drifts.first(where: { !canBeShownWhole($0.current) }) {
            throw ConfirmError.notShownWhole(hidden.key)
        }
        var released = now.drifts
        // A file whose `profiles` names no product leaves the pinned one in force, so `diff`
        // lists no drift for it; stopping drops the pin, and this Mac then follows the file's own
        // product. It is listed here as what resumes.
        if !pin.product.isEmpty,
           sharedCurrent(profile: profile, workspace: workspace, appSupport: appSupport)
            .readable?.product.isEmpty == true {
            released.append(Drift(
                key: .product, pinned: Key.product.text(of: pin), current: "", currentToken: ""))
        }
        return StopTreatingAsShared(released: released, pin: pin)
    }

    /// Removes this Mac's pin for a workspace the app does not see as shared, so config.yaml is
    /// read as it is again: held values take effect, backups and pruning treat the folder as
    /// local. It changes this Mac's pin only. Refused when what it would release differs from
    /// `shown`.
    static func stopTreatingAsShared(
        profile: String, shown: StopTreatingAsShared, appSupport: URL = AppSupport.directory()
    ) throws {
        guard let current = try previewStopTreatingAsShared(
            profile: profile, appSupport: appSupport) else { throw ConfirmError.notPinned }
        guard current == shown else { throw ConfirmError.changedSinceShown }
        guard let url = storeURL(workspace: profile, appSupport: appSupport),
              let workspace = ProfileService.workspaceURL(for: profile)
        else { throw ConfirmError.notPinned }
        try removePin(at: url, ifEqualTo: shown.pin)
        productCache.withLock { _ = $0.removeValue(forKey: url.path) }
        unsavedLooks.withLock { _ = $0.removeValue(forKey: url.path) }
        invalidateOverrides(for: workspace)
        AppLogger.collect.info(
            "SharedConfigPin: pin stopped, \(shown.released.count) held values released")
    }

    /// `check`'s first-sight branch with the "is it shared" question answered yes, unsaved.
    private static func firstPinForTreatAsShared(
        profile: String, appSupport: URL
    ) throws -> (pin: SharedConfigPin, shown: TreatAsShared)? {
        guard !hasPin(profile: profile, appSupport: appSupport) else { return nil }
        let first = check(
            profile: profile, appSupport: appSupport, persist: false, treatingAsShared: true)
        if let reason = first.unreadableConfig { throw unread(reason) }
        guard let pin = first.pinned else { return nil }
        return (pin, TreatAsShared(held: first.drifts, review: first.review, pin: pin))
    }

    /// Clears the first-sight review entries a person was shown, one acknowledgement for all of
    /// them. Each entry must still be listed, not held, not changed since the pin took it, and
    /// at the token that was shown; otherwise nothing is cleared and the error names the key.
    /// No value is copied into the pin (it already holds them), and a held key is never cleared
    /// here: its own row's Confirm is the only way. A pin that is absent or unreadable is not
    /// replaced.
    static func acknowledgeFirstSightReview(
        profile: String, shown: [ReviewEntry], appSupport: URL = AppSupport.directory()
    ) throws {
        guard !shown.isEmpty else { return }
        guard let workspace = ProfileService.workspaceURL(for: profile) else {
            throw ConfirmError.changedSinceShown
        }
        let shared = sharedCurrent(profile: profile, workspace: workspace, appSupport: appSupport)
        if case .unreadable(let reason) = shared { throw unread(reason) }
        guard let current = shared.readable,
              var pin = read(profile: profile, appSupport: appSupport).pin
        else { throw ConfirmError.changedSinceShown }
        for entry in shown {
            let key = entry.key
            guard entry.isShownWhole else { throw ConfirmError.notShownWhole(key) }
            guard pin.firstSightReview.contains(key.rawValue),
                  !pin.unconfirmed.contains(key.rawValue),
                  key.token(of: pin) == key.token(of: current),
                  key.token(of: current) == entry.currentToken
            else { throw ConfirmError.reviewChanged(key) }
        }
        let answered = Set(shown.map(\.key.rawValue))
        pin.firstSightReview.removeAll { answered.contains($0) }
        try save(pin, profile: profile, appSupport: appSupport)
        invalidateOverrides(for: workspace)
    }

    /// Re-pins each key in `written` to the text a save on this Mac just wrote for it (`typed`,
    /// as typed on the screen), only while config.yaml still holds that value: a peer's copy
    /// landing between the write and this call stays drifted. Best effort; a failure is logged.
    static func confirmWritten(
        _ written: [Key: String], profile: String, appSupport: URL = AppSupport.directory()
    ) {
        let drifts = written.map { key, typed in
            Drift(key: key, pinned: "", current: "", currentToken: writtenToken(key, typed))
        }
        guard !drifts.isEmpty else { return }
        do {
            try confirm(profile: profile, drifts: drifts, appSupport: appSupport)
        } catch {
            let reason = error.englishDescription
            AppLogger.collect.warning(
                "SharedConfigPin: did not confirm the saved values: \(reason, privacy: .private)")
        }
    }

    /// `Key.token(of:)` for a value typed as `typed`, read as `current(fromYAML:)` reads it.
    static func writtenToken(_ key: Key, _ typed: String) -> String {
        let trimmed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        switch key {
        case .notifyURL:
            return "\(webhookHost(trimmed)) \(trimmed.isEmpty ? "" : sha256Hex(trimmed))"
        case .notifyDetail:
            return trimmed.isEmpty ? "full" : trimmed.lowercased()
        case .notifyHeartbeat: return trimmed
        case .filePrefix: return ExportNaming.validFilePrefix(trimmed) ?? ""
        default: return WorkspacePaths.expandTilde(trimmed)
        }
    }

    #if DEBUG
    /// Re-pins `keys` to what config.yaml holds now. Tests only: a product caller would confirm
    /// a peer's copy that landed after its write, so saves use `confirmWritten`.
    static func confirm(
        profile: String, keys: Set<Key>, appSupport: URL = AppSupport.directory()
    ) throws {
        guard let workspace = ProfileService.workspaceURL(for: profile),
              let current = sharedCurrent(
                profile: profile, workspace: workspace, appSupport: appSupport).readable
        else { return }
        var pin: SharedConfigPin
        let stored = read(profile: profile, appSupport: appSupport)
        switch stored {
        case .absent:
            pin = unsavedLook(profile: profile, appSupport: appSupport)?.pin
                ?? firstPin(current: current, workspace: workspace, profile: profile)
        case .pin(let held):
            pin = adoptingMissingKeys(
                held, current: current, workspace: workspace, profile: profile, only: keys)
                ?? held
        case .unreadable: return
        }
        for key in keys {
            key.copy(from: current, into: &pin)
            pin.release(key)
        }
        try save(pin, after: stored, profile: profile, appSupport: appSupport)
        invalidateOverrides(for: workspace)
    }
    #endif

    // MARK: - Which saves confirm

    /// The folder keys a Config screen save changed against what the screen loaded. A save that
    /// leaves a folder as it was does not confirm it, whatever a peer wrote there.
    static func changedFolderKeys(
        before: (outputDir: String, archiveDir: String)?,
        after: (outputDir: String, archiveDir: String)
    ) -> Set<Key> {
        guard let before else { return [] }
        func differs(_ lhs: String, _ rhs: String) -> Bool {
            lhs.trimmingCharacters(in: .whitespacesAndNewlines)
                != rhs.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        var keys: Set<Key> = []
        if differs(before.outputDir, after.outputDir) { keys.insert(.outputDir) }
        if differs(before.archiveDir, after.archiveDir) { keys.insert(.archiveDir) }
        return keys
    }

    /// `branding.logo_path` when a save changed it against what the screen loaded.
    static func changedBrandingKeys(before: String?, after: String) -> Set<Key> {
        guard let before else { return [] }
        let differs = before.trimmingCharacters(in: .whitespacesAndNewlines)
            != after.trimmingCharacters(in: .whitespacesAndNewlines)
        return differs ? [.brandingLogoPath] : []
    }

    /// `output.file_prefix` when a save changed it against what the screen loaded.
    static func changedFilePrefixKeys(before: String?, after: String) -> Set<Key> {
        guard let before else { return [] }
        let differs = before.trimmingCharacters(in: .whitespaces)
            != after.trimmingCharacters(in: .whitespaces)
        return differs ? [.filePrefix] : []
    }

    /// The notification keys a save changed against what config.yaml held.
    static func changedNotifyKeys(
        previousURL: String, newURL: String, previousDetail: String?, newDetail: String,
        previousHeartbeat: Bool = false, newHeartbeat: Bool? = nil
    ) -> Set<Key> {
        var keys: Set<Key> = []
        if previousURL.trimmingCharacters(in: .whitespaces)
            != newURL.trimmingCharacters(in: .whitespaces) { keys.insert(.notifyURL) }
        func level(_ value: String?) -> String {
            let text = (value ?? "").trimmingCharacters(in: .whitespaces).lowercased()
            return text.isEmpty ? "full" : text
        }
        if level(previousDetail) != level(newDetail) { keys.insert(.notifyDetail) }
        if let newHeartbeat, newHeartbeat != previousHeartbeat { keys.insert(.notifyHeartbeat) }
        return keys
    }

    /// The profile whose workspace config.yaml `url` is, nil for any other file.
    static func profile(forConfigAt url: URL) -> String? {
        guard url.lastPathComponent == "config.yaml" else { return nil }
        let folder = url.deletingLastPathComponent().standardizedFileURL
        guard folder.deletingLastPathComponent().path
                == ProfileService.workspacesRoot().standardizedFileURL.path else { return nil }
        return ProfileName.name(fromPathComponent: folder.lastPathComponent)
    }

    /// After this Mac wrote `written` to `url` (onboarding or `scaffold --out`): confirm exactly
    /// the keys that text sets, each only while the file still holds the value written, so a peer
    /// that replaces the file in between is never confirmed. Keys it left out stay as they are,
    /// so joining a peer's folder never accepts the peer's retention, webhook or Protect profile.
    /// Best effort; a failure is logged.
    static func confirmWrittenConfig(
        _ written: String, at url: URL, profile: String? = nil,
        appSupport: URL = AppSupport.directory()
    ) {
        guard let profile = profile ?? Self.profile(forConfigAt: url),
              let values = current(fromYAML: written, profile: profile) else { return }
        // Every key, the ones the file leaves unset too: a pin left by an earlier workspace of
        // this name would otherwise read a key the old file had as changed (beta 2690). Each is
        // confirmed only while config.yaml still holds what was written.
        // Except a product the text leaves out: confirming that would empty a pinned product.
        let drifts = Key.allCases.filter { $0 != .product || !values.product.isEmpty }.map {
            Drift(key: $0, pinned: "", current: "", currentToken: $0.token(of: values))
        }
        guard !drifts.isEmpty else { return }
        do {
            try confirm(profile: profile, drifts: drifts, appSupport: appSupport)
        } catch {
            let reason = error.englishDescription
            AppLogger.collect.warning(
                "SharedConfigPin: could not confirm the written config: \(reason, privacy: .private)")
        }
    }

    /// Re-pins `key` to `written`, the value a save on this Mac just wrote, only while
    /// config.yaml still holds it (a peer's edit landing in between is not confirmed), and
    /// even when it equals the value before (it clears a peer's identical pending drift).
    /// For keys whose token is their text; never the webhook.
    static func confirmWritten(
        _ written: String, key: Key, profile: String, appSupport: URL = AppSupport.directory()
    ) {
        guard key != .notifyURL else { return }
        let drift = Drift(key: key, pinned: "", current: written)
        do {
            try confirm(profile: profile, drifts: [drift], appSupport: appSupport)
        } catch {
            let reason = error.englishDescription
            AppLogger.collect.warning(
                "SharedConfigPin: did not confirm \(key.rawValue): \(reason, privacy: .private)")
        }
    }

    // MARK: - Effective values

    /// `retention` with the drifted keys put back to a safe value: a changed mode, or changed
    /// limits of `delete`, archives by the limits this Mac accepted and never deletes, a changed
    /// `enabled` keeps the pinned setting, and a changed
    /// `archive_dir` reads as the default `_archive` in the workspace. Each is judged on the
    /// value `config` holds as well as on the file `check` read, since the file can be back at
    /// the pinned value by the time the sweep runs.
    static func effectiveRetention(_ config: RetentionConfig?, check: Check) -> RetentionConfig? {
        guard var safe = config else { return config }
        let isModeHeld = check.isDrifted(.retentionMode)
        if isModeHeld { safe.mode = RetentionConfig.Mode.archive.rawValue }
        if check.isDrifted(.retentionEnabled) {
            safe.enabled = check.pinned?.retentionEnabled ?? false
        }
        if check.isDrifted(.retentionArchiveDir) { safe.archiveDir = nil }
        guard let pin = check.pinned else { return safe }
        if isModeHeld || !pin.accepts(safe) { pin.archiveInstead(&safe) }
        if safe.isEnabled != pin.retentionEnabled { safe.enabled = pin.retentionEnabled }
        let held = (safe.archiveDir ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if WorkspacePaths.expandTilde(held) != pin.retentionArchiveDir { safe.archiveDir = nil }
        return safe
    }

    /// `notify` as this Mac may use it: nil when the webhook differs from the pinned one (no
    /// send), `minimal` detail when the detail level changed, and the pinned heartbeat setting
    /// when that changed. Each is judged on the value `notify` holds as well as on the file as
    /// it is now, since a run holds its config for minutes and the file can be back at the
    /// pinned value by the time the card is sent.
    static func effectiveNotify(
        _ notify: NotifyConfig?, profile: String, appSupport: URL = AppSupport.directory()
    ) -> NotifyConfig? {
        guard var safe = notify else { return nil }
        let result = check(profile: profile, appSupport: appSupport)
        if result.isDrifted(.notifyURL) { return shortCards(safe, while: result) }
        if result.isDrifted(.notifyDetail) { safe.detail = NotifyConfig.Detail.minimal.rawValue }
        if result.isDrifted(.notifyHeartbeat) {
            safe.heartbeat = result.pinned?.notifyHeartbeat ?? false
        }
        guard let pin = result.pinned else { return safe }
        let url = safe.resolvedURL
        guard pin.notifyURLHash == (url.isEmpty ? "" : sha256Hex(url)) else { return nil }
        let detail = (safe.detail ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        if (detail.isEmpty ? "full" : detail) != pin.notifyDetail {
            safe.detail = NotifyConfig.Detail.minimal.rawValue
        }
        if (safe.heartbeat ?? false) != pin.notifyHeartbeat { safe.heartbeat = pin.notifyHeartbeat }
        return safe
    }

    /// `notify` with its least detail for a workspace with no pin that nothing marks as shared,
    /// while its folder, or the one it is in, cannot be listed (`sharedCurrent`): its runs go on,
    /// and one that fails with no card reaches nobody. Every other setting of it stays held, and
    /// a webhook held for any other reason gets nil.
    private static func shortCards(_ notify: NotifyConfig, while check: Check) -> NotifyConfig? {
        guard case .folderNotListed? = check.unreadableConfig else { return nil }
        var short = notify
        short.detail = NotifyConfig.Detail.minimal.rawValue
        return short
    }

    /// Whether this run may send to the authority it loaded, `typed` (`output.timestamp_authority`
    /// as the run's config holds it): always on a workspace that is not pinned; on a pinned one
    /// only when `typed` is the confirmed pinned value (same SHA-256), so neither a peer's edit
    /// nor one made after the run loaded its config is used.
    static func timestampAuthorityAllowed(
        _ typed: String, profile: String, appSupport: URL = AppSupport.directory()
    ) -> Bool {
        let result = check(profile: profile, appSupport: appSupport)
        guard let pin = result.pinned else { return result.isLocal }
        let value = typed.trimmingCharacters(in: .whitespaces)
        return !result.isDrifted(.timestampAuthority)
            && pin.timestampAuthorityHash == (value.isEmpty ? "" : sha256Hex(value))
    }

    /// Whether `typed`, a path a run read from its own copy of config.yaml, is the one this
    /// Mac's pin holds for `key`. `safePathValue` judges the file as it is now; a run that holds
    /// its config for a while also checks the value it holds, so a file put back at the pinned
    /// value does not let an earlier read through. True for a workspace with no pin to hold it
    /// to (the first-sight judgement is `safePathValue`'s); false while the pin or config.yaml
    /// cannot be read, as every other check here fails closed.
    static func pathInHandMatchesPin(
        _ key: Key, typed: String, profile: String, appSupport: URL = AppSupport.directory()
    ) -> Bool {
        let result = check(profile: profile, appSupport: appSupport, persist: false)
        guard let pin = result.pinned else { return result.isLocal }
        return key.text(of: pin)
            == WorkspacePaths.expandTilde(typed.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Whether `name`, the Protect login the caller is about to send `-p`, may be used: always on
    /// a workspace that is not pinned; on a pinned one only when the key is not drifted and
    /// `name` is the pinned value, so a name the run loaded before a peer's edit was reverted
    /// is still held. `persist: false` is for a workspace the caller only looks at (another
    /// folder under the workspaces root): the answer is the same, but no first pin is written,
    /// so whoever opens or runs that workspace first is the one whose first sight it is.
    static func protectAllowed(
        profile: String, name: String, appSupport: URL = AppSupport.directory(),
        persist: Bool = true
    ) -> Bool {
        pinAllows(
            .protectProfile, name: name, profile: profile, appSupport: appSupport,
            persist: persist
        ) { $0.protectProfile }
    }

    /// The same for the Platform login (`profiles.platform`): the Platform-only kinds are not
    /// collected for a name that is not the confirmed one (`PlatformRoute.unavailable`).
    static func platformAllowed(
        profile: String, name: String, appSupport: URL = AppSupport.directory(),
        persist: Bool = true
    ) -> Bool {
        pinAllows(
            .platformProfile, name: name, profile: profile, appSupport: appSupport,
            persist: persist
        ) { $0.platformProfile }
    }

    /// The same for the Security Cloud login (`profiles.security_cloud`).
    static func securityCloudAllowed(
        profile: String, name: String, appSupport: URL = AppSupport.directory(),
        persist: Bool = true
    ) -> Bool {
        pinAllows(
            .securityCloudProfile, name: name, profile: profile, appSupport: appSupport,
            persist: persist
        ) { $0.securityCloudProfile }
    }

    private static func pinAllows(
        _ key: Key, name: String, profile: String, appSupport: URL, persist: Bool,
        pinnedValue: (SharedConfigPin) -> String
    ) -> Bool {
        let result = check(profile: profile, appSupport: appSupport, persist: persist)
        guard let pin = result.pinned else { return result.isLocal && !result.isDrifted(key) }
        // Trimmed as `current` trims the file value, so the two compare like for like.
        return !result.isDrifted(key)
            && pinnedValue(pin) == name.trimmingCharacters(in: .whitespaces)
    }

    /// `protect.backup_on_synced_storage` as this Mac may use it: on only while config.yaml
    /// says true and that matches a confirmed pin. A change to false applies at once and is
    /// pinned (`check`); a change to true, or a true first seen, waits for a Confirm here.
    /// Asks the pin for a confirmed true, never only "no drift": a peer could flip the file
    /// back between the caller's read and `check`'s.
    static func protectBackupOnSyncedStorage(
        _ configured: Bool, profile: String, appSupport: URL = AppSupport.directory()
    ) -> Bool {
        configured && confirmedTrue(.protectBackupOnSyncedStorage, profile: profile,
                                    appSupport: appSupport) { $0.protectBackupOnSyncedStorage }
    }

    /// `backup.pro_on_synced_storage` as this Mac may use it, by the same rule. An absent key is
    /// `notChosen`, which is not a no; a true that waits for a Confirm is its own state.
    static func proBackupSetting(
        _ configured: Bool?, profile: String, appSupport: URL = AppSupport.directory(),
        persist: Bool = true
    ) -> ProBackup.Setting {
        guard let configured else { return .notChosen }
        guard configured else { return .declined }
        return confirmedTrue(
            .proBackupOnSyncedStorage, profile: profile, appSupport: appSupport,
            persist: persist) { $0.proBackupOnSyncedStorage } ? .allowed : .awaitingConfirmation
    }

    /// `jamf_cli.keep_account_names` as this Mac may use it, by the same rule: names are kept only
    /// while config.yaml says true and a confirmed pin agrees; otherwise they are removed.
    static func keepAccountNames(
        _ configured: Bool, profile: String, appSupport: URL = AppSupport.directory()
    ) -> Bool {
        configured && confirmedTrue(.keepAccountNames, profile: profile,
                                    appSupport: appSupport) { $0.keepAccountNames }
    }

    /// `jamf_cli.collect_skip` as this Mac may use it, the one way any code reads it: on a
    /// pinned workspace the pinned list (also while config.yaml cannot be read), so a peer's
    /// edit turns nothing off or on here until Confirm; on a local one `configured`. A first
    /// look that could not save its pin keeps the list it saw. Only a pin file that cannot be
    /// read turns nothing off. `pinnedText` is nil when not pinned.
    static func collectSkipList(
        configured: [String]?, profile: String, appSupport: URL = AppSupport.directory()
    ) -> (effective: [String], drifted: Bool, pinnedText: String?) {
        let result = check(profile: profile, appSupport: appSupport)
        if result.isLocal { return (configured ?? [], false, nil) }
        let stored = read(profile: profile, appSupport: appSupport).pin
        // No pinned list because a look could not save one: the list that look saw stands, also
        // while config.yaml cannot be read (skipping only narrows what is collected).
        if stored?.pinnedKeys.contains(Key.collectSkip.rawValue) != true,
           let look = unsavedLook(profile: profile, appSupport: appSupport) {
            return (collectSkipNames(look.pin.collectSkip), true, "")
        }
        guard let pin = result.pinned ?? stored else { return ([], true, "") }
        return (collectSkipNames(pin.collectSkip), result.isDrifted(.collectSkip),
                pin.collectSkip)
    }

    /// `jamf_cli.collect_opt_in` as the list this Mac may collect by: the sources the file lists
    /// AND this Mac confirmed. On a local workspace the file's list. `drifted` is a listed
    /// source awaiting a Confirm (another Mac added it); `pinnedText` is nil when not pinned.
    static func collectOptInList(
        configured: [String]?, profile: String, appSupport: URL = AppSupport.directory()
    ) -> (effective: [String], drifted: Bool, pinnedText: String?) {
        let listed = collectSkipNames(collectOptInText(configured ?? []))
        let result = check(profile: profile, appSupport: appSupport)
        if result.isLocal { return (listed, false, nil) }
        guard let pin = result.pinned ?? read(profile: profile, appSupport: appSupport).pin else {
            return ([], true, "")
        }
        let confirmed = Set(collectSkipNames(pin.collectOptIn))
        return (listed.filter(confirmed.contains), result.isDrifted(.collectOptIn),
                pin.collectOptIn)
    }

    /// The opt-in sources this Mac collects, narrowed to the ones that exist.
    static func collectOptIn(
        configured: [String]?, profile: String, appSupport: URL = AppSupport.directory()
    ) -> Set<String> {
        ReportEngine.listedOptInKinds(
            collectOptInList(configured: configured, profile: profile, appSupport: appSupport)
                .effective)
    }

    /// The kinds `collect_skip` turns off on this Mac (`collectSkipList`, then the dependents).
    static func collectSkip(
        configured: [String]?, profile: String, protectOnly: Bool = false,
        fleet: FleetState = .unknown, appSupport: URL = AppSupport.directory()
    ) -> Set<String> {
        ReportEngine.collectSkipKinds(
            collectSkipList(configured: configured, profile: profile, appSupport: appSupport)
                .effective, protectOnly: protectOnly, fleet: fleet)
    }

    /// The `pinAllows` shape for a boolean: the pin holds a confirmed true and the key has not
    /// drifted; with no pin, only a local workspace.
    private static func confirmedTrue(
        _ key: Key, profile: String, appSupport: URL, persist: Bool = true,
        pinned: (SharedConfigPin) -> Bool
    ) -> Bool {
        let result = check(profile: profile, appSupport: appSupport, persist: persist)
        guard let pin = result.pinned else { return result.isLocal }
        return !result.isDrifted(key) && pinned(pin)
    }

    /// Whether this Mac holds a pin for `profile`, which only a shared workspace ever gets: the
    /// workspace was shared once, whatever config.yaml says now. A first look of this process
    /// that could not save its pin counts, so what it holds cannot be switched off in the file.
    static func hasPin(profile: String, appSupport: URL = AppSupport.directory()) -> Bool {
        if unsavedLook(profile: profile, appSupport: appSupport) != nil { return true }
        return storeURL(workspace: profile, appSupport: appSupport)
            .map { ConfigLoader.isPresent($0) } ?? false
    }

    // MARK: - Folder overrides

    /// Which path keys read as their safe value: the folders and the opt-in that differ from
    /// this Mac's pin, or wait for a Confirm.
    struct PathOverrides: Sendable, Equatable {
        var outputDir = false
        var archiveDir = false
        var dataDir = false
        var historicalDir = false
        var absolutePaths = false
        var historyFile = false
        var logoPath = false
        /// Held because this Mac's record cannot be read, not because a key changed.
        var recordUnreadable = false
        /// Held because the workspace's folder, or the one it is in, cannot be listed.
        var foldersUnlisted = false
        var isEmpty: Bool { self == PathOverrides() }

        func union(_ other: PathOverrides) -> PathOverrides {
            var merged = self
            merged.outputDir = outputDir || other.outputDir
            merged.archiveDir = archiveDir || other.archiveDir
            merged.dataDir = dataDir || other.dataDir
            merged.historicalDir = historicalDir || other.historicalDir
            merged.absolutePaths = absolutePaths || other.absolutePaths
            merged.historyFile = historyFile || other.historyFile
            merged.logoPath = logoPath || other.logoPath
            merged.recordUnreadable = recordUnreadable || other.recordUnreadable
            merged.foldersUnlisted = foldersUnlisted || other.foldersUnlisted
            return merged
        }

        init() {}

        /// The keys these overrides are about.
        static let keys: Set<Key> = [
            .outputDir, .archiveDir, .dataDir, .historicalDir, .allowAbsolutePaths,
            .htmlHistoryFile, .brandingLogoPath
        ]

        /// Every key held: the profiles of a workspace are found by listing.
        static let unlisted: PathOverrides = {
            var held = PathOverrides()
            held.outputDir = true
            held.archiveDir = true
            held.dataDir = true
            held.historicalDir = true
            held.absolutePaths = true
            held.historyFile = true
            held.logoPath = true
            held.foldersUnlisted = true
            return held
        }()

        init(_ check: Check) {
            outputDir = check.isDrifted(.outputDir)
            archiveDir = check.isDrifted(.archiveDir)
            dataDir = check.isDrifted(.dataDir)
            historicalDir = check.isDrifted(.historicalDir)
            absolutePaths = check.isDrifted(.allowAbsolutePaths)
            historyFile = check.isDrifted(.htmlHistoryFile)
            logoPath = check.isDrifted(.brandingLogoPath)
            recordUnreadable = check.pinUnreadable
            if case .folderNotListed? = check.unreadableConfig { foldersUnlisted = true }
        }
    }

    /// config.yaml's content digest: a peer's in-place edit that keeps the length and restores
    /// the modification time (possible on SMB) still changes it.
    private static func contentDigest(of url: URL) -> String? {
        guard let data = try? ConfigLoader.readData(at: url) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// The pin's change marker (a per-Mac file no peer writes): an atomic replace changes the
    /// inode, a plain write the time.
    private struct FileStamp: Equatable, Sendable {
        let modified: Date
        let size: Int
        let inode: Int

        init?(of url: URL) {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let modified = attributes[.modificationDate] as? Date else { return nil }
            self.modified = modified
            size = (attributes[.size] as? Int) ?? 0
            inode = (attributes[.systemFileNumber] as? Int) ?? 0
        }
    }

    private struct CachedOverrides: Sendable {
        let profiles: [String]
        let config: String?
        let pins: [FileStamp?]
        /// Whether each profile had an unsaved look when the answer was judged.
        let unsaved: [Bool]
        let overrides: PathOverrides
    }

    /// By workspace. A lookup hashes config.yaml and stats the pin while neither changed;
    /// `WorkspacePaths` asks on every read, from about forty places.
    private static let overridesCache = OSAllocatedUnfairLock(
        initialState: [String: CachedOverrides]())

    /// Run at the start of a collect or generate: checks the pin and logs one `[warn]` per
    /// drifted key (once per scheduled run for the same value). The safe folders themselves
    /// apply on every read in every context (`pathOverrides`), not only after this call.
    @discardableResult
    static func checkpoint(
        profile: String,
        appSupport: URL = AppSupport.directory(),
        onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) -> Check {
        let result = check(profile: profile, appSupport: appSupport)
        guard let workspace = result.workspace else { return result }
        invalidateOverrides(for: workspace)
        for note in result.notes {
            AppLogger.collect.warning("\(note, privacy: .private)")
            onLine?(.init(timestamp: Date(), level: .warn, text: note))
        }
        let id = overrideID(workspace)
        // Said beside what the pin itself says below: that is found by name, the folders are not.
        if result.unreadableConfig == nil, folderUnlisted(result) {
            sayOnce(unreadableConfigLine(profile: profile, reason: .folderNotListed), id, onLine)
        }
        // One line with the reason, not a "confirm on this Mac" line per key: there is nothing
        // to confirm until the file reads.
        if let reason = result.unreadableConfig {
            sayOnce(unreadableConfigLine(profile: profile, reason: reason), id, onLine)
            return result
        }
        // Every key is held for the same reason, so it is said once, not once per key, and not as
        // a change: none happened.
        if result.pinUnreadable {
            sayOnce(pinUnreadableLine(profile: profile), id, onLine)
            AttentionLog.raise(.sharedConfigPinUnreadable, fixed: pinUnreadableItem)
            return result
        }
        // A record that is gone cannot be unreadable either.
        AttentionLog.clear(.sharedConfigPinUnreadable)
        // A pin that could not be saved is said once, in its note above, not once per key.
        let fresh = result.drifts.filter { !($0.pinnedIsNote && $0.pinned == pinNotSavedNote) }
            .filter { drift in
            announcements?.seen.withLock {
                $0.insert("\(id)|\(drift.key.rawValue)|\(drift.currentToken)").inserted
            } ?? true
        }
        // A hold that exists because the first sight was unattended is said once, in one line
        // for the workspace, instead of once per key.
        let unattended = result.pinned.map {
            Set($0.heldAtUnattendedFirstSight).intersection($0.unconfirmed)
        } ?? []
        var lines = fresh.filter { !unattended.contains($0.key.rawValue) }.map {
            "[warn] shared config changed \($0.key.rawValue): confirm on this Mac (Config Doctor)"
        }
        let held = fresh.filter { unattended.contains($0.key.rawValue) }.map(\.key)
        if !held.isEmpty { lines.append(unattendedHoldLine(profile: profile, held: held)) }
        for text in lines {
            AppLogger.collect.warning("\(text, privacy: .private)")
            onLine?(.init(timestamp: Date(), level: .warn, text: text))
        }
        return result
    }

    /// One `[warn]` line for the workspace `id`, once in a run.
    private static func sayOnce(
        _ line: String, _ id: String, _ onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) {
        guard announcements?.seen.withLock({ $0.insert("\(id)|\(line)").inserted }) ?? true
        else { return }
        AppLogger.collect.warning("\(line, privacy: .private)")
        onLine?(.init(timestamp: Date(), level: .warn, text: line))
    }

    /// `checkpoint` for a caller with no run of its own: its Needs attention item goes into the
    /// app's record, which is written only when the item comes or goes, since the caller may ask
    /// every hour and holds no lock.
    static func checkpointOutsideARun(
        profile: String, onLine: (@Sendable (CLIBridge.LogLine) -> Void)?
    ) {
        let attention = AttentionLog(profile: profile, usesAppRecord: true)
        _ = AttentionLog.$current.withValue(attention) {
            checkpoint(profile: profile, onLine: onLine)
        }
        guard let change = attention.changes[.sharedConfigPinUnreadable] else { return }
        let listed = AttentionLog.openItems(profile: profile)
            .contains { $0.code == .sharedConfigPinUnreadable }
        if listed == (change == .cleared) { attention.commit() }
    }

    /// The run's one line for a config.yaml that cannot be read, which holds every shared setting
    /// at its safe value (`check` fails closed). The workspace is named as the other lines name
    /// it, and the reason has no path.
    private static func unreadableConfigLine(
        profile: String, reason: ConfigLoader.LoadError
    ) -> String {
        let effect = if case .folderNotListed = reason {
            "Shared settings this Mac cannot check use their safe values until it can"
        } else {
            "Shared settings use their safe values on this Mac until it reads"
        }
        return "[warn] \(ConfigSchema.displayText(profile)): "
            + "\(ConfigLoader.unreadableText(for: reason)). \(effect)"
    }

    /// Whether the workspace's folder, or the one it is in, is why settings of `check` are held.
    /// `check` finds a record by the workspace's name and lists nothing, so for a workspace with
    /// one this asks.
    static func folderUnlisted(_ check: Check) -> Bool {
        if case .folderNotListed? = check.unreadableConfig { return true }
        guard check.unreadableConfig == nil, !check.isLocal, let workspace = check.workspace
        else { return false }
        return profiles(forWorkspace: workspace) == nil
    }

    /// The run's one line for a pin this Mac cannot read. The product is the one setting with no
    /// safe value to fall back to, so it follows the shared file (decision log 2026-12-20).
    private static func pinUnreadableLine(profile: String) -> String {
        "[warn] \(ConfigSchema.displayText(profile)): this Mac cannot read its record of the "
            + "shared settings it accepted. Every shared setting uses its safe value, but the "
            + "product follows the shared config.yaml until it reads. Confirm in Config Doctor "
            + "on this Mac to replace the record"
    }

    /// The Needs attention text for the same state, in the catalog (`LShown` on display).
    static var pinUnreadableItem: String {
        LK("""
            This Mac cannot read its record of the shared settings it accepted, so the product \
            follows the shared file. Confirm in Config Doctor.
            """)
    }

    /// The run's one line for the keys an unattended first sight holds.
    private static func unattendedHoldLine(profile: String, held: [Key]) -> String {
        let names = held.map { $0 == .notifyURL ? "the webhook" : "the Protect login" }
        let subject = names.joined(separator: " and ")
        let verb = names.count == 1 ? "is" : "are"
        return "[warn] \(ConfigSchema.displayText(profile)) was first seen by an unattended run, "
            + "so \(subject) \(verb) held until reviewed in Config Doctor on this Mac"
    }

    /// The overrides in force for `workspace`, for every caller (a scheduled run, the CLI, a
    /// button in the app). Empty for a local workspace, a folder that is not a profile's
    /// workspace and a clean pin. A workspace with no pin yet is judged as its first sight
    /// would be, without writing the pin.
    static func pathOverrides(workspace: URL) -> PathOverrides {
        let id = overrideID(workspace)
        let support = AppSupport.resolved(home: FileManager.default.homeDirectoryForCurrentUser)
        let digest = contentDigest(of: workspace.appendingPathComponent("config.yaml"))
        let pinStamps = { (names: [String]) in
            names.compactMap {
                storeURL(workspace: $0, appSupport: support).map(FileStamp.init(of:))
            }
        }
        let unsaved = { (names: [String]) in
            names.map { unsavedLook(profile: $0, appSupport: support) != nil }
        }
        if let cached = overridesCache.withLock({ $0[id] }), cached.config == digest,
           cached.pins == pinStamps(cached.profiles),
           cached.unsaved == unsaved(cached.profiles) {
            return cached.overrides
        }
        guard let candidates = profiles(forWorkspace: workspace) else { return .unlisted }
        // A candidate with a pin is this Mac's profile for the folder; first-sight judgement
        // applies only when none has one (another folder name resolving here is not a profile).
        let pinned = candidates.filter { hasPin(profile: $0, appSupport: support) }
        let profiles = pinned.isEmpty ? candidates : pinned
        guard !profiles.isEmpty else { return PathOverrides() }
        let stamps = pinStamps(profiles)
        let looks = unsaved(profiles)
        let overrides = profiles.reduce(PathOverrides()) { merged, profile in
            let check = check(profile: profile, appSupport: support, persist: false)
            return merged.union(PathOverrides(check))
        }
        // A look that failed is asked again: its answer has nothing that shows when it is over.
        guard !overrides.recordUnreadable, !overrides.foldersUnlisted else { return overrides }
        overridesCache.withLock {
            $0[id] = CachedOverrides(
                profiles: profiles, config: digest, pins: stamps, unsaved: looks,
                overrides: overrides)
        }
        return overrides
    }

    /// The profiles whose workspace folder is `workspace`, found by resolving each folder under
    /// the workspaces root, so a profile folder that is a symlink to a folder of another name
    /// still finds its pin. Several that resolve to one folder all apply; the stricter wins. Nil
    /// when the root is there and cannot be listed: that is not "none", and the workspace's own
    /// name would miss a pin under another.
    private static func profiles(forWorkspace workspace: URL) -> [String]? {
        let id = overrideID(workspace)
        let matches = { (name: String) -> Bool in
            ProfileService.workspaceURL(for: name).map { overrideID($0) == id } ?? false
        }
        let root = ProfileService.workspacesRoot()
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: root.path) else {
            return ConfigLoader.isPresent(root) ? nil : []
        }
        return entries.compactMap(ProfileName.name(fromPathComponent:)).filter(matches).sorted()
    }

    private static func invalidateOverrides(for workspace: URL) {
        overridesCache.withLock { _ = $0.removeValue(forKey: overrideID(workspace)) }
    }

    /// The drifts one run has already reported, so its collect and generate say each once.
    final class RunAnnouncements: Sendable {
        fileprivate let seen = OSAllocatedUnfairLock(initialState: Set<String>())
    }

    @TaskLocal private static var announcements: RunAnnouncements?

    /// Runs one scheduled run: a checkpoint inside it reports each drifted key once. Outside
    /// such a run (a button press in the app, one CLI command) every checkpoint reports.
    static func announcingOnce<T>(
        isolation: isolated (any Actor)? = #isolation,
        _ body: () async throws -> T
    ) async rethrows -> T {
        // Nested inside another run (a generate inside collect-then-generate): keep its record.
        try await $announcements.withValue(
            announcements ?? RunAnnouncements(), operation: body, isolation: isolation)
    }

    /// One sentence for an export a person started that landed in the workspace's default
    /// folder because the shared config.yaml changed a folder key this Mac has not confirmed;
    /// nil when `folder` is the one config.yaml names.
    static func outputFolderNote(profile: String, folder: URL) -> String? {
        guard let workspace = ProfileService.workspaceURL(for: profile) else { return nil }
        // The cached answer first: an export that landed where config.yaml says reads nothing more.
        let overrides = pathOverrides(workspace: workspace)
        let key: String
        if overrides.outputDir {
            key = Key.outputDir.rawValue
        } else if overrides.absolutePaths,
                  folder.lastPathComponent == WorkspacePaths.generatedReportsDirName {
            key = Key.allowAbsolutePaths.rawValue
        } else {
            return nil
        }
        let folderName = WorkspacePaths.generatedReportsDirName
        if overrides.foldersUnlisted {
            let reason = ConfigLoader.screenReason(for: ConfigLoader.LoadError.folderNotListed)
            return L("Saved in the workspace's \(folderName) folder. \(reason)")
        }
        // A config.yaml that cannot be read holds every key, so it lands here too: say that, not
        // that a key changed. A toast, so in the app's language.
        let check = check(profile: profile, persist: false)
        if let reason = check.unreadableConfig {
            return L("Saved in the workspace's \(folderName) folder. \(ConfigLoader.screenReason(for: reason))")
        }
        if check.pinUnreadable {
            return L("Saved in the workspace's \(folderName) folder: this Mac cannot read its record of the shared settings it accepted. Confirm in Config Doctor.")
        }
        return L("Saved in the workspace's \(folderName) folder: \(key) in the shared config.yaml is not confirmed on this Mac (Config Doctor).")
    }

    /// The safe value `WorkspacePaths` reads in place of config.yaml's, or nil for the file's.
    static func safePathValue(workspace: URL, section: String, key: String) -> Any? {
        let overrides = pathOverrides(workspace: workspace)
        switch (section, key) {
        case ("output", "output_dir") where overrides.outputDir: return ""
        case ("output", "archive_dir") where overrides.archiveDir: return ""
        case ("jamf_cli", "data_dir") where overrides.dataDir: return ""
        case ("charts", "historical_csv_dir") where overrides.historicalDir: return ""
        case ("output", "allow_absolute_paths") where overrides.absolutePaths: return false
        case ("html", "history_file") where overrides.historyFile: return ""
        case ("branding", "logo_path") where overrides.logoPath: return ""
        default: return nil
        }
    }

    private static func overrideID(_ workspace: URL) -> String {
        workspace.resolvingSymlinksInPath().standardizedFileURL.path
    }
}

extension SharedConfigPin {
    /// Every field is optional on disk, so a pin written before a key was added still reads.
    /// A key it lacks compares as empty, which is a drift when config.yaml sets it.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        allowAbsolutePaths = try c.decodeIfPresent(Bool.self, forKey: .allowAbsolutePaths) ?? false
        outputDir = try c.decodeIfPresent(String.self, forKey: .outputDir) ?? ""
        archiveDir = try c.decodeIfPresent(String.self, forKey: .archiveDir) ?? ""
        dataDir = try c.decodeIfPresent(String.self, forKey: .dataDir) ?? ""
        retentionEnabled = try c.decodeIfPresent(Bool.self, forKey: .retentionEnabled) ?? false
        retentionMode = try c.decodeIfPresent(String.self, forKey: .retentionMode) ?? "archive"
        retentionArchiveDir = try c.decodeIfPresent(String.self, forKey: .retentionArchiveDir) ?? ""
        sharedEnabled = try c.decodeIfPresent(String.self, forKey: .sharedEnabled) ?? ""
        historicalDir = try c.decodeIfPresent(String.self, forKey: .historicalDir) ?? ""
        protectProfile = try c.decodeIfPresent(String.self, forKey: .protectProfile) ?? ""
        platformProfile = try c.decodeIfPresent(String.self, forKey: .platformProfile) ?? ""
        securityCloudProfile = try c.decodeIfPresent(
            String.self, forKey: .securityCloudProfile) ?? ""
        notifyDetail = try c.decodeIfPresent(String.self, forKey: .notifyDetail) ?? "full"
        unconfirmed = try c.decodeIfPresent([String].self, forKey: .unconfirmed) ?? []
        firstSightReview = try c.decodeIfPresent([String].self, forKey: .firstSightReview) ?? []
        heldAtUnattendedFirstSight = try c.decodeIfPresent(
            [String].self, forKey: .heldAtUnattendedFirstSight) ?? []
        // A pin from before `pinnedKeys` held the keys whose fields it has.
        let held: [(Key, CodingKeys)] = [
            (.allowAbsolutePaths, .allowAbsolutePaths), (.outputDir, .outputDir),
            (.archiveDir, .archiveDir), (.dataDir, .dataDir), (.historicalDir, .historicalDir),
            (.retentionEnabled, .retentionEnabled), (.retentionMode, .retentionMode),
            (.retentionArchiveDir, .retentionArchiveDir), (.sharedEnabled, .sharedEnabled),
            (.protectProfile, .protectProfile), (.notifyDetail, .notifyDetail),
            (.notifyURL, .notifyURLHash), (.htmlHistoryFile, .htmlHistoryFile),
            (.brandingLogoPath, .brandingLogoPath),
        ]
        pinnedKeys = try c.decodeIfPresent([String].self, forKey: .pinnedKeys)
            ?? held.filter { c.contains($0.1) }.map(\.0.rawValue)
        notifyURLHost = try c.decodeIfPresent(String.self, forKey: .notifyURLHost) ?? ""
        notifyURLHash = try c.decodeIfPresent(String.self, forKey: .notifyURLHash) ?? ""
        htmlHistoryFile = try c.decodeIfPresent(String.self, forKey: .htmlHistoryFile) ?? ""
        brandingLogoPath = try c.decodeIfPresent(String.self, forKey: .brandingLogoPath) ?? ""
        notifyHeartbeat = try c.decodeIfPresent(Bool.self, forKey: .notifyHeartbeat) ?? false
        protectBackupOnSyncedStorage = try c.decodeIfPresent(
            Bool.self, forKey: .protectBackupOnSyncedStorage) ?? false
        proBackupOnSyncedStorage = try c.decodeIfPresent(
            Bool.self, forKey: .proBackupOnSyncedStorage) ?? false
        keepAccountNames = try c.decodeIfPresent(Bool.self, forKey: .keepAccountNames) ?? false
        timestampAuthorityHost = try c.decodeIfPresent(
            String.self, forKey: .timestampAuthorityHost) ?? ""
        timestampAuthorityHash = try c.decodeIfPresent(
            String.self, forKey: .timestampAuthorityHash) ?? ""
        collectSkip = try c.decodeIfPresent(String.self, forKey: .collectSkip) ?? ""
        collectOptIn = try c.decodeIfPresent(String.self, forKey: .collectOptIn) ?? ""
        filePrefix = try c.decodeIfPresent(String.self, forKey: .filePrefix) ?? ""
        retentionLimits = try c.decodeIfPresent(RetentionLimits.self, forKey: .retentionLimits)
        // Not in the earlier-pin fallback above, so a pin from before the key adopts it.
        product = try c.decodeIfPresent(String.self, forKey: .product) ?? ""
    }
}
