// MoonDust.swift — regolith kicked up by Pot's boots (and his jetpack) on the Moon.
// No air: every grain flies a clean ballistic arc under one-sixth gravity, so a kick is a thin fan of grey dust that
// neither billows nor hangs like dust on the Earth; it falls back (slowly) and lies down. Grains are kept in the Moon's
// body frame (metres from its centre), so they stay put on the ground while the Moon moves round the Earth.
// Drawn through the crash-effect sprites (CrashFX.metal kind 8: regolith).
// Depends on: MoonTerrain.Frame, ShaderTypes (CrashSprite), MathUtil. Foundation + simd.

import Foundation
import simd

final class MoonDust {
    struct Grain {
        var pos: DVec3        // body frame, from the Moon's centre (m)
        var vel: DVec3        // body frame (m/s)
        var up: DVec3         // local vertical (body frame)
        var ground: Double    // radius of the ground under the kick (m)
        var age = 0.0
        var life: Double
        var size0: Double
        var size1: Double
        var seed: Float
        var landed = false
    }
    private(set) var grains: [Grain] = []
    var cap = 2400
    private var rng: UInt64 = 0x5EED_D057_0BAD_CAFE

    private func unit() -> Double {
        rng = rng &+ 0x9E37_79B9_7F4A_7C15
        var z: UInt64 = rng
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z = z ^ (z >> 31)
        return Double(z >> 11) / Double(1 << 53)
    }
    private func signed() -> Double { unit() * 2 - 1 }

    func clear() { grains.removeAll() }

    /// A boot (or the jet) kicks regolith at body-frame point p (on the ground), local vertical up, moving along
    /// `forward` (body frame, may be zero), `strength` 1 = a step, 1.6 = a landing, up to ~3 for the jetpack.
    /// `flat`: the jet's blast, a low radial sheet that skims out along the ground (as in the Apollo landing films).
    func kick(at p: DVec3, up: DVec3, forward: DVec3, strength: Double, count: Int, flat: Bool = false) {
        let ref: DVec3 = abs(up.y) < 0.9 ? DVec3(0, 1, 0) : DVec3(1, 0, 0)
        let t1 = simd_normalize(simd_cross(up, ref))
        let t2 = simd_cross(up, t1)
        let g = simd_length(p)
        let over = grains.count + count - cap
        if over > 0 { grains.removeFirst(min(over, grains.count)) }
        for _ in 0..<min(count, cap) {
            let a = unit() * 2 * Double.pi
            let side = t1 * cos(a) + t2 * sin(a)
            // most of the dust goes forward with the toe-off, low and fast; a little pops straight up
            let lift = flat ? 0.03 + 0.12 * unit() : 0.25 + 0.75 * unit()
            let vel = side * (flat ? 0.7 + 0.6 * unit() : 0.25 + 0.9 * unit()) * strength
                + forward * (0.5 + 0.8 * unit()) * strength + up * lift * strength
            // fine powder: each sprite is a small cloud of grains that spreads as it flies
            grains.append(Grain(pos: p + up * 0.03 + side * 0.12 * unit(), vel: vel, up: up, ground: g,
                                life: 1.8 + 1.6 * unit(), size0: 0.07 + 0.06 * unit(),
                                size1: 0.24 + 0.22 * unit() * strength, seed: Float(unit())))
        }
    }

    func update(dt: Double) {
        guard dt > 0, !grains.isEmpty else { return }
        for i in grains.indices {
            var s = grains[i]
            s.age += dt
            if !s.landed {
                s.vel -= s.up * (1.62 * dt)
                s.pos += s.vel * dt
                if simd_length(s.pos) < s.ground + 0.01 && simd_dot(s.vel, s.up) < 0 {
                    s.landed = true                                   // lies down: a quick fade on the ground
                    s.vel = .zero
                    s.life = min(s.life, s.age + 0.4)
                }
            }
            grains[i] = s
        }
        grains.removeAll { $0.age >= $0.life }
    }

    /// Camera-relative sprites (CrashFX.metal kind 8), back to front. moon = the Moon's centre (world), fr its frame.
    func instances(cam: DVec3, moon: DVec3, frame fr: MoonTerrain.Frame) -> [CrashSprite] {
        var order: [(Double, CrashSprite)] = []
        order.reserveCapacity(grains.count)
        for s in grains {
            let w = moon + fr.toWorld(s.pos)
            let rel = w - cam
            let t = s.age / s.life
            let size = s.size0 + (s.size1 - s.size0) * t.squareRoot()
            let a = Vec4(rel.float, Float(size))
            let b = Vec4(8, Float(t), s.seed, 0)
            let c = Vec4(fr.toWorld(s.vel).float, 0)
            order.append((simd_length_squared(rel), CrashSprite(a: a, b: b, c: c)))
        }
        order.sort { $0.0 > $1.0 }
        return order.map { $0.1 }
    }
}
