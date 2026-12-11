// CrashFX.swift — the visual / audible side of crashes: turns FlightSim CrashEvents (Physics/CrashModel.swift) into
// effect sprites (fireball puffs expanding then cooling to smoke, flash, sparks, ground fire, smoke column, dust,
// splash column + spray, steam), ground effects (shock ring, scorch, foam ring), burning-debris trails, the fireball's
// light, camera shake and the distance-delayed boom / fire crackle for SynthAudio and the haptic.
// Positions are world-space DOUBLES (floating origin): instances() hands the renderer camera-relative floats.
// Sprites are simulated here (a few hundred to ~1,500, quality-capped), drawn instanced by CrashFX.metal at half
// resolution (the translucent layer), sorted back to front.
// Depends on: CrashModel (CrashEvent, CrashFireball), MathUtil, ShaderTypes (CrashSprite / CrashDecal). Foundation + simd.

import Foundation
import simd

enum CrashSpriteKind: Int {
    case fireball = 0, smoke = 1, spark = 2, flame = 3, flash = 4, spray = 5, steam = 6, dust = 7, regolith = 8
}

/// A debris piece as the effects see it (world space).
struct CrashDebrisFX {
    var id: Int
    var position: DVec3
    var velocity: DVec3
    var size: Double
    var burning: Bool
    var heat: Double
    var wet: Bool
    var up: DVec3                     // local vertical
}

final class CrashFX {
    struct Sprite {
        var pos: DVec3
        var vel: DVec3
        var up: DVec3
        var plane: DVec3              // a point on the local ground / sea plane (collisions, spray kill)
        var age: Double = 0
        var life: Double
        var size0: Double
        var size1: Double
        var kind: CrashSpriteKind
        var seed: Float
        var heat0: Double = 0
        var cool: Double = 1          // s, heat time constant
        var soot: Double = 0
        var rise: Double = 0          // m/s buoyant rise the gas relaxes to
        var drag: Double = 0          // 1/s relaxation toward the air (gas) / air drag (ballistic)
        var ballistic = false
        var trail = false             // a flung fire brand: drops smoke behind it
        var trailAcc = 0.0
    }
    struct Blast {
        var pos: DVec3
        var up: DVec3
        var t0: Double
        var fb: CrashFireball
        var water: Bool
        var energy: Double
        var radius: Double
        var puffs: Int                // fireball puffs still to emit
        var puffAcc = 0.0
        var burst = false
        var fireAcc = 0.0
        var smokeAcc = 0.0
        var smokeUntil: Double
        var color: Vec3
    }
    struct Decal {
        var pos: DVec3
        var up: DVec3
        var radius: Double
        var kind: Int                 // 0 scorch, 1 shock ring, 2 foam ring
        var t0: Double
        var life: Double
        var strength: Double
        var seed: Float
        var band: Double
    }
    struct Boom {
        var arrive: Double
        var gain: Float               // 0..1.5 at the listener
        var size: Float               // 0 small crack … 1 huge (longer, lower)
        var distance: Double
    }

    private(set) var sprites: [Sprite] = []
    private(set) var blasts: [Blast] = []
    private(set) var decals: [Decal] = []
    private var booms: [Boom] = []
    private var shakes: [(arrive: Double, amp: Double)] = []
    private var trailAcc: [Int: Double] = [:]
    /// Quality (Renderer+Resources): sprite budget and emission scale.
    var spriteCap = 1_152
    var rate = 1.0
    private var rng: UInt64 = 0xC0FF_EE12_3456_789B
    private(set) var now = 0.0

    var active: Bool { !sprites.isEmpty || !decals.isEmpty || !blasts.isEmpty }

    func reset() {
        sprites.removeAll()
        blasts.removeAll()
        decals.removeAll()
        booms.removeAll()
        shakes.removeAll()
        trailAcc.removeAll()
    }

    // MARK: random

    private func unit() -> Double {
        rng = rng &+ 0x9E37_79B9_7F4A_7C15
        var z: UInt64 = rng
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z = z ^ (z >> 31)
        return Double(z >> 11) / Double(1 << 53)
    }
    private func signed() -> Double { unit() * 2 - 1 }
    private func range(_ a: Double, _ b: Double) -> Double { a + (b - a) * unit() }
    private func sphere() -> DVec3 {
        let z: Double = signed()
        let a: Double = unit() * 2 * Double.pi
        let r: Double = max(0, 1 - z * z).squareRoot()
        return DVec3(r * cos(a), z, r * sin(a))
    }
    /// Random unit vector in the plane normal to `up`, and the plane basis.
    private func tangent(_ up: DVec3) -> DVec3 {
        let ref: DVec3 = abs(up.y) < 0.9 ? DVec3(0, 1, 0) : DVec3(1, 0, 0)
        let t1: DVec3 = simd_normalize(simd_cross(up, ref))
        let t2: DVec3 = simd_cross(up, t1)
        let a: Double = unit() * 2 * Double.pi
        return t1 * cos(a) + t2 * sin(a)
    }

    // MARK: spawning

    private func push(_ s: Sprite, important: Bool = false) {
        if sprites.count >= spriteCap {
            guard important, let i = sprites.firstIndex(where: { $0.kind == .smoke || $0.kind == .dust || $0.kind == .steam }) else { return }
            sprites.remove(at: i)
        }
        sprites.append(s)
    }

    private func count(_ n: Double) -> Int { max(Int((n * rate).rounded()), n > 0 ? 1 : 0) }

    /// A crash event from the sim at world position `pos` (local vertical `up`), the camera at `camera`.
    func add(_ ev: CrashEvent, at pos: DVec3, camera: DVec3, now t: Double) {
        now = t
        let up: DVec3 = simd_normalize(ev.up)
        let dist: Double = simd_length(camera - pos)
        switch ev.kind {
        case .explosion: addExplosion(ev, pos, up)
        case .crushed: sparks(pos, up, n: 70, speed: 26); dust(pos, up, n: 26, scale: max(ev.radius, 2) * 3)
        case .debrisImpact: sparks(pos, up, n: 16, speed: 14); dust(pos, up, n: 5, scale: max(ev.radius, 1) * 2)
        case .debrisSplash: spray(pos, up, height: min(4 + ev.impactSpeed * 0.5, 22), radius: max(ev.radius, 0.5), n: 22)
        }
        // sound + shake travel at the speed of sound
        let energy: Double = max(ev.energy, 1)
        let cbE: Double = cbrt(energy)
        let arrive: Double = t + dist / 343
        let gainD: Double = cbE / 2_500 * 400 / max(dist, 40)
        let gain = Float(min(gainD, 1.5))
        if gain > 0.01 && ev.kind != .debrisSplash {
            let size = Float(clampd((log10(energy) - 5) / 6.5, 0, 1))
            booms.append(Boom(arrive: arrive, gain: gain, size: size, distance: dist))
        }
        let amp: Double = min(0.03 * cbE / max(dist, 30), 1.5)
        if amp > 0.01 { shakes.append((arrive, amp)) }
    }

    private func addExplosion(_ ev: CrashEvent, _ pos: DVec3, _ up: DVec3) {
        let fb = ev.fireball
        let D: Double = fb.diameter
        let hasFire: Bool = D > 0
        let scale: Double = hasFire ? D : max(ev.radius * 6, 8)
        var color = Vec3(1.0, 0.55, 0.22)
        if let p = ev.propellant {
            switch p {
            case .methalox: color = Vec3(1.0, 0.56, 0.22)
            case .kerolox: color = Vec3(1.0, 0.40, 0.11)
            case .hydrolox: color = Vec3(0.95, 0.75, 0.62)
            }
        }
        let tail: Double = hasFire ? max(fb.groundFire, fb.duration * 1.5) + 12 : 6
        let nPuffs: Int = hasFire ? count(54 + 50 * min(D / 120, 1)) : 0
        blasts.append(Blast(pos: pos, up: up, t0: now, fb: fb, water: ev.water, energy: ev.energy, radius: ev.radius,
                            puffs: nPuffs, smokeUntil: now + tail, color: color))
        if hasFire {
            // flash: a white-hot ball for a few frames
            push(Sprite(pos: pos + up * (0.15 * D), vel: .zero, up: up, plane: pos, life: 0.32, size0: 0.35 * D, size1: 0.75 * D,
                        kind: .flash, seed: Float(unit()), heat0: fb.brightness), important: true)
            decals.append(Decal(pos: pos, up: up, radius: max(2.4 * D, 50), kind: 1, t0: now, life: 0.9, strength: 1,
                                seed: Float(unit()), band: max(0.12 * D, 6)))
            sparks(pos, up, n: 220, speed: 55)
            brands(pos, up, n: 18, speed: 0.35 * D / max(fb.duration, 1) + 18, soot: fb.soot)
        } else {
            sparks(pos, up, n: 50, speed: 20)
        }
        if ev.water {
            let h: Double = clampd(1.0 * ev.impactSpeed + 0.35 * D + 3 * ev.radius, 12, 160)
            spray(pos, up, height: h, radius: max(ev.radius, 1), n: hasFire ? 300 : 160)
            surge(pos, up, height: h, n: hasFire ? 44 : 26)
            if hasFire { steam(pos, up, D: D, n: 34, life: fb.duration * 1.6) }
            decals.append(Decal(pos: pos, up: up, radius: max(0.9 * h, 3 * ev.radius), kind: 2, t0: now, life: 40, strength: 1,
                                seed: Float(unit()), band: 3))
        } else {
            dust(pos, up, n: hasFire ? 60 : 30, scale: scale)
            decals.append(Decal(pos: pos, up: up, radius: max(0.45 * scale, 6), kind: 0, t0: now, life: 900,
                                strength: hasFire ? 1 : 0.45, seed: Float(unit()), band: max(0.1 * scale, 3)))
        }
    }

    private func sparks(_ pos: DVec3, _ up: DVec3, n: Double, speed: Double) {
        for _ in 0..<count(n) {
            var d: DVec3 = sphere()
            let du: Double = simd_dot(d, up)
            if du < 0.1 { d = simd_normalize(d + up * (0.3 - du)) }
            let v: DVec3 = d * (speed * range(0.35, 1.25)) + up * range(2, 10)
            var s = Sprite(pos: pos + up * 0.5, vel: v, up: up, plane: pos, life: range(1.2, 3.8), size0: range(0.12, 0.3), size1: 0.06,
                           kind: .spark, seed: Float(unit()))
            s.heat0 = 1
            s.cool = range(0.6, 1.6)
            s.ballistic = true
            s.drag = 0.15
            s.soot = range(0.6, 1.4)                     // brightness
            push(s)
        }
    }

    /// Flung fire brands: burning bits on ballistic arcs, each dropping a smoke trail.
    private func brands(_ pos: DVec3, _ up: DVec3, n: Double, speed: Double, soot: Double) {
        for _ in 0..<count(n) {
            var d: DVec3 = sphere()
            let du: Double = simd_dot(d, up)
            if du < 0.35 { d = simd_normalize(d + up * (0.6 - du)) }
            var s = Sprite(pos: pos + up * 2, vel: d * (speed * range(0.5, 1.3)), up: up, plane: pos, life: range(2.5, 6), size0: range(1.2, 2.6),
                           size1: range(0.4, 0.9), kind: .flame, seed: Float(unit()))
            s.heat0 = 1
            s.cool = range(2, 5)
            s.ballistic = true
            s.drag = 0.08
            s.trail = true
            s.soot = soot
            push(s)
        }
    }

    private func dust(_ pos: DVec3, _ up: DVec3, n: Double, scale: Double) {
        for _ in 0..<count(n) {
            let t: DVec3 = tangent(up)
            let r0: Double = scale * range(0.05, 0.3)
            var s = Sprite(pos: pos + t * r0 + up * range(0.5, 0.06 * scale + 1), vel: t * range(12, 34) + up * range(1, 7), up: up, plane: pos,
                           life: range(3.5, 7.5), size0: 0.05 * scale + 1, size1: 0.2 * scale + 3, kind: .dust, seed: Float(unit()))
            s.drag = 0.7
            s.rise = 0.6
            push(s)
        }
    }

    private func spray(_ pos: DVec3, _ up: DVec3, height h: Double, radius r: Double, n: Double) {
        let v0: Double = (2 * 9.81 * h).squareRoot()
        for _ in 0..<count(n) {
            let t: DVec3 = tangent(up)
            let core: Double = unit()
            let vUp: Double = v0 * range(0.35, 1.0) * (1 - 0.4 * core)
            let vOut: Double = v0 * range(0.06, 0.32) * (0.5 + core)
            var s = Sprite(pos: pos + t * (r * range(0.2, 1.4)) + up * 0.3, vel: up * vUp + t * vOut, up: up, plane: pos,
                           life: range(2.2, 5.0), size0: max(0.35 * r, 0.6) * range(0.6, 1.4), size1: max(1.4 * r, 2.5) * range(0.7, 1.5),
                           kind: .spray, seed: Float(unit()))
            s.ballistic = true
            s.drag = 0.35
            push(s)
        }
        // the column itself: big sheets of spray that read from far away, hanging a moment at the top
        if h < 10 { return }
        for _ in 0..<count(n / 7) {
            let t: DVec3 = tangent(up)
            let vUp: Double = v0 * range(0.45, 1.0)
            var s = Sprite(pos: pos + t * (r * range(0, 0.8)) + up * 0.5, vel: up * vUp + t * (v0 * range(0.02, 0.12)), up: up, plane: pos,
                           life: range(2.6, 4.6), size0: 0.05 * h + r, size1: 0.2 * h + 2 * r, kind: .spray, seed: Float(unit()))
            s.ballistic = true
            s.drag = 0.6
            push(s, important: true)
        }
    }

    /// Base surge: a low mist ring rolling out from a big splash.
    private func surge(_ pos: DVec3, _ up: DVec3, height h: Double, n: Double) {
        for _ in 0..<count(n) {
            let t: DVec3 = tangent(up)
            var s = Sprite(pos: pos + t * (0.15 * h) + up * range(1, 0.15 * h), vel: t * range(7, 20) + up * range(0.5, 2.5), up: up, plane: pos,
                           life: range(6, 11), size0: 0.1 * h + 2, size1: 0.38 * h + 6, kind: .steam, seed: Float(unit()))
            s.drag = 0.35
            s.rise = 1.2
            push(s)
        }
    }

    private func steam(_ pos: DVec3, _ up: DVec3, D: Double, n: Double, life: Double) {
        for _ in 0..<count(n) {
            let p: DVec3 = pos + sphere() * (0.3 * D) + up * (0.25 * D)
            var s = Sprite(pos: p, vel: sphere() * range(2, 8) + up * range(4, 10), up: up, plane: pos, life: life * range(0.7, 1.2),
                           size0: 0.18 * D, size1: 0.55 * D, kind: .steam, seed: Float(unit()))
            s.drag = 0.4
            s.rise = range(3, 7)
            push(s)
        }
    }

    // MARK: per step

    /// Advance the effects by dt (s) at time t; `debris` = the sim's debris pieces (burning trails), `wind` world m/s.
    func update(dt: Double, now t: Double, debris: [CrashDebrisFX], wind: DVec3) {
        now = t
        if dt <= 0 { return }
        emitBlasts(dt)
        emitDebris(dt, debris)
        integrate(dt, wind: wind)
        blasts.removeAll { now > $0.smokeUntil && $0.puffs == 0 }
        decals.removeAll { now - $0.t0 > $0.life }
        shakes.removeAll { now - $0.arrive > 3 }
    }

    private func emitBlasts(_ dt: Double) {
        for i in blasts.indices {
            var b = blasts[i]
            let age: Double = now - b.t0
            let D: Double = b.fb.diameter
            let dur: Double = max(b.fb.duration, 0.5)
            if D > 0 {
                // fireball: puffs released over the first 35 % of the burn, inside a ball that grows and lifts off
                let window: Double = 0.35 * dur
                if b.puffs > 0 && !b.burst {
                    // the first 40 % burst out at once: the ball is there the frame after the flash
                    let burst: Int = b.puffs * 2 / 5
                    for _ in 0..<burst { emitPuff(b, age: 0, window: window) }
                    b.puffs -= burst
                    b.burst = true
                }
                if b.puffs > 0 {
                    let total: Double = Double(count(54 + 50 * min(D / 120, 1)))
                    b.puffAcc += total * dt / window
                    while b.puffAcc >= 1 && b.puffs > 0 {
                        b.puffAcc -= 1
                        b.puffs -= 1
                        emitPuff(b, age: age, window: window)
                    }
                    if age > window { b.puffs = 0 }
                }
                // ground fire: flames licking off the spilled fuel, fading
                if !b.water && age < b.fb.groundFire {
                    let f: Double = (1 - age / b.fb.groundFire).squareRoot()
                    b.fireAcc += 28 * rate * f * dt * min(D / 60, 2)
                    while b.fireAcc >= 1 {
                        b.fireAcc -= 1
                        let p: DVec3 = b.pos + tangent(b.up) * (0.22 * D * unit().squareRoot()) + b.up * 0.5
                        var s = Sprite(pos: p, vel: b.up * range(3, 8) + sphere() * 1.5, up: b.up, plane: b.pos, life: range(0.7, 1.6),
                                       size0: range(0.035, 0.07) * D, size1: range(0.06, 0.11) * D, kind: .flame, seed: Float(unit()))
                        s.heat0 = 1
                        s.cool = range(0.5, 0.9)
                        s.drag = 0.6
                        s.rise = range(6, 11)
                        s.soot = b.fb.soot
                        push(s)
                    }
                }
            }
            // smoke column from the burning site (steam on water), after the fireball has lifted
            if age > 0.45 * dur && now < b.smokeUntil {
                let s0: Double = D > 0 ? D : max(b.radius * 6, 8)
                let fade: Double = 1 - smoothstepd(b.smokeUntil - 10, b.smokeUntil, now)
                b.smokeAcc += (D > 0 ? 9.0 : 1.5) * rate * fade * dt
                while b.smokeAcc >= 1 {
                    b.smokeAcc -= 1
                    let p: DVec3 = b.pos + tangent(b.up) * (0.15 * s0 * unit()) + b.up * (0.1 * s0)
                    let kind: CrashSpriteKind = b.water ? .steam : .smoke
                    var s = Sprite(pos: p, vel: b.up * range(6, 12), up: b.up, plane: b.pos, life: range(14, 24),
                                   size0: 0.08 * s0, size1: 0.36 * s0 * range(0.8, 1.3), kind: kind, seed: Float(unit()))
                    s.drag = 0.25
                    s.rise = range(7, 13)
                    s.soot = b.water ? 0 : min(b.fb.soot + 0.15, 1)
                    push(s)
                }
            }
            blasts[i] = b
        }
    }

    private func emitPuff(_ b: Blast, age: Double, window: Double) {
        let D: Double = b.fb.diameter
        let dur: Double = max(b.fb.duration, 0.5)
        let grow: Double = 1 - exp(-age / max(0.07 * dur, 0.05))
        let R: Double = 0.5 * D * max(grow, 0.35)
        let vRise: Double = 0.45 * D / dur
        let centre: DVec3 = b.pos + b.up * (0.6 * R + vRise * age)
        var rel: DVec3 = sphere() * (R * 0.72 * unit().squareRoot())
        let below: Double = simd_dot(centre + rel - b.pos, b.up)
        if below < 0.05 * D { rel += b.up * (0.05 * D - below) }        // the ground flattens the bottom
        let dir: DVec3 = simd_length(rel) > 1e-6 ? simd_normalize(rel) : b.up
        let out: Double = 0.7 * D / dur * (1 - min(age / window, 1)) * range(0.6, 1.2)
        let smokeTail: Double = dur * (0.7 + 1.4 * b.fb.soot)
        var s = Sprite(pos: centre + rel, vel: dir * out + b.up * vRise, up: b.up, plane: b.pos,
                       life: dur * range(0.45, 0.8) + smokeTail, size0: 0.16 * D * range(0.7, 1.25), size1: 0.42 * D * range(0.75, 1.3),
                       kind: .fireball, seed: Float(unit()))
        s.heat0 = b.fb.brightness * range(0.85, 1.0)
        s.cool = dur * range(0.28, 0.42) * (1 - 0.35 * b.fb.soot)
        s.soot = b.fb.soot
        s.rise = vRise * 1.4
        s.drag = 0.5
        push(s, important: true)
    }

    private func emitDebris(_ dt: Double, _ debris: [CrashDebrisFX]) {
        var seen = Set<Int>()
        for d in debris {
            seen.insert(d.id)
            let fire: Bool = d.burning && !d.wet
            let smoky: Bool = d.heat > 0.25 && !d.wet
            if !fire && !smoky { continue }
            var acc: Double = trailAcc[d.id] ?? 0
            acc += (fire ? 22 : 3) * rate * dt
            let up: DVec3 = d.up
            while acc >= 1 {
                acc -= 1
                let jitter: DVec3 = sphere() * (0.4 * d.size)
                if fire {
                    var s = Sprite(pos: d.position + jitter, vel: d.velocity * 0.3 + up * range(2, 5), up: up, plane: d.position,
                                   life: range(0.5, 1.1), size0: range(0.6, 1.0) * d.size, size1: range(1.1, 1.8) * d.size,
                                   kind: .flame, seed: Float(unit()))
                    s.heat0 = 1
                    s.cool = range(0.35, 0.6)
                    s.drag = 1.2
                    s.rise = 4
                    s.soot = 0.5
                    push(s)
                }
                if fire || unit() < 0.6 {
                    var s = Sprite(pos: d.position + jitter, vel: d.velocity * 0.2 + up * range(1, 3), up: up, plane: d.position,
                                   life: range(4, 8), size0: 0.8 * d.size, size1: range(3, 5) * d.size, kind: .smoke, seed: Float(unit()))
                    s.drag = 0.8
                    s.rise = range(2, 5)
                    s.soot = fire ? 0.75 : 0.45
                    push(s)
                }
            }
            trailAcc[d.id] = acc
        }
        if trailAcc.count > seen.count { trailAcc = trailAcc.filter { seen.contains($0.key) } }
    }

    private func integrate(_ dt: Double, wind: DVec3) {
        var trailSpawns: [Sprite] = []
        for i in sprites.indices {
            var s = sprites[i]
            s.age += dt
            if s.age >= s.life { sprites[i] = s; continue }
            if s.ballistic {
                s.vel -= s.up * (9.81 * dt)
                s.vel *= max(0, 1 - s.drag * dt)
            } else {
                let target: DVec3 = wind + s.up * (s.rise * (1 - 0.6 * s.age / s.life))
                s.vel += (target - s.vel) * min(1, s.drag * dt)
            }
            s.pos += s.vel * dt
            let h: Double = simd_dot(s.pos - s.plane, s.up)
            if h < 0 {
                switch s.kind {
                case .spray:
                    s.age = s.life                                     // back into the sea
                case .spark, .flame:
                    let vn: Double = simd_dot(s.vel, s.up)
                    s.pos -= s.up * h
                    if vn < 0 { s.vel = (s.vel - s.up * vn) * 0.55 - s.up * (vn * 0.3) }
                default:
                    s.pos -= s.up * h
                    let vn: Double = simd_dot(s.vel, s.up)
                    if vn < 0 { s.vel -= s.up * vn }
                }
            }
            if s.trail && s.age < s.life * 0.9 {
                s.trailAcc += 6 * rate * dt
                while s.trailAcc >= 1 {
                    s.trailAcc -= 1
                    var t = Sprite(pos: s.pos, vel: s.vel * 0.1, up: s.up, plane: s.plane, life: range(3, 6), size0: s.size0 * 0.8,
                                   size1: s.size0 * 3.5, kind: .smoke, seed: Float(unit()))
                    t.drag = 0.9
                    t.rise = 2
                    t.soot = min(s.soot + 0.3, 1)
                    trailSpawns.append(t)
                }
            }
            sprites[i] = s
        }
        sprites.removeAll { $0.age >= $0.life }
        for t in trailSpawns { push(t) }
    }

    // MARK: renderer / audio / camera

    /// Heat (0..1) of a sprite now.
    private func heat(_ s: Sprite) -> Double {
        s.heat0 * exp(-s.age / max(s.cool, 0.01))
    }

    /// Camera-relative instances, sprites sorted back to front.
    func instances(cam: DVec3) -> (sprites: [CrashSprite], decals: [CrashDecal]) {
        var order: [(Double, Int)] = []
        order.reserveCapacity(sprites.count)
        for (i, s) in sprites.enumerated() { order.append((simd_length_squared(s.pos - cam), i)) }
        order.sort { $0.0 > $1.0 }
        var out: [CrashSprite] = []
        out.reserveCapacity(order.count)
        for (_, i) in order {
            let s = sprites[i]
            let t: Double = s.age / s.life
            let size: Double = s.size0 + (s.size1 - s.size0) * t.squareRoot()
            let rel: Vec3 = (s.pos - cam).float
            let a = Vec4(rel, Float(size))
            let b = Vec4(Float(s.kind.rawValue), Float(t), s.seed, Float(heat(s)))
            let c = Vec4(s.vel.float, Float(s.soot))
            out.append(CrashSprite(a: a, b: b, c: c))
        }
        var dec: [CrashDecal] = []
        for d in decals {
            let t: Double = (now - d.t0) / d.life
            let a = Vec4((d.pos - cam).float, Float(d.radius))
            let b = Vec4(d.up.float, Float(d.kind))
            let c = Vec4(Float(t), Float(d.strength), d.seed, Float(d.band))
            dec.append(CrashDecal(a: a, b: b, c: c))
        }
        return (out, dec)
    }

    /// The brightest fire light now: camera-relative position + intensity (FrameUniforms plume-light units), colour.
    func light(cam: DVec3) -> (Vec4, Vec3)? {
        var best: (Double, DVec3, Vec3) = (0, .zero, .zero)
        for b in blasts where b.fb.diameter > 0 {
            let age: Double = now - b.t0
            let D: Double = b.fb.diameter
            let dur: Double = max(b.fb.duration, 0.5)
            let flash: Double = age < 0.3 ? (1 - age / 0.3) * 3 : 0
            let ball: Double = exp(-age / (0.45 * dur))
            let ground: Double = !b.water && age < b.fb.groundFire ? 0.12 * (1 - age / b.fb.groundFire) : 0
            let lvl: Double = 4.5 * D * D * b.fb.brightness * (ball + flash + ground)
            if lvl > best.0 {
                let vRise: Double = 0.45 * D / dur
                let h: Double = ball > 0.1 ? 0.35 * D + vRise * age : 0.06 * D
                best = (lvl, b.pos + b.up * h, b.color)
            }
        }
        guard best.0 > 1 else { return nil }
        return (Vec4((best.1 - cam).float, Float(best.0)), best.2)
    }

    /// Camera shake amplitude (m) now: each blast's pressure wave arrives at the speed of sound, then rings down.
    func shake(now t: Double) -> Double {
        var a = 0.0
        for s in shakes where t >= s.arrive {
            let k: Double = t - s.arrive
            a += s.amp * exp(-k / 0.55) * (k < 0.08 ? k / 0.08 : 1)
        }
        return min(a, 1.5)
    }

    /// Booms whose sound reaches the listener by time t (removed once taken).
    func takeBooms(now t: Double) -> [Boom] {
        if booms.isEmpty { return [] }
        let due: [Boom] = booms.filter { $0.arrive <= t }
        if !due.isEmpty { booms.removeAll { $0.arrive <= t } }
        return due
    }

    /// Fire roar / crackle level at the listener (0..1): fireballs and ground fires burning.
    func fireLevel(cam: DVec3) -> Float {
        var lvl = 0.0
        for b in blasts where b.fb.diameter > 0 {
            let age: Double = now - b.t0
            let dist: Double = simd_length(cam - b.pos)
            if age < dist / 343 { continue }
            let dur: Double = max(b.fb.duration, 0.5)
            let ball: Double = exp(-age / (0.5 * dur))
            let ground: Double = !b.water && age < b.fb.groundFire ? 0.5 * (1 - age / b.fb.groundFire) : 0
            let size: Double = min(b.fb.diameter / 80, 1.5)
            lvl += (ball + ground) * size * 250 / max(dist, 60)
        }
        return Float(min(lvl, 1))
    }

    /// Distance of the nearest live effect (temporal reprojection depth of the translucent layer).
    func focusDistance(cam: DVec3) -> Double? {
        var best: Double? = nil
        for b in blasts {
            let d: Double = simd_length(b.pos - cam)
            if best == nil || d < best! { best = d }
        }
        return best
    }
}
