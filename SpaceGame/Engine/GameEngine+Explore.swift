// GameEngine+Explore.swift — EXPLORE: Pot (Engine/Pot.swift) on the launch site, in low Earth orbit, out where the
// whole Earth fits in view, at the Moon, or near the Sun (solar-filter view). The TSR scene keeps running behind it
// (the rocket waits on the pad); the camera follows Pot GTA-style (swings in behind him as he moves, drag to look
// around, pinch out to third person / far views, pinch all the way in for first person through his helmet).
// Also the time of day (Engine/SkyClock.swift) and the Moon's world position.
// Depends on: PotWalker, SkyClock, MoonEphemeris / OrbitFrames, OrbitCamera, GameUIModel (explore / time UI).

import Foundation
import simd
import QuartzCore

enum ExploreSpot: String, CaseIterable, Identifiable {
    case pad, beach, orbit, earth, moon, sun
    var id: String { rawValue }
    var title: String {
        switch self {
        case .pad: return "Launch site"
        case .beach: return "The beach"
        case .orbit: return "Low orbit"
        case .earth: return "Whole Earth"
        case .moon: return "The Moon"
        case .sun: return "The Sun"
        }
    }
    var symbol: String {
        switch self {
        case .pad: return "figure.walk"
        case .beach: return "water.waves"
        case .orbit: return "circle.dashed"
        case .earth: return "globe.americas.fill"
        case .moon: return "moon.fill"
        case .sun: return "sun.max.fill"
        }
    }
}

/// One boot print (GameEngine.potPrints): world frame on the Earth, the Moon's body frame (relative to its centre) on
/// the Moon, so the prints stay put on the ground as it turns.
struct PotPrint {
    var pos: DVec3
    var fwd: DVec3
    var up: DVec3
    var side: Double
    var born: Double          // Pot time
    var life: Double          // s
    var kind: Float           // 0 dry sand, 1 regolith, 2 wet sand, 3 regolith over polar ice, 4 jet scour (Moon),
                              // 5 hollow where a moved rock sat, 6 drag track of a pushed / rolled rock
    var depth: Float          // m
    var seed: Double
    var moon: Bool
    var size: SIMD2<Float> = .zero   // rock marks (kinds 5 hollow, 6 drag track): x radius / half-length, y half-width (m)
}

extension GameEngine {

    /// The Moon's centre in the render world (TSR scene: where the flight sim's ephemeris puts it right now).
    func moonWorld() -> DVec3? {
        guard tsrMode, let f = tsr else { return nil }
        return tsrWorld(OrbitFrames.padPosition(MoonEphemeris.state(at: f.time).position, time: f.time))
    }

    var sunWorld: DVec3 { GameEngine.earthCentreWorld + SkyClock.sunDirection(hours: timeOfDay) * Renderer.astronomicalUnit }

    /// Exploring is possible whenever no flight is in progress.
    var canExplore: Bool {
        if let t = tsr, tsrMode, t.tPlus != nil, t.phase != "done" { return false }
        return true
    }

    func openExplore(_ spot: ExploreSpot) {
        // a custom craft that has not launched stays on the pad (Pot can walk up to it and tap its crew cabin)
        if !tsrMode || (tsrPlan != nil && (tsr?.tPlus != nil || spot != .pad)) { enterTSR() }
        guard canExplore else { return }
        if cabinVisit != nil { cabinVisit = nil; ui.inCabin = false }
        hideMenu()
        explore = spot
        ui.explore = spot.rawValue
        ui.tsrSelected = nil
        tsrSetWarp(1)
        camera.override = nil
        camera.overrideFov = nil
        camera.distanceGoal = nil
        camera.screenOffset = .zero
        camera.mapBlend = 0
        ui.tsrMapBlend = 0
        potJumpRequest = false
        let ec = GameEngine.earthCentreWorld
        let sunD = SkyClock.sunDirection(hours: timeOfDay)
        /// Floating start: Pot `dist` from `centre` along `v`, facing the body, upright across the view.
        func floatAt(_ centre: DVec3, _ v: DVec3, _ dist: Double) {
            let vv = simd_normalize(v)
            var u = DVec3(0, 1, 0) - vv * simd_dot(DVec3(0, 1, 0), vv)
            if simd_length(u) < 1e-3 { u = DVec3(1, 0, 0) - vv * vv.x }
            pot.float(at: centre + vv * dist, up: simd_normalize(u), face: -vv)
        }
        switch spot {
        case .pad:
            pot.reset(at: PotWalker.startPoint)
            camera.distance = 4.2
            camera.pitch = 0.2
        case .beach:
            // on the wet sand at the waterline below the dunes, facing the Gulf: walk in, swim, dive (Down)
            let site = PotWalker.beachPoint()
            pot.reset(at: site.feet)
            pot.heading = site.seaward
            camera.distance = 4.2
            camera.pitch = 0.16
        case .orbit:
            // 420 km over the Gulf east of the pad, feet toward the Earth: the classic ISS view of the limb
            let dir = simd_normalize(DVec3(0.09, 1, 0.05))
            let east = simd_normalize(simd_cross(DVec3(0, 0, 1), dir))
            pot.float(at: ec + dir * (OrbitFrames.earthRadius + 420_000), up: dir, face: east)
            camera.distance = 5
            camera.pitch = 0.32
        case .earth:
            floatAt(ec, sunD * 0.55 + DVec3(0, 1, 0) * 0.8, 2.2e7)
            camera.distance = 6
            camera.pitch = 0.12
        case .moon:
            if let mc = moonWorld() {
                let toE = simd_normalize(ec - mc)
                floatAt(mc, sunD + (-toE) * 0.6, CelestialBody.moon.radius * 3.0)
                lastMoonWorld = mc
            }
            camera.distance = 6
            camera.pitch = 0.12
        case .sun:
            floatAt(sunWorld, -sunD, Renderer.sunRadius * 2.0)
            camera.distance = 6
            camera.pitch = 0.08
        }
        // camera behind Pot
        camera.frame = GameEngine.upFrame(pot.up)
        camera.yaw = behindYaw()
        potFirstPerson = false
        frameExploreCamera()
    }

    func leaveExplore() {
        guard explore != nil else { return }
        if let v = cabinVisit {
            // out of the cabin: back on the pad beside the craft when it stands there, else back to the flight view
            cabinVisit = nil
            ui.inCabin = false
            if v.fromPad, let wp = craftPartWorldPose(v.partID), let f = tsr, f.tPlus == nil {
                let r = (tsrPlan?.craft.part(v.partID)?.radius ?? 3) + 6
                pot.reset(at: wp.origin + DVec3(r, 0, 0))             // on the ground, facing the craft
                pot.realm = .earth
                camera.frame = GameEngine.upFrame(pot.up)
                camera.yaw = behindYaw()
                camera.distance = 4.2
                camera.pitch = 0.2
                potFirstPerson = false
                frameExploreCamera()
                return
            }
        }
        explore = nil
        ui.explore = nil
        potStick = .zero
        potUp = false
        potDown = false
        camera.override = nil
        camera.overrideFov = nil
        camera.minDistance = 2.5
        camera.floorY = 0.25
        camera.pitchMin = -0.35
        camera.pitchMax = 1.45
        frameCamera()
    }

    /// Camera yaw (in the up-aligned orbit frame) that puts the eye behind Pot.
    func behindYaw() -> Double {
        let hl = simd_act(camera.frame.inverse, pot.heading)
        return atan2(-hl.x, -hl.z)
    }

    /// The direction the camera looks (world), from the orbit frame's yaw / pitch (same in first and third person).
    var exploreViewDir: DVec3 {
        let pe = camera.effectivePitch
        let cp = cos(pe)
        return -simd_act(camera.frame, DVec3(cp * sin(camera.yaw), sin(pe), cp * cos(camera.yaw)))
    }

    func frameExploreCamera() {
        if let v = cabinVisit {
            // inside the cabin: the eye stays within its walls, no ground or planet clamp
            camera.minDistance = 0.45
            camera.maxDistance = cabinCameraMax(v)
            camera.pitchMin = -1.3
            camera.pitchMax = 1.35
            camera.near = 0.03
            camera.planet = nil
            camera.floorY = -1e12
            camera.follow(pot.position + pot.up * 1.2)
            return
        }
        camera.minDistance = 0.55
        camera.maxDistance = 3.0e7
        camera.pitchMin = -1.2
        camera.pitchMax = 1.35
        camera.near = 0.05
        if pot.underwater {
            // under water the eye may go below the sea surface (it stays above the sea floor)
            camera.planet = nil
            camera.floorY = pot.position.y - 0.2
        } else {
            camera.planet = (GameEngine.earthCentreWorld, OrbitFrames.earthRadius)
            camera.floorY = 0.25
        }
        camera.follow(pot.position + pot.up * 0.9)
    }

    /// Per frame (updateCameraRig): follow Pot; first person once pinched all the way in; GTA swing-behind while moving.
    func updateExploreCamera() {
        camera.animate(dt: camAnimDt)
        camera.mapBlend = 0
        if ui.tsrMapBlend != 0 { ui.tsrMapBlend = 0 }
        // the orbit frame turns with Pot's local vertical (round planet / Moon), eased so it never snaps: the smallest
        // turn from the frame's current up to his (parallel transport) — a fixed "from world +y" rotation spun the
        // camera wildly wherever his up pointed near −y (much of the Moon)
        let curUp = simd_act(camera.frame, DVec3(0, 1, 0))
        let k = min(1, camAnimDt * 6)
        let c = simd_dot(curUp, pot.up)
        if c < 0.999999 {
            var ax = simd_cross(curUp, pot.up)
            if simd_length(ax) < 1e-9 { ax = simd_act(camera.frame, DVec3(1, 0, 0)) }      // exactly opposite
            let ang = acos(max(min(c, 1), -1)) * k
            camera.frame = simd_normalize(simd_quatd(angle: ang, axis: simd_normalize(ax)) * camera.frame)
        }
        frameExploreCamera()
        let fp = camera.distance < 1.0
        if fp != potFirstPerson { potFirstPerson = fp; ui.potFirstPerson = fp }
        if fp {
            let fwd = exploreViewDir
            camera.override = (eye: pot.eyeWorld, forward: fwd, up: pot.up)
            camera.overrideFov = 1.05
        } else {
            camera.override = nil
            camera.overrideFov = nil
            // GTA-style: while Pot moves and the player is not dragging the view, the camera swings in behind him
            let moving = simd_length(potStick) > 0.15
            if moving && CACurrentMediaTime() - lastInteraction > 0.8 {
                var d = behindYaw() - camera.yaw
                d = atan2(sin(d), cos(d))
                camera.yaw += d * (1 - exp(-camAnimDt * 1.8))
            }
        }
    }

    /// Fixed step: Pot's controls → motion (camera-relative joystick), the Moon carrying him along.
    func stepExplore(_ dt: Double) {
        guard explore != nil else { return }
        if cabinVisit != nil { stepCabin(dt); return }      // inside a crew cabin (GameEngine+Cabin)
        let moonNow = moonWorld()
        if let m = moonNow, let last = lastMoonWorld {
            // near the Moon (on it, or within ~60,000 km) Pot moves with it round the Earth; close to it he also turns
            // with it (in the Earth-fixed render frame its body turns once a day: ~130 m/s at the surface — standing
            // still on the ground must mean standing still on the craters)
            if simd_length(pot.position - m) < 6.0e7 {
                if simd_length(pot.position - last) < MoonTerrain.R + 60_000 {
                    let ec = GameEngine.earthCentreWorld
                    let f0 = MoonTerrain.frame(moon: last, earth: ec), f1 = MoonTerrain.frame(moon: m, earth: ec)
                    func carry(_ v: DVec3) -> DVec3 { f1.toWorld(f0.toBody(v)) }
                    pot.position = m + carry(pot.position - last)
                    pot.velocity = carry(pot.velocity)
                    pot.heading = carry(pot.heading)
                    pot.up = carry(pot.up)
                } else {
                    pot.position += m - last
                }
            }
        }
        lastMoonWorld = moonNow
        if potHoverDemo, pot.realm == .earth {
            let ec = GameEngine.earthCentreWorld
            let n = simd_normalize(pot.position - ec)
            let alt = simd_length(pot.position - ec) - PlanetSurface.surfaceRadius(n)
            potUp = alt < 5 || simd_dot(pot.velocity, n) < -1.5
        }
        let up = pot.up
        var fwd = exploreViewDir
        fwd -= up * simd_dot(fwd, up)
        if simd_length(fwd) < 1e-4 { fwd = pot.heading }
        fwd = simd_normalize(fwd)
        let right = simd_normalize(simd_cross(fwd, up))
        var move = fwd * potStick.y + right * potStick.x
        if let walkTo = moonRockApproach() { move = walkTo }        // walking over to a rock he was asked to pick up
        let face: DVec3? = potFirstPerson ? fwd : nil
        PotWalker.waveClock = (tsrMode ? tsr?.waveClock : nil) ?? simTime        // float on the waves that are drawn
        pot.step(dt: dt, move: move, jetOn: potUp, down: potDown, jump: potJumpRequest, faceDir: face, moon: moonNow, sun: sunWorld)
        potJumpRequest = false
        if pot.realm == .moon, let m = moonNow { stepMoonDust(dt, moon: m) } else if !moonDust.grains.isEmpty { moonDust.clear() }
        stepMoonRocks(dt, moon: moonNow)                              // Moon rocks he kicks, rolls, picks up (GameEngine+MoonRocks)
        // the jetpack's exhaust is steam: clear while hot, it condenses into a white cloud a metre or so below the
        // nozzles and drifts away (Earth only: in vacuum it just flashes off)
        if pot.jet > 0.05 && pot.realm == .earth && !pot.inWater {
            let fdt = Float(dt)
            let dn = -pot.up.float
            let v0 = pot.velocity.float
            for e in PotMesh.nozzleExits {
                let o4 = pot.basis * Vec4(e, 0)
                let ex = (pot.position + Vec3(o4.x, o4.y, o4.z).double).float + dn * 0.9
                particles.emit(.vapor, rate: Float(pot.jet) * 45, dt: fdt) { r in
                    let jit = Vec3(r.signed(), r.signed(), r.signed()) * 0.6
                    return Particle(pos: ex + jit * 0.15, vel: v0 * 0.5 + dn * (4 + 4 * r.unit()) + jit, age: 0,
                                    life: 1.0 + 0.8 * r.unit(), size0: 0.12, size1: 0.9 + 0.6 * r.unit(), kind: .vapor,
                                    rot: r.unit() * 6.28, seed: r.unit())
                }
            }
        }
        // his water hits: rings spreading on the sea (Ocean.metal), and a burst of spray when he jumps in
        let fdt = Float(dt)
        for (p, tm, k) in pot.splashes {
            potRipples.append((p, tm, k))
            if k > 0.7 {
                let c = p.float
                let n = pot.up.float
                particles.emit(.spray, rate: 70 / max(fdt, 1e-3), dt: fdt) { r in
                    let a = Vec3(r.signed(), 0, r.signed())
                    let side = simd_normalize(a - n * simd_dot(a, n) + Vec3(1e-3, 0, 0))
                    let vel = n * (2.5 + 3.5 * r.unit()) + side * (0.8 + 1.6 * r.unit())
                    return Particle(pos: c + side * (0.3 * r.unit()) + n * 0.1, vel: vel, age: 0, life: 0.8 + 0.6 * r.unit(),
                                    size0: 0.08, size1: 0.35 + 0.3 * r.unit(), kind: .spray, rot: r.unit() * 6.28, seed: r.unit())
                }
            }
        }
        pot.splashes.removeAll()
        // swimming or wading: a steady trail of rings behind him (a wake that spreads and fades), and a gentle ring
        // now and then while he floats still and paddles
        if pot.inWater {
            let vH = pot.velocity - pot.up * simd_dot(pot.velocity, pot.up)
            let sp = simd_length(vH)
            let gap = sp > 0.3 ? max(0.12, 0.32 - sp * 0.06) : 1.4
            if pot.time - potWakeTime > gap {
                potWakeTime = pot.time
                potRipples.append((pot.position, pot.time, sp > 0.3 ? min(0.25 + sp / 3.0, 0.8) : 0.18))
            }
        }
        potRipples.removeAll { pot.time - $0.1 > 7 || pot.time < $0.1 }
        if potRipples.count > 12 { potRipples.removeFirst(potRipples.count - 12) }
        PotWalker.bayHeight = builder.bayHeight
        recordFootfalls(moon: moonNow)
    }

    /// The Moon under Pot: the jetpack's exhaust blasts regolith out sideways in fast, flat sheets (no air, so the
    /// grains fly straight out and drop) and scours a shallow dish under him, deeper the longer and lower he hovers.
    /// Reads only pot.jet and his position (nothing in his rig changes).
    func stepMoonDust(_ dt: Double, moon m: DVec3) {
        moonDust.update(dt: dt)
        guard pot.jet > 0.05 else { moonBlastAcc = 0; return }
        let fr = MoonTerrain.frame(moon: m, earth: GameEngine.earthCentreWorld)
        let local = fr.toBody(pot.position - m)
        let r = simd_length(local)
        guard r > 1 else { return }
        let dirL = local / r
        let ground = MoonTerrain.supportRadius(local)
        let h = r - ground
        let reach = 7.0                                            // the plume stops moving dust ~7 m up
        guard h < reach else { moonBlastAcc = 0; return }
        let k = pot.jet * (1 - max(h, 0) / reach) * (1 - max(h, 0) / reach)
        let gp = dirL * ground
        moonBlastAcc += (40 + 260 * k) * dt
        let n = Int(moonBlastAcc)
        moonBlastAcc -= Double(n)
        if n > 0 { moonDust.kick(at: gp, up: dirL, forward: .zero, strength: 1.5 + 4.5 * k, count: n, flat: true) }
        if k > 0.25 && pot.time - moonBlastTime > 0.25 {
            moonBlastTime = pot.time
            let ref: DVec3 = abs(dirL.y) < 0.9 ? DVec3(0, 1, 0) : DVec3(1, 0, 0)
            let t = simd_normalize(simd_cross(dirL, ref))
            // a real little crater: a few cm at once, up to ~30 cm the longer and lower he hovers (it was capped at
            // 5 cm over a 1 m dish and grew by mm, too faint to see)
            if let i = potPrints.lastIndex(where: { $0.moon && $0.kind == 4 && simd_length($0.pos - gp) < 0.8 }) {
                potPrints[i].depth = min(potPrints[i].depth + Float(0.03 * k), 0.3)
            } else {
                potPrints.append(PotPrint(pos: gp, fwd: t, up: dirL, side: 1, born: pot.time, life: 1e9, kind: 4,
                                          depth: Float(0.04 * k), seed: Double(potPrints.count % 97) * 0.618, moon: true))
            }
        }
    }

    /// His boots in the ground: prints that stay in dry sand (and for good on the Moon), wash out in the swash and
    /// under water; every step on the Earth also bends the grass down for a while (Grass.metal trample).
    private func recordFootfalls(moon: DVec3?) {
        defer { pot.footfalls.removeAll() }
        let ec = GameEngine.earthCentreWorld
        for (p, hd, side, hard) in pot.footfalls {
            var pr = PotPrint(pos: p, fwd: hd, up: pot.up, side: side, born: pot.time, life: 1e9, kind: 1,
                              depth: Float(0.018 * hard), seed: Double(potPrints.count % 97) * 0.618, moon: false)
            if pot.realm == .moon, let m = moon {
                let fr = MoonTerrain.frame(moon: m, earth: ec)
                let mR = CelestialBody.moon.radius
                let local = fr.toBody(p - m)
                let r0 = simd_length(local)
                if r0 - MoonTerrain.supportRadius(local) > 0.08 { continue }        // on a boulder top: hard rock
                let dirL = local / max(r0, 1)
                // the ground's own slope under the print (crater walls), from the same support function
                var t = simd_cross(dirL, abs(dirL.y) < 0.9 ? DVec3(0, 1, 0) : DVec3(1, 0, 0))
                t = simd_normalize(t)
                let b = simd_cross(dirL, t)
                let e = 0.35 / mR
                func at(_ d: DVec3) -> DVec3 { let u = simd_normalize(d); return u * MoonTerrain.supportRadius(u * mR) }
                let p0 = at(dirL), pt = at(dirL + t * e), pb = at(dirL + b * e)
                var nl = simd_normalize(simd_cross(pt - p0, pb - p0))
                if simd_dot(nl, dirL) < 0 { nl = -nl }
                let hdL = fr.toBody(hd)
                pr.pos = local
                pr.up = nl
                pr.fwd = simd_normalize(hdL - nl * simd_dot(hdL, nl))
                pr.moon = true
                pr.depth = Float(0.02 * hard)
                // near the poles, in crater floors the Sun never reaches, water ice lies a few cm down: the print
                // breaks the grey crust and shows white frost (kind 3); everywhere else it is darker compacted grey
                let latS = abs(dirL.y)
                if latS > 0.9962 || (latS > 0.9848 && simd_length(p0) - mR < -120) { pr.kind = 3 }
                // every step kicks a spray of fine powder that flies clean arcs and drops (no air to hold it up):
                // a walk scuffs up a puff, a run throws big sprays off every footfall
                let vL = fr.toBody(pot.velocity)
                let run = min(simd_length(vL - nl * simd_dot(vL, nl)) / 3.0, 1.6)
                moonDust.kick(at: p0, up: nl, forward: pr.fwd * (0.7 + 0.5 * run), strength: 0.5 + 0.35 * hard + 0.45 * run,
                              count: Int(14 + 10 * hard + 55 * run))
            } else if pot.realm == .earth {
                potSteps.append((p, pot.time))
                let n = simd_normalize(p - ec)
                let nf = SIMD3<Float>(Float(n.x), Float(n.y), Float(n.z))
                let h = Double(PlanetSurface.height(nf))
                if simd_length(p - ec) - (PlanetSurface.radius + h) > 0.06 { continue }   // on a deck, slab, stair
                let pl = p - LaunchPadSite.center
                if LaunchPadLayout.onApron(Float(pl.x), Float(pl.z)) { continue }
                // sand where the terrain shader paints it (Terrain.metal `sandy`): the pad's dunes and beach, and the
                // strip along every other coast
                let padW = Double(PlanetSurface.padWeight(nf))
                let xd = (0.45 * n.x + 0.893 * n.z) * PlanetSurface.radius
                let sandy = padW > 0.5 ? smoothstepd(214, 232, xd) : 1 - smoothstepd(1.5, 6, h)
                if sandy < 0.3 { continue }
                let nrm = PlanetSurface.groundNormal(n, spacing: 0.4)
                pr.up = nrm
                pr.fwd = simd_normalize(hd - nrm * simd_dot(hd, nrm))
                if pot.inWater {
                    pr.kind = 2; pr.depth = Float(0.01 * hard); pr.life = 8                  // under the waves
                } else if h < 0.9 {
                    pr.kind = 2; pr.depth = Float(0.012 * hard)
                    pr.life = h < 0.55 ? 14 : 900                                            // the swash wipes them
                } else {
                    pr.kind = 0; pr.depth = Float(0.022 * hard); pr.life = 1800
                    if pot.stride > 0.8 || hard > 1.1 {
                        // running (or landing) in dry sand kicks a spray of it up behind the boot, more the faster he
                        // goes, and leaves a low puff that hangs and drifts for a moment
                        let c = (p + nrm * 0.03).float, back = (-hd).float, upF = nrm.float
                        let k = Float(min(max(pot.stride - 0.6, 0.3), 1.6) * hard)
                        particles.emit(.dust, rate: 1500 * k, dt: 0.01) { r in
                            let jit = Vec3(r.signed(), r.signed(), r.signed())
                            let vel = back * (0.9 + 1.8 * r.unit()) + upF * (1.0 + 1.4 * r.unit()) + jit * 0.5
                            return Particle(pos: c + jit * 0.06, vel: vel, age: 0, life: 0.7 + 0.6 * r.unit(),
                                            size0: 0.05, size1: 0.3 + 0.25 * r.unit(), kind: .dust, rot: r.unit() * 6.28, seed: r.unit())
                        }
                        particles.emit(.dust, rate: 500 * k, dt: 0.01) { r in
                            let jit = Vec3(r.signed(), r.signed() * 0.3, r.signed())
                            let vel = back * (0.2 + 0.4 * r.unit()) + upF * (0.15 + 0.25 * r.unit()) + jit * 0.35
                            return Particle(pos: c + jit * 0.12, vel: vel, age: 0, life: 1.4 + 1.0 * r.unit(),
                                            size0: 0.15, size1: 0.7 + 0.4 * r.unit(), kind: .dust, rot: r.unit() * 6.28, seed: r.unit())
                        }
                    }
                }
                pr.depth *= Float(0.4 + 0.6 * sandy)
            } else {
                continue
            }
            potPrints.append(pr)
        }
        potPrints.removeAll { pot.time - $0.born > $0.life || pot.time < $0.born }
        if potPrints.count > 400 { potPrints.removeFirst(potPrints.count - 400) }
        potSteps.removeAll { pot.time - $0.1 > 40 || pot.time < $0.1 }
        if potSteps.count > 24 { potSteps.removeFirst(potSteps.count - 24) }
    }

    /// Frame output: Pot's parts (camera-relative), shadows around him on the ground, no flight overlays.
    func exploreFrame(into f: inout FrameState, cam: DVec3) {
        guard explore != nil else { return }
        let base = float4x4(translation: (pot.position - cam).float) * pot.basis
        let pp = pot.pose(firstPerson: potFirstPerson)
        f.potParts = pp.parts.map { ($0.0, base * $0.1) }
        f.potBones = pp.bones
        f.potThrill = Float(pot.skydive)
        if pot.realm == .moon, let m = lastMoonWorld, !moonDust.grains.isEmpty {
            f.crashSprites += moonDust.instances(cam: cam, moon: m, frame: MoonTerrain.frame(moon: m, earth: GameEngine.earthCentreWorld))
        }
        f.potRipples = potRipples.map { r in
            let rel = r.0 - cam
            return Vec4(Float(rel.x), Float(rel.z), Float(pot.time - r.1), Float(r.2))
        }
        f.potHelmet = Vec4(((pot.position + pot.up * 1.17 + pot.heading * 0.03) - cam).float, pot.underwater ? 1 : 0)
        moonRockFrame(into: &f, cam: cam)
        // boot prints and rock marks near the camera (nearest 180), Moon prints carried round with its body frame
        let ecW = GameEngine.earthCentreWorld
        let mfr: MoonTerrain.Frame? = lastMoonWorld.map { MoonTerrain.frame(moon: $0, earth: ecW) }
        var near: [(Double, PrintInstance)] = []
        for pr in potPrints {
            let age = pot.time - pr.born
            var pw = pr.pos, fw = pr.fwd, upv = pr.up
            if pr.moon {
                guard let m = lastMoonWorld, let fr = mfr else { continue }
                pw = m + fr.toWorld(pr.pos); fw = fr.toWorld(pr.fwd); upv = fr.toWorld(pr.up)
            }
            let rel = pw - cam
            let d2 = simd_length_squared(rel)
            if d2 > 70 * 70 { continue }
            let fade = (1 - smoothstepd(pr.life * 0.6, pr.life, age)) * smoothstepd(0, 0.12, age)
            var inst = PrintInstance()
            inst.centre = Vec4(rel.float, Float(pr.side))
            inst.fwd = Vec4(fw.float, Float(fade))
            inst.up = Vec4(upv.float, pr.kind)
            inst.misc = Vec4(pr.depth, Float(pr.seed), pr.size.x, pr.size.y)
            near.append((d2, inst))
        }
        near.sort { $0.0 < $1.0 }
        f.potPrints = near.prefix(180).map { $0.1 }
        // trampled grass: where he stands, and his recent steps
        if pot.realm == .earth {
            var tr: [Vec4] = [Vec4(Float(pot.position.x), Float(pot.position.z), pot.onGround && !pot.inWater ? 1 : 0, 0.42)]
            for st in potSteps.suffix(11) { tr.append(Vec4(Float(st.0.x), Float(st.0.z), Float(pot.time - st.1), 1)) }
            f.potTrample = tr
        }
        // the jetpack's exhaust: two small rocket engines drawn by the same plume path as the real engines — slightly
        // under-expanded at sea level, so the shock diamonds stand in the jet; a wide faint fan in vacuum
        if pot.jet > 0.02 && !pot.inWater {
            let world = base * pp.body
            let ecD = GameEngine.earthCentreWorld
            let altE = simd_length(pot.position - ecD) - PlanetSurface.radius
            let atm = Atmosphere.sample(altitude: pot.realm == .earth ? max(altE, 0) : 1e6)
            let air = clampd((atm.density / 1.225).squareRoot(), 0, 1)
            let vac = 1 - min(air * 8, 1)
            for e in PotMesh.nozzleExits {
                let ex = world * Vec4(e, 1)
                let a4 = world * Vec4(0.08 * (e.x > 0 ? 1 : -1), -1, -0.06, 0)      // canted a little out and back
                let ax = simd_normalize(Vec3(a4.x, a4.y, a4.z))
                var p = PlumeInstance()
                p.plume.active = pot.jet
                p.plume.brightness = pot.jet
                p.plume.ambientPressure = atm.pressure
                p.plume.exitPressure = max(atm.pressure * 1.7, 8_000)       // a little under-expanded: crisp diamonds
                p.plume.exitMach = 2.6
                p.plume.jetMach = 2.8
                p.plume.jetRadius = 0.04
                p.plume.boundaryAngle = 0.12 + 0.6 * vac
                p.plume.shockSpacing = 0.22
                p.plume.diamondStrength = 0.95
                p.plume.vacuumness = vac
                p.plume.length = (1.1 + 2.5 * vac) * pot.jet
                p.plume.coreLength = 0.3
                p.plume.groundFactor = 0
                p.plume.impingementDistance = 100
                p.exit = Vec3(ex.x, ex.y, ex.z)
                p.axis = ax
                p.axisFar = ax
                p.impingement = p.exit + ax * 200
                p.exitRadiusPhysical = 0.035
                p.exitRadiusVisual = 0.035
                p.bellLength = 0.07
                p.throatRadius = 0.016
                p.prop = SIMD4<Float>(0, 0.45, 0, 0.08)                    // pale, steamy exhaust (white gas)
                f.plumes.append(p)
            }
        }
        // his helmet lamp lights the way in the dark: at night, under water, and on the Moon. Up there the Sun is always
        // counted at full strength (no air), so go by where the Sun is: full on the Moon's night side, and kept on
        // (a little dimmer) through the whole moonwalk, as real EVA lights are, so the ground and rocks show his beams
        var moonDark: Double = 0
        if pot.realm == .moon {
            let sunUp = simd_dot(pot.up, simd_normalize(f.sunDir))
            moonDark = max(0.7, 1 - smoothstepd(-0.05, 0.1, sunUp))
        }
        let dark = max(f.night, pot.underwater ? 1 : 0, moonDark)
        if dark > 0.2 {
            let lampAt = pot.position + pot.up * 1.35 + pot.heading * 0.75
            f.potLamp = Vec4((lampAt - cam).float, Float(2.2 * min(dark * 1.5, 1)))
            // the shoulder floodlights: a real spot light from his straps, aimed where his chest points (down a little),
            // so they swing with him as he leans, banks and turns
            let fc = pp.body * Vec4(PotGear.floodCentre, 1)
            let fa = pp.body * Vec4(PotGear.floodAim, 0)
            let bw = pot.basis * Vec4(fc.x, fc.y, fc.z, 0)
            let aw = pot.basis * Vec4(fa.x, fa.y, fa.z, 0)
            let at = pot.position + DVec3(Double(bw.x), Double(bw.y), Double(bw.z))
            f.potFlood = (Vec4((at - cam).float, Float(18 * min(dark * 1.5, 1))),
                          Vec4(simd_normalize(Vec3(aw.x, aw.y, aw.z)), cosf(35 * .pi / 180)))
        }
        pot.lightsOn = dark > 0.2
        if cabinVisit != nil { cabinLights(into: &f, cam: cam) }    // the cabin's own lights (GameEngine+Cabin)
        f.orbitLine = []
        f.orbitLineRanges = []
        f.steeringRings = []
        f.moonSurface = nil
        if pot.realm == .moon, let mc = lastMoonWorld {
            let fr = MoonTerrain.frame(moon: mc, earth: GameEngine.earthCentreWorld)
            f.moonSurface = MoonSurfaceFrame(centre: mc, frame: fr, focus: fr.toBody(pot.position - mc))
            let c = pot.position + pot.up * 0.8
            f.shadowCenter = c.float
            f.shadowCenterWorld = c
            f.shadowExtent = 22
            let p = pot.position - mc
            f.vehicleKey = SIMD4<Float>(Float((p.x * 40).rounded()), Float((p.y * 40).rounded()), Float((p.z * 40).rounded()),
                                        Float((pot.time * 30).rounded()))
        }
        if pot.realm == .earth {
            let c = pot.position + pot.up * 0.8
            f.shadowCenter = c.float
            f.shadowCenterWorld = c
            f.shadowExtent = 16
            let p = pot.position
            f.vehicleKey = SIMD4<Float>(Float((p.x * 40).rounded()), Float((p.y * 40).rounded()), Float((p.z * 40).rounded()),
                                        Float((pot.time * 30).rounded()))
        }
    }

    /// HUD line for the explore view (pushed at ~10 Hz).
    func exploreInfoText() -> String {
        if cabinVisit != nil { return cabinInfoText() }
        let ec = GameEngine.earthCentreWorld
        let p = pot.position
        switch pot.realm {
        case .earth:
            let alt = simd_length(p - ec) - PlanetSurface.surfaceRadius(simd_normalize(p - ec))
            if pot.underwater { return "UNDER WATER" }
            return alt < 2 ? "ON THE GROUND" : String(format: "%.0f M UP", alt)
        case .moon:
            if let m = moonWorld() {
                let alt = simd_length(p - m) - CelestialBody.moon.radius
                return alt < 2 ? "ON THE MOON" : String(format: "%.1f KM ABOVE THE MOON", alt / 1000)
            }
            return "THE MOON"
        case .space:
            let dS = simd_length(p - sunWorld)
            if dS < 1.0e10 { return String(format: "%.1f SUN RADII FROM THE SUN · SOLAR FILTER", dS / Renderer.sunRadius) }
            if let m = moonWorld(), simd_length(p - m) < simd_length(p - ec) * 0.5 {
                return String(format: "%.0f KM FROM THE MOON", (simd_length(p - m) - CelestialBody.moon.radius) / 1000)
            }
            return String(format: "%.0f KM ABOVE THE EARTH", (simd_length(p - ec) - OrbitFrames.earthRadius) / 1000)
        }
    }

    // MARK: time of day

    func setTimeOfDay(_ hours: Double) {
        var h = hours.truncatingRemainder(dividingBy: 24)
        if h < 0 { h += 24 }
        timeOfDay = h
        if abs(ui.timeOfDay - h) > 1e-6 { ui.timeOfDay = h }
        UserDefaults.standard.set(h, forKey: "timeOfDay")
    }

    /// Sky for this frame: the Sun from the time of day, the Moon (TSR scene), the key light, night. Day / night is
    /// the launch site's; once the camera is above the air (15–40 km) the Sun lights everything at full strength
    /// (night is then just the planet's dark side) and the eye's night adaptation no longer applies.
    func applySky(into f: inout FrameState, cam: DVec3) {
        let sunD = SkyClock.sunDirection(hours: timeOfDay)
        var moonDir: DVec3? = nil
        if let mw = (explore != nil ? lastMoonWorld : nil) ?? moonWorld() {
            // exploring: the Moon exactly where Pot's last step had it (render interpolation shifts the sim clock, and
            // in the Earth-fixed render frame the Moon sweeps ~28 km/s — Pot would end up inside it)
            f.moonCentre = mw
            moonDir = simd_normalize(mw - LaunchPadSite.center)
        }
        var key = SkyClock.keyLight(sun: sunD, moon: moonDir)
        let camAlt = simd_length(cam - GameEngine.earthCentreWorld) - OrbitFrames.earthRadius
        let space = smoothstepd(15_000, 40_000, camAlt)
        if space > 0 {
            if space > 0.5 { key.direction = sunD }
            key.intensity = key.intensity + (4.6 * 1.1 - key.intensity) * space
            key.color = key.color + (SIMD3<Double>(1.0, 0.97, 0.93) - key.color) * space
            key.night *= 1 - space
        }
        f.sunDir = sunD
        f.keyLightDir = key.direction
        f.keyLightIntensity = key.intensity
        f.keyLightColor = key.color
        f.night = key.night
    }
}
