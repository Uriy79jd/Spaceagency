import SwiftUI

// In-flight HUD (Ren 2026-12-02): our own friendly mobile-game telemetry (not a webcast look). Top bar (Menu · Map ·
// time warp · Reset / LAUNCH), a movable flight card with chunky speed / altitude gauges, a movable vehicle card with
// fuel bars per stage (propellant colours) and the engine diagram generated from the real craft (one dot per engine
// at its real position, live state, tap = select + blue pulse + control bubble), the action-group buttons along the
// bottom (Juno-style, the player's names), and a collapsible event log. Inside the safe area; looks from Theme.swift.

struct FlightHUD: View {
    @ObservedObject var ui: GameUIModel
    let engine: GameEngine
    let size: CGSize
    @Environment(\.uiScale) private var s
    @State private var showEvents = false

    private var t: TSRUIState { ui.tsr }
    private var flying: Bool { !t.idle && t.phase != "PAYLOAD DEPLOYED" }

    var body: some View {
        ZStack {
            topBar.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            DraggablePanel(id: "flight.gauges", alignment: .leading, bounds: size) { gaugesCard }
            DraggablePanel(id: "flight.vehicle", alignment: .trailing, bounds: size) { vehicleCard }
            actionRow.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            if showEvents {
                DraggablePanel(id: "flight.events", alignment: .topTrailing, bounds: size) { eventsCard }
                    .transition(.opacity)
            }
        }
        .animation(Theme.spring, value: showEvents)
    }

    // MARK: top bar

    private var topBar: some View {
        HStack(spacing: 4 * s) {
            IconButton(symbol: "line.3.horizontal", label: "Menu", enabled: !flying) { engine.showMenu() }
            IconButton(symbol: ui.tsrMapBlend > 0.5 ? "location.north.circle" : "globe.americas.fill",
                       label: ui.tsrMapBlend > 0.5 ? "Vehicle" : "Map", active: ui.tsrMapBlend > 0.5) { engine.tsrToggleMap() }
            IconButton(symbol: "list.bullet.rectangle", label: "Events", active: showEvents) { showEvents.toggle() }
            if !t.idle {
                HStack(spacing: 2 * s) {
                    ForEach([1.0, 5.0, 20.0], id: \.self) { w in
                        Button {
                            Haptics.tap()
                            engine.tsrSetWarp(w)
                        } label: {
                            Text(String(format: "%.0f×", w)).font(Theme.number(10 * s))
                                .foregroundColor(ui.tsrWarp == w ? .white : Theme.ink)
                                .frame(width: 34 * s, height: 26 * s)
                                .background(Capsule().fill(ui.tsrWarp == w ? Theme.accent : Color.clear))
                                .frame(minHeight: Theme.minTap)
                                .contentShape(Rectangle())
                        }
                    }
                }
                .padding(.horizontal, 3 * s)
                .background(Capsule().fill(Theme.card).shadow(color: Theme.shadow, radius: 4 * s, x: 0, y: 2 * s).frame(height: 32 * s))
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 0) {
                Text(t.clock).font(Theme.number(13 * s)).monospacedDigit().foregroundColor(.white)
                Text(t.phase).font(Theme.label(8 * s)).foregroundColor(.white.opacity(0.8)).lineLimit(1)
            }
            .shadow(color: .black.opacity(0.7), radius: 2)
            if t.idle {
                GlowButton(title: "LAUNCH", symbol: "flame.fill") { engine.tsrLaunch() }
            } else if !flying || t.orbit {
                IconButton(symbol: "arrow.counterclockwise", label: "Reset") { engine.resetTSR() }
            }
        }
    }

    // MARK: gauges

    private var gaugesCard: some View {
        Card(padding: 8) {
            VStack(spacing: 6 * s) {
                HStack(spacing: 6 * s) {
                    RingGauge(title: "Speed", value: speedValue, unit: speedUnit, fraction: t.speed / 7_800, tint: Theme.accent)
                    RingGauge(title: "Altitude", value: altValue, unit: altUnit, fraction: t.altitudeKm / max(t.targetKm, 1),
                              tint: Theme.good)
                }
                VStack(spacing: 2 * s) {
                    StatRow(k: "Apo / Peri", v: apoPeri)
                    StatRow(k: "Q · Mach", v: String(format: "%.1f kPa · %.1f", t.qKPa, t.mach))
                    StatRow(k: "Accel", v: String(format: "%.2f g", t.accelG), tint: t.accelG > 4 ? Theme.warn : Theme.ink)
                }
                if t.orbit {
                    Text("ORBIT!").font(Theme.display(12 * s)).foregroundColor(.white)
                        .padding(.horizontal, 12 * s).frame(height: 22 * s).background(Capsule().fill(Theme.good))
                }
                ForEach(t.payloadFlags, id: \.self) { f in
                    Text(f.replacingOccurrences(of: "_", with: " ")).font(Theme.label(7.5 * s)).foregroundColor(Theme.warn)
                }
            }
            .frame(width: 142 * s)
        }
    }

    private var speedValue: String { GameSettings.imperial ? String(format: "%.0f", t.speed * 2.23694) : String(format: "%.0f", t.speed) }
    private var speedUnit: String { GameSettings.imperial ? "mph" : "m/s" }
    private var altValue: String { GameSettings.imperial ? String(format: "%.1f", t.altitudeKm * 0.621371) : String(format: "%.1f", t.altitudeKm) }
    private var altUnit: String { GameSettings.imperial ? "mi" : "km" }
    private var apoPeri: String {
        let a: String = t.apoKm.map { String(format: "%.0f", $0) } ?? "—"
        let p: String = t.periKm.map { String(format: "%.0f", $0) } ?? "—"
        return a + " / " + p + " km"
    }

    // MARK: vehicle (fuel + engines)

    private var vehicleCard: some View {
        Card(padding: 8) {
            VStack(alignment: .leading, spacing: 6 * s) {
                Text(t.vehicleName.uppercased()).font(Theme.display(10 * s)).foregroundColor(Theme.ink).lineLimit(1)
                FuelBar(title: "Stage 1 · " + t.boosterFuel, fraction: t.boosterPropFrac,
                        detail: String(format: "%.0f%%", t.boosterPropFrac * 100), tint: Theme.fuel(t.boosterFuel))
                    .opacity(t.staged ? 0.45 : 1)
                FuelBar(title: "Stage 2 · " + t.upperFuel, fraction: t.upperPropFrac,
                        detail: String(format: "%.0f%%", t.upperPropFrac * 100), tint: Theme.fuel(t.upperFuel))
                HStack(spacing: 8 * s) {
                    ForEach([1, 2], id: \.self) { st in
                        let dots = t.engineDots.filter { $0.stage == st }
                        if !dots.isEmpty {
                            VStack(spacing: 1) {
                                EngineDiagram(dots: dots, selected: ui.tsrSelected) { id in
                                    Haptics.tap()
                                    engine.tsrSelect(id)
                                }
                                .frame(width: 60 * s, height: 60 * s)
                                .opacity(st == 1 && t.staged ? 0.45 : 1)
                                Text("STAGE \(st)").font(Theme.label(7 * s)).foregroundColor(Theme.inkSoft)
                            }
                        }
                    }
                }
                Text("Tap an engine or any part for its controls").font(Theme.body(7 * s)).foregroundColor(Theme.inkSoft)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(width: 150 * s, alignment: .leading)
        }
    }

    // MARK: actions

    private var actionRow: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6 * s) {
                if t.actions.isEmpty {
                    // preset TSR (no player action groups): the useful one-shots
                    actionButton("Fairing", symbol: "arrow.up.left.and.arrow.down.right", on: false, used: t.fairing != "attached", toggle: false) {
                        engine.tsrPerform(.separate, on: "fairing")
                    }
                    let rvOn = t.engineEnabled.last ?? true
                    actionButton("Stage 2 engine", symbol: "flame", on: rvOn, used: false, toggle: true) {
                        engine.tsrPerform(rvOn ? .disable : .enable, on: "upper.engine.0")
                    }
                }
                ForEach(Array(t.actions.enumerated()), id: \.element.id) { i, a in
                    actionButton(a.name, number: i + 1, on: a.on, used: a.used, toggle: a.toggle) { engine.tsrAction(a.id) }
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
        }
        .frame(maxWidth: min(size.width * 0.62, 520 * s))
    }

    private func actionButton(_ name: String, symbol: String? = nil, number: Int? = nil, on: Bool, used: Bool, toggle: Bool,
                              action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            HStack(spacing: 5 * s) {
                if let n = number {
                    Text("\(n)").font(Theme.display(11 * s)).foregroundColor(on ? Theme.accent : .white)
                        .frame(width: 20 * s, height: 20 * s)
                        .background(Circle().fill(on ? Color.white : Theme.accent))
                } else if let sy = symbol {
                    Image(systemName: sy).font(.system(size: 11 * s, weight: .bold))
                }
                Text(name).font(Theme.title(11 * s)).lineLimit(1)
                if toggle {
                    Text(on ? "ON" : "OFF").font(Theme.label(7.5 * s))
                        .padding(.horizontal, 5 * s).frame(height: 14 * s)
                        .background(Capsule().fill(on ? Color.white.opacity(0.3) : Theme.inkFaint))
                }
            }
            .foregroundColor(on ? .white : Theme.ink)
            .padding(.horizontal, 12 * s)
            .frame(height: 38 * s)
            .background(
                RoundedRectangle(cornerRadius: 14 * s, style: .continuous)
                    .fill(on ? AnyShapeStyle(Theme.primaryGradient) : AnyShapeStyle(Theme.card))
                    .shadow(color: on ? Theme.accentBright.opacity(0.6) : Theme.shadow, radius: 6 * s, x: 0, y: 2 * s)
            )
            .frame(minHeight: Theme.minTap)
            .contentShape(Rectangle())
        }
        .buttonStyle(BouncyStyle())
        .disabled(used)
        .saturation(used ? 0 : 1)
        .opacity(used ? 0.5 : 1)
    }

    // MARK: events

    private var eventsCard: some View {
        Card(padding: 8) {
            VStack(alignment: .leading, spacing: 3 * s) {
                Text("EVENTS").font(Theme.display(9.5 * s)).foregroundColor(Theme.ink)
                ForEach(Array(t.events.suffix(5).enumerated()), id: \.offset) { _, e in
                    Text(e).font(Theme.body(8 * s)).monospacedDigit().foregroundColor(Theme.inkSoft)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                if t.events.isEmpty { Text("Nothing yet").font(Theme.body(8 * s)).foregroundColor(Theme.inkSoft) }
            }
            .frame(width: 210 * s, alignment: .leading)
        }
    }
}

/// Engine dots of one stage at their real positions (base plane, scaled to the stage radius).
struct EngineDiagram: View {
    let dots: [EngineDot]
    let selected: String?
    let tap: (String) -> Void
    var body: some View {
        GeometryReader { g in
            let R: CGFloat = min(g.size.width, g.size.height) / 2
            let c = CGPoint(x: g.size.width / 2, y: g.size.height / 2)
            ZStack {
                Circle().fill(Theme.inkFaint.opacity(0.6)).frame(width: 2 * R, height: 2 * R).position(c)
                ForEach(dots) { d in
                    let r: CGFloat = max(CGFloat(d.size) * R * 0.92, 4)
                    let p = CGPoint(x: c.x + CGFloat(d.x) * R * 0.92, y: c.y + CGFloat(d.y) * R * 0.92)
                    Button { tap(d.id) } label: {
                        ZStack {
                            Circle().fill(color(d)).frame(width: 2 * r, height: 2 * r)
                                .shadow(color: d.state == 2 ? Theme.accentBright.opacity(0.8) : .clear, radius: 3)
                            if d.state == 4 {
                                Rectangle().fill(Theme.danger).frame(width: 2 * r, height: 1.5).rotationEffect(.degrees(45))
                            }
                            if selected == d.id {
                                Circle().stroke(Theme.accent, lineWidth: 2).frame(width: 2 * r + 5, height: 2 * r + 5)
                            }
                        }
                        .frame(width: max(2 * r, 14), height: max(2 * r, 14))
                        .contentShape(Circle())
                    }
                    .position(p)
                }
            }
        }
    }

    private func color(_ d: EngineDot) -> Color {
        switch d.state {
        case 1: return Theme.warn
        case 2: return Theme.accent.opacity(0.45 + 0.55 * min(max(d.throttle, 0), 1))
        case 3: return Theme.danger
        case 4: return Color.gray.opacity(0.5)
        default: return Color.white
        }
    }
}
