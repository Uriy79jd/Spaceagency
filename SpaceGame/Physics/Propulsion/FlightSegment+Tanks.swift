// FlightSegment+Tanks.swift — a flight segment's propellant tanks: building them from the segment spec, the per-role
// totals (`lox` / `ch4`: every existing reader keeps working), draining / filling in tank order, and the
// PropellantMassSample list the rigid-body side reads.
// Depends on: FlightSegment (FlightBody.swift), FlightTank, TankSpec. Foundation + simd only.

import Foundation
import simd

extension FlightSegment {
    /// Tank specs of a segment: its detailed layout (builder crafts) or one oxidiser + one fuel tank from the aggregate
    /// `lox` / `ch4` specs (the TSR preset). Order = drain order, oxidiser first per pair.
    static func makeTanks(_ spec: StackAssembly.SegmentSpec) -> [TankSpec] {
        if !spec.tankLayout.isEmpty {
            return spec.tankLayout.sorted { ($0.header ? 1 : 0, $0.drainOrder, $0.role == .oxidizer ? 0 : 1) < ($1.header ? 1 : 0, $1.drainOrder, $1.role == .oxidizer ? 0 : 1) }
        }
        guard let tl = spec.lox, let tc = spec.ch4 else { return [] }
        return [TankSpec.from(tl, id: spec.name + ".lox", role: .oxidizer, drainOrder: 0),
                TankSpec.from(tc, id: spec.name + ".ch4", role: .fuel, drainOrder: 0)]
    }

    /// Oxidiser on board (kg), every tank. Setting it drains (top → bottom, header tanks last) or fills.
    var lox: Double {
        get { total(.oxidizer) }
        set { setTotal(.oxidizer, newValue) }
    }
    /// Fuel on board (kg) — CH4, RP-1 or LH2 by the stage's family (the name is historical).
    var ch4: Double {
        get { total(.fuel) }
        set { setTotal(.fuel, newValue) }
    }

    func tanks(_ role: TankRole) -> [FlightTank] { tanks.filter { $0.spec.role == role } }

    func total(_ role: TankRole) -> Double {
        var m = 0.0
        for t in tanks where t.spec.role == role { m += t.mass }
        return m
    }

    func capacity(_ role: TankRole) -> Double {
        var m = 0.0
        for t in tanks where t.spec.role == role { m += t.spec.capacity }
        return m
    }

    private func setTotal(_ role: TankRole, _ value: Double) {
        let list = tanks(role)
        if list.isEmpty { return }
        if list.count == 1 { list[0].mass = max(0, value); return }
        var delta: Double = value - total(role)
        if delta < 0 {
            for t in list where delta < 0 {                       // already in drain order, headers last
                let take: Double = min(t.mass, -delta)
                t.mass -= take
                delta += take
            }
        } else if delta > 0 {
            for t in list where delta > 0 {
                let room: Double = max(t.spec.capacity - t.mass, 0)
                let put: Double = min(room, delta)
                t.mass += put
                delta -= put
            }
        }
    }

    /// Per-tank mass reports (segment frame) for the rigid-body side (read through `propellantSamples()`).
    var tankSamples: [PropellantMassSample] {
        tanks.map { $0.sample(segment: name) }
    }
}
