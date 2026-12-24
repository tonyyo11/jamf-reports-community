import SwiftUI

/// Patch Notes & Progress design tokens applied on top of macOS Tahoe HIG dark mode.
///
/// PN&P brand bleeds in subtly: gold accent only on CTAs, active states, and key
/// callouts; IBM Plex Mono for tracked uppercase labels and stdout/code; Source Serif
/// for page H1s and KPI numbers. Body remains San Francisco.
enum Theme {

    // MARK: Colors

    enum Colors {
        // Brand
        static let gold        = Color(hex: 0xC9970A)
        static let goldBright  = Color(hex: 0xE8B614)
        static let goldDim     = Color(hex: 0x8E6B06)
        static let teal        = Color(hex: 0x2A6B6B)
        static let tealBright  = Color(hex: 0x4FAAAA)

        // Tahoe dark surfaces
        static let winBG       = Color(hex: 0x1D1D1F)
        static let winBG2      = Color(hex: 0x232326)
        static let winBG3      = Color(hex: 0x2A2A2E)
        static let codeBG      = Color(hex: 0x0E0F12)

        // Text
        static let fg          = Color(hex: 0xF2F2F7)
        static let fg2         = Color(hex: 0xD8D8DD)
        static let fgMuted     = Color(hex: 0x8E8E93)
        static let fgDisabled  = Color(hex: 0x8A8A90)

        // Hairlines
        static let hairline       = Color.white.opacity(0.07)
        static let hairlineStrong = Color.white.opacity(0.12)
        /// The edge of a field or an off switch, the only mark of where it is (3:1, WCAG 1.4.11).
        static let fieldBorder = Color.white.opacity(0.35)

        // Status
        static let danger      = Color(hex: 0xFF453A)
        static let dangerSoft  = Color(hex: 0xFFA39A)
        static let warn        = Color(hex: 0xFF9F0A)
        static let warnSoft    = Color(hex: 0xFFCE7A)
        static let ok          = Color(hex: 0x30D158)
        static let info        = Color(hex: 0x0A84FF)
    }

    // MARK: Typography

    enum Fonts {
        /// IBM Plex Mono — tracked uppercase labels, stdout, code, profile ids.
        ///
        /// `size` is the base size; the font scales with Dynamic Type relative
        /// to the text style closest to that size (see `monoTextStyle(for:)`),
        /// so callers get Larger Text support without changing the call.
        static func mono(_ size: CGFloat, weight: Font.Weight = .regular) -> Font {
            // Falls back to SF Mono if the bundled TTFs aren't registered yet.
            .custom("IBM Plex Mono", size: size, relativeTo: monoTextStyle(for: size))
                .weight(weight)
        }

        /// Maps a pinned point size to the Dynamic Type text style with the
        /// closest base size, so `mono(_:)` scales on an appropriate curve.
        static func monoTextStyle(for size: CGFloat) -> Font.TextStyle {
            switch size {
            case ..<10.5: .caption2
            case ..<12:   .caption
            case ..<13:   .callout
            case ..<15:   .body
            case ..<17:   .title3
            case ..<20:   .title2
            case ..<24:   .title
            default:      .largeTitle
            }
        }

        /// Source Serif 4 / Playfair Display — page H1s + numeric KPIs.
        /// macOS bundles New York which is a perfectly good serif fallback.
        static func serif(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
            .system(size: size, weight: weight, design: .serif)
        }

        /// Serif page title that follows Dynamic Type: `.largeTitle` is 26 pt on macOS at the
        /// default size, the old fixed page-title size.
        static func serifTitle(_ style: Font.TextStyle = .largeTitle) -> Font {
            .system(style, design: .serif, weight: .bold)
        }

        /// SF default body.
        static func body(_ size: CGFloat = 13, weight: Font.Weight = .regular) -> Font {
            .system(size: size, weight: weight)
        }
    }

    // MARK: Metrics

    enum Metrics {
        static let pagePadH: CGFloat = 28
        static let pagePadTop: CGFloat = 24
        static let pagePadBottom: CGFloat = 32
        static let cardRadius: CGFloat = 10
        static let largeCardRadius: CGFloat = 14
        static let buttonRadius: CGFloat = 6
        // Spacing, named by role. Only the Overview and Trends use these so far.
        static let sectionGap: CGFloat = 20
        static let sectionColumnGap: CGFloat = 12
        static let cardPad: CGFloat = 18
        static let cardContentGap: CGFloat = 14
        static let noticePad: CGFloat = 14
        static let placeholderCardPad: CGFloat = 24
        static let detailSectionGap: CGFloat = 16
        static let detailCardContentGap: CGFloat = 12
        static let detailTileGap: CGFloat = 12
        static let sidebarWidthExpanded: CGFloat = 232
        static let sidebarWidthCompact: CGFloat = 64
        /// Below this window width an expanded sidebar shows compact: at 1100 the expanded
        /// sidebar and page padding (232 + 56) still leave about 810 pt of page.
        static let sidebarAutoCompactBelow: CGFloat = 1100
        static let titlebarHeight: CGFloat = 38
    }
}

// MARK: - Color hex helper

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        let r = Double((hex >> 16) & 0xFF) / 255
        let g = Double((hex >>  8) & 0xFF) / 255
        let b = Double( hex        & 0xFF) / 255
        self.init(.sRGB, red: r, green: g, blue: b, opacity: opacity)
    }
}

// MARK: - Font registration

/// Register bundled TTF fonts on app launch. SwiftUI's `.custom("IBM Plex Mono", …)`
/// resolves correctly only when the TTFs are registered with Core Text.
enum FontRegistry {
    static func registerBundledFonts() {
        let names = [
            "IBMPlexMono-Regular",
            "IBMPlexMono-Medium",
            "IBMPlexMono-SemiBold",
            "IBMPlexMono-Bold",
        ]
        for name in names {
            guard let url = locateFont(named: name) else { continue }
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    /// Locate a font without going through `Bundle.module`. SwiftPM's auto-generated
    /// accessor expects the resource bundle at the .app root, which conflicts with
    /// macOS code-signing rules (no unsealed content outside `Contents/`). We ship
    /// fonts directly into `Contents/Resources/` and resolve via `Bundle.main`. The
    /// `Bundle.module` fallback is gated to DEBUG so accessing it never trips the
    /// fatalError on a packaged release build running on a clean Mac.
    private static func locateFont(named name: String) -> URL? {
        if let url = Bundle.main.url(forResource: name, withExtension: "ttf") {
            return url
        }
        #if DEBUG
        return Bundle.module.url(forResource: name, withExtension: "ttf")
        #else
        return nil
        #endif
    }
}
