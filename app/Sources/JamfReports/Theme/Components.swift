import SwiftUI

// MARK: - Kicker (mono uppercase eyebrow above titles)

struct Breadcrumb: Identifiable, Sendable {
    var id: String { label }
    let label: String
    var action: (@MainActor @Sendable () -> Void)? = nil
}

extension String {
    /// Upper case for the small caption styles. A word that starts lower case and has a capital
    /// inside ("mSCP", "macOS", "iPadOS") is a product name or acronym written that way on
    /// purpose; shouting it would turn "mSCP" into "MSCP".
    var screenCaps: String {
        split(separator: " ", omittingEmptySubsequences: false).map { word -> String in
            // "(mSCP)" and "mSCP:" are the same word; punctuation does not decide the case.
            let core = word.drop { !$0.isLetter && !$0.isNumber }
                .reversed().drop { !$0.isLetter && !$0.isNumber }.reversed()
            let keepsCase = core.first?.isLowercase == true && core.dropFirst().contains { $0.isUppercase }
            return keepsCase ? String(word) : String(word).localizedUppercase
        }.joined(separator: " ")
    }
}

struct Kicker: View {
    enum Tone { case muted, gold, teal, warn, danger }
    let text: String
    var tone: Tone = .muted
    var breadcrumbs: [Breadcrumb] = []
    /// False where the caption sits above a title that is the heading (`PageHeader`).
    var isHeading = true

    var body: some View {
        HStack(spacing: 4) {
            ForEach(breadcrumbs) { crumb in
                Button {
                    if let action = crumb.action {
                        Task { @MainActor in
                            action()
                        }
                    }
                } label: {
                    Text(crumb.label.screenCaps)
                        .font(Theme.Fonts.mono(10.5, weight: .semibold))
                        .tracking(1.5)
                        .foregroundStyle(color)
                        .opacity(crumb.action != nil ? 1 : 0.6)
                }
                .buttonStyle(.plain)
                .disabled(crumb.action == nil)

                Text("/")
                    .font(Theme.Fonts.mono(10, weight: .bold))
                    .foregroundStyle(Theme.Colors.hairlineStrong)
                    .accessibilityHidden(true)
            }

            Text(LShown(text).screenCaps)
                .font(Theme.Fonts.mono(10.5, weight: .semibold))
                .tracking(1.5)
                .foregroundStyle(color)
                .accessibilityAddTraits(isHeading ? .isHeader : [])
        }
    }

    private var color: Color {
        switch tone {
        case .muted: Theme.Colors.fgMuted
        case .gold:  Theme.Colors.goldBright
        case .teal:  Theme.Colors.tealBright
        case .warn:  Theme.Colors.warn
        case .danger: Theme.Colors.danger
        }
    }
}

// MARK: - Page header (kicker + serif H1 + subtitle)

struct PageHeader<Trailing: View>: View {
    let kicker: String
    var kickerTone: Kicker.Tone = .gold
    var breadcrumbs: [Breadcrumb] = []
    let title: String
    var subtitle: String?
    var lastModified: Date? = nil
    /// True when `trailing` is a `WrappingRow` of controls: they sit beside the title when
    /// they fit and under it, wrapping, when they do not. False keeps one row.
    var wrapsTrailing = false
    let trailing: Trailing

    init(
        kicker: String,
        kickerTone: Kicker.Tone = .gold,
        breadcrumbs: [Breadcrumb] = [],
        title: String,
        subtitle: String? = nil,
        lastModified: Date? = nil,
        wrapsTrailing: Bool = false,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.kicker = kicker
        self.kickerTone = kickerTone
        self.breadcrumbs = breadcrumbs
        self.title = title
        self.subtitle = subtitle
        self.lastModified = lastModified
        self.wrapsTrailing = wrapsTrailing
        self.trailing = trailing()
    }

    var body: some View {
        if wrapsTrailing {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .bottom) {
                    titleBlock
                    Spacer()
                    trailing
                }
                VStack(alignment: .leading, spacing: 12) {
                    titleBlock
                    trailing
                }
            }
        } else {
            HStack(alignment: .bottom) {
                titleBlock
                Spacer()
                trailing
            }
        }
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Kicker(text: effectiveKicker, tone: effectiveKickerTone, breadcrumbs: breadcrumbs,
                       isHeading: false)
                if let ageLabel = stalenessLabel {
                    Text("·")
                        .font(Theme.Fonts.mono(10.5, weight: .bold))
                        .foregroundStyle(Theme.Colors.hairlineStrong)
                        .accessibilityHidden(true)
                    Text(ageLabel.uppercased())
                        .font(Theme.Fonts.mono(10.5, weight: .semibold))
                        .tracking(1.5)
                        .foregroundStyle(
                            effectiveKickerTone == .gold
                                ? Theme.Colors.fgMuted : color(for: effectiveKickerTone))
                }
            }
            Text(title)
                .font(Theme.Fonts.serifTitle())
                .foregroundStyle(Theme.Colors.fg)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if let subtitle {
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(Theme.Colors.fgMuted)
            }
        }
    }

    private var effectiveKicker: String {
        kicker
    }

    private var effectiveKickerTone: Kicker.Tone {
        if let lastModified {
            let hours = Calendar.current.dateComponents([.hour], from: lastModified, to: Date()).hour ?? 0
            if hours >= 24 * 7 { return .danger }
            if hours >= 24 { return .warn }
        }
        return kickerTone
    }

    private var stalenessLabel: String? {
        guard let lastModified else { return nil }
        let calendar = Calendar.current
        let components = calendar.dateComponents([.day, .hour, .minute], from: lastModified, to: Date())

        if let days = components.day, days >= 1 {
            if effectiveKickerTone == .gold { return nil } // Only show if stale
            return (days == 1 ? L("Updated \(days) day ago") : L("Updated \(days) days ago"))
        }
        return nil
    }

    private func color(for tone: Kicker.Tone) -> Color {
        switch tone {
        case .muted: Theme.Colors.fgMuted
        case .gold:  Theme.Colors.goldBright
        case .teal:  Theme.Colors.tealBright
        case .warn:  Theme.Colors.warn
        case .danger: Theme.Colors.danger
        }
    }
}

extension PageHeader where Trailing == EmptyView {
    init(
        kicker: String,
        kickerTone: Kicker.Tone = .gold,
        breadcrumbs: [Breadcrumb] = [],
        title: String,
        subtitle: String? = nil,
        lastModified: Date? = nil
    ) {
        self.init(kicker: kicker, kickerTone: kickerTone, breadcrumbs: breadcrumbs, title: title,
                  subtitle: subtitle, lastModified: lastModified, wrapsTrailing: false) {
            EmptyView()
        }
    }
}

// MARK: - Card surface

struct Card<Content: View>: View {
    var padding: CGFloat = 18
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.Colors.winBG2)
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Metrics.cardRadius, style: .continuous)
                    .strokeBorder(Theme.Colors.hairlineStrong, lineWidth: 0.5)
            )
            .clipShape(RoundedRectangle(cornerRadius: Theme.Metrics.cardRadius, style: .continuous))
    }
}

/// Liquid-glass elevated pane — used for the gold "next-up" callout on Schedules.
/// Routes through the `appGlass` seam: real Liquid Glass on macOS 26+, the same
/// Material/solid fallback as before on macOS 14/15 and under Reduce Transparency.
struct GlassPane<Content: View>: View {
    var padding: CGFloat = 18
    var borderColor: Color = Theme.Colors.hairlineStrong
    /// Optional brand tint for the glass surface (used sparingly). Nil = neutral.
    var tint: Color? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .appGlass(
                in: .rect(cornerRadius: Theme.Metrics.largeCardRadius),
                tint: tint,
                border: borderColor
            )
    }
}

// MARK: - Pill / chip

struct Pill: View {
    enum Tone { case muted, gold, teal, warn, danger }
    let text: String
    var tone: Tone = .muted
    var icon: String? = nil

    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityDifferentiateWithoutColor) private var differentiate

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon).font(.system(size: 9, weight: .semibold))
                    .accessibilityHidden(true)
            } else if let glyph = StatusMark.glyph(for: tone, differentiateWithoutColor: differentiate) {
                // The text names the pill; the shape only stands in for its colour.
                Image(systemName: glyph).font(.system(size: 9, weight: .semibold))
                    .accessibilityHidden(true)
            }
            Text(LShown(text).screenCaps)
        }
        .font(Theme.Fonts.mono(10.5, weight: .semibold))
        .tracking(0.6)
        .foregroundStyle(fg)
        .padding(.vertical, 2)
        .padding(.horizontal, 8)
        .background(bg, in: Capsule())
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    /// A pill whose text is free (a profile name, a plan state) in a column of fixed width: the
    /// pill is cut at the column's edge, not drawn over its neighbour, and the hover names it.
    func truncatingWithHelp() -> some View {
        // The pill is `fixedSize`: without `minWidth` the frame grows to it and clips nothing.
        frame(minWidth: 0, maxWidth: .infinity, alignment: .leading).clipped().help(LShown(text))
    }

    private var bg: Color {
        let opacity = Self.backgroundOpacity(tone: tone, contrast: contrast)
        switch tone {
        case .muted:  return Color.white.opacity(opacity)
        case .gold:   return Theme.Colors.gold.opacity(opacity)
        case .teal:   return Theme.Colors.teal.opacity(opacity)
        case .warn:   return Theme.Colors.warn.opacity(opacity)
        case .danger: return Theme.Colors.danger.opacity(opacity)
        }
    }

    /// The fill's strength: stronger under Increase Contrast, so the pill's edge shows.
    static func backgroundOpacity(tone: Tone, contrast: ColorSchemeContrast) -> Double {
        let scale: (base: Double, increased: Double) = switch tone {
        case .muted:  (0.07, 0.12)
        case .gold:   (0.18, 0.30)
        case .teal:   (0.30, 0.46)
        case .warn:   (0.20, 0.34)
        case .danger: (0.20, 0.34)
        }
        return contrast == .increased ? scale.increased : scale.base
    }

    private var fg: Color {
        switch tone {
        case .muted:  Theme.Colors.fg2
        case .gold:   Theme.Colors.goldBright
        case .teal:   Color(hex: 0x6DC0C0)
        case .warn:   Theme.Colors.warnSoft
        case .danger: Theme.Colors.dangerSoft
        }
    }
}

// MARK: - Buttons

struct PNPButton: View {
    enum Style { case neutral, gold, ghost, danger }
    enum Size { case sm, md, lg }
    let title: String
    var icon: String? = nil
    var style: Style = .neutral
    var size: Size = .md
    /// Draws only the icon (a narrow row); the title stays the VoiceOver label, and the caller
    /// adds the tooltip with `.help`.
    var iconOnly = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(fontStyle, weight: .semibold))
                        .imageScale(.small)
                }
                if !(iconOnly && icon != nil) {
                    Text(title)
                        .font(.system(fontStyle, weight: style == .gold ? .semibold : .medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .padding(.horizontal, hPad)
            .frame(minHeight: height)
            .foregroundStyle(fg)
            .background(bg, in: RoundedRectangle(cornerRadius: Theme.Metrics.buttonRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.Metrics.buttonRadius, style: .continuous)
                    .strokeBorder(border, lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }

    /// Minimum height — the button grows past this when Dynamic Type does.
    private var height: CGFloat { switch size { case .sm: 22; case .md: 28; case .lg: 36 } }
    private var hPad: CGFloat   { switch size { case .sm: 8;  case .md: 14; case .lg: 18 } }
    /// Scalable label/icon text style — replaces the old pinned point sizes.
    private var fontStyle: Font.TextStyle { switch size { case .sm: .callout; case .md, .lg: .body } }

    private var bg: Color {
        switch style {
        case .neutral: Color.white.opacity(0.07)
        case .gold:    Theme.Colors.gold
        case .ghost:   .clear
        case .danger:  Theme.Colors.danger.opacity(0.15)
        }
    }
    private var fg: Color {
        switch style {
        case .neutral: Theme.Colors.fg
        case .gold:    Color(hex: 0x1A1408)
        case .ghost:   Theme.Colors.goldBright
        case .danger:  Theme.Colors.dangerSoft
        }
    }
    private var border: Color {
        switch style {
        case .neutral, .danger: Theme.Colors.hairlineStrong
        case .gold:    Color.black.opacity(0.2)
        case .ghost:   .clear
        }
    }
}

// MARK: - Toggle (HIG, gold accent when on)

struct PNPToggle: View {
    @Binding var isOn: Bool
    /// What VoiceOver says; required, since a toggle that names nothing reads as "toggle".
    var label: String

    var body: some View {
        Button {
            withMotionSafeAnimation(.snappy(duration: 0.2)) { isOn.toggle() }
        } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule()
                    // The white knob needs 3:1 against the track, which gold does not give.
                    .fill(isOn ? Theme.Colors.goldDim : Color.white.opacity(0.12))
                    .frame(width: 36, height: 22)
                    .overlay(
                        Capsule().strokeBorder(
                            isOn ? Theme.Colors.goldDim : Theme.Colors.fieldBorder,
                            lineWidth: 0.5
                        )
                    )
                Circle()
                    .fill(.white)
                    .frame(width: 17, height: 17)
                    .padding(2)
                    .shadow(color: .black.opacity(0.3), radius: 1, y: 1)
            }
        }
        .buttonStyle(.plain)
        // WCAG 2.5.8: minimum hit area ≥24×24pt. The visible capsule is 36×22;
        // adding 2pt top+bottom padding lifts the interactive area to 36×26pt.
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? L("On") : L("Off"))
        .accessibilityAddTraits(.isToggle)
    }
}

// MARK: - Segmented control

struct SegmentedControl<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(value: Value, label: String, icon: String?)]
    /// False when a caller's own `ViewThatFits` picks between label sets: a scrolling
    /// fallback in here is flexible, so the caller would always accept the first set.
    var scrollsWhenNarrow = true
    /// What VoiceOver says for a segment, where the drawn label is a short form that two
    /// segments can share; the drawn label when nil.
    var spokenLabel: ((Value) -> String)?

    init(
        selection: Binding<Value>, options: [(Value, String, String?)],
        scrollsWhenNarrow: Bool = true, spokenLabel: ((Value) -> String)? = nil
    ) {
        self._selection = selection
        self.options = options.map { ($0.0, $0.1, $0.2) }
        self.scrollsWhenNarrow = scrollsWhenNarrow
        self.spokenLabel = spokenLabel
    }

    /// A row too long for the window (German runs long) scrolls instead of widening the page.
    var body: some View {
        if scrollsWhenNarrow {
            ViewThatFits(in: .horizontal) {
                segments
                ScrollView(.horizontal, showsIndicators: true) { segments }
            }
        } else {
            segments
        }
    }

    private var segments: some View {
        HStack(spacing: 1) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, opt in
                Button {
                    selection = opt.value
                } label: {
                    HStack(spacing: 5) {
                        if let icon = opt.icon { Image(systemName: icon).font(.system(size: 10, weight: .semibold)) }
                        Text(opt.label)
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .foregroundStyle(selection == opt.value ? Theme.Colors.fg : Theme.Colors.fg2)
                    .background(
                        Group {
                            if selection == opt.value {
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(Color.white.opacity(0.12))
                                    .shadow(color: .black.opacity(0.3), radius: 1, y: 1)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .strokeBorder(Theme.Colors.gold, lineWidth: 1))
                            }
                        }
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(spokenLabel?(opt.value) ?? opt.label)
                .accessibilityAddTraits(selection == opt.value ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(Theme.Colors.hairline, lineWidth: 0.5)
        )
    }
}

// MARK: - KPI tile

struct StatTile: View {
    let label: String
    let value: String
    var sub: String? = nil
    var delta: String? = nil
    enum Trend { case up, down, flat }
    var deltaTrend: Trend = .flat
    var sparkValues: [Double]? = nil
    var sparkColor: Color? = nil
    /// Stretch the surface to the height the container offers — set inside an
    /// `EqualHeightTileGrid` so a tile without a caption or sparkline matches
    /// its row instead of sitting short. Off, the tile keeps its own height.
    var fillsHeight: Bool = false
    /// Lines the label may take, overriding any `lineLimit` set around the tile —
    /// a caller that holds the caption to one line can still let a long title
    /// wrap. Nil leaves the label to the surrounding `lineLimit`.
    var labelLineLimit: Int? = nil
    /// The sparkline's vertical scale; pass `0...100` for a share so a small move stays small.
    var sparkDomain: ClosedRange<Double>? = nil
    /// Opens what the number counts. Nil leaves the tile inert, laid out as before.
    var action: (() -> Void)? = nil
    /// Where `action` goes, for the tooltip and VoiceOver ("Opens Computers, filtered to stale").
    var actionHint: String? = nil
    /// Drawn under the caption and trend line, inside the tile (the Devices tile's platform bar).
    var footer: AnyView? = nil
    /// What VoiceOver says for `footer`, which the tile's one element would otherwise drop.
    var footerLabel: String? = nil
    /// The tile whose list is showing, when tiles choose between lists on one screen.
    var selected: Bool = false

    @State private var hovering = false

    // WCAG 1.4.4: scaled relative to .largeTitle so the KPI numeral responds
    // to Accessibility text size while keeping the design baseline at 32pt.
    @ScaledMetric(relativeTo: .largeTitle) private var displaySize: CGFloat = 32

    var body: some View {
        if let action {
            Button(action: action) { surface }
                .buttonStyle(.plain)
                .onHover { hovering = $0 }
                .pointerStyle(.link)
                .help(actionHint ?? "")
                .accessibilityHint(actionHint ?? "")
        } else {
            surface
        }
    }

    private var surface: some View {
        VStack(alignment: .leading, spacing: 6) {
            Kicker(text: label)
                .transformEnvironment(\.lineLimit) { limit in
                    if let labelLineLimit { limit = labelLineLimit }
                }
                // A filled tile offers its VStack a fixed height, which shrinks the label to one
                // truncated line whenever the caption wraps.
                .fixedSize(horizontal: false, vertical: true)
                // Keeps a long title out from under the chevron overlay.
                .padding(.trailing, action != nil ? 14 : 0)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(value)
                    .font(Theme.Fonts.serif(displaySize, weight: .bold))
                    .foregroundStyle(Theme.Colors.fg)
                    .monospacedDigit()
                if let delta {
                    HStack(spacing: 3) {
                        if deltaTrend != .flat {
                            Image(systemName: Self.deltaPointsUp(delta, trend: deltaTrend)
                                    ? "arrow.up" : "arrow.down")
                                .font(.system(size: 10, weight: .bold))
                        }
                        Text(delta)
                    }
                    .font(Theme.Fonts.mono(11, weight: .semibold))
                    .foregroundStyle(deltaColor)
                }
            }
            if let sub {
                Text(sub).font(.caption).foregroundStyle(Theme.Colors.fgMuted)
            }
            if let sparkValues, !sparkValues.isEmpty {
                Sparkline(values: sparkValues, color: defaultSparklineColor, domain: sparkDomain)
                    .frame(height: 32)
                    .padding(.top, 2)
            }
            if let footer { footer }
        }
        .padding(EdgeInsets(top: 14, leading: 16, bottom: 14, trailing: 16))
        // With `fillsHeight` off, maxHeight is nil and the frame is as tall as
        // its content, so `.topLeading` lays out exactly as `.leading` did.
        .frame(maxWidth: .infinity, maxHeight: fillsHeight ? CGFloat.infinity : nil,
               alignment: .topLeading)
        .background(Theme.Colors.winBG2)
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Metrics.cardRadius, style: .continuous)
                .strokeBorder(
                    Self.outlined(hovering: hovering, selected: selected)
                        ? Theme.Colors.gold.opacity(selected ? 1 : 0.7) : Theme.Colors.hairlineStrong,
                    lineWidth: Self.outlined(hovering: hovering, selected: selected) ? 1 : 0.5)
        )
        .overlay(alignment: .topTrailing) {
            // An overlay, so an actionable tile is laid out exactly as an inert one.
            if action != nil {
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(hovering ? Theme.Colors.gold : Theme.Colors.fgMuted)
                    .padding(10)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: Theme.Metrics.cardRadius, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: Theme.Metrics.cardRadius, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(fullAccessibilityLabel)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// A gold outline while hovered or selected, so a click on a tile visibly changes something.
    nonisolated static func outlined(hovering: Bool, selected: Bool) -> Bool {
        hovering || selected
    }

    private var fullAccessibilityLabel: String {
        let tile = Self.accessibilityLabel(
            label: label, value: value, delta: delta, deltaTrend: deltaTrend, sub: sub
        )
        return [tile, footerLabel].compactMap(\.self).joined(separator: ", ")
    }

    /// Pure helper, exposed for unit tests. Builds the combined VoiceOver
    /// announcement: metric name, value, optional delta with trend direction,
    /// and optional subtitle. `nonisolated` so unit tests can call it without
    /// inheriting `StatTile`'s implicit `@MainActor` View isolation.
    nonisolated static func accessibilityLabel(
        label: String,
        value: String,
        delta: String?,
        deltaTrend: Trend,
        sub: String?
    ) -> String {
        // A screen reader reads a dash as punctuation, or not at all.
        let missing = value == TableCellText.dash || value == "--"
        var parts = ["\(label): \(missing ? L("Not available") : value)"]
        // The direction word follows the number; "better"/"worse" is the tile's verdict, so a
        // stale count that fell reads "down, better" and one that rose reads "up, worse".
        if let delta {
            // A flat tile still draws a signed delta, so it is announced without a verdict;
            // "No Data", "Not comparable" and a zero change stay silent.
            if deltaTrend != .flat || Self.isSignedChange(delta) {
                let up = deltaPointsUp(delta, trend: deltaTrend)
                let announced = switch (up, deltaTrend) {
                case (true, .up): L("up \(delta), better")
                case (true, .down): L("up \(delta), worse")
                case (true, .flat): L("up \(delta)")
                case (false, .up): L("down \(delta), better")
                case (false, .down): L("down \(delta), worse")
                case (false, .flat): L("down \(delta)")
                }
                parts.append(announced)
            }
        }
        if let sub { parts.append(sub) }
        return parts.joined(separator: ", ")
    }

    private var deltaColor: Color {
        switch deltaTrend {
        case .up: Theme.Colors.ok
        case .down: Theme.Colors.danger
        case .flat: Theme.Colors.fgMuted
        }
    }

    /// A signed, non-zero change such as "+12" or "−1.5pp"; "+0", "+0.0pp" and text with no
    /// sign are not.
    nonisolated private static func isSignedChange(_ delta: String) -> Bool {
        guard ["+", "−", "-"].contains(where: { delta.hasPrefix($0) }) else { return false }
        let magnitude = delta.dropFirst().filter { $0.isNumber || $0 == "." }
        return (Double(magnitude) ?? 0) != 0
    }

    /// Arrow glyph and VoiceOver direction reflect the delta's literal numeric sign
    /// ("+"/"−" prefix), independent of `deltaTrend`'s good/bad color. A metric like Stale
    /// Devices can trend "bad" (red, `deltaTrend == .down`) while the raw count still
    /// went up — the arrow must say up, matching the number, while the color says bad.
    nonisolated static func deltaPointsUp(_ delta: String, trend: Trend) -> Bool {
        if delta.hasPrefix("+") { return true }
        if delta.hasPrefix("−") || delta.hasPrefix("-") { return false }
        return trend == .up
    }

    private var defaultSparklineColor: Color {
        Self.sparklineColor(override: sparkColor, trend: deltaTrend)
    }

    /// Pure helper, exposed for unit tests. Explicit override wins; otherwise
    /// the color follows `deltaTrend`. Flat trends use `gold` (a neutral
    /// emphasis) rather than `fgMuted` so the sparkline reads as data, not
    /// chrome. `nonisolated` so unit tests can call it without inheriting
    /// `StatTile`'s implicit `@MainActor` View isolation.
    nonisolated static func sparklineColor(override: Color?, trend: Trend) -> Color {
        if let override { return override }
        switch trend {
        case .up: return Theme.Colors.ok
        case .down: return Theme.Colors.danger
        case .flat: return Theme.Colors.gold
        }
    }
}

// MARK: - Sparkline (lightweight, used inside KPIs)

struct Sparkline: View {
    let values: [Double]
    var color: Color = Theme.Colors.gold
    /// The vertical scale to draw against, so the line can match a larger chart's; nil
    /// stretches the values' own span over the height.
    var domain: ClosedRange<Double>? = nil

    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        GeometryReader { geo in
            let path = makePath(in: geo.size)
            let fillOpacity = contrast == .increased ? 0.40 : 0.14
            ZStack {
                path
                    .stroke(color, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                fill(in: geo.size).fill(
                    LinearGradient(
                        colors: [color.opacity(fillOpacity), color.opacity(0.0)],
                        startPoint: .top, endPoint: .bottom
                    )
                )
            }
        }
        .accessibilityHidden(true)
    }

    private var span: (lo: Double, hi: Double)? {
        if let domain {
            guard domain.upperBound > domain.lowerBound else { return nil }
            return (domain.lowerBound, domain.upperBound)
        }
        guard let rawLo = values.min(), let hi = values.max(), hi != rawLo else { return nil }
        // Clamp min to 0 to prevent negative Y baseline for percentage-like metrics
        return (max(rawLo, 0), hi)
    }

    private func makePath(in size: CGSize) -> Path {
        guard !values.isEmpty, let (lo, hi) = span else { return Path() }
        let n = values.count
        var p = Path()
        for (i, v) in values.enumerated() {
            let x = CGFloat(i) / CGFloat(max(n - 1, 1)) * size.width
            let y = size.height - CGFloat((v - lo) / (hi - lo)) * size.height
            i == 0 ? p.move(to: CGPoint(x: x, y: y)) : p.addLine(to: CGPoint(x: x, y: y))
        }
        return p
    }

    private func fill(in size: CGSize) -> Path {
        var p = makePath(in: size)
        p.addLine(to: CGPoint(x: size.width, y: size.height))
        p.addLine(to: CGPoint(x: 0, y: size.height))
        p.closeSubpath()
        return p
    }
}

// MARK: - Mono inline span

struct Mono: View {
    let text: String
    var size: CGFloat = 11.5
    var color: Color = Theme.Colors.fgMuted
    var body: some View {
        Text(text).font(Theme.Fonts.mono(size)).foregroundStyle(color)
    }
}

// MARK: - Form field components

struct FieldLabel: View {
    let label: String
    var trailing: String? = nil
    var body: some View {
        HStack {
            Text(label).font(.footnote.weight(.medium)).foregroundStyle(Theme.Colors.fg2)
            Spacer()
            if let trailing {
                Text(trailing).font(Theme.Fonts.mono(10)).foregroundStyle(Theme.Colors.fgMuted)
            }
        }
    }
}

struct FieldHelp: View {
    let text: String
    var body: some View {
        Text(text).font(.caption).foregroundStyle(Theme.Colors.fgMuted)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 4)
    }
}

struct PNPTextField: View {
    @Binding var value: String
    /// The field's visible caption, which names it to VoiceOver.
    var label: String
    var placeholder: String = ""
    var mono: Bool = false
    var secure: Bool = false

    var body: some View {
        Group {
            if secure {
                SecureField(placeholder, text: $value)
            } else {
                TextField(placeholder, text: $value)
            }
        }
        .accessibilityLabel(label)
        .textFieldStyle(.plain)
        .font(mono ? Theme.Fonts.mono(12) : .body)
        .foregroundStyle(Theme.Colors.fg)
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: Theme.Metrics.buttonRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Metrics.buttonRadius, style: .continuous)
                .strokeBorder(Theme.Colors.fieldBorder, lineWidth: 0.5)
        )
    }
}

// MARK: - Section header inside a card

struct SectionHeader: View {
    let title: String
    var trailing: String? = nil  // Legacy single parameter, now maps to trailingTag
    var trailingTag: String? = nil
    var trailingValue: String? = nil
    /// Scalable title text style — replaces the old pinned `size: CGFloat`.
    var style: Font.TextStyle = .title3

    var body: some View {
        HStack {
            Text(title).font(.system(style, weight: .semibold)).foregroundStyle(Theme.Colors.fg)
                .accessibilityAddTraits(.isHeader)
            Spacer()

            // Handle legacy trailing parameter
            if let trailing {
                Kicker(text: trailing, isHeading: false)
            }

            // Handle new specific trailing types
            if let trailingTag {
                Kicker(text: trailingTag, isHeading: false)
            }

            if let trailingValue {
                Text(trailingValue)
                    .font(.caption)
                    .foregroundStyle(Theme.Colors.fg2)
            }
        }
    }
}

// MARK: - Status Bar

struct StatusBar: View {
    let status: String?

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        HStack(spacing: 8) {
            if let status {
                if status.contains("...") || status.lowercased().contains("running") || status.lowercased().contains("collecting") {
                    ProgressView().controlSize(.small)
                        .scaleEffect(0.7)
                        .accessibilityLabel(status)
                } else {
                    Image(systemName: "info.circle")
                        .font(.system(size: 10))
                        .accessibilityHidden(true)
                }
                Text(status)
                    .font(Theme.Fonts.mono(10.5))
                    .foregroundStyle(Theme.Colors.fg2)
            } else {
                Text("Ready")
                    .font(Theme.Fonts.mono(10.5))
                    .foregroundStyle(Theme.Colors.fgMuted)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .frame(height: 24)
        .background(
            GlassSurfaceKind.resolve(
                reduceTransparency: reduceTransparency, nativeGlassAvailable: false) == .solid
                ? AnyShapeStyle(Theme.Colors.winBG2) : AnyShapeStyle(.ultraThinMaterial))
        .overlay(alignment: .top) {
            Divider().background(Theme.Colors.hairline)
        }
    }
}

// MARK: - Editable Number Stepper

/// A compact numeric input that pairs a free-text editable field with the
/// classic up/down stepper. Click the number to type a value directly, or
/// nudge with the chevrons. Use this anywhere you'd otherwise reach for a
/// bare `Stepper` — typing is materially faster when the user has a target
/// value in mind.
///
/// `range` is enforced via `onChange` after the user commits because
/// `TextField(value:format:)` does not honor the `Stepper(in:)` bound on its
/// own. Out-of-range typed values snap to the nearest end of the range.
struct EditableNumberStepper: View {
    @Binding var value: Int
    let range: ClosedRange<Int>
    var prefix: String? = nil
    var suffix: String? = nil
    /// Width of the inner text field. Tune up if your max value has more digits.
    var fieldWidth: CGFloat = 32
    /// Spoken name of the field; defaults to the prefix and suffix text.
    var label: String? = nil
    var help: String? = nil

    /// What VoiceOver calls the field: the explicit label, else the visible prefix and suffix.
    static func accessibilityName(label: String?, prefix: String?, suffix: String?) -> String {
        if let label, !label.isEmpty { return label }
        let joined = [prefix, suffix].compactMap { $0 }.joined(separator: " ")
        return joined.isEmpty ? L("Value") : joined
    }

    private var name: String {
        Self.accessibilityName(label: label, prefix: prefix, suffix: suffix)
    }

    var body: some View {
        HStack(spacing: 4) {
            if let prefix {
                // Labels keep their width; at the minimum window width "Stale" read "S…".
                Text(prefix)
                    .font(Theme.Fonts.mono(11.5))
                    .foregroundStyle(Theme.Colors.fgMuted)
                    .fixedSize()
            }
            TextField(name, value: $value, format: .number)
                .textFieldStyle(.plain)
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .font(Theme.Fonts.mono(11.5))
                .foregroundStyle(Theme.Colors.fg2)
                // DRAFT — needs visual verification. A fixed width, as the
                // property's doc says: with only a minimum, the field took
                // every spare point of the Devices header, stretching "Stale
                // 30 d" across half the toolbar row.
                .frame(width: fieldWidth)
                .onChange(of: value) { _, newValue in
                    let clamped = max(range.lowerBound, min(range.upperBound, newValue))
                    if clamped != newValue { value = clamped }
                }
            if let suffix {
                Text(suffix)
                    .font(Theme.Fonts.mono(11.5))
                    .foregroundStyle(Theme.Colors.fgMuted)
                    .fixedSize()
            }
            Stepper(name, value: $value, in: range, step: 1)
                .labelsHidden()
                .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(
            Color.white.opacity(0.07),
            in: RoundedRectangle(cornerRadius: Theme.Metrics.buttonRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: Theme.Metrics.buttonRadius, style: .continuous)
                .strokeBorder(Theme.Colors.fieldBorder, lineWidth: 0.5)
        )
        .help(help ?? "")
    }
}

// MARK: - Data Table Components

// MARK: - Filter chip

/// An active filter as a removable token: an xmark beside the filter's label,
/// cleared with one click. The look of the Devices screen's OS-version chip,
/// shared so a screen that filters from a chart shows what the click did and
/// how to undo it.
struct FilterChip: View {
    let label: String
    let onClear: () -> Void

    var body: some View {
        Button(action: onClear) {
            HStack(spacing: 6) {
                Image(systemName: "xmark.circle.fill").font(.system(size: 11))
                Mono(text: label, color: Theme.Colors.goldBright)
            }
            .padding(.horizontal, 10)
            .frame(height: 28)
            .background(Theme.Colors.gold.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Clear filter: \(label)")
        .help("Clear this filter")
    }
}
