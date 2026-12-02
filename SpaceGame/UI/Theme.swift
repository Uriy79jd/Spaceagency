import SwiftUI
import UIKit

// ONE place for the look (Ren 2026-12-02: theme still being decided). Every colour, font, size and the shared
// widgets (cards, icon buttons, the launch button, pills, segmented pills, gauges, draggable panels, toasts,
// haptics) live here; screens only compose them. Current placeholder = the approved mockup direction
// (ui_mockup_game.png): white rounded cards with soft shadows, chunky rounded-square icon buttons, cyan → electric
// blue glowing primary button, bold rounded sans, compact for phones. Swap the tokens below to re-theme.

enum Theme {
    // MARK: colours
    static let card = Color(red: 0.97, green: 0.98, blue: 0.99).opacity(0.94)
    static let cardStrong = Color.white
    static let cardStroke = Color.white.opacity(0.9)
    static let ink = Color(red: 0.11, green: 0.14, blue: 0.20)
    static let inkSoft = Color(red: 0.11, green: 0.14, blue: 0.20).opacity(0.55)
    static let inkFaint = Color(red: 0.11, green: 0.14, blue: 0.20).opacity(0.12)
    /// RGB shared with the renderer (Engine/StyleTokens.swift: steering rings use the same blue / orange / green).
    static func rgb(_ v: SIMD3<Double>) -> Color { Color(red: v.x, green: v.y, blue: v.z) }
    static let accent = rgb(StyleTokens.accent)            // = the 3-D tap pulse blue, the pitch ring
    static let accentBright = rgb(StyleTokens.accentBright)
    static let warn = rgb(StyleTokens.warn)                // = the heading ring
    static let danger = rgb(StyleTokens.danger)            // = retrograde
    static let good = rgb(StyleTokens.good)                // = prograde
    static let shadow = Color.black.opacity(0.22)
    static let scrim = Color.black.opacity(0.25)
    static let primaryGradient = LinearGradient(colors: [accentBright, accent], startPoint: .topLeading, endPoint: .bottomTrailing)
    /// Selected-row / carried-tile wash, glow halo of accent elements, a pill on a filled accent surface.
    static let accentWash = accent.opacity(0.13)
    static let glow = accentBright.opacity(0.65)
    static let onAccentWash = Color.white.opacity(0.3)
    /// Text / glyphs on a filled accent, danger or gradient surface.
    static let onAccent = Color.white
    /// Text drawn straight over the 3-D scene (clock, titles, labels under icon buttons) + its legibility shadow.
    static let onScene = Color.white
    static let onSceneSoft = Color.white.opacity(0.78)
    static let sceneShadow = Color.black.opacity(0.65)
    /// Menu backdrop: darkens the left side behind the title over the 3-D Earth.
    static let menuScrim = LinearGradient(colors: [Color.black.opacity(0.55), Color.black.opacity(0.0)], startPoint: .leading, endPoint: .trailing)
    /// Disabled / spent element opacity, and the "off" fill (engine switched off, empty dot).
    static let dimmed: Double = 0.45
    static let inactive = Color(red: 0.11, green: 0.14, blue: 0.20).opacity(0.28)
    static let idle = Color.white
    /// Map / vehicle markers: the vehicle you control vs the others.
    static let markerFocused = accentBright
    static let markerOther = warn
    /// Thin bevel on the glowing primary.
    static let bevel = LinearGradient(colors: [Color.white.opacity(0.8), Color.white.opacity(0.0), Color.black.opacity(0.15)],
                                      startPoint: .top, endPoint: .bottom)
    /// Stainless part thumbnails (PartGlyph).
    static let steel = LinearGradient(colors: [Color(white: 0.95), Color(white: 0.62), Color(white: 0.88)],
                                      startPoint: .leading, endPoint: .trailing)
    static let steelLine = Color(white: 0.5)
    static let steelDark = Color(white: 0.35)
    static let glyphMid = Color(white: 0.42)
    static let glyphDeep = Color(white: 0.22)
    static let glyphLight = Color(white: 0.92)
    static let payloadGold = Color(red: 0.86, green: 0.66, blue: 0.25)
    static let payloadPanel = Color(red: 0.15, green: 0.2, blue: 0.4)

    /// Propellant colour (fuel bars, inspector pills).
    static func fuel(_ name: String) -> Color {
        switch name.lowercased() {
        case "kerolox": return Color(red: 0.95, green: 0.62, blue: 0.15)
        case "hydrolox": return Color(red: 0.55, green: 0.40, blue: 0.95)
        default: return Color(red: 0.18, green: 0.70, blue: 0.95)          // methalox
        }
    }

    // MARK: type (rounded, bold display)
    static func display(_ s: CGFloat) -> Font { .system(size: s, weight: .heavy, design: .rounded) }
    static func title(_ s: CGFloat) -> Font { .system(size: s, weight: .bold, design: .rounded) }
    static func label(_ s: CGFloat) -> Font { .system(size: s, weight: .semibold, design: .rounded) }
    static func body(_ s: CGFloat) -> Font { .system(size: s, weight: .medium, design: .rounded) }
    static func number(_ s: CGFloat) -> Font { .system(size: s, weight: .bold, design: .rounded) }
    /// SF Symbol glyphs (icon buttons, close / chevron, steppers).
    static func icon(_ s: CGFloat, _ w: Font.Weight = .bold) -> Font { .system(size: s, weight: w, design: .rounded) }

    // MARK: metrics (multiplied by the UI scale)
    static let cardRadius: CGFloat = 16
    static let tileRadius: CGFloat = 13
    static let buttonRadius: CGFloat = 12
    static let minTap: CGFloat = 44
    static let spring = Animation.spring(response: 0.28, dampingFraction: 0.72)

    /// UI scale from the screen height (375 pt small phones … 440 pt big ones) and the Settings size.
    static func scale(for size: CGSize) -> CGFloat {
        let h = min(size.width, size.height)
        let base = min(max(h / 414, 0.82), 1.08)
        return base * CGFloat(GameSettings.uiScale)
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
            .padding(padding * s)
            .background(
                RoundedRectangle(cornerRadius: Theme.cardRadius * s, style: .continuous)
                    .fill(Theme.card)
                    .shadow(color: Theme.shadow, radius: 8 * s, x: 0, y: 3 * s)
            )
            .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius * s, style: .continuous).stroke(Theme.cardStroke, lineWidth: 1))
    }
}

// MARK: buttons

/// Chunky rounded-square icon button with a small label under it (top bars).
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
            VStack(spacing: 2 * s) {
                Image(systemName: symbol)
                    .font(Theme.icon(16 * s))
                    .foregroundColor(active ? Theme.onAccent : Theme.accent)
                    .frame(width: 38 * s, height: 38 * s)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.buttonRadius * s, style: .continuous)
                            .fill(active ? AnyShapeStyle(Theme.primaryGradient) : AnyShapeStyle(Theme.cardStrong))
                            .shadow(color: Theme.shadow, radius: 4 * s, x: 0, y: 2 * s)
                    )
                if let l = label {
                    Text(l).font(Theme.label(8.5 * s)).foregroundColor(Theme.onScene)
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

/// Press feedback: squash + spring back.
struct BouncyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(Theme.spring, value: configuration.isPressed)
    }
}

/// The big glowing primary action (LAUNCH, PLAY).
struct GlowButton: View {
    @Environment(\.uiScale) private var s
    let title: String
    var symbol: String? = nil
    var enabled = true
    var height: CGFloat = 44
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.primary()
            action()
        } label: {
            HStack(spacing: 6 * s) {
                Text(title).font(Theme.display(16 * s)).foregroundColor(Theme.onAccent).lineLimit(1).fixedSize()
                if let sy = symbol { Image(systemName: sy).font(Theme.icon(14 * s, .heavy)).foregroundColor(Theme.onAccent) }
            }
            .padding(.horizontal, 18 * s)
            .frame(height: height * s)
            .background(
                RoundedRectangle(cornerRadius: 14 * s, style: .continuous)
                    .fill(Theme.primaryGradient)
                    .overlay(
                        // bevel: light top edge, darker bottom
                        RoundedRectangle(cornerRadius: 14 * s, style: .continuous)
                            .stroke(Theme.bevel, lineWidth: 1.5)
                    )
                    .shadow(color: Theme.accentBright.opacity(enabled ? 0.75 : 0), radius: 10 * s)
                    .shadow(color: Theme.shadow, radius: 4 * s, x: 0, y: 3 * s)
            )
            .frame(minHeight: Theme.minTap)
            .contentShape(Rectangle())
        }
        .buttonStyle(BouncyStyle())
        .disabled(!enabled)
        .saturation(enabled ? 1 : 0)
        .opacity(enabled ? 1 : 0.6)
    }
}

/// Flat secondary button (white card style).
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
                if let sy = symbol { Image(systemName: sy).font(Theme.icon(11 * s)) }
                Text(title).font(Theme.label(11 * s)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundColor(filled ? Theme.onAccent : tint)
            .padding(.horizontal, 10 * s)
            .frame(maxWidth: .infinity)
            .frame(height: 30 * s)
            .background(RoundedRectangle(cornerRadius: 10 * s, style: .continuous).fill(filled ? AnyShapeStyle(tint) : AnyShapeStyle(tint.opacity(0.12))))
            .frame(minHeight: Theme.minTap)
            .contentShape(Rectangle())
        }
        .buttonStyle(BouncyStyle())
    }
}

// MARK: pills

/// Stat pill (bottom centre): small caption over a bold number.
struct StatPill: View {
    @Environment(\.uiScale) private var s
    let title: String
    let value: String
    var tint: Color = Theme.ink
    var body: some View {
        VStack(spacing: 0) {
            Text(title.uppercased()).font(Theme.label(7.5 * s)).foregroundColor(Theme.inkSoft).lineLimit(1)
            Text(value).font(Theme.number(13 * s)).monospacedDigit().foregroundColor(tint).lineLimit(1).minimumScaleFactor(0.6)
        }
        .padding(.horizontal, 10 * s)
        .frame(minWidth: 62 * s)
        .frame(height: 36 * s)
        .background(Capsule().fill(Theme.card).shadow(color: Theme.shadow, radius: 5 * s, x: 0, y: 2 * s))
    }
}

/// Segmented pills (fuel type, options).
struct SegmentedPills: View {
    @Environment(\.uiScale) private var s
    let options: [String]
    let selected: Int
    var tints: [Color]? = nil
    let pick: (Int) -> Void
    var body: some View {
        HStack(spacing: 2 * s) {
            ForEach(Array(options.enumerated()), id: \.offset) { i, o in
                let on = i == selected
                let tint: Color = tints.map { $0[min(i, $0.count - 1)] } ?? Theme.accent
                Button {
                    Haptics.tap()
                    pick(i)
                } label: {
                    Text(o.uppercased()).font(Theme.label(8 * s)).lineLimit(1).minimumScaleFactor(0.6)
                        .foregroundColor(on ? Theme.onAccent : Theme.inkSoft)
                        .frame(maxWidth: .infinity).frame(height: 24 * s)
                        .background(Capsule().fill(on ? tint : Color.clear))
                        .frame(minHeight: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(BouncyStyle())
            }
        }
        .padding(2 * s)
        .background(Capsule().fill(Theme.inkFaint))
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

/// Chunky circular gauge: thick arc, bold number in the middle.
struct RingGauge: View {
    @Environment(\.uiScale) private var s
    let title: String
    let value: String
    let unit: String
    let fraction: Double
    var tint: Color = Theme.accent
    var size: CGFloat = 64
    var body: some View {
        ZStack {
            Circle().fill(Theme.cardStrong)
            Circle().trim(from: 0, to: 0.75).stroke(Theme.inkFaint, style: StrokeStyle(lineWidth: 6 * s, lineCap: .round))
                .rotationEffect(.degrees(135)).padding(5 * s)
            Circle().trim(from: 0, to: 0.75 * max(0, min(1, fraction)))
                .stroke(tint, style: StrokeStyle(lineWidth: 6 * s, lineCap: .round))
                .rotationEffect(.degrees(135)).padding(5 * s)
                .animation(.easeOut(duration: 0.3), value: fraction)
            VStack(spacing: 0) {
                Text(title.uppercased()).font(Theme.label(6.5 * s)).foregroundColor(Theme.inkSoft).lineLimit(1)
                Text(value).font(Theme.number(13 * s)).monospacedDigit().foregroundColor(Theme.ink).lineLimit(1).minimumScaleFactor(0.5)
                Text(unit).font(Theme.label(6.5 * s)).foregroundColor(Theme.inkSoft).lineLimit(1)
            }
            .padding(.horizontal, 10 * s)
        }
        .frame(width: size * s, height: size * s)
        .shadow(color: Theme.shadow, radius: 4 * s, x: 0, y: 2 * s)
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
        Text(text).font(Theme.label(11 * s)).foregroundColor(Theme.ink)
            .padding(.horizontal, 14 * s).frame(height: 30 * s)
            .background(Capsule().fill(Theme.cardStrong).shadow(color: Theme.shadow, radius: 6 * s, x: 0, y: 2 * s))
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

/// Section caption inside a card ("FUEL", "EVENTS", "THROTTLE").
struct SectionLabel: View {
    @Environment(\.uiScale) private var s
    let text: String
    var body: some View {
        Text(text.uppercased()).font(Theme.label(7.5 * s)).foregroundColor(Theme.inkSoft).lineLimit(1)
    }
}

/// Card title (bold, ink).
struct CardTitle: View {
    @Environment(\.uiScale) private var s
    let text: String
    var body: some View {
        Text(text.uppercased()).font(Theme.display(10 * s)).foregroundColor(Theme.ink).lineLimit(1).minimumScaleFactor(0.7)
    }
}

/// Small glyph-only button inside a card (close, chevron, reorder, remove). Hit area ≥ 36 pt.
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
            Image(systemName: symbol).font(Theme.icon(11 * s)).foregroundColor(tint)
                .frame(width: 36, height: 36).contentShape(Rectangle())
        }
        .buttonStyle(BouncyStyle())
    }
}

/// Card header shared by the builder inspector and the flight part card: glyph tile, name, sub line, collapse, close.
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
                .frame(width: 34 * s, height: 34 * s)
                .background(RoundedRectangle(cornerRadius: 10 * s, style: .continuous).fill(Theme.accent.opacity(0.12)))
            VStack(alignment: .leading, spacing: 0) {
                Text(title.uppercased()).font(Theme.display(11.5 * s)).foregroundColor(Theme.ink).lineLimit(1).minimumScaleFactor(0.6)
                Text(subtitle).font(Theme.body(8.5 * s)).foregroundColor(Theme.inkSoft).lineLimit(1).minimumScaleFactor(0.7)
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
            Text(value.uppercased()).font(Theme.label(9 * s)).foregroundColor(Theme.ink).lineLimit(1).minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 8 * s).padding(.vertical, 3 * s)
        .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10 * s, style: .continuous).fill(Theme.inkFaint.opacity(0.6)))
    }
}

/// Chunky vertical slider (altitude on the stand; the flight throttle later): rounded track, gradient fill,
/// value readout, quick-set taps at the ends, a haptic tick every 10 %.
struct VerticalSlider: View {
    @Environment(\.uiScale) private var s
    let title: String
    @Binding var value: Double                     // 0…1
    let valueText: String
    var topLabel: String = "100"
    var bottomLabel: String = "0"
    var height: CGFloat = 120
    @State private var lastTick = -1
    var body: some View {
        VStack(spacing: 4 * s) {
            SectionLabel(text: title)
            Text(valueText).font(Theme.number(10 * s)).monospacedDigit().foregroundColor(Theme.ink).lineLimit(1).minimumScaleFactor(0.6)
            quick(topLabel, 1)
            GeometryReader { g in
                let h = g.size.height
                ZStack(alignment: .bottom) {
                    Capsule().fill(Theme.inkFaint)
                    Capsule().fill(Theme.primaryGradient)
                        .frame(height: max(14 * s, h * CGFloat(min(max(value, 0), 1))))
                        .shadow(color: Theme.accentBright.opacity(0.5), radius: 4 * s)
                }
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                    let v = Double(min(1, max(0, 1 - d.location.y / max(h, 1))))
                    value = v
                    // a tick + click every 10 % (pitch rises with the value), a firmer one at the end stops
                    let tick = Int((v * 10).rounded(.down))
                    if tick != lastTick {
                        if lastTick >= 0 { if tick == 0 || tick == 10 { Haptics.lock() } else { Haptics.detent(v) } }
                        lastTick = tick
                    }
                }.onEnded { _ in lastTick = -1 })
            }
            .frame(width: 30 * s)
            .frame(height: height * s)
            quick(bottomLabel, 0)
        }
        .padding(.vertical, 6 * s).padding(.horizontal, 6 * s)
        .background(RoundedRectangle(cornerRadius: Theme.cardRadius * s, style: .continuous).fill(Theme.card)
            .shadow(color: Theme.shadow, radius: 6 * s, x: 0, y: 2 * s))
    }
    private func quick(_ t: String, _ v: Double) -> some View {
        Button {
            Haptics.lock()
            value = v
        } label: {
            Text(t).font(Theme.label(8 * s)).foregroundColor(Theme.accent)
                .frame(minWidth: 36, minHeight: 24).contentShape(Rectangle())
        }
        .buttonStyle(BouncyStyle())
    }
}

/// On-screen stick (stand gimbal, TV-1 manual). Output x / y in −1…1 (y up = +); springs back on release.
struct Joystick: View {
    @Environment(\.uiScale) private var s
    var title: String = "Gimbal"
    let onChange: (SIMD2<Double>) -> Void
    @State private var knob: CGSize = .zero
    var body: some View {
        let radius: CGFloat = 40 * s
        ZStack {
            Circle().fill(Theme.card).shadow(color: Theme.shadow, radius: 6 * s, x: 0, y: 2 * s)
            Circle().stroke(Theme.inkFaint, lineWidth: 1.5).padding(8 * s)
            Circle().fill(Theme.primaryGradient).frame(width: 28 * s, height: 28 * s)
                .shadow(color: Theme.accentBright.opacity(0.6), radius: 5 * s)
                .offset(knob)
            VStack { Spacer(); SectionLabel(text: title).padding(.bottom, 3 * s) }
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

/// Rounded text field (names: actions, the craft).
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
            .padding(.horizontal, 10 * s)
            .frame(height: 34 * s)
            .background(RoundedRectangle(cornerRadius: 10 * s, style: .continuous).fill(Theme.inkFaint.opacity(0.6)))
            .overlay(RoundedRectangle(cornerRadius: 10 * s, style: .continuous).stroke(Theme.accent.opacity(text.isEmpty ? 0 : 0.6), lineWidth: 1.5))
    }
}

/// Numbered round badge (action groups, stages).
struct NumberBadge: View {
    @Environment(\.uiScale) private var s
    let number: Int
    var tint: Color = Theme.accent
    var size: CGFloat = 18
    var body: some View {
        Text("\(number)").font(Theme.display(size * 0.56 * s)).foregroundColor(Theme.onAccent)
            .frame(width: size * s, height: size * s).background(Circle().fill(tint))
    }
}

/// Modal card over a soft scrim (tap outside to dismiss): pre-launch check, add-to-action sheet.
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
        .transition(.scale.combined(with: .opacity))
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
        Image(systemName: symbol).font(Theme.icon(13 * s))
        Text(label.uppercased()).font(Theme.label(6.5 * s)).lineLimit(1).minimumScaleFactor(0.6)
    }
    .foregroundColor(active ? Theme.onAccent : Theme.accent)
    .frame(width: 44 * s, height: 44 * s)
    .background(
        RoundedRectangle(cornerRadius: Theme.buttonRadius * s, style: .continuous)
            .fill(active ? AnyShapeStyle(Theme.primaryGradient) : AnyShapeStyle(Theme.cardStrong))
            .shadow(color: active ? Theme.glow : Theme.shadow, radius: 4 * s, x: 0, y: 2 * s)
    )
}

/// Marker drawn on the steering rings (GameEngine projects them): "pitch" / "heading" = the draggable target knobs
/// (ring colours), "nose" = where the craft points, "pro" / "retro" = prograde (green) / retrograde.
struct SteeringMarker: View {
    @Environment(\.uiScale) private var s
    let kind: String
    var body: some View {
        switch kind {
        case "pitch", "heading":
            let tint: Color = kind == "pitch" ? Theme.accent : Theme.warn
            Circle().fill(tint)
                .overlay(Circle().stroke(Theme.onAccent, lineWidth: 2.5))
                .frame(width: 22 * s, height: 22 * s)
                .shadow(color: tint.opacity(0.8), radius: 6 * s)
        case "nose":
            ZStack {
                Circle().stroke(Theme.onScene, lineWidth: 2).frame(width: 15 * s, height: 15 * s)
                Circle().fill(Theme.onScene).frame(width: 4 * s, height: 4 * s)
            }
            .shadow(color: Theme.sceneShadow, radius: 2)
        case "pro":
            ZStack {
                Circle().stroke(Theme.good, lineWidth: 2.5).frame(width: 16 * s, height: 16 * s)
                Circle().fill(Theme.good).frame(width: 4 * s, height: 4 * s)
                Path { p in
                    let r: CGFloat = 8 * s, l: CGFloat = 6 * s, c: CGFloat = 14 * s
                    p.move(to: CGPoint(x: c, y: c - r)); p.addLine(to: CGPoint(x: c, y: c - r - l))
                    p.move(to: CGPoint(x: c - r, y: c)); p.addLine(to: CGPoint(x: c - r - l, y: c))
                    p.move(to: CGPoint(x: c + r, y: c)); p.addLine(to: CGPoint(x: c + r + l, y: c))
                }
                .stroke(Theme.good, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .frame(width: 28 * s, height: 28 * s)
            }
            .shadow(color: Theme.good.opacity(0.7), radius: 4 * s)
        default:
            ZStack {
                Circle().stroke(Theme.danger, lineWidth: 2.5).frame(width: 16 * s, height: 16 * s)
                Path { p in
                    let c: CGFloat = 8 * s, d: CGFloat = 4.5 * s
                    p.move(to: CGPoint(x: c - d, y: c - d)); p.addLine(to: CGPoint(x: c + d, y: c + d))
                    p.move(to: CGPoint(x: c + d, y: c - d)); p.addLine(to: CGPoint(x: c - d, y: c + d))
                }
                .stroke(Theme.danger, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .frame(width: 16 * s, height: 16 * s)
            }
            .shadow(color: Theme.danger.opacity(0.7), radius: 4 * s)
        }
    }
}
