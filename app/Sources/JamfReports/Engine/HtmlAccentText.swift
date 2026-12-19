import Foundation

/// The report's accent as a text colour. `branding.accent_color` is chosen for fills and
/// borders; as text the default `#2D5EA2` reads 1.9:1 on the dark theme's cards and 2.6:1 on
/// its page, below AA. `text` moves the accent toward black (light theme) or white (dark theme)
/// until it clears a contrast ratio on every background the report puts text on, so a brand
/// colour keeps its hue and stays readable.
enum HtmlAccentText {
    /// The page, section and card backgrounds of each theme (`buildCSS`'s `--bg`, `--bg2`,
    /// `--card`).
    private static let lightBackgrounds: [UInt32] = [0xF5F7FA, 0xFFFFFF]
    private static let darkBackgrounds: [UInt32] = [0x1A1A2E, 0x16213E, 0x0F3460]

    /// WCAG 2 AA for body text, and the stronger ratio `prefers-contrast: more` asks for.
    static let aa = 4.5
    static let enhanced = 7.0

    /// `#RGB` or `#RRGGBB` as 0xRRGGBB; nil for anything else.
    static func rgb(ofHex hex: String) -> UInt32? {
        var digits = String(hex.dropFirst())
        guard hex.first == "#", [3, 6].contains(digits.count) else { return nil }
        if digits.count == 3 { digits = digits.map { "\($0)\($0)" }.joined() }
        return UInt32(digits, radix: 16)
    }

    /// The accent, `#RRGGBB`, at the least change from itself that reaches `minimum` on every
    /// background of the theme. An accent already readable comes back unchanged; one that
    /// cannot be parsed falls back to the default accent.
    static func text(accentHex: String, dark: Bool, minimum: Double) -> String {
        let accent = rgb(ofHex: accentHex) ?? 0x2D5EA2
        let backgrounds = dark ? darkBackgrounds : lightBackgrounds
        let target: UInt32 = dark ? 0xFFFFFF : 0x000000
        for step in 0...50 {
            let candidate = mix(accent, toward: target, fraction: Double(step) / 50)
            if backgrounds.allSatisfy({ ratio(candidate, $0) >= minimum }) {
                return String(format: "#%06X", candidate)
            }
        }
        return String(format: "#%06X", target)
    }

    static func ratio(_ a: UInt32, _ b: UInt32) -> Double {
        let (la, lb) = (luminance(a), luminance(b))
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    private static func luminance(_ rgb: UInt32) -> Double {
        func channel(_ shift: UInt32) -> Double {
            let value = Double((rgb >> shift) & 0xFF) / 255
            return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(16) + 0.7152 * channel(8) + 0.0722 * channel(0)
    }

    private static func mix(_ from: UInt32, toward to: UInt32, fraction: Double) -> UInt32 {
        func channel(_ shift: UInt32) -> UInt32 {
            let a = Double((from >> shift) & 0xFF)
            let b = Double((to >> shift) & 0xFF)
            return UInt32((a + (b - a) * fraction).rounded()) << shift
        }
        return channel(16) | channel(8) | channel(0)
    }
}
