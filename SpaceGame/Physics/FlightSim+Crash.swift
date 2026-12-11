// FlightSim+Crash.swift — the FlightSim side of crashes (model + debris physics in CrashModel.swift):
//  - crashImpacts(b, ground:): per-segment / per-section impact speeds against the ground (PlanetSurface: the same
//    surface FlightGround and the terrain use), checked against CrashTuning limits. A failure goes through the ONE
//    failure path, partFailed(.impact) (FlightSim+Failure.swift). Water impacts are the existing slamming model
//    (FlightSim+Water → partFailed(.slam)); nothing here duplicates it.
//  - crashBreakup(seg, cause:): called BY partFailed when an impact / slam breaks a segment up: fireball from the
//    propellant left on board (CrashFireball), debris rigid bodies (CrashDebris) with the piece's ground-relative
//    velocity + an explosion throw, one CrashEvent for the renderer / audio; the segment is then "shattered"
//    (SegmentEnv.shattered: not drawn, its body parked asleep). crashCrushed: an engine section crushed, stage intact.
//  - stepCrash(dt): park shattered bodies, step the debris (50 Hz, deterministic), debris hit / splash events.
// Depends on: CrashModel, FlightGround, FlightWater, SegmentEnv, FlightSim+Failure, FlightSim+Structure (splitBody),
// OrbitFrames. Foundation + simd only.

import Foundation
import simd

extension FlightSim {

    /// Crash events since the last call (GameEngine drains them every fixed step, like takeSplashes).
    func takeCrashEvents() -> [CrashEvent] {
        if crash.events.isEmpty { return [] }
        defer { crash.events.removeAll(keepingCapacity: true) }
        return crash.events
    }

    /// Debris pieces still visible (not sunk).
    var visibleDebris: [CrashDebris] { crash.debris.filter { !$0.sunk } }

    func segmentShattered(_ name: String) -> Bool { segEnv[name]?.shattered ?? false }

    /// Does this segment stand on landing legs (assembly carries landingLeg parts)?
    func hasLandingLegs(_ seg: FlightSegment) -> Bool {
        seg.spec.landingLegs || seg.spec.assembly.instances.contains { $0.template.kind == .landingLeg }
    }

    // MARK: detection (called from integrate, before the contact changes the velocity)

    /// Per-segment impact check of a body touching the ground this step. `gc` is this step's contact result.
    func crashImpacts(_ b: FlightBody, ground gc: FlightGround.Result) {
        guard gc.touching, gc.impactSpeed > CrashTuning.evaluateAbove else { return }
        let wW: DVec3 = simd_act(b.orientation, b.omega)
        let comW: DVec3 = b.comWorld
        let eW: DVec3 = FlightGround.earthW
        for seg in b.segments {
            if crash.exploded.contains(seg.name) { continue }
            let env = segmentEnv(seg)
            var best = (speed: 0.0, section: -1, point: DVec3.zero, normal: DVec3.zero)
            for (k, s) in env.sections.enumerated() {
                for end in 0..<2 {
                    let y: Double = end == 0 ? s.y0 : s.y1
                    let r: Double = max(end == 0 ? s.r0 : s.r1, 0.05)
                    for (cx, cz) in [(r, 0.0), (-r, 0.0), (0.0, r), (0.0, -r)] {
                        let local = DVec3(s.axisOffset.x + cx, y, s.axisOffset.y + cz)
                        let pW: DVec3 = b.toWorld(seg.toBody(local))
                        let q: DVec3 = FlightGround.earthFixed(pW, time: time)
                        if PlanetSurface.groundClearance(q) >= 0 { continue }
                        let n: DVec3 = FlightGround.eciVector(PlanetSurface.groundNormal(q / simd_length(q)), time: time)
                        let vRel: DVec3 = b.velocity + simd_cross(wW, pW - comW) - simd_cross(eW, pW)
                        let vn: Double = -simd_dot(vRel, n)
                        if vn > best.speed { best = (vn, k, pW, n) }
                    }
                }
            }
            guard best.section >= 0, best.speed > CrashTuning.evaluateAbove else { continue }
            crash.strikes[seg.name] = (best.point, best.speed, best.normal)
            let struck = env.sections[best.section]
            let legs: Bool = hasLandingLegs(seg) && best.section == lowestSection(env)
            let hitLimit: Double = legs ? CrashTuning.legLimit : CrashTuning.limit(struck.kind)
            var transmitted: Double = best.speed
            if legs { transmitted = max(0, best.speed - CrashTuning.legStroke) }
            else if struck.kind == .engine { transmitted = best.speed * CrashTuning.engineTransmit }
            if best.speed > hitLimit && !env.skins[best.section].failed {
                partFailed(seg, section: best.section, cause: .impact(speed: best.speed))
            }
            // the rest of the segment decelerates with it: every other section feels the transmitted speed
            for (k, s) in env.sections.enumerated() where k != best.section && !env.skins[k].failed {
                if crash.exploded.contains(seg.name) { break }
                if transmitted > CrashTuning.limit(s.kind) {
                    partFailed(seg, section: k, cause: .impact(speed: transmitted))
                }
            }
        }
    }

    private func lowestSection(_ env: SegmentEnv) -> Int {
        var lo = 0
        for (k, s) in env.sections.enumerated() where s.y0 < env.sections[lo].y0 { lo = k }
        return lo
    }

    // MARK: breakup (called from partFailed)

    /// Fuel type of a segment (its tanks; else its engines).
    func crashPropellant(_ seg: FlightSegment) -> Propellant {
        for t in seg.tanks {
            switch t.spec.substance {
            case .rp1: return .kerolox
            case .lh2: return .hydrolox
            case .ch4: return .methalox
            default: continue
            }
        }
        if let e = engines.first(where: { $0.segment === seg }) { return GameEnginePropellant.of(e.sim.def) }
        return .methalox
    }

    /// An engine section crushed on impact (the segment survives): sparks / dust for the renderer.
    func crashCrushed(_ seg: FlightSegment, section k: Int, speed: Double) {
        guard let b = body(of: seg) else { return }
        let strike = crash.strikes[seg.name]
        let pW: DVec3 = strike?.point ?? b.comWorld
        let up: DVec3 = simd_normalize(FlightGround.earthFixed(pW, time: time))
        var ev = CrashEvent(kind: .crushed, time: time, segment: seg.name, position: OrbitFrames.padPosition(pW, time: time),
                            up: up, velocity: groundVelocityPad(b), impactSpeed: speed, water: false)
        ev.dryMass = seg.spec.mass
        ev.energy = 0.5 * b.mass * speed * speed
        ev.radius = FlightGround.radius(seg)
        crash.events.append(ev)
        crash.log.append(ev)
    }

    /// Ground-relative velocity of a body's CoM, pad frame.
    func groundVelocityPad(_ b: FlightBody) -> DVec3 {
        let v: DVec3 = b.velocity - simd_cross(FlightGround.earthW, b.comWorld)
        return OrbitFrames.padVector(v, time: time)
    }

    /// A segment broke up on impact (ground: .impact, water: .slam): fireball, debris, event; the segment is shattered.
    func crashBreakup(_ seg: FlightSegment, cause: PartFailureCause) {
        guard !crash.exploded.contains(seg.name), let b = body(of: seg) else { return }
        crash.exploded.insert(seg.name)
        var water = false
        var speed = 0.0
        if case .slam = cause { water = true }
        if case .impact(let v) = cause { speed = v }
        let env = segmentEnv(seg)
        // where: the ground strike, or (water) the segment's lowest axis point brought to the sea surface
        var pW: DVec3
        if !water, let s = crash.strikes[seg.name] {
            pW = s.point
        } else {
            let a: DVec3 = b.toWorld(seg.toBody(DVec3(0, 0, 0)))
            let c: DVec3 = b.toWorld(seg.toBody(DVec3(0, seg.spec.length, 0)))
            pW = simd_length(a) < simd_length(c) ? a : c
            let q: DVec3 = FlightGround.earthFixed(pW, time: time)
            let ql: Double = simd_length(q)
            let surf: Double = FlightWater.surfaceRadius(q, padOrigin: waveOrigin, time: waveClock) ?? ql
            pW = FlightGround.eciPoint(q / ql * surf, time: time)
        }
        let posPad: DVec3 = OrbitFrames.padPosition(pW, time: time)
        let upPad: DVec3 = CrashDebrisSim.up(posPad)
        let velPad: DVec3 = groundVelocityPad(b)
        if speed == 0 { speed = max(0, -simd_dot(velPad, upPad)) }
        let prop: Propellant = crashPropellant(seg)
        let propKg: Double = max(0, seg.lox + seg.ch4)
        let fb = CrashFireball.of(propellantKg: propKg, propellant: prop, water: water)
        let dry: Double = max(seg.spec.mass * max(1 - env.massLoss / max(env.dryMass, 1), 0.2), 1)
        var ev = CrashEvent(kind: .explosion, time: time, segment: seg.name, position: posPad, up: upPad, velocity: velPad,
                            impactSpeed: speed, water: water)
        ev.propellantKg = propKg
        ev.propellant = fb.diameter > 0 ? prop : nil
        ev.fireball = fb
        ev.dryMass = dry
        let ke: Double = 0.5 * dry * simd_length_squared(velPad)
        ev.energy = fb.diameter > 0 ? propKg * CrashFireball.specificEnergy(prop) : ke
        ev.radius = FlightGround.radius(seg)
        crash.events.append(ev)
        crash.log.append(ev)
        let what: String = fb.diameter > 0
            ? String(format: "%@ exploded: %.1f t %@, fireball %.0f m", seg.name, propKg / 1000, prop.name.lowercased(), fb.diameter)
            : seg.name + " shattered"
        event("crash", what + (water ? " (water impact)" : String(format: " at %.0f m/s", speed)))
        // engines on it are gone
        for e in engines where e.segment === seg {
            e.enabled = false
            e.sim.requestShutdown()
        }
        spawnDebris(seg, body: b, event: ev)
        env.shattered = true
        // the ascending vehicle hit the ground / sea: mission lost
        let ascending: Bool = b.contains(segU) && ["vertical", "pitchKick", "gravityTurn", "guidedAscent", "mecoCoast",
                                                    "s2Coast", "s2Burn", "manual"].contains(phase)
        if ascending {
            vehicleBrokeUp = true
            manual = nil
            manualPending = false
            enterPhase("breakup")
        }
    }

    // MARK: debris

    private func spawnDebris(_ seg: FlightSegment, body b: FlightBody, event ev: CrashEvent) {
        let rnd = crash
        let isFairing: Bool = seg.name.hasPrefix("fairing")
        let segEngines: [FlightEngine] = engines.filter { $0.segment === seg }
        let dry: Double = ev.dryMass
        var n: Int = CrashTuning.minPieces + Int(dry / 9_000)
        n = min(max(n, CrashTuning.minPieces), CrashTuning.maxPieces)
        // budget: retire settled pieces first (oldest), then shrink this spawn
        var room: Int = CrashTuning.maxDebris - crash.debris.count
        if room < n {
            crash.debris.removeAll { $0.sunk }
            room = CrashTuning.maxDebris - crash.debris.count
        }
        while room < n, let i = crash.debris.firstIndex(where: { $0.settled }) {
            crash.debris.remove(at: i)
            room += 1
        }
        n = min(n, max(room, 0))
        if n == 0 { return }
        let nBells: Int = isFairing ? 0 : min(segEngines.count, max(n / 4, segEngines.isEmpty ? 0 : 1))
        let nShell: Int = isFairing ? n : (n - nBells) / 2
        // masses: bells weigh what their engines do, the rest splits the remaining dry mass
        let bellMass: Double = segEngines.first.map { $0.sim.def.massKg } ?? 1_500
        let restMass: Double = max(dry - Double(nBells) * bellMass, dry * 0.3)
        let nRest: Int = max(n - nBells, 1)
        let r: Double = max(ev.radius, 0.3)
        let L: Double = max(seg.spec.length, 1)
        let q0: simd_quatd = OrbitFrames.padOrientation(b.orientation, time: time) * seg.rotation
        let pose = OrbitFrames.padPosition(b.toWorld(seg.toBody(.zero)), time: time)
        let axis: DVec3 = simd_act(q0, DVec3(0, 1, 0))
        let up: DVec3 = ev.up
        // inherited velocity: the impact took out most of the approach; a skidding piece keeps some of its slide
        let vn: Double = simd_dot(ev.velocity, up)
        let vt: DVec3 = ev.velocity - up * vn
        let vInherit: DVec3 = vt * (ev.water ? 0.25 : 0.55) + up * (vn < 0 ? -vn * 0.12 : vn)
        let throwBase: Double = (2 * CrashTuning.throwEfficiency * ev.energy / max(dry, 1)).squareRoot()
        let throwV: Double = clampd(throwBase, CrashTuning.throwMin, CrashTuning.throwMax) * (ev.water ? 0.5 : 1)
        let burnFor: Double = ev.fireball.diameter > 0 ? (0.5 * ev.fireball.duration + 6) : 0
        let meanMass: Double = restMass / Double(nRest)
        for i in 0..<n {
            let kind: DebrisKind = isFairing ? .panel : (i < nBells ? .bell : (i < nBells + nShell ? .shell : .chunk))
            var half: DVec3
            var mass: Double
            var density: Double
            switch kind {
            case .bell:
                let def = segEngines[i % max(segEngines.count, 1)].sim.def
                let er: Double = def.exitDiameterM / 2
                half = DVec3(er, def.heightM * 0.32, er)
                mass = bellMass
                density = 1_800
            case .shell:
                let w: Double = r * (0.7 + 0.7 * rnd.unit())
                half = DVec3(w * 0.5, (1.5 + 2.5 * rnd.unit()) * 0.5, 0.18 + 0.1 * rnd.unit())
                mass = meanMass * (0.6 + 0.8 * rnd.unit())
                density = rnd.unit() < 0.35 ? 900 : 2_600         // a dome / baffle section traps air and floats a while
            case .chunk:
                let s: Double = 0.5 + 1.4 * rnd.unit()
                half = DVec3(s * (0.6 + 0.6 * rnd.unit()), s * (0.5 + 0.5 * rnd.unit()), s * (0.5 + 0.5 * rnd.unit())) * 0.5
                mass = meanMass * (0.5 + 1.0 * rnd.unit())
                density = 2_800
            case .panel:
                half = DVec3(r * (0.4 + 0.4 * rnd.unit()), (1.2 + 1.8 * rnd.unit()) * 0.5, 0.08)
                mass = meanMass * (0.6 + 0.8 * rnd.unit())
                density = 450
            }
            // start on the hull of the segment, lifted clear of the ground
            let along: Double = rnd.unit() * L
            let ang: Double = rnd.unit() * 2 * Double.pi
            let radial = DVec3(cos(ang), 0, sin(ang))
            var p: DVec3 = pose + axis * along + simd_act(q0, radial) * (r * 0.8)
            let hgt: Double = simd_dot(p - ev.position, up)
            let lift: Double = simd_length(half) + 0.3
            if hgt < lift { p += up * (lift - hgt) }
            // explosion throw: away from the blast centre, biased up off the ground (hemisphere)
            var dir: DVec3 = simd_normalize(p - ev.position + rnd.randomUnit() * (r * 1.5))
            let dUp: Double = simd_dot(dir, up)
            if dUp < 0.25 { dir = simd_normalize(dir + up * (0.25 - dUp + 0.35 * rnd.unit())) }
            let lightK: Double = clampd((meanMass / max(mass, 1)).squareRoot(), 0.6, 1.6)
            let sp: Double = throwV * (0.4 + 0.8 * rnd.unit()) * lightK
            let vel: DVec3 = vInherit + dir * sp
            let spin: DVec3 = rnd.randomUnit() * (1.5 + 6 * rnd.unit()) * lightK
            let qr = simd_quatd(angle: rnd.unit() * 2 * Double.pi, axis: rnd.randomUnit())
            let burning: Double = burnFor > 0 && rnd.unit() < 0.65 ? burnFor * (0.3 + 0.7 * rnd.unit()) : 0
            let heat: Double = kind == .bell ? 1 : (ev.fireball.diameter > 0 ? 0.4 + 0.6 * rnd.unit() : 0.15 * rnd.unit())
            let d = CrashDebris(id: crash.nextID, kind: kind, segment: seg.name, half: half, mass: max(mass, 5), density: density,
                                position: p, velocity: vel, orientation: simd_normalize(qr * q0), omega: spin,
                                burning: burning, heat: heat)
            crash.nextID += 1
            crash.debris.append(d)
            crash.spawnedTotal += 1
        }
    }

    // MARK: per step

    /// After every body moved (FlightSim.step): park shattered bodies, step the debris.
    func stepCrash(_ dt: Double) {
        if !crash.exploded.isEmpty { parkShattered() }
        crash.strikes.removeAll(keepingCapacity: true)
        if crash.debris.isEmpty { return }
        var budget = 4
        for d in crash.debris where !d.sunk && !d.sleeping {
            let (hit, splash) = CrashDebrisSim.step(d, dt: dt, time: time, waveOrigin: waveOrigin)
            guard budget > 0, hit > 12 || splash > 6 else { continue }
            budget -= 1
            let up: DVec3 = CrashDebrisSim.up(d.position)
            var ev = CrashEvent(kind: splash > 0 ? .debrisSplash : .debrisImpact, time: time, segment: d.segment,
                                position: d.position, up: up, velocity: d.velocity, impactSpeed: max(hit, splash), water: splash > 0)
            ev.dryMass = d.mass
            ev.energy = 0.5 * d.mass * max(hit, splash) * max(hit, splash)
            ev.radius = simd_length(d.half)
            crash.events.append(ev)
        }
    }

    /// Shattered segments leave their body (split off if the rest is intact) and that body sleeps where it hit: it is
    /// no longer drawn (segmentPoses) and must not keep colliding / splashing.
    private func parkShattered() {
        for b in bodies {
            if b.resting { continue }
            let sh: [FlightSegment] = b.segments.filter { segEnv[$0.name]?.shattered == true }
            if sh.isEmpty { continue }
            if sh.count < b.segments.count {
                let nb = splitBody(b, moving: sh)
                FlightGround.sleep(nb, time: time)
            } else {
                FlightGround.sleep(b, time: time)
            }
        }
    }
}

/// Propellant of an engine definition (the engine model with that definition; methalox if unknown).
enum GameEnginePropellant {
    static func of(_ def: PartDefinition) -> Propellant {
        EngineModel.allCases.first { $0.def.id == def.id }?.propellant ?? .methalox
    }
}
