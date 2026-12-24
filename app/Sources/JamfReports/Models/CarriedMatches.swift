import Foundation

/// Which figures a daily summary kept from an earlier run because this run did not measure
/// them: a match share it withheld (`ProtectSummaryFigures.Computers.matchWithheld`,
/// `SecurityCloudSummaryFigures`) or took from the older day because it landed no rows of that
/// kind, and the security score `filling(from:)` keeps when this run could not measure it or
/// one of its factors. A kept figure was measured earlier that day, so a drop rule may take the
/// day as its baseline, but it is not this run's figure: a rule on the current value skips it
/// (`AlertMetric.isCarried(in:)`). A name is stored only beside the figure it describes. Other
/// figures `filling(from:)` takes from the older day are not marked.
struct CarriedMatches: Codable, Sendable, Equatable {
    var protect = false
    var securityCloud = false
    var securityScore = false

    init(protect: Bool = false, securityCloud: Bool = false, securityScore: Bool = false) {
        self.protect = protect
        self.securityCloud = securityCloud
        self.securityScore = securityScore
    }

    /// A name this build does not know is ignored, and a missing or malformed one is false, each
    /// on its own, so a day written by a later build still reads and one odd value costs only its
    /// own mark.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        protect = ((try? container.decodeIfPresent(Bool.self, forKey: .protect)) ?? nil) ?? false
        securityCloud = ((try? container.decodeIfPresent(
            Bool.self, forKey: .securityCloud)) ?? nil) ?? false
        securityScore = ((try? container.decodeIfPresent(
            Bool.self, forKey: .securityScore)) ?? nil) ?? false
    }

    /// Only the figures the day holds can be marked; nil when none is.
    func holding(
        protect hasProtect: Bool, securityCloud hasSecurityCloud: Bool, securityScore hasScore: Bool
    ) -> CarriedMatches? {
        let kept = CarriedMatches(
            protect: protect && hasProtect, securityCloud: securityCloud && hasSecurityCloud,
            securityScore: securityScore && hasScore)
        return kept == CarriedMatches() ? nil : kept
    }
}
