import Foundation

extension String {
    /// Whether this value holds `needle`, ignoring case, the same on every Mac. A value from
    /// jamf-cli or a config (a model name, a device type, a reported status) is matched this way;
    /// `localizedCaseInsensitiveContains` follows the Mac's region, and under Turkish "VISION_PRO"
    /// no longer holds "vision". Text a person types into a search box keeps the localized form.
    func containsValue(_ needle: String) -> Bool {
        range(of: needle, options: [.caseInsensitive]) != nil
    }
}
