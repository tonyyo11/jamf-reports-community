import Foundation

/// POSIX formats an interpolated number as the code wrote it: no separator in a port, year or exit code.
private let argumentLocale = Locale(identifier: "en_US_POSIX")

/// UI text in the app's language. Only the GUI reads a real table: tests and headless runs read one
/// that does not exist, and `Localization.english` does the same for text bound for reports and logs.
func L(_ value: String.LocalizationValue) -> String {
    let text = String(localized: value, table: Localization.activeTable, locale: argumentLocale)
    #if DEBUG
    if Localization.isPseudo, !Localization.isEnglishOnly { return "\u{27E6}\(text)\u{27E7}" }
    #endif
    return text
}

/// English text in the catalog, for a value code also compares, logs or stores. Show it with `LShown`.
func LK(_ value: String.LocalizationValue) -> String {
    String(localized: value, table: Localization.englishTable, locale: argumentLocale)
}

/// The app's language for a fixed English string that reached the view as a value.
func LShown(_ english: String) -> String {
    Bundle.main.localizedString(forKey: english, value: english, table: Localization.activeTable)
}

/// Keys for text that reaches `LShown` as a value; the compiler extracts them from this list.
private let shownKeys = [
    LK("CRITICAL"), LK("WARNING"), LK("INFO"), LK("OK"), LK("High"), LK("Medium"), LK("Low"),
    LK("Single profile"), LK("All profiles"), LK("Daily"), LK("Weekly"), LK("Weekdays"),
    LK("Monthly"), LK("Last full month"), LK("Last full quarter"), LK("Custom dates"), LK("All"),
    LK("Managed"), LK("Unmanaged"), LK("Stale"), LK("Devices"), LK("Name"), LK("Platform API"),
    LK("Other sources"), LK("Up"), LK("Down"), LK("Flat"), LK("Stable"), LK("Supervised"),
    LK("Unsupervised"), LK("Unknown"), LK("CSV folder"),
    // Compliance band names (`ComplianceBandingService.Band.label`), English in the workbook.
    LK("Pass"), LK("Med-Low"), LK("No Data"),
    // Patch version window outcomes (`VersionWindow.Outcome`), English in the reports.
    LK("Reached 90%"), LK("Already at 90%"), LK("Superseded before 90%"), LK("Not yet at 90%"),
    // Report templates: reports print these in English, so they stay English on the template.
    LK("Full Instance Report"),
    LK("Complete instance report with every available section — all sheets, all HTML sections, full detail."),
    LK("Jamf admins, MacAdmins, full-detail review"),
    LK("Executive"),
    LK("Summary for directors and CISOs: six figures with their change, what needs attention, and the fleet dashboard. No detail tables in the HTML report."),
    LK("Directors, VPs, CISOs"),
    LK("Operational"),
    LK("Daily NOC view for ops engineers: failures, patch queue, stale devices, check-in anomalies, and group hygiene."),
    LK("Mac ops engineers, NOC staff"),
    LK("Compliance"),
    LK("Auditor-grade deliverable: mSCP results, patch compliance bands, OS adoption, exception list, DDM status, and evidence appendix."),
    LK("Internal auditors, security teams, compliance officers"),
    LK("Asset Inventory"),
    LK("Asset view for asset managers: purchase-date cohorts and building/department breakdowns. The device inventory is in the workbook."),
    LK("Asset managers, finance teams, IT procurement"),
    LK("Security Posture"),
    LK("Security-engineer deep-dive: Protect alerts, mSCP findings, FileVault/SIP/Gatekeeper/Firewall health, and agent coverage."),
    LK("Security engineers, CISO staff"),
    LK("School (Jamf School)"),
    LK("Inventory, classes, users, profiles, and device status for Jamf School-managed iPads and Macs."),
    LK("K-12 IT, lab managers, education sysadmin"),
    LK("Custom — choose sheets"),
    LK("User-selected sheets only — choose exactly which sections to include."),
    LK("Custom reporting requirements"),
    // A fixed Needs-attention message (`ProBackup.unreadableChoiceMessage`): the log stores
    // English and the banner shows it through `LShown`. Messages with a name or count in them
    // have no fixed English to look up and stay English.
    LK("Jamf Pro backups are held back: config.yaml could not be read, so the backup choice is unknown. Repair the file, or run Config Doctor"),
    // `ConfigLoader.linkedDetail(hard:)`: the detail of a refused link inside a sentence that
    // says config.yaml could not be read. A key path from the decoder has no entry and shows as is.
    LK("the file has another hard link, so the app did not read it; replace it with a copy of the file that nothing else links to"),
    LK("the file is a link, so the app did not read it; replace the link with a copy of the file"),
]

extension Error {
    /// `localizedDescription` in English for the app's own errors, for a log line, a stored file
    /// or a webhook card. Foundation writes the text of its own errors in the process language,
    /// which no call can change, so those also carry `(domain code)`, which reads the same in
    /// every language and can be searched. A file error's sentence can name folders, so it
    /// follows `systemSentenceMarker`, where `DiagnosticRedactor` cuts it from shared text.
    var englishDescription: String {
        let text = Localization.english { localizedDescription }
        let error = self as NSError
        guard Localization.foundationErrorDomains.contains(error.domain) else { return text }
        let code = Localization.codes(of: error)
        guard Localization.fileErrorDomains.contains(error.domain) else { return "\(text) \(code)" }
        return "\(Localization.systemSentenceMarker) \(Localization.oneLine(text)) \(code)"
    }
}

enum Localization {
    static let englishTable = "EnglishSource"

    /// Error domains whose `localizedDescription` Foundation, Security or WebKit writes.
    static let foundationErrorDomains: Set<String> = [
        NSCocoaErrorDomain, NSPOSIXErrorDomain, NSURLErrorDomain, NSOSStatusErrorDomain,
        NSMachErrorDomain, "WKErrorDomain",
    ]

    /// The domains whose sentences are macOS's words about a file.
    static let fileErrorDomains: Set<String> = [NSCocoaErrorDomain, NSPOSIXErrorDomain]
    /// Stands before such a sentence in English text. Not "[macOS] ", which Jamf names start with.
    static let systemSentenceMarker = "[macOS error]"

    /// "(domain code)". Cocoa's plain "could not be read" and "could not be saved" say nothing
    /// more, so the error under one adds its own, which outlasts a sentence cut from shared text.
    static func codes(of error: NSError) -> String {
        var codes = "(\(error.domain) \(error.code))"
        if error.domain == NSCocoaErrorDomain,
           [NSFileReadUnknownError, NSFileWriteUnknownError].contains(error.code),
           let under = error.underlyingErrors.first.map({ $0 as NSError }) {
            codes += " (\(under.domain) \(under.code))"
        }
        return codes
    }

    /// `text` with its line breaks as spaces, so a rule that reads one line sees all of it.
    static func oneLine(_ text: String) -> String {
        text.components(separatedBy: .newlines).joined(separator: " ")
    }

    /// Set once by the GUI entry point, before any `L` call.
    nonisolated(unsafe) private static var appTable = englishTable

    /// True while building something that leaves the app (a report, a log line, a webhook card).
    @TaskLocal static var isEnglishOnly = false

    #if DEBUG
    /// Test seam: marks text that went through `L`, so a test can prove none reaches a report or log.
    @TaskLocal static var isPseudo = ProcessInfo.processInfo.environment["JRC_PSEUDO_L10N"] == "1"
    #endif

    static var activeTable: String { isEnglishOnly ? englishTable : appTable }

    static func useAppLanguage() {
        appTable = "Localizable"
    }

    /// The locale of the language `L` text is in: the app's language, English while building text
    /// that leaves the app. `Locale.current` is the system's, which can differ.
    static var languageLocale: Locale {
        languageLocale(table: activeTable, preferred: Bundle.main.preferredLocalizations.first)
    }

    /// English whenever the English table is read (reports, command-line and scheduled runs), so a
    /// list there never takes the joining word of the bundle's language.
    static func languageLocale(table: String, preferred: String?) -> Locale {
        Locale(identifier: table == englishTable ? "en" : (preferred ?? "en"))
    }

    /// A list joined with the app's own "and", inside an `L` sentence. `ListFormatter`'s default
    /// follows the system locale, which can differ from the language the sentence is in. Screen
    /// dates keep `Locale.current` (decision-log); a joined list carries words, so it follows `L`.
    static func joined(_ items: [String], locale: Locale? = nil) -> String {
        let joined = listFormatters.use((locale ?? languageLocale).identifier, make: { id in
            let formatter = ListFormatter()
            formatter.locale = Locale(identifier: id)
            return formatter
        }, { $0.string(from: items) })
        return joined ?? items.joined(separator: ", ")
    }

    /// `joined` with the language's "or", for a list of alternatives.
    static func joinedOr(_ items: [String], locale: Locale? = nil) -> String {
        items.formatted(.list(type: .or, width: .standard).locale(locale ?? languageLocale))
    }

    /// Items side by side with the language's own separator, for a list that "+2 more" or a
    /// dash follows. The catalog holds the separator ("a, b"; Japanese "a、b"): a narrow
    /// `ListFormatter` list says "and" in German, Spanish and Italian.
    static func joinedNarrow(_ items: [String]) -> String {
        items.joined(separator: L(", "))
    }

    /// True while the sentence's language is English: the language whose hand-built lists
    /// ("A, B or C") already read right, and whose text a report shares.
    static func speaksEnglish(_ locale: Locale? = nil) -> Bool {
        (locale ?? languageLocale).language.languageCode?.identifier == "en"
    }

    /// One formatter per language and style: a grid asks for one per row on every redraw, and
    /// building a formatter costs far more than formatting with it. The locale follows
    /// `isEnglishOnly`, so the key carries it and no formatter is ever mutated after it is built.
    /// `use` formats while the lock is held: Foundation documents `DateFormatter` and
    /// `NumberFormatter` as safe to call from several threads, and says nothing of
    /// `ListFormatter` or `RelativeDateTimeFormatter`, so one instance is never called twice at once.
    private final class FormatterCache<F: Formatter>: @unchecked Sendable {
        private let lock = NSLock()
        private var formatters: [String: F] = [:]

        func use<T>(_ key: String, make: (String) -> F, _ body: (F) -> T) -> T {
            lock.lock()
            defer { lock.unlock() }
            if let hit = formatters[key] { return body(hit) }
            let formatter = make(key)
            formatters[key] = formatter
            return body(formatter)
        }
    }

    private static let listFormatters = FormatterCache<ListFormatter>()
    private static let relativeFormatters = FormatterCache<RelativeDateTimeFormatter>()

    /// "2 days ago" or "yesterday" in the sentence's language, for a time inside an `L` sentence
    /// or a cell beside one.
    static func relative(
        _ date: Date, to now: Date = Date(), named: Bool = true, abbreviated: Bool = false
    ) -> String {
        let key = "\(languageLocale.identifier)|\(named)|\(abbreviated)"
        return relativeFormatters.use(key, make: { _ in
            let formatter = RelativeDateTimeFormatter()
            formatter.locale = languageLocale
            if named { formatter.dateTimeStyle = .named }
            if abbreviated { formatter.unitsStyle = .abbreviated }
            return formatter
        }, { $0.localizedString(for: date, relativeTo: now) })
    }

    /// A claim's age in the sentence's language; `ReportEngine.approximateAge` stays English for
    /// the log lines that use it.
    static func approximateAge(since date: Date, now: Date = Date()) -> String {
        relative(min(date, now), to: now, named: false)
    }

    static func approximateAge(until date: Date, now: Date = Date()) -> String {
        date.timeIntervalSince(now) < 60 ? L("shortly") : relative(date, to: now, named: false)
    }

    /// Runs `body` with `L` returning its English source, whatever the app's language.
    static func english<T>(_ body: () throws -> T) rethrows -> T {
        try $isEnglishOnly.withValue(true, operation: body)
    }

    static func english<T>(
        isolation: isolated (any Actor)? = #isolation,
        _ body: () async throws -> T
    ) async rethrows -> T {
        try await $isEnglishOnly.withValue(true, operation: body, isolation: isolation)
    }
}
