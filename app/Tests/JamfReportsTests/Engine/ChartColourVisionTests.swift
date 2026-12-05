import XCTest
@testable import JamfReports

/// Colours whose meaning is carried by colour alone must stay apart for readers with colour
/// vision deficiency. Each pair is simulated for protanopia, deuteranopia and tritanopia
/// (Machado, Oliveira and Fernandes 2009, severity 1, applied in linear RGB) and compared in
/// CIELAB; a difference under `minimumDelta` reads as the same colour.
final class ChartColourVisionTests: XCTestCase {

    /// ΔE76 between two simulated colours below which they are hard to tell apart.
    private let minimumDelta = 10.0

    private enum Vision: CaseIterable { case normal, protanopia, deuteranopia, tritanopia }

    private func matrix(_ vision: Vision) -> [[Double]]? {
        switch vision {
        case .normal: nil
        case .protanopia: [[0.152286, 1.052583, -0.204868], [0.114503, 0.786281, 0.099216],
                           [-0.003882, -0.048116, 1.051998]]
        case .deuteranopia: [[0.367322, 0.860646, -0.227968], [0.280085, 0.672501, 0.047413],
                             [-0.011820, 0.042940, 0.968881]]
        case .tritanopia: [[1.255528, -0.076749, -0.178779], [-0.078411, 0.930809, 0.147602],
                           [0.004733, 0.691367, 0.303900]]
        }
    }

    private func linear(_ hex: UInt32) -> [Double] {
        [(hex >> 16) & 0xFF, (hex >> 8) & 0xFF, hex & 0xFF].map { channel in
            let c = Double(channel) / 255
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
    }

    private func lab(_ rgb: [Double]) -> [Double] {
        let x = 0.4124 * rgb[0] + 0.3576 * rgb[1] + 0.1805 * rgb[2]
        let y = 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2]
        let z = 0.0193 * rgb[0] + 0.1192 * rgb[1] + 0.9505 * rgb[2]
        func f(_ t: Double) -> Double { t > 0.008856 ? cbrt(t) : 7.787 * t + 16 / 116 }
        let (fx, fy, fz) = (f(x / 0.95047), f(y), f(z / 1.08883))
        return [116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz)]
    }

    private func delta(_ a: UInt32, _ b: UInt32, _ vision: Vision) -> Double {
        func seen(_ hex: UInt32) -> [Double] {
            let rgb = linear(hex)
            guard let m = matrix(vision) else { return lab(rgb) }
            return lab(m.map { row in min(max(zip(row, rgb).map(*).reduce(0, +), 0), 1) })
        }
        let (p, q) = (seen(a), seen(b))
        return sqrt(zip(p, q).map { ($0 - $1) * ($0 - $1) }.reduce(0, +))
    }

    private func assertApart(_ a: UInt32, _ b: UInt32, _ name: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        for vision in Vision.allCases {
            XCTAssertGreaterThanOrEqual(
                delta(a, b, vision), minimumDelta,
                "\(name) look alike with \(vision)", file: file, line: line)
        }
    }

    /// The simulation itself: a colour is never apart from itself, and red and green, the
    /// pair red-green deficiency is named for, collapse for deuteranopia.
    func testTheSimulationSeesTheClassicConfusion() {
        XCTAssertEqual(delta(0x2A85EE, 0x2A85EE, .deuteranopia), 0, accuracy: 0.001)
        XCTAssertLessThan(delta(0xC0392B, 0x6E8B00, .deuteranopia),
                          delta(0xC0392B, 0x6E8B00, .normal) / 3)
    }

    /// The supervision donut has two slices told apart by colour alone.
    func testSupervisionPairStaysApart() {
        assertApart(0x3987E5, 0xD95926, "supervised and unsupervised")
    }

    /// Compliance bands sit side by side in every band chart and donut, and each band is named
    /// only by its colour and the legend, so every pair must stay apart.
    func testComplianceBandsStayApart() {
        // No Data's grey sits in every band legend, so it counts as a band here.
        let bands = ComplianceBandingService.Band.allCases
        for set in ChartColourSet.allCases {
            ChartPalette.$reportColourSet.withValue(set) {
                for (index, a) in bands.enumerated() {
                    for b in bands.dropFirst(index + 1) {
                        assertApart(ChartPalette.hex(forBand: a), ChartPalette.hex(forBand: b),
                                    "\(set) \(a) and \(b) bands")
                    }
                }
            }
        }
        // The colour-blind set is a little further apart than the floor.
        ChartPalette.$reportColourSet.withValue(.colourBlindSafe) {
            for (index, a) in bands.enumerated() {
                for b in bands.dropFirst(index + 1) {
                    for vision in Vision.allCases {
                        XCTAssertGreaterThanOrEqual(
                            delta(ChartPalette.hex(forBand: a), ChartPalette.hex(forBand: b), vision),
                            14, "colour-blind safe \(a) and \(b) with \(vision)")
                    }
                }
            }
        }
    }

    /// `charts.palette: colour_blind_safe`: every pair of its hues, on both schemes.
    func testColourBlindSafeHuesStayApartOnBothSchemes() {
        ChartPalette.$reportColourSet.withValue(.colourBlindSafe) {
            for scheme in [ChartPalette.Scheme.dark, .light] {
                let hues = (0..<ChartPalette.slotCount).map { ChartPalette.hex(slot: $0, scheme: scheme) }
                for (index, a) in hues.enumerated() {
                    for (offset, b) in hues.dropFirst(index + 1).enumerated() {
                        assertApart(a, b, "\(scheme) slots \(index) and \(index + offset + 1)")
                    }
                }
            }
        }
    }

    /// The Trends comparison chart's four line colours, in both colour sets and on both schemes.
    /// Each line also has its own point shape, so colour is not the only cue.
    func testComparedChartLinesStayApart() {
        for set in ChartColourSet.allCases {
            ChartPalette.$reportColourSet.withValue(set) {
                for scheme in [ChartPalette.Scheme.dark, .light] {
                    let hues = ComparedChartSelection.slots.map { ChartPalette.hex(slot: $0, scheme: scheme) }
                    for (index, a) in hues.enumerated() {
                        for (offset, b) in hues.dropFirst(index + 1).enumerated() {
                            assertApart(a, b, "\(set) \(scheme) lines \(index) and \(index + offset + 1)")
                        }
                    }
                }
            }
        }
    }

}
