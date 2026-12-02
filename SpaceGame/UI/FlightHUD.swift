import SwiftUI

// In-flight HUD (Ren 2026-12-02): our own friendly mobile-game telemetry (not a webcast look). Top bar (Menu · Map ·
// time warp · Reset / LAUNCH), a movable flight card with chunky speed / altitude gauges, a movable vehicle card with
// fuel bars per stage (propellant colours) and the engine diagram generated from the real craft (one dot per engine
// at its real position, live state, tap = select + blue pulse + control bubble), the action-group buttons along the
// bottom (Juno-style, the player's names), and a collapsible event log. Inside the safe area; looks from Theme.swift.
// Manual flight (Ren 02:41-02:58): left-edge throttle slider (10 % ticks), STAGE bottom-right, AP toggle in the top
// bar (any control input hands off), a control pod (steering rings, RCS, translate, fine detents, roll), optional
// joysticks (Settings, off by default), RCS translate pad; the steering rings themselves are drawn in 3-D (renderer)
// with their knobs in SteeringMarkersLayer and are dragged straight in the 3-D view (GameEngine+Manual).

struct FlightHUD: View {
    @ObservedObject var ui: GameUIModel
    let engine: GameEngine
    let size: CGSize
    @Environment(\.uiScale) private var s
    @State private var showEvents = false
    @State private var toast: String? = nil
    @State private var fore = false
    @State private var aft = false
    @State private var pad = SIMD2<Double>(0, 0)
    @AppStorage(GameSettings.Key.joysticks) private var joysticks = false

    private var t: TSRUIState { ui.tsr }
    private var flying: Bool { !t.idle && t.phase != "PAYLOAD DEPLOYED" }
    /// Manual-flight controls on screen (after liftoff).
    private var controls: Bool { t.flying }
    private var leftW: CGFloat { controls ? 58 * s : 0 }
    private var rightW: CGFloat { controls ? 104 * s : 0 }

    var body: some View {
        ZStack {
            topBar.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            DraggablePanel(id: "flight.gauges", alignment: .leading, bounds: CGSize(width: size.width - leftW, height: size.height)) { gaugesCard }
                .padding(.leading, leftW)
            DraggablePanel(id: "flight.vehicle", alignment: .trailing, bounds: CGSize(width: size.width - rightW, height: size.height)) { vehicleCard }
                .padding(.trailing, rightW)
                .frame(maxWidth: .infinity, alignment: .leading)
            actionRow.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            if controls {
                leftControls.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                rightControls.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                if t.ringsShown { attitudeReadout.padding(.top, 50 * s).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top) }
            }
            if let m = toast {
                Toast(text: m).padding(.top, 72 * s).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(false)
            }
            if showEvents {
                DraggablePanel(id: "flight.events", alignment: .topTrailing, bounds: size) { eventsCard }
                    .transition(.opacity)
            }
        }
        .animation(Theme.spring, value: showEvents)
        .animation(Theme.spring, value: toast)
        .animation(Theme.spring, value: controls)
        .onChange(of: t.autopilot) { _, on in
            guard t.flying || t.manualPending else { return }
            flash(on ? "Autopilot engaged" : (t.manualPending ? "Manual control from liftoff" : "Manual control"))
        }
    }

    private func flash(_ text: String) {
        toast = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { if toast == text { toast = nil } }
    }

    // MARK: manual flight controls

    /// Left edge: throttle (always while flying), the optional flight stick / the RCS translate pad beside it.
    private var leftControls: some View {
        HStack(alignment: .bottom, spacing: 6 * s) {
            VerticalSlider(title: "Throttle",
                           value: Binding(get: { t.throttleCmd }, set: { engine.tsrSetThrottle($0) }),
                           valueText: String(format: "%.0f%%", t.throttleCmd * 100),
                           height: min(140, max(size.height / s - 210, 60)))
            if t.manual && ui.tsrTranslate {
                VStack(spacing: 4 * s) {
                    HStack(spacing: 4 * s) {
                        HoldTile(symbol: "arrow.up.to.line", label: "Fore") { on in fore = on; sendTranslate() }
                        HoldTile(symbol: "arrow.down.to.line", label: "Aft") { on in aft = on; sendTranslate() }
                    }
                    Joystick(title: "RCS") { v in pad = v; sendTranslate() }
                }
            } else if t.manual && joysticks {
                Joystick(title: "Steer") { v in engine.tsrSetStick(v) }
            }
        }
    }

    private func sendTranslate() {
        let y: Double = (fore ? 1 : 0) - (aft ? 1 : 0)
        engine.tsrSetTranslate(DVec3(pad.x, y, -pad.y))
    }

    /// Right edge: control pod (2 × 3 tiles) over the STAGE button.
    private var rightControls: some View {
        VStack(alignment: .trailing, spacing: 6 * s) {
            Card(padding: 4) {
                VStack(spacing: 3 * s) {
                    HStack(spacing: 3 * s) {
                        ControlTile(symbol: t.ringsShown ? "eye.fill" : "eye", label: "Rings", active: t.ringsShown, toggles: true) {
                            engine.tsrToggleRings()
                        }
                        ControlTile(symbol: "circle.grid.cross", label: "RCS", active: t.rcsOn, toggles: true) { engine.tsrSetRCS(!t.rcsOn) }
                    }
                    HStack(spacing: 3 * s) {
                        ControlTile(symbol: "arrow.up.and.down.and.arrow.left.and.right", label: "Translate", active: ui.tsrTranslate, toggles: true) {
                            ui.tsrTranslate.toggle()
                            if !ui.tsrTranslate { fore = false; aft = false; pad = .zero; engine.tsrSetTranslate(.zero) }
                        }
                        ControlTile(symbol: "scope", label: "Fine", active: t.fine, toggles: true) { engine.tsrToggleFine() }
                    }
                    HStack(spacing: 3 * s) {
                        ControlTile(symbol: "arrow.counterclockwise", label: "Roll") { engine.tsrRollStep(-1) }
                        ControlTile(symbol: "arrow.clockwise", label: "Roll") { engine.tsrRollStep(1) }
                    }
                }
            }
            if let st = t.nextStage, st != "LAUNCH" {
                GlowButton(title: st, symbol: "chevron.up.2", height: 40) { engine.tsrStage() }
            }
        }
    }

    /// Target attitude readout while the rings are up (precise numbers for the drag).
    private var attitudeReadout: some View {
        HStack(spacing: 6 * s) {
            if !t.lock.isEmpty {
                Text("HOLD " + t.lock).font(Theme.label(8 * s)).foregroundColor(Theme.onAccent)
                    .padding(.horizontal, 7 * s).frame(height: 16 * s)
                    .background(Capsule().fill(t.lock == "PROGRADE" ? Theme.good : Theme.danger))
            }
            Text(String(format: "PITCH %.0f°", t.targetPitchDeg)).foregroundColor(Theme.accent)
            Text(String(format: "HDG %03.0f°", t.targetHeadingDeg)).foregroundColor(Theme.warn)
            Text(String(format: "ROLL %.0f°", t.targetRollDeg)).foregroundColor(Theme.inkSoft)
            if t.fine { Text("FINE").foregroundColor(Theme.inkSoft) }
        }
        .font(Theme.number(9 * s)).monospacedDigit()
        .padding(.horizontal, 10 * s).frame(height: 24 * s)
        .background(Capsule().fill(Theme.card).shadow(color: Theme.shadow, radius: 4 * s, x: 0, y: 2 * s))
        .allowsHitTesting(false)
    }

    // MARK: top bar

    private var topBar: some View {
        HStack(spacing: 4 * s) {
            IconButton(symbol: "line.3.horizontal", label: "Menu", enabled: !flying) { engine.showMenu() }
            IconButton(symbol: ui.tsrMapBlend > 0.5 ? "location.north.circle" : "globe.americas.fill",
                       label: ui.tsrMapBlend > 0.5 ? "Vehicle" : "Map", active: ui.tsrMapBlend > 0.5, toggles: true) { engine.tsrToggleMap() }
            IconButton(symbol: "list.bullet.rectangle", label: "Events", active: showEvents, toggles: true) { showEvents.toggle() }
            IconButton(symbol: t.autopilot ? "a.circle.fill" : "steeringwheel", label: t.autopilot ? "Autopilot" : "Manual",
                       active: t.autopilot, toggles: true) { engine.tsrSetAutopilot(!t.autopilot) }
            if !t.idle {
                HStack(spacing: 2 * s) {
                    ForEach([1.0, 5.0, 20.0, 50.0], id: \.self) { w in
                        let ok = w <= t.maxWarp
                        Button {
                            Haptics.tap()
                            engine.tsrSetWarp(w)
                        } label: {
                            Text(String(format: "%.0f×", w)).font(Theme.number(10 * s))
                                .foregroundColor(ui.tsrWarp == w ? Theme.onAccent : Theme.ink)
                                .frame(width: 32 * s, height: 26 * s)
                                .background(Capsule().fill(ui.tsrWarp == w ? Theme.accent : Color.clear))
                                .frame(minHeight: Theme.minTap)
                                .contentShape(Rectangle())
                        }
                        .disabled(!ok)
                        .opacity(ok ? 1 : Theme.dimmed)
                    }
                }
                .padding(.horizontal, 3 * s)
                .background(Capsule().fill(Theme.card).shadow(color: Theme.shadow, radius: 4 * s, x: 0, y: 2 * s).frame(height: 32 * s))
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 0) {
                SceneText(text: t.clock, size: 13, numeric: true)
                SceneText(text: t.phase, size: 8, soft: true)
            }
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
                    Text("ORBIT!").font(Theme.display(12 * s)).foregroundColor(Theme.onAccent)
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
                    .opacity(t.staged ? Theme.dimmed : 1)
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
                                .opacity(st == 1 && t.staged ? Theme.dimmed : 1)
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
        .frame(maxWidth: controls ? max(size.width - leftW - rightW - 80 * s, 120) : min(size.width * 0.62, 520 * s))
    }

    private func actionButton(_ name: String, symbol: String? = nil, number: Int? = nil, on: Bool, used: Bool, toggle: Bool,
                              action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            HStack(spacing: 5 * s) {
                if let n = number {
                    Text("\(n)").font(Theme.display(11 * s)).foregroundColor(on ? Theme.accent : Theme.onAccent)
                        .frame(width: 20 * s, height: 20 * s)
                        .background(Circle().fill(on ? Theme.cardStrong : Theme.accent))
                } else if let sy = symbol {
                    Image(systemName: sy).font(Theme.icon(11 * s))
                }
                Text(name).font(Theme.title(11 * s)).lineLimit(1)
                if toggle {
                    Text(on ? "ON" : "OFF").font(Theme.label(7.5 * s))
                        .padding(.horizontal, 5 * s).frame(height: 14 * s)
                        .background(Capsule().fill(on ? Theme.onAccentWash : Theme.inkFaint))
                }
            }
            .foregroundColor(on ? Theme.onAccent : Theme.ink)
            .padding(.horizontal, 12 * s)
            .frame(height: 38 * s)
            .background(
                RoundedRectangle(cornerRadius: 14 * s, style: .continuous)
                    .fill(on ? AnyShapeStyle(Theme.primaryGradient) : AnyShapeStyle(Theme.card))
                    .shadow(color: on ? Theme.glow : Theme.shadow, radius: 6 * s, x: 0, y: 2 * s)
            )
            .frame(minHeight: Theme.minTap)
            .contentShape(Rectangle())
        }
        .buttonStyle(BouncyStyle())
        .disabled(used)
        .saturation(used ? 0 : 1)
        .opacity(used ? Theme.dimmed : 1)
    }

    // MARK: events

    private var eventsCard: some View {
        Card(padding: 8) {
            VStack(alignment: .leading, spacing: 3 * s) {
                CardTitle(text: "Events")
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
                                .shadow(color: d.state == 2 ? Theme.glow : .clear, radius: 3)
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
        case 4: return Theme.inactive
        default: return Theme.idle
        }
    }
}
