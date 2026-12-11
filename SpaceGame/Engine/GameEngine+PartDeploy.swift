// GameEngine+PartDeploy.swift — deployable builder parts in flight: landing legs open on the way down, grid fins
// follow their body's aero deploy state, body flaps show their deflection, solar wings unfold once in space and turn about their boom to face the Sun.

import simd
import Foundation

extension GameEngine {
    /// Articulation of `part` (on `segment`) this frame; `model` is the part's render matrix (for the Sun direction).
    func craftArticulation(_ f: FlightSim, part: CraftPart, segment: FlightSegment?, model: float4x4) -> PartArticulation {
        var a = PartArticulation()
        if f.time < 1 { partDeploy[part.id] = nil; partTrack[part.id] = nil }      // fresh flight: everything stowed
        let dt: Float = Float(min(max(camAnimDt, 1.0 / 240), 0.1))
        let prev = partDeploy[part.id] ?? 0
        guard let s = segment, let b = f.body(of: s) else {
            a.deploy = prev; a.track = partTrack[part.id] ?? 0
            return a
        }
        let alt = b.altitude
        let vs = simd_dot(b.velocity, simd_normalize(b.comWorld))
        switch part.kind {
        case .landingLeg:
            // pneumatic deploy in the last few km of a descent (~2.5 s to lock); locked legs stay out
            let want: Bool = prev > 0.5 || (alt < 2_500 && vs < -5)
            a.deploy = ease(prev, to: want ? 1 : 0, rate: 0.4, dt: dt)
        case .gridFin:
            a.deploy = Float(b.surfaces.deploy)
        case .flap:
            // body flaps: always out; drawn at the deflection the flight's surface allocator gives them
            a.deploy = 1
            if let shape = b.aeroShape, let i = shape.surfaces.firstIndex(where: { $0.kind == .flap && $0.id.hasSuffix(".flap.p\(part.id)") }),
               i < b.surfaces.deflection.count {
                a.track = Float(b.surfaces.deflection[i])
            }
        case .solarArray:
            // unfold above the air (~25 s), then keep the cells on the Sun (drive ~12°/s)
            let want: Bool = prev > 0.5 || alt > 150_000
            a.deploy = ease(prev, to: want ? 1 : 0, rate: 0.04, dt: dt)
            var track = partTrack[part.id] ?? 0
            if a.deploy > 0.9 {
                let sun = simd_normalize(SkyClock.sunDirection(hours: timeOfDay).float)
                let r = simd_float3x3(columns: (Vec3(model.columns.0.x, model.columns.0.y, model.columns.0.z),
                                                Vec3(model.columns.1.x, model.columns.1.y, model.columns.1.z),
                                                Vec3(model.columns.2.x, model.columns.2.y, model.columns.2.z)))
                let local = r.transpose * sun
                let goal = CraftArticulation.sunTrack(sunLocal: local)
                var d = goal - track
                d = atan2f(sinf(d), cosf(d))                       // shortest way round
                let step: Float = 0.21 * dt
                track += max(-step, min(step, d))
            }
            partTrack[part.id] = track
            a.track = track
        default:
            break
        }
        partDeploy[part.id] = a.deploy
        return a
    }

    private func ease(_ x: Float, to goal: Float, rate: Float, dt: Float) -> Float {
        let step = rate * dt
        return x + max(-step, min(step, goal - x))
    }
}
