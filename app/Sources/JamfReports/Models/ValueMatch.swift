import Foundation

extension String {
    /// Whether this value holds `needle`, ignoring case, the same on every Mac. A value from
    /// jamf-cli or a config (a model name, a device type, a reported status) is matched this way;
    /// `localizedCaseInsensitiveContains` follows the Mac's region, and under Turkish "VISION_PRO"
    /// no longer holds "vision". Text a person types into a search box keeps the localized form.
    func containsValue(_ needle: String) -> Bool {
        range(of: needle, options: [.caseInsensitive]) != nil
    }

    /// `containsValue` for a configured value met in the data: i, I, ı and İ count as one, so
    /// "bağlı" holds in "BAĞLI" on every Mac. Not for a key or an identifier.
    func containsConfiguredValue(_ needle: String) -> Bool {
        foldingDotlessI.containsValue(needle.foldingDotlessI)
    }

    /// A configured value, or one from the data about to be compared with it: no space around
    /// it, the four i's as one, lowercase. Compare two of these, never the raw texts.
    var comparisonForm: String {
        trimmingCharacters(in: .whitespacesAndNewlines).foldingDotlessI.lowercased()
    }

    var foldingDotlessI: String {
        replacingOccurrences(of: "\u{131}", with: "i")
            .replacingOccurrences(of: "\u{130}", with: "i")
    }
}
