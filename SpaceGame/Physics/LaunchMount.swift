// LaunchMount.swift — the TSR launch mount as the sim sees it (Foundation + simd only): Starbase Pad B style, a massive
// square concrete plinth straddling a flame trench that runs through it east–west, a steel deck on top with a round
// engine opening, and a ring of hold-down clamps the booster stands on. One source of truth for the seat height
// (OrbitFrames.mountHeight), the ground contact under the vehicle (FlightGround) and the pad meshes
// (Renderer/LaunchPadMesh.swift, FlameTrenchMesh.swift), so what the rocket stands on is what is drawn.
//
// Pad frame: origin = pad centre on the apron (grade, y = 0), +Y up, x east, z south. The trench runs along x (exhaust
// out both ends), the lattice tower stands north of the plinth (−z), the beach is to the SSE.

import Foundation
import simd

enum LaunchMount {
    // MARK: plinth (massive concrete block, straddles the trench)
    static let plinthHalf = 16.0               // 32 × 32 m footprint
    static let deckTop = 16.6                  // steel deck top above grade
    static let deckSteel = 0.6                 // steel deck plate + girders on the concrete
    static let bridgeBottom = 12.4             // underside of the concrete bridge over the trench
    // MARK: engine opening + hold-down ring
    static let openingRadius = 4.6             // round opening through the deck (≈ 9.2 m ring, Starbase scale)
    static let clampCount = 20
    static let clampRadius = 3.75              // clamp-box centres
    static let clampHeight = 1.4               // clamp boxes stand this tall on the hold-down ring
    /// Booster aft plane (vehicle origin) on the clamp seats. The TSR is Ø5.8 m, so its skirt (r = 2.9) sits on the
    /// inner jaws of the 20 clamps; the 9-engine ring (r ≤ 2.66 incl. bells) passes through `seatInner`.
    static var seatHeight: Double { deckTop + clampHeight }     // 18.0 m
    static let seatInner = 2.72
    /// The clamps hold the skirt 1 cm proud of the seat collider, so a released stack lifts off without a contact
    /// episode (and the nominal flight is not perturbed); a stack that settles back lands 1 cm lower.
    static let seatGap = 0.01
    static let seatOuter = openingRadius
    // MARK: flame trench (runs ±x through the plinth; half-widths are across z)
    static let trenchHalfWidth = 7.0           // floor / wall foot half-width under the plinth
    static let trenchTopHalfWidth = 13.0       // angled concrete walls open out to this at grade outside the plinth
    static let trenchFloor = -10.0             // floor below grade
    static let trenchHalfLength = 78.0         // along x from the pad centre (ends ramp up to grade)
    static let trenchEndRamp = 18.0            // the floor climbs back to grade over the last 18 m of each end
    // MARK: deflector (two water-cooled steel quarter-pipes back to back under the opening, flow out ±x)
    static let deflectorCrest = 1.5            // crest of the ribbed deflector (header manifold) under the opening
    static let deflectorRun = 24.0             // each ramp sweeps from the crest to the trench floor over this run

    /// Height of the mount's top surface at pad-frame (x, z), or nil where there is no mount (open trench, the
    /// engine opening inside the clamp ring, or outside the plinth).
    static func topHeight(x: Double, z: Double) -> Double? {
        if abs(x) > plinthHalf || abs(z) > plinthHalf { return nil }
        let r = (x * x + z * z).squareRoot()
        if r < seatInner { return nil }                               // engine opening: open to the trench
        if r <= seatOuter { return seatHeight - seatGap }             // hold-down ring + clamp seats
        return deckTop
    }

    /// Contact with the mount for a pad-frame point: clearance above the top surface (negative = penetrating) and the
    /// surface normal. Only near the top (a point more than 2.5 m under it is beside or under the block, not on it).
    static func contact(_ p: DVec3) -> (clearance: Double, normal: DVec3)? {
        guard let top = topHeight(x: p.x, z: p.z) else { return nil }
        let c = p.y - top
        if c < -2.5 { return nil }
        return (c, DVec3(0, 1, 0))
    }

    /// Height of the deflector surface at distance |x| from the crest: a concave quarter-ellipse (a quarter-pipe),
    /// ~65° steep just off the crest under the engines, flattening tangentially onto the trench floor at `deflectorRun`.
    /// Shared by the deflector mesh, the plume / particle SDF and the deluge emitters.
    static func deflectorHeight(x: Double) -> Double {
        let a = deflectorArcStart
        let u: Double = min(abs(x) / deflectorRun, 1)
        let t: Double = a + (1 - a) * u
        let fa: Double = (1 - (1 - a) * (1 - a)).squareRoot()
        let ft: Double = (1 - (1 - t) * (1 - t)).squareRoot()
        let s: Double = (ft - fa) / (1 - fa)
        return deflectorCrest - (deflectorCrest - trenchFloor) * s
    }
    /// Where on the quarter-ellipse the ramp starts (0 = vertical at the crest; 0.02 ≈ 65°).
    static let deflectorArcStart = 0.02

    /// Trench floor height at distance |x| along the trench (flat, then the end ramps back up to grade).
    static func trenchFloorHeight(x: Double) -> Double {
        let a = abs(x)
        let r0 = trenchHalfLength - trenchEndRamp
        if a <= r0 { return trenchFloor }
        return trenchFloor * (1 - min((a - r0) / trenchEndRamp, 1))
    }
    /// Half-width (across z) of the open trench at height y (angled precast walls: trenchHalfWidth at the floor,
    /// trenchTopHalfWidth at grade).
    static func openTrenchHalfWidth(atY y: Double) -> Double {
        let t: Double = min(max((y - trenchFloor) / -trenchFloor, 0), 1)
        return trenchHalfWidth + (trenchTopHalfWidth - trenchHalfWidth) * t
    }
}
