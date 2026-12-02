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
    static let accent = Color(red: 0.12, green: 0.55, blue: 1.0)          // = the 3-D tap pulse blue
    static let accentBright = Color(red: 0.10, green: 0.86, blue: 1.0)
    static let warn = Color(red: 1.0, green: 0.55, blue: 0.10)
    static let danger = Color(red: 0.92, green: 0.22, blue: 0.20)
    static let good = Color(red: 0.16, green: 0.74, blue: 0.42)
    static let shadow = Color.black.opacity(0.22)
    static let scrim = Color.black.opacity(0.25)
    static let primaryGradient = LinearGradient(colors: [accentBright, accent], startPoint: .topLeading, endPoint: .bottomTrailing)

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

enum Haptics {
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let rigid = UIImpactFeedbackGenerator(style: .rigid)
    static func tap() { if GameSettings.haptics { light.impactOccurred() } }
    /// Part snapped / welded on.
    static func snap() { if GameSettings.haptics { rigid.impactOccurred(intensity: 0.9) } }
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
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            VStack(spacing: 2 * s) {
                Image(systemName: symbol)
                    .font(.system(size: 16 * s, weight: .bold))
                    .foregroundColor(active ? .white : Theme.accent)
                    .frame(width: 38 * s, height: 38 * s)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.buttonRadius * s, style: .continuous)
                            .fill(active ? AnyShapeStyle(Theme.primaryGradient) : AnyShapeStyle(Theme.cardStrong))
                            .shadow(color: Theme.shadow, radius: 4 * s, x: 0, y: 2 * s)
                    )
                if let l = label {
                    Text(l).font(Theme.label(8.5 * s)).foregroundColor(.white)
                        .shadow(color: .black.opacity(0.6), radius: 2)
                        .lineLimit(1).fixedSize()
                }
            }
            .frame(minWidth: Theme.minTap, minHeight: Theme.minTap)
            .contentShape(Rectangle())
        }
        .buttonStyle(BouncyStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.4)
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
            Haptics.tap()
            action()
        } label: {
            HStack(spacing: 6 * s) {
                Text(title).font(Theme.display(16 * s)).foregroundColor(.white).lineLimit(1).fixedSize()
                if let sy = symbol { Image(systemName: sy).font(.system(size: 14 * s, weight: .heavy)).foregroundColor(.white) }
            }
            .padding(.horizontal, 18 * s)
            .frame(height: height * s)
            .background(
                RoundedRectangle(cornerRadius: 14 * s, style: .continuous)
                    .fill(Theme.primaryGradient)
                    .overlay(
                        // bevel: light top edge, darker bottom
                        RoundedRectangle(cornerRadius: 14 * s, style: .continuous)
                            .stroke(LinearGradient(colors: [Color.white.opacity(0.8), Color.white.opacity(0.0), Color.black.opacity(0.15)],
                                                   startPoint: .top, endPoint: .bottom), lineWidth: 1.5)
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
            Haptics.tap()
            action()
        } label: {
            HStack(spacing: 4 * s) {
                if let sy = symbol { Image(systemName: sy).font(.system(size: 11 * s, weight: .bold)) }
                Text(title).font(Theme.label(11 * s)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .foregroundColor(filled ? .white : tint)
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
                        .foregroundColor(on ? .white : Theme.inkSoft)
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
            Capsule().fill(Color.white.opacity(0.85)).frame(width: 30 * s, height: 4 * s)
                .shadow(color: .black.opacity(0.4), radius: 1.5)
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
                            Haptics.tap()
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
            let steel = LinearGradient(colors: [Color(white: 0.95), Color(white: 0.62), Color(white: 0.88)], startPoint: .leading, endPoint: .trailing)
            ZStack {
                switch kind {
                case .tank:
                    RoundedRectangle(cornerRadius: w * 0.18).fill(steel).frame(width: w * 0.46, height: h * 0.82)
                    Rectangle().fill(Color(white: 0.5)).frame(width: w * 0.46, height: 1).offset(y: -h * 0.15)
                    Rectangle().fill(Color(white: 0.5)).frame(width: w * 0.46, height: 1).offset(y: h * 0.15)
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
                    RoundedRectangle(cornerRadius: 3).fill(Color(white: 0.35)).frame(width: w * 0.26, height: h * 0.2).offset(y: -h * 0.25)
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
                    Rectangle().fill(Color(white: 0.45)).frame(width: 1, height: h * 0.84)
                case .payload:
                    RoundedRectangle(cornerRadius: 3).fill(Color(red: 0.86, green: 0.66, blue: 0.25)).frame(width: w * 0.36, height: h * 0.4)
                    Rectangle().fill(Color(red: 0.15, green: 0.2, blue: 0.4)).frame(width: w * 0.8, height: h * 0.12)
                case .decoupler:
                    RoundedRectangle(cornerRadius: 3).fill(Color(white: 0.4)).frame(width: w * 0.7, height: h * 0.18)
                    Rectangle().fill(Color(white: 0.15)).frame(width: w * 0.7, height: 2)
                case .interstage:
                    RoundedRectangle(cornerRadius: 3).fill(steel).frame(width: w * 0.62, height: h * 0.5)
                    HStack(spacing: w * 0.36) {
                        Rectangle().fill(Color(white: 0.4)).frame(width: w * 0.08, height: h * 0.16)
                        Rectangle().fill(Color(white: 0.4)).frame(width: w * 0.08, height: h * 0.16)
                    }
                    .offset(y: -h * 0.12)
                case .rcs:
                    RoundedRectangle(cornerRadius: 3).fill(Color(white: 0.92)).frame(width: w * 0.34, height: h * 0.4)
                    Circle().fill(Color(white: 0.3)).frame(width: w * 0.12).offset(x: w * 0.24)
                    Circle().fill(Color(white: 0.3)).frame(width: w * 0.12).offset(y: -h * 0.27)
                    Circle().fill(Color(white: 0.3)).frame(width: w * 0.12).offset(y: h * 0.27)
                }
            }
            .frame(width: w, height: h)
        }
    }
}
