// GameEngine+TSRVehicles.swift — TSR vehicles after staging: focus body, take control, map view + orbit lines,
// screen projection of markers, craft action groups (tsrAction), selection, and pushTSR (the per-frame TSR HUD
// push into GameUIModel, incl. builder-craft part infos).
// Depends on: FlightSim / FlightBody, CraftFlightPlan + CraftAction, GameUIModel.
// Moved verbatim from GameEngine.swift (organize pass); no behaviour change.

import Foundation
import simd
import CoreGraphics
import QuartzCore

extension GameEngine {

    // MARK: TSR vehicles, focus, map

    static let tsrVehicleNames: [String] = ["stack", "booster", "upper", "payload"]

    /// The body the camera follows: the focused one (Take Control), else the autopilot's active vehicle.
    func tsrFocusBody(_ f: FlightSim) -> FlightBody {
        if let n = tsrFocus, let b = f.bodies.first(where: { $0.name == n }) { return b }
        return f.activeBody
    }

    /// World (render) position of the focused body's CoM.
    func tsrFocusWorld(_ f: FlightSim) -> DVec3 {
        tsrWorld(OrbitFrames.padPosition(tsrFocusBody(f).comWorld, time: f.time))
    }

    /// Bodies shown as vehicles on the map (booster, upper stage / stack, payload; not the fairing halves).
    private func tsrVehicles(_ f: FlightSim) -> [FlightBody] {
        f.bodies.filter { GameEngine.tsrVehicleNames.contains($0.name) }
    }

    /// Take Control: camera + focus go to that vehicle; every other body keeps flying (S2 on its autopilot, the
    /// booster ballistic) because the sim integrates all bodies every step regardless of focus.
    func tsrTakeControl(_ name: String) {
        guard let f = tsr, f.bodies.contains(where: { $0.name == name }) else { return }
        tsrFocus = name == f.activeBody.name ? nil : name
        ui.tsrSelected = nil
        ui.tsrMarkerPicked = nil
        camera.screenOffset = .zero
    }

    /// MAP button: ease out to the whole-Earth view, or back in to the vehicle.
    func tsrToggleMap() {
        camera.distanceGoal = camera.mapBlend > 0.5 ? 170 : 1.4e7
    }

    /// Camera-relative trajectory of every vehicle in flight: the osculating Kepler orbit from the vehicle forward,
    /// cut where it meets the surface (ballistic booster arc to impact), one strip per vehicle. Point w encodes
    /// colour index + 0.999 × fraction along (0 = focused vehicle, 1 = others).
    func tsrOrbitLines(_ f: FlightSim, cam: DVec3) -> (points: [Vec4], ranges: [Range<Int>]) {
        guard f.tPlus != nil else { return ([], []) }
        let focus = tsrFocusBody(f)
        var out: [Vec4] = []
        var ranges: [Range<Int>] = []
        let R: Double = OrbitFrames.earthRadius
        for b in tsrVehicles(f) where !b.landed && b.altitude > 2_000 && ranges.count < 4 {
            let pts = tsrVehiclePath(f, b)                // GameEngine+Orbit: Earth orbit, cut at the Moon's SOI
            if pts.count < 2 { continue }
            let colour: Float = b === focus ? 0 : 1
            let start = out.count
            let n = Double(max(pts.count - 1, 1))
            for (i, p) in pts.enumerated() {
                if i > 0 && simd_length(p) < R { break }
                let w = tsrWorld(OrbitFrames.padPosition(p, time: f.time))
                let along: Float = Float(Double(i) / n) * 0.999
                out.append(Vec4((w - cam).float, colour + along))
            }
            if out.count - start >= 2 { ranges.append(start..<out.count) } else { out.removeLast(out.count - start) }
        }
        tsrOrbitExtras(f, cam: cam, into: &out, ranges: &ranges)   // Moon orbit + Moon-referenced patches (GameEngine+Orbit)
        return (out, ranges)
    }

    /// Screen point (view points, top-left origin) of a camera-relative position; nil behind the camera.
    func tsrProject(_ rel: DVec3, view: float4x4) -> CGPoint? {
        let aspect = Float(viewSize.width / max(viewSize.height, 1))
        let vp: float4x4 = camera.projection(aspect: aspect) * view
        let clip: Vec4 = vp * Vec4(rel.float, 1)
        guard clip.w > 1e-4 else { return nil }
        let nx = Double(clip.x / clip.w), ny = Double(clip.y / clip.w)
        let sx: Double = (nx * 0.5 + 0.5) * Double(viewSize.width)
        let sy: Double = (0.5 - ny * 0.5) * Double(viewSize.height)
        return CGPoint(x: sx, y: sy)
    }

    /// Vehicle markers: shown once there is more than one vehicle or the view is zooming out to the map.
    func tsrUpdateMarkers(_ f: FlightSim, cam: DVec3, view: float4x4) {
        let vehicles = tsrVehicles(f)
        guard vehicles.count > 1 || camera.mapBlend > 0.02 else {
            if !ui.tsrMarkers.isEmpty { ui.tsrMarkers = [] }
            return
        }
        let focus = tsrFocusBody(f)
        let ec = GameEngine.earthCentreWorld
        let R: Double = OrbitFrames.earthRadius
        var list: [TSRMarker] = []
        for b in vehicles {
            // close in, the focused vehicle fills the view: no marker over it (it would eat part taps)
            if b === focus && camera.mapBlend < 0.3 { continue }
            let w = tsrWorld(OrbitFrames.padPosition(b.comWorld, time: f.time))
            // hidden behind the planet: the eye → vehicle segment enters the sphere first
            let d: DVec3 = w - cam
            let L: Double = simd_length(d)
            if L > 1 {
                let dir: DVec3 = d / L
                let oc: DVec3 = cam - ec
                let bq: Double = simd_dot(oc, dir)
                let cq: Double = simd_dot(oc, oc) - R * R
                let disc: Double = bq * bq - cq
                if disc > 0 {
                    let t: Double = -bq - disc.squareRoot()
                    if t > 0 && t < L - 50 { continue }
                }
            }
            guard let p = tsrProject(d, view: view) else { continue }
            let label: String
            switch b.name {
            case "stack": label = "TSR"
            case "booster": label = "BOOSTER"
            case "upper": label = "S2"
            default: label = "BANANA"
            }
            let detail = b.landed ? "DOWN" : String(format: "%.0f KM", max(b.altitude, 0) / 1000)
            let mx: Double = (Double(p.x) * 2).rounded() / 2
            let my: Double = (Double(p.y) * 2).rounded() / 2
            list.append(TSRMarker(id: b.name, label: label, detail: detail, x: mx, y: my, focused: b === focus))
        }
        list += tsrOrbitMarkers(f, cam: cam, view: view)   // Moon / Ap / Pe / burn markers (GameEngine+Orbit)
        if list != ui.tsrMarkers { ui.tsrMarkers = list }
    }

    /// Flight ids an action group drives.
    private func actionIDs(_ a: CraftAction, _ plan: CraftFlightPlan) -> [String] {
        var ids: [String] = []
        for p in a.parts { ids += plan.flightIDs[p] ?? [] }
        return ids
    }

    private func flightActionState(_ a: CraftAction, _ plan: CraftFlightPlan, _ f: FlightSim) -> FlightActionState {
        let ids = actionIDs(a, plan)
        let engines = ids.compactMap { f.engine($0) }
        let rcs = f.thrusters.filter { ids.contains($0.id) }
        let toggle = !engines.isEmpty || !rcs.isEmpty
        let on = toggle && engines.allSatisfy { $0.enabled } && rcs.allSatisfy { $0.enabled }
        var spent = true
        var oneShots = 0
        for id in ids {
            switch id {
            case "interstage": oneShots += 1; if f.bodyU == nil { spent = false }
            case "fairing": oneShots += 1; if f.fairing == "attached" { spent = false }
            case "payload": oneShots += 1; if !f.payloadSep { spent = false }
            default: break
            }
        }
        return FlightActionState(id: a.id, name: a.name, toggle: toggle, on: on, used: !toggle && oneShots > 0 && spent)
    }

    /// Action-group button in flight: engines / RCS toggle (engines on the pad = launch), separators separate, the
    /// fairing deploys, the payload releases. The autopilot keeps flying around what the player did.
    func tsrAction(_ aid: Int) {
        guard let f = tsr, let plan = tsrPlan, let a = plan.craft.actions.first(where: { $0.id == aid }) else { return }
        let ids = actionIDs(a, plan)
        let engines = ids.filter { f.engine($0) != nil }
        if !engines.isEmpty {
            if f.phase == "idle" && engines.contains(where: { $0.hasPrefix("booster") }) {
                for id in engines { _ = f.setEnabled(id, true) }
                f.launch()
            } else {
                let turnOn = !engines.allSatisfy { f.engine($0)?.enabled == true }
                for id in engines { _ = f.setEnabled(id, turnOn) }
            }
        }
        let rcs = ids.filter { $0.contains(".rcs.") }
        if !rcs.isEmpty {
            let turnOn = !f.thrusters.filter { rcs.contains($0.id) }.allSatisfy { $0.enabled }
            for id in rcs { _ = f.setEnabled(id, turnOn) }
        }
        if ids.contains("interstage") { _ = f.perform(.separate, on: "interstage") }
        if ids.contains("fairing") { _ = f.perform(.separate, on: "fairing") }
        if ids.contains("payload") { _ = f.perform(.deploy, on: "payload") }
        pushTSR(f)
    }

    /// Engine-diagram dot tapped: select that engine (blue pulse + its control bubble).
    func tsrSelect(_ id: String) {
        ui.tsrSelected = ui.tsrSelected == id ? nil : id
    }

    /// Hull section id ("booster.engines", "fairing.plusX.nose") → HUD label ("Booster engines", "Fairing nose").
    static func partLabel(_ id: String) -> String {
        guard !id.isEmpty else { return "" }
        var words: [String] = []
        for p in id.split(separator: ".") where p != "plusX" && p != "minusX" {
            var w = ""
            for c in p {
                if c.isUppercase { w += " " + c.lowercased() } else { w.append(c) }
            }
            words.append(w)
        }
        let s = words.joined(separator: " ").replacingOccurrences(of: "rvac", with: "RVac")
        return s.prefix(1).uppercased() + s.dropFirst()
    }

    func pushTSR(_ f: FlightSim) {
        var u = TSRUIState()
        let t = f.snapshot()
        u.phase = TSRUIState.phaseName(f.phase)
        if let tp = t.tPlus {
            u.clock = "T+ " + GameEngine.clock(tp)
        } else if let c = padCount {
            u.clock = "T- " + GameEngine.clock(max(c, 0).rounded(.up))                // pad terminal count
            if f.phase == "idle" { u.phase = "TERMINAL COUNT" }
        } else {
            u.clock = f.phase == "idle" ? "T- 00:00:35" : "T- 00:00:00"
        }
        u.stage = t.stage
        u.altitudeKm = t.altitude / 1000
        u.speed = t.speedInertial
        u.airSpeed = t.speedRelative
        u.apoKm = t.apoapsis.map { $0 / 1000 }
        u.periKm = t.periapsis.map { $0 / 1000 }
        u.qKPa = t.dynamicPressure / 1000
        u.maxQKPa = t.maxQ / 1000
        u.mach = t.mach
        u.accelG = t.accelG
        u.aoaDeg = t.speedRelative > 20 ? t.angleOfAttackDeg : 0
        u.structLoad = t.structuralLoad
        u.structJoint = t.structuralJoint
        u.structWarn = t.structuralWarning
        u.downrangeKm = t.downrange / 1000
        u.boosterPropT = t.boosterPropellant / 1000
        u.upperPropT = t.upperPropellant / 1000
        u.targetKm = t.targetAltitude / 1000
        u.orbit = t.orbitAchieved
        u.fairing = t.fairing
        u.payloadFlags = t.payloadFlags
        u.heatWarning = t.heatWarning
        u.heatPart = GameEngine.partLabel(t.hottestPart)
        // whole kelvin / kW steps: the UI push only republishes when something visible changed
        u.skinK = t.skinTempMax.rounded()
        u.skinLimitK = t.skinTempLimit.rounded()
        u.heatFluxKW = (t.heatFlux / 1000).rounded()
        u.peakHeatFluxKW = (t.peakHeatFlux / 1000).rounded()
        let simEvents: [String] = f.events.suffix(7).map { (e: FlightEvent) -> String in
            let ts = e.tPlus.map { String(format: "T+%03.0f", $0) } ?? "T-"
            return ts + "  " + e.text
        }
        u.events = Array((padEvents + simEvents).suffix(7))                       // pad count events first
        u.parts = f.parts
        u.idle = f.phase == "idle"
        u.engineOn = f.engines.map { $0.sim.combustion > 0.05 }
        u.engineEnabled = f.engines.map { $0.enabled }
        // engine diagram: one dot per engine at its real (x, z) on its stage, scaled by the stage radius
        for e in f.engines {
            let stage = e.segment === f.segB ? 1 : 2
            let R: Double = max(e.segment.spec.radius, 0.5)
            let s = e.sim
            var st = 0
            if !e.enabled { st = 4 }
            else if s.phase == .failure { st = 3 }
            else if s.phase.isRunning { st = 2 }
            else if s.phase.isStarting || s.phase == .shutdown { st = 1 }
            let er: Double = s.def.exitDiameterM / 2 / R
            u.engineDots.append(EngineDot(id: e.id, stage: stage, x: e.slot.pivot.x / R, y: e.slot.pivot.z / R, size: er,
                                          state: st, throttle: s.throttleActualValue))
        }
        let bCap: Double = (f.segB.spec.lox?.capacity ?? 0) + (f.segB.spec.ch4?.capacity ?? 0)
        let uCap: Double = (f.segU.spec.lox?.capacity ?? 0) + (f.segU.spec.ch4?.capacity ?? 0)
        u.boosterPropFrac = bCap > 0 ? (f.segB.lox + f.segB.ch4) / bCap : 0
        u.upperPropFrac = uCap > 0 ? (f.segU.lox + f.segU.ch4) / uCap : 0
        // stage Δv / burn time / feed note (FlightSim.stageReadouts via telemetry), rounded so the 10 Hz push only
        // republishes when the readout visibly changes
        let sr = t.stages
        u.stageDeltaV = sr.map { ($0.deltaV / 10).rounded() * 10 }
        u.stageBurnTime = sr.map { $0.burnTime.rounded() }
        u.stageFeed = sr.map { $0.feed }
        u.staged = f.bodyU != nil
        // manual flight
        u.autopilot = f.autopilotOn
        u.manual = f.manual != nil
        u.manualPending = f.manualPending
        u.throttleCmd = f.manual?.throttle ?? f.stageThrottleCommand
        u.throttleActual = f.engines.filter { f.controlledBody.contains($0.segment) && $0.running }.map { $0.sim.throttleActualValue }.max() ?? 0
        u.rcsOn = f.manual?.rcs ?? f.thrusters.contains { $0.enabled }
        let gas = f.rcsGasState(f.controlledBody)
        u.rcsGasKg = gas.gas.rounded()
        u.rcsGasPct = gas.capacity > 0 ? (gas.gas / gas.capacity * 100).rounded() : 0
        if !gas.thrusters { u.rcsAlert = "" }
        else if gas.capacity <= 0 { u.rcsAlert = "NO RCS TANK" }
        else if gas.gas < 0.1 { u.rcsAlert = "RCS EMPTY" }
        else if gas.gas < 0.1 * gas.capacity { u.rcsAlert = "RCS LOW" }
        else { u.rcsAlert = "" }
        // a commanded burn that cannot start says why (FlightSim.burnBlocker); a vent settle in progress is shown too
        u.burnAlert = !f.burnBlocker.isEmpty ? f.burnBlocker : (f.ventSettling(f.controlledBody) ? "VENT SETTLE: no RCS ullage" : "")
        u.lock = f.manual.map { $0.lock == .prograde ? "PROGRADE" : ($0.lock == .retrograde ? "RETROGRADE" : "") } ?? ""
        u.targetRollDeg = f.manual?.targetRollDeg ?? 0
        u.targetPitchDeg = f.manual?.targetPitchDeg ?? f.noseAngles.pitchDeg
        u.targetHeadingDeg = f.manual?.targetHeadingDeg ?? f.noseAngles.headingDeg
        u.nextStage = tsrNextStage(f)
        u.maxWarp = tsrMaxWarp(f)
        u.ringsShown = ringsShown
        u.ringsToggle = ringsToggle
        u.fine = ringFine
        u.flying = f.tPlus != nil
        u.orbitInfo = orbitReadout(f, t)                 // orbital elements + node (GameEngine+Orbit)
        u.warpLevels = tsrWarpLevels(f)
        if let plan = tsrPlan {
            u.vehicleName = plan.craft.name
            let st = plan.craft.stats()
            u.boosterFuel = st.stages.first?.propellantType?.name ?? "Methalox"
            u.upperFuel = st.stages.count > 1 ? (st.stages[1].propellantType?.name ?? "Methalox") : "Methalox"
            u.actions = plan.craft.actions.map { flightActionState($0, plan, f) }
            u.parts = craftPartInfos(u.parts, plan, st)
        }
        if u != ui.tsr { ui.tsr = u }
    }

    /// Flight part-card names for a builder craft: the craft's own parts (CraftPart.displayName, the builder's names),
    /// never the TSR preset's. Ids stay the sim's; only the names change.
    private func craftPartInfos(_ parts: [FlightPartInfo], _ plan: CraftFlightPlan, _ st: CraftStats) -> [FlightPartInfo] {
        var names: [String: String] = [:]
        for (pid, ids) in plan.flightIDs {
            guard let p = plan.craft.part(pid) else { continue }
            for (j, id) in ids.enumerated() {
                names[id] = p.kind == .rcs ? "RCS thruster \(j + 1)" : p.displayName
            }
        }
        func fuel(_ stage: Int) -> String {
            let pt: Propellant? = stage < st.stages.count ? st.stages[stage].propellantType : nil
            switch pt ?? .methalox {
            case .kerolox: return "RP-1"
            case .hydrolox: return "LH2"
            case .methalox: return "CH4"
            }
        }
        return parts.map { info in
            var q = info
            let stage: Int = info.id.hasPrefix("upper") ? 1 : 0
            let stageName = "Stage \(stage + 1)"
            switch info.kind {
            case "engine", "rcs":
                q.name = (names[info.id] ?? (info.kind == "rcs" ? "RCS thruster" : "Engine")) + " · " + stageName
            case "skirt":
                q.name = stageName + " engines"
            case "rcsTank":
                q.name = stageName + " RCS tank (N₂)"
            case "tank":
                q.name = stageName + (info.id.hasSuffix(".lox") ? " LOX tank" : " " + fuel(stage) + " tank")
            case "interstage":
                q.name = names[info.id] ?? "Stage separation"
            default:
                q.name = names[info.id] ?? info.name
            }
            return q
        }
    }
}
