// GameEngine+Orbit.swift — orbital mechanics in the TSR mode: the orbit / maneuver readout pushed to the HUD
// (OrbitReadout), the player's maneuver actions (plan, execute, cancel), on-rails time-warp levels, and the map
// overlay pieces: the Moon's orbit line, Moon-referenced trajectory patches, Earth orbits cut at the Moon's SOI,
// and the Moon / Ap / Pe / node / SOI markers.
// Depends on: FlightSim (+Orbit, +Maneuvers), Physics/Orbit (OrbitalElements, Kepler, SOI, MoonEphemeris),
// GameUIModel (OrbitReadout, NodeReadout, TSRMarker). Moon rendering itself (a lit sphere) is a later graphics pass;
// the map shows its orbit line and a marker.

import Foundation
import simd
import CoreGraphics

extension GameEngine {

    // MARK: HUD readout

    func orbitReadout(_ f: FlightSim, _ t: FlightTelemetry) -> OrbitReadout {
        var o = OrbitReadout()
        let el = t.orbit
        o.body = t.referenceBody
        o.shape = el.shape.rawValue
        o.apKm = t.apoapsis.map { $0 / 1000 }
        o.peKm = t.periapsis.map { $0 / 1000 }
        o.timeToAp = el.timeToApoapsis
        o.timeToPe = el.timeToPeriapsis
        o.inclinationDeg = el.inclinationDeg
        o.eccentricity = el.eccentricity
        o.semiMajorKm = el.semiMajorAxis.map { $0 / 1000 }
        o.period = el.period
        o.lanDeg = el.longitudeOfNodeDeg
        o.argPeDeg = el.argumentOfPeriapsisDeg
        o.trueAnomalyDeg = el.trueAnomalyDeg
        o.speed = el.speed
        o.circularSpeed = el.circularSpeed
        o.escapeSpeed = el.escapeSpeed
        o.impacts = el.impacts && f.tPlus != nil
        o.stageDeltaV = t.stageDeltaV
        o.canPlan = f.canPlanManeuver
        if let enc = t.encounter {
            let into = enc.body == .moon
            let pe: Double = enc.elements.periapsisAltitude / 1000
            let what = into ? String(format: "Moon SOI in %@ · Pe %.0f km", FlightSim.duration(enc.time - f.time), pe)
                            : "Leaves the Moon's SOI in " + FlightSim.duration(enc.time - f.time)
            o.encounter = into && enc.elements.impacts ? what + " · IMPACT" : what
        }
        if let n = t.maneuver {
            o.node = NodeReadout(title: n.kind.title, deltaV: n.deltaVMagnitude, totalDeltaV: n.totalDeltaV, prograde: n.prograde,
                                 normal: n.normal, radial: n.radial, burnTime: n.burnTime,
                                 timeToIgnition: n.startTime - f.time, remaining: t.maneuverRemaining, armed: t.maneuverArmed,
                                 burning: f.phase == "nodeBurn", short: n.totalDeltaV > t.stageDeltaV + 0.5, note: n.note)
        }
        if let last = f.events.last(where: { $0.kind == "maneuver" || $0.kind == "burn" || $0.kind == "soi" }) { o.lastMessage = last.text }
        return o
    }

    /// Time-warp levels the top bar offers: physics warp up to 50×, on-rails warp beyond while coasting in space.
    func tsrWarpLevels(_ f: FlightSim) -> [Double] {
        var w: [Double] = [1, 5, 20, 50]
        if f.canWarpOnRails { w += [1_000, 10_000, 100_000] }
        return w
    }

    // MARK: player actions

    /// Plan a node for the controlled vehicle; the HUD shows the result (or the planner's reason in the event log).
    func tsrPlanManeuver(_ req: ManeuverRequest) {
        guard let f = tsr else { return }
        _ = f.planManeuver(req)
        pushTSR(f)
    }

    /// Fly the planned node on the autopilot (manual: the node stays as a Δv target).
    func tsrExecuteManeuver() {
        guard let f = tsr else { return }
        _ = f.executeManeuver()
        pushTSR(f)
    }

    func tsrCancelManeuver() {
        guard let f = tsr else { return }
        f.cancelManeuver()
        pushTSR(f)
    }

    // MARK: map overlay

    /// Extra orbit-line strips for the map: the Moon's orbit (colour 2), the focused vehicle's Moon-referenced
    /// trajectory drawn around the Moon's current position (colour 3), and, for an Earth orbit that reaches the
    /// Moon's SOI, its continuation inside the SOI from the predicted encounter (colour 3).
    func tsrOrbitExtras(_ f: FlightSim, cam: DVec3, into out: inout [Vec4], ranges: inout [Range<Int>]) {
        guard f.tPlus != nil else { return }
        let moon = MoonEphemeris.state(at: f.time)
        func world(_ eci: DVec3) -> DVec3 { tsrWorld(OrbitFrames.padPosition(eci, time: f.time)) }
        func strip(_ pts: [DVec3], colour: Float, offset: DVec3) {
            guard pts.count >= 2 else { return }
            let start = out.count
            let n: Double = Double(max(pts.count - 1, 1))
            for (i, p) in pts.enumerated() {
                let w: DVec3 = world(p + offset) - cam
                let along: Float = Float(Double(i) / n) * 0.999
                out.append(Vec4(w.float, colour + along))
            }
            ranges.append(start..<out.count)
        }
        // the Moon's orbit, only once the view is zoomed out far enough to matter
        if camera.mapBlend > 0.3 {
            let pts = Kepler.trajectoryPoints(moon.position, moon.velocity, mu: MoonEphemeris.mu, maxRadius: 1e12, count: 160)
            strip(pts, colour: 2, offset: .zero)
        }
        let b = tsrFocusBody(f)
        guard !b.landed, b.orbit.assigned else { return }
        if b.orbit.reference == .moon {
            let pts = Kepler.trajectoryPoints(b.orbit.relPosition, b.orbit.relVelocity, mu: CelestialBody.moon.mu,
                                              maxRadius: CelestialBody.moon.soiRadius, count: 128)
            strip(pts.filter { simd_length($0) >= CelestialBody.moon.radius }, colour: 3, offset: moon.position)
        } else if let enc = f.cachedEncounter(b), enc.body == .moon {
            // the patch after the encounter, drawn around the Moon where it will be then (KSP-style)
            let mAt = MoonEphemeris.state(at: enc.time)
            let s = Kepler.propagate(b.comWorld, b.velocity, dt: enc.time - f.time, mu: CelestialBody.earth.mu)
            let pts = Kepler.trajectoryPoints(s.r - mAt.position, s.v - mAt.velocity, mu: CelestialBody.moon.mu,
                                              maxRadius: CelestialBody.moon.soiRadius, count: 96)
            strip(pts.filter { simd_length($0) >= CelestialBody.moon.radius }, colour: 3, offset: mAt.position)
        }
    }

    /// The trajectory line of a vehicle (ECI points): its Kepler orbit (unchanged for ordinary Earth orbits), an
    /// Earth trajectory that reaches the Moon's SOI cut at the encounter, an escape trajectory out to 1.5 million km;
    /// Moon-referenced vehicles are drawn by tsrOrbitExtras instead.
    func tsrVehiclePath(_ f: FlightSim, _ b: FlightBody) -> [DVec3] {
        if b.orbit.reference == .moon { return [] }
        let el = b.orbit.assigned ? b.orbit.elements : OrbitalElements.from(b.comWorld, b.velocity, body: CelestialBody.earth)
        if el.shape == .elliptic, let ra = el.apoapsisRadius, ra < SOI.moonCheckRadius {
            return OrbitFrames.orbitPoints(b.comWorld, b.velocity, count: 256)
        }
        var cut: Double = 1.5e9
        if b === tsrFocusBody(f), let enc = f.cachedEncounter(b), enc.body == .moon {
            let s = Kepler.propagate(b.comWorld, b.velocity, dt: enc.time - f.time, mu: CelestialBody.earth.mu)
            cut = simd_length(s.r)
        }
        return Kepler.trajectoryPoints(b.comWorld, b.velocity, mu: CelestialBody.earth.mu, maxRadius: cut, count: 256)
    }

    /// Orbit markers on the map (non-interactive): the Moon, the focused vehicle's Ap / Pe, the planned node.
    func tsrOrbitMarkers(_ f: FlightSim, cam: DVec3, view: float4x4) -> [TSRMarker] {
        guard f.tPlus != nil, camera.mapBlend > 0.3 else { return [] }
        var list: [TSRMarker] = []
        func add(_ id: String, _ label: String, _ detail: String, eci: DVec3, kind: String) {
            let w = tsrWorld(OrbitFrames.padPosition(eci, time: f.time))
            if tsrHiddenByEarth(w, cam: cam) { return }
            guard let p = tsrProject(w - cam, view: view) else { return }
            let mx: Double = (Double(p.x) * 2).rounded() / 2
            let my: Double = (Double(p.y) * 2).rounded() / 2
            list.append(TSRMarker(id: id, label: label, detail: detail, x: mx, y: my, focused: false, kind: kind))
        }
        let moon = MoonEphemeris.state(at: f.time)
        let b = tsrFocusBody(f)
        let dMoon: Double = simd_length(b.comWorld - moon.position) - CelestialBody.moon.radius
        add("moon", "MOON", String(format: "%.0f KM", dMoon / 1000), eci: moon.position, kind: "moon")
        guard !b.landed, b.orbit.assigned else { return list }
        let el = b.orbit.elements
        let ref = b.orbit.reference
        let mu: Double = ref.body.mu
        let origin: DVec3 = ref == .moon ? moon.position : .zero
        if let tA = el.timeToApoapsis, el.shape == .elliptic, let ap = el.apoapsisAltitude, el.eccentricity > 1e-3 {
            let s = Kepler.propagate(b.orbit.relPosition, b.orbit.relVelocity, dt: tA, mu: mu)
            add("ap", "AP", String(format: "%.0f KM", ap / 1000), eci: s.r + origin, kind: "ap")
        }
        if let tP = el.timeToPeriapsis, el.eccentricity > 1e-3 {
            let s = Kepler.propagate(b.orbit.relPosition, b.orbit.relVelocity, dt: tP, mu: mu)
            add("pe", "PE", String(format: "%.0f KM", el.periapsisAltitude / 1000), eci: s.r + origin, kind: "pe")
        }
        if let n = f.maneuver?.node, n.reference == ref {
            let s = Kepler.propagate(b.orbit.relPosition, b.orbit.relVelocity, dt: max(n.time - f.time, 0), mu: mu)
            add("node", "BURN", String(format: "%.0f M/S", n.deltaVMagnitude), eci: s.r + origin, kind: "node")
        }
        return list
    }

    /// Map pivot (world): the Earth's centre, or the Moon's while the focused vehicle is in the Moon's SOI.
    func tsrMapCentre(_ f: FlightSim) -> DVec3 {
        let b = tsrFocusBody(f)
        if b.orbit.reference == .moon {
            return tsrWorld(OrbitFrames.padPosition(MoonEphemeris.state(at: f.time).position, time: f.time))
        }
        return GameEngine.earthCentreWorld
    }

    /// Map zoom limit: the usual 20,000 km around the Earth, out to 2.5× the vehicle's distance on a lunar trip.
    func tsrMapMaxDistance(_ f: FlightSim, vehicle: DVec3) -> Double {
        let reach: Double = simd_length(vehicle - GameEngine.earthCentreWorld)
        return max(2.0e7, min(reach * 2.5, 1.5e9))
    }

    /// The eye → point segment enters the Earth first (marker behind the planet).
    func tsrHiddenByEarth(_ w: DVec3, cam: DVec3) -> Bool {
        let ec = GameEngine.earthCentreWorld
        let R: Double = OrbitFrames.earthRadius
        let d: DVec3 = w - cam
        let L: Double = simd_length(d)
        guard L > 1 else { return false }
        let dir: DVec3 = d / L
        let oc: DVec3 = cam - ec
        let bq: Double = simd_dot(oc, dir)
        let cq: Double = simd_dot(oc, oc) - R * R
        let disc: Double = bq * bq - cq
        guard disc > 0 else { return false }
        let t: Double = -bq - disc.squareRoot()
        return t > 0 && t < L - 50
    }
}
