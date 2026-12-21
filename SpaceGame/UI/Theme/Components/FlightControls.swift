// FlightControls.swift — manual-flight controls: ControlTile, HoldTile (+ the private tileFace they share), SteerPad,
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
        Image(systemName: symbol).font(Theme.icon(12 * s))
        Text(label.uppercased()).font(Theme.label(5.4 * s)).tracking(0.4).lineLimit(1).minimumScaleFactor(0.6)
    }
    .foregroundColor(active ? Theme.onAccent : Theme.ink)
    .frame(width: 36 * s, height: 32 * s)
    .background(ChunkyFace(fill: active ? Theme.accent : Theme.cardStrong, radius: Theme.buttonRadius * s))
    .padding(.bottom, Theme.lipDepth * s)
}

/// Steer pad (manual flight, rebuilt Camren 2026-12-21: "it doesn't react to what you're doing … it's touch
/// sensitive"). A round touch pad beside the throttle: drag on it and the target swings the way the finger moves on
/// screen (GameEngine.steerPadMoved: right = right on screen, down = down on screen, 100 pt = 15°, Fine 4°), with a
/// 6 pt dead zone so a resting thumb moves nothing and no jump when the drag starts. A short tap away from the centre
/// nudges 1° toward where it was tapped. A puck under the finger shows the drag and springs back on release. Below it:
/// HOLD (target = where the nose points now), PRO and RETRO (follow prograde / retrograde; tap again to release).
struct SteerPad: View {
    @Environment(\.uiScale) private var s
    let pitchDeg: Double
    let headingDeg: Double
    let lock: String
    let began: () -> Void
    let moved: (_ dx: Double, _ dy: Double) -> Void
    let ended: () -> Void
    let tapped: (_ dx: Double, _ dy: Double) -> Void
    let hold: () -> Void
    let pro: () -> Void
    let retro: () -> Void
    @State private var touching = false
    @State private var dragging = false
    @State private var last = CGSize.zero
    @State private var puck = CGSize.zero

    var body: some View {
        let d: CGFloat = 100 * s
        let dead: CGFloat = 6
        VStack(spacing: 4 * s) {
            ZStack {
                Circle().fill(Theme.inkFaint.opacity(touching ? 0.75 : 0.45))
                Circle().stroke(touching ? Theme.accent : Theme.cardStroke, lineWidth: touching ? 1.6 : Theme.outline)
                // crosshair and a half-radius ring: the screen directions the target can be pushed
                Path { p in
                    p.move(to: CGPoint(x: d / 2, y: 12 * s)); p.addLine(to: CGPoint(x: d / 2, y: d - 12 * s))
                    p.move(to: CGPoint(x: 12 * s, y: d / 2)); p.addLine(to: CGPoint(x: d - 12 * s, y: d / 2))
                }
                .stroke(Theme.divider, lineWidth: 1)
                Circle().stroke(Theme.divider, lineWidth: 1).frame(width: d * 0.5, height: d * 0.5)
                ForEach(0..<4, id: \.self) { i in
                    Image(systemName: "chevron.up").font(Theme.icon(7 * s, .bold)).foregroundColor(Theme.inkSoft)
                        .offset(y: -d / 2 + 7 * s)
                        .rotationEffect(.degrees(Double(i) * 90))
                }
                VStack(spacing: 0) {
                    Text(String(format: "%.0f°", pitchDeg)).font(Theme.number(9 * s)).foregroundColor(Theme.accentBright)
                    Text(String(format: "%03.0f°", headingDeg)).font(Theme.number(7 * s)).foregroundColor(Theme.inkSoft)
                }
                .lineLimit(1).minimumScaleFactor(0.6)
                .opacity(touching ? 0.35 : 1)
                Circle().fill(Theme.accent.opacity(0.85))
                    .overlay(Circle().stroke(Theme.onScene.opacity(0.9), lineWidth: 1.2))
                    .frame(width: 24 * s, height: 24 * s)
                    .shadow(color: Theme.glow, radius: 4)
                    .offset(puck)
                    .opacity(dragging ? 1 : 0)
            }
            .frame(width: d, height: d)
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { g in
                    if !touching { touching = true; dragging = false; last = .zero; began() }
                    let t = g.translation
                    if !dragging {
                        if hypot(t.width, t.height) < dead { return }
                        dragging = true
                        last = t                      // measure from where the dead zone ended: no jump
                    }
                    moved(Double(t.width - last.width), Double(t.height - last.height))
                    last = t
                    let r: CGFloat = d / 2 - 12 * s
                    let l: CGFloat = hypot(t.width, t.height)
                    puck = l > r ? CGSize(width: t.width * r / l, height: t.height * r / l) : t
                }
                .onEnded { g in
                    if !dragging {
                        let px = g.location.x - d / 2, py = g.location.y - d / 2
                        if hypot(px, py) > 14 * s { tapped(Double(px), Double(py)) }
                    }
                    touching = false
                    dragging = false
                    ended()
                    withAnimation(Theme.spring) { puck = .zero }
                })
            HStack(spacing: 3 * s) {
                padChip("HOLD", active: false, tint: Theme.accent, action: hold)
                padChip("PRO", active: lock == "PROGRADE", tint: Theme.good, action: pro)
                padChip("RETRO", active: lock == "RETROGRADE", tint: Theme.danger, action: retro)
            }
        }
        .padding(4 * s)
        .background(Theme.panel(Theme.cardRadius * s))
    }

    private func padChip(_ title: String, active: Bool, tint: Color, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            Text(title).font(Theme.label(7 * s)).tracking(0.6)
                .foregroundColor(active ? Theme.onAccent : Theme.ink)
                .frame(width: 31 * s, height: 18 * s)
                .background(ChunkyFace(fill: active ? tint : Theme.cardStrong, radius: 6 * s))
                .frame(minHeight: 30 * s)
                .contentShape(Rectangle())
        }
        .buttonStyle(BouncyStyle())
    }
}

/// Marker on the guides (GameEngine projects them): "target" = where the nose is told to go (cyan ring with a dot,
/// moved with the steer pad), "nose" = where the craft points (small open diamond), "pro" = prograde (green chevron),
/// "retro" = retrograde (pink chevron). Nose / pro / retro are tap targets (hold / follow); nothing here is dragged.
struct SteeringMarker: View {
    @Environment(\.uiScale) private var s
    let kind: String
    var body: some View {
        switch kind {
        case "target":
            ZStack {
                Circle().stroke(Theme.sceneShadow, lineWidth: 4)
                Circle().stroke(Theme.accentBright, lineWidth: 2)
                Circle().fill(Theme.accentBright).frame(width: 3.5 * s, height: 3.5 * s)
            }
            .frame(width: 16 * s, height: 16 * s)
            .shadow(color: Theme.sceneShadow, radius: 2)
        case "nose":
            Rectangle().stroke(Theme.sceneShadow, lineWidth: 3)
                .overlay(Rectangle().stroke(Theme.onScene, lineWidth: 1.4))
                .frame(width: 9 * s, height: 9 * s).rotationEffect(.degrees(45))
        case "pro":
            MarkerChevron().stroke(Theme.sceneShadow, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                .overlay(MarkerChevron().stroke(Theme.good, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)))
                .frame(width: 13 * s, height: 9 * s)
        default:
            MarkerChevron().stroke(Theme.sceneShadow, style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
                .overlay(MarkerChevron().stroke(Theme.danger, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)))
                .frame(width: 13 * s, height: 9 * s).rotationEffect(.degrees(180))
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
