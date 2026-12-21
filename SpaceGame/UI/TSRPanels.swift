import SwiftUI

// In-flight overlays anchored to the 3-D view (full-screen layers): the tapped-part card and the map markers.
// Same look as every other screen (Theme.swift): the part card IS the builder inspector card (PartCardHeader +
// SoftButtons), named with the craft's own part names (GameEngine.craftPartInfos).

/// Card for the tapped part, anchored next to the part on screen (GameEngine.tsrSelection projects it each frame):
/// name, live state, and the actions that fit it now. The part itself pulses blue in the 3-D view.
struct TSRPartBubble: View {
    @ObservedObject var ui: GameUIModel
    let engine: GameEngine
    @Environment(\.uiScale) private var s

    static func label(_ a: FlightPartInfo.Action) -> String {
        switch a {
        case .enable: return "Turn on"
        case .disable: return "Turn off"
        case .lowerThrottle: return "Lower throttle limit"
        case .vent: return "Vent"
        case .closeValve: return "Close valve"
        case .separate: return "Separate"
        case .deploy: return "Deploy"
        case .lockGimbal: return "Lock gimbal"
        case .unlockGimbal: return "Unlock gimbal"
        case .crossfeedOn: return "Open crossfeed"
        case .crossfeedOff: return "Close crossfeed"
        case .headerFeedOn: return "Feed from header tanks"
        case .headerFeedOff: return "Feed from main tanks"
        }
    }

    static func symbol(_ a: FlightPartInfo.Action) -> String {
        switch a {
        case .enable: return "power"
        case .disable: return "power"
        case .lowerThrottle: return "dial.low"
        case .vent: return "wind"
        case .closeValve: return "xmark.octagon"
        case .separate: return "arrow.up.and.down.and.arrow.left.and.right"
        case .deploy: return "shippingbox"
        case .lockGimbal: return "lock"
        case .unlockGimbal: return "lock.open"
        case .crossfeedOn, .crossfeedOff: return "arrow.triangle.branch"
        case .headerFeedOn, .headerFeedOff: return "drop.circle"
        }
    }

    static func tint(_ a: FlightPartInfo.Action) -> Color {
        switch a {
        case .disable, .closeValve: return Theme.danger
        case .vent, .lowerThrottle: return Theme.warn
        default: return Theme.accent
        }
    }

    /// Thumbnail kind for a sim part kind.
    static func glyph(_ kind: String) -> CraftPartKind {
        switch kind {
        case "engine", "skirt": return .engine
        case "rcs": return .rcs
        case "rcsTank": return .rcsTank
        case "tank": return .tank
        case "interstage": return .interstage
        case "fairing": return .fairing
        case "payload": return .payload
        default: return .decoupler
        }
    }

    var body: some View {
        GeometryReader { geo in
            if let sel = ui.tsrSelected, let anchor = ui.tsrSelectedAnchor,
               let p = ui.tsr.parts.first(where: { $0.id == sel }) {
                let w: CGFloat = 186 * s
                let inset = geo.safeAreaInsets
                let xLo: CGFloat = inset.leading + w / 2 + 8
                let xHi: CGFloat = geo.size.width - inset.trailing - w / 2 - 8
                let x: CGFloat = min(max(anchor.x + w / 2 + 24, xLo), max(xHi, xLo))
                let yLo: CGFloat = inset.top + 70 * s
                let yHi: CGFloat = geo.size.height - inset.bottom - 110 * s
                let y: CGFloat = min(max(anchor.y, yLo), max(yHi, yLo))
                ZStack {
                    // leader line from the part to the card (the 3-D tap-pulse blue)
                    Path { path in
                        path.move(to: anchor)
                        path.addLine(to: CGPoint(x: x - w / 2, y: y))
                    }
                    .stroke(Theme.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .shadow(color: Theme.glow, radius: 3)
                    .allowsHitTesting(false)
                    Circle().fill(Theme.cardStrong).frame(width: 9, height: 9)
                        .overlay(Circle().stroke(Theme.accent, lineWidth: 2.5))
                        .position(anchor)
                        .allowsHitTesting(false)
                    card(p)
                        .frame(width: w)
                        .position(x: x, y: y)
                }
            }
        }
    }

    private func card(_ p: FlightPartInfo) -> some View {
        Card(padding: 9) {
            VStack(alignment: .leading, spacing: 6 * s) {
                PartCardHeader(kind: TSRPartBubble.glyph(p.kind), title: p.name, subtitle: p.state.capitalized) {
                    ui.tsrSelected = nil
                }
                if p.actions.isEmpty {
                    Text("No actions available now").font(Theme.body(8.5 * s)).foregroundColor(Theme.inkSoft)
                }
                ForEach(p.actions, id: \.rawValue) { a in
                    SoftButton(title: TSRPartBubble.label(a), symbol: TSRPartBubble.symbol(a), tint: TSRPartBubble.tint(a)) {
                        engine.tsrPerform(a, on: p.id)
                    }
                }
            }
        }
    }
}

/// Map layer: a tappable marker per vehicle (booster, S2, payload). Tapping one offers TAKE CONTROL, which moves the
/// camera and focus to that vehicle while the others keep flying. The MAP / VEHICLE switch is in the FlightHUD top bar.
struct TSRMapOverlay: View {
    @ObservedObject var ui: GameUIModel
    let engine: GameEngine
    @Environment(\.uiScale) private var s

    var body: some View {
        GeometryReader { geo in
            let inset = geo.safeAreaInsets
            ZStack(alignment: .topLeading) {
                ForEach(ui.tsrMarkers) { m in
                    let px: CGFloat = min(max(CGFloat(m.x), inset.leading + 30), geo.size.width - inset.trailing - 30)
                    let py: CGFloat = min(max(CGFloat(m.y), inset.top + 30), geo.size.height - inset.bottom - 30)
                    marker(m).position(x: px, y: py)
                }
            }
        }
    }

    @ViewBuilder private func marker(_ m: TSRMarker) -> some View {
        if m.kind != "vehicle" { orbitMarker(m) } else { vehicleMarker(m) }
    }

    /// Orbit markers (GameEngine+Orbit): the Moon, Ap / Pe, the planned burn. Information only, not tappable.
    @ViewBuilder private func orbitMarker(_ m: TSRMarker) -> some View {
        let col: Color = m.kind == "pe" ? Theme.good : (m.kind == "node" ? Theme.warn : (m.kind == "moon" ? Theme.idle : Theme.accent))
        VStack(spacing: 2 * s) {
            if m.kind == "moon" {
                Circle().fill(Theme.idle).frame(width: 10 * s, height: 10 * s).shadow(color: Theme.glow, radius: 3)
            } else {
                Image(systemName: m.kind == "node" ? "flame.fill" : "diamond.fill").font(Theme.icon(8 * s)).foregroundColor(col)
            }
            HStack(spacing: 3 * s) {
                Text(m.label).font(Theme.label(7 * s)).foregroundColor(col)
                Text(m.detail).font(Theme.number(6.5 * s)).foregroundColor(Theme.inkSoft)
            }
            .padding(.horizontal, 5 * s).frame(height: 13 * s)
            .background(Theme.panel(Theme.tileRadius * s))
        }
        .allowsHitTesting(false)
    }

    @ViewBuilder private func vehicleMarker(_ m: TSRMarker) -> some View {
        let col = m.focused ? Theme.markerFocused : Theme.markerOther
        VStack(spacing: 3 * s) {
            Button {
                Haptics.tap()
                ui.tsrMarkerPicked = ui.tsrMarkerPicked == m.id ? nil : m.id
            } label: {
                VStack(spacing: 2 * s) {
                    Circle().fill(Theme.cardStrong).frame(width: 14 * s, height: 14 * s)
                        .overlay(Circle().stroke(col, lineWidth: 3))
                        .shadow(color: col.opacity(0.8), radius: 4)
                    Text(m.label.uppercased()).font(Theme.label(8 * s)).foregroundColor(Theme.ink)
                        .padding(.horizontal, 6 * s).frame(height: 16 * s)
                        .background(Theme.panel(Theme.tileRadius * s))
                    SceneText(text: m.detail, size: 7.5, soft: true, numeric: true)
                }
                .frame(minWidth: Theme.minTap, minHeight: Theme.minTap)
                .contentShape(Rectangle())
            }
            .buttonStyle(BouncyStyle())
            if ui.tsrMarkerPicked == m.id {
                if m.focused {
                    Text("IN CONTROL").font(Theme.label(8.5 * s)).foregroundColor(Theme.inkSoft)
                        .padding(.horizontal, 10 * s).frame(height: 26 * s)
                        .background(Theme.panel(Theme.tileRadius * s))
                } else {
                    GlowButton(title: "TAKE CONTROL", symbol: "scope", height: 32) { engine.tsrTakeControl(m.id) }
                }
            }
        }
    }
}

/// Guide markers over the 3-D view (full-screen layer, same coordinates as the Metal view): the target reticle, the
/// nose, prograde and retrograde. Touches pass through to the 3-D view, where GameEngine.ringTap picks up taps on
/// the nose / prograde / retrograde (26 pt); nothing is dragged there (the steer pad steers).
struct SteeringMarkersLayer: View {
    @ObservedObject var ui: GameUIModel
    var body: some View {
        ZStack {
            ForEach(ui.tsrRingMarkers) { m in
                SteeringMarker(kind: m.id)
                    .position(x: m.x, y: m.y)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}
