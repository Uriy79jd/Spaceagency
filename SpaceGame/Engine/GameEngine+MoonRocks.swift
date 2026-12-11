// GameEngine+MoonRocks.swift — Pot and the Moon's rocks (Engine/MoonRocks.swift): small rocks skip away from his boots
// and drift down in the low gravity, bigger ones he leans on and rolls with both hands, and a small one he can pick up
// with a tap (he walks over, crouches, lifts it in both hands and carries it; tap anywhere and he tosses it that way).
// Hooks: stepExplore calls stepMoonRocks after Pot's step and asks moonRockApproach for his walk to a rock; exploreTap
// calls moonRockTap; exploreFrame calls moonRockFrame for the draw list.
// Depends on: MoonRockField, MoonTerrain (frame), PotWalker (hands, crouch), Camera rays.

import Foundation
import simd

extension GameEngine {
    private var rockField: MoonRockField { MoonRockField.shared }

    // MARK: frames: his own (x right, y up, z forward, feet at the origin) ↔ the Moon's body frame

    private func potRoot(_ w: DVec3) -> Vec3 {
        let b = pot.basis
        let d = (w - pot.position).float
        return Vec3(simd_dot(d, Vec3(b.columns.0.x, b.columns.0.y, b.columns.0.z)),
                    simd_dot(d, Vec3(b.columns.1.x, b.columns.1.y, b.columns.1.z)),
                    simd_dot(d, Vec3(b.columns.2.x, b.columns.2.y, b.columns.2.z)))
    }

    private func potWorld(_ v: Vec3) -> DVec3 {
        let w = pot.basis * Vec4(v, 0)
        return pot.position + DVec3(Double(w.x), Double(w.y), Double(w.z))
    }

    /// Pot's own orientation in the Moon's body frame (to carry a rock turned with him).
    private func potQuat(_ fr: MoonTerrain.Frame) -> simd_quatd {
        let b = pot.basis
        func col(_ c: Vec4) -> DVec3 { fr.toBody(DVec3(Double(c.x), Double(c.y), Double(c.z))) }
        return simd_quatd(simd_double3x3(columns: (col(b.columns.0), col(b.columns.1), col(b.columns.2))))
    }

    // MARK: walking over to a rock he was asked to pick up

    /// The way to walk (world, length ≤ 1) while he goes to a rock to pick it up; nil otherwise.
    func moonRockApproach() -> DVec3? {
        guard let pk = rockField.pick, pk.phase == .approach, pot.realm == .moon, let m = lastMoonWorld,
              let r = rockField.rocks[pk.seed] else { return nil }
        let fr = MoonTerrain.frame(moon: m, earth: GameEngine.earthCentreWorld)
        let target = m + fr.toWorld(r.pos)
        var d = target - pot.position
        d -= pot.up * simd_dot(d, pot.up)
        let dist = simd_length(d)
        if dist < 0.6 + r.radius { return nil }
        return d / dist * (dist > 2 ? 0.75 : 0.45)
    }

    // MARK: every step

    func stepMoonRocks(_ dt: Double, moon: DVec3?) {
        let field = rockField
        guard pot.realm == .moon, let m = moon else {
            if let pk = field.pick, pk.phase == .carry || pk.phase == .toss { field.release(pk.seed, velocity: .zero, spin: .zero) }
            field.pick = nil
            field.pushBlend = max(field.pushBlend - dt * 4, 0)
            pot.handBlend = max(pot.handBlend - dt * 4, 0)
            pot.crouch = max(pot.crouch - dt * 4, 0)
            pot.pushLean = field.pushBlend
            return
        }
        let fr = MoonTerrain.frame(moon: m, earth: GameEngine.earthCentreWorld)
        let potL = fr.toBody(pot.position - m)
        field.scan(around: potL)
        field.step(dt: dt)
        // rocks landing, rolling and sliding kick up regolith like his boots (MoonDust, body frame)
        for e in field.dustEvents where e.count > 0 {
            moonDust.kick(at: e.at, up: e.up, forward: e.forward, strength: e.strength, count: min(e.count, 80))
        }
        field.dustEvents.removeAll()
        // the hollows rocks leave where they sat and the drag tracks behind them (ground decals, like his prints)
        for mk in field.groundMarks {
            var fwd = mk.to - mk.from
            fwd -= mk.up * simd_dot(fwd, mk.up)
            let len = simd_length(fwd)
            if len > 1e-4 { fwd /= len } else {
                var a = simd_cross(mk.up, DVec3(0, 0, 1))
                if simd_length(a) < 0.1 { a = simd_cross(mk.up, DVec3(1, 0, 0)) }
                fwd = simd_normalize(simd_cross(a, mk.up))
            }
            let hollow = mk.kind == .hollow
            potPrints.append(PotPrint(pos: (mk.from + mk.to) * 0.5, fwd: fwd, up: mk.up, side: 1, born: pot.time, life: 1e9,
                                      kind: hollow ? 5 : 6, depth: Float(mk.depth), seed: Double(potPrints.count % 97) * 0.618,
                                      moon: true, size: SIMD2(Float(hollow ? mk.width : len * 0.5), Float(mk.width))))
        }
        field.groundMarks.removeAll()

        // boots and body against the loose rocks
        var rng = field.rng
        let c = field.contact(pot: potL, potVel: fr.toBody(pot.velocity), onGround: pot.onGround, dt: dt, rng: &rng)
        field.rng = rng
        if simd_length(c.pushBack) > 0 { pot.position += fr.toWorld(c.pushBack) }
        if let b = c.block {
            // he walks only as fast as the rock he rolls
            let dw = fr.toWorld(b.dir)
            let vin = simd_dot(pot.velocity, dw)
            if vin > b.speed { pot.velocity -= dw * (vin - b.speed) }
        }
        if let p = c.pushing, field.pick == nil {
            field.pushTarget = p.centre
            field.pushRadius = p.radius
            field.pushBlend = min(field.pushBlend + dt * 6, 1)
        } else {
            field.pushBlend = max(field.pushBlend - dt * 3, 0)
        }

        // picking up / carrying
        var handBlend = 0.0, crouch = 0.0
        var hands: (Vec3, Vec3)? = nil
        if var pk = field.pick, let r = field.rocks[pk.seed] {
            let rr = Float(r.radius)
            let spread = Vec3(rr * 1.05 + 0.045, 0, 0)
            let carryMid = Vec3(0, 0.8, 0.3 + rr)
            pk.t += dt
            switch pk.phase {
            case .approach:
                // face it as he gets close; give up if he cannot get there
                if moonRockApproach() == nil {
                    pk.phase = .crouch; pk.t = 0
                    field.grabFrom = potRoot(m + fr.toWorld(r.pos)).double
                } else if pk.t > 8 {
                    field.pick = nil
                    break
                }
            case .crouch:
                let t = pk.t
                crouch = Double(PotWalker.smooth(0, 0.45, Float(t)) * (1 - PotWalker.smooth(0.7, 1.1, Float(t))))
                handBlend = Double(PotWalker.smooth(0, 0.3, Float(t)))
                let ground = field.grabFrom.float
                if t < 0.5 {
                    // reaching down: hands either side of the rock where it lies
                    hands = (ground - spread, ground + spread)
                    // turn to face it
                    var d = m + fr.toWorld(r.pos) - pot.position
                    d -= pot.up * simd_dot(d, pot.up)
                    if simd_length(d) > 0.05 { pot.heading = simd_normalize(pot.heading + (simd_normalize(d) - pot.heading) * min(dt * 8, 1)) }
                } else {
                    // lifted: up into his arms in front of his chest
                    if pk.t - dt < 0.5 { field.heldRel = potQuat(fr).inverse * r.rot }
                    let k = PotWalker.smooth(0.5, 1.1, Float(t))
                    let mid = ground + (carryMid - ground) * k
                    hands = (mid - spread, mid + spread)
                    field.hold(pk.seed, at: fr.toBody(potWorld(mid) - m), rotationFollow: potQuat(fr) * field.heldRel)
                    if t >= 1.1 { pk.phase = .carry; pk.t = 0 }
                }
            case .carry:
                handBlend = 1
                let mid = carryMid + Vec3(0, 0.01 * sinf(Float(pot.time) * 1.9), 0)
                hands = (mid - spread, mid + spread)
                field.hold(pk.seed, at: fr.toBody(potWorld(mid) - m), rotationFollow: potQuat(fr) * field.heldRel)
            case .toss:
                // a two-handed chest toss: he turns to where you tapped, draws the rock in and down a little,
                // then pushes it up and out and lets go at the top of the swing
                handBlend = 1
                let t = Float(pk.t)
                let dirW = fr.toWorld(field.tossDir)
                if simd_length(dirW) > 0.1 {
                    pot.heading = simd_normalize(pot.heading + (simd_normalize(dirW) - pot.heading) * min(dt * 14, 1))
                }
                let wind = carryMid + Vec3(0, -0.12, -0.12)
                let fling = Vec3(0, 1.12, 0.62 + rr)
                let mid = t < 0.16 ? carryMid + (wind - carryMid) * PotWalker.smooth(0, 0.16, t)
                                   : wind + (fling - wind) * PotWalker.smooth(0.16, 0.3, t)
                hands = (mid - spread, mid + spread)
                if t < 0.3 {
                    field.hold(pk.seed, at: fr.toBody(potWorld(mid) - m), rotationFollow: potQuat(fr) * field.heldRel)
                } else {
                    // it sails off and drifts down in the low gravity
                    let up = fr.toBody(pot.up)
                    let v = fr.toBody(pot.velocity) + field.tossDir * 3.2 + up * 2.2
                    var h = field.rng
                    func rnd() -> Double { h = MoonTerrain.next(h); return MoonTerrain.unit(h) - 0.5 }
                    field.release(pk.seed, velocity: v, spin: DVec3(rnd(), rnd(), rnd()) * 6)
                    field.rng = h
                    field.pick = nil
                    hands = (fling - spread, fling + spread)
                    handBlend = 0
                }
            }
            if field.pick != nil { field.pick = pk }
        } else if field.pick != nil {
            field.pick = nil
        }
        if hands == nil, field.pushBlend > 0.001, let pc = field.pushTarget {
            // hands flat on the rock's near face, a little apart, at about its middle
            let cr = potRoot(m + fr.toWorld(pc))
            let pr = Float(field.pushRadius)
            let y = min(max(cr.y + 0.1, 0.55), 1.05)
            let z = max(cr.z - pr * 0.85, 0.32)
            hands = (Vec3(-0.17, y, z), Vec3(0.17, y, z))
            handBlend = field.pushBlend
        }
        if let h = hands { pot.handL = h.0; pot.handR = h.1 }
        pot.handBlend += (handBlend - pot.handBlend) * min(dt * 10, 1)
        pot.crouch += (crouch - pot.crouch) * min(dt * 12, 1)
        pot.pushLean = field.pick == nil ? field.pushBlend : 0
    }

    // MARK: tapping a rock

    /// Tap on a small rock: he goes and picks it up. While he carries one, a tap anywhere tosses it that way.
    func moonRockTap(_ ray: Ray) -> Bool {
        guard pot.realm == .moon, let m = lastMoonWorld else { return false }
        let field = rockField
        let fr = MoonTerrain.frame(moon: m, earth: GameEngine.earthCentreWorld)
        func hit(_ centre: DVec3, _ r: Double) -> Double? {
            let oc = ray.origin - centre
            let b = simd_dot(oc, ray.direction)
            let c = simd_dot(oc, oc) - r * r
            let disc = b * b - c
            if disc < 0 { return nil }
            let t = -b - disc.squareRoot()
            return t > 0 ? t : nil
        }
        if var pk = field.pick, pk.phase == .carry {
            // carrying: a tap anywhere tosses it toward where you tapped (along the ground, from where he stands)
            let up = fr.toBody(pot.up)
            var d = fr.toBody(ray.direction)
            d -= up * simd_dot(d, up)
            if simd_length(d) < 0.05 { d = fr.toBody(pot.heading); d -= up * simd_dot(d, up) }
            field.tossDir = simd_length(d) > 1e-6 ? simd_normalize(d) : fr.toBody(pot.heading)
            pk.phase = .toss; pk.t = 0
            field.pick = pk
            UIFeedback.play(.select)
            return true
        }
        if field.pick != nil { return false }
        let potL = fr.toBody(pot.position - m)
        var best: (UInt32, Double)? = nil
        for r in field.rocks.values where r.radius <= MoonRockField.pickMax && r.state != .held && simd_length(r.pos - potL) < 7 {
            if let t = hit(m + fr.toWorld(r.pos), r.radius * 1.3 + 0.12), t < (best?.1 ?? .infinity) { best = (r.seed, t) }
        }
        guard let b = best else { return false }
        field.pick = (b.0, .approach, 0)
        UIFeedback.play(.select)
        return true
    }

    // MARK: drawing

    func moonRockFrame(into f: inout FrameState, cam: DVec3) {
        f.looseMoonRocks = []
        guard pot.realm == .moon, let m = lastMoonWorld else { return }
        let fr = MoonTerrain.frame(moon: m, earth: GameEngine.earthCentreWorld)
        let rotW = fr.rotation
        for r in rockField.rocks.values {
            let w = m + fr.toWorld(r.pos) - cam
            if simd_length(w) > 80 { continue }
            let q = simd_quatf(ix: Float(r.rot.imag.x), iy: Float(r.rot.imag.y), iz: Float(r.rot.imag.z), r: Float(r.rot.real))
            // mesh: body-frame offsets about the rock's centre (Renderer+MoonRocks); turned by its roll, then into the world
            let model = float4x4(translation: w.float) * rotW * float4x4(q)
            f.looseMoonRocks.append(LooseRockDraw(seed: r.seed, radius: r.radius, restCentre: r.restCentre, model: model))
        }
    }
}
