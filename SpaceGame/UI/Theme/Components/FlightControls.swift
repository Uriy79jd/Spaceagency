// FlightControls.swift — manual-flight controls: ControlTile, HoldTile (+ the private tileFace they share),
// SteeringMarker with its MarkerTriangle / MarkerChevron shapes.
// Depends on: Theme tokens + Haptics (Theme.swift).
// Moved verbatim from Theme.swift (organize pass); no behaviour change. Looks come only from Theme tokens (Theme.swift).

import SwiftUI
import UIKit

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
            .offset(y: pressed ? 2 : 0)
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
        Image(systemName: symbol).font(Theme.icon(14 * s, .bold))
        Text(label.uppercased()).font(Theme.label(6.4 * s)).tracking(0.3).lineLimit(1).minimumScaleFactor(0.6)
    }
    .foregroundColor(active ? Theme.onAccent : Theme.ink)
    .frame(width: 46 * s, height: 42 * s)
    .background(ChunkyFace(fill: active ? Theme.accent : Theme.cardStrong, radius: Theme.buttonRadius * s))
    .padding(.bottom, Theme.lipDepth * s)
}

/// Steering pad arrow (manual flight, Camren 2026-12-11 "easy gradual pitch-over"): a tap nudges the target 1°
/// (0.25° in fine mode); held past 0.35 s it keeps turning the target slowly (~3°/s) until released.
struct NudgeButton: View {
    @Environment(\.uiScale) private var s
    let symbol: String
    var tint: Color = Theme.cardStrong
    let tap: () -> Void
    let hold: (Bool) -> Void
    @State private var pressed = false
    @State private var holding = false
    @State private var token = 0
    var body: some View {
        Image(systemName: symbol).font(Theme.icon(17 * s, .bold))
            .foregroundColor(Theme.ink)
            .frame(width: 44 * s, height: 40 * s)
            .background(ChunkyFace(fill: pressed ? Theme.accent : tint, radius: Theme.buttonRadius * s))
            .padding(.bottom, Theme.lipDepth * s)
            .scaleEffect(pressed ? 0.92 : 1)
            .offset(y: pressed ? 2 : 0)
            .animation(Theme.spring, value: pressed)
            .frame(minWidth: Theme.minTap, minHeight: Theme.minTap)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { _ in
                    guard !pressed else { return }
                    pressed = true
                    tap()
                    token += 1
                    let mine = token
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                        if pressed && token == mine { holding = true; hold(true) }
                    }
                }
                .onEnded { _ in
                    pressed = false
                    if holding { holding = false; hold(false) }
                })
    }
}

/// Steering pad: pitch up / down (down = pitch over toward the target heading, downrange) and heading left / right
/// around a centre readout. The blue / orange tints match the pitch and heading rings.
struct SteeringPad: View {
    @Environment(\.uiScale) private var s
    let pitchDeg: Double
    let headingDeg: Double
    let nudge: (_ pitch: Double, _ heading: Double) -> Void
    let hold: (_ stick: SIMD2<Double>) -> Void
    var body: some View {
        let holdK: Double = 0.35                               // squared in GameEngine.tsrSetStick: ≈ 3°/s
        VStack(spacing: 0) {
            NudgeButton(symbol: "chevron.up", tint: Theme.accent.opacity(0.85), tap: { nudge(1, 0) }) { on in hold(on ? SIMD2(0, holdK) : .zero) }
            HStack(spacing: 2 * s) {
                NudgeButton(symbol: "chevron.left", tint: Theme.warn.opacity(0.9), tap: { nudge(0, -1) }) { on in hold(on ? SIMD2(-holdK, 0) : .zero) }
                VStack(spacing: 0) {
                    Text(String(format: "%.0f°", pitchDeg)).font(Theme.number(10 * s)).foregroundColor(Theme.accentBright)
                    Text(String(format: "%03.0f°", headingDeg)).font(Theme.number(9 * s)).foregroundColor(Theme.warn)
                }
                .lineLimit(1).minimumScaleFactor(0.6)
                .frame(width: 40 * s, height: 40 * s)
                .background(Circle().fill(Theme.inkFaint).overlay(Circle().stroke(Theme.cardStroke, lineWidth: Theme.outline)))
                NudgeButton(symbol: "chevron.right", tint: Theme.warn.opacity(0.9), tap: { nudge(0, 1) }) { on in hold(on ? SIMD2(holdK, 0) : .zero) }
            }
            NudgeButton(symbol: "chevron.down", tint: Theme.accent.opacity(0.85), tap: { nudge(-1, 0) }) { on in hold(on ? SIMD2(0, -holdK) : .zero) }
        }
        .padding(4 * s)
        .background(Theme.panel(Theme.cardRadius * s))
    }
}

/// Marker on the steering rings (GameEngine projects them): chunky outlined triangles / chevrons.
/// "pitch" / "heading" = the draggable target handles (cyan / orange triangles pointing at the ring), "nose" = where
/// the craft points (small open diamond), "pro" = prograde (green chevron), "retro" = retrograde (pink chevron).
struct SteeringMarker: View {
    @Environment(\.uiScale) private var s
    let kind: String
    var body: some View {
        switch kind {
        case "pitch", "heading":
            // chunky knobs: a big rounded triangle with an ink outline (easy to find under a thumb)
            let tint: Color = kind == "pitch" ? Theme.accentBright : Theme.warn
            MarkerTriangle()
                .fill(tint)
                .overlay(MarkerTriangle().stroke(Theme.cardStroke, style: StrokeStyle(lineWidth: 2.2, lineJoin: .round)))
                .frame(width: 20 * s, height: 18 * s)
                .shadow(color: Theme.sceneShadow, radius: 0, x: 0, y: 1.5)
        case "nose":
            Rectangle().stroke(Theme.cardStroke, lineWidth: 4)
                .overlay(Rectangle().stroke(Theme.onScene, lineWidth: 1.8))
                .frame(width: 9 * s, height: 9 * s).rotationEffect(.degrees(45))
        case "pro":
            MarkerChevron().stroke(Theme.cardStroke, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                .overlay(MarkerChevron().stroke(Theme.good, style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round)))
                .frame(width: 15 * s, height: 10 * s)
        default:
            MarkerChevron().stroke(Theme.cardStroke, style: StrokeStyle(lineWidth: 5, lineCap: .round, lineJoin: .round))
                .overlay(MarkerChevron().stroke(Theme.danger, style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round)))
                .frame(width: 15 * s, height: 10 * s).rotationEffect(.degrees(180))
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
