// GameEngine+PotInteract.swift — things you do with Pot by tapping while exploring: tap his helmet and he lowers his
// gold sun visor with his hands (tap again: he lifts it). On the Moon, tap a small rock and he picks it up (tap it
// again: he tosses it; GameEngine+MoonRocks).
// Depends on: PotWalker (Engine/Pot.swift), PotGear (helmet layout), Camera rays.

import Foundation
import simd
import CoreGraphics

extension GameEngine {
    /// A tap in the 3D view while exploring. Returns true if it did something.
    @discardableResult
    func exploreTap(at p: CGPoint) -> Bool {
        guard explore != nil else { return false }
        let ray = camera.ray(at: p, viewSize: viewSize)
        // carrying a rock: any tap throws it (checked before the helmet, which sits just above the rock in his arms)
        if let pk = MoonRockField.shared.pick, pk.phase == .carry { return moonRockTap(ray) }
        if potFirstPerson { return cabinVisit == nil ? moonRockTap(ray) : false }
        // the helmet's centre in the world, as he is posed now (leaning, banking, bobbing)
        let body = pot.pose(firstPerson: false).body
        let hc = body * Vec4(PotGear.helmetCentre, 1)
        let local = pot.basis * Vec4(hc.x, hc.y, hc.z, 0)
        let centre = pot.position + DVec3(Double(local.x), Double(local.y), Double(local.z))
        // ray against a sphere a little bigger than the helmet shell (easy to hit on a phone screen)
        let r = 0.36
        let oc = ray.origin - centre
        let b = simd_dot(oc, ray.direction)
        let c = simd_dot(oc, oc) - r * r
        let disc = b * b - c
        guard disc >= 0, -b + disc.squareRoot() > 0 else {
            if cabinVisit != nil { return false }                                  // inside a cabin: only the visor
            if cabinTap(ray) { return true }                                       // a crew cabin: go inside (GameEngine+Cabin)
            if standTap(ray) { return true }                                       // the test stand: engine picker
            return moonRockTap(ray)                                                // a rock to pick up or toss
        }
        pot.toggleVisor()
        UIFeedback.play(.select)
        return true
    }

    /// Pot taps the McGregor test stand (legs, deck, access tower; world frame, the stand at the world origin)
    /// while standing near it: he walks off and the stand scene opens with the engine picker up.
    func standTap(_ ray: Ray) -> Bool {
        guard explore == .pad else { return false }
        let lx = Double(TestSiteMesh.legX), lz = Double(TestSiteMesh.legZ)
        let lo = DVec3(-lx - 6.4, 0, -lz - 2.0)
        let hi = DVec3(lx + 2.0, Double(TestSiteMesh.deckTop) + 4.0, lz + 2.0)
        // Pot has to be at the stand (about the length of a football field), not tapping it from across the site
        let near = simd_length(DVec3(pot.position.x, 0, pot.position.z))
        guard near < 90 else { return false }
        guard let t = intersectAABB(ray: ray, minB: lo, maxB: hi), t < 2_000 else { return false }
        UIFeedback.play(.select)
        leaveExplore()
        setScene(outdoor: true)
        ui.showStandPicker = ui.site == "stand"
        return true
    }
}
