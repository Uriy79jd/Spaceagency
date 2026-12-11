// GameEngine+Cabin.swift — Pot inside a crew cabin (Parts/CraftCabinMesh.swift: decks, central ladder through the
// hatches, seats, sleeping pods, lockers). Entered from the flight HUD ("Go inside") or by Pot tapping the cabin of
// the craft on the pad. It runs as part of the explore mode (ExploreHUD controls, pinch for first / third person),
// with Pot's motion worked out in the cabin's own frame and carried along with the craft wherever it is:
//   • on the pad, landed on the Moon or a planet, or under thrust: he walks on the deck floors, climbs the ladder
//     (Up / Down beside it) and can fall back through an open hatch. The weight he feels is the craft's support or
//     its sensed acceleration along the cabin axis (FlightBody.nonGravAccelBody), so a burn presses him to the floor.
//   • coasting (orbit, transfer): nothing presses him anywhere, so he floats: the stick moves him the way he looks,
//     Up / Down along the cabin, and he drifts on until the walls, floors or a hatch rim stop him.
// The cabin lights (a spot from the deck ceiling + a fill lamp) use Pot's floodlight / lamp slots (PotLight.h).

import Foundation
import simd

/// Pot's visit to one crew cabin: the cabin layout (same numbers as CraftCabinMesh.crewCabin) and his state in its
/// frame (origin on the axis at the cabin base, +Y up the cabin).
struct CabinVisit {
    var partID: Int
    var ri: Double                      // inner wall radius
    var base: Double                    // lowest floor (top of the equipment bay)
    var top: Double                     // where the ceiling dome starts
    var decks: Int
    var deckH: Double
    var hatchR: Double                  // hatch hole radius in decks 1…
    var ladX: Double                    // the ladder's x (it runs up through the hatches)
    var local = DVec3.zero              // Pot's feet, cabin frame
    var vel = DVec3.zero                // cabin frame m/s
    var heading = DVec3(0, 0, 1)        // cabin frame, unit
    var climbing = false
    var floating = false
    var standing = true
    var weight = 9.81                   // m/s² felt along −Y (0 floating)
    var air = 0.0
    var fromPad = false                 // came in from the pad on foot (leaving puts him back outside)

    static let bodyH = 1.85             // Pot's height, feet to helmet top
    static let wallGap = 0.42           // how close his middle gets to the wall (lockers, pods, his pack)

    init(part p: CraftPart, id: Int) {
        partID = id
        let r = Float(max(p.radius, 0.8)), H = Float(max(p.height, 2.2))
        let riF = r - 0.09
        let domeH = min(r * 0.35, H * 0.22)
        let Hb = H - domeH
        let baseF = min(p.cabinFloorBase, Hb * 0.3)
        ri = Double(riF)
        base = Double(baseF)
        top = Double(Hb)
        decks = p.cabinDecks
        deckH = Double((Hb - baseF) / Float(p.cabinDecks))
        hatchR = Double(min(0.5, riF * 0.3))
        ladX = hatchR * 0.55
        local = DVec3(0, base, -min(1.0, ri * 0.4))
    }

    func floorY(_ k: Int) -> Double { base + Double(k) * deckH }
    /// The deck his feet are on or above (0 … decks − 1).
    func deck(_ y: Double) -> Int { min(max(Int(floor((y - base + 0.05) / max(deckH, 0.5))), 0), decks - 1) }
    /// Whether a floor holds him at radius r: the lowest one everywhere, the upper ones outside the hatch hole
    /// (his boots reach a little over the collar).
    func floorHolds(_ k: Int, r: Double) -> Bool { k == 0 || r >= hatchR - 0.18 }
    var maxR: Double { max(ri - CabinVisit.wallGap, 0.2) }
}

extension GameEngine {

    /// The flown craft's crew cabins (builder part ids), for the flight HUD's "Go inside" button.
    func craftCabinIDs() -> [Int] {
        guard let plan = tsrPlan else { return [] }
        return plan.placements.keys.sorted().filter { plan.craft.part($0)?.kind == .crewCabin }
    }

    /// A placed part's frame now (world origin, part → pad-frame rotation) and the flight body carrying it.
    func craftPartWorldPose(_ id: Int) -> (origin: DVec3, rot: simd_quatd, body: FlightBody?)? {
        guard let f = tsr, let plan = tsrPlan, let pl = plan.placements[id] else { return nil }
        guard let p = f.segmentPoses()[pl.segment] else { return nil }
        let origin = tsrWorld(p.position + simd_act(p.orientation, pl.pose.position))
        let rot = p.orientation * pl.pose.rotation
        let body = f.bodies.first { b in b.segments.contains { $0.name == pl.segment } }
        return (origin, rot, body)
    }

    /// Puts Pot inside a crew cabin of the flown craft (the first one when no id is given).
    func enterCabin(_ id: Int? = nil, fromPad: Bool = false) {
        guard tsrMode, let cid = id ?? craftCabinIDs().first, let plan = tsrPlan, let part = plan.craft.part(cid),
              craftPartWorldPose(cid) != nil else { return }
        hideMenu()
        tsrSetWarp(1)
        var v = CabinVisit(part: part, id: cid)
        v.heading = simd_normalize(DVec3(0, 0, 1))
        v.fromPad = fromPad
        cabinVisit = v
        explore = .pad
        ui.explore = ExploreSpot.pad.rawValue
        ui.inCabin = true
        ui.tsrSelected = nil
        potStick = .zero
        potUp = false
        potDown = false
        potJumpRequest = false
        camera.override = nil
        camera.overrideFov = nil
        camera.distanceGoal = nil
        camera.screenOffset = .zero
        camera.mapBlend = 0
        ui.tsrMapBlend = 0
        pot.placed = true
        pot.velocity = .zero
        pot.swim = 0
        pot.jet = 0
        pot.inWater = false
        pot.underwater = false
        stepCabin(0)
        camera.frame = GameEngine.upFrame(pot.up)
        camera.yaw = behindYaw()
        camera.distance = min(1.6, cabinCameraMax(v))
        camera.pitch = 0.25
        potFirstPerson = false
        frameExploreCamera()
        UIFeedback.play(.select)
    }

    /// Third-person camera reach inside the cabin (it stays inside the walls).
    func cabinCameraMax(_ v: CabinVisit) -> Double { max(1.2, min(2.2, v.ri * 0.85)) }

    /// Tap on the craft from outside (Pot exploring on the pad): its crew cabin, if the ray hits the cabin's cylinder
    /// and Pot is standing near the craft, takes him inside.
    func cabinTap(_ ray: Ray) -> Bool {
        guard cabinVisit == nil, tsrPlan != nil else { return false }
        for id in craftCabinIDs() {
            guard let wp = craftPartWorldPose(id), let part = tsrPlan?.craft.part(id) else { continue }
            guard simd_length(pot.position - wp.origin) < 40 + part.height else { continue }
            // the ray in the cabin's frame against its cylinder (radius, base … height)
            let inv = wp.rot.inverse
            let o = simd_act(inv, ray.origin - wp.origin), d = simd_act(inv, ray.direction)
            let r = part.radius + 0.3
            let a = d.x * d.x + d.z * d.z
            guard a > 1e-9 else { continue }
            let b = 2 * (o.x * d.x + o.z * d.z), c = o.x * o.x + o.z * o.z - r * r
            let disc = b * b - 4 * a * c
            guard disc >= 0 else { continue }
            let t = (-b - disc.squareRoot()) / (2 * a)
            guard t > 0 else { continue }
            let y = o.y + d.y * t
            if y > -0.3 && y < part.height + 0.6 {
                enterCabin(id, fromPad: true)
                return true
            }
        }
        return false
    }

    /// Fixed step inside the cabin (stepExplore hands over here while cabinVisit is set).
    func stepCabin(_ dt: Double) {
        guard var v = cabinVisit, let wp = craftPartWorldPose(v.partID) else {
            if cabinVisit != nil { leaveExplore() }
            return
        }
        let rot = wp.rot
        let inv = rot.inverse
        let axisW = simd_act(rot, DVec3(0, 1, 0))
        // what presses him to the floor: the ground holding the craft up, or its own thrust / drag along the cabin;
        // nothing while it coasts
        var weight = 0.0
        if let b = wp.body, let f = tsr {
            if b.held || b.resting || b.touching {
                var g = PotWalker.gravity
                if let m = moonWorld(), simd_length(wp.origin - m) < CelestialBody.moon.radius + 60_000 { g = 1.62 }
                weight = g * max(simd_dot(axisW, simd_normalize(wp.origin - GameEngine.earthCentreWorld)), 0.3)
            } else {
                let sensed = simd_act(OrbitFrames.padOrientation(b.orientation, time: f.time), b.nonGravAccelBody)
                weight = max(simd_dot(sensed, axisW), 0)
            }
        }
        // ease between floating and standing so a short burn does not snap him to the floor
        v.weight = dt == 0 ? weight : v.weight + (weight - v.weight) * min(1, dt * 4)
        v.floating = v.weight < 0.35

        // controls in the cabin frame: the stick goes the way the camera looks
        var fwd = simd_act(inv, exploreViewDir)
        if simd_length(fwd) < 1e-6 { fwd = v.heading }
        fwd = simd_normalize(fwd)
        let stick = DVec3(Double(potStick.x), 0, Double(potStick.y))
        let mag = min(simd_length(stick), 1)
        let upHeld = potUp, downHeld = potDown
        var p = v.local

        if v.floating {
            // ---- weightless: move the way he looks, Up / Down along the cabin, slow drift and gentle stops
            v.climbing = false
            v.standing = false
            let right = simd_normalize(simd_cross(fwd, DVec3(0, 1, 0)) + DVec3(1e-6, 0, 0))
            var want = (fwd * stick.z + right * stick.x) * 1.3
            want.y += (upHeld ? 1.0 : 0) - (downHeld ? 1.0 : 0)
            if mag > 0.05 || upHeld || downHeld {
                v.vel += (want - v.vel) * min(1, dt * 2.0)
            } else {
                v.vel *= exp(-dt * 0.35)                   // a push off and he drifts; handholds slowly stop him
            }
            if potJumpRequest { v.vel += fwd * 1.5 }         // push off the wall the way he looks
            p += v.vel * dt
            // floors between decks stop him unless he is going through a hatch
            let inHatch = simd_length(SIMD2(p.x, p.z)) < v.hatchR - 0.08
            if !inHatch {
                let k = v.deck(v.local.y)
                let lo = v.floorY(k) + 0.02
                let hi = (k == v.decks - 1 ? v.top : v.floorY(k + 1) - 0.1) - CabinVisit.bodyH
                if p.y < lo { p.y = lo; v.vel.y = abs(v.vel.y) * 0.2 }
                if p.y > max(hi, lo) { p.y = max(hi, lo); v.vel.y = -abs(v.vel.y) * 0.2 }
            }
            p.y = min(max(p.y, v.base + 0.02), max(v.top - CabinVisit.bodyH, v.base + 0.02))
            v.air += dt
        } else {
            // ---- weight along −Y: walk the decks, climb the ladder, fall through a hatch
            let fH = simd_length(SIMD2(fwd.x, fwd.z)) > 1e-4 ? simd_normalize(DVec3(fwd.x, 0, fwd.z)) : v.heading
            let rightH = simd_cross(fH, DVec3(0, 1, 0))
            let dir = fH * stick.z + rightH * stick.x
            let dLad = simd_length(SIMD2(p.x - v.ladX, p.z))
            if !v.climbing && dLad < 0.6 && (upHeld || (downHeld && v.standing && v.deck(p.y) > 0)) {
                v.climbing = true                           // grab the ladder
                v.standing = false
            }
            if v.climbing {
                // on the ladder: Up / Down climb, the stick steps off once he is level with a deck
                let target = DVec3(v.ladX - 0.34, p.y, 0)
                p.x += (target.x - p.x) * min(1, dt * 8)
                p.z += (target.z - p.z) * min(1, dt * 8)
                v.vel = DVec3(0, (upHeld ? 1.0 : 0) - (downHeld ? 1.0 : 0), 0)
                p.y += v.vel.y * dt
                p.y = min(max(p.y, v.base), max(v.top - CabinVisit.bodyH, v.base))
                v.heading = DVec3(1, 0, 0)
                let k = v.deck(p.y)
                let level = abs(p.y - v.floorY(k)) < 0.25
                if mag > 0.3 && level && !upHeld && !downHeld {
                    v.climbing = false                      // step off onto the deck, out past the hatch rim
                    p.y = v.floorY(k)
                    let out = simd_length(SIMD2(dir.x, dir.z)) > 1e-4 ? simd_normalize(dir) : DVec3(-1, 0, 0)
                    let rr = max(v.hatchR + 0.05, simd_length(SIMD2(p.x, p.z)))
                    p.x = out.x * rr
                    p.z = out.z * rr
                    v.vel = .zero
                    v.standing = true
                }
                v.air = 0
            } else {
                let speed = mag < 0.85 ? 1.3 * min(mag / 0.6, 1) : 2.2
                let want = (mag > 1e-3 ? dir / max(simd_length(dir), 1e-6) : DVec3.zero) * speed
                var vH = DVec3(v.vel.x, 0, v.vel.z)
                vH += (want - vH) * min(1, dt * (v.standing ? 10 : 1.5))
                var vy = v.vel.y
                if v.standing && potJumpRequest { vy = 2.4; v.standing = false }   // the same push goes higher on the Moon
                if !v.standing { vy -= v.weight * dt }
                v.vel = DVec3(vH.x, vy, vH.z)
                let y0 = p.y
                p += v.vel * dt
                // land on the floor under him (an upper floor only outside its hatch hole)
                let r = simd_length(SIMD2(p.x, p.z))
                var support = v.base
                for k in stride(from: v.decks - 1, through: 0, by: -1) where v.floorY(k) <= y0 + 0.05 && v.floorHolds(k, r: r) {
                    support = v.floorY(k)
                    break
                }
                if p.y <= support {
                    p.y = support
                    v.vel.y = 0
                    v.standing = true
                    v.air = 0
                } else {
                    // walked off into the hatch: he drops to the deck below
                    v.standing = false
                    v.air += dt
                }
                // head against the deck above (or the dome)
                let k = v.deck(max(p.y, v.base))
                let ceil = (k == v.decks - 1 ? v.top : v.floorY(k + 1) - 0.1) - CabinVisit.bodyH
                let rr = simd_length(SIMD2(p.x, p.z))
                if p.y > ceil && !(rr < v.hatchR - 0.1 && k < v.decks - 1) {
                    p.y = max(ceil, support)
                    v.vel.y = min(v.vel.y, 0)
                }
                if simd_length(SIMD2(vH.x, vH.z)) > 0.2 { v.heading = simd_normalize(DVec3(vH.x, 0, vH.z)) }
            }
        }
        // the wall (and what stands against it)
        let r1 = simd_length(SIMD2(p.x, p.z))
        if r1 > v.maxR {
            let n = DVec3(p.x / r1, 0, p.z / r1)
            p.x = n.x * v.maxR
            p.z = n.z * v.maxR
            let vn = simd_dot(v.vel, n)
            if vn > 0 { v.vel -= n * vn * (v.floating ? 1.2 : 1.0) }
        }
        if potFirstPerson {
            let fh = DVec3(fwd.x, 0, fwd.z)
            if simd_length(fh) > 1e-3 { v.heading = simd_normalize(fh) }
        } else if v.floating && simd_length(DVec3(v.vel.x, 0, v.vel.z)) > 0.15 {
            v.heading = simd_normalize(DVec3(v.vel.x, 0, v.vel.z))
        }
        v.local = p
        cabinVisit = v
        potJumpRequest = false

        // Pot rides along with the cabin: world position, up and facing from the cabin frame
        pot.position = wp.origin + simd_act(rot, p)
        pot.up = axisW
        pot.heading = simd_normalize(simd_act(rot, v.heading))
        pot.velocity = simd_act(rot, v.vel)
        // the Moon where the sky is drawn from (applySky reads lastMoonWorld while exploring)
        let moonNow = moonWorld()
        lastMoonWorld = moonNow
        if v.floating {
            pot.realm = .space
        } else if let m = moonNow, simd_length(pot.position - m) < CelestialBody.moon.radius + 60_000 {
            pot.realm = .moon
        } else {
            pot.realm = .earth
        }
        pot.onGround = v.standing || v.climbing
        pot.air = v.floating ? 0.15 : v.air
        pot.jet = 0
        pot.time += dt
        // walk cycle (and stepping legs on the ladder)
        let sp = v.climbing ? abs(v.vel.y) * 1.2 : (v.standing ? simd_length(SIMD2(v.vel.x, v.vel.z)) : 0)
        let st: Double = min(sp / PotWalker.walkSpeed, 1) + max(0, (sp - PotWalker.walkSpeed) / (PotWalker.runSpeed - PotWalker.walkSpeed))
        pot.stride += (min(st, 2) - pot.stride) * min(1, dt * 8)
        if pot.onGround { pot.gait += dt * sp / 0.62 * Double.pi }
        if pot.visorT < 1 { pot.visorT = min(pot.visorT + dt / 1.8, 1) }   // same pace as PotWalker.step
    }

    /// Cabin lights for the frame: a wide spot from the middle of the deck ceiling he is on and a fill lamp at head
    /// height (the slots Pot's floodlights and helmet lamp use outdoors).
    func cabinLights(into f: inout FrameState, cam: DVec3) {
        guard let v = cabinVisit, let wp = craftPartWorldPose(v.partID) else { return }
        let k = v.deck(v.local.y)
        let ceilY = (k == v.decks - 1 ? v.top : v.floorY(k + 1) - 0.1) - 0.2
        let lamp = wp.origin + simd_act(wp.rot, DVec3(0, ceilY, 0))
        let down = simd_act(wp.rot, DVec3(0, -1, 0))
        f.potFlood = (Vec4((lamp - cam).float, 14), Vec4(down.float, cosf(78 * .pi / 180)))
        let fill = wp.origin + simd_act(wp.rot, DVec3(0, v.floorY(k) + 1.4, 0))
        f.potLamp = Vec4((fill - cam).float, Float(3.5 + 0.6 * v.ri))
        pot.lightsOn = false
    }

    /// HUD line inside the cabin.
    func cabinInfoText() -> String {
        guard let v = cabinVisit else { return "" }
        let deck = "Deck \(v.deck(v.local.y) + 1) of \(v.decks)"
        if v.floating { return deck + " · weightless" }
        if v.climbing { return deck + " · on the ladder" }
        return deck + String(format: " · %.1f g", v.weight / 9.80665)
    }
}
