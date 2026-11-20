import Foundation
import simd

enum ParticleKind: UInt8 {
    case vapor, dust, cloud, spark, debris
}

struct Particle {
    var pos: Vec3
    var vel: Vec3
    var age: Float
    var life: Float
    var size0: Float
    var size1: Float
    var kind: ParticleKind
    var rot: Float
    var seed: Float
}

/// GPU-side particle, must match `ParticleGPU` in ShaderCommon.h.
struct ParticleGPU {
    var posSize: Vec4    // camera-relative position, size (m)
    var color: Vec4      // albedo (lit) or emission (unlit), alpha
    var params: Vec4     // x: lit (1) / emissive (0), y: rotation, z: seed, w: softness
}

/// CPU particle system for cryogenic venting vapour, impingement dust, steam/smoke billows, sparks and debris.
final class ParticleSystem {
    private(set) var particles: [Particle] = []
    var capacity = 3200
    private var rng = XorShift(seed: 0xC0FFEE)
    private var accum: [ParticleKind: Float] = [:]

    func emit(_ kind: ParticleKind, rate: Float, dt: Float, _ make: (inout XorShift) -> Particle?) {
        var a = (accum[kind] ?? 0) + rate * dt
        while a >= 1 {
            a -= 1
            if particles.count < capacity, let p = make(&rng) { particles.append(p) }
        }
        accum[kind] = a
    }

    func burst(count: Int, _ make: (inout XorShift) -> Particle?) {
        for _ in 0..<count {
            if particles.count < capacity, let p = make(&rng) { particles.append(p) }
        }
    }

    /// `wind(pos)` returns the gas velocity the particle is dragged toward (wall jet / entrainment).
    func update(dt: Float, wind: (Vec3, ParticleKind) -> Vec3) {
        var i = 0
        while i < particles.count {
            var p = particles[i]
            p.age += dt
            if p.age >= p.life { particles.swapAt(i, particles.count - 1); particles.removeLast(); continue }
            let w = wind(p.pos, p.kind)
            switch p.kind {
            case .vapor:
                // cold vapour is denser than air: sinks, spreads, slows
                p.vel += (w - p.vel) * min(1, 1.6 * dt)
                p.vel.y -= 0.9 * dt
            case .dust:
                p.vel += (w - p.vel) * min(1, 2.5 * dt)
                p.vel.y -= 1.5 * dt
            case .cloud:
                p.vel += (w - p.vel) * min(1, 0.9 * dt)
                p.vel.y += 1.2 * dt * (1 - p.age / p.life)   // buoyant hot gas / steam
            case .spark, .debris:
                p.vel *= (1 - min(1, 0.25 * dt))
                p.vel.y -= 9.81 * dt
            }
            p.pos += p.vel * dt
            if p.pos.y < 0.03 {
                p.pos.y = 0.03
                if p.kind == .spark || p.kind == .debris {
                    p.vel.y = -p.vel.y * 0.3
                    p.vel.x *= 0.7; p.vel.z *= 0.7
                } else {
                    p.vel.y = max(p.vel.y, 0)
                }
            }
            p.rot += dt * (p.seed - 0.5) * 0.6
            particles[i] = p
            i += 1
        }
    }

    func gpuData(cameraWorld: DVec3, plumeTint: Vec3) -> [ParticleGPU] {
        let cam = cameraWorld.float
        var out: [ParticleGPU] = []
        out.reserveCapacity(particles.count)
        for p in particles {
            let t = p.age / p.life
            let size = p.size0 + (p.size1 - p.size0) * sqrtf(t)
            let fadeIn = min(1, p.age / 0.15)
            let rel = p.pos - cam
            var color: Vec4
            var lit: Float = 1
            switch p.kind {
            case .vapor:
                color = Vec4(0.92, 0.94, 0.97, 0.30 * fadeIn * (1 - t) * (1 - t))
            case .dust:
                color = Vec4(0.50, 0.45, 0.39, 0.42 * fadeIn * (1 - t))
            case .cloud:
                let a = 0.30 * fadeIn * (1 - t) * min(1, (1 - t) * 3)
                color = Vec4(0.80, 0.79, 0.77, a)
            case .spark:
                let heat = 1 - t
                color = Vec4(14 * heat + 2, 6 * heat * heat + 0.6, 1.5 * heat * heat * heat + 0.1, 0) // additive (alpha 0)
                lit = 0
            case .debris:
                color = Vec4(0.08, 0.075, 0.07, 0.95 * (1 - t * t))
            }
            out.append(ParticleGPU(posSize: Vec4(rel, size), color: color, params: Vec4(lit, p.rot, p.seed, p.kind == .spark || p.kind == .debris ? 0 : 1)))
        }
        return out
    }
}
