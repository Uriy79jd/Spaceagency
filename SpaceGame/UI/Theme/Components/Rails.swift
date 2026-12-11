// Rails.swift — Juno-style screen furniture (builder first, reusable anywhere): Rail, RailButton, SquareToggle,
// SidePanel, PropSection / PropRow / PropStepper / PropSlider / PropToggle, Tooltips + TooltipBar, PartTile,
// GizmoCone, GizmoIcon.
// Depends on: Theme tokens + Haptics (Theme.swift), PartGlyph (Glyphs.swift).
// Moved verbatim from Theme.swift (organize pass); no behaviour change. Looks come only from Theme tokens (Theme.swift).

import SwiftUI
import UIKit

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
    var rcsStyle: RCSStyle? = nil
    var heatTiles = false
    var dot: Color? = nil
    let name: String
    var carrying = false
    var body: some View {
        VStack(spacing: 1) {
            PartGlyph(kind: kind, engine: engine, rcsStyle: rcsStyle, heatTiles: heatTiles)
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
