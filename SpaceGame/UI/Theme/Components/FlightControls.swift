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
