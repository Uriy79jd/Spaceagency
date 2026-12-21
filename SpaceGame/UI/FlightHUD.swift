import SwiftUI

// In-flight HUD (Ren 2026-12-02): our own friendly mobile-game telemetry (not a webcast look). Top bar (Menu · Map ·
// time warp · Reset / LAUNCH), a movable flight card with chunky speed / altitude gauges, a movable vehicle card with
// fuel bars per stage (propellant colours) and the engine diagram generated from the real craft (one dot per engine
// at its real position, live state, tap = select + blue pulse + control bubble), the action-group buttons along the
// bottom (Juno-style, the player's names), and a collapsible event log. Inside the safe area; looks from Theme.swift.
// Manual control rebuild (Camren 2026-12-21): steering is the round steer pad beside the throttle (SteerPad: drag and
// the target swings that way on screen, tap to nudge, HOLD / PRO / RETRO); drags in the 3-D view only orbit the camera.
// Manual flight (Ren 02:41-02:58): left-edge throttle slider (10 % ticks), STAGE bottom-right, AP toggle in the top
// bar (any control input hands off), a control pod (steering rings, RCS, translate, fine detents, roll), optional
// joysticks (Settings, off by default), RCS translate pad; the steering rings themselves are drawn in 3-D (renderer)
// with their knobs in SteeringMarkersLayer and are dragged straight in the 3-D view (GameEngine+Manual).
// Compact pass (Camren 2026-12-11: "too big, distracting, looks cheap"): see-through glass panels (Theme.swift),
// small controls, a slim telemetry strip, a round STAGE button, a small steering pad (tap = 1° nudge, hold = slow
// turn) beside the throttle while flying manually, and hold-to-roll arrows (release = the controller stops the roll
// and holds it, FlightSim+Manual).

struct FlightHUD: View {
    @ObservedObject var ui: GameUIModel
    let engine: GameEngine
    let size: CGSize
    @Environment(\.uiScale) private var s
    @State private var showEvents = false
    @State private var showOrbit = false              // orbit + maneuver panel (OrbitPanels.swift)
    @State private var stripDetail = false
    @State private var toast: String? = nil
    @State private var fore = false
    @State private var aft = false
    @State private var pad = SIMD2<Double>(0, 0)
    @AppStorage(GameSettings.Key.joysticks) private var joysticks = false

    private var t: TSRUIState { ui.tsr }
    private var flying: Bool { !t.idle && t.phase != "PAYLOAD DEPLOYED" }
    /// Manual-flight controls on screen (after liftoff).
    private var controls: Bool { t.flying }
    private var leftW: CGFloat { controls ? (showPad ? 170 * s : 52 * s) : 0 }
    private var rightW: CGFloat { controls ? 96 * s : 0 }
    /// Steer pad beside the throttle (drag = the target moves that way on screen): manual flight, not translating,
    /// no optional joystick.
    private var showPad: Bool { t.manual && !ui.tsrTranslate && !joysticks }

    var body: some View {
        ZStack {
            topBar.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            DraggablePanel(id: "flight.vehicle", alignment: .trailing, bounds: CGSize(width: size.width - rightW, height: size.height)) { vehicleCard }
                .padding(.trailing, rightW)
                .frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 4 * s) {
                actionRow
                telemetryStrip
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            if controls {
                leftControls.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                rightControls.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                if t.ringsShown { attitudeReadout.padding(.top, 50 * s).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top) }
            }
            if t.structWarn > 0 {
                StructureBanner(level: t.structWarn, joint: t.structJoint, load: t.structLoad)
                    .padding(.top, 44 * s).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            if let m = toast {
                Toast(text: m).padding(.top, 72 * s).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .allowsHitTesting(false)
            }
            if showEvents {
                DraggablePanel(id: "flight.events", alignment: .topTrailing, bounds: size) { eventsCard }
                    .transition(.opacity)
            }
            if showOrbit && !t.idle {
                DraggablePanel(id: "flight.orbit", alignment: .topLeading, bounds: CGSize(width: size.width - leftW, height: size.height)) {
                    OrbitPanel(ui: ui, engine: engine) { showOrbit = false }
                }
                .padding(.leading, leftW)
                .padding(.top, 40 * s)
                .transition(.opacity)
            }
        }
        .animation(Theme.spring, value: showEvents)
        .animation(Theme.spring, value: showOrbit)
        .onChange(of: ui.tsrMapBlend > 0.5) { _, inMap in if inMap && t.flying { showOrbit = true } }
        .animation(Theme.spring, value: toast)
        .animation(Theme.spring, value: controls)
        .animation(Theme.spring, value: t.structWarn)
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
            } else if showPad {
                SteerPad(pitchDeg: t.targetPitchDeg, headingDeg: t.targetHeadingDeg, lock: t.lock,
                         began: { engine.steerPadBegan() },
                         moved: { dx, dy in engine.steerPadMoved(dx: dx, dy: dy) },
                         ended: { engine.steerPadEnded() },
                         tapped: { dx, dy in engine.steerPadTap(dx: dx, dy: dy) },
                         hold: { engine.steerHoldNose() },
                         pro: { engine.steerLock(.prograde) },
                         retro: { engine.steerLock(.retrograde) })
            }
        }
    }

    private func sendTranslate() {
        let y: Double = (fore ? 1 : 0) - (aft ? 1 : 0)
        engine.tsrSetTranslate(DVec3(pad.x, y, -pad.y))
    }

    /// Right edge: control pod (2 × 3 tiles) over the big round STAGE button.
    private var rightControls: some View {
        VStack(alignment: .trailing, spacing: 6 * s) {
            Card(padding: 3) {
                VStack(spacing: 3 * s) {
                    HStack(spacing: 3 * s) {
                        ControlTile(symbol: t.ringsShown ? "eye.fill" : "eye", label: "Guides", active: t.ringsShown, toggles: true) {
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
                    // hold to roll, let go and it stops and holds (Camren 2026-12-11)
                    HStack(spacing: 3 * s) {
                        HoldTile(symbol: "arrow.counterclockwise", label: "Roll L") { on in engine.tsrSetRollRate(on ? -1 : 0) }
                        HoldTile(symbol: "arrow.clockwise", label: "Roll R") { on in engine.tsrSetRollRate(on ? 1 : 0) }
                    }
                }
            }
            if let st = t.nextStage, st != "LAUNCH" {
                BigRoundButton(title: st, symbol: "chevron.up.2", size: 54) { engine.tsrStage() }
                    .padding(.trailing, 12 * s)
            }
        }
    }

    /// Target attitude readout while the rings are up (precise numbers for the drag).
    private var attitudeReadout: some View {
        HStack(spacing: 6 * s) {
            if !t.lock.isEmpty {
                Text("HOLD " + t.lock).font(Theme.label(7 * s)).tracking(0.8).foregroundColor(Theme.onAccent)
                    .padding(.horizontal, 6 * s).frame(height: 14 * s)
                    .background(Capsule().fill(t.lock == "PROGRADE" ? Theme.good : Theme.danger))
            }
            Text(String(format: "PITCH %.0f°", t.targetPitchDeg)).foregroundColor(Theme.accentBright)
            Text(String(format: "HDG %03.0f°", t.targetHeadingDeg)).foregroundColor(Theme.warn)
            Text(String(format: "ROLL %.0f°", t.targetRollDeg)).foregroundColor(Theme.inkSoft)
            if t.fine { Text("FINE").foregroundColor(Theme.inkSoft) }
        }
        .font(Theme.number(8.5 * s)).monospacedDigit()
        .padding(.horizontal, 9 * s).frame(height: 20 * s)
        .background(Theme.panel(10 * s))
        .allowsHitTesting(false)
    }

    // MARK: top bar

    private var topBar: some View {
        HStack(spacing: 4 * s) {
            IconButton(symbol: "line.3.horizontal", enabled: !flying) { engine.showMenu() }
            IconButton(symbol: "figure.walk", label: "Explore", enabled: !flying) { engine.openExplore(.pad) }
            if ui.craftHasCabin {
                IconButton(symbol: "door.left.hand.open", label: "Go inside") { engine.enterCabin() }
            }
            IconButton(symbol: ui.tsrMapBlend > 0.5 ? "location.north.circle" : "globe.americas",
                       active: ui.tsrMapBlend > 0.5, toggles: true) { engine.tsrToggleMap() }
            IconButton(symbol: "list.bullet.rectangle", active: showEvents, toggles: true) { showEvents.toggle() }
            IconButton(symbol: "circle.circle", label: "Orbit", active: showOrbit, toggles: true) { showOrbit.toggle() }
            IconButton(symbol: t.autopilot ? "a.circle" : "steeringwheel", label: t.autopilot ? "Auto" : "Manual",
                       active: t.autopilot, toggles: true) { engine.tsrSetAutopilot(!t.autopilot) }
            if !t.idle {
                HStack(spacing: 2 * s) {
                    ForEach(t.warpLevels, id: \.self) { w in
                        let ok = w <= t.maxWarp
                        Button {
                            Haptics.tap()
                            engine.tsrSetWarp(w)
                        } label: {
                            Text(w >= 1000 ? String(format: "%.0fk×", w / 1000) : String(format: "%.0f×", w)).font(Theme.number(8.5 * s))
                                .foregroundColor(ui.tsrWarp == w ? Theme.onAccent : Theme.ink)
                                .frame(width: 26 * s, height: 20 * s)
                                .background(Group {
                                    if ui.tsrWarp == w { ChunkyFace(fill: Theme.accent, radius: 6 * s) }
                                })
                                .frame(minHeight: Theme.minTap)
                                .contentShape(Rectangle())
                        }
                        .disabled(!ok)
                        .opacity(ok ? 1 : Theme.dimmed)
                    }
                }
                .padding(.horizontal, 3 * s)
                .background(Theme.panel(Theme.tileRadius * s).frame(height: 26 * s))
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 0) {
                SceneText(text: t.clock, size: 13, numeric: true)
                SceneText(text: t.phase, size: 8, soft: true)
            }
            if t.idle {
                GlowButton(title: "Launch", symbol: "play.fill") { engine.tsrLaunch() }
            } else if !flying || t.orbit {
                IconButton(symbol: "arrow.counterclockwise", label: "Reset") { engine.resetTSR() }
            }
        }
    }

    // MARK: gauges

    /// Slim bottom-centre strip: speed · throttle · altitude (+ apoapsis / periapsis); tap for Q, Mach,
    /// acceleration. Rounded monospaced digits, hairline dividers.
    private var telemetryStrip: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                cell("Speed", speedValue, speedUnit, Theme.accent)
                stripDivider
                throttleCell
                stripDivider
                cell("Altitude", altValue, altUnit, Theme.good)
                stripDivider
                cell("Apo / Peri", apoPeri, "", Theme.ink)
                if t.heatWarning > 0 {
                    stripDivider
                    heatChip
                }
                if !t.rcsAlert.isEmpty && (t.manual || t.rcsOn) {
                    stripDivider
                    rcsChip
                }
                if t.orbit {
                    stripDivider
                    Text("ORBIT").font(Theme.label(8 * s)).tracking(1.2).foregroundColor(Theme.good).padding(.horizontal, 8 * s)
                }
            }
            .frame(height: 28 * s)
            if stripDetail {
                Rectangle().fill(Theme.divider).frame(height: 1)
                HStack(spacing: 0) {
                    cell("Q", String(format: "%.1f", t.qKPa), "kPa", Theme.ink)
                    stripDivider
                    cell("Mach", String(format: "%.1f", t.mach), "", Theme.ink)
                    stripDivider
                    cell("Accel", String(format: "%.2f", t.accelG), "g", t.accelG > 4 ? Theme.warn : Theme.ink)
                    stripDivider
                    cell("AoA", String(format: "%.1f", t.aoaDeg), "°", t.aoaDeg > 5 && t.qKPa > 5 ? Theme.warn : Theme.ink)
                    stripDivider
                    cell("Load", String(format: "%.0f", t.structLoad * 100), "%",
                         t.structWarn >= 2 || t.structLoad >= 1 ? Theme.danger : (t.structLoad >= 0.8 ? Theme.warn : Theme.ink))
                    stripDivider
                    cell("RCS N₂", String(format: "%.0f", t.rcsGasPct), "%", rcsTint)
                    stripDivider
                    cell("Skin", String(format: "%.0f", t.skinK), "K", heatTint)
                    stripDivider
                    cell("Heat", String(format: "%.0f", t.heatFluxKW), "kW/m²", heatTint)
                    ForEach(t.payloadFlags, id: \.self) { f in
                        stripDivider
                        Text(f.replacingOccurrences(of: "_", with: " ")).font(Theme.label(7 * s)).foregroundColor(Theme.warn).padding(.horizontal, 6 * s)
                    }
                }
                .frame(height: 24 * s)
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 4 * s)
        .background(Theme.panel(Theme.cardRadius * s))
        .contentShape(Rectangle())
        .onTapGesture {
            Haptics.toggle(!stripDetail)
            withAnimation(Theme.spring) { stripDetail.toggle() }
        }
        .padding(.bottom, 2 * s)
    }

    /// Entry-heating colour: orange past the hottest part's warning temperature, red near its failure temperature.
    private var heatTint: Color { t.heatWarning >= 2 ? Theme.danger : (t.heatWarning == 1 ? Theme.warn : Theme.ink) }

    /// HEAT warning chip in the main strip: the hottest part (past its material's warning temperature) and its skin K.
    private var heatChip: some View {
        VStack(spacing: 0) {
            Text(t.heatWarning >= 2 ? "HEAT CRITICAL" : "HEAT").font(Theme.label(5.8 * s)).tracking(0.9).foregroundColor(heatTint).lineLimit(1)
            Text(String(format: "%@ %.0f K", t.heatPart, t.skinK))
                .font(Theme.number(9 * s)).monospacedDigit().foregroundColor(heatTint).lineLimit(1).minimumScaleFactor(0.6)
        }
        .padding(.horizontal, 8 * s)
        .frame(minWidth: 58 * s)
    }

    /// RCS gas: red when the vehicle has thrusters but no RCS tank or an empty one, amber below 10 %.
    private var rcsTint: Color {
        t.rcsAlert == "RCS LOW" ? Theme.warn : (t.rcsAlert.isEmpty ? Theme.ink : Theme.danger)
    }

    /// RCS warning chip in the main strip (no tank / empty / low) with the gas left.
    private var rcsChip: some View {
        VStack(spacing: 0) {
            Text(t.rcsAlert).font(Theme.label(5.8 * s)).tracking(0.9).foregroundColor(rcsTint).lineLimit(1)
            Text(t.rcsAlert == "NO RCS TANK" ? "NO N₂" : String(format: "N₂ %.0f kg", t.rcsGasKg))
                .font(Theme.number(9 * s)).monospacedDigit().foregroundColor(rcsTint).lineLimit(1).minimumScaleFactor(0.6)
        }
        .padding(.horizontal, 8 * s)
        .frame(minWidth: 58 * s)
    }

    private var stripDivider: some View { Rectangle().fill(Theme.divider).frame(width: 1, height: 16 * s) }

    private func cell(_ k: String, _ v: String, _ unit: String, _ tint: Color) -> some View {
        VStack(spacing: 0) {
            Text(k.uppercased()).font(Theme.label(5.6 * s)).tracking(0.9).foregroundColor(Theme.inkSoft).lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 2 * s) {
                Text(v).font(Theme.number(11 * s)).monospacedDigit().foregroundColor(tint).lineLimit(1).minimumScaleFactor(0.6)
                if !unit.isEmpty { Text(unit).font(Theme.label(6.2 * s)).foregroundColor(Theme.inkSoft) }
            }
        }
        .padding(.horizontal, 8 * s)
        .frame(minWidth: 56 * s)
    }

    /// Throttle readout in the strip: a thin bar + percent (the control itself is the slider on the left edge).
    private var throttleCell: some View {
        VStack(spacing: 2 * s) {
            Text("THROTTLE").font(Theme.label(5.6 * s)).tracking(0.9).foregroundColor(Theme.inkSoft)
            HStack(spacing: 4 * s) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Theme.inkFaint)
                        Capsule().fill(Theme.sunny)
                            .frame(width: g.size.width * CGFloat(min(max(t.throttleCmd, 0), 1)))
                            .animation(.easeOut(duration: 0.2), value: t.throttleCmd)
                    }
                }
                .frame(width: 44 * s, height: 4 * s)
                Text(String(format: "%3.0f%%", t.throttleCmd * 100)).font(Theme.number(9 * s)).monospacedDigit().foregroundColor(Theme.ink)
            }
        }
        .padding(.horizontal, 8 * s)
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

    /// "Stage 2 · Methalox" plus the feed note (ULLAGE / HEADER / XFEED / DRY) when there is one.
    private func stageTitle(_ k: Int, _ fuel: String) -> String {
        let note: String = k < t.stageFeed.count ? t.stageFeed[k] : ""
        return "Stage \(k + 1) · " + fuel + (note.isEmpty ? "" : " · " + note)
    }

    /// "72% · Δv 2.9 km/s · 64 s": load, Δv left (rocket equation) and full-throttle burn time left.
    private func stageDetail(_ k: Int, _ frac: Double) -> String {
        let pct: String = String(format: "%.0f%%", frac * 100)
        guard k < t.stageDeltaV.count, t.stageDeltaV[k] > 0 else { return pct }
        let dv: String = String(format: "Δv %.1f km/s", t.stageDeltaV[k] / 1000)
        let bt: String = String(format: "%.0f s", t.stageBurnTime[k])
        return pct + " · " + dv + " · " + bt
    }

    private var vehicleCard: some View {
        Card(padding: 8) {
            VStack(alignment: .leading, spacing: 6 * s) {
                CardTitle(text: t.vehicleName)
                FuelBar(title: stageTitle(0, t.boosterFuel), fraction: t.boosterPropFrac,
                        detail: stageDetail(0, t.boosterPropFrac), tint: Theme.fuel(t.boosterFuel))
                    .opacity(t.staged ? Theme.dimmed : 1)
                FuelBar(title: stageTitle(1, t.upperFuel), fraction: t.upperPropFrac,
                        detail: stageDetail(1, t.upperPropFrac), tint: Theme.fuel(t.upperFuel))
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
                Text("Tap an engine or any part for its controls").font(Theme.body(6.8 * s)).foregroundColor(Theme.inkSoft)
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
                    NumberBadge(number: n, tint: on ? Theme.onAccent.opacity(0.85) : Theme.accent, size: 12)
                } else if let sy = symbol {
                    Image(systemName: sy).font(Theme.icon(10 * s))
                }
                Text(name).font(Theme.label(9 * s)).lineLimit(1)
                if toggle {
                    Text(on ? "ON" : "OFF").font(Theme.number(6.5 * s))
                        .padding(.horizontal, 4 * s).frame(height: 12 * s)
                        .background(Capsule().fill(on ? Theme.onAccentWash : Theme.inkFaint))
                }
            }
            .foregroundColor(on ? Theme.onAccent : Theme.ink)
            .padding(.horizontal, 9 * s)
            .frame(height: 26 * s)
            .background(ChunkyFace(fill: on ? Theme.accent : Theme.cardStrong, radius: Theme.buttonRadius * s))
            .padding(.bottom, Theme.lipDepth * s)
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
