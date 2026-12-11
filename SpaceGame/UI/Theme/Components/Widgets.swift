// Widgets.swift — shared small widgets every screen composes (no screen styles its own): SectionLabel, CardTitle,
// SmallIconButton, PartCardHeader, CollapsibleCard, ToggleRow, SliderRow, ValueChip, VerticalSlider, Joystick,
// Sparkline, StepTimeline, SceneText, InputField, NumberBadge, ModalCard.
// Depends on: Theme tokens + Haptics (Theme.swift).
// Moved verbatim from Theme.swift (organize pass); no behaviour change. Looks come only from Theme tokens (Theme.swift).

import SwiftUI
import UIKit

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
                Text(valueText).font(Theme.number(12 * s)).monospacedDigit().foregroundColor(Theme.accent)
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
            Text(valueText).font(Theme.number(12 * s)).monospacedDigit().foregroundColor(Theme.ink).lineLimit(1).minimumScaleFactor(0.6)
            quick(topLabel, 1)
            GeometryReader { g in
                let h = g.size.height
                let f = CGFloat(min(max(value, 0), 1))
                ZStack(alignment: .bottom) {
                    // chunky track: outlined well, sunny fill, a fat rounded thumb (Camren 2026-12-11 cartoony UI)
                    Capsule().fill(Theme.inkFaint).frame(width: 14 * s)
                        .overlay(Capsule().stroke(Theme.cardStroke, lineWidth: Theme.outline))
                    Capsule().fill(Theme.sunny).frame(width: 9 * s, height: max(9 * s, h * f - 2.5 * s))
                        .padding(.bottom, 2.5 * s)
                    ChunkyFace(fill: Theme.sunny, radius: 7 * s)
                        .frame(width: 32 * s, height: 16 * s)
                        .offset(y: -(h * f - 8 * s))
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
            .frame(width: 40 * s)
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
            Text(t).font(Theme.number(9 * s)).foregroundColor(Theme.accentBright)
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
            Circle().fill(Theme.card).overlay(Circle().strokeBorder(Theme.cardStroke, lineWidth: Theme.outline))
            Circle().stroke(Theme.divider, lineWidth: 1).padding(10 * s)
            Path { p in
                p.move(to: CGPoint(x: radius, y: 8 * s)); p.addLine(to: CGPoint(x: radius, y: radius * 2 - 8 * s))
                p.move(to: CGPoint(x: 8 * s, y: radius)); p.addLine(to: CGPoint(x: radius * 2 - 8 * s, y: radius))
            }
            .stroke(Theme.divider, lineWidth: 1)
            ChunkyFace(fill: Theme.accent, radius: 13 * s, circle: true).frame(width: 26 * s, height: 26 * s)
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
