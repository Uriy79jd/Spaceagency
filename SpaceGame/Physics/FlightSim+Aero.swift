// FlightSim+Aero.swift — the flight sim's side of the aero model: building / caching each body's AeroShape from its
// segments (outer-mold-line envelope, the payload hidden while a fairing encloses it, 1 kg stand-ins ignored,
// fairing halves and the bare payload as bluff bodies), the wind (pad-frame, fades out above 30–40 km), and
// grid-fin / flap control allocation (least-squares deflections for a wanted body torque).
// Depends on: Aero.swift, Structure / FlightSim+Structure (stations are rebuilt with the shape), FlightBody,
// OrbitFrames. Foundation + simd only.

import Foundation
import simd

extension FlightSim {

    /// Wind (ECI) at a body: `windPad` (pad frame: x east, y up, z south, m/s) below 30 km, fading out by 40 km.
    func windECI(_ b: FlightBody) -> DVec3 {
        if simd_length_squared(windPad) < 1e-12 { return .zero }
        let k: Double = 1 - smoothstepd(30_000, 40_000, b.altitude)
        if k <= 0 { return .zero }
        let p0: DVec3 = OrbitFrames.east0 * windPad.x + OrbitFrames.up0 * windPad.y + OrbitFrames.south0 * windPad.z
        return OrbitFrames.rotZ(OrbitFrames.earthRate * time, p0) * k
    }

    private func isStandIn(_ s: FlightSegment) -> Bool { s.spec.mass <= 1.5 }
    private func isFairingHalf(_ s: FlightSegment) -> Bool { s.spec.side != 0 && s.name.hasPrefix("fairing") }

    /// The body's aero shape, rebuilt only when its segment list (or the fairing state) changes.
    func aeroShape(_ b: FlightBody) -> AeroShape {
        if let s = b.aeroShape, b.aeroShapeFairing == fairing, b.aeroShapeKey.count == b.segments.count {
            var same = true
            for (i, sg) in b.segments.enumerated() where b.aeroShapeKey[i] != ObjectIdentifier(sg) { same = false; break }
            if same { return s }
        }
        let key: [ObjectIdentifier] = b.segments.map { ObjectIdentifier($0) }
        let shape = buildAeroShape(b)
        b.aeroShape = shape
        b.aeroShapeKey = key
        b.aeroShapeFairing = fairing
        b.surfaces.resize(shape.surfaces.count)
        buildStations(b)
        return shape
    }

    private func buildAeroShape(_ b: FlightBody) -> AeroShape {
        let real = b.segments.filter { !isStandIn($0) }
        // a lone fairing half: a curved shell tumbling (bluff)
        if real.count == 1, let f = real.first, isFairingHalf(f) {
            let fl: Double = f.spec.length
            return AeroShape.bluff(area: f.spec.radius * fl, cd: 1.3, length: fl, centerY: f.offset.y + fl * 0.45)
        }
        // the bare payload
        if real.count == 1, let p = real.first, p === segP || p.name == "payload" {
            let pl: Double = max(p.spec.length, 0.05)
            let pr: Double = p.spec.radius
            let pa: Double = pr < 0.05 ? pl * 0.04 : Double.pi * pr * pr
            return AeroShape.bluff(area: pa, cd: 1.0, length: pl, centerY: p.offset.y + pl / 2)
        }
        let enclosed: Bool = real.contains { isFairingHalf($0) }
        var profiles: [[SIMD2<Double>]] = []
        var surfaces: [AeroSurface] = []
        for s in real {
            if enclosed && (s === segP || s.name == "payload") { continue }
            let oy: Double = s.offset.y
            profiles.append(s.spec.profile.map { SIMD2($0.x + oy, $0.y) })
            for sf in s.spec.aeroSurfaces {
                var t = sf
                t.position = s.toBody(sf.position)
                t.normal = s.vecToBody(sf.normal)
                t.hinge = s.vecToBody(sf.hinge)
                surfaces.append(t)
            }
        }
        if profiles.isEmpty {
            let L: Double = max(b.length, 0.2)
            return AeroShape.bluff(area: 0.5, cd: 1.0, length: L, centerY: L / 2)
        }
        return AeroShape.axisymmetric(profiles: profiles, surfaces: surfaces)
    }

    /// Grid fins / flaps: deflection commands for a wanted body torque `tau` (least squares, min Σδ², each surface's
    /// torque per radian from a finite difference at its current deflection). Returns the torque asked of them.
    @discardableResult
    func allocateSurfaces(_ b: FlightBody, _ tau: DVec3) -> DVec3 {
        guard let shape = b.aeroShape, !shape.surfaces.isEmpty, shape.kind == .axisymmetric else { return .zero }
        let atm = b.ambient
        if atm.density <= 0 { return .zero }
        let vb: DVec3 = b.vRelBody
        let w: DVec3 = b.omega
        let com: DVec3 = b.com
        let m: Double = b.mach
        var J: [DVec3] = []
        var idx: [Int] = []
        let h = 0.02
        for (i, sf) in shape.surfaces.enumerated() where sf.maxDeflection > 0 {
            let deploy: Double = sf.deployable ? b.surfaces.deploy : 1
            if deploy < 0.5 { continue }
            let d0: Double = i < b.surfaces.deflection.count ? b.surfaces.deflection[i] : 0
            let area: Double = sf.area * deploy
            let f0 = Aero.surface(sf, deflection: d0, area: area, vb: vb, w: w, com: com, rho: atm.density, mach: m).force
            let f1 = Aero.surface(sf, deflection: d0 + h, area: area, vb: vb, w: w, com: com, rho: atm.density, mach: m).force
            let dt: DVec3 = simd_cross(sf.position - com, (f1 - f0) / h)
            J.append(dt)
            idx.append(i)
        }
        if J.isEmpty { return .zero }
        // A = J Jᵀ + λ I (symmetric 3×3, solved with InertiaTensor's inverse)
        var A = InertiaTensor.zero
        for j in J {
            A.xx += j.x * j.x; A.yy += j.y * j.y; A.zz += j.z * j.z
            A.xy += j.x * j.y; A.xz += j.x * j.z; A.yz += j.y * j.z
        }
        let tr: Double = A.xx + A.yy + A.zz
        if tr < 1e-6 { return .zero }
        let lam: Double = 1e-4 * tr
        A.xx += lam; A.yy += lam; A.zz += lam
        let y: DVec3 = A.inverse.apply(tau)
        var got = DVec3.zero
        for (k, i) in idx.enumerated() {
            let lim: Double = shape.surfaces[i].maxDeflection
            let cur: Double = b.surfaces.deflection[i]
            let dd: Double = simd_dot(J[k], y)
            let cmd: Double = clampd(cur + dd, -lim, lim)
            b.surfaces.command[i] = cmd
            got += J[k] * (cmd - cur)
        }
        return got
    }

    /// Renderer / UI view of a body's lifting surfaces: id, deflection (rad), deploy fraction.
    func surfaceStates(_ b: FlightBody) -> [(id: String, deflection: Double, deploy: Double)] {
        guard let shape = b.aeroShape else { return [] }
        var out: [(id: String, deflection: Double, deploy: Double)] = []
        for (i, sf) in shape.surfaces.enumerated() {
            let d: Double = i < b.surfaces.deflection.count ? b.surfaces.deflection[i] : 0
            out.append((id: sf.id, deflection: d, deploy: sf.deployable ? b.surfaces.deploy : 1))
        }
        return out
    }
}
