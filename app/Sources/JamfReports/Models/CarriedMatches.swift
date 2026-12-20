import Foundation

/// Which match shares a daily summary kept from an earlier run because this run could not
/// measure them (`ProtectSummaryFigures.Computers.matchWithheld`, `SecurityCloudSummaryFigures`).
/// Only a withheld match is marked: a share that `filling(from:)` takes from an older day because
/// this run landed no rows of that kind brings the older day's mark and gets none of its own.
/// A kept share was measured earlier that day, so a drop rule may take the day as its baseline,
/// but it is not this run's figure: a rule on the current value skips it
/// (`AlertMetric.isCarried(in:)`). A name is stored only beside the share it describes.
struct CarriedMatches: Codable, Sendable, Equatable {
    var protect = false
    var securityCloud = false

    init(protect: Bool = false, securityCloud: Bool = false) {
        self.protect = protect
        self.securityCloud = securityCloud
    }

    /// A name this build does not know is ignored, and a missing or malformed one is false, each
    /// on its own, so a day written by a later build still reads and one odd value costs only its
    /// own mark.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        protect = ((try? container.decodeIfPresent(Bool.self, forKey: .protect)) ?? nil) ?? false
        securityCloud = ((try? container.decodeIfPresent(
            Bool.self, forKey: .securityCloud)) ?? nil) ?? false
    }

    /// Only the shares the day holds can be marked; nil when none is.
    func holding(
        protect hasProtect: Bool, securityCloud hasSecurityCloud: Bool
    ) -> CarriedMatches? {
        let kept = CarriedMatches(
            protect: protect && hasProtect, securityCloud: securityCloud && hasSecurityCloud)
        return kept.protect || kept.securityCloud ? kept : nil
    }
}
