import SwiftUI
import UIKit

// ONE place for the look. Direction decided by Ren 2026-12-02 13:08: "Juno: New Origins, but a bit more modern" —
// dark charcoal flat panels (slight translucency, 1 px borders, 4–8 pt radii), slim icon rails on the screen edges,
// thin monochrome line icons, one cyan accent (#18B4E8) + orange secondary, small clean SF Pro type with tracked
// small-caps labels and monospaced digits, subtle blur, springy transitions. Every colour, font, size and the shared
// widgets live here; screens only compose them. Swap the tokens below to re-theme.

enum Theme {
    // MARK: colours — "Juno: New Origins, a bit more modern" (Ren 2026-12-02 13:08): dark charcoal flat panels with
    // slight translucency, 1 px lighter borders, small radii, thin light-grey line icons, one cyan accent (#18B4E8)
    // for active / primary, orange secondary. Every screen reads these; nothing else defines a colour.
    /// Panel fill (#14171C, ~90 % opaque over a light blur) and the slightly lighter raised fill (rows, tiles).
    static let card = Color(red: 0.078, green: 0.090, blue: 0.110).opacity(0.90)
    static let cardStrong = Color(red: 0.125, green: 0.141, blue: 0.169)
    /// 1 px panel border / divider.
    static let cardStroke = Color.white.opacity(0.10)
    static let divider = Color.white.opacity(0.08)
    /// Text: primary light grey, secondary, faint fills (tracks, empty bars).
    static let ink = Color(red: 0.88, green: 0.90, blue: 0.92)
    static let inkSoft = Color(red: 0.88, green: 0.90, blue: 0.92).opacity(0.55)
    static let inkFaint = Color.white.opacity(0.09)
    /// RGB shared with the renderer (Engine/StyleTokens.swift: steering rings use the same cyan / orange / green).
    static func rgb(_ v: SIMD3<Double>) -> Color { Color(red: v.x, green: v.y, blue: v.z) }
    static let accent = rgb(StyleTokens.accent)            // = the 3-D tap pulse, the pitch ring
    static let accentBright = rgb(StyleTokens.accentBright)
    static let warn = rgb(StyleTokens.warn)                // = the heading ring, secondary accent
    static let danger = rgb(StyleTokens.danger)            // = retrograde
    static let good = rgb(StyleTokens.good)                // = prograde
    static let shadow = Color.black.opacity(0.35)
    static let scrim = Color.black.opacity(0.45)
    /// "Gradient" primary is a flat cyan now (kept as a ShapeStyle so every screen that fills with it follows).
    static let primaryGradient = LinearGradient(colors: [accent, accent], startPoint: .top, endPoint: .bottom)
    /// Selected-row / carried-tile wash, glow halo of accent elements, a pill on a filled accent surface.
    static let accentWash = accent.opacity(0.16)
    static let glow = accent.opacity(0.45)
    static let onAccentWash = Color.white.opacity(0.25)
    /// Text / glyphs on a filled accent, danger or gradient surface.
    static let onAccent = Color(red: 0.03, green: 0.06, blue: 0.09)
    /// Text drawn straight over the 3-D scene (clock, titles) + its legibility shadow.
    static let onScene = Color(red: 0.92, green: 0.94, blue: 0.96)
    static let onSceneSoft = Color(red: 0.92, green: 0.94, blue: 0.96).opacity(0.72)
    static let sceneShadow = Color.black.opacity(0.7)
    /// Menu backdrop: darkens the left side behind the title over the 3-D Earth.
    static let menuScrim = LinearGradient(colors: [Color.black.opacity(0.6), Color.black.opacity(0.0)], startPoint: .leading, endPoint: .trailing)
    /// Disabled / spent element opacity, and the "off" fill (engine switched off, empty dot).
    static let dimmed: Double = 0.38
    static let inactive = Color.white.opacity(0.16)
    static let idle = Color(red: 0.88, green: 0.90, blue: 0.92)
    /// Map / vehicle markers: the vehicle you control vs the others.
    static let markerFocused = accent
    static let markerOther = warn
    /// Hairline highlight on the primary button (top edge).
    static let bevel = LinearGradient(colors: [Color.white.opacity(0.35), Color.white.opacity(0.0)], startPoint: .top, endPoint: .bottom)
    /// Stainless part thumbnails (PartGlyph) — light on dark like Juno's part icons.
    static let steel = LinearGradient(colors: [Color(white: 0.92), Color(white: 0.62), Color(white: 0.84)],
                                      startPoint: .leading, endPoint: .trailing)
    static let steelLine = Color(white: 0.45)
    static let steelDark = Color(white: 0.30)
    static let glyphMid = Color(white: 0.55)
    static let glyphDeep = Color(white: 0.20)
    static let glyphLight = Color(white: 0.90)
    static let payloadGold = Color(red: 0.86, green: 0.66, blue: 0.25)
    static let payloadPanel = Color(red: 0.15, green: 0.2, blue: 0.4)
    /// Translucent cyan "selected part" wash on 2-D glyphs; the 3-D highlight shell uses the same accent.
    static let selectShell = accent.opacity(0.28)

    /// Propellant colour (fuel bars, inspector pills).
    static func fuel(_ name: String) -> Color {
        switch name.lowercased() {
        case "kerolox": return warn
        case "hydrolox": return Color(red: 0.62, green: 0.52, blue: 0.98)
        default: return accent          // methalox
        }
    }

    // MARK: type — SF Pro (default design), medium weights, small caps labels with tracking, mono digits
    static func display(_ s: CGFloat) -> Font { .system(size: s, weight: .semibold, design: .default) }
    static func title(_ s: CGFloat) -> Font { .system(size: s, weight: .medium, design: .default) }
    static func label(_ s: CGFloat) -> Font { .system(size: s, weight: .medium, design: .default) }
    static func body(_ s: CGFloat) -> Font { .system(size: s, weight: .regular, design: .default) }
    static func number(_ s: CGFloat) -> Font { .system(size: s, weight: .medium, design: .monospaced) }
    /// SF Symbol glyphs: thin line icons (light / regular).
    static func icon(_ s: CGFloat, _ w: Font.Weight = .regular) -> Font {
        let weight: Font.Weight = (w == .bold || w == .heavy || w == .black) ? .medium : (w == .semibold ? .regular : w)
        return .system(size: s, weight: weight, design: .default)
    }
    /// Small-caps caption tracking.
    static let tracking: CGFloat = 1.1

    // MARK: metrics (multiplied by the UI scale)
    static let cardRadius: CGFloat = 6
    static let tileRadius: CGFloat = 5
    static let buttonRadius: CGFloat = 5
    static let minTap: CGFloat = 44
    /// Edge rails (builder tools / flight edge controls): width and button size.
    static let railWidth: CGFloat = 40
    static let railButton: CGFloat = 34
    static let spring = Animation.spring(response: 0.3, dampingFraction: 0.82)

    /// UI scale from the screen height (375 pt small phones … 440 pt big ones) and the Settings size.
    static func scale(for size: CGSize) -> CGFloat {
        let h = min(size.width, size.height)
        let base = min(max(h / 414, 0.86), 1.05)
        return base * CGFloat(GameSettings.uiScale)
    }

    /// Panel background: dark translucent fill over a light blur + 1 px border (one place for every panel).
    static func panel(_ r: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: r, style: .continuous)
            .fill(.ultraThinMaterial)
            .environment(\.colorScheme, .dark)
            .overlay(RoundedRectangle(cornerRadius: r, style: .continuous).fill(card))
            .overlay(RoundedRectangle(cornerRadius: r, style: .continuous).strokeBorder(cardStroke, lineWidth: 1))
    }
}

// MARK: environment

private struct UIScaleKey: EnvironmentKey { static let defaultValue: CGFloat = 1 }
extension EnvironmentValues {
    var uiScale: CGFloat {
        get { self[UIScaleKey.self] }
        set { self[UIScaleKey.self] = newValue }
    }
}

// MARK: haptics

/// UI feedback = a short game-style sound (SynthAudio via UIFeedback, Settings SFX volume) + a light haptic
/// (Settings haptics). Every Theme widget calls this; screens never make their own clicks.
enum Haptics {
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let rigid = UIImpactFeedbackGenerator(style: .rigid)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let selection = UISelectionFeedbackGenerator()

    /// Connect the UIKit generators to UIFeedback (ContentView calls it once; GameEngine's 3-D taps use it too).
    static func install() {
        UIFeedback.haptic = { s in fire(s) }
    }

    static func fire(_ s: UISound) {
        switch s.hapticWeight {
        case 0: selection.selectionChanged()
        case 1: light.impactOccurred(intensity: 0.75)
        case 2: rigid.impactOccurred(intensity: 0.9)
        default: medium.impactOccurred()
        }
    }

    /// Sound + haptic of a kind (pitch shifts detent ticks).
    static func play(_ s: UISound, pitch: Double = 1) {
        if UIFeedback.haptic == nil { install() }
        UIFeedback.play(s, pitch: pitch)
    }
    /// Plain button / menu item / card / tab.
    static func tap() { play(.tap) }
    /// Back / close / dismiss.
    static func back() { play(.back) }
    /// LAUNCH / STAGE / PLAY.
    static func primary() { play(.primary) }
    /// Toggle switched to `on`.
    static func toggle(_ on: Bool) { play(on ? .toggleOn : .toggleOff) }
    /// Detent tick (slider / ring); `fraction` 0…1 raises the pitch a little.
    static func detent(_ fraction: Double = 0.5) { play(.detent, pitch: 0.8 + 0.5 * min(max(fraction, 0), 1)) }
    /// Strong detent (end stop, snap to prograde / retrograde).
    static func lock() { play(.snap) }
    /// Part snapped / welded on (the weld click itself is SynthAudio.click()).
    static func snap() { if GameSettings.haptics { rigid.impactOccurred(intensity: 0.9) } }
}

extension Theme {
    /// Glyphs that mean back / close (their buttons get the back sound).
    static func isBackSymbol(_ s: String) -> Bool {
        s.contains("xmark") || s == "chevron.left" || s == "arrow.backward" || s.hasPrefix("arrow.uturn.backward")
    }
}

// MARK: card

struct Card<Content: View>: View {
    @Environment(\.uiScale) private var s
    var padding: CGFloat = 10
    let content: Content
    init(padding: CGFloat = 10, @ViewBuilder _ content: () -> Content) {
        self.padding = padding
        self.content = content()
    }
    var body: some View {
        content
            .padding(padding * 0.8 * s)
            .background(Theme.panel(Theme.cardRadius * s).shadow(color: Theme.shadow, radius: 6 * s, x: 0, y: 2 * s))
    }
}

// MARK: buttons

/// Rail / bar icon button: thin line glyph in a small flat square; cyan when active (Juno). The label is shown as a
/// tiny caption only where a screen passes one.
struct IconButton: View {
    @Environment(\.uiScale) private var s
    let symbol: String
    var label: String? = nil
    var active = false
    var enabled = true
    /// A switch (Events, Map, Rings…): toggle-on / toggle-off sounds instead of the plain tap.
    var toggles = false
    let action: () -> Void

    var body: some View {
        Button {
            if toggles { Haptics.toggle(!active) } else if Theme.isBackSymbol(symbol) { Haptics.back() } else { Haptics.tap() }
            action()
        } label: {
            VStack(spacing: 1 * s) {
                Image(systemName: symbol)
                    .font(Theme.icon(15 * s, .light))
                    .foregroundColor(active ? Theme.onAccent : Theme.ink)
                    .frame(width: Theme.railButton * s, height: Theme.railButton * s)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.buttonRadius * s, style: .continuous)
                            .fill(active ? Theme.accent : Theme.card)
                            .overlay(RoundedRectangle(cornerRadius: Theme.buttonRadius * s, style: .continuous)
                                .strokeBorder(active ? Color.clear : Theme.cardStroke, lineWidth: 1))
                            .shadow(color: active ? Theme.glow : Color.clear, radius: 5 * s)
                    )
                if let l = label {
                    Text(l.uppercased()).font(Theme.label(6.5 * s)).tracking(0.6).foregroundColor(Theme.onSceneSoft)
                        .shadow(color: Theme.sceneShadow, radius: 2)
                        .lineLimit(1).fixedSize()
                }
            }
            .frame(minWidth: Theme.minTap, minHeight: Theme.minTap)
            .contentShape(Rectangle())
        }
        .buttonStyle(BouncyStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : Theme.dimmed)
    }
}

/// Press feedback: a small press-in + spring back (subtle, no cartoon squash).
struct BouncyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .brightness(configuration.isPressed ? 0.06 : 0)
            .animation(Theme.spring, value: configuration.isPressed)
    }
}

/// The primary action (LAUNCH, PLAY, STAGE): flat cyan, crisp, slight glow.
struct GlowButton: View {
    @Environment(\.uiScale) private var s
    let title: String
    var symbol: String? = nil
    var enabled = true
    var height: CGFloat = 36
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.primary()
            action()
        } label: {
            HStack(spacing: 6 * s) {
                if let sy = symbol { Image(systemName: sy).font(Theme.icon(12 * s, .medium)).foregroundColor(Theme.onAccent) }
                Text(title.uppercased()).font(Theme.display(12 * s)).tracking(Theme.tracking).foregroundColor(Theme.onAccent)
                    .lineLimit(1).fixedSize()
            }
            .padding(.horizontal, 14 * s)
            .frame(height: min(height, 40) * s)
            .background(
                RoundedRectangle(cornerRadius: Theme.buttonRadius * s, style: .continuous)
                    .fill(Theme.accent)
                    .overlay(RoundedRectangle(cornerRadius: Theme.buttonRadius * s, style: .continuous).stroke(Theme.bevel, lineWidth: 1))
                    .shadow(color: Theme.glow.opacity(enabled ? 1 : 0), radius: 8 * s)
            )
            .frame(minHeight: Theme.minTap)
            .contentShape(Rectangle())
        }
        .buttonStyle(BouncyStyle())
        .disabled(!enabled)
        .saturation(enabled ? 1 : 0)
        .opacity(enabled ? 1 : 0.5)
    }
}

/// Secondary button: flat dark with a hairline border and tinted label (filled = tinted fill).
struct SoftButton: View {
    @Environment(\.uiScale) private var s
    let title: String
    var symbol: String? = nil
    var tint: Color = Theme.accent
    var filled = false
    let action: () -> Void
    var body: some View {
        Button {
            if let sy = symbol, Theme.isBackSymbol(sy) { Haptics.back() } else { Haptics.tap() }
            action()
        } label: {
            HStack(spacing: 4 * s) {
                if let sy = symbol { Image(systemName: sy).font(Theme.icon(10.5 * s)) }
                if !title.isEmpty { Text(title).font(Theme.label(10 * s)).lineLimit(1).minimumScaleFactor(0.7) }
            }
            .foregroundColor(filled ? Theme.onAccent : tint)
            .padding(.horizontal, 8 * s)
            .frame(maxWidth: .infinity)
            .frame(height: 28 * s)
            .background(RoundedRectangle(cornerRadius: Theme.buttonRadius * s, style: .continuous)
                .fill(filled ? AnyShapeStyle(tint) : AnyShapeStyle(Theme.cardStrong))
                .overlay(RoundedRectangle(cornerRadius: Theme.buttonRadius * s, style: .continuous)
                    .strokeBorder(filled ? Color.clear : Theme.cardStroke, lineWidth: 1)))
            .frame(minHeight: Theme.minTap)
            .contentShape(Rectangle())
        }
        .buttonStyle(BouncyStyle())
    }
}

// MARK: pills

/// Stat readout: tiny caps caption over a mono number, in a slim flat cell.
struct StatPill: View {
    @Environment(\.uiScale) private var s
    let title: String
    let value: String
    var tint: Color = Theme.ink
    var body: some View {
        VStack(spacing: 0) {
            Text(title.uppercased()).font(Theme.label(6.5 * s)).tracking(0.8).foregroundColor(Theme.inkSoft).lineLimit(1)
            Text(value).font(Theme.number(11 * s)).monospacedDigit().foregroundColor(tint).lineLimit(1).minimumScaleFactor(0.6)
        }
        .padding(.horizontal, 8 * s)
        .frame(minWidth: 56 * s)
        .frame(height: 30 * s)
        .background(Theme.panel(Theme.tileRadius * s))
    }
}

/// Segmented choice: flat dark track, cyan (or tinted) selected segment.
struct SegmentedPills: View {
    @Environment(\.uiScale) private var s
    let options: [String]
    let selected: Int
    var tints: [Color]? = nil
    let pick: (Int) -> Void
    var body: some View {
        HStack(spacing: 1 * s) {
            ForEach(Array(options.enumerated()), id: \.offset) { i, o in
                let on = i == selected
                let tint: Color = tints.map { $0[min(i, $0.count - 1)] } ?? Theme.accent
                Button {
                    Haptics.tap()
                    pick(i)
                } label: {
                    Text(o.uppercased()).font(Theme.label(7.5 * s)).tracking(0.5).lineLimit(1).minimumScaleFactor(0.6)
                        .foregroundColor(on ? Theme.onAccent : Theme.inkSoft)
                        .frame(maxWidth: .infinity).frame(height: 22 * s)
                        .background(RoundedRectangle(cornerRadius: (Theme.tileRadius - 1) * s, style: .continuous).fill(on ? tint : Color.clear))
                        .frame(minHeight: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(BouncyStyle())
            }
        }
        .padding(2 * s)
        .background(RoundedRectangle(cornerRadius: Theme.tileRadius * s, style: .continuous).fill(Theme.inkFaint))
    }
}

/// Key / value row.
struct StatRow: View {
    @Environment(\.uiScale) private var s
    let k: String
    let v: String
    var tint: Color = Theme.ink
    var body: some View {
        HStack(spacing: 4) {
            Text(k).font(Theme.body(10 * s)).foregroundColor(Theme.inkSoft).lineLimit(1)
            Spacer(minLength: 4)
            Text(v).font(Theme.number(10.5 * s)).monospacedDigit().foregroundColor(tint).lineLimit(1).minimumScaleFactor(0.7)
        }
    }
}

// MARK: gauges

/// Compact readout (kept the name: older screens call it a gauge): thin arc + mono number.
struct RingGauge: View {
    @Environment(\.uiScale) private var s
    let title: String
    let value: String
    let unit: String
    let fraction: Double
    var tint: Color = Theme.accent
    var size: CGFloat = 54
    var body: some View {
        ZStack {
            Circle().trim(from: 0, to: 0.75).stroke(Theme.inkFaint, style: StrokeStyle(lineWidth: 2 * s, lineCap: .round))
                .rotationEffect(.degrees(135)).padding(3 * s)
            Circle().trim(from: 0, to: 0.75 * max(0, min(1, fraction)))
                .stroke(tint, style: StrokeStyle(lineWidth: 2 * s, lineCap: .round))
                .rotationEffect(.degrees(135)).padding(3 * s)
                .animation(.easeOut(duration: 0.3), value: fraction)
            VStack(spacing: 0) {
                Text(title.uppercased()).font(Theme.label(5.5 * s)).tracking(0.6).foregroundColor(Theme.inkSoft).lineLimit(1)
                Text(value).font(Theme.number(11 * s)).monospacedDigit().foregroundColor(Theme.ink).lineLimit(1).minimumScaleFactor(0.5)
                Text(unit).font(Theme.label(5.5 * s)).foregroundColor(Theme.inkSoft).lineLimit(1)
            }
            .padding(.horizontal, 8 * s)
        }
        .frame(width: min(size, 56) * s, height: min(size, 56) * s)
    }
}

/// Horizontal fuel bar.
struct FuelBar: View {
    @Environment(\.uiScale) private var s
    let title: String
    let fraction: Double
    let detail: String
    let tint: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 2 * s) {
            HStack {
                Text(title).font(Theme.label(9 * s)).foregroundColor(Theme.ink)
                Spacer(minLength: 4)
                Text(detail).font(Theme.number(9 * s)).monospacedDigit().foregroundColor(Theme.inkSoft)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.inkFaint)
                    Capsule().fill(tint).frame(width: max(g.size.width * CGFloat(max(0, min(1, fraction))), 0))
                        .animation(.easeOut(duration: 0.3), value: fraction)
                }
            }
            .frame(height: 7 * s)
        }
    }
}

// MARK: draggable panels

/// A panel the player can move (grab the handle), snapped to the screen edges and kept inside `bounds` (the safe
/// area). The position is saved per `id` in UserDefaults and cleared by Settings → Reset panel layout.
struct DraggablePanel<Content: View>: View {
    let id: String
    let alignment: Alignment
    let bounds: CGSize
    let content: Content
    @State private var offset: CGSize = .zero
    @State private var drag: CGSize = .zero
    @State private var size: CGSize = .zero
    @Environment(\.uiScale) private var s

    init(id: String, alignment: Alignment, bounds: CGSize, @ViewBuilder _ content: () -> Content) {
        self.id = id
        self.alignment = alignment
        self.bounds = bounds
        self.content = content()
    }

    private var key: String { GameSettings.Key.panelPrefix + id }

    var body: some View {
        VStack(spacing: 0) {
            // grab handle
            Capsule().fill(Theme.onSceneSoft).frame(width: 30 * s, height: 4 * s)
                .shadow(color: Theme.sceneShadow, radius: 1.5)
                .frame(width: 60 * s, height: 16 * s)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .global)
                        .onChanged { v in drag = v.translation }
                        .onEnded { v in
                            let total = CGSize(width: offset.width + v.translation.width, height: offset.height + v.translation.height)
                            drag = .zero
                            withAnimation(Theme.spring) { offset = clamp(total, snap: true) }
                            UserDefaults.standard.set("\(offset.width),\(offset.height)", forKey: key)
                            Haptics.detent()
                        }
                )
            content
        }
        .background(GeometryReader { g in Color.clear.preference(key: PanelSizeKey.self, value: g.size) })
        .onPreferenceChange(PanelSizeKey.self) { size = $0 }
        .offset(clamp(CGSize(width: offset.width + drag.width, height: offset.height + drag.height), snap: false))
        .frame(width: bounds.width, height: bounds.height, alignment: alignment)
        .onAppear { offset = load() }
        .onReceive(NotificationCenter.default.publisher(for: GameSettings.panelsReset)) { _ in
            withAnimation(Theme.spring) { offset = .zero }
        }
    }

    private func load() -> CGSize {
        guard let s = UserDefaults.standard.string(forKey: key) else { return .zero }
        let p = s.split(separator: ",").compactMap { Double($0) }
        return p.count == 2 ? CGSize(width: p[0], height: p[1]) : .zero
    }

    /// Keep the panel fully inside the bounds; with `snap`, pull it onto an edge within 24 pt.
    private func clamp(_ o: CGSize, snap: Bool) -> CGSize {
        guard size.width > 0, bounds.width > 0 else { return o }
        let freeW: CGFloat = max(bounds.width - size.width, 0)
        let freeH: CGFloat = max(bounds.height - size.height, 0)
        let baseX: CGFloat = alignment.horizontal == .leading ? 0 : (alignment.horizontal == .trailing ? freeW : freeW / 2)
        let baseY: CGFloat = alignment.vertical == .top ? 0 : (alignment.vertical == .bottom ? freeH : freeH / 2)
        var x: CGFloat = min(max(baseX + o.width, 0), freeW)
        var y: CGFloat = min(max(baseY + o.height, 0), freeH)
        if snap {
            let edge: CGFloat = 24
            if x < edge { x = 0 } else if freeW - x < edge { x = freeW }
            if y < edge { y = 0 } else if freeH - y < edge { y = freeH }
        }
        return CGSize(width: x - baseX, height: y - baseY)
    }
}

private struct PanelSizeKey: PreferenceKey {
    static let defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}

// MARK: toast

struct Toast: View {
    @Environment(\.uiScale) private var s
    let text: String
    var body: some View {
        Text(text).font(Theme.label(10 * s)).foregroundColor(Theme.ink)
            .padding(.horizontal, 12 * s).frame(height: 26 * s)
            .background(Theme.panel(Theme.tileRadius * s))
            .transition(.move(edge: .top).combined(with: .opacity))
    }
}

// MARK: part thumbnails (vector, so they follow the theme)

struct PartGlyph: View {
    let kind: CraftPartKind
    var engine: EngineModel? = nil
    var tint: Color = Theme.accent
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let steel = Theme.steel
            ZStack {
                switch kind {
                case .tank:
                    RoundedRectangle(cornerRadius: w * 0.18).fill(steel).frame(width: w * 0.46, height: h * 0.82)
                    Rectangle().fill(Theme.steelLine).frame(width: w * 0.46, height: 1).offset(y: -h * 0.15)
                    Rectangle().fill(Theme.steelLine).frame(width: w * 0.46, height: 1).offset(y: h * 0.15)
                case .engine:
                    Path { p in
                        let vac = engine?.vacuumOptimised ?? false
                        let bw: CGFloat = vac ? 0.42 : 0.30
                        p.move(to: CGPoint(x: w * 0.44, y: h * 0.12)); p.addLine(to: CGPoint(x: w * 0.56, y: h * 0.12))
                        p.addLine(to: CGPoint(x: w * 0.58, y: h * 0.42))
                        p.addQuadCurve(to: CGPoint(x: w * (0.5 + bw), y: h * 0.9), control: CGPoint(x: w * 0.6, y: h * 0.7))
                        p.addLine(to: CGPoint(x: w * (0.5 - bw), y: h * 0.9))
                        p.addQuadCurve(to: CGPoint(x: w * 0.42, y: h * 0.42), control: CGPoint(x: w * 0.4, y: h * 0.7))
                        p.closeSubpath()
                    }
                    .fill(steel)
                    RoundedRectangle(cornerRadius: 3).fill(Theme.steelDark).frame(width: w * 0.26, height: h * 0.2).offset(y: -h * 0.25)
                case .noseCone:
                    Path { p in
                        p.move(to: CGPoint(x: w * 0.5, y: h * 0.08))
                        p.addQuadCurve(to: CGPoint(x: w * 0.75, y: h * 0.9), control: CGPoint(x: w * 0.76, y: h * 0.35))
                        p.addLine(to: CGPoint(x: w * 0.25, y: h * 0.9))
                        p.addQuadCurve(to: CGPoint(x: w * 0.5, y: h * 0.08), control: CGPoint(x: w * 0.24, y: h * 0.35))
                    }
                    .fill(steel)
                case .fairing:
                    Path { p in
                        p.move(to: CGPoint(x: w * 0.5, y: h * 0.06))
                        p.addQuadCurve(to: CGPoint(x: w * 0.74, y: h * 0.45), control: CGPoint(x: w * 0.74, y: h * 0.18))
                        p.addLine(to: CGPoint(x: w * 0.74, y: h * 0.92)); p.addLine(to: CGPoint(x: w * 0.26, y: h * 0.92))
                        p.addLine(to: CGPoint(x: w * 0.26, y: h * 0.45))
                        p.addQuadCurve(to: CGPoint(x: w * 0.5, y: h * 0.06), control: CGPoint(x: w * 0.26, y: h * 0.18))
                    }
                    .fill(steel)
                    Rectangle().fill(Theme.glyphMid).frame(width: 1, height: h * 0.84)
                case .payload:
                    RoundedRectangle(cornerRadius: 3).fill(Theme.payloadGold).frame(width: w * 0.36, height: h * 0.4)
                    Rectangle().fill(Theme.payloadPanel).frame(width: w * 0.8, height: h * 0.12)
                case .decoupler:
                    RoundedRectangle(cornerRadius: 3).fill(Theme.glyphMid).frame(width: w * 0.7, height: h * 0.18)
                    Rectangle().fill(Theme.glyphDeep).frame(width: w * 0.7, height: 2)
                case .interstage:
                    RoundedRectangle(cornerRadius: 3).fill(steel).frame(width: w * 0.62, height: h * 0.5)
                    HStack(spacing: w * 0.36) {
                        Rectangle().fill(Theme.glyphMid).frame(width: w * 0.08, height: h * 0.16)
                        Rectangle().fill(Theme.glyphMid).frame(width: w * 0.08, height: h * 0.16)
                    }
                    .offset(y: -h * 0.12)
                case .rcs:
                    RoundedRectangle(cornerRadius: 3).fill(Theme.glyphLight).frame(width: w * 0.34, height: h * 0.4)
                    Circle().fill(Theme.glyphDeep).frame(width: w * 0.12).offset(x: w * 0.24)
                    Circle().fill(Theme.glyphDeep).frame(width: w * 0.12).offset(y: -h * 0.27)
                    Circle().fill(Theme.glyphDeep).frame(width: w * 0.12).offset(y: h * 0.27)
                }
            }
            .frame(width: w, height: h)
        }
    }
}

// MARK: shared small widgets (every screen uses these; no screen styles its own)

/// Section caption ("FUEL", "EVENTS"): small caps, tracked.
struct SectionLabel: View {
    @Environment(\.uiScale) private var s
    let text: String
    var body: some View {
        Text(text.uppercased()).font(Theme.label(7 * s)).tracking(Theme.tracking).foregroundColor(Theme.inkSoft).lineLimit(1)
    }
}

/// Panel title ("PART PROPERTIES"): small caps, tracked, light grey.
struct CardTitle: View {
    @Environment(\.uiScale) private var s
    let text: String
    var body: some View {
        Text(text.uppercased()).font(Theme.label(8.5 * s)).tracking(1.6).foregroundColor(Theme.inkSoft)
            .lineLimit(1).minimumScaleFactor(0.7)
    }
}

/// Small glyph-only button inside a panel (close, chevron, reorder, remove). Hit area ≥ 36 pt.
struct SmallIconButton: View {
    @Environment(\.uiScale) private var s
    let symbol: String
    var tint: Color = Theme.inkSoft
    let action: () -> Void
    var body: some View {
        Button {
            if Theme.isBackSymbol(symbol) { Haptics.back() } else { Haptics.tap() }
            action()
        } label: {
            Image(systemName: symbol).font(Theme.icon(10.5 * s, .light)).foregroundColor(tint)
                .frame(width: 36, height: 36).contentShape(Rectangle())
        }
        .buttonStyle(BouncyStyle())
    }
}

/// Header shared by the builder properties panel and the flight part card: glyph, name, sub line, collapse, close.
struct PartCardHeader: View {
    @Environment(\.uiScale) private var s
    let kind: CraftPartKind
    var engine: EngineModel? = nil
    let title: String
    let subtitle: String
    var open: Binding<Bool>? = nil
    let close: () -> Void
    var body: some View {
        HStack(spacing: 6 * s) {
            PartGlyph(kind: kind, engine: engine)
                .frame(width: 26 * s, height: 26 * s)
                .background(RoundedRectangle(cornerRadius: Theme.tileRadius * s, style: .continuous).fill(Theme.cardStrong))
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(Theme.title(10.5 * s)).foregroundColor(Theme.ink).lineLimit(1).minimumScaleFactor(0.6)
                Text(subtitle).font(Theme.body(8 * s)).foregroundColor(Theme.inkSoft).lineLimit(1).minimumScaleFactor(0.7)
            }
            Spacer(minLength: 2)
            if let o = open {
                SmallIconButton(symbol: o.wrappedValue ? "chevron.up" : "chevron.down") { o.wrappedValue.toggle() }
            }
            SmallIconButton(symbol: "xmark", action: close)
        }
    }
}

/// Collapsible card: title row with a chevron; the content hides when closed (small screens start closed).
struct CollapsibleCard<Content: View>: View {
    @Environment(\.uiScale) private var s
    let title: String
    var subtitle: String? = nil
    @Binding var open: Bool
    var width: CGFloat = 180
    let content: Content
    init(title: String, subtitle: String? = nil, open: Binding<Bool>, width: CGFloat = 180, @ViewBuilder _ content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self._open = open
        self.width = width
        self.content = content()
    }
    var body: some View {
        Card(padding: 8) {
            VStack(alignment: .leading, spacing: 6 * s) {
                HStack(spacing: 4 * s) {
                    VStack(alignment: .leading, spacing: 0) {
                        CardTitle(text: title)
                        if let sub = subtitle { SectionLabel(text: sub) }
                    }
                    Spacer(minLength: 2)
                    SmallIconButton(symbol: open ? "chevron.up" : "chevron.down") {
                        withAnimation(Theme.spring) { open.toggle() }
                    }
                }
                if open { content }
            }
            .frame(width: width * s, alignment: .leading)
        }
    }
}

/// Labelled switch row (tinted accent).
struct ToggleRow: View {
    @Environment(\.uiScale) private var s
    let title: String
    @Binding var isOn: Bool
    var body: some View {
        Toggle(isOn: Binding(get: { isOn }, set: { v in
            if v != isOn { Haptics.toggle(v) }
            isOn = v
        })) {
            Text(title).font(Theme.label(9.5 * s)).foregroundColor(Theme.ink).lineLimit(1).minimumScaleFactor(0.7)
        }
        .tint(Theme.accent)
        .frame(minHeight: 32)
    }
}

/// Horizontal slider row: title + value, accent slider.
struct SliderRow: View {
    @Environment(\.uiScale) private var s
    let title: String
    let valueText: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack {
                Text(title).font(Theme.label(9 * s)).foregroundColor(Theme.ink)
                Spacer()
                Text(valueText).font(Theme.number(9.5 * s)).monospacedDigit().foregroundColor(Theme.accent)
            }
            Slider(value: Binding(get: { value }, set: { v in
                let span: Double = max(range.upperBound - range.lowerBound, 1e-9)
                let a = Int(((value - range.lowerBound) / span * 10).rounded(.down))
                let b = Int(((v - range.lowerBound) / span * 10).rounded(.down))
                if a != b { Haptics.detent((v - range.lowerBound) / span) }
                value = v
            }), in: range).tint(Theme.accent)
        }
    }
}

/// Chip with a caption over a value (menus: profile, scenario, landing site).
struct ValueChip: View {
    @Environment(\.uiScale) private var s
    let title: String
    let value: String
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionLabel(text: title)
            Text(value).font(Theme.label(9 * s)).foregroundColor(Theme.ink).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 8 * s).padding(.vertical, 3 * s)
        .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: Theme.tileRadius * s, style: .continuous).fill(Theme.cardStrong))
    }
}

/// Slim vertical slider (stand altitude, flight throttle): thin track, cyan fill, mono readout, quick-set taps at the
/// ends, a detent tick every 10 % (firmer at the end stops). Drag is relative: it moves the value by the finger's
/// travel from where it touched, never jumps to the touch point.
struct VerticalSlider: View {
    @Environment(\.uiScale) private var s
    let title: String
    @Binding var value: Double                     // 0…1
    let valueText: String
    var topLabel: String = "100"
    var bottomLabel: String = "0"
    var height: CGFloat = 120
    @State private var lastTick = -1
    @State private var startValue: Double? = nil
    var body: some View {
        VStack(spacing: 3 * s) {
            SectionLabel(text: title)
            Text(valueText).font(Theme.number(9.5 * s)).monospacedDigit().foregroundColor(Theme.ink).lineLimit(1).minimumScaleFactor(0.6)
            quick(topLabel, 1)
            GeometryReader { g in
                let h = g.size.height
                let f = CGFloat(min(max(value, 0), 1))
                ZStack(alignment: .bottom) {
                    RoundedRectangle(cornerRadius: 2 * s).fill(Theme.inkFaint).frame(width: 6 * s)
                    RoundedRectangle(cornerRadius: 2 * s).fill(Theme.accent).frame(width: 6 * s, height: max(2, h * f))
                        .shadow(color: Theme.glow, radius: 3 * s)
                    // thumb line
                    RoundedRectangle(cornerRadius: 1.5 * s).fill(Theme.ink).frame(width: 22 * s, height: 3 * s)
                        .offset(y: -(h * f - 1.5 * s))
                }
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                    if startValue == nil { startValue = value }
                    let v = Double(min(1, max(0, CGFloat(startValue ?? 0) - d.translation.height / max(h, 1))))
                    value = v
                    let tick = Int((v * 10).rounded(.down))
                    if tick != lastTick {
                        if lastTick >= 0 { if tick == 0 || tick == 10 { Haptics.lock() } else { Haptics.detent(v) } }
                        lastTick = tick
                    }
                }.onEnded { _ in lastTick = -1; startValue = nil })
            }
            .frame(width: 30 * s)
            .frame(height: height * s)
            quick(bottomLabel, 0)
        }
        .padding(.vertical, 5 * s).padding(.horizontal, 4 * s)
        .background(Theme.panel(Theme.cardRadius * s))
    }
    private func quick(_ t: String, _ v: Double) -> some View {
        Button {
            Haptics.lock()
            value = v
        } label: {
            Text(t).font(Theme.number(7.5 * s)).foregroundColor(Theme.accent)
                .frame(minWidth: 36, minHeight: 24).contentShape(Rectangle())
        }
        .buttonStyle(BouncyStyle())
    }
}

/// On-screen stick (stand gimbal, manual flight). Output x / y in −1…1 (y up = +); springs back on release.
struct Joystick: View {
    @Environment(\.uiScale) private var s
    var title: String = "Gimbal"
    let onChange: (SIMD2<Double>) -> Void
    @State private var knob: CGSize = .zero
    var body: some View {
        let radius: CGFloat = 38 * s
        ZStack {
            Circle().fill(Theme.card).overlay(Circle().strokeBorder(Theme.cardStroke, lineWidth: 1))
            Circle().stroke(Theme.divider, lineWidth: 1).padding(10 * s)
            Path { p in
                p.move(to: CGPoint(x: radius, y: 8 * s)); p.addLine(to: CGPoint(x: radius, y: radius * 2 - 8 * s))
                p.move(to: CGPoint(x: 8 * s, y: radius)); p.addLine(to: CGPoint(x: radius * 2 - 8 * s, y: radius))
            }
            .stroke(Theme.divider, lineWidth: 1)
            Circle().fill(Theme.accent).frame(width: 18 * s, height: 18 * s)
                .shadow(color: Theme.glow, radius: 4 * s)
                .offset(knob)
            VStack { Spacer(); SectionLabel(text: title).padding(.bottom, 2 * s) }
        }
        .frame(width: radius * 2, height: radius * 2)
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { g in
                var v = CGSize(width: g.location.x - radius, height: g.location.y - radius)
                let l = sqrt(v.width * v.width + v.height * v.height)
                if l > radius { v.width *= radius / l; v.height *= radius / l }
                knob = v
                onChange(SIMD2(Double(v.width / radius), Double(-v.height / radius)))
            }
            .onEnded { _ in
                withAnimation(Theme.spring) { knob = .zero }
                onChange(.zero)
            })
    }
}

/// Tiny line chart (tank pressure history).
struct Sparkline: View {
    let values: [Float]
    var tint: Color = Theme.accent
    var body: some View {
        GeometryReader { geo in
            Path { p in
                guard values.count > 1 else { return }
                let lo = values.min() ?? 0, hi = values.max() ?? 1
                let span = max(hi - lo, 0.05)
                for (i, v) in values.enumerated() {
                    let x = geo.size.width * CGFloat(i) / CGFloat(values.count - 1)
                    let y = geo.size.height * (1 - CGFloat((v - lo) / span))
                    if i == 0 { p.move(to: CGPoint(x: x, y: y)) } else { p.addLine(to: CGPoint(x: x, y: y)) }
                }
            }
            .stroke(tint, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
    }
}

/// Mission steps as chunky dots on a line (replaces the webcast arc): passed = accent, current pulses.
struct StepTimeline: View {
    @Environment(\.uiScale) private var s
    let events: [String]
    let progress: Double                   // 0 … events.count − 1
    var body: some View {
        HStack(spacing: 0) {
            ForEach(0..<events.count, id: \.self) { i in
                let passed = progress >= Double(i)
                VStack(spacing: 2 * s) {
                    Circle().fill(passed ? Theme.accent : Theme.inkFaint).frame(width: 9 * s, height: 9 * s)
                        .overlay(Circle().stroke(Theme.cardStrong, lineWidth: 1.5))
                    Text(events[i]).font(Theme.label(6.5 * s)).foregroundColor(passed ? Theme.ink : Theme.inkSoft)
                        .lineLimit(1).minimumScaleFactor(0.6)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .background(
            GeometryReader { g in
                let n = CGFloat(max(events.count, 1))
                let x0 = g.size.width / n / 2
                let span = g.size.width - 2 * x0
                let f = CGFloat(min(max(progress, 0), Double(max(events.count - 1, 1)))) / CGFloat(max(events.count - 1, 1))
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.inkFaint).frame(width: span, height: 3 * s)
                    Capsule().fill(Theme.primaryGradient).frame(width: span * f, height: 3 * s)
                }
                .offset(x: x0, y: 3 * s)
            }
        )
    }
}

/// Text placed directly on the 3-D scene (titles, the flight clock): white with a legibility shadow.
struct SceneText: View {
    @Environment(\.uiScale) private var s
    let text: String
    var size: CGFloat = 11
    var soft = false
    var numeric = false
    var body: some View {
        Text(text).font(numeric ? Theme.number(size * s) : (soft ? Theme.body(size * s) : Theme.title(size * s)))
            .monospacedDigit()
            .foregroundColor(soft ? Theme.onSceneSoft : Theme.onScene)
            .lineLimit(1)
            .shadow(color: Theme.sceneShadow, radius: 2)
    }
}

/// Text field (names: actions, the craft).
struct InputField: View {
    @Environment(\.uiScale) private var s
    let placeholder: String
    @Binding var text: String
    var onSubmit: () -> Void = {}
    var body: some View {
        TextField(placeholder, text: $text)
            .font(Theme.title(11 * s))
            .foregroundColor(Theme.ink)
            .tint(Theme.accent)
            .textInputAutocapitalization(.words)
            .disableAutocorrection(true)
            .submitLabel(.done)
            .onSubmit(onSubmit)
            .padding(.horizontal, 8 * s)
            .frame(height: 30 * s)
            .background(RoundedRectangle(cornerRadius: Theme.tileRadius * s, style: .continuous).fill(Theme.cardStrong))
            .overlay(RoundedRectangle(cornerRadius: Theme.tileRadius * s, style: .continuous)
                .strokeBorder(text.isEmpty ? Theme.cardStroke : Theme.accent.opacity(0.7), lineWidth: 1))
    }
}

/// Numbered badge (action groups, stages): small square, mono digit.
struct NumberBadge: View {
    @Environment(\.uiScale) private var s
    let number: Int
    var tint: Color = Theme.accent
    var size: CGFloat = 18
    var body: some View {
        Text("\(number)").font(Theme.number(size * 0.55 * s)).foregroundColor(Theme.onAccent)
            .frame(width: size * s, height: size * s)
            .background(RoundedRectangle(cornerRadius: 3 * s, style: .continuous).fill(tint))
    }
}

/// Modal panel over a dark scrim (tap outside to dismiss): pre-launch check, sheets, start chooser.
struct ModalCard<Content: View>: View {
    @Environment(\.uiScale) private var s
    let dismiss: () -> Void
    let content: Content
    init(dismiss: @escaping () -> Void, @ViewBuilder _ content: () -> Content) {
        self.dismiss = dismiss
        self.content = content()
    }
    var body: some View {
        ZStack {
            Theme.scrim.ignoresSafeArea().onTapGesture { Haptics.back(); dismiss() }
            Card(padding: 12) { content }
        }
        .transition(.opacity.combined(with: .scale(scale: 0.97)))
    }
}

// MARK: flight controls (manual flight: control pod tiles, hold tiles, steering-ring markers)

/// Compact square control tile (manual-flight pod: rings, RCS, translate, fine, roll). Icon + tiny label inside.
struct ControlTile: View {
    @Environment(\.uiScale) private var s
    let symbol: String
    let label: String
    var active = false
    var toggles = false
    var enabled = true
    let action: () -> Void
    var body: some View {
        Button {
            if toggles { Haptics.toggle(!active) } else { Haptics.tap() }
            action()
        } label: {
            tileFace(symbol: symbol, label: label, active: active, s: s)
                .frame(minWidth: Theme.minTap, minHeight: Theme.minTap)
                .contentShape(Rectangle())
        }
        .buttonStyle(BouncyStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : Theme.dimmed)
    }
}

/// Same look, active while held (RCS translate fore / aft).
struct HoldTile: View {
    @Environment(\.uiScale) private var s
    let symbol: String
    let label: String
    let onChange: (Bool) -> Void
    @State private var pressed = false
    var body: some View {
        tileFace(symbol: symbol, label: label, active: pressed, s: s)
            .scaleEffect(pressed ? 0.92 : 1)
            .animation(Theme.spring, value: pressed)
            .frame(minWidth: Theme.minTap, minHeight: Theme.minTap)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    if !pressed { pressed = true; Haptics.tap(); onChange(true) }
                }
                .onEnded { _ in
                    pressed = false
                    onChange(false)
                })
    }
}

private func tileFace(symbol: String, label: String, active: Bool, s: CGFloat) -> some View {
    VStack(spacing: 1) {
        Image(systemName: symbol).font(Theme.icon(12 * s, .light))
        Text(label.uppercased()).font(Theme.label(5.8 * s)).tracking(0.5).lineLimit(1).minimumScaleFactor(0.6)
    }
    .foregroundColor(active ? Theme.onAccent : Theme.ink)
    .frame(width: 38 * s, height: 36 * s)
    .background(
        RoundedRectangle(cornerRadius: Theme.buttonRadius * s, style: .continuous)
            .fill(active ? Theme.accent : Theme.card)
            .overlay(RoundedRectangle(cornerRadius: Theme.buttonRadius * s, style: .continuous)
                .strokeBorder(active ? Color.clear : Theme.cardStroke, lineWidth: 1))
            .shadow(color: active ? Theme.glow : Color.clear, radius: 4 * s)
    )
}

/// Marker on the steering rings (GameEngine projects them), Juno style: small flat chevrons / triangles.
/// "pitch" / "heading" = the draggable target handles (cyan / orange triangles pointing at the ring), "nose" = where
/// the craft points (small open diamond), "pro" = prograde (green chevron), "retro" = retrograde (pink chevron).
struct SteeringMarker: View {
    @Environment(\.uiScale) private var s
    let kind: String
    var body: some View {
        switch kind {
        case "pitch", "heading":
            let tint: Color = kind == "pitch" ? Theme.accent : Theme.warn
            MarkerTriangle()
                .fill(tint)
                .overlay(MarkerTriangle().stroke(Theme.onScene.opacity(0.55), lineWidth: 0.75))
                .frame(width: 12 * s, height: 11 * s)
                .shadow(color: tint.opacity(0.6), radius: 3 * s)
        case "nose":
            Rectangle().stroke(Theme.onScene, lineWidth: 1.2)
                .frame(width: 7 * s, height: 7 * s).rotationEffect(.degrees(45))
                .shadow(color: Theme.sceneShadow, radius: 1.5)
        case "pro":
            MarkerChevron().stroke(Theme.good, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .frame(width: 12 * s, height: 8 * s)
                .shadow(color: Theme.good.opacity(0.6), radius: 2.5 * s)
        default:
            MarkerChevron().stroke(Theme.danger, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .frame(width: 12 * s, height: 8 * s).rotationEffect(.degrees(180))
                .shadow(color: Theme.danger.opacity(0.6), radius: 2.5 * s)
        }
    }
}

/// Flat triangle (steering target handles, gizmo cones).
struct MarkerTriangle: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.midX, y: r.maxY)); p.addLine(to: CGPoint(x: r.minX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
        p.closeSubpath()
        return p
    }
}

/// Open chevron (prograde / retrograde markers).
struct MarkerChevron: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.maxY)); p.addLine(to: CGPoint(x: r.midX, y: r.minY)); p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        return p
    }
}

// MARK: Juno-style rails, property panels, tooltips (builder; reusable by any screen)

/// Slim vertical icon rail on a screen edge (Juno): a dark strip holding small square icon buttons.
struct Rail<Content: View>: View {
    @Environment(\.uiScale) private var s
    let content: Content
    init(@ViewBuilder _ content: () -> Content) { self.content = content() }
    var body: some View {
        VStack(spacing: 3 * s) { content }
            .padding(.vertical, 5 * s)
            .frame(width: Theme.railWidth * s)
            .background(Theme.panel(Theme.cardRadius * s))
    }
}

/// Rail button: thin line icon, cyan fill when active, optional tiny badge (symmetry ×N). Tooltip on long press.
struct RailButton: View {
    @Environment(\.uiScale) private var s
    let symbol: String
    var active = false
    var accent = false                        // the primary glyph (launch ▶) drawn cyan even when idle
    var badge: String? = nil
    var enabled = true
    var toggles = false
    var tip: String? = nil
    let action: () -> Void
    var body: some View {
        Button {
            if toggles { Haptics.toggle(!active) } else if Theme.isBackSymbol(symbol) { Haptics.back() } else if accent { Haptics.primary() } else { Haptics.tap() }
            if let t = tip { Tooltips.shared.show(t) }
            action()
        } label: {
            Image(systemName: symbol)
                .font(Theme.icon(accent ? 17 * s : 15 * s, accent ? .medium : .light))
                .foregroundColor(active ? Theme.onAccent : (accent ? Theme.accent : Theme.ink))
                .frame(width: (Theme.railButton - 4) * s, height: (Theme.railButton - 4) * s)
                .background(RoundedRectangle(cornerRadius: (Theme.buttonRadius - 1) * s, style: .continuous)
                    .fill(active ? Theme.accent : Color.clear)
                    .shadow(color: active ? Theme.glow : Color.clear, radius: 4 * s))
                .overlay(alignment: .bottomTrailing) {
                    if let b = badge {
                        Text(b).font(Theme.number(6.5 * s)).foregroundColor(active ? Theme.onAccent : Theme.accent)
                            .padding(.horizontal, 1.5 * s).offset(x: 2 * s, y: 1 * s)
                    }
                }
                .frame(width: Theme.railWidth * s, height: max(Theme.railButton * s, 32))
                .contentShape(Rectangle())
        }
        .buttonStyle(BouncyStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : Theme.dimmed)
    }
}

/// Small square toggle (bottom-right cluster: move hand, snap link, undo, redo).
struct SquareToggle: View {
    @Environment(\.uiScale) private var s
    let symbol: String
    var active = false
    var enabled = true
    var toggles = true
    var tip: String? = nil
    let action: () -> Void
    var body: some View {
        Button {
            if toggles { Haptics.toggle(!active) } else if Theme.isBackSymbol(symbol) { Haptics.back() } else { Haptics.tap() }
            if let t = tip { Tooltips.shared.show(t) }
            action()
        } label: {
            Image(systemName: symbol).font(Theme.icon(13 * s, .light))
                .foregroundColor(active ? Theme.onAccent : Theme.ink)
                .frame(width: 30 * s, height: 30 * s)
                .background(RoundedRectangle(cornerRadius: 3 * s, style: .continuous).fill(active ? Theme.accent : Theme.card)
                    .overlay(RoundedRectangle(cornerRadius: 3 * s, style: .continuous).strokeBorder(active ? Color.clear : Theme.cardStroke, lineWidth: 1)))
                .frame(minWidth: 38, minHeight: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(BouncyStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : Theme.dimmed)
    }
}

/// Side panel with a tracked small-caps title bar and a close glyph (PART PROPERTIES, STRUCTURAL, STAGES…).
struct SidePanel<Content: View>: View {
    @Environment(\.uiScale) private var s
    let title: String
    var width: CGFloat = 196
    var close: (() -> Void)? = nil
    let content: Content
    init(title: String, width: CGFloat = 196, close: (() -> Void)? = nil, @ViewBuilder _ content: () -> Content) {
        self.title = title
        self.width = width
        self.close = close
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 2) {
                CardTitle(text: title)
                Spacer(minLength: 2)
                if let c = close { SmallIconButton(symbol: "xmark", action: c).frame(height: 24 * s) }
            }
            .padding(.leading, 8 * s)
            .frame(height: 26 * s)
            Rectangle().fill(Theme.divider).frame(height: 1)
            content
                .padding(.horizontal, 7 * s)
                .padding(.vertical, 5 * s)
        }
        .frame(width: width * s, alignment: .leading)
        .background(Theme.panel(Theme.cardRadius * s))
    }
}

/// Collapsible section inside a properties panel ("▼ RESIZABLE PART"), Juno style: a full-width header strip.
struct PropSection<Content: View>: View {
    @Environment(\.uiScale) private var s
    let title: String
    @State private var open: Bool
    let content: Content
    init(_ title: String, open: Bool = true, @ViewBuilder _ content: () -> Content) {
        self.title = title
        self._open = State(initialValue: open)
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 4 * s) {
            Button {
                Haptics.tap()
                withAnimation(Theme.spring) { open.toggle() }
            } label: {
                HStack(spacing: 5 * s) {
                    Image(systemName: open ? "arrowtriangle.down.fill" : "arrowtriangle.right.fill")
                        .font(Theme.icon(6 * s)).foregroundColor(Theme.inkSoft)
                    Text(title.uppercased()).font(Theme.label(7.5 * s)).tracking(Theme.tracking).foregroundColor(Theme.ink).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 6 * s)
                .frame(height: 20 * s)
                .background(Rectangle().fill(Theme.cardStrong))
                .frame(minHeight: 30)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if open {
                VStack(alignment: .leading, spacing: 4 * s) { content }
                    .padding(.horizontal, 3 * s)
                    .transition(.opacity)
            }
        }
    }
}

/// Key / value line in a properties panel (Mass 430 kg).
struct PropRow: View {
    @Environment(\.uiScale) private var s
    let k: String
    let v: String
    var tint: Color = Theme.ink
    var tip: String? = nil
    var body: some View {
        HStack(spacing: 4) {
            Text(k).font(Theme.body(8.5 * s)).foregroundColor(Theme.inkSoft).lineLimit(1)
            Spacer(minLength: 4)
            Text(v).font(Theme.number(8.5 * s)).monospacedDigit().foregroundColor(tint).lineLimit(1).minimumScaleFactor(0.7)
        }
        .frame(minHeight: 18 * s)
        .contentShape(Rectangle())
        .onTapGesture { if let t = tip { Tooltips.shared.show(t) } }
    }
}

/// "< value >" stepper row (Activation Group < None >, Propellant < Methalox >).
struct PropStepper: View {
    @Environment(\.uiScale) private var s
    let title: String
    let value: String
    var tint: Color = Theme.ink
    var tip: String? = nil
    let step: (Int) -> Void
    var body: some View {
        HStack(spacing: 2 * s) {
            Text(title).font(Theme.body(8.5 * s)).foregroundColor(Theme.inkSoft).lineLimit(1).minimumScaleFactor(0.7)
            Spacer(minLength: 2)
            arrow("chevron.left", -1)
            Text(value).font(Theme.label(8.5 * s)).foregroundColor(tint).lineLimit(1).minimumScaleFactor(0.6)
                .frame(minWidth: 64 * s)
            arrow("chevron.right", 1)
        }
        .frame(minHeight: 24 * s)
    }
    private func arrow(_ sym: String, _ d: Int) -> some View {
        Button {
            Haptics.detent(d > 0 ? 0.7 : 0.4)
            if let t = tip { Tooltips.shared.show(t) }
            step(d)
        } label: {
            Image(systemName: sym).font(Theme.icon(9 * s, .light)).foregroundColor(Theme.inkSoft)
                .frame(width: 22 * s, height: 22 * s)
                .background(RoundedRectangle(cornerRadius: 3 * s).fill(Theme.inkFaint))
                .frame(minWidth: 32, minHeight: 32).contentShape(Rectangle())
        }
        .buttonStyle(BouncyStyle())
    }
}

/// Thin cyan slider row with the value at the right (Open Angle 150°). `set(value, phase)`: 0 began, 1 moving,
/// 2 ended (one undo step per scrub). Tick every 10 %.
struct PropSlider: View {
    @Environment(\.uiScale) private var s
    let title: String
    let valueText: String
    let value: Double
    let range: ClosedRange<Double>
    var tip: String? = nil
    let set: (Double, Int) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).font(Theme.body(8.5 * s)).foregroundColor(Theme.inkSoft).lineLimit(1)
                Spacer()
                Text(valueText).font(Theme.number(8.5 * s)).monospacedDigit().foregroundColor(Theme.ink)
            }
            Slider(value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) }, set: { v in
                       let span: Double = max(range.upperBound - range.lowerBound, 1e-9)
                       let a = Int(((value - range.lowerBound) / span * 10).rounded(.down))
                       let b = Int(((v - range.lowerBound) / span * 10).rounded(.down))
                       if a != b { Haptics.detent((v - range.lowerBound) / span) }
                       set(v, 1)
                   }),
                   in: range, onEditingChanged: { editing in
                       if editing, let t = tip { Tooltips.shared.show(t) }
                       set(value, editing ? 0 : 2)
                   })
                .tint(Theme.accent)
                .controlSize(.mini)
                .frame(height: 22 * s)
        }
    }
}

/// Switch row (small, cyan when on).
struct PropToggle: View {
    @Environment(\.uiScale) private var s
    let title: String
    let isOn: Bool
    var tip: String? = nil
    let set: (Bool) -> Void
    var body: some View {
        Button {
            Haptics.toggle(!isOn)
            if let t = tip { Tooltips.shared.show(t) }
            set(!isOn)
        } label: {
            HStack {
                Text(title).font(Theme.body(8.5 * s)).foregroundColor(Theme.inkSoft).lineLimit(1)
                Spacer()
                RoundedRectangle(cornerRadius: 2 * s).fill(isOn ? Theme.accent : Theme.inkFaint)
                    .frame(width: 14 * s, height: 14 * s)
                    .overlay(RoundedRectangle(cornerRadius: 2 * s).strokeBorder(Theme.cardStroke, lineWidth: 1))
            }
            .frame(minHeight: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Tooltip text shown as a small dark caption at the bottom centre when a setting is touched (Juno).
final class Tooltips: ObservableObject {
    static let shared = Tooltips()
    @Published private(set) var text: String? = nil
    private var token = 0
    func show(_ t: String) {
        token += 1
        let mine = token
        text = t
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { [weak self] in
            guard let self = self, self.token == mine else { return }
            self.text = nil
        }
    }
}

struct TooltipBar: View {
    @Environment(\.uiScale) private var s
    @ObservedObject var tips = Tooltips.shared
    var body: some View {
        Group {
            if let t = tips.text {
                Text(t).font(Theme.body(8.5 * s)).foregroundColor(Theme.ink).multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.horizontal, 10 * s).padding(.vertical, 4 * s)
                    .frame(maxWidth: 300 * s)
                    .background(Theme.panel(Theme.tileRadius * s))
                    .transition(.opacity)
            }
        }
        .animation(Theme.spring, value: tips.text)
        .allowsHitTesting(false)
    }
}

/// Part tile in the add-part grid: glyph on a dark square, tiny name.
struct PartTile: View {
    @Environment(\.uiScale) private var s
    let kind: CraftPartKind
    var engine: EngineModel? = nil
    var dot: Color? = nil
    let name: String
    var carrying = false
    var body: some View {
        VStack(spacing: 1) {
            PartGlyph(kind: kind, engine: engine)
                .frame(width: 30 * s, height: 30 * s)
                .overlay(alignment: .bottomTrailing) {
                    if let d = dot { Circle().fill(d).frame(width: 6 * s, height: 6 * s) }
                }
            Text(name).font(Theme.label(6.5 * s)).foregroundColor(Theme.inkSoft).lineLimit(1).minimumScaleFactor(0.6)
        }
        .frame(width: 50 * s, height: 50 * s)
        .background(RoundedRectangle(cornerRadius: Theme.tileRadius * s, style: .continuous)
            .fill(carrying ? Theme.accentWash : Theme.cardStrong))
        .overlay(RoundedRectangle(cornerRadius: Theme.tileRadius * s, style: .continuous)
            .strokeBorder(carrying ? Theme.accent : Theme.cardStroke, lineWidth: 1))
    }
}

/// Gizmo cone (Juno handles on the selected part): flat triangle with a soft glow, pointing along `angle` (deg, 0 = up).
struct GizmoCone: View {
    @Environment(\.uiScale) private var s
    var tint: Color = Theme.accent
    var angle: Double = 0
    var body: some View {
        MarkerTriangle().fill(tint)
            .frame(width: 14 * s, height: 13 * s)
            .rotationEffect(.degrees(180 + angle))
            .shadow(color: tint.opacity(0.6), radius: 3 * s)
    }
}

/// Small square icon handle in the gizmo cluster (move hand, roll, copy, delete).
struct GizmoIcon: View {
    @Environment(\.uiScale) private var s
    let symbol: String
    var tint: Color = Theme.ink
    var body: some View {
        Image(systemName: symbol).font(Theme.icon(9.5 * s, .regular)).foregroundColor(tint)
            .frame(width: 20 * s, height: 20 * s)
            .background(RoundedRectangle(cornerRadius: 3 * s).fill(Theme.card)
                .overlay(RoundedRectangle(cornerRadius: 3 * s).strokeBorder(Theme.cardStroke, lineWidth: 1)))
    }
}

// MARK: renderer failure

/// Shown over the (black) scene when the renderer's required GPU core could not start (RendererError): the app keeps
/// running instead of crashing. Centered card, title + message, no actions.
struct RenderErrorCard: View {
    @Environment(\.uiScale) private var s
    let message: String
    var body: some View {
        Card(padding: 14) {
            VStack(alignment: .leading, spacing: 6 * s) {
                CardTitle(text: "Graphics unavailable")
                Text(message).font(Theme.body(10 * s)).foregroundColor(Theme.ink).fixedSize(horizontal: false, vertical: true)
                Text("Restart the app. If it keeps happening, free some memory or update iOS.")
                    .font(Theme.body(9 * s)).foregroundColor(Theme.inkSoft).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 320 * s, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
