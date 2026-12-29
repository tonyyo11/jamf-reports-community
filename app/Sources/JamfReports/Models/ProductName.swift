import Foundation

/// The product's name as people read it: a sentence on screen, a report title, a notification.
/// Every such use reads it here, so a rename is one value. What software keys on (the bundle and
/// package identifiers, the tick label, the workspace and log folders, defaults keys, the older
/// `jamf-reports` command name and the `jamf_report_` file names) keeps its own literal and is
/// not this name; `ProductNameScanTests` fails on a new literal use of the name outside this file.
enum ProductName {
    /// The name in prose and titles: "Welcome to Junco."
    static let display = "Junco"

    /// The name with no space, for a generator field or a document property.
    static let token = display.replacingOccurrences(of: " ", with: "")

    /// What the app sends as its User-Agent, on every request and with no version. An identifier
    /// on the wire, not the display name: a proxy rule may be keyed on it, so it is its own value.
    static let userAgent = "Junco"

    /// What Login Items may list the background item as, on a Mac that ran a version before 3.0:
    /// macOS keeps the name its record was made with.
    static let listedName = "JamfReports"

    /// The command's name. `jamf-reports`, its name before 3.0, works as before until 4.0.
    static let command = "junco"

    /// The program's file name before 3.0, which a command link made by an earlier version
    /// still carries. Not the display name either.
    static let formerExecutableName = "JamfReports"
}
