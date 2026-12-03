// FlightSim+Dynamics.swift — rigid-body integration of one FlightBody per fixed step (gravity, engines, RCS, aero,
// ground / water contact; translation semi-implicit Euler, rotation Euler's equations with the full inertia tensor
// via RigidBody), the per-step aero call (component buildup in Aero.swift, shape in FlightSim+Aero.swift), the
// structural-load hook (FlightSim+Structure.swift) and reentry heating (Sutton–Graves flux, leading-edge
// temperature, plasma glow).
// Depends on: FlightBody / FlightEngine / FlightThruster (FlightBody.swift), MassProperties, RigidBody, Aero,
// Structure, OrbitFrames + GuidanceTuning, Atmosphere, PlanetSurface.
// FlightSim flies every craft: the TSR preset and builder crafts (naming history: docs/ARCHITECTURE.md). Foundation + simd only.

import Foundation
import simd

extension FlightSim {

    // MARK: dynamics

    func integrate(_ b: FlightBody, _ dt: Double) {
        b.updateMass()
        let m = b.mass, com = b.com
        let comW = b.comWorld
        let r = comW, rr = simd_length(r)
        b.altitude = rr - OrbitFrames.earthRadius
        if b.held {
            placeOnPad(b, time)
            b.altitude = simd_length(b.comWorld) - OrbitFrames.earthRadius
            _ = aero(b, comW: comW, com: com, dt: dt)
            updateHeating(b, dt)
            b.maxUtilisation = 0
            return
        }
        let thrusting = engines.contains { b.contains($0.segment) && $0.sim.thrust > 0 }
        if b.resting {
            if !thrusting { FlightGround.carry(b, time: time); return }
            b.resting = false; b.stillTime = 0
        }
        var F = r * (-OrbitFrames.mu * m / (rr * rr * rr))
        var Tb = DVec3.zero
        var fng = DVec3.zero
        var thrustLoads: [(DVec3, DVec3, Int)] = []
        for e in engines where b.contains(e.segment) {
            let s = e.sim
            if s.thrust <= 0 { continue }
            let fb = e.segment.vecToBody(s.gimbal.exhaustAxis * (-s.thrust))
            let pb = e.segment.toBody(e.slot.pivot)
            fng += fb
            Tb += simd_cross(pb - com, fb)
            thrustLoads.append((pb, fb, b.segments.firstIndex { $0 === e.segment } ?? 0))
        }
        for t in thrusters where t.duty > 0 && b.contains(t.segment) {
            let fb = t.segment.vecToBody(t.spec.exhaust * (-t.spec.force * t.duty))
            let pb = t.segment.toBody(t.spec.position)
            fng += fb
            Tb += simd_cross(pb - com, fb)
            let used = t.spec.force * t.duty / (StackAssembly.rcsIsp * Atmosphere.g0) * dt
            t.segment.n2 = max(0, t.segment.n2 - used)
            n2Used += used
        }
        if b.wheelActive { Tb += b.wheelTorque }
        let (fa, ta) = aero(b, comW: comW, com: com, dt: dt)
        updateHeating(b, dt)
        fng += fa
        Tb += ta
        let wr = FlightWater.forces(b, time: time, waveTime: waveClock, padOrigin: waveOrigin)
        // everything but the contact, as an ECI acceleration: friction / rolling resistance hold against it
        let extAccel = (F + simd_act(b.orientation, fng) + wr.force) / m
        let gc = FlightGround.contact(b, time: time, extAccel: extAccel)
        if gc.touching {
            if !b.landed { event("impact", b.name + String(format: " touched down at %.1f m/s", gc.impactSpeed)) }
            b.landed = true
            Tb += gc.torque
            fng += simd_act(b.orientation.inverse, gc.force)
        }
        b.touching = gc.touching
        if wr.wetFraction > 0 {
            if b.wetFraction == 0 && b.dryTime > 0.5, let pe = wr.entryPoint {
                let vRel = b.velocity - simd_cross(FlightGround.earthW, comW)
                let energy = 0.5 * m * simd_length_squared(vRel)
                if simd_length(vRel) > 1 {
                    splashes.append(FlightSplash(position: OrbitFrames.padPosition(pe, time: time), energy: energy, time: time))
                }
                if !b.landed { event("splashdown", b.name + String(format: " hit the water at %.1f m/s", simd_length(vRel))) }
            }
            b.landed = true
            b.dryTime = 0
            Tb += wr.torque
            fng += simd_act(b.orientation.inverse, wr.force)
            if wr.wetFraction > 0.999 && wr.buoyancy < m * OrbitFrames.mu / (rr * rr) && !b.sinkReported {
                b.sinkReported = true
                event("sinking", b.name + " is sinking to the seafloor")
            }
        } else {
            b.dryTime += dt
        }
        b.wetFraction = wr.wetFraction
        b.nonGravAccelBody = fng / m
        F += simd_act(b.orientation, fng)
        b.velocity += F * (dt / m)
        let comNew = comW + b.velocity * dt
        // rotation: Euler's equations with the full inertia tensor (gyroscopic coupling), RK4 (RigidBody.swift)
        let w0 = b.omega
        Tb = sloshAdjustedTorque(b, Tb, inertia: b.inertia, com: com)   // PROPULSION HOOK: slosh masses ride on springs
        let (qNew, wNew) = RigidBody.step(b.orientation, w0, torque: Tb, inertia: b.inertiaTensor, inverse: b.inertiaInverse, dt: dt)
        b.omega = wNew
        b.angularAccel = (b.omega - w0) / dt
        updateStructure(b, thrust: thrustLoads, dt: dt)
        if b.landed {
            // tumbling debris guard: cap the spin relative to the Earth (explicit gyro term on slender bodies)
            let wE = simd_act(b.orientation.inverse, FlightGround.earthW)
            let wr = b.omega - wE, wl = simd_length(wr)
            if wl > FlightGround.maxSpin { b.omega = wE + wr * (FlightGround.maxSpin / wl) }
        }
        b.orientation = qNew
        b.position = comNew - simd_act(b.orientation, com)
        // sleep once still on the ground (relative to the rotating Earth): then carried round on an Earth-fixed pose
        let (vRel, wRel) = FlightGround.relativeMotion(b)
        let afloat = b.wetFraction > 0 && b.wetFraction < 0.999          // bobbing on the swell: never sleeps
        if b.touching && !thrusting && !afloat && vRel < FlightGround.sleepSpeed && wRel < FlightGround.sleepRate {
            b.stillTime += dt
            if b.stillTime >= FlightGround.sleepTime { FlightGround.sleep(b, time: time) }
        } else {
            b.stillTime = 0
        }
    }

    /// Aero forces / moments on a body this step (Aero.swift; shape + surfaces from FlightSim+Aero.swift). Sets the
    /// body's q, Mach, angle of attack, CoP / static margin and point loads (structural model).
    func aero(_ b: FlightBody, comW: DVec3, com: DVec3, dt: Double) -> (DVec3, DVec3) {
        let atm = Atmosphere.sample(altitude: b.altitude)
        b.ambient = atm
        let vrel: DVec3 = airVelocity(b)
        let vb: DVec3 = simd_act(b.orientation.inverse, vrel)
        b.vRelBody = vb
        let shape: AeroShape = aeroShape(b)
        b.surfaces.step(dt, shape: shape)
        let earthBody: DVec3 = simd_act(b.orientation.inverse, DVec3(0, 0, OrbitFrames.earthRate))
        let wAir: DVec3 = b.omega - earthBody
        let plume: Bool = engines.contains { $0.sim.thrust > 0 && b.contains($0.segment) }
        let r: AeroResult = Aero.evaluate(shape, vAir: vb, omega: wAir, com: com, atm: atm, plume: plume, surf: b.surfaces,
                                          loads: &b.aeroLoads)
        b.aero = r
        b.dynamicPressure = r.q
        b.mach = r.mach
        b.alpha = r.alpha
        b.aeroTorque = r.torque
        return (r.force, r.torque)
    }

    /// Reentry heating of a body from the atmosphere model (Foundation + simd only): stagnation heat flux
    /// q = 1.7415e-4 · √(ρ / Rn) · v³ (Sutton–Graves, Rn = 1 m) with the air-relative speed, the shock-layer
    /// glow it drives (b.plasma: needs v ≳ 1.5–2.5 km/s and q ≳ 20–300 kW/m², strongest ~40–70 km, weaker in the
    /// dense low air where the booster has slowed; smoothed τ 0.6 s) and the lumped temperature of the leading
    /// end (4 mm steel / bell wall: absorbs q, radiates ε 0.85). Visual + telemetry only (no force).
    private func updateHeating(_ b: FlightBody, _ dt: Double) {
        let rho = b.ambient.density
        let v: Double = simd_length(b.vRelBody)
        let v3: Double = v * v * v
        let flux: Double = rho > 0 ? 1.7415e-4 * rho.squareRoot() * v3 : 0
        b.heatFlux = flux
        let lf: Double = log10(max(flux, 1))
        let vGate: Double = smoothstepd(1500, 2500, v)
        let fGate: Double = smoothstepd(4.3, 5.5, lf)                       // 20 kW/m² → 300 kW/m²
        let altShape: Double = 0.35 + 0.65 * smoothstepd(15_000, 35_000, b.altitude)
        let target: Double = vGate * fGate * altShape
        let k: Double = 1 - exp(-dt / 0.6)
        b.plasma += (target - b.plasma) * k
        let sigma = 5.670374e-8
        let t2: Double = b.leadingTemp * b.leadingTemp
        let t4: Double = t2 * t2
        let rad: Double = 0.85 * sigma * (t4 - 250.0 * 250.0 * 250.0 * 250.0)
        // once slow (subsonic-ish, no more stagnation heating), the dense air cools it by convection
        let hConv: Double = 12 * pow(max(rho * v, 0), 0.8) * (1 - vGate)
        let conv: Double = hConv * (b.leadingTemp - b.ambient.temperature)
        let dT: Double = (flux - rad - conv) / 15_800 * dt                   // 7900 kg/m³ · 500 J/kg/K · 4 mm
        b.leadingTemp = min(1900, max(250, b.leadingTemp + dT))
    }
}
