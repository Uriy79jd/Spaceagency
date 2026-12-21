// GameEngine+Particles.swift — particle emission for every mode: stand engine exhaust (EngineGeometry,
// emitParticles), TSR RCS puffs + jets, tank vents, water splash, TV-1 exhaust, and the GPU particle-sim uniforms.
// Depends on: Particles.swift (CPU spawn buffer), RaptorSim, FlightSim thrusters, TV1Flight.
// Moved verbatim from GameEngine.swift (organize pass); no behaviour change.

import Foundation
import simd
import CoreGraphics
import QuartzCore

extension GameEngine {

    struct EngineGeometry {
        var exit: DVec3
        var axis: DVec3
        var impingement: DVec3
        var rotation: simd_quatd
        var hit: ImpingementHit
    }

    func engineGeometry(_ e: Entity, _ s: RaptorSim) -> EngineGeometry {
        if tv1Mode, let f = flight {
            let hit = s.impingement
            let axis = f.exhaustAxisWorld
            let exit = f.exitWorld
            return EngineGeometry(exit: exit, axis: axis, impingement: hit.hit ? hit.point : exit + axis * 200,
                                  rotation: f.vehicle.orientation * s.gimbal.rotation, hit: hit)
        }
        let q = s.gimbal.rotation
        let pivot = DVec3(0, Double(RaptorMesh.pivotY), 0)
        // every stand engine hangs from its mount face with the nozzle exit at −height (CraftMesh.engine convention)
        let exitLocal = DVec3(0, -e.def.heightM, 0)
        let exit = e.position + pivot + simd_act(q, exitLocal - pivot)
        let axis = s.gimbal.exhaustAxis
        let hit = impingement.cast(origin: exit, direction: axis)
        let imp: DVec3 = hit.hit ? hit.point : exit + axis * 200
        return EngineGeometry(exit: exit, axis: axis, impingement: imp, rotation: q, hit: hit)
    }

    func emitParticles(dt: Double, sim s: RaptorSim, geo: EngineGeometry) {
        let fdt = Float(dt)
        let p = s.plume
        let exit = geo.exit.float
        let imp = geo.impingement.float
        let axis = geo.axis.float
        let thr = Float(s.thrust / s.def.thrustSeaLevelN)
        let gf = Float(p.groundFactor)
        let re = Float(s.exitRadiusPhysical)
        let rj = Float(max(p.jetRadius, s.exitRadiusPhysical)) * 1.15
        let rw = Float(max(p.wallJetRadius, 1))
        let air = Float(clampd(s.ambient.pressure / Atmosphere.p0, 0, 1))
        let uVis = Float(p.wallJetSpeed) * 0.16
        let horiz = SIMD2<Float>(axis.x, axis.z)
        let tiltS = simd_length(horiz)
        let phiAxis = atan2f(axis.z, axis.x)

        // Cryogenic venting: cold vapour pours from the head bleed points and the nozzle.
        if s.vent > 0.01 && air > 0.02 {
            let head = (engineEntity?.position ?? .zero).float + Vec3(0, -0.9, 0)
            particles.emit(.vapor, rate: Float(s.vent) * 90 * air, dt: fdt) { r in
                let a = r.unit() * 2 * .pi
                let fromNozzle = r.unit() < 0.45
                let rad: Float = fromNozzle ? re * (0.6 + 0.4 * r.unit()) : 0.35 + 0.2 * r.unit()
                let base = fromNozzle ? exit + Vec3(0, 0.2 + r.unit() * 0.8, 0) : head + Vec3(0, r.signed() * 0.25, 0)
                let pos = base + Vec3(cosf(a) * rad, 0, sinf(a) * rad)
                let vel = Vec3(cosf(a) * (0.3 + r.unit() * 0.5), -0.2 - r.unit() * 0.6, sinf(a) * (0.3 + r.unit() * 0.5))
                return Particle(pos: pos, vel: vel, age: 0, life: 2.5 + r.unit() * 2.5, size0: 0.12, size1: 1.0 + r.unit() * 1.2,
                                kind: .vapor, rot: r.unit() * 6.28, seed: r.unit())
            }
        }

        guard p.active > 0.05 else { return }

        // copper erosion (engine-rich): green sparks / molten copper bits blown out of the nozzle
        if s.engineRich > 0.15 && s.combustion > 0.3 {
            particles.emit(.greenSpark, rate: 110 * Float(s.engineRich), dt: fdt) { r in
                let side = Vec3(r.signed(), r.signed() * 0.3, r.signed()) * 0.4
                let vel = (axis + side * 0.3) * (60 + r.unit() * 120)
                return Particle(pos: exit + side, vel: vel, age: 0, life: 0.6 + r.unit() * 0.8, size0: 0.06, size1: 0.03,
                                kind: .greenSpark, rot: 0, seed: r.unit())
            }
        }

        func radialDir(_ r: inout XorShift) -> (Float, SIMD2<Float>, Float) {
            // oblique impingement throws more flow downstream of the tilt
            var a = r.unit() * 2 * .pi
            if tiltS > 0.02, r.unit() < tiltS * 2.5 { a = phiAxis + r.signed() * 1.2 }
            let d = SIMD2<Float>(cosf(a), sinf(a))
            let asym = 1 + 2.5 * tiltS * cosf(a - phiAxis)
            return (a, d, max(asym, 0.25))
        }

        let onWater = tv1Mode && geo.hit.hit && TV1Site.isWater(geo.hit.point)
        if gf > 0.02 && !onWater {
            // dust / grit stripped off the pad by the stagnation flow
            particles.emit(.dust, rate: 170 * gf * min(thr, 1.2), dt: fdt) { r in
                let (_, d, asym) = radialDir(&r)
                let rr = rj * (0.7 + r.unit() * 1.0)
                let pos = imp + Vec3(d.x * rr, 0.05 + r.unit() * 0.25, d.y * rr)
                let sp = uVis * asym * (0.5 + r.unit() * 0.6)
                return Particle(pos: pos, vel: Vec3(d.x * sp, 0.5 + r.unit() * 2.0, d.y * sp), age: 0, life: 1.0 + r.unit() * 1.4,
                                size0: 0.2, size1: 0.9 + r.unit() * 1.3, kind: .dust, rot: r.unit() * 6.28, seed: r.unit())
            }
            // steam / smoke billows rolling out with the wall jet, deflected upward at the edges
            particles.emit(.cloud, rate: 20 * gf * min(thr, 1.2), dt: fdt) { r in
                let (_, d, asym) = radialDir(&r)
                let rr = rj * 1.2 + r.unit() * rw * 0.35
                let pos = imp + Vec3(d.x * rr, 0.4 + r.unit() * 1.2, d.y * rr)
                let sp = uVis * 0.55 * asym * (0.6 + r.unit() * 0.5)
                return Particle(pos: pos, vel: Vec3(d.x * sp, 1.0 + r.unit() * 3.0, d.y * sp), age: 0, life: 4.5 + r.unit() * 4.0,
                                size0: 1.6, size1: 6.0 + r.unit() * 6.0, kind: .cloud, rot: r.unit() * 6.28, seed: r.unit())
            }
            // sparks: hot grit / concrete spall from the stagnation zone
            particles.emit(.spark, rate: 110 * gf * min(thr, 1.2), dt: fdt) { r in
                let (_, d, asym) = radialDir(&r)
                let rr = rj * r.unit() * 0.9
                let pos = imp + Vec3(d.x * rr, 0.05, d.y * rr)
                let sp = (14 + r.unit() * 30) * asym
                return Particle(pos: pos, vel: Vec3(d.x * sp, 3 + r.unit() * 12, d.y * sp), age: 0, life: 0.5 + r.unit() * 1.0,
                                size0: 0.05, size1: 0.025, kind: .spark, rot: 0, seed: r.unit())
            }
            particles.emit(.debris, rate: 10 * gf * min(thr, 1.2), dt: fdt) { r in
                let (_, d, asym) = radialDir(&r)
                let rr = rj * (0.8 + r.unit())
                let pos = imp + Vec3(d.x * rr, 0.1, d.y * rr)
                let sp = (8 + r.unit() * 18) * asym
                return Particle(pos: pos, vel: Vec3(d.x * sp, 2 + r.unit() * 9, d.y * sp), age: 0, life: 1.5 + r.unit() * 1.5,
                                size0: 0.06 + r.unit() * 0.08, size1: 0.06, kind: .debris, rot: r.unit() * 6.28, seed: r.unit())
            }
            // ignition overpressure: dust ring kicked out across the pad
            if s.shockRingAge < dt * 1.5 {
                particles.burst(count: 150) { r in
                    let a = r.unit() * 2 * .pi
                    let rr = rj * (1 + r.unit())
                    let pos = imp + Vec3(cosf(a) * rr, 0.1 + r.unit() * 0.3, sinf(a) * rr)
                    let sp = 28 + r.unit() * 16
                    return Particle(pos: pos, vel: Vec3(cosf(a) * sp, 0.5 + r.unit() * 2.5, sinf(a) * sp), age: 0, life: 1.6 + r.unit() * 1.2,
                                    size0: 0.4, size1: 3.0 + r.unit() * 2, kind: .dust, rot: r.unit() * 6.28, seed: r.unit())
                }
            }
        }

    }

    /// Flush port of an RCS thruster (segment frame). The sim's thrust point IS the drawn port for the TSR preset
    /// (StackAssembly.addRCS) and for crafts (CraftFlightPlan), so puffs, picking and thrust share one source.
    func tsrRCSPort(_ t: FlightThruster, _ f: FlightSim) -> (position: DVec3, exhaust: DVec3)? {
        (t.spec.position, t.spec.exhaust)
    }

    /// Engine model of a sim definition (stand, TV-1, TSR, crafts all fly EngineModel defs).
    static func engineModel(of def: PartDefinition, rvac: Bool = false) -> EngineModel {
        EngineModel.from(def: def) ?? (rvac ? .raptor3Vac : .raptor3)
    }

    /// TSR cold-gas RCS: white N₂ puffs from each firing flush port (StackAssembly.rcsPort, the same points the sim
    /// pushes at), leaving along the port's canted exhaust direction. Particle kind .coldGas (Particles.metal): in
    /// air the gas is braked by the air (drag ∝ √ρ, encoded in the kind's fraction) and dissipates as a small white
    /// puff left behind; in vacuum it keeps the vehicle's velocity and flashes out as a faint, wide, quick cone.
    /// The sim's continuous duty is shown as pulse-width modulation (0.25 s period, per-port phase) so small
    /// corrections read as distinct puffs.
    /// Camren 2026-12-11 ("like Starship: fine particles pushed away into space"): sharper pulses (20 ms on, 35 ms
    /// off, at least a 40 ms pop each), a burst at every pulse start, and frozen-N₂ ice crystals (.iceCrystal) from
    /// the ports of the vehicle you fly: tiny sunlit glints that spray out in a cone and keep drifting away in
    /// vacuum (they live in the craft's free-falling frame, ParticleSimUniforms.craft), sublimating in a blink in air.
    func emitTSRRCS(dt: Double, _ f: FlightSim) {
        let fdt = Float(dt)
        let poses = f.segmentPoses()
        let ctrl = f.controlledBody
        let ctrlPad: DVec3 = OrbitFrames.padPosition(ctrl.comWorld, time: f.time)
        for (idx, t) in f.thrusters.enumerated() {
            let phase: Double = (f.time / 0.25 + Double(idx) * 0.618).truncatingRemainder(dividingBy: 1)
            let onShare: Double = max(t.duty, 0.16)                      // shortest visible pulse ≈ 40 ms
            let firing = t.enabled && t.duty > 0.02 && (t.duty >= 0.9 || phase < onShare)
            let old: Double = rcsJetLevel[t.id] ?? 0
            let lvl: Double = firing ? min(old + dt / 0.02, 1) : max(old - dt / 0.035, 0)
            if lvl > 0 { rcsJetLevel[t.id] = lvl } else { rcsJetLevel[t.id] = nil }
            let onset: Bool = firing && old <= 0.001
            if firing { rcsPulseAge[t.id] = onset ? 0 : (rcsPulseAge[t.id] ?? 0) + dt } else { rcsPulseAge[t.id] = nil }
            if !firing { continue }
            guard let pose = poses[t.segment.name], let b = f.body(of: t.segment), let port = tsrRCSPort(t, f) else { continue }
            let rho: Double = Atmosphere.sample(altitude: b.altitude).density
            let air = Float(clampd((rho / 1.225).squareRoot(), 0, 1))
            let local: DVec3 = t.segment.toBody(port.position) - t.segment.offset
            let portPad: DVec3 = pose.position + simd_act(pose.orientation, local)
            let dw: Vec3 = simd_normalize(simd_act(pose.orientation, t.segment.vecToBody(port.exhaust))).float
            // ice crystals (the vehicle you fly only: they ride its frame), fewer in thick air where they sublimate
            if b === ctrl && air < 0.6 {
                let start: Vec3 = (portPad - ctrlPad).float + dw * 0.15
                let vac: Float = 1 - min(air * 8, 1)
                let make: (inout XorShift) -> Particle? = { r in
                    let spread: Float = 0.25 + 0.3 * vac                   // cone half-width (tan), wider in vacuum
                    let jitter: Vec3 = Vec3(r.signed(), r.signed(), r.signed()) * spread
                    let dir: Vec3 = simd_normalize(dw + jitter)
                    let speed: Float = (12 + 48 * r.unit() * r.unit()) * (0.6 + 0.4 * vac)
                    let life: Float = vac > 0.5 ? 2.5 + 3.5 * r.unit() : 0.25 + 0.35 * r.unit()
                    let sz: Float = 0.025 + 0.045 * r.unit()
                    var p = Particle(pos: start + dir * (0.2 * r.unit()), vel: dir * speed, age: 0, life: life,
                                     size0: sz, size1: sz * 0.7, kind: .iceCrystal, rot: r.unit() * 6.28, seed: r.unit())
                    p.kindCode = 9
                    return p
                }
                if onset { particles.burst(count: Int(28 * (0.4 + 0.6 * vac)), make) }
                particles.emit(.iceCrystal, rate: 150 * (0.3 + 0.7 * vac), dt: fdt, make)
            }
            // the jet itself is drawn by the shared plume path (tsrRCSJets); in air a little vapour lingers
            if air < 0.05 { continue }
            let pw: Vec3 = tsrWorld(portPad).float
            let vAir: DVec3 = b.velocity - simd_cross(DVec3(0, 0, OrbitFrames.earthRate), b.comWorld)
            let vw: Vec3 = OrbitFrames.padVector(vAir, time: f.time).float
            let start: Vec3 = pw + dw * 0.9
            let kindCode: Float = 7 + 0.45 * air                        // Particles.metal reads the air fraction back
            let puff: (inout XorShift) -> Particle? = { r in
                let jitter: Vec3 = Vec3(r.signed(), r.signed(), r.signed()) * 0.15
                let speed: Float = 12 * (0.7 + 0.6 * r.unit())
                let dir: Vec3 = simd_normalize(dw + jitter)
                let vel: Vec3 = dir * speed + vw
                let life: Float = 0.5 + r.unit() * 0.5
                let size1: Float = 1.6 * (0.7 + 0.6 * r.unit())
                var p = Particle(pos: start, vel: vel, age: 0, life: life, size0: 0.3, size1: size1,
                                 kind: .coldGas, rot: r.unit() * 6.28, seed: r.unit())
                p.kindCode = kindCode
                return p
            }
            if onset { particles.burst(count: Int(6 * air + 1), puff) }   // the pop of each pulse
            particles.emit(.coldGas, rate: 60 * air, dt: fdt, puff)
        }
    }

    /// Craft-frame inputs for the RCS ice crystals (ParticleSimUniforms.craft…): the controlled vehicle's centre of
    /// mass (camera-relative), its non-gravitational acceleration and the air's velocity relative to it.
    func tsrCrystalFrame(_ fl: FlightSim, cam: DVec3, into u: inout ParticleSimUniforms) {
        let b = fl.controlledBody
        let com: DVec3 = tsrWorld(OrbitFrames.padPosition(b.comWorld, time: fl.time))
        let acc: DVec3 = OrbitFrames.padVector(simd_act(b.orientation, b.nonGravAccelBody), time: fl.time)
        let vAir: DVec3 = b.velocity - simd_cross(DVec3(0, 0, OrbitFrames.earthRate), b.comWorld)
        let airRel: DVec3 = -OrbitFrames.padVector(vAir, time: fl.time)
        let rho: Double = Atmosphere.sample(altitude: b.altitude).density
        u.craft = Vec4((com - cam).float, 1)
        u.craftAccel = Vec4(acc.float, 0)
        u.craftAir = Vec4(airRel.float, Float(clampd((rho / 1.225).squareRoot(), 0, 1)))
    }

    /// RCS jets (Ren 02:45): every firing cold-gas nozzle is a tiny engine in the SAME plume path as the engines
    /// (PlumeInstance → Renderer.plumeUniforms → Plume.metal), cold-gas look via prop.w = −level: a short jet from the
    /// port along its thrust axis, a cone that widens fast, white near the exit fading to clear (condensation in air),
    /// a wide faint fan in vacuum. Length follows the duty, level the ~50 ms ramps. Capped so the instanced setBytes
    /// stays ≤ 4 KB (18 jets incl. engines, 224 B each).
    func tsrRCSJets(_ fl: FlightSim, cam: DVec3, into f: inout FrameState) {
        let room: Int = max(18 - f.plumes.count, 0)
        if room == 0 || rcsJetLevel.isEmpty { return }
        let poses = fl.segmentPoses()
        var jets: [(Double, PlumeInstance)] = []
        for t in fl.thrusters {
            guard let lvl = rcsJetLevel[t.id], lvl > 0.01, let pose = poses[t.segment.name], let b = fl.body(of: t.segment),
                  let port = tsrRCSPort(t, fl) else { continue }
            let local: DVec3 = t.segment.toBody(port.position) - t.segment.offset
            let pw: DVec3 = tsrWorld(pose.position + simd_act(pose.orientation, local))
            let dw: DVec3 = simd_normalize(simd_act(pose.orientation, t.segment.vecToBody(port.exhaust)))
            let atm = Atmosphere.sample(altitude: b.altitude)
            let air: Double = clampd((atm.density / 1.225).squareRoot(), 0, 1)
            let vac: Double = 1 - min(air * 8, 1)
            let duty: Double = clampd(t.duty, 0.1, 1)
            // each pulse opens with a bright pop (the valve slamming open: dense gas, more condensation), and the
            // jet is brighter in air (visible condensation) than in vacuum (a faint fan)
            let pop: Double = 1 + 1.2 * exp(-(rcsPulseAge[t.id] ?? 1) / 0.05)
            var p = PlumeInstance()
            p.plume.active = lvl
            p.plume.brightness = lvl * pop * (1 + 0.5 * air)
            p.plume.length = (0.8 + 2.2 * duty.squareRoot()) * (1 + 0.6 * vac)
            p.plume.vacuumness = vac
            p.plume.ambientPressure = atm.pressure
            p.plume.exitPressure = atm.pressure                         // drawn as ideally expanded (no balloon)
            p.plume.jetRadius = 0.035
            p.plume.shockSpacing = 0.3
            p.plume.diamondStrength = 0
            p.plume.groundFactor = 0
            p.exit = (pw - cam).float
            p.axis = dw.float
            p.axisFar = dw.float
            p.impingement = (pw + dw * 200 - cam).float
            p.exitRadiusPhysical = 0.035
            p.exitRadiusVisual = 0.035
            p.bellLength = 0.08
            p.throatRadius = 0.012
            p.prop = SIMD4<Float>(0, 0, 0, -Float(lvl))
            jets.append((lvl, p))
        }
        jets.sort { $0.0 > $1.0 }
        f.plumes += jets.prefix(room).map { $0.1 }
    }

    /// Player-opened tank vents (FlightSegment.loxVent / ch4Vent): a steady jet of cold vapour from a port near the top
    /// of that tank (+X side of the hull), blowing out radially and trailing with the airflow.
    func emitTSRVents(dt: Double, _ f: FlightSim) {
        let fdt = Float(dt)
        let poses = f.segmentPoses()
        func top(_ t: StackAssembly.Tank?) -> Double {
            guard let t = t else { return 1 }
            let area: Double = Double.pi * t.radius * t.radius
            return t.baseY + t.capacity / t.density / area * StackAssembly.ullage
        }
        let list: [(FlightSegment, Bool, Double)] = [(f.segB, f.segB.loxVent, top(f.segB.spec.lox)), (f.segB, f.segB.ch4Vent, top(f.segB.spec.ch4)),
                                                 (f.segU, f.segU.loxVent, top(f.segU.spec.lox)), (f.segU, f.segU.ch4Vent, top(f.segU.spec.ch4))]
        for (seg, on, yTop) in list where on {
            guard let pose = poses[seg.name], let b = f.body(of: seg) else { continue }
            let local = DVec3(seg.spec.radius, yTop - 0.6, 0)
            let pw: Vec3 = tsrWorld(pose.position + simd_act(pose.orientation, seg.toBody(local) - seg.offset)).float
            let dw: Vec3 = simd_normalize(simd_act(pose.orientation, seg.vecToBody(DVec3(1, 0.15, 0)))).float
            let vAir: DVec3 = b.velocity - simd_cross(DVec3(0, 0, OrbitFrames.earthRate), b.comWorld)
            let vw: Vec3 = OrbitFrames.padVector(vAir, time: f.time).float
            particles.emit(.vapor, rate: 120, dt: fdt) { r in
                let jitter: Vec3 = Vec3(r.signed(), r.signed(), r.signed()) * 0.18
                let speed: Float = 18 + r.unit() * 14
                let vel: Vec3 = simd_normalize(dw + jitter) * speed + vw
                let life: Float = 1.0 + r.unit() * 1.4
                let size1: Float = 2.0 + 2.0 * r.unit()
                return Particle(pos: pw, vel: vel, age: 0, life: life, size0: 0.25, size1: size1,
                                kind: .vapor, rot: r.unit() * 6.28, seed: r.unit())
            }
        }
    }

    /// A body hitting the sea (FlightSim splash): white droplet spray thrown up and out, plus a low mist ring rolling
    /// outward, both sized by the impact energy (log scale: a fairing half ≈ 1e5 J, a spent booster ≈ 1e8 J).
    func emitSplash(_ sp: FlightSplash) {
        let c = tsrWorld(sp.position).float
        let up = Vec3(0, 1, 0)
        let s = Float(clampd(log10(max(sp.energy, 1) / 1e4) / 4, 0.05, 1.5))
        let nSpray = Int(40 + 260 * s)
        let nMist = Int(24 + 120 * s)
        let r0 = 1 + 6 * s
        particles.burst(count: nSpray) { r in
            let a = r.unit() * 2 * .pi
            let rr = r0 * sqrtf(r.unit())
            let spd = (3 + 18 * s) * (0.4 + r.unit())
            let lift = (6 + 26 * s) * (0.5 + r.unit())
            return Particle(pos: c + Vec3(cosf(a) * rr, 0.2, sinf(a) * rr), vel: Vec3(cosf(a) * spd, 0, sinf(a) * spd) + up * lift,
                            age: 0, life: 1.2 + 1.8 * s + r.unit(), size0: 0.15 + 0.6 * s, size1: 0.4 + 2.5 * s,
                            kind: .spray, rot: r.unit() * 6.28, seed: r.unit())
        }
        particles.burst(count: nMist) { r in
            let a = r.unit() * 2 * .pi
            let rr = r0 * (0.8 + 0.4 * r.unit())
            let spd = (4 + 14 * s) * (0.7 + 0.6 * r.unit())
            return Particle(pos: c + Vec3(cosf(a) * rr, 0.3 + r.unit() * (1 + 3 * s), sinf(a) * rr),
                            vel: Vec3(cosf(a) * spd, 0.5 + r.unit() * 2, sinf(a) * spd), age: 0, life: 3 + 4 * s + 2 * r.unit(),
                            size0: 1 + 2 * s, size1: 4 + 14 * s, kind: .vapor, rot: r.unit() * 6.28, seed: r.unit())
        }
    }

    /// TV-1 effects: steam where the plume flashes the trench water, deluge spray, tank vents (relief and
    /// post-landing depressurisation), RCS puffs.
    func emitTV1Particles(dt: Double, flight f: TV1Flight, geo: EngineGeometry) {
        let fdt = Float(dt)
        let v = f.vehicle
        let s = f.engine
        let thr = Float(s.thrust / s.def.thrustSeaLevelN)
        let wind = v.wind.velocity(altitude: 5, time: v.time).float
        let qv = v.orientation
        func world(_ p: Vec3) -> Vec3 { v.toWorld(p.double).float }
        func dirW(_ d: Vec3) -> Vec3 { simd_act(qv, d.double).float }
        // steam: plume hitting the trench water flashes it to big white billows, rate ∝ interaction strength
        if s.plume.active > 0.05 && geo.hit.hit && TV1Site.isWater(geo.hit.point) {
            let strength = Float(geo.hit.strength) * min(thr, 1.2)
            let hp = geo.hit.point.float
            particles.emit(.cloud, rate: 150 * strength, dt: fdt) { r in
                let pos = hp + Vec3(r.signed() * 2.5 + 1.5, 0.3 + r.unit() * 1.2, r.signed() * 1.6)
                let vel = Vec3(8 + r.unit() * 18, 5 + r.unit() * 10, r.signed() * 3) + wind
                return Particle(pos: pos, vel: vel, age: 0, life: 6 + r.unit() * 6, size0: 2.5, size1: 10 + r.unit() * 10,
                                kind: .cloud, rot: r.unit() * 6.28, seed: r.unit())
            }
        }
        // deluge: water pouring from the trench headers while the engine runs near the pad
        let nearPad = simd_length(v.position - TV1Site.padCenter) < 30 && v.position.y < 40
        if nearPad && (s.phase.isStarting || s.phase.isRunning) {
            let tc = TV1Site.trenchCenter.float, th = TV1Site.trenchHalf.float
            particles.emit(.vapor, rate: 70, dt: fdt) { r in
                let side: Float = r.unit() < 0.5 ? -1 : 1
                let pos = Vec3(tc.x - th.x + r.unit() * 12, 0.4, tc.z + side * (th.z + 0.3))
                return Particle(pos: pos, vel: Vec3(r.signed() * 0.5, -1.5 - r.unit() * 2, -side * (1.5 + r.unit() * 2)), age: 0,
                                life: 1.2 + r.unit(), size0: 0.3, size1: 1.4, kind: .vapor, rot: r.unit() * 6.28, seed: r.unit())
            }
        }
        // tank vents: relief-valve bursts and the post-landing depressurisation blast
        let vent = Float(min(v.tanks.ventRate / 6, 1))
        let boil = f.missionTime < 0 ? Float(0.12) : 0
        if vent + boil > 0.01 {
            for (pos, dir) in TV1Mesh.vents {
                let pw = world(pos), dw = dirW(dir)
                particles.emit(.vapor, rate: (vent * 140 + boil * 30) / Float(TV1Mesh.vents.count), dt: fdt) { r in
                    let sp: Float = 6 + 18 * vent + r.unit() * 6
                    let jitter = Vec3(r.signed(), r.signed(), r.signed()) * 0.25
                    return Particle(pos: pw, vel: (dw + jitter) * sp + wind * 0.5, age: 0, life: 1.6 + r.unit() * 2.2,
                                    size0: 0.2, size1: 1.8 + 2.5 * vent, kind: .vapor, rot: r.unit() * 6.28, seed: r.unit())
                }
            }
        }
        // RCS: short white N2 puffs from the firing pods
        for (i, fire) in v.rcs.podFiring.enumerated() where simd_length(fire) > 1 {
            let pw = world(TV1Mesh.rcsPods[i]), dw = dirW(simd_normalize(fire).float)
            particles.emit(.vapor, rate: 90, dt: fdt) { r in
                let jitter = Vec3(r.signed(), r.signed(), r.signed()) * 0.2
                return Particle(pos: pw + dw * 0.3, vel: (dw + jitter) * (25 + r.unit() * 15) + v.velocity.float, age: 0,
                                life: 0.35 + r.unit() * 0.3, size0: 0.1, size1: 1.1, kind: .vapor, rot: r.unit() * 6.28, seed: r.unit())
            }
        }
    }

    /// Flow-field / collision parameters for the GPU particle kernel (world space).
    func particleSimUniforms(geo: EngineGeometry, sim s: RaptorSim) -> ParticleSimUniforms {
        let p = s.plume
        var u = ParticleSimUniforms()
        let rj = Float(max(p.jetRadius, s.exitRadiusPhysical)) * 1.15
        let axis = geo.axis.float
        let horiz = SIMD2<Float>(axis.x, axis.z)
        let hl = simd_length(horiz)
        let hn: SIMD2<Float> = hl > 1e-4 ? horiz / hl : SIMD2<Float>(1, 0)
        u.imp = Vec4(geo.impingement.float, 0)
        u.jet = Vec4(rj, Float(max(p.wallJetRadius, 1)), Float(p.wallJetSpeed) * 0.16, Float(simTime.truncatingRemainder(dividingBy: 1000)))
        u.tilt = Vec4(hn.x, hn.y, hl, Float(p.groundFactor))
        u.counts = Vec4(0, 0, Float(s.engineRich), Float(p.active))
        u.axis = Vec4(axis, outdoor ? 1 : 0)
        u.exitPos = Vec4(geo.exit.float, 0)
        if let f = flight, tv1Mode {
            u.wind = Vec4(f.vehicle.wind.velocity(altitude: 6, time: f.vehicle.time).float, 0)
        } else {
            u.wind = Vec4(1.2, 0, 0.4, 0)
        }
        return u
    }
}
