// GameEngine+Reentry.swift — TSR exhaust + reentry effects for the frame: one PlumeInstance per burning engine
// (tsrPlumes), bow-shock plasma per body (tsrPlasmas), and the plasma trail history / ribbons (updatePlasmaTrails,
// plasmaTrailInstances, trail glow / smoke curves).
// Depends on: FlightSim poses + engines, EngineLook, PlumeInstance / PlasmaInstance / TrailInstance (FrameState.swift).
// Moved verbatim from GameEngine.swift (organize pass); no behaviour change.

import Foundation
import simd
import CoreGraphics
import QuartzCore

extension GameEngine {

    /// One plume per burning engine (all 9 booster engines + the RVac), each from its own sim: on/off, throttle
    /// (plume state), gimbal (exit point swung about the pivot + exhaust axis). Also the per-engine bell glow.
    func tsrPlumes(_ fl: FlightSim, cam: DVec3, into f: inout FrameState) {
        let poses = fl.segmentPoses()
        let nE = tsrModel.engines.count
        let iRvac = 1 + nE + 2                       // booster, engines…, interstage, s2, rvac (StackModel.all order)
        let rvacIndex = fl.engines.count - 1
        var boosterBurning = 0
        for (k, e) in fl.engines.enumerated() {
            let s = e.sim
            let isRvac = k == rvacIndex
            // bell liner glow follows the wall temperature (cools over ~20 s) and the live combustion brightness
            let comp = isRvac ? iRvac : 1 + k
            if isRvac || k < nE || tsrPlan != nil {
                // reentry: bells on the leading (windward) end glow with the sim's leading-end temperature
                // the engine section's own entry skin temperature (FlightSim+Heating), on top of the firing wall heat
                var wall: Double = s.wallTemp
                if let skin = fl.engineSkinTemp(e) { wall = max(wall, skin) }
                let g = SIMD2<Float>(Float(wall), Float(s.plume.brightness + s.plume.flash))
                if let plan = tsrPlan {
                    if k < plan.engineParts.count { craftGlow[plan.engineParts[k]] = g }
                } else {
                    f.stackGlow[comp] = g
                }
            }
            guard s.plume.active > 0.01 || s.plume.flash > 0.01, let pose = poses[e.segment.name] else { continue }
            if !isRvac { boosterBurning += 1 }
            let pv = e.slot.pivot
            let exitLocal = pv + simd_act(s.gimbal.rotation, e.slot.exit - pv)
            let exitW = tsrWorld(pose.position + simd_act(pose.orientation, e.segment.toBody(exitLocal) - e.segment.offset))
            let axis = simd_act(pose.orientation, s.gimbal.exhaustAxis)
            let hit = s.impingement
            let imp = hit.hit ? hit.point : exitW + axis * 200
            var p = PlumeInstance()
            p.plume = s.plume
            p.exit = (exitW - cam).float
            p.axis = axis.float
            p.axisFar = axis.float
            p.impingement = (imp - cam).float
            p.exitRadiusPhysical = Float(s.exitRadiusPhysical)
            // ONE engine look for the stand, the TSR preset and builder crafts: keyed by the engine model the sim flies
            p.setEngine(GameEngine.engineModel(of: s.def, rvac: isRvac), expansion: s.def.expansionRatio)
            p.rich = Float(s.richness)
            p.copper = Float(s.engineRich)
            f.plumes.append(p)
        }
        // the single ground-interaction draw stands for the whole cluster: wider wall jet (≈ √N momentum)
        if boosterBurning > 1 { f.plume.wallJetRadius *= min(Double(boosterBurning).squareRoot(), 3) }
    }

    /// Reentry heating per hot body (sim FlightBody.plasma / heatFlux / dynamicPressure and the per-part skin temperatures
    /// of FlightSim.thermalProfile): hull axis from the body origin (engine end) to its top, the relative airflow, the
    /// 8-station temperature profile; then which draws belong to which body (segment names) and the plasma trails. All in
    /// the pad frame, camera-relative at the end. Burnt-up bodies are skipped (nothing left to draw).
    func tsrPlasmas(_ fl: FlightSim, cam: DVec3, into f: inout FrameState) {
        var segHeat: [String: Int] = [:]
        for b in fl.bodies where !b.landed {
            if let s0 = b.segments.first, fl.segmentBurnedUp(s0.name) { continue }
            let prof = fl.thermalProfile(b)
            guard b.plasma > 0.01 || prof.maxTemp > 650 else { continue }
            let q = OrbitFrames.padOrientation(b.orientation, time: fl.time)
            let p = OrbitFrames.padPosition(b.position, time: fl.time)
            let len: Double = b.length
            let baseW: DVec3 = tsrWorld(p)
            let topW: DVec3 = tsrWorld(p + simd_act(q, DVec3(0, len, 0)))
            let vb: DVec3 = b.vRelBody
            let vl = simd_length(vb)
            if vl < 1 { continue }
            let flowPad: DVec3 = simd_act(q, -vb / vl)
            let small = b.segments.first?.name == "payload"
            var inst = PlasmaInstance()
            inst.base = (baseW - cam).float
            inst.top = (topW - cam).float
            inst.radius = small ? 0.3 : Float(b.segments.first?.spec.radius ?? StackAssembly.radius)
            inst.strength = Float(min(b.plasma, 1))
            inst.flow = flowPad.float
            inst.speedKms = Float(vl / 1000)
            // peak skin temperature: the sim's lumped leading-end temperature, or (while the plasma is up) the radiative
            // equilibrium of the stagnation flux (εσT⁴ = q, ε 0.85) so the windward skin glows with the shock layer
            let flux: Double = max(b.heatFlux, 0)
            let tEq: Double = pow(flux / (0.85 * 5.670374e-8), 0.25)
            let gate: Double = smoothstepd(0.05, 0.5, b.plasma)
            inst.skinTemp = Float(min(max(max(b.leadingTemp, prof.maxTemp), 0.85 * tEq * gate), 2300))
            // per-part skin temperatures along the axis (the heat pass follows the sim part by part)
            if prof.y1 > prof.y0 {
                let t = prof.temps
                inst.tempLo = Vec4(Float(t[0]), Float(t[1]), Float(t[2]), Float(t[3]))
                inst.tempHi = Vec4(Float(t[4]), Float(t[5]), Float(t[6]), Float(t[7]))
                let fq: Double = smoothstepd(4.3, 6.48, log10(max(prof.maxFlux, 1)))
                inst.profileY = Vec4(Float(prof.y0), Float(prof.y1), Float(fq), 1)
            }
            let lq: Double = log10(max(b.dynamicPressure, 1))
            inst.qNorm = Float(smoothstepd(2.7, 4.6, lq))
            inst.fluxNorm = Float(smoothstepd(4.3, 6.48, log10(max(flux, 1))))
            inst.seed = GameEngine.plasmaSeed(b.name)
            let k = f.plasmas.count
            f.plasmas.append(inst)
            for sg in b.segments { segHeat[sg.name] = k }
        }
        f.stackDrawHeat = f.stackDraws.indices.map { i in
            i < tsrComponentSegs.count ? (segHeat[tsrComponentSegs[i]] ?? -1) : -1
        }
        updatePlasmaTrails(fl)
        f.trails = plasmaTrailInstances(cam: cam)
        // craft draws are built after this call (tsrCraftDraws): their mapping is set there via plasmaSegHeat
        plasmaSegHeat = segHeat
    }

    /// Stable 0…~10 noise seed per body name (no per-launch randomness: same look every replay).
    static func plasmaSeed(_ name: String) -> Float {
        var h: UInt32 = 2166136261
        for c in name.utf8 { h = (h ^ UInt32(c)) &* 16777619 }
        return Float(h % 1000) * 0.0101
    }

    /// Trail glow of a sample of age `age` (s) born at heating `heat`: the ionised gas recombines within a few seconds
    /// (longer when hotter), so the bright trail length scales with heating and speed.
    static func trailGlow(heat: Float, age: Float) -> Float {
        let tau: Float = 0.6 + 1.9 * heat
        return heat * expf(-age / tau)
    }
    /// Faint smoke / hot-air haze left behind (lingers, only in thicker air).
    static func trailSmoke(smoke: Float, age: Float) -> Float {
        let rise: Float = min(age / 0.8, 1)
        return smoke * rise * expf(-age / 11)
    }

    /// Plasma trail histories: a sample of each glowing body's trailing end every 0.05 s of sim time (pad frame,
    /// double precision), aged out when its glow and smoke are gone. Trails outlive their body (the gas stays in the air).
    private func updatePlasmaTrails(_ fl: FlightSim) {
        let now: Double = fl.time
        if now < plasmaTrailTime - 0.5 { plasmaTrails.removeAll() }      // sim reset / new flight
        plasmaTrailTime = now
        var seen = Set<String>()
        for b in fl.bodies where !b.landed {
            let vb: DVec3 = b.vRelBody
            let vl = simd_length(vb)
            let heat = Float(min(max(b.plasma, 0), 1))
            guard vl > 1 else { continue }
            if heat < 0.02 && plasmaTrails[b.name] == nil { continue }
            let q = OrbitFrames.padOrientation(b.orientation, time: now)
            let p = OrbitFrames.padPosition(b.position, time: now)
            let len: Double = b.length
            let ua: DVec3 = simd_act(q, DVec3(0, 1, 0))
            let travel: DVec3 = simd_act(q, vb / vl)
            let R: Double = b.segments.first?.name == "payload" ? 0.3 : (b.segments.first?.spec.radius ?? StackAssembly.radius)
            let cw: Double = simd_dot(ua, travel)
            let sw: Double = (max(1 - cw * cw, 0)).squareRoot()
            let hAlong: Double = 0.5 * len * abs(cw) + R * sw
            let centre: DVec3 = p + ua * (0.5 * len)
            let rear: DVec3 = centre - travel * hAlong
            let crossHalf: Double = max(0.5 * len * sw, R)
            let smoke = Float(smoothstepd(82_000, 45_000, b.altitude)) * heat
            var tr = plasmaTrails[b.name] ?? PlasmaTrailHistory()
            if tr.samples.isEmpty && tr.head == nil { tr.seed = GameEngine.plasmaSeed(b.name) }
            seen.insert(b.name)
            let hot = heat >= 0.02
            if hot {
                let last = tr.samples.last
                let step: Double = last.map { simd_length(rear - $0.pos) } ?? 0
                if last == nil || (now - (last?.time ?? 0) >= 0.05 && step > 1) {
                    tr.arc += step
                    tr.samples.append(.init(pos: rear, time: now, heat: heat, radius: Float(crossHalf * 0.8),
                                            smoke: smoke, arc: tr.arc))
                }
                tr.head = rear
                tr.headHeat = heat
                tr.headRadius = Float(crossHalf * 0.8)
                tr.headSmoke = smoke
                tr.speedKms = Float(vl / 1000)
            } else {
                tr.head = nil
            }
            plasmaTrails[b.name] = tr
        }
        // bodies gone (landed / removed): their trails keep ageing without a live head
        for k in Array(plasmaTrails.keys) where !seen.contains(k) { plasmaTrails[k]?.head = nil }
        for (k, var tr) in plasmaTrails {
            while let s0 = tr.samples.first {
                let age = Float(now - s0.time)
                let alive = GameEngine.trailGlow(heat: s0.heat, age: age) > 0.004 || GameEngine.trailSmoke(smoke: s0.smoke, age: age) > 0.01
                if alive && age < 45 && tr.samples.count <= 900 { break }
                tr.samples.removeFirst()
            }
            if tr.samples.isEmpty && tr.head == nil { plasmaTrails[k] = nil } else { plasmaTrails[k] = tr }
        }
    }

    /// Camera-relative trail ribbons, head first (the renderer decimates them to the quality tier's point budget).
    private func plasmaTrailInstances(cam: DVec3) -> [TrailInstance] {
        var out: [TrailInstance] = []
        let now: Double = plasmaTrailTime
        for name in plasmaTrails.keys.sorted() {
            guard let tr = plasmaTrails[name], tr.samples.count + (tr.head == nil ? 0 : 1) >= 2 else { continue }
            var inst = TrailInstance()
            inst.seed = tr.seed
            inst.speedKms = tr.speedKms
            inst.ion = Float(smoothstepd(1.8, 3.8, Double(tr.speedKms)))
            var pts: [TrailPoint] = []
            pts.reserveCapacity(tr.samples.count + 1)
            var headArc: Double = tr.arc
            if let h = tr.head, let last = tr.samples.last {
                headArc = tr.arc + simd_length(h - last.pos)
                let rel: Vec3 = (tsrWorld(h) - cam).float
                let r: Float = tr.headRadius * (1 + 0.25 * tr.headHeat)
                pts.append(TrailPoint(pos: Vec4(rel, r), info: Vec4(Float(headArc), tr.headHeat, 0, 0)))
                inst.headGlow = tr.headHeat
            }
            for s in tr.samples.reversed() {
                let age = Float(now - s.time)
                let rel: Vec3 = (tsrWorld(s.pos) - cam).float
                let spread: Float = (2.0 + 5.0 * (1 - s.smoke)) * age.squareRoot()      // thinner air diffuses faster
                let r: Float = s.radius * (1 + 0.25 * s.heat) + spread
                let g: Float = GameEngine.trailGlow(heat: s.heat, age: age)
                let sm: Float = GameEngine.trailSmoke(smoke: s.smoke, age: age)
                pts.append(TrailPoint(pos: Vec4(rel, r), info: Vec4(Float(s.arc), g, age, sm)))
            }
            inst.headArc = Float(headArc)
            inst.points = pts
            out.append(inst)
            if out.count >= 6 { break }
        }
        return out
    }
}
