import Foundation

/// The product's name as people read it: a sentence on screen, a report title, a notification.
/// Every such use reads it here, so a rename is one value. What software keys on (the bundle and
/// package identifiers, the tick label, the workspace and log folders, defaults keys, the
/// `jamf-reports` command and the `jamf_report_` file names) keeps its own literal and is not
/// this name; `ProductNameScanTests` fails on a new literal use of the name outside this file.
enum ProductName {
    /// The name in prose and titles: "Welcome to Jamf Reports."
    static let display = "Jamf Reports"

    /// The name with no space, for a generator field or a document property.
    static let token = display.replacingOccurrences(of: " ", with: "")

    /// What the app sends as its User-Agent. An identifier on the wire, not the display name: it
    /// stays as it is through 3.0 (the rename spec, Q3), so a rename
    /// of `display` does not change it.
    static let userAgent = "JamfReports"

    /// The program's file name before 3.0, which a command link made by an earlier version
    /// still carries. Not the display name either.
    static let formerExecutableName = "JamfReports"
}
