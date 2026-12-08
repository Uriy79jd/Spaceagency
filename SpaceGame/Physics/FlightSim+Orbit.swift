// FlightSim+Orbit.swift — orbital mechanics inside the flight sim: patched-conic gravity for the integrator, the
// per-step orbit update of every body (SOI reference with hysteresis, osculating elements, crude airless-surface
// contact), orbit telemetry for the HUD / map, the launch target (insertion Ap / Pe + inclination for PEG), the
// stage-agnostic burn vehicle, and on-rails time warp (Kepler propagation of every coasting body).
// Depends on: Physics/Orbit (CelestialBody, OrbitalElements, SOI, ManeuverPlanner), FlightGround (Earth-fixed carry).
// Foundation + simd only. Mirrored in tools/tsr_harness/tsr_model.py + orbit_model.py (gravity, SOI, elements).
//
// Hooks elsewhere (documented for merge, docs in work/round-physics-orbit-notes.md):
//   FlightSim+Dynamics.integrate: point-mass gravity line → gravityAcceleration(b, r) (patched conic + J2)
//   FlightSim.step: updateOrbits() after the integration loop; snapshot(): fillOrbit(&t, b)
//   FlightBody: `var orbit = OrbitTrack()`

import Foundation
import simd

extension FlightSim {

    // MARK: gravity + per-step update

    /// The Moon's ECI state at the current sim time (computed at most once per step).
    var moonNow: BodyState {
        if let c = moonCache, c.time == time { return c.state }
        let s = MoonEphemeris.state(at: time)
        moonCache = (time, s)
        return s
    }

    /// Gravitational acceleration (ECI) on body b at ECI position p: its reference body's (+ J2), patched conics.
    func gravityAcceleration(_ b: FlightBody, _ p: DVec3) -> DVec3 {
        let ref = b.orbit.reference
        return SOI.acceleration(p, reference: ref, moon: ref == .moon ? moonNow : nil, model: gravityModel)
    }

    /// Gravitational force (N, ECI) on body b of mass m at ECI position p. Earth-referenced above the surface it is
    /// the original point-mass expression r · (−μ m / r³) (bit-identical with J2 off) plus J2.
    func gravityForce(_ b: FlightBody, _ p: DVec3, mass m: Double) -> DVec3 {
        if b.orbit.reference == .earth {
            let rr = simd_length(p)
            if rr >= OrbitFrames.earthRadius {
                var F = p * (-OrbitFrames.mu * m / (rr * rr * rr))
                if gravityModel.j2 {
                    let e = CelestialBody.earth
                    F += GravityModel.j2Acceleration(p, mu: e.mu, j2: e.j2, re: e.j2Radius) * m
                }
                return F
            }
        }
        return gravityAcceleration(b, p) * m
    }

    /// After each integration step: SOI reference, elements and surface contact for every body.
    func updateOrbits() {
        for b in bodies { updateOrbit(b) }
    }

    func updateOrbit(_ b: FlightBody) {
        let p = b.comWorld
        let current: BodyID? = b.orbit.assigned ? b.orbit.reference : nil
        let ref = SOI.reference(for: p, current: current) { self.moonNow }
        if b.orbit.assigned && ref != b.orbit.reference {
            b.orbit.soiChanges += 1
            b.orbit.lastSOIChange = time
            let into = ref == .moon
            event("soi", b.name + (into ? " entered the Moon's sphere of influence" : " left the Moon's sphere of influence"))
            if let mx = maneuver, b === controlledBody, mx.node.reference != ref {
                maneuver = nil
                if phase == "nodeCoast" || phase == "nodeBurn" { finishManeuverPhase() }
                event("maneuver", "Sphere of influence changed: planned burn cancelled, plan again")
            }
        }
        b.orbit.reference = ref
        let first = !b.orbit.assigned
        b.orbit.assigned = true
        // asleep on the ground (carried with the Earth): nothing orbital changes, skip the elements
        if b.resting && !first { return }
        let moon: BodyState? = ref == .moon ? moonNow : nil
        var rel = SOI.relative(p, b.velocity, reference: ref, moon: moon)
        if ref == .moon, let m = moon { lunarContact(b, &rel, moon: m) }
        b.orbit.relPosition = rel.r
        b.orbit.relVelocity = rel.v
        b.orbit.elements = OrbitalElements.from(rel.r, rel.v, body: ref.body)
    }

    /// Airless-body contact (crude, until a lunar ground pass): a body that reaches the Moon's surface stops there,
    /// held on it and carried with the Moon. Keeps the sim finite (no tunnelling to the centre).
    private func lunarContact(_ b: FlightBody, _ rel: inout (r: DVec3, v: DVec3), moon m: BodyState) {
        let R: Double = CelestialBody.moon.radius
        let d: Double = simd_length(rel.r)
        guard d < R || b.orbit.surfaceContact, d > 1 else { return }
        if !b.orbit.surfaceContact {
            b.orbit.surfaceContact = true
            b.landed = true
            event("impact", b.name + String(format: " touched down on the Moon at %.1f m/s", simd_length(rel.v)))
        }
        let up: DVec3 = rel.r / d
        let lift: DVec3 = up * (R - d)
        b.position += lift
        b.velocity = m.velocity
        b.omega = .zero
        rel = (rel.r + lift, .zero)
    }

    // MARK: telemetry

    /// Orbit readouts of body b into a snapshot (reference body, elements, Moon-relative altitude, encounter,
    /// maneuver, stage Δv).
    func fillOrbit(_ t: inout FlightTelemetry, _ b: FlightBody) {
        var el = b.orbit.elements
        var ref = b.orbit.reference
        if !b.orbit.assigned {
            ref = .earth
            el = OrbitalElements.from(b.comWorld, b.velocity, body: CelestialBody.earth)
        }
        t.referenceBody = ref.body.name
        t.orbit = el
        if ref == .moon {
            t.altitude = el.altitude
            t.verticalSpeed = el.radialSpeed
        }
        let valid: Bool = el.shape != .none && !b.held
        t.apoapsis = valid ? el.apoapsisAltitude : nil
        t.periapsis = valid && el.shape != .radial ? el.periapsisAltitude : nil
        t.orbitAchieved = el.isClosedOrbit && el.periapsisAltitude > max(ref.body.atmosphereTop, 1_000)
        if b === controlledBody {
            t.encounter = cachedEncounter(b)
            t.maneuver = maneuver?.node
            t.maneuverArmed = maneuver?.armed ?? false
            if let mx = maneuver {
                let mu: Double = ref.body.mu
                t.maneuverRemaining = simd_length(mx.node.goal.velocityToGain(b.orbit.relPosition, b.orbit.relVelocity, mu: mu))
                if phase != "nodeBurn" { t.maneuverRemaining = mx.node.deltaVMagnitude }
            }
            t.stageDeltaV = burnVehicle(b).deltaVAvailable
        }
    }

    /// Next SOI change of the controlled vehicle, re-predicted at most every 2 s of sim time (and on any change of
    /// reference); costs a few hundred Kepler solves.
    func cachedEncounter(_ b: FlightBody) -> SOI.Encounter? {
        let key = ObjectIdentifier(b)
        if let c = encounterCache[key], time - c.time < 2, time >= c.time, c.reference == b.orbit.reference { return c.value }
        var enc: SOI.Encounter? = nil
        let el = b.orbit.elements
        if !b.landed && b.orbit.assigned && el.shape != .none && b.altitude > 100_000 {
            let horizon: Double = min(el.period ?? 20 * 86_400, 30 * 86_400)
            enc = SOI.nextEncounter(r: b.comWorld, v: b.velocity, time: time, reference: b.orbit.reference, horizon: horizon)
        }
        if encounterCache.count > 8 { encounterCache = [:] }          // bodies come and go (staging): keep it small
        encounterCache[key] = (time, b.orbit.reference, enc)
        return enc
    }

    // MARK: launch target (PEG insertion)

    /// Before launch: insertion orbit for the second-stage guidance. Periapsis altitude = the insertion altitude
    /// (PEG cuts off there with zero radial speed and the speed of the target ellipse), apoapsis ≥ periapsis.
    /// Inclination: the launch plane through the pad (clamped to ≥ the pad latitude; ascending-node launch). nil
    /// keeps the TSR default (due-east plane, 275 km circular).
    @discardableResult
    func setOrbitTarget(periapsisAlt: Double, apoapsisAlt: Double? = nil, inclinationDeg: Double? = nil) -> Bool {
        guard phase == "idle" else { return false }
        let R = OrbitFrames.earthRadius
        let pe: Double = max(periapsisAlt, GuidanceTuning.minTargetAlt)
        rT = R + pe
        rTNominal = rT
        if let ap = apoapsisAlt, ap > pe + 1 { rApoT = R + ap } else { rApoT = nil }
        if let inc = inclinationDeg {
            let lat: Double = OrbitFrames.padLatitude
            let i: Double = min(max(inc * Double.pi / 180, lat), Double.pi - lat)
            nHat = FlightSim.ascentPlane(inclination: i)
            incTarget = i
            pegYawMax = OrbitTuning.pegYawMaxTargeted
        } else {
            nHat = OrbitFrames.north0
            incTarget = nil
            pegYawMax = OrbitTuning.pegYawMax
        }
        return true
    }

    /// Booster ascent plane (normal) for an inclination target: inertial azimuth sin Az = cos i / cos φ
    /// (ascending-node launch), flown at the Earth-relative azimuth that turns into it once the pad's eastward
    /// speed is added at a MECO-like speed (OrbitTuning.azimuthReferenceSpeed).
    static func ascentPlane(inclination inc: Double) -> DVec3 {
        let lat = OrbitFrames.padLatitude
        let up = OrbitFrames.up0, east = OrbitFrames.east0, north = OrbitFrames.north0
        let sAz: Double = clampd(cos(inc) / cos(lat), -1, 1)
        let az: Double = asin(sAz)
        let vRef: Double = OrbitTuning.azimuthReferenceSpeed
        let vPad: Double = OrbitFrames.earthRate * OrbitFrames.earthRadius * cos(lat)
        let azRel: Double = atan2(vRef * sin(az) - vPad, vRef * cos(az))
        let d: DVec3 = north * cos(azRel) + east * sin(azRel)
        return simd_normalize(simd_cross(up, d))
    }

    /// Target plane at SES for an inclination target: the plane of that inclination through the stage's current
    /// position, heading nearest its current horizontal velocity (so PEG starts with no out-of-plane offset; the
    /// node falls where the launch time puts it).
    func targetPlane(inclination inc: Double, at b: FlightBody) -> DVec3 {
        let r: DVec3 = b.comWorld
        let up: DVec3 = simd_normalize(r)
        let vh: DVec3 = b.velocity - up * simd_dot(b.velocity, up)
        let d: DVec3 = ManeuverPlanner.horizontalDirection(at: r, inclination: inc, near: vh)
        return simd_normalize(simd_cross(up, d))
    }

    /// Insertion target speed for PEG: horizontal speed at rT on the target orbit (circular when no apoapsis
    /// target; identical expression to the original sqrt(μ / rT) in that case).
    var pegTargetVt: Double {
        guard let ra = rApoT else { return sqrt(OrbitFrames.mu / rT) }
        return sqrt(OrbitFrames.mu * (2 / rT - 2 / (rT + ra)))
    }

    /// Specific energy PEG / the circularization burn cut off at (−μ / 2rT circular, −μ / (rT + ra) elliptic).
    var pegTargetEnergy: Double {
        guard let ra = rApoT else { return -OrbitFrames.mu / (2 * rT) }
        return -OrbitFrames.mu / (rT + ra)
    }

    // MARK: burn vehicle (any craft, any stage)

    /// Engines that burn for body b: the upper stage's lead engine (its siblings follow it), else every enabled
    /// engine on the body (a single-stage craft or the stack before staging).
    func burnEngines(_ b: FlightBody) -> [FlightEngine] {
        if b.contains(segU) { return rvac.enabled ? [rvac] : engines.filter { $0.segment === segU && $0.enabled } }
        return engines.filter { b.contains($0.segment) && $0.enabled }
    }

    /// Full thrust, thrust-weighted vacuum exhaust velocity, mass and usable propellant of body b's engines.
    func burnVehicle(_ b: FlightBody) -> BurnVehicle {
        var f = 0.0, fv = 0.0
        var segs: [FlightSegment] = []
        for e in engines where b.contains(e.segment) && e.enabled {
            let t: Double = e.fullThrustEstimate
            f += t
            fv += t * e.vacuumExhaustVelocity
            if !segs.contains(where: { $0 === e.segment }) { segs.append(e.segment) }
        }
        var prop = 0.0
        for s in segs { prop += usable(s, reserve: 0) }
        let ve: Double = f > 0 ? fv / f : 0
        return BurnVehicle(thrust: f, exhaustVelocity: ve, mass: b.mass, propellant: prop)
    }

    // MARK: on-rails time warp

    /// On-rails warp is possible: in flight, nothing burning or starting, no fairing swinging, nothing in the air
    /// (every free body above the atmosphere; bodies on the ground / in the water are carried Earth-fixed), and the
    /// autopilot (if flying) coasting with no burn due within OrbitTuning.railsNodeMargin.
    var canWarpOnRails: Bool {
        guard tLiftoff != nil, fairing != "opening" else { return false }
        if manual == nil && !["done", "nodeCoast"].contains(phase) { return false }
        if let m = manual, m.throttle > 0.001 && controlledThrusting { return false }
        for e in engines where e.sim.phase.isRunning || e.sim.phase.isStarting || e.sim.thrust > 0 { return false }
        for b in bodies where !(b.landed || b.resting || b.held || b.orbit.surfaceContact) {
            if b.orbit.reference == .earth && b.altitude < CelestialBody.earth.atmosphereTop { return false }
        }
        if let mx = maneuver, phase == "nodeCoast", mx.node.startTime - time < nodeRailsMargin(mx) { return false }
        return true
    }

    /// Largest warp the planner allows now: on rails up to OrbitTuning.railsMaxWarp, never past the next burn's
    /// margin within one second of real time.
    var railsWarpLimit: Double {
        guard canWarpOnRails else { return 0 }
        var w = OrbitTuning.railsMaxWarp
        if let mx = maneuver, phase == "nodeCoast" {
            let left: Double = mx.node.startTime - nodeRailsMargin(mx) - time
            w = min(w, max(left, 1))
        }
        return w
    }

    /// Advance `dt` sim seconds on rails: every free body follows its patched-conic Kepler orbit exactly (SOI
    /// changes checked every sub-step and rebased), attitude frozen in inertial space, bodies on the ground carried
    /// with the Earth. Engines and RCS are idle. Falls back to normal stepping when rails are not possible.
    func advanceOnRails(_ dt: Double) {
        guard canWarpOnRails else { advance(dt); return }
        var left = min(dt, 86_400.0)
        while left > 1e-9 {
            var h: Double = min(left, OrbitTuning.railsStep)
            for b in bodies where !(b.landed || b.resting || b.held) && (b.orbit.reference == .moon || simd_length(b.comWorld) > SOI.moonCheckRadius * 0.8) {
                h = min(h, OrbitTuning.railsStepNearMoon)
            }
            if let mx = maneuver, phase == "nodeCoast" {
                let stop: Double = mx.node.startTime - nodeRailsMargin(mx) - time
                if stop <= 0 { return }
                h = min(h, stop)
            }
            railsStep(h)
            left -= h
        }
    }

    private func railsStep(_ h: Double) {
        let t0 = time
        let m0: BodyState? = bodies.contains { $0.orbit.reference == .moon } ? moonNow : nil
        var next: [(FlightBody, DVec3, DVec3)] = []
        for b in bodies {
            if b.held || b.resting || b.landed || b.orbit.surfaceContact { continue }
            let ref = b.orbit.reference
            let rel = SOI.relative(b.comWorld, b.velocity, reference: ref, moon: ref == .moon ? m0 : nil)
            let s = Kepler.propagate(rel.r, rel.v, dt: h, mu: ref.body.mu)
            next.append((b, s.r, s.v))
        }
        advanceClock(h)
        let m1: BodyState? = next.contains { $0.0.orbit.reference == .moon } ? moonNow : nil
        for (b, r, v) in next {
            let ref = b.orbit.reference
            var p: DVec3 = r, vel: DVec3 = v
            if ref == .moon, let m = m1 { p += m.position; vel += m.velocity }
            b.position = p - simd_act(b.orientation, b.com)
            b.velocity = vel
            b.omega = .zero
            b.altitude = simd_length(b.comWorld) - OrbitFrames.earthRadius
        }
        for b in bodies where b.resting { FlightGround.carry(b, time: time) }
        for b in bodies where (b.landed && !b.resting && !b.orbit.surfaceContact) { FlightGround.sleep(b, time: t0); FlightGround.carry(b, time: time) }
        for b in bodies where b.orbit.surfaceContact {
            let m = moonNow
            b.position = m.position + b.orbit.relPosition - simd_act(b.orientation, b.com)
            b.velocity = m.velocity
        }
        // the vehicle waiting for a burn is held on its burn attitude while on rails (no gas spent, no slew left)
        if let mx = maneuver, phase == "nodeCoast" {
            let b = controlledBody
            let nose: DVec3 = simd_act(b.orientation, DVec3(0, 1, 0))
            let ax: DVec3 = simd_cross(nose, mx.direction)
            let s: Double = simd_length(ax)
            let ang: Double = atan2(s, simd_dot(nose, mx.direction))
            if s > 1e-12 {
                let com = b.comWorld
                b.orientation = simd_normalize(simd_quatd(angle: ang, axis: ax / s) * b.orientation)
                b.position = com - simd_act(b.orientation, b.com)
            }
            cmdDir = mx.direction
        }
        // manual flight: the target is held in the local horizon frame (FlightSim+Manual), which turns with the orbit
        // (360° per revolution). Off rails the controller tracks it at the orbital rate; on rails nothing turns the
        // vehicle, so without this the hold would face a turn of up to 180° on the first physics step (the
        // post-warp tumble). The held attitude follows the target through the skip, as if the hold had tracked it.
        if let m = manual, phase == "manual", m.lock == .none || prograde != nil {
            let b = controlledBody
            var tgt = AttitudeAngles(pitchDeg: m.targetPitchDeg, headingDeg: m.targetHeadingDeg)
            if m.lock != .none, let pg = prograde { tgt = m.lock == .prograde ? pg.angles : FlightSim.retrograde(pg.angles) }
            let d: DVec3 = FlightSim.direction(tgt, at: b.comWorld)
            let nose: DVec3 = simd_act(b.orientation, DVec3(0, 1, 0))
            let ax: DVec3 = simd_cross(nose, d)
            let s: Double = simd_length(ax)
            let ang: Double = atan2(s, simd_dot(nose, d))
            let com = b.comWorld
            if s > 1e-12 { b.orientation = simd_normalize(simd_quatd(angle: ang, axis: ax / s) * b.orientation) }
            // …and the roll about the nose (its reference turns with the nose too)
            var dr: Double = (m.targetRollDeg - rollDeg(b)) * Double.pi / 180
            if dr > Double.pi { dr -= 2 * Double.pi }
            if dr < -Double.pi { dr += 2 * Double.pi }
            b.orientation = simd_normalize(simd_quatd(angle: dr, axis: d) * b.orientation)
            b.position = com - simd_act(b.orientation, b.com)
        }
        for t in thrusters { t.duty = 0 }
        settleLiquidAfterSkip()                         // FlightSim+Propulsion: no slosh kick on the way off rails
        updateOrbits()
    }
}

/// Orbit / maneuver tuning (mirrored in tsr_model.py where the autopilot uses it).
enum OrbitTuning {
    /// PEG out-of-plane steering limit (fraction of thrust): default (due-east launch) and with an inclination target.
    static let pegYawMax = 0.05
    static let pegYawMaxTargeted = 0.25
    /// Speed (m/s) at which the booster's Earth-relative launch azimuth is matched to the inertial one (≈ MECO).
    static let azimuthReferenceSpeed = 4_000.0
    /// On-rails warp: sub-step (s), sub-step within reach of the Moon's SOI, top warp, margin before a burn (s).
    static let railsStep = 600.0
    /// Δv (m/s) below which a node counts as met: no ignition, and a running burn is complete.
    static let negligibleDeltaV = 0.5
    static let railsStepNearMoon = 60.0
    static let railsMaxWarp = 100_000.0
    static let railsNodeMargin = 45.0
    /// Maneuver execution: ignition lead (start transient), ullage window before it, final fine-throttle window.
    static let ignitionLead = 1.5
    static let ullageWindow = 3.0
    static let fineWindow = 2.0
    /// Seconds before ignition the burn attitude is refreshed from the propagated node state.
    static let nodeRefresh = 1.0
    /// Node coast: above this rate (rad/s) the autopilot only damps the rates; ignition needs the nose within
    /// ignitionAlign (rad) of the burn direction and the rate under ignitionRate, else waits up to ignitionSlip (s)
    /// past the ignition time and then re-plans the node.
    static let detumbleRate = 0.05
    static let ignitionAlign = 0.087
    static let ignitionRate = 0.02
    static let ignitionSlip = 20.0
    /// Nose further than this (rad) off the burn direction while burning: minimum throttle (degraded-pointing start).
    static let degradedAlign = 10.0 * Double.pi / 180
    /// Longest a node burn waits for a held start (propellant settle by RCS ullage or by the ullage-gas vent), s.
    static let settleWaitMax = 120.0
    /// Equivalent full-impulse time (s at minimum throttle) of one engine start + shutdown: the minimum impulse bit
    /// (measured on the RVac stage: ≈ 1.7 m/s on 92 t; this gives ≈ 2 m/s).
    static let impulseBitTime = 0.15
    /// Slew lead (rad) for the coast to the burn attitude (FlightSim.slewTarget): ≈ 0.5°/s turns.
    static let slewLead = 1.0 * Double.pi / 180
}
