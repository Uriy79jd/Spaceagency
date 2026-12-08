// FlightEnvironment.swift — per-segment entry-heating + water state (SegmentEnv) and the per-body layout of hull
// sections along the body axis (BodyLayout), shared by FlightSim+Heating.swift and FlightWater.swift.
// SegmentEnv is keyed by segment NAME in FlightSim.segEnv: separation re-creates FlightSegment objects as copies, the
// name is stable, so a section's temperature / ablator / flooding follows the piece through every staging event.
// Depends on: HullSection (Parts/HullSections.swift), HeatingModel.Skin, Hydro.SectionWater. Foundation + simd only.

import Foundation
import simd

/// Entry-heating + water state of one flight segment, one entry per hull section.
final class SegmentEnv {
    let name: String
    let sections: [HullSection]
    var skins: [HeatingModel.Skin]
    var water: [Hydro.SectionWater]
    /// Dry mass lost (kg): ablation + burn-up. Copied onto FlightSegment.massLoss every step.
    var massLoss = 0.0
    var ablated = 0.0                 // kg of ablator / tile spent (part of massLoss)
    /// Structural failure (heat or slamming): the segment is a wreck (broken up).
    var destroyed = false
    /// Burnt up in the atmosphere: nothing left to draw (FlightSim.segmentPoses skips it).
    var burnedUp = false
    /// Exploded / broken apart on impact (FlightSim+Crash): replaced by debris, not drawn, its body parked.
    var shattered = false
    let dryMass: Double

    init(name: String, sections: [HullSection], dryMass: Double, startK: Double = 290) {
        self.name = name
        self.sections = sections
        self.dryMass = dryMass
        skins = sections.map { s in
            var k = HeatingModel.Skin()
            k.temp = startK
            k.peakTemp = startK
            k.ablator = s.ablator
            return k
        }
        water = sections.map { _ in Hydro.SectionWater() }
    }
}

/// Hull sections of one rigid body laid out along its axis: one item per (segment, section). Rebuilt only when the
/// body's segment list changes (separation, failure); every per-step array is preallocated here.
final class BodyLayout {
    struct Item {
        var env: SegmentEnv
        var segment: Int              // index into FlightBody.segments
        var section: Int              // index into env.sections
        var enclosed: Bool            // inside a wider section over the same stretch (payload in its fairing, RVac in the interstage)
    }
    var key: [ObjectIdentifier] = []
    var items: [Item] = []
    var stations: [HeatingModel.Station] = []
    var order: [Int] = []             // items sorted base → top (by mid height)
    var loads: [HeatingModel.Load] = []
    var conduction: [Double] = []

    /// Body-frame (along +Y) stations for the body's segments; `envOf` gives each segment's SegmentEnv.
    func rebuild(_ b: FlightBody, envOf: (FlightSegment) -> SegmentEnv) {
        key = b.segments.map { ObjectIdentifier($0) }
        items = []
        stations = []
        for (si, seg) in b.segments.enumerated() {
            let env = envOf(seg)
            for (k, s) in env.sections.enumerated() {
                let p0: DVec3 = seg.toBody(DVec3(0, s.y0, 0))
                let p1: DVec3 = seg.toBody(DVec3(0, s.y1, 0))
                let flip = p1.y < p0.y
                let y0: Double = min(p0.y, p1.y)
                let y1: Double = max(p0.y, p1.y)
                items.append(Item(env: env, segment: si, section: k, enclosed: false))
                stations.append(HeatingModel.Station(y0: y0, y1: y1, r0: flip ? s.r1 : s.r0, r1: flip ? s.r0 : s.r1,
                                                     noseBottom: flip ? s.noseTop : s.noseBottom, noseTop: flip ? s.noseBottom : s.noseTop,
                                                     cone: flip ? -s.coneAngle : s.coneAngle))
            }
        }
        // enclosed: another section overlapping at least half of this one's length is clearly wider
        for i in stations.indices {
            let a = stations[i]
            let ra: Double = max(a.r0, a.r1)
            let la: Double = max(a.y1 - a.y0, 1e-3)
            for j in stations.indices where j != i {
                let o = stations[j]
                let ov: Double = min(a.y1, o.y1) - max(a.y0, o.y0)
                if ov > 0.5 * la && min(o.r0, o.r1) > ra + 0.1 { items[i].enclosed = true; break }
            }
        }
        loads = Array(repeating: HeatingModel.Load(), count: stations.count)
        conduction = Array(repeating: 0, count: stations.count)
        refreshOrder()
    }

    /// Sections gone from the flow: engine sections burnt / broken off (their station leaves the walk, so the part
    /// behind becomes the leading face).
    var goneCount = 0
    func countGone() -> Int {
        var n = 0
        for it in items where it.env.sections[it.section].kind == .engine && it.env.skins[it.section].failed { n += 1 }
        return n
    }

    /// Walk order (base → top by mid height) of the sections that meet the flow: not enclosed, not gone.
    func refreshOrder() {
        goneCount = countGone()
        let sorted = Array(stations.indices).sorted { (stations[$0].y0 + stations[$0].y1) < (stations[$1].y0 + stations[$1].y1) }
        order = sorted.filter { i in
            let it = items[i]
            if it.enclosed { return false }
            return !(it.env.sections[it.section].kind == .engine && it.env.skins[it.section].failed)
        }
    }

    func matches(_ b: FlightBody) -> Bool {
        if key.count != b.segments.count { return false }
        for (k, s) in b.segments.enumerated() where key[k] != ObjectIdentifier(s) { return false }
        return true
    }
}
