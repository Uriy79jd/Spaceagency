// GameEngine+Crash.swift — crashes in the TSR / builder-craft flight: drains FlightSim crash events into CrashFX
// (effects in world space, floating origin), fires the distance-delayed boom on SynthAudio and the haptic when the
// blast wave reaches the camera, adds the blast's camera shake, and fills the FrameState with the effect instances,
// the fire's light and the debris pieces.
// Depends on: CrashFX, FlightSim+Crash (takeCrashEvents, crash.debris), SynthAudio.boom / setFire, UIFeedback.impact.

import Foundation
import simd

extension GameEngine {

    /// Once per fixed step in TSR mode (after the flight advanced).
    func crashStep(_ f: FlightSim) {
        let id = ObjectIdentifier(f)
        if crashFlightID != id {
            crashFX.reset()
            crashFlightID = id
            crashLastTime = f.time
        }
        let cam: DVec3 = camera.eye
        for ev in f.takeCrashEvents() {
            crashFX.add(ev, at: tsrWorld(ev.position), camera: cam, now: f.time)
        }
        let dt: Double = f.time - crashLastTime
        crashLastTime = f.time
        if crashFX.active || !f.crash.debris.isEmpty {
            var list: [CrashDebrisFX] = []
            for d in f.crash.debris where !d.sunk && (d.burning > 0 || d.heat > 0.25) {
                let size: Double = (d.half.x + d.half.y + d.half.z) / 3
                list.append(CrashDebrisFX(id: d.id, position: tsrWorld(d.position), velocity: d.velocity, size: size,
                                          burning: d.burning > 0, heat: d.heat, wet: d.wet, up: CrashDebrisSim.up(d.position)))
            }
            let wind: DVec3 = f.windPad
            crashFX.update(dt: min(max(dt, 0), 0.25), now: f.time, debris: list, wind: wind)
        }
        for b in crashFX.takeBooms(now: f.time) {
            audio.boom(gain: b.gain, size: b.size, distance: b.distance)
            if b.gain > 0.06 { UIFeedback.impact(Double(min(b.gain, 1))) }
        }
    }

    /// Camera shake from blast waves that reached the camera (added to the thrust shake).
    func crashShake() -> DVec3 {
        let amp: Double = crashFX.shake(now: crashLastTime)
        if amp < 1e-4 { return .zero }
        let t: Double = simTime
        let sx: Double = sin(t * 53.1) + 0.6 * sin(t * 97.3)
        let sy: Double = sin(t * 61.7) + 0.6 * sin(t * 121.9)
        let sz: Double = sin(t * 71.9)
        return DVec3(sx, sy, sz) * amp
    }

    /// Effect instances, fire light and debris draws for this frame (camera-relative).
    func crashFrame(_ fl: FlightSim, cam: DVec3, into f: inout FrameState) {
        if crashFX.active {
            let inst = crashFX.instances(cam: cam)
            f.crashSprites = inst.sprites
            f.crashDecals = inst.decals
            if let l = crashFX.light(cam: cam) {
                f.crashLight = l.0
                f.crashLightColor = l.1
            }
            f.crashFocusDistance = crashFX.focusDistance(cam: cam).map { Float($0) }
        }
        let debris = fl.crash.debris
        if debris.isEmpty { return }
        var draws: [DebrisDraw] = []
        draws.reserveCapacity(debris.count)
        for d in debris where !d.sunk {
            let p: DVec3 = tsrWorld(d.position)
            let rel: Vec3 = (p - cam).float
            if simd_length(rel) > 60_000 { continue }
            let q = d.orientation
            let qf = simd_quatf(ix: Float(q.imag.x), iy: Float(q.imag.y), iz: Float(q.imag.z), r: Float(q.real))
            let sc: Vec3 = (d.half * 2).float
            let model: float4x4 = float4x4(translation: rel) * float4x4(qf) * float4x4(scaling: sc)
            let glow: Float = 293 + Float(d.heat) * 1_000
            draws.append(DebrisDraw(kind: d.kind.rawValue, model: model, wallTemp: glow))
        }
        f.debrisDraws = draws
    }

    /// Fire roar / crackle level for the audio (0 when nothing burns).
    var crashFireLevel: Float { tsrMode && crashFX.active ? crashFX.fireLevel(cam: camera.eye) : 0 }
}
