// FlightSim+Dynamics.swift — rigid-body integration of one FlightBody per fixed step (gravity, engines, RCS, aero,
// ground / water contact with hydrodynamic added mass) and the aero model (axial drag with transonic rise, normal force
// at the CoP, damping). Entry heating per part: FlightSim+Heating.swift (updateThermal); water: FlightWater.swift.
// Depends on: FlightBody / FlightEngine / FlightThruster (FlightBody.swift), OrbitFrames + GuidanceTuning, Atmosphere, PlanetSurface.
// FlightSim flies every craft: the TSR preset and builder crafts (naming history: docs/ARCHITECTURE.md).
// Moved verbatim from FlightSim.swift (organize pass); no behaviour change. Foundation + simd only.

import Foundation
import simd

extension FlightSim {

    // MARK: dynamics

    func integrate(_ b: FlightBody, _ dt: Double) {
        b.updateMass()
        let m = b.mass, com = b.com, I = b.inertia
        let comW = b.comWorld
        let r = comW, rr = simd_length(r)
        b.altitude = rr - OrbitFrames.earthRadius
        if b.held {
            placeOnPad(b, time)
            b.altitude = simd_length(b.comWorld) - OrbitFrames.earthRadius
            _ = aero(b, comW: comW, com: com)
            updateThermal(b, dt)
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
        for (ei, e) in engines.enumerated() where b.contains(e.segment) {
            let s = e.sim
            if s.thrust <= 0 { continue }
            // a nozzle under water makes no thrust (FlightSim.updateEngineWater, FlightWater.submersion)
            let thrust: Double = s.thrust * (1 - engineWater[ei])
            let fb = e.segment.vecToBody(s.gimbal.exhaustAxis * (-thrust))
            let pb = e.segment.toBody(e.slot.pivot)
            fng += fb
            Tb += simd_cross(pb - com, fb)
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
        let (fa, ta) = aero(b, comW: comW, com: com)
        updateThermal(b, dt)
        fng += fa
        Tb += ta
        let wr = FlightWater.forces(b, layout: bodyLayout(b), time: time, waveTime: waveClock, padOrigin: waveOrigin)
        waterDamage(b)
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
        let wet = wr.addedMass.x > 0 || wr.addedMass.y > 0 || wr.addedMass.z > 0
        if wet {
            // hydrodynamic added mass (FlightWater): implicit, per body axis — the water set moving with the hull
            let fBody: DVec3 = simd_act(b.orientation.inverse, F)
            let mEff: DVec3 = DVec3(repeating: m) + wr.addedMass
            let dvBody: DVec3 = fBody / mEff * dt
            b.velocity += simd_act(b.orientation, dvBody)
        } else {
            b.velocity += F * (dt / m)
        }
        let comNew = comW + b.velocity * dt
        let Iw = I * b.omega
        let gyro = simd_cross(b.omega, Iw)
        if wet {
            let iEff: DVec3 = I + wr.addedInertia
            b.omega += (Tb - gyro) / iEff * dt
        } else {
            b.omega += (Tb - gyro) / I * dt
        }
        if b.landed {
            // tumbling debris guard: cap the spin relative to the Earth (explicit gyro term on slender bodies)
            let wE = simd_act(b.orientation.inverse, FlightGround.earthW)
            let wr = b.omega - wE, wl = simd_length(wr)
            if wl > FlightGround.maxSpin { b.omega = wE + wr * (FlightGround.maxSpin / wl) }
        }
        let wq = simd_quatd(ix: b.omega.x, iy: b.omega.y, iz: b.omega.z, r: 0)
        b.orientation = simd_normalize(b.orientation + (b.orientation * wq) * (0.5 * dt))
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

    private struct AeroConfig { var aref: Double; var cd: Double; var cna: Double; var cp: Double; var L: Double }

    private func aeroConfig(_ b: FlightBody) -> AeroConfig {
        let names = b.segments.map { $0.name }
        let L = b.length
        let fl = fairingPlusSpec.length
        let rr: Double = stackRadius
        if names.count <= 2, let n0 = names.first, n0.hasPrefix("fairing") {
            return AeroConfig(aref: fairingPlusSpec.radius * fl, cd: 1.3, cna: 0, cp: fl * 0.45, L: fl)
        }
        if names.first == "payload" {
            let pl: Double = max(payloadSpec.length, 0.05)
            let pa: Double = payloadSpec.radius < 0.05 ? pl * 0.04 : Double.pi * payloadSpec.radius * payloadSpec.radius
            return AeroConfig(aref: pa, cd: 1.0, cna: 0, cp: pl / 2, L: pl)
        }
        let fairingOn = fairing == "attached" || fairing == "opening"
        let aref = Double.pi * rr * rr
        if names.first == "booster" && names.contains("upper") {
            return AeroConfig(aref: aref, cd: fairingOn ? 0.30 : 0.80, cna: 2.6, cp: 0.62 * L, L: L)
        }
        if names.first == "booster" { return AeroConfig(aref: aref, cd: 1.00, cna: 2.2, cp: 0.50 * L, L: L) }
        return AeroConfig(aref: aref, cd: fairingOn ? 0.30 : 0.80, cna: 2.4, cp: 0.65 * L, L: L)
    }

    private func aero(_ b: FlightBody, comW: DVec3, com: DVec3) -> (DVec3, DVec3) {
        let atm = Atmosphere.sample(altitude: b.altitude)
        b.ambient = atm
        let rho = atm.density
        let vrel = b.velocity - simd_cross(DVec3(0, 0, OrbitFrames.earthRate), comW)
        let vb = simd_act(b.orientation.inverse, vrel)
        b.vRelBody = vb
        let speed = simd_length(vb)
        b.dynamicPressure = 0.5 * rho * speed * speed
        b.mach = atm.speedOfSound > 1 ? speed / atm.speedOfSound : 0
        b.alpha = speed > 1 ? acos(clampd(vb.y / speed, -1, 1)) : 0
        if rho <= 0 || speed < 1e-3 {
            b.aeroTorque = .zero
            return (.zero, .zero)
        }
        let cfg = aeroConfig(b)
        let mf = GuidanceTuning.machFactor(b.mach)
        let L = cfg.L
        if cfg.cna == 0 {
            let f = vb * (-0.5 * rho * speed * cfg.cd * cfg.aref)
            let damp: Double = 0.5 * rho * max(speed, 1) * 1.2 * L * L * L * L / 48 * 0.2
            let t = b.omega * (-damp)
            b.aeroTorque = t
            return (f, t)
        }
        let fax: Double = -0.5 * rho * abs(vb.y) * vb.y * cfg.cd * mf * cfg.aref
        let vn = DVec3(vb.x, 0, vb.z)
        let fn = vn * (-0.5 * rho * speed * cfg.cna * cfg.aref)
        let f = DVec3(0, fax, 0) + fn
        var t = simd_cross(DVec3(0, cfg.cp, 0) - com, fn)
        let damp: Double = 0.5 * rho * max(speed, 1) * 1.2 * 2 * stackRadius * L * L * L / 48
        t += DVec3(-damp * b.omega.x, -damp * 0.02 * b.omega.y, -damp * b.omega.z)
        b.aeroTorque = t
        return (f, t)
    }
}
