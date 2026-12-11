// Builder+HeatShield.swift — the one-side heat shield in the builder (HeatShield.swift): drop the Heat tiles item on
// a part (or tap it: the side facing the camera) and every tile-able part is tiled on that side; the inspector turns a
// part's tiles off / on, turns the side and sets how wide it wraps; body flaps go on in pairs at the shield's edges.
// Depends on: Craft.heatShield / applyHeatShield / tileSide (Physics/HeatShield.swift), Builder (Builder.swift).
// Foundation + simd only.

import Foundation
import simd

extension Builder {

    /// Tile the craft on the side facing craft-frame azimuth `a` (keeps the current arc). `on`: the part the tiles
    /// were dropped on gets its tiles back if the player had taken them off.
    func setHeatShieldSide(_ a: Double, on id: Int? = nil) {
        guard !craft.parts.isEmpty else { say("Build a rocket first, then put heat tiles on one side"); return }
        guard craft.parts.contains(where: { $0.kind.tileable }) else { say("Heat tiles go on tanks, nose cones, cabins, interstages and flaps"); return }
        pushUndo()
        let arc: Double = craft.heatShield?.arc ?? Double.pi
        let first: Bool = craft.heatShield == nil
        craft.heatShield = HeatShieldSide(azimuth: a, arc: arc)
        if let i = id, craft.part(i)?.tiled == false { craft.edit(i) { $0.tiled = nil } }
        commit(first ? "Heat tiles on this side of every part" : "Heat tiles moved to this side")
    }

    /// Heat tiles dropped where `ray` hits the craft: that side of the part under the finger.
    func dropHeatTiles(_ ray: Ray) {
        guard let h = pick(ray) else { say("Drop the heat tiles on the side of a part"); return }
        guard let a = craft.tileSide(of: h.id, at: h.point - origin, poses: poses) else { return }
        setHeatShieldSide(a, on: h.id)
        selected = h.id
        weldAt(h.id)
    }

    /// Heat tiles tapped in the tray: the side of the rocket facing the camera at `eye` (world).
    func tapHeatTiles(eye: DVec3) {
        let d: DVec3 = eye - origin
        let a: Double = abs(d.x) + abs(d.z) > 1e-6 ? atan2(d.z, d.x) : 0
        setHeatShieldSide(a)
    }

    /// Inspector: this part's tiles on / off (symmetry siblings follow).
    func setPartTiles(_ on: Bool) {
        guard let s = selected, let p = craft.part(s), p.kind.tileable else { return }
        pushUndo()
        if on && craft.heatShield == nil {
            // no side yet: start one facing this part's outside (its own +X), so the toggle always shows tiles
            craft.heatShield = HeatShieldSide(azimuth: craft.tileSide(of: s, at: poses[s]?.point(DVec3(1, 0, 0)) ?? .zero, poses: poses) ?? 0)
        }
        for id in siblings(s) { craft.edit(id) { $0.tiled = on ? nil : false } }
        commit(on ? "Tiles on" : "Tiles off this part")
    }

    /// Inspector: turn the tiled side round the rocket by `deg` degrees.
    func rotateHeatShield(_ deg: Double) {
        guard var hs = craft.heatShield else { return }
        pushUndo()
        hs.azimuth = atan2(sin(hs.azimuth + deg * Double.pi / 180), cos(hs.azimuth + deg * Double.pi / 180))
        craft.heatShield = hs
        commit()
    }

    /// Inspector: how far round the rocket the tiles wrap (rad).
    func setHeatShieldArc(_ arc: Double) {
        guard var hs = craft.heatShield else { return }
        pushUndo()
        hs.arc = min(max(arc, Double.pi / 3), 2 * Double.pi)
        craft.heatShield = hs
        commit("Tiles wrap \(hs.arcDegrees)°")
    }

    /// Inspector: take every tile off the craft.
    func removeHeatShield() {
        guard craft.heatShield != nil else { return }
        pushUndo()
        craft.heatShield = nil
        for p in craft.parts where p.tiled != nil { craft.edit(p.id) { $0.tiled = nil } }
        commit("Heat tiles removed")
    }

    /// Where a new pair of body flaps goes: the craft's tiled side ± 90° (the flaps' faces then look the way the
    /// tiles do, as on a belly-flop ship), or across the rocket when it has no tiled side yet.
    func flapTheta(on parent: Int) -> Double {
        guard let hs = craft.heatShield, let pose = poses[parent] else { return 0 }
        // parent-frame angle of the shield's edge (+90° from its centre)
        let edge = DVec3(cos(hs.azimuth + Double.pi / 2), 0, sin(hs.azimuth + Double.pi / 2))
        let d: DVec3 = simd_act(pose.rotation.inverse, edge)
        return atan2(d.z, d.x)
    }
}
