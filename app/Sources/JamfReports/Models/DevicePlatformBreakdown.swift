import Foundation

/// The Devices tile's bar: the fleet's devices by platform, Macs first. Built only when two or
/// more platforms have devices, since a bar of one colour says nothing the total does not.
struct DevicePlatformBreakdown: Equatable {
    struct Segment: Identifiable, Equatable {
        /// The summary's form-factor key, or "Mac" / "Mobile".
        let key: String
        let count: Int
        var id: String { key }

        /// The platforms the device list filters by for this segment; nil for Other, which
        /// reports none it can filter by. A form factor and an OS platform can differ, which
        /// the list's sentence explains.
        func platforms(school: Bool) -> Set<DevicePlatform>? {
            switch key {
            case "Mac": [.macOS]
            case "iPad": [.iPadOS]
            case "iPhone": [.iOS]
            case "Apple TV": [.tvOS]
            case "Vision Pro": [.visionOS]
            case "Mobile": DevicePlatform.mobile(school: school)
            default: nil
            }
        }

        /// Apple's product names are not translated.
        var label: String {
            switch key {
            case "Mac": L("Macs")
            case "Mobile": L("Mobile")
            case "Other": L("Other")
            default: key
            }
        }
    }

    /// Fixed order, so a platform keeps its colour whichever others are present.
    static let order = ["Mac", "iPad", "iPhone", "Apple TV", "Vision Pro", "Other", "Mobile"]

    let segments: [Segment]
    var total: Int { segments.reduce(0) { $0 + $1.count } }

    func share(of segment: Segment) -> Double { Double(segment.count) / Double(total) * 100 }

    /// "Macs 524, iPad 12", for VoiceOver.
    var spokenText: String {
        segments.map { "\($0.label) \($0.count)" }.joined(separator: ", ")
    }

    /// `formFactors` is the same summary's `mobileFormFactorCounts`. Where it is absent, or its
    /// counts do not add up to `mobile`, the mobile devices are one segment: the bar never shows
    /// a split that disagrees with the total above it.
    static func build(computers: Int, mobile: Int?, formFactors: [String: Int]?) -> Self? {
        var counts: [String: Int] = computers > 0 ? ["Mac": computers] : [:]
        let forms = (formFactors ?? [:]).filter { SummaryJSONParser.isDeviceCount($0.value) }
        if let mobile, mobile > 0 {
            let known = forms.filter { order.contains($0.key) && $0.key != "Mac" && $0.key != "Mobile" }
            if known.count == forms.count, known.values.reduce(0, +) == mobile {
                counts.merge(known) { $1 }
            } else {
                counts["Mobile"] = mobile
            }
        }
        let segments = order.compactMap { key in counts[key].map { Segment(key: key, count: $0) } }
        return segments.count >= 2 ? Self(segments: segments) : nil
    }
}
