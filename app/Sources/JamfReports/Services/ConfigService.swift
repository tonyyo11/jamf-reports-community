import CryptoKit
import Foundation

/// A list entry as read from config.yaml. A save sets the editor's values on it, so its other
/// keys, their order and an earlier copy of a repeated key are written back as typed. Always
/// equal, so an entry's synthesized `==` compares only the values the editor shows: two
/// entries with the same values are the same edit.
struct ConfigEntryAsRead: Equatable, Sendable {
    var mapping = YAMLCodec.YAMLMapping(entries: [])

    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

/// Identity of an editor row, so removing a row does not hand the ones below it its per-row
/// state. Never written to config.yaml and always equal, so it cannot make the form dirty.
struct ConfigRowID: Equatable, Sendable {
    let value = UUID()

    static func == (lhs: Self, rhs: Self) -> Bool { true }
}

/// Row identities for the benchmark titles, which are plain strings. Filled on the first add or
/// remove (a loaded list has none yet and falls back to a fixed id per position); always equal.
struct ConfigRowIDs: Equatable, Sendable {
    private var values: [UUID] = []

    static func == (lhs: Self, rhs: Self) -> Bool { true }

    func id(at index: Int) -> UUID {
        if values.indices.contains(index) { return values[index] }
        return UUID(uuidString: String(format: "00000000-0000-0000-0000-%012x", index)) ?? UUID()
    }

    /// Called with the row count before the change, since rows may not have ids yet.
    mutating func append(rowCount: Int) {
        pad(to: rowCount)
        values.append(UUID())
    }

    mutating func remove(at index: Int, rowCount: Int) {
        pad(to: rowCount)
        if values.indices.contains(index) { values.remove(at: index) }
    }

    private mutating func pad(to count: Int) {
        while values.count < count { values.append(UUID()) }
    }
}

struct ConfigSecurityAgent: Identifiable, Equatable, Sendable {
    var rowID = ConfigRowID()
    var id: UUID { rowID.value }
    var name: String
    var column: String
    var connectedValue: String
    var source = ConfigEntryAsRead()
}

struct ConfigCustomEA: Identifiable, Equatable, Sendable {
    var rowID = ConfigRowID()
    var id: UUID { rowID.value }
    var name: String
    var column: String
    var type: String
    var trueValue: String
    var warningThreshold: String
    var criticalThreshold: String
    var currentVersions: [String]
    var warningDays: String
    var source = ConfigEntryAsRead()
}

struct ConfigState: Equatable, Sendable {
    var securityAgents: [ConfigSecurityAgent]
    var customEAs: [ConfigCustomEA]
    var staleDeviceDays: String
    var checkinOverdueDays: String
    var warningDiskPercent: String
    var criticalDiskPercent: String
    var certWarningDays: String
    var profileErrorWarning: String
    /// `thresholds.stale_basis`, as the app reads it: never empty.
    var staleBasis: [StaleBasis] = StaleBasis.default
    /// `thresholds.contact_gap_days`, as typed; the default when the file has none.
    var contactGapDays = String(ContactGap.defaultDays)
    /// `thresholds.deployment_failure_*_percent` as typed on Config › Thresholds.
    var deploymentFailureWarningPercent = String(DeploymentHealth.Levels.defaults.warning)
    var deploymentFailureCriticalPercent = String(DeploymentHealth.Levels.defaults.critical)
    var complianceEnabled: Bool
    var baselineLabel: String
    var failuresCountColumn: String
    var failuresListColumn: String
    var complianceBenchmarks: [String]
    var outputDir: String
    var archiveDir: String
    var timestampOutputs: Bool
    var archiveEnabled: Bool
    var keepLatestRuns: String
    /// `output.file_prefix` as typed; blank means the default, `jamf`.
    var filePrefix: String = ""
    /// `output.latest_copy`: also copy each run's files into `Latest`, named without the date.
    var latestCopy: Bool = false
    var jamfCLIUseCachedData: Bool
    var jamfCLIRequireManifest: Bool
    var orgName: String
    var logoPath: String
    var accentColor: String
    /// `devices.exclude_unmanaged`: false when absent or not a boolean.
    var excludeUnmanaged = false
    var benchmarkRowIDs = ConfigRowIDs()

    /// The stale rule the screen's thresholds describe.
    var staleRule: StaleRule {
        StaleRule(days: Int(staleDeviceDays.trimmingCharacters(in: .whitespaces)) ?? 30,
                  basis: staleBasis)
    }

    /// The boot-volume levels the screen's disk thresholds describe.
    var diskLevels: ManagementHealth.DiskLevels {
        let defaults = ManagementHealth.DiskLevels.defaults
        func level(_ text: String, _ fallback: Int) -> Int {
            Int(text.trimmingCharacters(in: .whitespaces)) ?? fallback
        }
        return .init(warning: level(warningDiskPercent, defaults.warning),
                     critical: level(criticalDiskPercent, defaults.critical))
    }

    /// The contact gap the screen shows: whole days from 1 to 365, else the default.
    var contactGapDaysValue: Int {
        Int(contactGapDays.trimmingCharacters(in: .whitespaces))
            .flatMap { ContactGap.dayRange.contains($0) ? $0 : nil } ?? ContactGap.defaultDays
    }

    static let defaultState = ConfigState(
        securityAgents: [],
        customEAs: [],
        staleDeviceDays: "30",
        checkinOverdueDays: "7",
        warningDiskPercent: "80",
        criticalDiskPercent: "90",
        certWarningDays: "90",
        profileErrorWarning: "10",
        complianceEnabled: false,
        // Blank, not a benchmark name: before config.yaml loads (and for a workspace that never
        // set one) the Overview shows its generic "Compliance Benchmark" title, not a name the
        // workspace did not choose.
        baselineLabel: "",
        failuresCountColumn: "",
        failuresListColumn: "",
        complianceBenchmarks: [],
        outputDir: "Generated Reports",
        archiveDir: "",
        timestampOutputs: true,
        archiveEnabled: true,
        keepLatestRuns: "10",
        jamfCLIUseCachedData: true,
        jamfCLIRequireManifest: false,
        orgName: "",
        logoPath: "",
        accentColor: "#2D5EA2"
    )
}

struct LoadedConfig: Sendable {
    var document: YAMLCodec.YAMLDocument
    var state: ConfigState
    /// The file as it was read, for a save to tell whether it changed since.
    var stamp = ConfigFileStamp.absent
}

struct SavedConfig: Sendable {
    var document: YAMLCodec.YAMLDocument
    /// The text that was written, for reading back what the file holds.
    var encoded: String
    /// The state read back from what was written.
    var state: ConfigState
    var stamp: ConfigFileStamp
    var report = ConfigSaveReport()
}

/// A block the save left as typed, since it holds a value the app could not read.
struct ConfigHeldBlock: Equatable, Sendable, Identifiable {
    var id: String { block }
    let block: String
    /// The unread keys as paths, an entry by its position (`custom_eas[1].type`): never a name or
    /// a value, which can be a secret. Only the block itself when all of it has the wrong shape.
    var keys: [String]
    /// `keys` for a log: English, with a line number in place of a word the file's author chose.
    var logKeys: [String] = []
    /// The screen holds changes to the block that were not written.
    var edited = false
    /// The app read no setting of the block, so keeping what it read keeps nothing.
    var readsNothing = false
    /// The block holds a `#` comment, which a rewrite does not keep.
    var hasComment = false
    /// The line led by a tab that the app takes for a section, counted from 1. A Keep removes it,
    /// or only its tab, and leaves every other line as typed; a Replace would leave it in the file.
    var tabLine: Int?
    /// The Keep takes away only the tab, so the line sets what it sets now.
    var losesOnlyTab = false
    /// The `tabLine` stands in no section, so the lines under it have none to go back to.
    var isOutsideSections = false
    /// The `tabLine` stands in this block and is another section's, whose Keep comes first.
    var isBlocked = false
    /// The sections a Keep makes the screen take from the file and that hold unsaved changes.
    var editsLost: [String] = []
    /// The unread keys whose other settings the app uses, which go with them.
    var inUse: [String] = []
    /// What the copy made before a Replace or a Keep leaves out (`omittedKeys`).
    var backupOmitted: [String] = []

    var isWhole: Bool { keys == [block] }

    /// How many of the keys are whole list entries.
    var unreadEntries: Int { keys.filter { $0.hasSuffix("]") && !$0.contains(".") }.count }

    /// The unread keys as a sentence, for the note and for the confirmation of a Replace.
    var keysText: String {
        L("Keys in config.yaml the app could not read: \(Localization.joinedNarrow(keys)).")
    }

    var note: String {
        if let tabNote { return ([tabNote] + editedNote).joined(separator: " ") }
        var sentences = [
            keysText,
            ConfigService.screenBlocks.contains(block)
                ? L("\(block) was left as typed. The Config screen can replace it.")
                : L("\(block) was left as typed and nothing was written.")
        ]
        if ConfigService.keepBlocks.contains(block) {
            sentences.append(L("Open Config to fix it."))
        }
        return (sentences + editedNote).joined(separator: " ")
    }

    /// What holds the section when it is a line led by a tab.
    var tabNote: String? {
        tabLine.map {
            L("""
                Line \($0) of config.yaml starts with a tab, so \(block) was left as typed. The \
                Config screen can fix that line.
                """)
        }
    }

    private var editedNote: [String] {
        guard edited else { return [] }
        return [L("""
            Your changes to \(block) are not saved. They stay on this screen until you \
            leave Config, and config.yaml keeps its own values.
            """)]
    }

    /// `note` for a log line or a run record, which can be shared.
    var logText: String {
        if let tabNote = Localization.english({ tabNote }) { return tabNote }
        let names = Localization.english { Localization.joinedNarrow(logKeys) }
        return "Keys in config.yaml the app could not read: \(names). "
            + "\(block) was left as typed and nothing was written."
    }
}

/// What a save left as typed, for the Config screen to say.
struct ConfigSaveReport: Equatable, Sendable {
    /// The blocks not written, since each holds a value the app could not read.
    var held: [ConfigHeldBlock] = []
    var keptBlocks: [String] { held.map(\.block) }
    /// The screen holds a change to a block that was not written.
    var heldEdits: Bool { held.contains(where: \.edited) }
    /// The save wrote a change made on the screen.
    var savedEdits = false
    /// The screen holds another change that a Replace or a Keep, which writes one block, left.
    var otherEdits = false
    /// The held block a confirmed Replace wrote.
    var replacedBlock: String?
    /// The held block a confirmed Keep cut down to what the app read.
    var keptReadable: String?
    /// The block that Keep was for, when it was held for a line led by a tab.
    var fixedLine: ConfigHeldBlock?
    /// A block the save rewrote held a `#` comment, which the rewrite does not keep.
    var droppedComments = false
    /// A block the save rewrote held a line the reader did not read, which it does not keep.
    var droppedUnreadLines = false
    /// Blocks the save removed that the file also held an earlier copy of; the earlier copy goes
    /// with the last one.
    var droppedEarlierCopyOf: [String] = []
    /// Key paths of settings the app no longer reads (`ConfigSchema.retiredKeys`) that the
    /// save removed from a block it rewrote.
    var removedRetiredKeys: [String] = []
    /// The copy of the file as it was, made before a save that dropped any of it.
    var backupName: String?
    /// Settings (`notify.url`, `output.timestamp_authority`) `scrubbedForBackup` left out of that
    /// copy, since either address can carry a token.
    var backupOmitted: [String] = []

    /// One sentence on what restoring the copy at `backupName` would not bring back; nil when it
    /// holds everything. A site that says a copy was kept appends it, so none calls the copy whole.
    var backupOmissionNote: String? {
        backupName == nil ? nil : Self.omissionNote(for: backupOmitted)
    }

    static func omissionNote(for omitted: [String]) -> String? {
        switch (omitted.contains("notify.url"), omitted.contains("output.timestamp_authority")) {
        case (true, true):
            return L("The copy leaves out the webhook URL and the timestamp authority address, so enter them again after a restore.")
        case (true, false):
            return L("The copy leaves out the webhook URL, so enter it again after a restore.")
        case (false, true):
            return L("The copy leaves out the timestamp authority address, so enter it again after a restore.")
        case (false, false): return nil
        }
    }

    /// One sentence for each thing the save left as typed or did not keep.
    var notes: [String] {
        var lines = held.map(\.note)
        if let replacedBlock, let copy = backupName {
            lines.append(L("""
                \(replacedBlock) now holds what this screen showed. A copy of the file as it \
                was is at \(copy).
                """))
        }
        if let fixedLine, let line = fixedLine.tabLine, let copy = backupName {
            lines.append(fixedLine.losesOnlyTab
                ? L("""
                    The tab at the start of line \(line) was removed from config.yaml. A copy of \
                    the file as it was is at \(copy).
                    """)
                : L("""
                    Line \(line) was removed from config.yaml. A copy of the file as it was is at \
                    \(copy).
                    """))
        } else if let keptReadable, let copy = backupName {
            lines.append(L("""
                \(keptReadable) now holds only what the app could read. A copy of the file as it \
                was is at \(copy).
                """))
        }
        if !removedRetiredKeys.isEmpty {
            let named = removedRetiredKeys.map { key in
                ConfigSchema.retiredKeys[key].map { L("\(key) (since \($0))") } ?? key
            }
            let list = named.joined(separator: ", ")
            lines.append(backupName.map {
                L("Settings the app no longer reads were removed from config.yaml: \(list). A copy of the file as it was is at \($0).")
            } ?? L("Settings the app no longer reads were removed from config.yaml: \(list)."))
        }
        guard let copy = backupName else { return lines }
        if droppedComments {
            lines.append(L("Comments inside the blocks this screen edits are not kept. A copy of the file as it was is at \(copy)."))
        }
        if droppedUnreadLines {
            lines.append(L("Lines this screen could not read inside the blocks it edits are not kept. A copy of the file as it was is at \(copy)."))
        }
        for key in droppedEarlierCopyOf {
            lines.append(L("An earlier copy of \(key) in config.yaml was removed with the last one. A copy of the file as it was is at \(copy)."))
        }
        if let omitted = backupOmissionNote { lines.append(omitted) }
        if otherEdits { lines.append(L("Your other changes on this screen are not saved yet.")) }
        return lines
    }

    /// The notes as the one status line a scoped-write card shows; nil when there are none.
    var statusLine: String? { notes.isEmpty ? nil : notes.joined(separator: " ") }

    /// The copy made before the write, and what it leaves out.
    fileprivate mutating func noteCopy(_ backup: URL) {
        backupName = backup.lastPathComponent
        backupOmitted = ConfigService.omittedKeys(inCopyAt: backup)
    }

    /// The status line kept with the profile whose config.yaml the save wrote; nil when there
    /// is nothing to say.
    func note(for profile: String) -> ProfileSaveNote? {
        statusLine.map { ProfileSaveNote(profile: profile, line: $0) }
    }
}

/// A save's status line and the profile it was saved under, so a card that outlives a profile
/// switch shows it only while that profile is the live one.
struct ProfileSaveNote: Equatable, Sendable {
    let profile: String
    let line: String
    /// Tells apart two saves that end with the same words, so both are spoken.
    let id = UUID()

    func line(for live: String) -> String? { live == profile ? line : nil }
}

/// A config file's modification date and size (both nil when there is no file), and the
/// SHA-256 of the text read with them.
struct ConfigFileStamp: Equatable, Sendable {
    static let absent = ConfigFileStamp(modified: nil, size: nil)

    var modified: Date?
    var size: Int?
    var digest: Data?

    /// Date and size only; the caller that read the text sets `digest`.
    static func of(_ url: URL) -> ConfigFileStamp {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return .absent
        }
        return ConfigFileStamp(
            modified: attributes[.modificationDate] as? Date,
            size: (attributes[.size] as? NSNumber)?.intValue)
    }

    /// Whether the file at `url` is still the one stamped: the same date and size, or, when a
    /// sync provider has restamped a file it did not change, the same text.
    func matches(_ url: URL) -> Bool {
        let now = Self.of(url)
        if now.modified == modified && now.size == size { return true }
        guard let digest, let text = try? ConfigLoader.readText(at: url, followSymlinks: false)
        else { return false }
        return Self.digest(text) == digest
    }

    /// Whether `other` stamps the same file as this one: the same date and size, or, when a
    /// sync provider restamped a file it did not change, the same text.
    func isSameFile(as other: ConfigFileStamp) -> Bool {
        if modified == other.modified && size == other.size { return true }
        guard let digest, let otherDigest = other.digest else { return false }
        return digest == otherDigest
    }

    static func digest(_ text: String) -> Data {
        Data(SHA256.hash(data: Data(text.utf8)))
    }
}

/// What a scoped form was built from: one top-level block as config.yaml held it when the form
/// read it (`value` nil when the block was absent). A scoped save that writes the whole block
/// from the form's values hands it back, so a block another Mac changed since is not overwritten
/// with the form's older values (`ConfigService.saveBlock`, `ConfigError.changedOnDisk`).
struct ConfigBlockBase: Equatable, Sendable {
    var value: YAMLCodec.YAMLValue?
    /// False when the file could not be read, parsed or loaded: the form built its values from
    /// defaults then, so no later save may stand on this base.
    var readable = true
}

enum ConfigService {
    enum ConfigError: Error, LocalizedError {
        case invalidProfile(String)
        case pathTraversal
        case symlinkDestination(URL)
        /// The workspaces folder is a symbolic link that sits in or leads to shared or synced
        /// storage, and where it leads.
        case linkedWorkspacesFolder(link: URL, target: URL)
        case missingConfig(URL)
        case credentialKey(String)
        case invalidTopLevel
        case changedOnDisk
        /// The new text is over `ConfigLoader.maxConfigBytes`, so no read would take it back.
        case tooLarge
        /// The new text would start with a list, which no read of config.yaml takes; the line of
        /// the file, counted from 1, that would come first, when it is known.
        case wouldNotOpen(line: Int?)
        /// A Replace or a Keep would take settings these other sections have in use.
        case wouldDropSettings([String])
        /// The file does not load (`ConfigLoader.screenText` of why), so a block built from a
        /// read that fell back to defaults would overwrite the real values.
        case doesNotLoad(String)
        /// A scoped writer's block holds a line or a value the app did not read.
        case heldBlock(ConfigHeldBlock)
        /// A number field holding text the engine cannot read as a whole number.
        case notAWholeNumber(key: String, value: String)
        /// An old product key written under a `profiles:` block, which `EnvironmentProfiles`
        /// would not read; the slot to edit instead.
        case profilesBlock(slot: String)

        /// What a log line, a run record or a webhook card says in place of the screen's sentence
        /// where that sentence names a local path (`Localization.isEnglishOnly`). The screen keeps
        /// the whole path; a shared log names a folder or none.
        private var logText: String? {
            switch self {
            case .symlinkDestination(let url):
                "Refusing to write symlink: \(url.lastPathComponent)"
            case .linkedWorkspacesFolder:
                "The workspaces folder is a symbolic link that sits in or leads to a shared or "
                    + "synced folder, so nothing was saved. Choose a real folder in Settings, "
                    + "under Workspace location."
            case .missingConfig(let url):
                "No config.yaml in the workspace folder "
                    + url.deletingLastPathComponent().lastPathComponent
            case .heldBlock(let held): held.logText
            default: nil
            }
        }

        /// What the merge's own check refuses (`WorkspaceMergeExecutor.requireSavableRoot`), as a
        /// workspace merge words it, after "The merge did not start:" or "Merge step N did not
        /// finish:". A merge saves nothing and is run again, so the save's "nothing was saved ...
        /// save again" does not fit; the folder advice is the same. Nil for any other error.
        func mergeDescription(stepsDone: Bool) -> String? {
            let reason: String
            switch self {
            case .linkedWorkspacesFolder(let link, let target):
                return Self.linkedMergeDescription(link, target, stepsDone: stepsDone)
            case .doesNotLoad(let detail): reason = L("config.yaml does not load: \(detail)")
            case .heldBlock(let held):
                reason = Localization.isEnglishOnly ? held.logText
                    : held.keysText + " " + L("Open Config to fix it.")
            case .credentialKey: reason = errorDescription ?? ""
            default: return nil
            }
            // A detail from the decoder has no full stop.
            return (reason.hasSuffix(".") ? reason : reason + ".") + " " + (stepsDone
                ? L("This step did not run and nothing more was changed. Once that is fixed, resume the merge.")
                : L("Nothing was changed. Once that is fixed, merge again."))
        }

        private static func linkedMergeDescription(
            _ link: URL, _ target: URL, stepsDone: Bool
        ) -> String {
            if Localization.isEnglishOnly {
                return "The workspaces folder is a symbolic link that sits in or leads to a shared "
                    + "or synced folder, so "
                    + (stepsDone ? "this step did not run and nothing more was changed."
                                 : "nothing was changed.")
            }
            let (from, to) = (ConfigService.shownPath(link), ConfigService.shownPath(target))
            return stepsDone
                ? L("The workspace location \(from) is a symbolic link to \(to). It sits in or leads to a shared or synced folder, where another Mac could change what it points to, so this step did not run and nothing more was changed. If that is the folder you mean, choose it again in Settings, under Workspace location. If not, choose the folder you want. If your administrator sets the location, ask them to point it at the right folder directly. Then resume the merge.")
                : L("The workspace location \(from) is a symbolic link to \(to). It sits in or leads to a shared or synced folder, where another Mac could change what it points to, so nothing was changed. If that is the folder you mean, choose it again in Settings, under Workspace location. If not, choose the folder you want. If your administrator sets the location, ask them to point it at the right folder directly. Then merge again.")
        }

        var errorDescription: String? {
            if Localization.isEnglishOnly, let text = logText { return text }
            return switch self {
            case .invalidProfile(let profile): ProfileName.invalidMessage(profile)
            case .pathTraversal: L("Refusing config path with a '..' component.")
            case .symlinkDestination(let url): L("Refusing to write symlink: \(url.path)")
            case .linkedWorkspacesFolder(let link, let target):
                L("The workspace location \(ConfigService.shownPath(link)) is a symbolic link to \(ConfigService.shownPath(target)). It sits in or leads to a shared or synced folder, where another Mac could change what it points to, so nothing was saved. If that is the folder you mean, choose it again in Settings, under Workspace location. If not, choose the folder you want. If your administrator sets the location, ask them to point it at the right folder directly. Then save again.")
            case .missingConfig(let url): L("No config.yaml at \(url.path)")
            case .credentialKey(let key): L("Refusing to load credential-shaped key: \(key)")
            case .invalidTopLevel: L("config.yaml must contain a top-level mapping.")
            case .changedOnDisk: L("config.yaml changed on disk since this screen loaded it.")
            case .tooLarge:
                L("config.yaml would be larger than the app reads, so nothing was saved. The file is as it was.")
            case .wouldNotOpen(let line?):
                L("Nothing was saved. With this change the app could no longer open config.yaml, because of line \(line). The file has not changed.")
            case .wouldDropSettings(let sections):
                L("""
                    Nothing was saved. This change would also take settings away from \
                    \(Localization.joined(sections)). The file has not changed.
                    """)
            case .wouldNotOpen(nil):
                L("Nothing was saved. With this change the app could no longer open config.yaml. The file has not changed.")
            case .doesNotLoad(let detail):
                L("config.yaml does not load, so nothing was saved: \(detail)")
            case .heldBlock(let held): held.note
            case .notAWholeNumber(let key, let value):
                L("\(key) must be a whole number, and \"\(ConfigSchema.displayText(value))\" is not one, so nothing was saved. Enter a number, or clear the field to use the default.")
            case .profilesBlock("jamf_school"):
                L("Jamf School uses its own workspace: add one with Settings › Add connection.")
            case .profilesBlock(let slot):
                L("config.yaml has a profiles block, so nothing was written here. Set the \(slot) login on the Environment card in Data Sources instead.")
            }
        }
    }

    private static let managedTopLevelKeys = Set(screenBlocks)

    /// Retired keys that are a whole top-level block (`columns`, `school_columns`): a Config save
    /// removes them, after copying the file.
    private static var retiredTopLevelKeys: Set<String> {
        Set(ConfigSchema.retiredKeys.keys.filter { !$0.contains(".") })
    }

    static func load(profile: String, workspaceRoot: URL? = nil) throws -> LoadedConfig {
        let url = try configURL(for: profile, workspaceRoot: workspaceRoot)
        // `isPresent` is an `lstat`: a dangling link is refused as a link below, not applied as
        // "no config.yaml yet" (the store shows the defaults for that, with no message).
        guard ConfigLoader.isPresent(url) else { throw ConfigError.missingConfig(url) }

        // Date and size are taken before the read, so a change made during it shows as one.
        var stamp = ConfigFileStamp.of(url)
        let text = try ConfigLoader.readText(at: url)
        stamp.digest = ConfigFileStamp.digest(text)
        let document = try YAMLCodec.decode(text)
        if !document.repairedKeys.isEmpty {
            AppLogger.collect.warning(
                "ConfigService: repaired malformed sequence(s) under \(document.repairedKeys.sorted().joined(separator: ", "), privacy: .private) in config.yaml — saving from the Config screen heals the file"
            )
        }
        try rejectCredentialKeys(in: document.root)
        return LoadedConfig(document: document, state: state(from: document), stamp: stamp)
    }

    /// `ifUnchangedSince`: the stamp of the file the state was read from. When the file on
    /// disk no longer matches it, nothing is written and `changedOnDisk` is thrown.
    /// A block that holds a value the app could not read (`heldBlocks`) is left as typed.
    /// `replacing`: the one block to write, as the state has it, over whatever the file holds
    /// there; the file is copied first, always, and no other block is written.
    static func save(
        profile: String,
        state: ConfigState,
        existingDocument: YAMLCodec.YAMLDocument?,
        workspaceRoot: URL? = nil,
        ifUnchangedSince stamp: ConfigFileStamp? = nil,
        replacing replaced: String? = nil
    ) throws -> SavedConfig {
        let url = try configURL(for: profile, workspaceRoot: workspaceRoot)
        try rejectLinkedWorkspacesFolder(for: "config save", under: workspaceRoot)
        try rejectSymlinkDestination(url)
        try rejectLinkedWorkspaceFolder(url)
        if let stamp { try requireUnchanged(url, since: stamp) }

        let directory = url.deletingLastPathComponent()
        // The workspace folder itself: owner-only when this save creates it.
        try WorkspacePaths.createFolder(directory, inside: directory)

        var document = try documentToSave(at: url, ifUnchangedSince: stamp)
            ?? existingDocument ?? YAMLCodec.emptyDocument()
        try rejectCredentialKeys(in: document.root)
        let file = document
        if let replaced, let held = heldBlocks([replaced], in: file).first, held.tabLine != nil {
            throw ConfigError.heldBlock(held)
        }
        var report = ConfigSaveReport(held: heldBlocks(in: file).filter { $0.block != replaced })
        // A retired block with a line nothing read stays as typed too.
        let retiredBlocks = retiredTopLevelKeys.filter { !hasUnreadLine($0, in: document) }
        let keys = replaced.map { [$0] } ?? managedTopLevelKeys.subtracting(report.keptBlocks)
        if let replaced {
            document = try cleared(
                replaced, to: readableRoot(of: document).value(for: replaced), in: document)
        }
        if let bad = notAWholeNumber(in: state, file: document.root, blocks: keys) { throw bad }
        apply(state: state, to: &document)
        if case .mapping(var root) = document.root {
            report.removedRetiredKeys = dropRetiredKeys(
                from: &root, inBlocks: replaced == nil ? keys.union(retiredBlocks) : keys)
            document.root = .mapping(root)
        }
        if let replaced { holdEarlierCopies(of: replaced, in: &document) }
        // `devices:` is emptied by turning its one key off; the encoder only rewrites a block the
        // root still has, so the old lines are removed here. The copy of the file is judged over
        // the emptied block too, so a comment that leaves with it is reported and kept. A retired
        // block already makes its own copy and note (`removedRetiredKeys`).
        let emptied: Set<String> =
            keys.contains("devices") && document.root.mapping?.value(for: "devices") == nil
            ? ["devices"] : []
        let removed = Set(report.removedRetiredKeys).intersection(retiredTopLevelKeys)
            .union(emptied)
        let encoded = try readableBack(
            YAMLCodec.encode(
                document, replacingTopLevelKeys: keys, removingTopLevelKeys: removed),
            of: file, cutting: replaced)
        if let replaced {
            guard let copy = try backUp(url) else { throw ConfigError.changedOnDisk }
            report.noteCopy(copy)
            report.replacedBlock = replaced
        } else {
            try backUpDropped(
                from: document, rewriting: keys, removing: emptied, at: url, into: &report)
        }
        let writtenStamp = try replace(url, with: encoded)

        let written = try YAMLCodec.decode(encoded)
        // As the file is now: a line's number moves.
        report.held = reportedBlocks(in: written)
        return SavedConfig(
            document: written, encoded: encoded, state: Self.state(from: written),
            stamp: writtenStamp, report: report)
    }

    /// Cuts `block`, one of `keepBlocks`, down to what the app read of it, for the Config screen's
    /// confirmed "Keep what the app could read": what `heldSections` names goes, no value a screen
    /// holds is written, and every other block stays as typed. A block held for its own `tabLine`
    /// loses that line, or only its tab, and nothing else changes; one that holds another block's
    /// is refused. The file is copied first, always.
    static func keepReadable(
        in block: String, profile: String, workspaceRoot: URL? = nil,
        ifUnchangedSince stamp: ConfigFileStamp
    ) throws -> SavedConfig {
        let url = try configURL(for: profile, workspaceRoot: workspaceRoot)
        try rejectLinkedWorkspacesFolder(for: "config save", under: workspaceRoot)
        try rejectSymlinkDestination(url)
        try rejectLinkedWorkspaceFolder(url)
        try requireUnchanged(url, since: stamp)
        guard let file = try documentToSave(at: url, ifUnchangedSince: stamp) else {
            throw ConfigError.missingConfig(url)
        }
        try rejectCredentialKeys(in: file.root)
        let held = heldBlocks([block], in: file).first
        if let held, held.isBlocked { throw ConfigError.heldBlock(held) }
        let encoded = try readableBack(
            keptText(of: block, in: file), of: file,
            // The confirmation for a line led by a tab says where the lines under it go.
            cutting: held?.tabLine == nil ? block : nil)
        guard let copy = try backUp(url) else { throw ConfigError.changedOnDisk }
        var report = ConfigSaveReport(
            keptReadable: block, fixedLine: held?.tabLine == nil ? nil : held)
        report.noteCopy(copy)
        let writtenStamp = try replace(url, with: encoded)
        let written = try YAMLCodec.decode(encoded)
        report.held = reportedBlocks(in: written)
        return SavedConfig(
            document: written, encoded: encoded, state: Self.state(from: written),
            stamp: writtenStamp, report: report)
    }

    /// The text of `file` after a Keep of `block`: cut down to what the app read of it, or with
    /// its `tabLine` fixed.
    static func keptText(of block: String, in file: YAMLCodec.YAMLDocument) throws -> String {
        if let held = heldBlocks([block], in: file).first, let line = held.tabLine {
            var lines = file.originalText.components(separatedBy: .newlines)
            if held.losesOnlyTab {
                lines[line - 1] = lines[line - 1].trimmingCharacters(in: .whitespaces)
            } else {
                lines.remove(at: line - 1)
            }
            return lines.joined(separator: "\n")
        }
        var document = try cleared(block, to: readValue(of: block, in: file), in: file)
        holdEarlierCopies(of: block, in: &document)
        return try YAMLCodec.encode(
            document, replacingTopLevelKeys: [block],
            removingTopLevelKeys: document.root.mapping?.value(for: block) == nil ? [block] : [])
    }

    /// Writes `block` as empty and not away when the file holds an earlier copy of it: removing
    /// the last copy would put an earlier one into effect, or remove that too.
    private static func holdEarlierCopies(
        of block: String, in document: inout YAMLCodec.YAMLDocument
    ) {
        let lines = document.originalText.components(separatedBy: .newlines)
        guard case .mapping(var root) = document.root, root.value(for: block) == nil,
              YAMLCodec.topLevelBlockRanges(of: block, in: lines).count > 1 else { return }
        root.set(block, value: .scalar(.null))
        document.root = .mapping(root)
    }

    private static func requireUnchanged(_ url: URL, since stamp: ConfigFileStamp) throws {
        guard !stamp.matches(url) else { return }
        // A second hard link fails the digest read too: say what the file is, not that it moved.
        do {
            _ = try ConfigLoader.readData(at: url, followSymlinks: false)
        } catch let error as ConfigLoader.LoadError {
            if case .linked = error { throw error }
        } catch {
            // Any other failure is what `changedOnDisk` already says.
        }
        throw ConfigError.changedOnDisk
    }

    /// The file at `url` as a save builds on it; nil when there is none. The text itself is
    /// compared with the stamp, not only the date and size `ConfigFileStamp.matches` settles for:
    /// another Mac's write can land after that check, or keep both.
    private static func documentToSave(
        at url: URL, ifUnchangedSince stamp: ConfigFileStamp?
    ) throws -> YAMLCodec.YAMLDocument? {
        guard FileManager.default.fileExists(atPath: url.path) else {
            if let stamp, stamp != .absent { throw ConfigError.changedOnDisk }
            return nil
        }
        let text = try ConfigLoader.readText(at: url, followSymlinks: false)
        if stamp == .absent { throw ConfigError.changedOnDisk }
        if let digest = stamp?.digest, digest != ConfigFileStamp.digest(text) {
            throw ConfigError.changedOnDisk
        }
        return try YAMLCodec.decode(text)
    }

    /// A `verifyText` for a writer that builds the block it saves from a screen's read of the
    /// file, which falls back to defaults when the file does not load: it throws `doesNotLoad`
    /// for a file that does not, so the defaults are not written over the values the file holds.
    /// It is asked about the text `saveBlock` read, not a second read a rewrite could land
    /// between. An absent file loads as no settings.
    static func requireLoads(_ text: String) throws {
        do {
            _ = try ConfigLoader.loadFromString(text, name: "config.yaml")
        } catch {
            throw ConfigError.doesNotLoad(ConfigLoader.screenText(for: error))
        }
    }

    /// Writes the one top-level block a scoped writer owns (`charts`, `notify`, `ai`,
    /// `security_policy`) from what the file holds now; `apply` edits the root and every other
    /// line stays as typed. Like `save`, it refuses a symlink and credential-shaped keys and
    /// keeps a copy of the file when the rewritten block held a comment or a retired key.
    /// Writes nothing when `apply` leaves the block's settings as they were. A block that holds
    /// a line or a value the app did not read is left as typed: `heldBlock` is thrown. Returns
    /// the file's stamp afterwards, for a screen that loaded the file to adopt the write.
    /// `profilesSlot` names the `profiles:` slot that replaces the block's old product keys:
    /// under a `profiles:` mapping the write would change nothing the app reads, so it throws
    /// `profilesBlock` instead, or writes nothing when that slot already names `slotValue`.
    /// `verifyText` is asked about the text this call read, before anything is decoded or
    /// changed, so a check on the file and the write that follows are about the same bytes.
    /// `ifBlockUnchangedFrom`: the block a form was built from (`blockBase`), for a writer that
    /// puts the form's values over the whole block. When the block in the text this call read
    /// differs, nothing is written and `changedOnDisk` is thrown; another block changing does
    /// not matter, since every other line is kept as typed. Returns the block as it stands
    /// after the call, which is the next base.
    static func saveBlock(
        key: String, profile: String, workspaceRoot: URL? = nil, profilesSlot: String? = nil,
        slotValue: String? = nil, verifyText: ((String) throws -> Void)? = nil,
        ifBlockUnchangedFrom base: ConfigBlockBase? = nil,
        apply: (inout YAMLCodec.YAMLMapping) -> Void
    ) throws -> (stamp: ConfigFileStamp, report: ConfigSaveReport, block: YAMLCodec.YAMLValue?) {
        let url = try configURL(for: profile, workspaceRoot: workspaceRoot)
        try rejectLinkedWorkspacesFolder(for: "config block save", under: workspaceRoot)
        try rejectSymlinkDestination(url)
        try rejectLinkedWorkspaceFolder(url)
        let directory = url.deletingLastPathComponent()
        try WorkspacePaths.createFolder(directory, inside: directory)

        var stamp = ConfigFileStamp.of(url)
        var document = YAMLCodec.emptyDocument()
        if FileManager.default.fileExists(atPath: url.path) {
            let text = try ConfigLoader.readText(at: url, followSymlinks: false)
            stamp.digest = ConfigFileStamp.digest(text)
            try verifyText?(text)
            document = try YAMLCodec.decode(text)
            try rejectCredentialKeys(in: document.root)
        }
        guard case .mapping(var root) = document.root else { throw ConfigError.invalidTopLevel }
        // The text read above is what this write builds on: a form built from an older block
        // would put its values over a peer's change, so nothing is written.
        if let base, !base.readable || root.value(for: key) != base.value {
            throw ConfigError.changedOnDisk
        }
        if let profilesSlot, let slots = root.value(for: "profiles")?.mapping {
            let named = slots.value(for: profilesSlot)?.stringValue?
                .trimmingCharacters(in: .whitespaces)
            guard let slotValue, named == slotValue.trimmingCharacters(in: .whitespaces) else {
                throw ConfigError.profilesBlock(slot: profilesSlot)
            }
            return (stamp, ConfigSaveReport(), root.value(for: key))
        }
        let before = root.value(for: key)
        apply(&root)
        let held = heldForWriting(key, in: document)
        if let held, changes(key, from: document.root, to: root) {
            throw ConfigError.heldBlock(held)
        }
        let removed = held == nil ? dropRetiredKeys(from: &root, inBlocks: [key]) : []
        guard changes(key, from: document.root, to: root) else {
            return (stamp, ConfigSaveReport(), before)
        }
        document.root = .mapping(root)
        var report = ConfigSaveReport(removedRetiredKeys: removed)
        let encoded = try readableBack(
            YAMLCodec.encode(document, replacingTopLevelKeys: [key]), of: document)
        try backUpDropped(from: document, rewriting: [key], at: url, into: &report)
        // The next base is the block as the file will hold it, not the values `apply` set: the
        // writer rewrites a value or key it cannot keep as typed, and a base that differs from
        // the file's block would refuse the form's next save.
        let written = try YAMLCodec.decode(encoded).root.mapping?.value(for: key)
        return (try replace(url, with: encoded), report, written)
    }

    private static func changes(
        _ key: String, from before: YAMLCodec.YAMLValue, to after: YAMLCodec.YAMLMapping
    ) -> Bool {
        // An absent block, a bare `key:` and `{}` all hold no settings.
        func settings(_ value: YAMLCodec.YAMLValue?) -> YAMLCodec.YAMLValue {
            value.flatMap { $0 == .scalar(.null) ? nil : $0 } ?? .mapping(.init(entries: []))
        }
        return settings(after.value(for: key)) != settings(before.mapping?.value(for: key))
    }

    /// Throws what `saveBlock` would refuse one of `edits` for, and for a file that does not load,
    /// so a caller with several writes, or with files to move first, asks before the first.
    static func requireNoneHeld(
        _ edits: [(key: String, apply: (inout YAMLCodec.YAMLMapping) -> Void)], profile: String,
        workspaceRoot: URL? = nil
    ) throws {
        let url = try configURL(for: profile, workspaceRoot: workspaceRoot)
        guard ConfigLoader.isPresent(url) else { return }
        let text = try ConfigLoader.readText(at: url, followSymlinks: false)
        try requireLoads(text)
        let document = try YAMLCodec.decode(text)
        try rejectCredentialKeys(in: document.root)
        for edit in edits {
            var root = document.root.mapping ?? .init(entries: [])
            edit.apply(&root)
            if changes(edit.key, from: document.root, to: root),
               let held = heldForWriting(edit.key, in: document) {
                throw ConfigError.heldBlock(held)
            }
        }
    }

    /// The block `key` as config.yaml holds it now, for a form to hand back to `saveBlock` as the
    /// base it was built from. Read before the form's own load, so a change between the two reads
    /// makes the save refuse and not pass. A file that cannot be read or does not load gives an
    /// unreadable base: the form's values are defaults then, and a save once a peer has fixed the
    /// file would put them over the real block.
    static func blockBase(
        key: String, profile: String, workspaceRoot: URL? = nil
    ) -> ConfigBlockBase {
        let unreadable = ConfigBlockBase(value: nil, readable: false)
        guard let url = try? configURL(for: profile, workspaceRoot: workspaceRoot) else {
            return unreadable
        }
        guard FileManager.default.fileExists(atPath: url.path) else {
            return ConfigBlockBase(value: nil)
        }
        guard let text = try? ConfigLoader.readText(at: url, followSymlinks: false),
              (try? requireLoads(text)) != nil,
              let document = try? YAMLCodec.decode(text),
              case .mapping(let root) = document.root else { return unreadable }
        return ConfigBlockBase(value: root.value(for: key))
    }

    /// Sets `jamf_cli.profile` on `root` and keeps every other key in the block: the binding's
    /// write and the seeded config of a new workspace.
    static func setJamfCLIProfile(_ profile: String, in root: inout YAMLCodec.YAMLMapping) {
        var jamfCLI = root.value(for: "jamf_cli")?.mapping ?? YAMLCodec.YAMLMapping(entries: [])
        jamfCLI.set("profile", value: .scalar(.string(profile)))
        root.set("jamf_cli", value: .mapping(jamfCLI))
    }

    /// Records what rewriting `keys` drops from the file `document` was read from (comments,
    /// lines the reader did not read), and copies the file first when it drops any.
    private static func backUpDropped(
        from document: YAMLCodec.YAMLDocument, rewriting keys: Set<String>,
        removing removed: Set<String> = [], at url: URL, into report: inout ConfigSaveReport
    ) throws {
        let rewritten = YAMLCodec.replacedLines(
            document, replacingTopLevelKeys: keys, removingTopLevelKeys: removed)
        report.droppedComments = YAMLCodec.hasComment(document, onLines: rewritten)
        // One set of the rewritten lines, so each note is a lookup and not a pass over every range
        // (a file of repeated `devices:` lines has one range per copy).
        let rewrittenLines = rewritten.reduce(into: IndexSet()) {
            $0.insert(integersIn: $1.lowerBound..<($1.upperBound + 1))
        }
        report.droppedUnreadLines = document.parseNotes.contains {
            $0.isUnread && rewrittenLines.contains($0.line)
        }
        // Removing a block removes every copy of it, but the encoder keeps an earlier copy of a
        // block it only rewrites: what was typed in that copy has no other home.
        let lines = document.originalText.components(separatedBy: .newlines)
        report.droppedEarlierCopyOf = removed
            .filter { YAMLCodec.topLevelBlockRanges(of: $0, in: lines).count > 1 }.sorted()
        if report.droppedComments || report.droppedUnreadLines
            || !report.droppedEarlierCopyOf.isEmpty || !report.removedRetiredKeys.isEmpty {
            if let backup = try backUp(url) { report.noteCopy(backup) }
        }
    }

    /// Removes, from the blocks in `blocks`, every retired key (`ConfigSchema.retiredKeys`) they
    /// hold, each copy of a repeated key, and returns the key paths removed in sorted order. Only
    /// a block a writer rewrites is passed in; a retired key anywhere else stays as typed.
    static func dropRetiredKeys(
        from root: inout YAMLCodec.YAMLMapping, inBlocks blocks: Set<String>
    ) -> [String] {
        var removed: [String] = []
        for path in ConfigSchema.retiredKeys.keys.sorted() {
            let parts = path.components(separatedBy: ".")
            guard let first = parts.first, let last = parts.last, blocks.contains(first) else {
                continue
            }
            // A one-segment path is a whole top-level block (`columns`), not a key inside itself.
            let held = parts.count == 1
                ? root.entries.contains { $0.key == first }
                : dropKey(last, at: Array(parts.dropFirst().dropLast()), under: first, in: &root)
            guard held else { continue }
            if parts.count == 1 { root.entries.removeAll { $0.key == first } }
            removed.append(path)
        }
        if !removed.isEmpty {
            let named = removed.joined(separator: ", ")
            AppLogger.collect.notice(
                "ConfigService: removed retired keys \(named, privacy: .private)")
        }
        return removed
    }

    /// Removes `key` from the mapping reached from `root[top]` through `middle`. True when a
    /// key was there.
    private static func dropKey(
        _ key: String, at middle: [String], under top: String, in root: inout YAMLCodec.YAMLMapping
    ) -> Bool {
        func drop(_ mapping: inout YAMLCodec.YAMLMapping, _ rest: ArraySlice<String>) -> Bool {
            guard let next = rest.first else {
                let held = mapping.entries.contains { $0.key == key }
                mapping.entries.removeAll { $0.key == key }
                return held
            }
            guard var child = mapping.value(for: next)?.mapping else { return false }
            let found = drop(&child, rest.dropFirst())
            if found { mapping.set(next, value: .mapping(child)) }
            return found
        }
        return drop(&root, ([top] + middle)[...])
    }

    /// The save that removes a retired key from `block`: "Config save" for the blocks the Config
    /// screen writes, "Customize Apply" for `charts`, nil for a block no app writer rewrites.
    static func retiredKeyRemover(inBlock block: String) -> String? {
        if managedTopLevelKeys.contains(block) || retiredTopLevelKeys.contains(block) {
            return L("Config save")
        }
        switch block {
        case "charts": return L("Customize Apply")
        case "security_policy": return L("Scoring save")
        default: return nil
        }
    }

    /// `encoded`, unless no read would take it back, or a Replace or a Keep of `cut` would take
    /// settings of another section. Asked before a save copies or writes anything.
    private static func readableBack(
        _ encoded: String, of file: YAMLCodec.YAMLDocument, cutting cut: String? = nil
    ) throws -> String {
        guard encoded.utf8.count <= ConfigLoader.maxConfigBytes else { throw ConfigError.tooLarge }
        let new: YAMLCodec.YAMLDocument
        do {
            new = try YAMLCodec.decode(encoded)
        } catch {
            // Only a list does this, once all above it is gone: the first of its lines that stays.
            let lines = file.originalText.components(separatedBy: .newlines)
            let gone = Set(encoded.components(separatedBy: .newlines).difference(from: lines)
                .removals.compactMap { change -> Int? in
                    if case .remove(let offset, _, _) = change { return offset }
                    return nil
                })
            let first = lines.indices.first {
                !gone.contains($0)
                    && YAMLCodec.isListItem(lines[$0].trimmingCharacters(in: .whitespaces))
            }
            throw ConfigError.wouldNotOpen(line: first.map { $0 + 1 })
        }
        if let cut {
            let losing = sectionsLosing(from: file, to: new, besides: cut)
            guard losing.isEmpty else { throw ConfigError.wouldDropSettings(losing) }
        }
        return encoded
    }

    /// Replaces the file at `url` with `encoded` through a staged file beside it (keeping the
    /// mode of the file it replaces), and returns the stamp of what was written.
    private static func replace(_ url: URL, with encoded: String) throws -> ConfigFileStamp {
        try AtomicInstall.write(Data(encoded.utf8), to: url)
        var stamp = ConfigFileStamp.of(url)
        stamp.digest = ConfigFileStamp.digest(encoded)
        return stamp
    }

    /// Copies the file at `url` to `<name>.bak-<yyyyMMdd-HHmmss>` beside it, before the app
    /// replaces or rewrites it, with `notify.url` taken out (`scrubbedForBackup`): a webhook URL
    /// is a credential, and the copies pile up beside a file that may be a synced team folder.
    /// A copy that already holds the same text is returned instead; a name taken by other text
    /// moves to the next free second. Keeps the returned copy and the newest four others. Nil
    /// when there is no file.
    static func backUp(_ url: URL, now: Date = Date()) throws -> URL? {
        let manager = FileManager.default
        guard manager.fileExists(atPath: url.path) else { return nil }
        try rejectLinkedWorkspaceFolder(url)
        let directory = url.deletingLastPathComponent()
        let prefix = url.lastPathComponent + ".bak-"
        // The file itself: a link at its name would copy another file's text into this folder.
        let text = scrubbedForBackup(try ConfigLoader.readData(at: url, followSymlinks: false))
        let copies = try backupNames(in: directory, prefix: prefix)
        var backup: URL
        if let same = copies.sorted().last(where: {
            (try? ConfigLoader.readData(
                at: directory.appendingPathComponent($0), followSymlinks: false)) == text
        }) {
            backup = directory.appendingPathComponent(same)
        } else {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyyMMdd-HHmmss"
            var stamp = now
            backup = directory.appendingPathComponent(prefix + formatter.string(from: stamp))
            while manager.fileExists(atPath: backup.path) {
                stamp.addTimeInterval(1)
                backup = directory.appendingPathComponent(prefix + formatter.string(from: stamp))
            }
            // nil mode would keep the (absent) copy's; the backup takes config.yaml's own bits.
            let mode = (try manager.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber)
                .map { mode_t($0.uint16Value) }
            try AtomicInstall.write(text, to: backup, mode: mode, exclusive: true)
        }
        // Names carry local time, so the copy just made can sort before older ones.
        for old in copies.filter({ $0 != backup.lastPathComponent }).sorted().dropLast(4) {
            do {
                try manager.removeItem(at: directory.appendingPathComponent(old))
            } catch {
                let reason = error.englishDescription
                AppLogger.collect.warning(
                    "ConfigService: kept an old config backup: \(reason, privacy: .private)")
            }
        }
        return backup
    }

    /// `data` with the webhook URL taken out: the `url` line of the top-level `notify` block
    /// reads `url: ""` followed by a comment that names the host only, and any other place the
    /// same URL text appears (a comment, a second key) becomes `<removed>`. Other web
    /// addresses become `<removed>`; the rest is byte for byte as it was. A file with no URL, or
    /// that is not UTF-8, comes back unchanged.
    /// A restored copy therefore has no usable webhook until the URL is entered again.
    static func scrubbedForBackup(_ data: Data) -> Data {
        guard let text = String(data: data, encoding: .utf8) else { return data }
        // Any other webhook URL the file carries (an old one in a comment, a second block).
        var swept = removingWebhookURLs(text)
        // The webhook and the timestamp authority: either URL can carry a token.
        if let root = try? ConfigLoader.rawMapping(fromYAML: text) {
            for (section, key) in [("notify", "url"), ("output", "timestamp_authority")] {
                guard let url = (ConfigLoader.rawValue(at: [section, key], in: root) as? String)?
                    .trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty else { continue }
                swept = removingURL(url, at: section, key, from: swept)
            }
        }
        // Last: the two settings above are looked for as typed. The comment 2.10 to 2.12 wrote
        // names only the host, and stays (`removingWebhookURLs`).
        swept = swept.replacingOccurrences(
            of: #"https?://(?![^/\s"'@?#]+/…\)(?:\s|$))[^\s"]*[^\s"',\]}]"#, with: "<removed>",
            options: [.regularExpression, .caseInsensitive])
        return swept == text ? data : Data(swept.utf8)
    }

    /// Every incoming-webhook URL `LogRedactor` recognises, replaced with `<removed>`, except the
    /// `https://<host>/…` that 2.10 to 2.12 wrote in the removed-from-this-copy comment, which
    /// names only the host: a scrubbed copy scrubs to the same bytes.
    private static func removingWebhookURLs(_ text: String) -> String {
        LogRedactor.webhookURLPatterns.reduce(text) { current, pattern in
            guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive)
            else { return current }
            let out = NSMutableString(string: current)
            let matches = regex.matches(in: current, range: NSRange(location: 0, length: out.length))
            for match in matches.reversed() {
                let found = out.substring(with: match.range)
                guard found.range(of: #"^https?://[^/]+/…\)?$"#, options: .regularExpression)
                    == nil else { continue }
                out.replaceCharacters(in: match.range, with: "<removed>")
            }
            return out as String
        }
    }

    /// `<section>.<key>`'s line written as `<key>: ""` with a comment naming only the host, and
    /// any other copy of that text replaced with `<removed>`.
    private static func removingURL(
        _ url: String, at section: String, _ key: String, from text: String
    ) -> String {
        // Only a web address is hunted through the rest of the file: `url: "none"` must not
        // remove every "none". The host is written without a scheme, so no pattern matches it.
        let webHost = URL(string: url).flatMap { parsed in
            ["http", "https"].contains(parsed.scheme?.lowercased() ?? "") ? parsed.host : nil
        }
        let host = webHost ?? "its host"
        var inSection = false
        var lines: [String] = []
        for line in text.components(separatedBy: "\n") {
            let first = line.first
            if first != nil, first != " ", first != "\t", first != "#", first != "\r" {
                inSection = line.hasPrefix(section + ":")
            }
            let body = line.drop { $0 == " " || $0 == "\t" }
            guard inSection, body.count < line.count, body.hasPrefix(key),
                  body.dropFirst(key.count).drop(while: { $0 == " " }).first == ":" else {
                lines.append(webHost == nil ? line
                    : RedactionScan.replacing(url, in: line, with: "<removed>"))
                continue
            }
            let indent = String(line.prefix(line.count - body.count))
            let ending = line.hasSuffix("\r") ? "\r" : ""
            lines.append("\(indent)\(key): \"\"\(ending)")
            lines.append(
                "\(indent)# \(section).\(key) removed from this copy (was \(host))\(ending)")
        }
        return lines.joined(separator: "\n")
    }

    /// What `scrubbedForBackup` took out of the copy at `backup`, worded for a note: the webhook
    /// URL and the timestamp authority address. Empty when neither was there.
    static func backupOmissions(_ backup: URL) -> [String] {
        omittedKeys(inCopyAt: backup).map {
            $0 == "notify.url" ? L("webhook URL") : L("timestamp authority address")
        }
    }

    /// The `<section>.<key>` names `scrubbedForBackup` removed from the copy at `backup`: a key
    /// written on its own line carries the comment, and one inside `{…}` or in quotes has its
    /// address replaced in place, so the value reads `<removed>`. A block that was not read whole
    /// has the word on one of its lines that is not a comment.
    static func omittedKeys(inCopyAt backup: URL) -> [String] {
        omittedKeys(in: (try? ConfigLoader.readText(at: backup, followSymlinks: false)) ?? "")
    }

    static func omittedKeys(in text: String) -> [String] {
        let root = try? ConfigLoader.rawMapping(fromYAML: text)
        let document = try? YAMLCodec.decode(text)
        return ["notify.url", "output.timestamp_authority"].filter { name in
            if text.contains("# \(name) removed from this copy") { return true }
            let path = name.split(separator: ".").map(String.init)
            if let document, let held = heldBlocks([path[0]], in: document).first {
                let lines = document.originalText.components(separatedBy: .newlines)
                let own = YAMLCodec.sections(in: lines).filter { $0.name == path[0] }
                    .flatMap { Array($0.lines) } + (held.tabLine.map { [$0 - 1] } ?? [])
                if own.contains(where: {
                    lines[$0].contains("<removed>")
                        && !lines[$0].trimmingCharacters(in: .whitespaces).hasPrefix("#")
                }) { return true }
            }
            let value = root.flatMap { ConfigLoader.rawValue(at: path, in: $0) as? String }
            return value?.trimmingCharacters(in: .whitespacesAndNewlines) == "<removed>"
        }
    }

    /// `<prefix><yyyyMMdd-HHmmss>` names in `directory`; nothing else that shares the prefix.
    private static func backupNames(in directory: URL, prefix: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).filter {
            isBackupName($0, prefix: prefix)
        }
    }

    /// `<prefix><yyyyMMdd-HHmmss>` exactly: a copy `backUp` wrote (prefix `<file>.bak-`).
    static func isBackupName(_ name: String, prefix: String = "config.yaml.bak-") -> Bool {
        guard name.hasPrefix(prefix) else { return false }
        let stamp = Array(name.dropFirst(prefix.count))
        return stamp.count == 15 && stamp.enumerated().allSatisfy {
            $0.offset == 8 ? $0.element == "-" : "0123456789".contains($0.element)
        }
    }

    static func configURL(for profile: String, workspaceRoot: URL? = nil) throws -> URL {
        // ProfileName.pathComponent is the path-traversal control: it encodes `/`, and the
        // leading `.` of `.` and `..`, so the name is always one folder under the root.
        guard let id = WorkspaceID(profile) else {
            throw ConfigError.invalidProfile(profile)
        }

        let root = (workspaceRoot ?? ProfileService.workspacesRoot())
            .resolvingSymlinksInPath()
            .standardizedFileURL
        let workspace = WorkspacePaths.workspaceURL(for: id, under: root).standardizedFileURL
        let config = workspace
            .appendingPathComponent("config.yaml", isDirectory: false)
            .standardizedFileURL

        return config
    }

    /// A link at the workspace folder is read through everywhere on purpose (a moved or synced
    /// folder works), but under a shared folder it is also a way for a peer to aim a save, a copy
    /// or a rewrite at another folder on this Mac: `O_NOFOLLOW` covers only config.yaml's own
    /// name. The parent decides whether the storage is shared, since a planted link leads to a
    /// local folder.
    static func rejectLinkedWorkspaceFolder(
        _ config: URL, isSharedStorage: (URL) -> Bool = { CloudStorage.isSharedStorage($0) }
    ) throws {
        let folder = config.deletingLastPathComponent()
        guard FileManager.isLink(folder),
              isSharedStorage(folder.deletingLastPathComponent()) else { return }
        throw ConfigError.symlinkDestination(folder)
    }

    /// A save refuses a workspaces folder whose path goes through a symbolic link that sits in,
    /// or leads to, shared or synced storage. `configURL` resolves the root before
    /// `rejectLinkedWorkspaceFolder` sees the path, so a root reached through a link would read
    /// as the plain local folder it leads to. The path is walked a component at a time as the
    /// kernel resolves it (`LinkWalk`), in the root's own path and in the text of each link met.
    /// Each link is judged by the folder that holds it (`provider(for:)` resolves links, so a
    /// link's own path would read as where it leads) and by the folder it leads to. A real
    /// folder, on shared storage or not, saves; so does a link or a chain of links on a local
    /// disk, and a real folder reached through a local link (`/var` is one). A chain the kernel
    /// cannot follow (a loop, or more than 32 links) has no end to judge: the save fails on it
    /// with the system's own error, and every link met before that point is still judged.
    static func rejectLinkedWorkspacesFolder(
        for operation: String, under root: URL? = nil,
        isSharedStorage: (URL) -> Bool = { sharedForLinkRefusal($0) }
    ) throws {
        let stored = root ?? ProfileService.workspacesRoot()
        guard let end = linkedWorkspacesFolderEnd(under: stored, isSharedStorage: isSharedStorage)
        else { return }
        AppLogger.event(.collect, .error,
            "\(operation) refused: the workspaces folder is reached through a link that sits in or "
            + "leads to shared storage")
        throw ConfigError.linkedWorkspacesFolder(link: stored.standardizedFileURL, target: end)
    }

    /// Where `root` leads when its path goes through a link in, or to, shared storage; nil when it
    /// does not. No log: a caller that only warns, or asks often, uses this.
    static func linkedWorkspacesFolderEnd(
        under root: URL, isSharedStorage: (URL) -> Bool = { sharedForLinkRefusal($0) }
    ) -> URL? {
        let walk = LinkWalk(root.path)
        guard walk.links.contains(where: {
            isSharedStorage($0.parent) || ($0.lead.map(isSharedStorage) ?? false)
        }) else { return nil }
        return walk.end
    }

    /// `rejectLinkedWorkspacesFolder` for a writer that has the file's URL and not the root: when
    /// `config` is a workspace's own config.yaml the app's workspaces folder is judged; a file
    /// anywhere else (`scaffold --out`) has no workspaces folder.
    static func rejectLinkedWorkspacesFolder(
        forWriteTo config: URL, operation: String,
        isSharedStorage: (URL) -> Bool = { sharedForLinkRefusal($0) }
    ) throws {
        guard SharedConfigPin.profile(forConfigAt: config) != nil else { return }
        try rejectLinkedWorkspacesFolder(for: operation, isSharedStorage: isSharedStorage)
    }

    /// A folder path resolved the way the kernel does, one component at a time: `..` goes to the
    /// parent of the folder reached so far (after a link, the parent of the folder the link
    /// leads to), and a link's text is resolved from the folder that holds the link.
    struct LinkWalk {
        /// Links followed before the kernel gives up (ELOOP).
        static let maxLinks = 32

        /// A link met on the way.
        struct Link {
            /// The folder that holds it, resolved.
            let parent: URL
            /// The folder its text leads to, once every link in that text is resolved; nil when
            /// the walk stopped inside it.
            var lead: URL?
        }

        /// Where the path leads, links resolved; a name that does not exist is kept as written.
        let end: URL
        /// The links met, in the order met.
        let links: [Link]
        /// False when the walk stopped at `maxLinks` links (a loop, or too long a chain).
        let finished: Bool

        private enum Step {
            case name(String)
            /// The text of link `n` is used up: the folder reached is where it leads.
            case leave(Int)
        }

        init(_ path: String) {
            var pending = path.split(separator: "/").reversed().map { Step.name(String($0)) }
            var resolved: [String] = []
            var links: [Link] = []
            var finished = true
            walk: while let step = pending.popLast() {
                switch step {
                case .leave(let index): links[index].lead = Self.folder(resolved)
                case .name("."): continue
                case .name(".."): _ = resolved.popLast()
                case .name(let name):
                    // Not a link, a missing name, or a folder the kernel cannot search either: a
                    // plain name.
                    guard let text = try? FileManager.default.destinationOfSymbolicLink(
                        atPath: "/" + (resolved + [name]).joined(separator: "/"))
                    else { resolved.append(name); continue }
                    guard links.count < Self.maxLinks else { finished = false; break walk }
                    links.append(Link(parent: Self.folder(resolved)))
                    pending.append(.leave(links.count - 1))
                    if text.hasPrefix("/") { resolved = [] }
                    let parts = text.split(separator: "/").reversed().map { Step.name(String($0)) }
                    pending.append(contentsOf: parts)
                }
            }
            self.end = Self.folder(resolved)
            self.links = links
            self.finished = finished
        }

        private static func folder(_ names: [String]) -> URL {
            URL(fileURLWithPath: "/" + names.joined(separator: "/"), isDirectory: true)
        }
    }

    /// Whether the workspaces-folder refusal counts `url` as shared or synced storage: the same
    /// answer as `CloudStorage.isSharedStorage`, except that a path under the mounted-volumes
    /// folder is shared only when its volume is not local, so a link to a folder on an external
    /// disk is a link on a local disk. A share, or a volume that does not answer, still counts.
    static func sharedForLinkRefusal(
        _ url: URL, volumeIsLocal: @Sendable (URL) -> Bool? = CloudStorage.isOnLocalVolume
    ) -> Bool {
        CloudStorage.isSharedStorage(url, volumeIsLocal: volumeIsLocal, probesMountedVolumes: true)
    }

    /// A path for a message: `~` for home, control characters out (a link's destination is
    /// text a person did not type). Shown whole, since the message asks them to choose the
    /// folder it names; `(truncated)` when `fullDisplayText` cut it at its limit.
    private static func shownPath(_ url: URL) -> String {
        // Cut before `~` is applied: `abbreviatingWithTildeInPath` itself stops at 1024 characters.
        let shown = ConfigSchema.fullDisplayText(url.path)
        let text = (shown.text as NSString).abbreviatingWithTildeInPath
        return shown.truncated ? L("\(text) (truncated)") : text
    }

    private static func rejectSymlinkDestination(_ url: URL) throws {
        // Use lstat (attributesOfItem) rather than URL.resourceValues so the check
        // is reliable on a freshly constructed URL — same fix as DiagnosticBundleService.
        // Returns nil for non-existent paths, so no separate fileExists guard needed;
        // dangling symlinks (exist as links but target absent) are also caught.
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        if (attributes?[.type] as? FileAttributeType) == .typeSymbolicLink {
            throw ConfigError.symlinkDestination(url)
        }
    }

    private static func rejectCredentialKeys(in value: YAMLCodec.YAMLValue) throws {
        try walkCredentialKeys(in: value, path: [])
    }

    private static func walkCredentialKeys(in value: YAMLCodec.YAMLValue, path: [String]) throws {
        switch value {
        case .scalar:
            return
        case .sequence(let values):
            for item in values {
                try walkCredentialKeys(in: item, path: path)
            }
        case .mapping(let mapping):
            for entry in mapping.entries {
                let key = entry.key.lowercased()
                if key.contains("client_secret")
                    || key.contains("password")
                    || key.contains("api_key") {
                    throw ConfigError.credentialKey((path + [entry.key]).joined(separator: "."))
                }
                try walkCredentialKeys(in: entry.value, path: path + [entry.key])
            }
        }
    }

    private static func state(from document: YAMLCodec.YAMLDocument) -> ConfigState {
        // A value the app could not read shows as its default, not as the piece the reader took.
        let root = readableRoot(of: document)
        var state = ConfigState.defaultState
        state.securityAgents = sequenceMappings(root, "security_agents").map {
            ConfigSecurityAgent(
                name: string($0, "name"),
                column: string($0, "column"),
                connectedValue: string($0, "connected_value"),
                source: ConfigEntryAsRead(mapping: $0)
            )
        }

        state.customEAs = sequenceMappings(root, "custom_eas").map {
            ConfigCustomEA(
                name: string($0, "name"),
                column: string($0, "column"),
                type: string($0, "type", fallback: "text"),
                trueValue: string($0, "true_value"),
                warningThreshold: string($0, "warning_threshold"),
                criticalThreshold: string($0, "critical_threshold"),
                currentVersions: stringSequence($0, "current_versions"),
                warningDays: string($0, "warning_days"),
                source: ConfigEntryAsRead(mapping: $0)
            )
        }

        if let thresholds = root.value(for: "thresholds")?.mapping {
            state.staleDeviceDays = string(thresholds, "stale_device_days", fallback: state.staleDeviceDays)
            state.checkinOverdueDays = string(thresholds, "checkin_overdue_days", fallback: state.checkinOverdueDays)
            state.warningDiskPercent = string(
                thresholds,
                "warning_disk_percent",
                fallback: state.warningDiskPercent
            )
            state.criticalDiskPercent = string(
                thresholds,
                "critical_disk_percent",
                fallback: state.criticalDiskPercent
            )
            state.certWarningDays = string(thresholds, "cert_warning_days", fallback: state.certWarningDays)
            state.profileErrorWarning = string(thresholds, "profile_error_warning", fallback: state.profileErrorWarning)
            state.deploymentFailureWarningPercent = string(
                thresholds, "deployment_failure_warning_percent",
                fallback: state.deploymentFailureWarningPercent)
            state.deploymentFailureCriticalPercent = string(
                thresholds, "deployment_failure_critical_percent",
                fallback: state.deploymentFailureCriticalPercent)
            state.staleBasis = staleBasisSetting(thresholds).resolved
            state.contactGapDays = string(
                thresholds, "contact_gap_days", fallback: state.contactGapDays)
        }

        if let compliance = root.value(for: "compliance")?.mapping {
            state.complianceEnabled = compliance.value(for: "enabled")?.boolValue ?? state.complianceEnabled
            state.baselineLabel = string(compliance, "baseline_label", fallback: state.baselineLabel)
            state.failuresCountColumn = string(compliance, "failures_count_column")
            state.failuresListColumn = string(compliance, "failures_list_column")
        }

        if let platform = root.value(for: "platform")?.mapping {
            state.complianceBenchmarks = stringSequence(platform, "compliance_benchmarks")
        }

        if let output = root.value(for: "output")?.mapping {
            state.outputDir = string(output, "output_dir", fallback: state.outputDir)
            state.archiveDir = string(output, "archive_dir", fallback: state.archiveDir)
            state.timestampOutputs = output.value(for: "timestamp_outputs")?.boolValue ?? state.timestampOutputs
            state.archiveEnabled = output.value(for: "archive_enabled")?.boolValue ?? state.archiveEnabled
            state.keepLatestRuns = string(output, "keep_latest_runs", fallback: state.keepLatestRuns)
            state.filePrefix = string(output, "file_prefix")
            state.latestCopy = output.value(for: "latest_copy")?.boolValue ?? false
        }

        if let jamfCLI = root.value(for: "jamf_cli")?.mapping {
            state.jamfCLIUseCachedData =
                jamfCLI.value(for: "use_cached_data")?.boolValue ?? state.jamfCLIUseCachedData
            state.jamfCLIRequireManifest =
                jamfCLI.value(for: "require_manifest")?.boolValue ?? state.jamfCLIRequireManifest
        }

        state.excludeUnmanaged =
            root.value(for: "devices")?.mapping?.value(for: "exclude_unmanaged")?.boolValue ?? false

        if let branding = root.value(for: "branding")?.mapping {
            state.orgName = string(branding, "org_name")
            state.logoPath = string(branding, "logo_path")
            state.accentColor = string(branding, "accent_color", fallback: state.accentColor)
        }

        return state
    }

    static func apply(state: ConfigState, to document: inout YAMLCodec.YAMLDocument) {
        var root = document.root.mapping ?? .init(entries: [])

        root.set("security_agents", value: .sequence(state.securityAgents.map { agent in
            var entry = agent.source.mapping
            entry.set("name", value: scalar(agent.name))
            entry.set("column", value: scalar(agent.column))
            entry.set("connected_value", value: scalar(agent.connectedValue))
            return .mapping(entry)
        }))

        root.set("custom_eas", value: .sequence(state.customEAs.map(customEAValue)))

        var thresholds = root.value(for: "thresholds")?.mapping ?? .init(entries: [])
        setWholeNumbers(state, in: "thresholds", to: &thresholds)
        applyStaleBasis(state.staleBasis, to: &thresholds)
        applyContactGapDays(state, to: &thresholds)
        root.set("thresholds", value: .mapping(thresholds))

        var compliance = root.value(for: "compliance")?.mapping ?? .init(entries: [])
        compliance.set("enabled", value: .scalar(.bool(state.complianceEnabled)))
        if state.baselineLabel.trimmingCharacters(in: .whitespaces).isEmpty {
            compliance.entries.removeAll { $0.key == "baseline_label" }
        } else {
            compliance.set("baseline_label", value: scalar(state.baselineLabel))
        }
        compliance.set("failures_count_column", value: scalar(state.failuresCountColumn))
        compliance.set("failures_list_column", value: scalar(state.failuresListColumn))
        root.set("compliance", value: .mapping(compliance))

        var platform = root.value(for: "platform")?.mapping ?? .init(entries: [])
        platform.set("compliance_benchmarks", value: .sequence(state.complianceBenchmarks.map { scalar($0) }))
        root.set("platform", value: .mapping(platform))

        var output = root.value(for: "output")?.mapping ?? .init(entries: [])
        let defaults = ConfigState.defaultState
        setFolder("output_dir", state.outputDir, default: defaults.outputDir, in: &output)
        setFolder("archive_dir", state.archiveDir, default: defaults.archiveDir, in: &output)
        output.set("timestamp_outputs", value: .scalar(.bool(state.timestampOutputs)))
        output.set("archive_enabled", value: .scalar(.bool(state.archiveEnabled)))
        setWholeNumbers(state, in: "output", to: &output)
        setFilePrefix(state.filePrefix, in: &output)
        // A key the file never had stays absent while the switch is off, so a hand-edited file
        // does not gain a line it did not ask for.
        if state.latestCopy || output.value(for: "latest_copy") != nil {
            output.set("latest_copy", value: .scalar(.bool(state.latestCopy)))
        }
        root.set("output", value: .mapping(output))

        var jamfCLI = root.value(for: "jamf_cli")?.mapping ?? .init(entries: [])
        jamfCLI.set("use_cached_data", value: .scalar(.bool(state.jamfCLIUseCachedData)))
        jamfCLI.set("require_manifest", value: .scalar(.bool(state.jamfCLIRequireManifest)))
        root.set("jamf_cli", value: .mapping(jamfCLI))

        var branding = root.value(for: "branding")?.mapping ?? .init(entries: [])
        branding.set("org_name", value: scalar(state.orgName))
        branding.set("logo_path", value: scalar(state.logoPath))
        branding.set("accent_color", value: scalar(state.accentColor))
        root.set("branding", value: .mapping(branding))

        applyExcludeUnmanaged(state.excludeUnmanaged, to: &root)

        document.root = .mapping(root)
    }

    /// Writes `devices.exclude_unmanaged` only when it differs from what the file reads as, and
    /// removes it (and `devices:` when nothing else is in it) when it goes back to the default,
    /// so on-then-off leaves the file as it was and a config that never set it stays without it.
    private static func applyExcludeUnmanaged(
        _ on: Bool, to root: inout YAMLCodec.YAMLMapping
    ) {
        if let typed = root.value(for: "devices"), typed.mapping == nil,
           typed != .scalar(.null) { return }   // typed as something else: left as typed
        var devices = root.value(for: "devices")?.mapping ?? .init(entries: [])
        let current = devices.value(for: "exclude_unmanaged")?.boolValue ?? false
        guard on != current else { return }
        if on {
            devices.set("exclude_unmanaged", value: .scalar(.bool(true)))
            root.set("devices", value: .mapping(devices))
            return
        }
        devices.entries.removeAll { $0.key == "exclude_unmanaged" }
        if devices.entries.isEmpty {
            root.entries.removeAll { $0.key == "devices" }
        } else {
            root.set("devices", value: .mapping(devices))
        }
    }

    /// A blank prefix removes `file_prefix` (the default, `jamf`, applies); `jamf` is written
    /// only where the file already sets the key, so a save adds nothing the user did not type.
    private static func setFilePrefix(_ value: String, in output: inout YAMLCodec.YAMLMapping) {
        let typed = value.trimmingCharacters(in: .whitespaces)
        if typed.isEmpty {
            output.entries.removeAll { $0.key == "file_prefix" }
        } else if output.value(for: "file_prefix") != nil
                    || typed != ExportNaming.defaultFilePrefix {
            output.set("file_prefix", value: scalar(typed))
        }
    }

    /// Writes a pinned folder key only when the file already sets it or the value is not the
    /// default: a key the file never had would read as a changed folder in `SharedConfigPin`.
    private static func setFolder(
        _ key: String, _ value: String, default fallback: String,
        in output: inout YAMLCodec.YAMLMapping
    ) {
        let isDefault = value.trimmingCharacters(in: .whitespaces)
            == fallback.trimmingCharacters(in: .whitespaces)
        guard output.value(for: key) != nil || !isDefault else { return }
        output.set(key, value: scalar(value))
    }

    /// What `thresholds.stale_basis` holds: a date, a list of dates, or nothing the app reads.
    private static func staleBasisSetting(
        _ thresholds: YAMLCodec.YAMLMapping
    ) -> StaleBasisSetting {
        guard let value = thresholds.value(for: "stale_basis") else {
            return StaleBasisSetting(words: [])
        }
        if let items = value.sequence {
            return StaleBasisSetting(words: items.map { $0.stringValue ?? "" })
        }
        return value.stringValue.map { StaleBasisSetting(words: [$0]) }
            ?? StaleBasisSetting(words: [], wrongShape: true)
    }

    /// Writes `stale_basis` only when the choice differs from what the file already says, so
    /// a single word, an unknown word or a comment-free hand edit is left as typed, and the
    /// default is the absent key.
    private static func applyStaleBasis(
        _ basis: [StaleBasis], to thresholds: inout YAMLCodec.YAMLMapping
    ) {
        let chosen = StaleRule(days: 0, basis: basis).basis
        guard chosen != staleBasisSetting(thresholds).resolved else { return }
        if chosen == StaleBasis.default {
            thresholds.entries.removeAll { $0.key == "stale_basis" }
        } else {
            thresholds.set("stale_basis", value: .sequence(chosen.map { scalar($0.rawValue) }))
        }
    }

    /// Same rule as `applyStaleBasis`: an unchanged gap is left as typed.
    private static func applyContactGapDays(
        _ state: ConfigState, to thresholds: inout YAMLCodec.YAMLMapping
    ) {
        let typed = thresholds.value(for: "contact_gap_days")?.stringValue
            .flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        let current = typed.flatMap { ContactGap.dayRange.contains($0) ? $0 : nil }
            ?? ContactGap.defaultDays
        let chosen = state.contactGapDaysValue
        guard chosen != current else { return }
        if chosen == ContactGap.defaultDays {
            thresholds.entries.removeAll { $0.key == "contact_gap_days" }
        } else {
            thresholds.set("contact_gap_days", value: .scalar(.int(chosen)))
        }
    }

    /// The EA's values set on the entry as read. A key its type does not use, and an integer
    /// key left empty, are removed (every copy), so none of them is read.
    private static func customEAValue(_ ea: ConfigCustomEA) -> YAMLCodec.YAMLValue {
        var entry = ea.source.mapping
        entry.set("name", value: scalar(ea.name))
        entry.set("column", value: scalar(ea.column))
        entry.set("type", value: scalar(ea.type))
        let typed: [(key: String, value: YAMLCodec.YAMLValue?)] = [
            ("true_value", ea.type == "boolean" ? scalar(ea.trueValue) : nil),
            ("warning_threshold", ea.type == "percentage" ? optionalInt(ea.warningThreshold) : nil),
            ("critical_threshold",
             ea.type == "percentage" ? optionalInt(ea.criticalThreshold) : nil),
            ("current_versions",
             ea.type == "version" ? .sequence(ea.currentVersions.map { scalar($0) }) : nil),
            ("warning_days", ea.type == "date" ? optionalInt(ea.warningDays) : nil),
        ]
        for (key, value) in typed {
            if let value {
                entry.set(key, value: value)
            } else {
                entry.entries.removeAll { $0.key == key }
            }
        }
        return .mapping(entry)
    }

    private static func sequenceMappings(
        _ root: YAMLCodec.YAMLMapping,
        _ key: String
    ) -> [YAMLCodec.YAMLMapping] {
        root.value(for: key)?.sequence?.compactMap(\.mapping) ?? []
    }

    private static func string(
        _ mapping: YAMLCodec.YAMLMapping,
        _ key: String,
        fallback: String = ""
    ) -> String {
        mapping.value(for: key)?.stringValue ?? fallback
    }

    private static func stringSequence(_ mapping: YAMLCodec.YAMLMapping, _ key: String) -> [String] {
        mapping.value(for: key)?.sequence?.compactMap(\.stringValue) ?? []
    }

    private static func scalar(_ value: String) -> YAMLCodec.YAMLValue {
        .scalar(.string(value))
    }

    /// An integer-typed key's value ONLY when the string parses to an Int; nil (the key is
    /// left out) for an empty or non-numeric value rather than `key: ""` — the engine
    /// decoder types these as `Int?`, and an empty string fails its decode ("value has the
    /// wrong type"). Omitting lets the engine fall back to its default. (This is the
    /// recurring "Configuration file problem" banner after the EA walkthrough adopts a
    /// percentage EA with no threshold set.)
    private static func optionalInt(_ value: String) -> YAMLCodec.YAMLValue? {
        Int(value.trimmingCharacters(in: .whitespacesAndNewlines)).map { .scalar(.int($0)) }
    }

    /// The number fields the Config screen writes, which the engine reads as `Int?`: any other
    /// text there fails the decode of the whole config.yaml, on every Mac that shares it.
    static func wholeNumberFields(_ state: ConfigState) -> [(key: [String], value: String)] {
        [
            (["thresholds", "stale_device_days"], state.staleDeviceDays),
            (["thresholds", "checkin_overdue_days"], state.checkinOverdueDays),
            (["thresholds", "warning_disk_percent"], state.warningDiskPercent),
            (["thresholds", "critical_disk_percent"], state.criticalDiskPercent),
            (["thresholds", "cert_warning_days"], state.certWarningDays),
            (["thresholds", "profile_error_warning"], state.profileErrorWarning),
            (["thresholds", "deployment_failure_warning_percent"],
             state.deploymentFailureWarningPercent),
            (["thresholds", "deployment_failure_critical_percent"],
             state.deploymentFailureCriticalPercent),
            (["output", "keep_latest_runs"], state.keepLatestRuns),
        ]
    }

    /// The first number field the user typed that is neither blank nor a whole number. Text
    /// the file already holds there is not refused: it stays as typed, the engine uses the
    /// default for it and Config Doctor names it, so it cannot block saving another setting.
    /// `blocks`: the ones being written; a number typed over a held block is not.
    static func notAWholeNumber(
        in state: ConfigState, file root: YAMLCodec.YAMLValue? = nil, blocks: Set<String>? = nil
    ) -> ConfigError? {
        for (key, value) in wholeNumberFields(state) where blocks?.contains(key[0]) ?? true {
            guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  optionalInt(value) == nil,
                  value != fileText(key, in: root) else { continue }
            return .notAWholeNumber(key: key.joined(separator: "."), value: value)
        }
        guard blocks?.contains("custom_eas") ?? true else { return nil }
        // Text the file held in one of these was not read, so any here was typed on the screen.
        for (index, attribute) in state.customEAs.enumerated() {
            let numbers = switch attribute.type {
            case "percentage": [("warning_threshold", attribute.warningThreshold),
                                ("critical_threshold", attribute.criticalThreshold)]
            case "date": [("warning_days", attribute.warningDays)]
            default: [(String, String)]()
            }
            if let (key, value) = numbers.first(where: { !isBlankOrWholeNumber($0.1) }) {
                return .notAWholeNumber(key: "custom_eas[\(index)].\(key)", value: value)
            }
        }
        return nil
    }

    private static func fileText(_ key: [String], in root: YAMLCodec.YAMLValue?) -> String? {
        root?.mapping?.value(for: key[0])?.mapping?.value(for: key[1])?.stringValue
    }

    /// Writes `block`'s number fields: a whole number as a number, a blank field by removing
    /// the key (the engine's default applies), and any other text, which `save` has let through
    /// only when the file already held it, left as the file has it.
    private static func setWholeNumbers(
        _ state: ConfigState, in block: String, to mapping: inout YAMLCodec.YAMLMapping
    ) {
        for (key, value) in wholeNumberFields(state) where key[0] == block {
            if let number = optionalInt(value) {
                mapping.set(key[1], value: number)
            } else if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                mapping.entries.removeAll { $0.key == key[1] }
            }
        }
    }
}
