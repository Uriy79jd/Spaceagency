// Pot.swift — Pot, the explorer: a space turtle native to the planet who walks upright on two legs in a pressure
// suit with a jetpack built into his shell. Third-person / first-person walking on the round Earth's real surface
// (PlanetSurface, the same height function as the terrain mesh), solid against the launch site (tower columns,
// elevator shaft, pad mount, flame trench, the rocket), able to climb the tower's real switchback stairs to the top
// (LaunchTowerMesh: a flight every half level), wade and walk on the sea floor, jump and fly with the jetpack.
// Walk / run gait, arm swing, idle breathing, blinking, looking around. Positions are world DOUBLES (floating origin).
// Depends on: PlanetSurface, GameEngine.earthCentreWorld, LaunchPadSite / LaunchPadLayout / LaunchTowerMesh /
// LaunchMount / StackAssembly (site geometry), ImpingementSurface (pad collision boxes), MathUtil.

import Foundation
import simd

/// A solid the explorer collides with, in the pad frame (metres relative to LaunchPadSite.center, y up).
enum PotSolid {
    case box(lo: DVec3, hi: DVec3)
    case cylinder(x: Double, z: Double, radius: Double, y0: Double, y1: Double)
}

final class PotWalker {
    // state
    var placed = false
    var position = DVec3.zero           // world, between the feet
    var velocity = DVec3.zero           // world m/s
    var heading = DVec3(0, 0, -1)       // unit, tangent to the ground: the way Pot faces
    var up = DVec3(0, 1, 0)             // local vertical (radial from the Earth's centre)
    var onGround = true
    var underwater = false              // his head under the sea surface (camera / underwater effects)
    var inWater = false                 // standing, wading or floating in the sea
    var swim = 0.0                      // smoothed 0 walking … 1 swimming (pose)
    var jumpHeld = false                // Jump held (swims up)
    var lastWake = 0.0
    /// Water hits for the ripples on the sea (world point, Pot time, strength 0…1): read and cleared by the engine.
    var splashes: [(DVec3, Double, Double)] = []
    /// Footfalls since the engine last looked (world point under the planted boot, boot heading, side −1 / +1, how
    /// hard: 1 a step, 1.6 a landing): boot prints and trampled grass. Read and cleared by the engine.
    var footfalls: [(DVec3, DVec3, Double, Double)] = []
    /// The wave clock the drawn sea runs on (FrameState.oceanTime), so he floats on the waves that are drawn.
    static var waveClock = 0.0
    var gait = 0.0                      // walk-cycle phase (rad)
    var stride = 0.0                    // smoothed 0 idle … 1 walk … 2 run
    var jet = 0.0                       // smoothed jetpack throttle (flames)
    var blink = 0.0                     // 0 eyes open … 1 shut
    var nextBlink = 2.5
    var blinkT = -1.0
    var time = 0.0
    var headYaw = 0.0                   // idle glances (rad)
    var air = 0.0                       // seconds off the ground (legs tuck while falling)
    // flight and free-fall posture (smoothed): spread-arm skydive while falling fast without thrust, the jetpack
    // flight lean (more speed, more lean), banking into turns
    var skydive = 0.0
    /// Holding Down in the air: a power dive. He tips head-first and the jetpack drives him down harder the longer
    /// Down is held (diveHeld seconds), far faster than falling; just above the ground he flips feet-first and brakes.
    var dive = 0.0                      // smoothed 0 … 1 head-first dive pose
    var diveHeld = 0.0                  // seconds Down has been held in the air
    var diveFlare = false               // braking for the landing at the end of a dive
    var lastImpact = 0.0                // speed (m/s) he hit the ground at, for the landing dust
    var flyLean = 0.0
    var bank = 0.0
    var lastAGL = 0.0                   // height above the ground under him (m), from the last step
    // sun visor: tap the helmet and he lowers it over his face with both hands (tap again: lifts it)
    var visorDown = false
    var visorT = 1.0                    // 0 … 1 through the hand-and-visor move (1 = still)
    var visorFrom = PotGear.visorUpAngle, visorTo = PotGear.visorUpAngle
    /// His suit lights (helmet EVA lights and shoulder floodlights) are on: set by the engine at night / under water.
    var lightsOn = false
    /// Hands on something (GameEngine+MoonRocks: rolling a boulder, picking up or carrying a rock): both hands reach for
    /// these points in his own frame (x right, y up, z forward, feet at the origin), blended in by handBlend.
    var handBlend = 0.0
    var handL = Vec3(-0.15, 0.85, 0.4), handR = Vec3(0.15, 0.85, 0.4)
    var crouch = 0.0                    // 0 standing … 1 crouched down to the ground (picking a rock up)
    var pushLean = 0.0                  // 0 … 1 leaning into a rock he rolls

    static let radius = 0.30
    static let height = 1.44                // to the top of his helmet bubble
    static let stepUp = 0.5
    static let walkSpeed = 1.5
    static let runSpeed = 4.8
    static let flySpeed = 16.0
    static let gravity = 9.81

    /// The beach seaward of the pad: a point on the sand ~4 m above the waterline (searched along the coast direction
    /// on the real terrain function), and the way to the sea.
    static func beachPoint() -> (feet: DVec3, seaward: DVec3) {
        let ec = GameEngine.earthCentreWorld
        let dir = simd_normalize(DVec3(0.45, 0, 0.893))          // PlanetSurface's beach direction (pad frame x, z)
        // from past the dunes (the pad plane, ~5 cm under the datum, is not sea) out to the first real water
        var lastLand = 240.0
        var d = 240.0
        while d < 40_000 {
            let p = LaunchPadSite.center + dir * d
            if PlanetSurface.isOcean(simd_normalize(p - ec)) { break }
            lastLand = d
            d += 1
        }
        let feet = LaunchPadSite.center + dir * max(lastLand - 4, 0)
        return (feet, dir)
    }

    /// Start: on the sand flats between the pad and the dunes, facing the tower and the rocket.
    static var startPoint: DVec3 { LaunchPadSite.center + DVec3(55, 0, 150) }

    // MARK: site geometry (pad frame)

    /// Solid obstacles: the four tower legs, the elevator shaft, the rocket on the mount, the tank-farm tanks, and the
    /// pad's collision boxes (trench walls, plinth, deflector).
    static let solids: [PotSolid] = {
        var s: [PotSolid] = []
        let zc = Double(LaunchPadLayout.towerCenter.y)
        let half = Double(LaunchPadLayout.towerHalf)
        let cw = Double(LaunchTowerMesh.columnWidth) * 0.5
        let top = Double(LaunchPadLayout.towerTop)
        for (sx, sz) in [(-1.0, -1.0), (1.0, -1.0), (1.0, 1.0), (-1.0, 1.0)] {
            s.append(.box(lo: DVec3(sx * half - cw, 0, zc + sz * half - cw), hi: DVec3(sx * half + cw, top + 12, zc + sz * half + cw)))
        }
        s.append(.box(lo: DVec3(1.2, 0.35, zc - 1.4), hi: DVec3(3.6, top, zc + 1.4)))          // elevator shaft
        // the vehicle standing on the launch mount (booster + ship), and the mount's ring table under it
        let seat = LaunchMount.seatHeight
        let stackTop = seat + StackAssembly.boosterTop + StackAssembly.upperTop + StackAssembly.adapterHeight
        s.append(.cylinder(x: 0, z: 0, radius: StackAssembly.radius + 0.05, y0: seat, y1: stackTop))
        s.append(.cylinder(x: 0, z: 0, radius: StackAssembly.radius + 1.6, y0: seat - 2.5, y1: seat))
        return s
    }()

    /// Pad collision boxes (Engine/GameEngine+PadSequence padImpingementSurfaces), pad frame. Filled on first use.
    static var padBoxes: [PotSolid] = []
    static var trench: (lo: DVec3, hi: DVec3)? = nil
    /// Everything static he collides with (tower, mount, pad boxes, the site structures: PotColliders.swift).
    static var allSolids: [PotSolid] = solids + siteSolids

    static func setPadSurfaces(_ surfaces: [ImpingementSurface]) {
        padBoxes = []
        trench = nil
        let c = LaunchPadSite.center
        for sf in surfaces {
            switch sf {
            case let .box(center, h):
                padBoxes.append(.box(lo: center - h - c, hi: center + h - c))
            case let .groundWithTrench(center, h):
                let lo = center - DVec3(abs(h.x), abs(h.y), abs(h.z)) - c
                let hi = center + DVec3(abs(h.x), abs(h.y), abs(h.z)) - c
                trench = (lo, hi)
            default:
                break
            }
        }
        allSolids = solids + padBoxes + siteSolids
    }

    /// Walkable surfaces of the tower stairs (pad frame): the highest stair / landing surface at (x, z) that is at or
    /// below `maxY`, or nil. Same layout as LaunchTowerMesh.buildStairsAndElevator.
    static func stairSupport(x: Double, z: Double, maxY: Double) -> Double? {
        let zc = Double(LaunchPadLayout.towerCenter.y)
        let half = Double(LaunchPadLayout.towerHalf)
        let xA0 = -half + 0.45, xA1 = -2.45, xB0 = -2.35, xB1 = -0.6
        guard x >= xA0 - 0.2, x <= xB1 + 0.2 else { return nil }
        let zN = zc - half + 0.3, zS = zc + half - 0.2
        let zRunN = zc - 2.6, zRunS = zc + 2.6
        guard z >= zN - 0.2, z <= zS + 0.2 else { return nil }
        let bays = LaunchTowerMesh.bays
        let base = Double(LaunchTowerMesh.base)
        let top = Double(LaunchPadLayout.towerTop)
        func level(_ k: Int) -> Double { base + (top - base) * Double(k) / Double(bays) }
        var best: Double? = nil
        func consider(_ y: Double) { if y <= maxY, best == nil || y > best! { best = y } }
        let inRun = z >= zRunN && z <= zRunS
        let tRun = (z - zRunN) / (zRunS - zRunN)
        for k in 0...bays {
            let y0 = level(k)
            let yN = k == 0 ? base : y0
            if z < zRunN { consider(yN) }                                 // north landing (level k)
            if k == bays { break }
            let y1 = level(k + 1)
            let ym = y0 + (y1 - y0) * 0.5
            if z > zRunS { consider(ym) }                                 // south landing (half level)
            if inRun {
                if x <= (xA1 + xB0) * 0.5 { consider(yN + (ym - yN) * tRun) }     // flight A: north → south, up
                else { consider(ym + (y1 - ym) * (1 - tRun)) }                     // flight B: south → north, up
            }
        }
        return best
    }

    /// Ground under a world point (radius from the Earth's centre): terrain or sea floor, the pad deck and boxes, the
    /// tower foundation and stairs, the top of the rocket — the highest surface not more than a step above the feet.
    func supportRadius(_ p: DVec3, ec: DVec3, feetR: Double) -> Double {
        let rel = p - ec
        let r = simd_length(rel)
        let n = rel / max(r, 1)
        var best = PlanetSurface.surfaceRadius(n)
        // rocks (Rocks.metal / PotColliders.earthRocks): he stands on any stone whose surface under him is no higher
        // than a step above his feet (a boulder's top too, landing on it from above); taller faces stop him
        // (resolveSolids). Rocks never lie on the pad plane, so this never meets the pad structures below.
        let ground = best
        let feetAGL = feetR - ground
        for rk in feetAGL < 12 ? PotWalker.earthRocks(near: p) : [] {
            let dx = p.x - rk.x, dz = p.z - rk.y
            let top = PotWalker.rockProfile(rk, d2: dx * dx + dz * dz)
            if top > 0 && top <= feetAGL + PotWalker.stepUp { best = max(best, ground + top) }
        }
        let pl = p - LaunchPadSite.center
        guard pl.x * pl.x + pl.z * pl.z < 720 * 720 else { return best }
        // near the pad the ground is the flat deck plane (y = 0) with the flame trench cut out of it
        let feetY = pl.y + (feetR - r)
        let maxY = feetY + PotWalker.stepUp
        func radius(atY y: Double) -> Double {
            let q = DVec3(p.x, LaunchPadSite.center.y + y, p.z) - ec
            return simd_length(q)
        }
        if let t = PotWalker.trench, pl.x > t.lo.x, pl.x < t.hi.x, pl.z > t.lo.z, pl.z < t.hi.z {
            best = min(best, radius(atY: t.lo.y))
        }
        var y: Double? = nil
        func consider(_ v: Double) { if v <= maxY, y == nil || v > y! { y = v } }
        for s in PotWalker.allSolids + PotWalker.baySolids() {
            switch s {
            case let .box(lo, hi):
                if pl.x >= lo.x && pl.x <= hi.x && pl.z >= lo.z && pl.z <= hi.z { consider(hi.y) }
            case let .cylinder(cx, cz, rad, _, y1):
                let dx = pl.x - cx, dz = pl.z - cz
                if dx * dx + dz * dz <= rad * rad { consider(y1) }
            }
        }
        // tower foundation slab
        let zc = Double(LaunchPadLayout.towerCenter.y)
        if abs(pl.x) <= 8.5 && abs(pl.z - zc) <= 8.5 { consider(0.35) }
        if let sy = PotWalker.stairSupport(x: pl.x, z: pl.z, maxY: maxY) { consider(sy) }
        if let yy = y { best = max(best, radius(atY: yy)) }
        return best
    }

    /// Push Pot's body (a vertical capsule of radius `radius` from a step above the feet to the head) out of the
    /// solids, in the pad frame's horizontal plane.
    func resolveSolids(_ p: inout DVec3, feetY: Double) {
        let R = PotWalker.radius
        // tree trunks (wherever trees grow): below the crown he bumps into the trunk
        let ec = GameEngine.earthCentreWorld
        let n0 = simd_normalize(p - ec)
        let agl = simd_length(p - ec) - PlanetSurface.surfaceRadius(n0)
        for t in PotWalker.treeTrunks(near: p) where agl < t.w * 0.8 {
            let dx = p.x - t.x, dz = p.z - t.y
            let d = (dx * dx + dz * dz).squareRoot()
            let minD = t.z + R
            if d < minD {
                if d > 1e-6 { p.x = t.x + dx / d * minD; p.z = t.y + dz / d * minD } else { p.x = t.x + minD }
            }
        }
        // rocks: a crest higher than a step above his feet is a wall — he stops against the boulder (jump or jet on top)
        for rk in agl < 12 ? PotWalker.earthRocks(near: p) : [] where rk.w > agl + PotWalker.stepUp {
            let dx = p.x - rk.x, dz = p.z - rk.y
            let d = (dx * dx + dz * dz).squareRoot()
            let minD = rk.z * 0.85 + R
            if d < minD {
                if d > 1e-6 { p.x = rk.x + dx / d * minD; p.z = rk.y + dz / d * minD } else { p.x = rk.x + minD }
            }
        }
        var pl = p - LaunchPadSite.center
        guard pl.x * pl.x + pl.z * pl.z < 720 * 720 else { return }
        let y0 = feetY + PotWalker.stepUp, y1 = feetY + PotWalker.height
        let near = (PotWalker.allSolids + PotWalker.baySolids()).filter { s in
            switch s {
            case let .box(lo, hi):
                return pl.x > lo.x - 3 && pl.x < hi.x + 3 && pl.z > lo.z - 3 && pl.z < hi.z + 3
            case let .cylinder(cx, cz, rad, _, _):
                return abs(pl.x - cx) < rad + 3 && abs(pl.z - cz) < rad + 3
            }
        }
        for _ in 0..<2 {
            for s in near {
                switch s {
                case let .box(lo, hi):
                    guard y1 > lo.y && y0 < hi.y else { continue }
                    let cx = min(max(pl.x, lo.x), hi.x), cz = min(max(pl.z, lo.z), hi.z)
                    var dx = pl.x - cx, dz = pl.z - cz
                    let d2 = dx * dx + dz * dz
                    if d2 >= R * R { continue }
                    if d2 > 1e-10 {
                        let d = d2.squareRoot()
                        pl.x += dx / d * (R - d); pl.z += dz / d * (R - d)
                    } else {
                        // centre inside the box: leave by the nearest face
                        let ex = [pl.x - lo.x, hi.x - pl.x, pl.z - lo.z, hi.z - pl.z]
                        let m = ex.min() ?? 0
                        dx = 0; dz = 0
                        if m == ex[0] { pl.x = lo.x - R } else if m == ex[1] { pl.x = hi.x + R }
                        else if m == ex[2] { pl.z = lo.z - R } else { pl.z = hi.z + R }
                    }
                case let .cylinder(cx, cz, rad, cy0, cy1):
                    guard y1 > cy0 && y0 < cy1 else { continue }
                    let dx = pl.x - cx, dz = pl.z - cz
                    let d = (dx * dx + dz * dz).squareRoot()
                    let minD = rad + R
                    if d < minD {
                        let k = d > 1e-6 ? minD / d : 0
                        if d > 1e-6 { pl.x = cx + dx * k; pl.z = cz + dz * k } else { pl.x = cx + minD }
                    }
                }
            }
        }
        p = LaunchPadSite.center + pl
    }

    // MARK: stepping

    func reset(at p: DVec3) {
        let ec = GameEngine.earthCentreWorld
        let n = simd_normalize(p - ec)
        position = ec + n * supportRadius(ec + n * (PlanetSurface.surfaceRadius(n) + 0.2), ec: ec, feetR: PlanetSurface.surfaceRadius(n) + 0.2)
        up = n
        velocity = .zero
        // face the tower / rocket
        let toPad = LaunchPadSite.center + DVec3(0, 0, -10) - position
        let h = toPad - n * simd_dot(toPad, n)
        heading = simd_length(h) > 1e-3 ? simd_normalize(h) : DVec3(0, 0, -1)
        onGround = true
        placed = true
    }

    /// Where Pot is: on / near the Earth (within 30 km: gravity, air, the site), on / near the Moon (within 20 km:
    /// lunar gravity, walk on its surface), or floating in space (no gravity; the jetpack moves him).
    enum Realm { case earth, moon, space }
    var realm: Realm = .earth

    /// One step. `move` = desired horizontal direction × stick magnitude (world), `up` / `down` = jetpack buttons
    /// held (on the ground `jump` jumps), `faceDir` = keep facing this way (first person) instead of the motion.
    /// `moon` = the Moon's centre (world) now; `sun` = the Sun's centre (world).
    func step(dt: Double, move: DVec3, jetOn: Bool, down: Bool, jump: Bool, faceDir: DVec3?, moon: DVec3?, sun: DVec3) {
        time += dt
        let ec = GameEngine.earthCentreWorld
        let altE = simd_length(position - ec) - PlanetSurface.radius
        let mR = CelestialBody.moon.radius
        let altM: Double = moon.map { simd_length(position - $0) - mR } ?? .infinity
        realm = altE < 30_000 ? .earth : (altM < 20_000 ? .moon : .space)
        // reference body (radial "up", ground) and the free-flight speed: faster the farther from any surface
        var centre = ec
        if realm == .moon, let m = moon { centre = m }
        if realm == .space {
            if let m = moon, altM < altE { centre = m }
            else if altE > 5.0e9 { centre = sun }
        }
        let farUp = simd_length(position - centre) > 1 ? simd_normalize(position - centre) : up
        if realm == .space {
            // floating: stay upright as placed; closing in on a body, turn feet-first toward it for the landing
            let bodyR: Double = altE > 5.0e9 ? Renderer.sunRadius : ((moon != nil && altM < altE) ? mR : PlanetSurface.radius)
            let bodyAlt = simd_length(position - centre) - bodyR
            let close = 1 - smoothstepd(0.3 * bodyR, 2.0 * bodyR, bodyAlt)
            up = simd_normalize(up + (farUp - up) * min(1, dt * 1.5 * close))
        } else {
            up = farUp
        }
        let alt: Double = min(altE, altM, simd_length(position - sun) - Renderer.sunRadius)
        // water: over the sea the suit is buoyant — Pot floats with his chest out and bobs with the waves; holding Down
        // swims him under, Jump / Jet swims him up; where his boots reach the bottom he wades
        let seaR = PlanetSurface.radius
        // the sea only where the sea is (PlanetSurface.isOcean: below −0.1 m) — the pad plane sits 5 cm under the datum
        // and the flame trench is a hole in a deck, neither is water
        let overSea = realm == .earth && PlanetSurface.isOcean(up)
        var surfR = seaR
        if overSea { surfR += PlanetSurface.waveHeight(world: position, time: PotWalker.waveClock) }
        let immersion: Double = overSea ? surfR - simd_length(position - ec) : -1     // feet below the water surface (m)
        let wasInWater = inWater
        inWater = immersion > 0.12
        underwater = inWater && immersion > 1.25                                      // head under: camera effects
        let sub = min(max(immersion / 1.3, 0), 1)                                    // share of him under water
        if inWater && !wasInWater && simd_dot(velocity, up) < -1.5 { splashes.append((position, time, 1.0)) }   // jumped in
        let mag = min(simd_length(move), 1)
        let flying = realm == .space || (!onGround && !inWater && (jetOn || jet > 0.2))
        let boost = 16 + 0.25 * max(alt - 200, 0)
        var target: Double = mag < 0.85 ? PotWalker.walkSpeed * min(mag / 0.6, 1) * 1.15 : PotWalker.runSpeed
        if realm == .moon && onGround { target *= 0.8 }
        if flying { target = boost * mag }
        if inWater { target = onGround ? target * (1 - 0.6 * sub) : 1.35 * mag }       // wading … swimming
        let dir: DVec3 = mag > 1e-3 ? move / max(simd_length(move), 1e-6) : .zero
        let want = dir * target
        var vH = velocity - up * simd_dot(velocity, up)
        var vV = simd_dot(velocity, up)
        let accel: Double = inWater ? (onGround ? 4 : 2.2) : (onGround ? (realm == .moon ? 5 : 11) : (flying ? 3 : 1.2))
        vH += (want - vH) * min(1, accel * dt)
        // gravity: the Earth (and its air), the Moon, or none; the jetpack lifts at ~1.45 g on the Earth
        var g: Double = 0
        if realm == .earth { g = PotWalker.gravity }
        if realm == .moon { g = 1.62 * pow(mR / max(mR + altM, mR), 2) }
        let vMaxUp: Double = realm == .space ? boost : max(9, 0.2 * alt)
        if realm == .space {
            // free flight: up / down thrust along the local vertical, a gentle stabiliser stops the drift
            let thrust: Double = (jetOn ? 1 : 0) - (down ? 1 : 0)
            vV += (thrust * boost - vV) * min(1, dt * 3)
            if thrust == 0 { vV *= exp(-dt * 1.5) }
        } else if inWater {
            // buoyancy against gravity: he settles where ~73 % of him is under (chest out); swimming strokes push him
            // down or up; the water damps everything
            var acc = g * (sub / 0.73 - 1)
            if down { acc -= 7.5 }
            if (jetOn || jumpHeld) && immersion > 0.9 { acc += 7.5 }
            vV += acc * dt
            vV *= exp(-dt * (0.6 + 2.4 * sub))
            vH *= exp(-dt * 0.9 * sub)
            // a little wake as he moves through the water at the surface
            if simd_length(vH) > 0.4 && immersion < 1.6 && time - lastWake > 0.35 {
                lastWake = time
                splashes.append((position, time, min(simd_length(vH) / 2.5, 0.6)))
            }
        } else {
            if jetOn {
                vV += (max(g, 1.62) * 1.45 + (realm == .earth ? 0 : 1.5)) * dt - g * dt
                // coming down, the pack brakes hard (a retro burn): a fall from a few hundred metres can be stopped
                // before the ground instead of hitting it at full speed
                if vV < 0 { vV = min(vV + 7 * dt, 0) }
                vV = min(vV, vMaxUp)
            } else if down && !onGround {
                // power dive: the jetpack pushes him down on top of gravity, building up while Down is held
                // (Earth: 1 g at once, up to 2.6 g after ~1.5 s; the Moon: 4 … 10 m/s²)
                diveHeld += dt
                let build = min(diveHeld / 1.5, 1)
                let push: Double = realm == .earth ? (9.8 + 15.7 * build) : (4 + 6 * build)
                // just above the ground he flips feet-first and brakes to a hard, safe landing (~9 m/s) instead of
                // stopping dead from 150 m/s
                let vDown = max(-vV, 0)
                let brake: Double = realm == .earth ? 60 : 18
                diveFlare = vDown > 9 && lastAGL < vDown * vDown / (2 * brake) + 2 + vDown * dt
                if diveFlare {
                    vV = min(vV + brake * dt, -9)
                } else {
                    vV -= (g + push) * dt
                    if realm != .earth { vV = max(vV, -70) }            // no air on the Moon to cap it
                }
            } else {
                vV -= g * dt
            }
            if realm == .earth {
                // air drag (terminal velocity ~55 m/s for a person; much higher in thin air up high)
                let rho = exp(-max(altE, 0) / 8500)
                let sp = simd_length(vH + up * vV)
                // in the skydive (no thrust) he streamlines into a steep dive: terminal speed ~88 m/s at sea level
                // instead of ~55, and far faster up high where the air is thin
                // head-first in a power dive he is narrower still: ~150 m/s at sea level with the pack pushing
                let k = (0.0032 - 0.00193 * max(skydive, dive) - 0.0006 * dive) * rho * sp * dt
                vV /= 1 + k; vH /= 1 + k
            }
        }
        if jump && onGround && realm != .space { vV = inWater ? 2.0 : (realm == .moon ? 3.2 : 4.4); onGround = false }
        swim += ((inWater && !onGround ? 1 : 0) - swim) * min(1, dt * 4)
        let diving = down && !jetOn && !onGround && !inWater && realm != .space
        if !diving { diveHeld = 0; diveFlare = false }
        let jetDrive = (jetOn && !(inWater && immersion > 0.9)) || (realm == .space && (mag > 0.05 || down)) || diving
        dive += ((diving && !diveFlare ? 1 : 0) - dive) * min(1, dt * (diving && !diveFlare ? 4 : 7))
        jet += ((jetDrive ? 1 : 0) - jet) * min(1, dt * 10)
        velocity = vH + up * vV
        let wasOnGround = onGround
        var p = position + velocity * dt
        // ground / solids per realm
        var n = up
        if realm == .earth {
            let feetY = (p - LaunchPadSite.center).y
            resolveSolids(&p, feetY: feetY)
            let rel = p - ec
            let r = simd_length(rel)
            n = rel / max(r, 1)
            let support = supportRadius(p, ec: ec, feetR: r)
            lastAGL = max(r - support, 0)
            if r <= support + 0.002 {
                // step up smoothly (kerbs, slabs, stair treads: no jump needed), land on anything lower
                let rise = support - r
                // step up smoothly only when walking onto something (kerbs, slabs, treads); a landing from the air
                // stops on the surface at once (it used to rise out of the ground at 3.5 m/s after sinking in)
                let stepping = wasOnGround && rise <= PotWalker.stepUp + 0.05
                let newR = stepping && rise > 0.06 ? r + min(rise, dt * 3.5) : support
                p = ec + n * newR
                if vV < 0 { lastImpact = -vV; velocity -= n * simd_dot(velocity, n) }
                onGround = true
            } else {
                onGround = r - support < 0.03 && vV <= 0.01
            }
        } else if realm == .moon, let m = moon {
            // the Moon's ground (Engine/MoonTerrain: craters, boulders), in its body frame so he turns with it
            let fr = MoonTerrain.frame(moon: m, earth: ec)
            var local = fr.toBody(p - m)
            var r = simd_length(local)
            var support = r < mR + 3_000 ? MoonRockField.shared.supportRadius(local) : mR   // loose rocks where they are now
            if onGround && support - r > PotWalker.stepUp {
                // a boulder face too tall to step onto: rock is solid — he stops against it (jump or jet over it)
                let hor = p - position - up * simd_dot(p - position, up)
                p -= hor
                velocity = up * simd_dot(velocity, up)
                local = fr.toBody(p - m)
                r = simd_length(local)
                support = r < mR + 3_000 ? MoonRockField.shared.supportRadius(local) : mR
            }
            let nl = local / max(r, 1)
            n = fr.toWorld(nl)
            lastAGL = max(r - support, 0)
            if r <= support + 0.002 {
                let rise = support - r
                // as on the Earth: a landing stops on the ground at once (he used to sink in a fall's last frame and be
                // pushed back up at 3 m/s); only walking up onto a rock eases up
                let stepping = wasOnGround && rise <= PotWalker.stepUp + 0.05
                let newR = stepping && rise > 0.06 ? r + min(rise, dt * 3.0) : support
                p = m + n * newR
                if vV < 0 { lastImpact = -vV; velocity -= n * simd_dot(velocity, n) }
                onGround = true
            } else {
                onGround = r - support < 0.03 && vV <= 0.01
            }
        } else {
            onGround = false
            lastAGL = .infinity
            // the Sun: too hot to come closer than ~1.3 solar radii
            let rs = p - sun
            let dS = simd_length(rs)
            let minS = Renderer.sunRadius * 1.3
            if dS < minS { p = sun + rs / max(dS, 1) * minS; velocity -= (rs / max(dS, 1)) * min(simd_dot(velocity, rs / max(dS, 1)), 0) }
            n = up
        }
        let airBefore = air
        air = onGround ? 0 : air + dt
        position = p
        up = n
        let h0 = heading
        // facing: toward the motion (third person), or the camera's way (first person)
        let horiz: DVec3 = vH - n * simd_dot(vH, n)
        var face: DVec3? = faceDir
        if face == nil, simd_length(horiz) > 0.25 { face = simd_normalize(horiz) }
        if let fd = face {
            let ft = fd - n * simd_dot(fd, n)
            if simd_length(ft) > 1e-4 {
                let k = 1 - exp(-dt * (faceDir != nil ? 30 : 9))
                heading = simd_normalize(heading + (simd_normalize(ft) - heading) * k)
            }
        }
        let ht = heading - n * simd_dot(heading, n)
        if simd_length(ht) > 1e-6 { heading = simd_normalize(ht) } else { heading = simd_normalize(simd_cross(n, DVec3(1, 0, 0)) + DVec3(0, 0, 1e-3)) }
        // posture in the air. Free fall (on the Earth, no thrust, falling fast, well above the ground): the skydiver's
        // spread-arm pose; back to upright before the landing. Jetpack flight: he leans into the way he flies — a little
        // when hovering or climbing, nearly flat at speed; turning, he banks into the turn (the lean a turn at this
        // speed needs: tan(bank) = speed × turn rate / g, gentle turns a little, sharp turns a lot), a touch on foot too.
        let vUp = simd_dot(velocity, n)
        let falling = realm == .earth && !onGround && !inWater && jet < 0.3 && vUp < -5 && lastAGL > 3 + 0.6 * max(-vUp, 0)
        skydive += ((falling ? 1 : 0) - skydive) * min(1, dt * (falling ? 2.2 : 6))
        let airborneJet = !onGround && !inWater ? jet : 0
        let spAll = simd_length(horiz)
        flyLean += (airborneJet * (0.15 + 0.95 * min(spAll / 10, 1)) - flyLean) * min(1, dt * 3)
        let yawRate = dt > 1e-6 ? simd_dot(simd_cross(h0, heading), n) / dt : 0
        let turnBank = atan(spAll * yawRate / 9.81)
        let bankTarget = -min(max(turnBank, -0.9), 0.9) * (airborneJet > 0.2 || skydive > 0.2 ? 1 : (onGround ? 0.3 : 0.5))
        bank += (bankTarget - bank) * min(1, dt * 4)
        // the visor move: reach up (0 … 0.3), hold the visor while it slides (0.35 … 0.8), hands back down (… 1)
        if visorT < 1 { visorT = min(visorT + dt / 1.8, 1) }
        // gait: phase advances with the ground speed (longer strides when running, bounding on the Moon)
        let sp = simd_length(horiz)
        let st: Double = onGround ? min(sp / PotWalker.walkSpeed, 1) + max(0, (sp - PotWalker.walkSpeed) / (PotWalker.runSpeed - PotWalker.walkSpeed)) : 0
        stride += (min(st, 2) - stride) * min(1, dt * 8)
        let strideLen: Double = (0.62 + 0.55 * min(max(stride - 1, 0), 1)) * (realm == .moon ? 1.6 : 1)
        let g0 = gait
        if onGround { gait += dt * sp / strideLen * Double.pi }
        // footfalls: a boot comes down at the end of its forward swing (pose: left leg phase 0, right π), both on
        // landing from a jump or a flight
        if onGround && realm != .space && immersion < 0.6 {
            let rgt = simd_normalize(simd_cross(n, heading))
            if airBefore > 0.25 {
                // a hard landing (the end of a power dive) stamps deeper and throws a bigger burst of dust
                let hard = min(1.6 + max(lastImpact - 6, 0) / 4, 3.0)
                for side in [-1.0, 1.0] { footfalls.append((position + rgt * (side * 0.13), heading, side, hard)) }
            } else if stride > 0.12 {
                for (side, ph0) in [(-1.0, Double.pi / 2), (1.0, 1.5 * Double.pi)]
                where floor((gait - ph0) / (2 * .pi)) > floor((g0 - ph0) / (2 * .pi)) {
                    let reach = 0.05 + 0.1 * min(stride, 2)
                    footfalls.append((position + rgt * (side * 0.13) + heading * reach, heading, side, 1))
                }
            }
        }
        // blinking: every 2–6 s, a ~0.15 s close-and-open, sometimes a double blink
        if blinkT < 0 {
            nextBlink -= dt
            if nextBlink <= 0 { blinkT = 0 }
        } else {
            blinkT += dt
            blink = blinkT < 0.06 ? blinkT / 0.06 : max(0, 1 - (blinkT - 0.06) / 0.09)
            if blinkT > 0.15 {
                blinkT = -1; blink = 0
                let h = (sin(time * 12.9898) * 43758.5453).truncatingRemainder(dividingBy: 1)
                nextBlink = abs(h) < 0.15 ? 0.18 : 2 + 4 * abs(h)
            }
        }
        // idle: look around now and then
        let idle = max(0, 1 - stride)
        headYaw += (idle * 0.45 * sin(time * 0.37) * sin(time * 0.11 + 1.3) - headYaw) * min(1, dt * 2)
    }

    static func smooth(_ a: Float, _ b: Float, _ x: Float) -> Float {
        let t = min(max((x - a) / (b - a), 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// The visor's angle now (rotation about the helmet's x axis; PotGear.visorDownAngle … visorUpAngle).
    var visorAngle: Float {
        let t = Float(visorT)
        let k = PotWalker.smooth(0.35, 0.8, t)
        return visorFrom + (visorTo - visorFrom) * k
    }

    /// Tap on his helmet: lower the sun visor (or lift it). A tap in the middle of the move turns it round.
    func toggleVisor() {
        let now = visorAngle
        visorDown.toggle()
        visorFrom = now
        visorTo = visorDown ? PotGear.visorDownAngle : PotGear.visorUpAngle
        // already holding it (mid-move): carry on from the hold, no new reach
        visorT = visorT < 1 && visorT > 0.3 ? 0.3 : 0
    }

    /// Put Pot floating in space at `p` (world), upright to `upDir`, facing `face`.
    func float(at p: DVec3, up upDir: DVec3, face: DVec3) {
        position = p
        up = simd_normalize(upDir)
        let ft = face - up * simd_dot(face, up)
        heading = simd_length(ft) > 1e-6 ? simd_normalize(ft) : simd_normalize(simd_cross(up, DVec3(1, 0, 0)))
        velocity = .zero
        onGround = false
        placed = true
        realm = .space
    }

    // MARK: pose

    /// Mesh id (Parts/PotMesh.swift) → model matrix (Pot's frame: x right, y up, z forward, origin between the feet).
    /// Pot's pose in his own frame (x right, y up, z forward, feet at the origin): the rigid parts (mesh id, matrix)
    /// and the suit's skin matrices (bone pose × inverse bind, Parts/PotModel.swift PotSkeleton).
    func pose(firstPerson: Bool) -> (parts: [(Int, float4x4)], bones: [float4x4], body: float4x4) {
        var out: [(Int, float4x4)] = []
        var pose = [float4x4](repeating: matrix_identity_float4x4, count: PotSkeleton.boneCount)
        func T(_ x: Float, _ y: Float, _ z: Float) -> float4x4 { float4x4(translation: Vec3(x, y, z)) }
        func Rx(_ a: Float) -> float4x4 { float4x4(rotationAxis: Vec3(1, 0, 0), angle: a) }
        func Ry(_ a: Float) -> float4x4 { float4x4(rotationAxis: Vec3(0, 1, 0), angle: a) }
        func Rz(_ a: Float) -> float4x4 { float4x4(rotationAxis: Vec3(0, 0, 1), angle: a) }
        func S(_ x: Float, _ y: Float, _ z: Float) -> float4x4 { float4x4(scaling: Vec3(x, y, z)) }
        func rot3(_ m: float4x4) -> float3x3 {
            float3x3(columns: (Vec3(m.columns.0.x, m.columns.0.y, m.columns.0.z), Vec3(m.columns.1.x, m.columns.1.y, m.columns.1.z),
                               Vec3(m.columns.2.x, m.columns.2.y, m.columns.2.z)))
        }
        let walk = Float(min(stride, 1))
        let run = Float(max(min(stride - 1, 1), 0))
        let ph = Float(gait)
        let swing: Float = 0.42 * walk + 0.38 * run
        let sw = Float(swim)
        let sd = Float(skydive) * (1 - sw)                              // free fall (spread-arm skydive)
        let fly = Float(onGround || inWater ? 0 : jet)                 // jetpack flight
        let flyN = min(fly * 1.4, 1) * (1 - sd)
        let tuck: Float = onGround ? 0 : Float(min(air * 2.5, 1)) * (1 - sd) * (1 - flyN)   // a hop only: knees up
        let breathe: Float = 1 + 0.014 * sinf(Float(time) * 1.9)
        /// How far a point of the breathing torso at height y rises with the breath (the torso scales about the hips).
        func L(_ y: Float) -> Float { (y - 0.5) * (breathe - 1) }
        // a soft, bouncy waddle: the body bobs twice per stride, rocks side to side with each step, leans into a run
        let bob: Float = (0.028 * walk + 0.05 * run) * abs(cosf(ph)) - 0.02 * run
        // swimming: tipped forward into the water when moving (upright, treading water, when still)
        let tS = Float(time)
        let hSpeed = Float(min(simd_length(velocity - up * simd_dot(velocity, up)) / 1.2, 1))
        let cr = Float(crouch), pl = Float(pushLean)
        let lean: Float = (0.06 * walk + 0.16 * run) * (1 - sw) + sw * (0.2 + 1.05 * hSpeed) + 0.42 * cr + 0.3 * pl
        let rock: Float = 0.05 * walk * sinf(ph) * (1 - run * 0.6)
        // in the air he pitches and banks about his middle (~0.7 m up): belly-down in free fall, leaning into jetpack
        // flight (more speed, more lean), rolled into turns
        // a power dive tips him head-first (~145°), the pack's nozzles pointing up so the flame drives him down
        let dv = Float(dive) * (1 - sw)
        let pitchAir: Float = ((sd * 1.35 + Float(flyLean) * (1 - sd)) * (1 - dv) + 2.55 * dv) * (1 - sw)
        let bankA: Float = Float(bank) * (1 - sw)
        let body = T(0, bob - 0.2 * cr, 0) * T(0, 0.7, 0) * Rz(bankA) * Rx(pitchAir) * T(0, -0.7, 0)
            * Rz(rock) * Rx(lean)
        pose[0] = body * T(0, 0.5, 0) * S(1, breathe, 1) * T(0, -0.5, 0)        // torso breathes about the hips
        // the hard gear on his back and chest (jetpack, tanks, nozzles, harness, life-support pack, hoses) is rigid: it
        // rises and falls a few millimetres with the breathing torso but never stretches
        let rigid = body * T(0, 0.28 * (breathe - 1), 0)
        // legs: hip swing (forward = −angle about x), knee bends back while the leg swings through, knees up for a
        // hop; flying with the jetpack they hang loose and trail behind him (never a sitting pose); in free fall they
        // spread with the knees bent, as a skydiver's
        for (side, phase, ids) in [(Float(-1), Float(0), (1, 2)), (Float(1), Float.pi, (4, 5))] {
            let a = sinf(ph + phase)
            // swimming: a flutter kick (treading water: slower, wider)
            let kick = sinf(tS * (3.5 + 3.0 * hSpeed) + phase)
            var hip: Float = (-swing * a - 0.9 * tuck) * (1 - sw) + sw * (0.32 * kick - 0.15)
            var knee: Float = ((0.25 * walk + 0.75 * run) * max(0, sinf(ph + phase + 1.2)) + 0.05 + 1.3 * tuck) * (1 - sw)
                + sw * (0.45 + 0.3 * sinf(tS * (3.5 + 3.0 * hSpeed) + phase + 1.0))
            let dangle = sinf(tS * 1.7 + phase * 0.7)
            hip += (0.12 + 0.05 * dangle - hip) * flyN * (1 - sw)
            knee += (0.2 + 0.07 * sinf(tS * 1.7 + phase * 0.7 + 0.8) - knee) * flyN * (1 - sw)
            hip += (0.25 + 0.07 * sinf(tS * 2.3 + phase) - hip) * sd
            knee += (0.95 + 0.12 * sinf(tS * 2.9 + phase) - knee) * sd
            hip += (0.04 * dangle - hip) * dv                         // diving: legs straight and together
            knee += (0.08 - knee) * dv
            hip += -0.85 * cr - 0.3 * pl * (1 - cr)                    // crouching / leaning into a push
            knee += 1.5 * cr + 0.25 * pl * (1 - cr)
            let spread: Float = 0.05 + 0.3 * sd + 0.05 * flyN
            let thigh = body * T(side * 0.115, 0.58, 0) * Rz(side * spread) * Rx(hip)
            let shin = thigh * T(0, -0.24, 0) * Rx(knee)
            let foot = shin * T(0, -0.24, 0) * Rx(-knee * 0.6 - hip * 0.4)
            pose[ids.0] = thigh
            pose[ids.1] = shin
            out.append((PotMesh.cuff, shin * T(0, -0.195, 0)))
            out.append((side < 0 ? PotMesh.boot : PotMesh.bootR, foot))
        }
        // jetpack on the back hump and the life support (NASA-style): the backpack on the jetpack, the cooling-water
        // and oxygen hoses round his waist to the chest control unit; floodlights on the shoulder straps
        out.append((PotMesh.jetpack, rigid))
        out.append((PotMesh.harness, rigid))
        out.append((PotMesh.jetTanks, rigid))
        out.append((PotMesh.nozzle, rigid))
        out.append((PotMesh.plss, rigid))
        out.append((PotMesh.plssDetail, rigid))
        out.append((PotMesh.hoseBlue, rigid))
        out.append((PotMesh.hoseRed, rigid))
        out.append((PotMesh.hoseFittings, rigid))
        let chest = body * T(0, 0.80 + L(0.80), 0.205)
        out.append((PotMesh.chestBox, chest))
        out.append((PotMesh.chestLights, chest))
        let straps = body * T(0, L(0.9), 0)
        out.append((PotMesh.floodHousing, straps))
        if lightsOn { out.append((PotMesh.floodLens, straps)) }
        // the exhaust itself is a real engine plume (Renderer plume path, GameEngine.potPlumes) from the nozzle exits
        // arms: held a little out from the round suit, swing opposite to the legs, elbows bend more when running;
        // flying they ride out and sweep back with speed, the arm on the high side of a bank lifts for balance; in free
        // fall they spread at shoulder height with the forearms bent up toward his head, fluttering in the wind.
        // Lowering or lifting the visor, both hands reach up and hold its lower edge either side of the pull tab (two-bone
        // IK to the grip, elbows out to the sides: the arms stay clear of the helmet, the neck ring and the chest)
        let hb: Float = visorT < 1 ? PotWalker.smooth(0, 0.3, Float(visorT)) * (1 - PotWalker.smooth(0.85, 1, Float(visorT))) : 0
        let vAng = visorAngle
        for (side, phase, ids) in [(Float(-1), Float.pi, (7, 8)), (Float(1), Float(0), (10, 11))] {
            let a = sinf(ph + phase)
            // swimming: a crawl stroke when moving (arms reaching forward over the head in turn), sculling when still
            let stroke = sinf(tS * (1.6 + 1.4 * hSpeed) + phase)
            var sh: Float = (-swing * 0.8 * a) * (1 - sw) + sw * (hSpeed * (-1.6 + 1.5 * stroke) + (1 - hSpeed) * (-0.5 + 0.35 * stroke))
            var out_: Float = (0.30 + 0.45 * fly + 0.02 * sinf(Float(time) * 1.9)) * (1 - sw)
                + sw * (0.55 + 0.25 * (1 - hSpeed) * stroke)
            var elbow: Float = -(0.25 + 0.9 * run + 0.15 * walk) * (1 - sw) + sw * (-0.5 - 0.35 * max(0, stroke))
            sh += 0.35 * Float(flyLean) * (1 - sw) * (1 - sd)
            out_ += (0.7 * max(0, side * bankA) + 0.15 * abs(bankA)) * (1 - sw)
            let flutter = sinf(tS * 2.7 + phase * 1.3)
            out_ += (1.5 + 0.12 * flutter - out_) * sd
            sh += (0.08 * sinf(tS * 2.1 + phase) - sh) * sd
            elbow += (-0.15 - elbow) * sd
            var foreZ: Float = side * sd * (1.25 + 0.25 * sinf(tS * 3.3 + phase))
            let shoulder = Vec3(side * 0.265, 0.9 + L(0.9), 0)
            var upperL = float4x4(translation: shoulder) * Rz(side * out_) * Rx(sh)
            // raising, the hands push the visor up as far as they reach and let go; lowering, they wait at that height
            // for the visor's edge and pull it down
            let reachFade: Float = visorDown ? 1 : 1 - PotWalker.smooth(PotGear.reachAngle, PotGear.reachAngle - 0.25, vAng)
            let hbS = hb * reachFade
            // two-bone IK (upper arm 0.22 m, forearm to the wrist 0.215 m) in his body frame toward wrist target w
            func twoBone(_ w: Vec3, pole: Vec3, reach: Float = 0) -> (float3x3, Float) {
                // reach > 0: the target is a point on the hand that far past the wrist, along the forearm
                let l1: Float = 0.22, l2: Float = 0.215 + reach
                var dv = w - shoulder
                var d = simd_length(dv)
                dv /= max(d, 1e-4)
                d = min(max(d, abs(l1 - l2) + 0.01), l1 + l2 - 0.002)
                let along = (l1 * l1 - l2 * l2 + d * d) / (2 * d)
                let hgt = (max(l1 * l1 - along * along, 0)).squareRoot()
                let pv = simd_normalize(pole)
                let pp = simd_normalize(pv - dv * simd_dot(pv, dv) + Vec3(0, 0, 1e-5))
                let e = shoulder + dv * along + pp * hgt
                let wrist = shoulder + dv * d
                let yL = -(e - shoulder) / l1
                let fdir = simd_normalize(wrist - e)
                var zL = fdir - yL * simd_dot(fdir, yL)
                zL = simd_length(zL) > 1e-4 ? simd_normalize(zL) : Vec3(0, 0, 1)
                let xL = simd_cross(yL, zL)
                return (float3x3(columns: (xL, yL, zL)), atan2f(-simd_dot(fdir, zL), simd_dot(fdir, -yL)))
            }
            if hbS > 0.001 {
                // elbows out to the side, clear of the helmet, the neck ring and the chest
                let w = PotGear.visorGrip(angle: max(vAng, PotGear.reachAngle), side: side, lift: L(1.17))
                let (ik, elbowIK) = twoBone(w, pole: PotGear.elbowPole * Vec3(side, 1, 1), reach: PotGear.fingerReach)
                let q = simd_slerp(simd_quatf(rot3(upperL)), simd_quatf(ik), hbS)
                upperL = float4x4(translation: shoulder) * float4x4(q)
                elbow += (elbowIK - elbow) * hbS
                foreZ *= 1 - hbS
            }
            // hands on a rock (rolling one, picking one up, carrying it): the targets are in his own frame, so they
            // stay put on the rock while his body bobs and leans; elbows down and out
            let hbH = Float(handBlend) * (1 - hbS)
            if hbH > 0.001 {
                let tw = body.inverse * Vec4(side < 0 ? handL : handR, 1)
                let (ik, elbowIK) = twoBone(Vec3(tw.x, tw.y, tw.z), pole: Vec3(side * 0.7, -1, -0.35))
                let q = simd_slerp(simd_quatf(rot3(upperL)), simd_quatf(ik), hbH)
                upperL = float4x4(translation: shoulder) * float4x4(q)
                elbow += (elbowIK - elbow) * hbH
                foreZ *= 1 - hbH
            }
            let upper = body * upperL
            let fore = upper * T(0, -0.22, 0) * Rz(foreZ) * Rx(elbow)
            pose[ids.0] = upper
            pose[ids.1] = fore
            out.append((PotMesh.cuff, fore * T(0, -0.185, 0)))
            out.append((side < 0 ? PotMesh.glove : PotMesh.gloveR, fore * T(0, -0.215, 0)))
        }
        // head inside the helmet (hidden in first person: the camera sits there); a little nod with the steps, looking
        // ahead (up from the belly-down pose) in free fall
        if !firstPerson {
            out.append((PotMesh.collar, body * T(0, 0.99 + L(0.99), 0)))
            let nod: Float = -0.05 * sinf(Float(time) * 0.53) + 0.04 * walk * cosf(ph * 2) - 0.5 * sd - 0.25 * Float(flyLean) * (1 - sd)
            let head = body * T(0, 1.15 + L(1.15), 0.03) * Ry(Float(headYaw) * (1 - sd)) * Rx(nod)
            out.append((PotMesh.head, head))
            for side in [Float(-1), 1] {
                let eye = head * T(side * PotMesh.eyeOffset.x, PotMesh.eyeOffset.y, PotMesh.eyeOffset.z)
                out.append((PotMesh.eye, eye))
                // eyelid: a skin cap round the eye, rotated down over it to blink (rests up and back when open)
                // in free fall his eyes go wide with the thrill (lids pulled further back)
                let lid: Float = -0.95 - 0.3 * Float(skydive) + 2.6 * Float(blink)
                out.append((PotMesh.eyelid, eye * Rx(lid)))
            }
            // the helmet: hard shell with its EVA lights over the bubble, the gold visor between them
            let helmet = body * T(PotGear.helmetCentre.x, PotGear.helmetCentre.y + L(1.17), PotGear.helmetCentre.z)
            out.append((PotMesh.helmetShell, helmet))
            if lightsOn { out.append((PotMesh.helmetLens, helmet)) }
            out.append((PotMesh.visor, helmet * Rx(vAng)))
            out.append((PotMesh.glass, helmet))
        }
        out.append((PotMesh.suit, matrix_identity_float4x4))
        if firstPerson {
            // the camera sits in his helmet: his own body would fill the bottom of the view as a white blur (the
            // jetpack's plume is drawn by the plume path, so it still shows)
            out = []
        }
        let inv = PotSkeleton.inverseBind
        let bones = (0..<PotSkeleton.boneCount).map { pose[$0] * inv[$0] }
        return (out, bones, body)
    }

    /// Pot's frame (right, up, forward) as a rotation matrix.
    var basis: float4x4 {
        let f = heading.float, u = up.float
        let rgt = simd_normalize(simd_cross(u, f))
        let fw = simd_cross(rgt, u)
        return float4x4(columns: (Vec4(rgt, 0), Vec4(u, 0), Vec4(fw, 0), Vec4(0, 0, 0, 1)))
    }

    /// World position of the eyes (first-person camera).
    var eyeWorld: DVec3 { position + up * 1.18 + heading * 0.13 }
}
