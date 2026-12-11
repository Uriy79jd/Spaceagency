// MoonRocks.swift — rocks on the Moon that Pot can move. The Moon's rocks themselves come from MoonTerrain.rocks (read
// only, never changed here): as Pot walks, the rocks a few metres round him that are small enough to move are taken
// over by this field ("loose"). From then on the Moon's own rock mesh leaves them out (Renderer+Moon asks isLoose) and
// they are drawn one by one (Renderer+MoonRocks) wherever they now are. A loose rock that has never moved is handed
// back when he walks away, so nothing changes there; one he has moved stays where he left it.
//   small (radius < 0.22 m)        kicked: walk into one and it skips away and drifts down in the low gravity (1.62 m/s²)
//   mid and big (0.22 … 1.2 m)     pushed: he leans in and rolls it ahead of him, slower the bigger it is
//   radius ≤ 0.25 m                picked up with a tap: he walks over, crouches, lifts it in both hands; tap it again
//                                  and he tosses it
//   moving one leaves a hollow where it sat and a drag track behind it in the dust (groundMarks)
//   bigger than 1.2 m              fixed in the ground, as before
// Everything here is in the Moon's body frame (from its centre, metres), like MoonTerrain.
// Pure math: Foundation + simd. Depends on: MoonTerrain (rocks, sample, supportRadius's formula).

import Foundation
import simd

final class MoonRockField {
    static let shared = MoonRockField()

    static let kickMax = 0.22           // below this radius a rock is kicked, from here up pushed
    static let pickMax = 0.25           // up to this radius he can pick it up
    static let moveMax = 1.2            // bigger rocks stay put
    static let g = 1.62

    enum State { case rest, moving, held }

    struct Rock {
        let seed: UInt32
        let radius: Double
        let restCentre: DVec3           // where MoonTerrain puts it (body frame)
        let restBasis: simd_double3x3   // its shape axes there (the Moon mesh's ax, up, az)
        let shape: SIMD3<Double>        // sx, sy, sz (as the Moon mesh)
        var pos: DVec3
        var vel = DVec3.zero
        var rot = simd_quatd(angle: 0, axis: DVec3(0, 1, 0))   // turned from its rest orientation (body frame)
        var spin = DVec3.zero           // angular velocity (rad/s, body frame)
        var state: State = .rest
        var moved = false               // false: still exactly where MoonTerrain put it
        var hover: Double               // centre above the ground (m): sunk in the dust at first, sitting on it once moved
        var cooldown = 0.0
    }

    private let lock = NSLock()
    private var looseSeeds = Set<UInt32>()
    private var rebuild = false
    private(set) var rocks: [UInt32: Rock] = [:]
    private var lastScan = DVec3(1e9, 0, 0)

    // Pot's hands (GameEngine+MoonRocks): the rock he is walking over to pick up / crouching for / carrying
    enum Pick { case approach, crouch, carry, toss }
    var pick: (seed: UInt32, phase: Pick, t: Double)? = nil
    var rng: UInt32 = 0x9E37_79B9
    var pushBlend = 0.0                 // his arms on a rock he is rolling (smoothed)
    var pushTarget: DVec3? = nil        // that rock's centre (body frame)
    var pushRadius = 0.5
    var heldRel = simd_quatd(angle: 0, axis: DVec3(0, 1, 0))   // the carried rock's turn relative to Pot
    var tossDir = DVec3(0, 0, 1)      // body frame, along the ground: where a tap sends the carried rock
    var grabFrom = DVec3.zero           // where (his frame) the rock lay when his hands closed on it

    // MARK: asked by the Moon's rock mesh (background queue)

    /// True if this rock is drawn and moved by the field (the Moon mesh leaves it out).
    func isLoose(_ seed: UInt32) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return looseSeeds.contains(seed)
    }

    /// True once after the set of loose rocks changed: the Moon's rock mesh is rebuilt without them.
    func consumeRebuild() -> Bool {
        lock.lock(); defer { lock.unlock() }
        let r = rebuild
        rebuild = false
        return r
    }

    private func setLoose(_ seed: UInt32, _ on: Bool) {
        lock.lock()
        if on { looseSeeds.insert(seed) } else { looseSeeds.remove(seed) }
        rebuild = true
        lock.unlock()
    }

    func reset() {
        lock.lock()
        rebuild = !looseSeeds.isEmpty
        looseSeeds.removeAll()
        lock.unlock()
        rocks.removeAll()
        lastScan = DVec3(1e9, 0, 0)
        pick = nil
        pushBlend = 0
        pushTarget = nil
        groundMarks.removeAll()
        trackFrom.removeAll()
    }

    // MARK: shape (the same random draws, in the same order, as the Moon's rock mesh)

    static func shape(seed: UInt32, centre: DVec3) -> (basis: simd_double3x3, scale: SIMD3<Double>, lumps: SIMD3<Double>) {
        let up = simd_normalize(centre)
        var e = simd_cross(DVec3(0, 1, 0), up)
        if simd_length(e) < 1e-6 { e = DVec3(1, 0, 0) }
        e = simd_normalize(e)
        let nn = simd_cross(up, e)
        var h = seed
        func rnd() -> Double { h = MoonTerrain.next(h); return MoonTerrain.unit(h) }
        let yaw = rnd() * 2 * Double.pi
        let ce = cos(yaw), se = sin(yaw)
        let ax = e * ce + nn * se, az = nn * ce - e * se
        let sx = 0.8 + 0.5 * rnd(), sz = 0.8 + 0.5 * rnd(), sy = 0.55 + 0.3 * rnd()
        let lumps = SIMD3(rnd() * 40, rnd() * 40, rnd() * 40)
        return (simd_double3x3(columns: (ax, up, az)), SIMD3(sx, sy, sz), lumps)
    }

    // MARK: taking rocks over / handing them back

    /// Takes over the movable rocks within ~9 m of Pot (body frame), hands back the untouched ones he has left behind.
    func scan(around pot: DVec3) {
        if simd_length(pot - lastScan) < 1.5 { return }
        lastScan = pot
        let q = simd_normalize(pot)
        for rk in MoonTerrain.rocks(near: q, radius: 9) where rk.radius <= MoonRockField.moveMax {
            if rocks[rk.seed] != nil { continue }
            let s = MoonRockField.shape(seed: rk.seed, centre: rk.centre)
            rocks[rk.seed] = Rock(seed: rk.seed, radius: rk.radius, restCentre: rk.centre, restBasis: s.basis, shape: s.scale,
                                  pos: rk.centre, hover: 0.3 * rk.radius)
            setLoose(rk.seed, true)
        }
        for (k, r) in rocks where !r.moved && r.state == .rest && simd_length(r.pos - pot) > 16 {
            rocks[k] = nil
            setLoose(k, false)
        }
        // keep the number bounded: the moved rocks farthest away go back to where they were
        if rocks.count > 400 {
            let far = rocks.values.sorted { simd_length($0.pos - pot) > simd_length($1.pos - pot) }.prefix(rocks.count - 400)
            for r in far where r.state != .held { rocks[r.seed] = nil; setLoose(r.seed, false) }
        }
    }

    // MARK: physics

    func groundRadius(_ dir: DVec3) -> Double { MoonTerrain.R + MoonTerrain.sample(dir).h }

    /// Where a rock comes to rest: sitting on the dust (a moved rock no longer sinks in).
    private func restHover(_ r: Rock) -> Double { r.radius * r.shape.y * 0.88 }

    /// Regolith the moving rocks throw up this step (body frame), for MoonDust: where, local up, travel direction,
    /// how hard and how many grains. GameEngine+MoonRocks hands them to the dust each frame.
    var dustEvents: [(at: DVec3, up: DVec3, forward: DVec3, strength: Double, count: Int)] = []
    private var dustAcc: [UInt32: Double] = [:]

    /// Marks the rocks leave in the regolith this step (body frame), for the ground decals (GameEngine+MoonRocks →
    /// potPrints): `hollow` where a rock sat before it first moved (round, its own footprint, as deep as it was sunk
    /// in), `furrow` a stretch of drag track behind a rock pushed or rolled along the ground (from `from` to `to`).
    enum MarkKind { case hollow, furrow }
    var groundMarks: [(kind: MarkKind, from: DVec3, to: DVec3, up: DVec3, width: Double, depth: Double)] = []
    private var trackFrom: [UInt32: DVec3] = [:]

    /// The rock's half-width on the ground (its footprint radius).
    private func footprint(_ r: Rock) -> Double { r.radius * max(r.shape.x, r.shape.z) * 0.9 }

    /// The first time a rock leaves the place MoonTerrain put it: a hollow there, the size of its footprint.
    private func markMoved(_ r: inout Rock) {
        if r.moved { return }
        r.moved = true
        let n = simd_normalize(r.restCentre)
        let g = n * groundRadius(n)
        let fp = footprint(r)
        let sunk = max(restHover(r) - r.hover, 0)
        groundMarks.append((kind: .hollow, from: g, to: g, up: n, width: fp, depth: min(max(sunk * 0.8, 0.03), 0.25, fp * 0.45)))
        trackFrom[r.seed] = g
    }

    /// A rock moving along the ground: lay its drag track in short straight stretches as it goes.
    private func trackFurrow(_ r: Rock) {
        let n = simd_normalize(r.pos)
        let g = n * groundRadius(n)
        guard let from = trackFrom[r.seed] else { trackFrom[r.seed] = g; return }
        let seg = simd_length(g - from)
        let fp = footprint(r)
        if seg >= max(0.25, min(fp * 0.8, 0.6)) {
            // a groove about half the rock's width, shallower than its hollow; small rocks only scratch the dust
            groundMarks.append((kind: .furrow, from: from, to: g, up: n, width: max(fp * 0.55, 0.04),
                                depth: min(0.012 + 0.08 * r.radius, 0.09)))
            trackFrom[r.seed] = g
        } else if seg > 3 {
            trackFrom[r.seed] = g
        }
    }

    func step(dt: Double) {
        for k in Array(rocks.keys) {
            guard var r = rocks[k], r.state == .moving else { continue }
            let up = simd_normalize(r.pos)
            r.vel -= up * MoonRockField.g * dt
            r.pos += r.vel * dt
            let n = simd_normalize(r.pos)
            r.hover += (restHover(r) - r.hover) * min(dt * 3, 1)
            let floorR = groundRadius(n) + r.hover
            let rr = simd_length(r.pos)
            var onGround = false
            if rr <= floorR {
                r.pos = n * floorR
                let vn = simd_dot(r.vel, n)
                if vn < -0.4 {
                    // it lands (dropped, tossed, bouncing): a puff of regolith round where it hit
                    let hit = min(-vn, 6)
                    dustEvents.append((at: n * groundRadius(n), up: n, forward: .zero, strength: 0.6 + 0.5 * hit,
                                       count: Int(8 + 30 * hit * r.radius)))
                }
                if vn < 0 {
                    r.vel -= n * vn * (vn < -0.4 ? 1.3 : 1.0)          // a small bounce off the dust
                    r.spin *= 0.7
                }
                onGround = true
            }
            if !onGround && rr > floorR + 0.05 { trackFrom[k] = nil }
            if onGround {
                trackFurrow(r)
                var vt = r.vel - n * simd_dot(r.vel, n)
                vt *= exp(-dt * (r.radius < MoonRockField.kickMax ? 2.2 : 4.0))   // dust drags it to a stop
                r.vel = vt + n * max(simd_dot(r.vel, n), 0)
                // rolling or sliding through the dust: a trickle of grains kicked up ahead and to the sides, as his boots do
                let sp = simd_length(vt)
                if sp > 0.12 {
                    let acc = (dustAcc[k] ?? 0) + (10 + 60 * r.radius) * min(sp, 3) * dt
                    let cnt = Int(acc)
                    dustAcc[k] = acc - Double(cnt)
                    if cnt > 0 {
                        dustEvents.append((at: n * groundRadius(n), up: n, forward: vt / sp, strength: 0.4 + 0.35 * min(sp, 3),
                                           count: cnt))
                    }
                }
                // rolling, not sliding
                let rollR = max(r.radius * r.shape.y, 0.03)
                r.spin = simd_cross(n, vt) / rollR
                if simd_length(vt) < 0.03 && simd_dot(r.vel, n) < 0.05 {
                    r.vel = .zero; r.spin = .zero; r.state = .rest
                    dustAcc[k] = nil
                }
            }
            let w = simd_length(r.spin)
            if w > 1e-6 { r.rot = simd_normalize(simd_quatd(angle: w * dt, axis: r.spin / w) * r.rot) }
            r.cooldown = max(r.cooldown - dt, 0)
            rocks[k] = r
        }
        for k in Array(rocks.keys) where (rocks[k]?.cooldown ?? 0) > 0 && rocks[k]?.state != .moving {
            let cd = rocks[k]?.cooldown ?? 0                          // read first: reading and writing rocks[k] in one statement is an exclusivity error
            rocks[k]?.cooldown = max(cd - dt, 0)
        }
    }

    /// Pot's boots and body against the loose rocks (body frame). Returns how far to move him back out of a rock he
    /// pushes (body frame) and the push contact, if any: (rock seed, rock centre) for his arms.
    func contact(pot: DVec3, potVel: DVec3, onGround: Bool, dt: Double, rng: inout UInt32)
        -> (pushBack: DVec3, block: (dir: DVec3, speed: Double)?, pushing: (seed: UInt32, centre: DVec3, radius: Double)?) {
        let up = simd_normalize(pot)
        var back = DVec3.zero
        var pushing: (UInt32, DVec3, Double)? = nil
        var block: (dir: DVec3, speed: Double)? = nil
        let vh = potVel - up * simd_dot(potVel, up)
        let speed = simd_length(vh)
        func rnd() -> Double { rng = MoonTerrain.next(rng); return MoonTerrain.unit(rng) }
        for k in Array(rocks.keys) {
            guard var r = rocks[k], r.state != .held else { continue }
            let d = r.pos - pot
            let dist = simd_length(d)
            if dist > r.radius * 1.4 + 1.0 { continue }
            let height = simd_dot(d, up)
            let dh = d - up * height
            let dhl = simd_length(dh)
            let dir = dhl > 1e-4 ? dh / dhl : (speed > 1e-3 ? vh / speed : DVec3.zero)
            if r.radius < MoonRockField.kickMax {
                // a boot meets a small rock: it skips away ahead of him and floats down slowly
                guard onGround, r.cooldown <= 0, dhl < r.radius + 0.22, height < 0.5, speed > 0.25 else { continue }
                let side = simd_normalize(simd_cross(up, dir))
                r.vel = vh * (1.2 + 0.5 * rnd()) + dir * 0.3 + side * (rnd() - 0.5) * 0.6 * speed + up * (0.5 + 0.7 * rnd()) * min(speed, 2.5) * 0.6
                r.spin = DVec3(rnd() - 0.5, rnd() - 0.5, rnd() - 0.5) * 14
                markMoved(&r)
                trackFrom[r.seed] = nil                                   // it flies off: no drag track from here
                r.state = .moving; r.cooldown = 0.35
                rocks[k] = r
            } else {
                // walking into a bigger rock: he leans on it and rolls it ahead of him, slower the bigger it is
                let reach = r.radius * max(r.shape.x, r.shape.z) * 0.95 + 0.3
                guard dhl < reach, height < r.radius * 1.2 + 0.2, height > -1.0 else { continue }
                let pen = reach - dhl
                let into = simd_dot(vh, dir)
                let vmax = 1.4 / (1 + 2.5 * r.radius)
                var s = 0.0
                if into > 0.05 && onGround && r.state != .moving {
                    s = min(pen + into * dt, vmax * dt)
                    var p = r.pos + dir * s
                    let n = simd_normalize(p)
                    r.hover += (restHover(r) - r.hover) * min(dt * 2, 1)
                    p = n * (groundRadius(n) + r.hover)
                    r.pos = p
                    let rollR = max(r.radius * r.shape.y, 0.05)
                    let axis = simd_normalize(simd_cross(n, dir) + DVec3(1e-9, 0, 0))
                    r.rot = simd_normalize(simd_quatd(angle: s / rollR, axis: axis) * r.rot)
                    markMoved(&r)
                    trackFurrow(r)
                    rocks[k] = r
                    if r.radius >= 0.3 { pushing = (r.seed, r.pos, r.radius) }
                }
                if pen > s { back -= dir * (pen - s) }
                if into > 0 { block = (dir, s / max(dt, 1e-4)) }
            }
        }
        return (back, block, pushing.map { (seed: $0.0, centre: $0.1, radius: $0.2) })
    }

    // MARK: holding

    func hold(_ seed: UInt32, at centre: DVec3, rotationFollow: simd_quatd?) {
        guard var r = rocks[seed] else { return }
        r.pos = centre
        r.state = .held
        r.vel = .zero; r.spin = .zero
        markMoved(&r)
        trackFrom[seed] = nil
        r.hover = restHover(r)
        if let q = rotationFollow { r.rot = q }
        rocks[seed] = r
    }

    func release(_ seed: UInt32, velocity: DVec3, spin: DVec3) {
        guard var r = rocks[seed] else { return }
        r.state = .moving
        r.vel = velocity
        r.spin = spin
        r.cooldown = 0.5
        rocks[seed] = r
    }

    // MARK: what Pot stands on

    /// MoonTerrain.supportRadius with the loose rocks where they are now: the small ones are kicked, not stood on.
    func supportRadius(_ local: DVec3) -> Double {
        let q = simd_normalize(local)
        var top = MoonTerrain.R + MoonTerrain.sample(q).h
        func onto(_ c: DVec3, _ radius: Double) {
            let along = simd_dot(c, q)
            let lateral = simd_length(c - q * along)
            if lateral < radius * 0.95 {
                let k = lateral / radius
                top = max(top, along + radius * 0.72 * (1 - k * k).squareRoot())
            }
        }
        for rk in MoonTerrain.rocks(near: q, radius: 4) where rocks[rk.seed] == nil { onto(rk.centre, rk.radius) }
        for r in rocks.values where r.state != .held && r.radius >= 0.45 && simd_length(r.pos - local) < 4 {
            onto(r.pos - simd_normalize(r.pos) * (r.hover - 0.3 * r.radius), r.radius)
        }
        return top
    }
}

/// One loose rock to draw (FrameState.looseMoonRocks): the mesh is rebuilt from seed, radius and rest centre exactly as
/// the Moon's own rock mesh would draw it, then placed by `model` (camera-relative world).
struct LooseRockDraw {
    var seed: UInt32
    var radius: Double
    var restCentre: DVec3
    var model: float4x4
}
