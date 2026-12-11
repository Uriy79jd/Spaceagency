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
        if potFirstPerson { return moonRockTap(ray) }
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
        guard disc >= 0, -b + disc.squareRoot() > 0 else { return moonRockTap(ray) }   // a rock to pick up or toss
        pot.toggleVisor()
        UIFeedback.play(.select)
        return true
    }
}
