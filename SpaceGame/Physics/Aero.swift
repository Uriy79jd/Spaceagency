// Aero.swift — component-buildup aerodynamics for the flight sim (Foundation + simd only).
//
//  * AeroShape: a body's outer mold line along its axis (frustum sections from the segments' aeroProfile envelope,
//    discs at blunt ends and steps) + its lifting surfaces (fins, grid fins, flaps) in the body frame. Built once per
//    segment-list change (FlightBody caches it), never per step.
//  * Aero.evaluate: forces + moments about the CoM per step. Every section and surface sees its LOCAL air velocity
//    (CoM air velocity + ω × r), so pitch / yaw damping and the destabilising / stabilising moments come out of the
//    same sums:
//      - skin friction (turbulent Cf with compressibility) on the wetted area, axial;
//      - forebody pressure drag on forward-facing area changes (nose, blunt end, flare): Mach curve per cone angle
//        (subsonic → transonic peak → modified-Newtonian 1.84 sin²θ);
//      - base / boattail drag on aft-facing area (Mach curve; ×0.3 while engines fill the base with plume);
//      - slender-body potential normal force 2·ΔA_fwd·sinα·cosα at each forward-facing area change (nose lift; cut
//        on blunt faces, where Newtonian pressure is axial), negative on gentle boattails;
//      - viscous crossflow normal force η·Cdc(M·sinα)·2r·L·sin²α on every section (body lift at high α);
//      - linear rotary damping on every section (C ≈ 0.3 on 2r·L, the old whole-body damping, now per section);
//      - fins / flaps: flat-plate normal force with the Mach-dependent lift slope (Helmbold → Ackeret), stall blend
//        to the plate value; grid fins: lattice normal-force slope + choking drag peak, work in both flow
//        directions; per-surface deflection about its hinge axis.
//    The centre of pressure falls out of the same linearised sums (AeroResult.copY / staticMargin): fins aft move it
//    aft (stable), a heavy nose moves the CoM forward (stable), a long finless stack nose-first is unstable.
//  * The individual point loads are kept (AeroResult via `loads`) for the structural model (Structure.swift).

import Foundation
import simd

/// A lifting surface on a segment (segment frame in specs, body frame inside an AeroShape).
struct AeroSurface {
    enum Kind { case fin, gridFin, flap }
    var id: String
    var kind: Kind
    var position: DVec3                 // centre of pressure of the surface
    var normal: DVec3                   // unit force direction at zero deflection (incidence measured along it)
    var hinge: DVec3                    // unit deflection axis (a positive deflection turns `normal` about it)
    var area: Double                    // fins / flaps: planform; grid fins: lattice frontal area
    var aspect: Double = 2              // fins / flaps: span² / area
    var maxDeflection: Double = 0       // rad (0 = fixed fin)
    var deployable = false              // stowed (no force) until the body deploys it (grid fins)
}

/// One aero point load in the body frame (structural model input).
struct AeroPointLoad {
    var y: Double                       // axial station (body frame)
    var point: DVec3
    var force: DVec3
}

struct AeroShape {
    struct Section {
        var y0: Double, y1: Double, r0: Double, r1: Double
        var yc: Double                  // area-weighted centre of the section's normal-force pressure
        var rm: Double                  // mean radius
        var wetted: Double              // lateral area (0 for a disc)
        var planform: Double            // 2 r L
        var dA: Double                  // π (r1² − r0²): area change going +Y
        var theta: Double               // cone half-angle (rad, π/2 for a disc)
    }
    enum Kind { case axisymmetric, bluff }
    var kind: Kind = .axisymmetric
    var sections: [Section] = []
    var surfaces: [AeroSurface] = []
    var refArea: Double = 1
    var refRadius: Double = 1
    var bottomY: Double = 0
    var topY: Double = 1
    // bluff bodies (fairing halves, payload, debris without a profile): isotropic drag on `refArea`
    var bluffCd: Double = 1.0
    var bluffLength: Double = 1

    static func bluff(area: Double, cd: Double, length: Double, centerY: Double) -> AeroShape {
        var s = AeroShape()
        s.kind = .bluff
        s.refArea = max(area, 1e-4)
        s.bluffCd = cd
        s.bluffLength = max(length, 0.05)
        s.bottomY = centerY - length / 2
        s.topY = centerY + length / 2
        return s
    }

    /// Build from (y, r) profile pieces in the body frame (each piece increasing in y) and surfaces (body frame).
    /// The envelope (max radius over all pieces at each y) is the outer mold line; steps and blunt ends become discs.
    static func axisymmetric(profiles: [[SIMD2<Double>]], surfaces: [AeroSurface]) -> AeroShape {
        var ys: [Double] = []
        for p in profiles { for q in p { ys.append(q.x) } }
        ys.sort()
        var uniq: [Double] = []
        for y in ys where uniq.last.map({ y - $0 > 1e-6 }) ?? true { uniq.append(y) }
        func radius(_ y: Double) -> Double {
            var r = 0.0
            for p in profiles {
                guard let f = p.first, let l = p.last, y >= f.x - 1e-9, y <= l.x + 1e-9 else { continue }
                for i in 1..<max(p.count, 2) where i < p.count {
                    let a = p[i - 1], b = p[i]
                    if y >= a.x - 1e-9 && y <= b.x + 1e-9 {
                        let span: Double = b.x - a.x
                        let t: Double = span > 1e-9 ? (y - a.x) / span : 1
                        r = max(r, a.y + (b.y - a.y) * clampd(t, 0, 1))
                    }
                }
            }
            return r
        }
        var pts: [SIMD2<Double>] = []
        let eps = 1e-4
        for y in uniq {
            let rb: Double = radius(y - eps)
            let ra: Double = radius(y + eps)
            pts.append(SIMD2(y, rb))
            if abs(ra - rb) > 1e-3 { pts.append(SIMD2(y, ra)) }       // a real step (≥ 1 mm), not a slope change
        }
        var s = AeroShape()
        s.surfaces = surfaces
        var rmax = 0.0
        for i in 1..<max(pts.count, 2) where i < pts.count {
            let a = pts[i - 1], b = pts[i]
            let dy: Double = b.x - a.x
            let r0: Double = a.y, r1: Double = b.y
            if dy < 1e-6 && abs(r1 - r0) < 1e-6 { continue }
            let dr: Double = r1 - r0
            let slant: Double = (dy * dy + dr * dr).squareRoot()
            let wetted: Double = dy < 1e-6 ? 0 : Double.pi * (r0 + r1) * slant
            let rs: Double = r0 + r1
            let ycOff: Double = rs > 1e-9 ? dy * (r0 + 2 * r1) / (3 * rs) : dy / 2
            let theta: Double = atan2(abs(dr), dy)
            let dA: Double = Double.pi * (r1 * r1 - r0 * r0)
            s.sections.append(Section(y0: a.x, y1: b.x, r0: r0, r1: r1, yc: a.x + ycOff, rm: rs / 2, wetted: wetted,
                                      planform: rs * dy, dA: dA, theta: theta))
            rmax = max(rmax, max(r0, r1))
        }
        s.refRadius = max(rmax, 0.05)
        s.refArea = Double.pi * s.refRadius * s.refRadius
        s.bottomY = pts.first?.x ?? 0
        s.topY = pts.last?.x ?? 1
        return s
    }
}

/// State of a body's movable / deployable surfaces (indexed like AeroShape.surfaces).
struct AeroSurfaceState {
    var deflection: [Double] = []       // rad, actual
    var command: [Double] = []          // rad, wanted
    var deploy: Double = 0              // 0 stowed … 1 deployed (all deployable surfaces)
    var deployTarget: Double = 0
    static let deflectionRate = 0.6     // rad/s servo rate
    static let deployRate = 0.5         // 1/s (2 s to deploy)

    mutating func resize(_ n: Int) {
        if deflection.count != n { deflection = [Double](repeating: 0, count: n); command = deflection }
    }
    mutating func step(_ dt: Double, shape: AeroShape) {
        resize(shape.surfaces.count)
        for i in 0..<deflection.count {
            let lim: Double = shape.surfaces[i].maxDeflection
            let want: Double = clampd(command[i], -lim, lim)
            let dmax: Double = AeroSurfaceState.deflectionRate * dt
            deflection[i] += clampd(want - deflection[i], -dmax, dmax)
        }
        let dd: Double = AeroSurfaceState.deployRate * dt
        deploy += clampd(deployTarget - deploy, -dd, dd)
    }
}

struct AeroResult {
    var force = DVec3.zero              // body frame, on the CoM
    var torque = DVec3.zero             // body frame, about the CoM
    var q: Double = 0
    var mach: Double = 0
    var alpha: Double = 0               // rad, total angle of attack (0 = nose into the wind, π = tail first)
    var copY: Double = 0                // linearised centre of pressure (body frame axial station)
    var staticMargin: Double = 0        // calibers, + = stable (CoP behind the CoM w.r.t. the flow)
    var normalForce: Double = 0         // N, magnitude of the lateral force
    var axialForce: Double = 0          // N, along +Y
}

enum Aero {
    static let skinCf = 0.0022
    static let crossflowEta = 0.65
    static let rotaryDamping = 0.3
    static let plumeBaseFactor = 0.3

    // MARK: coefficient curves (Mach-dependent)

    /// Forebody pressure drag on forward-facing area with cone half-angle θ.
    static func cdForebody(_ m: Double, theta: Double) -> Double {
        let s: Double = sin(theta)
        let s2: Double = s * s
        let sub: Double = 0.8 * s2 * s + 0.02
        let hyp: Double = 1.84 * s2
        let peak: Double = max(1.3 * hyp + 0.05, sub * 1.15)
        if m <= 0.8 { return sub }
        if m <= 1.15 { return sub + (peak - sub) * smoothstepd(0.8, 1.15, m) }
        return peak + (hyp - peak) * smoothstepd(1.15, 3.5, m)
    }

    /// Base / aft-facing pressure drag.
    static func cdBase(_ m: Double) -> Double {
        if m <= 1.1 { return 0.12 + 0.13 * smoothstepd(0.6, 1.0, m) }
        let k: Double = 1.1 / m
        return 0.25 * k * sqrt(k) + 0.0
    }

    /// Turbulent skin friction with the compressibility correction.
    static func skinFriction(_ m: Double) -> Double {
        skinCf * pow(1 + 0.144 * m * m, -0.65)
    }

    /// Crossflow drag coefficient of a cylinder vs crossflow Mach number.
    static func cdCrossflow(_ mc: Double) -> Double {
        1.2 + 0.5 * smoothstepd(0.4, 1.1, mc) - 0.2 * smoothstepd(1.5, 4.0, mc)
    }

    /// Potential-lift efficiency of a forward-facing area change: full on slender noses, small on blunt faces.
    static func bluntLift(_ theta: Double) -> Double {
        0.1 + 0.9 * (1 - smoothstepd(25 * Double.pi / 180, 70 * Double.pi / 180, theta))
    }

    /// Fin lift-curve slope (per rad): Helmbold subsonic, Ackeret supersonic, blended through transonic.
    static func finLiftSlope(_ m: Double, aspect ar: Double) -> Double {
        let sub: Double = 2 * Double.pi * ar / (2 + (4 + ar * ar).squareRoot())
        let mm: Double = max(m, 1.25)
        let sup: Double = min(4 / (mm * mm - 1).squareRoot(), sub)
        return sub + (sup - sub) * smoothstepd(0.9, 1.25, m)
    }

    /// Grid fin normal-force slope (per rad, frontal area): lattice cells choke near Mach 1.
    static func gridFinSlope(_ m: Double) -> Double {
        3.0 - 1.4 * smoothstepd(0.75, 1.0, m) + 0.9 * smoothstepd(1.1, 1.8, m)
    }

    static func gridFinCd(_ m: Double) -> Double {
        0.6 + 1.0 * smoothstepd(0.7, 1.05, m) - 0.75 * smoothstepd(1.1, 2.2, m)
    }

    // MARK: evaluation

    /// Forces and moments on a body. `vAir` = velocity of the CoM relative to the air (body frame), `omega` body
    /// rates, `com` body-frame CoM, `atm` ambient, `plume` = main engines firing (fills the base), `surf` surface
    /// state. Point loads are appended to `loads` (cleared first) when given.
    static func evaluate(_ shape: AeroShape, vAir vb: DVec3, omega w: DVec3, com: DVec3, atm: AtmosphereSample,
                         plume: Bool, surf: AeroSurfaceState, loads: inout [AeroPointLoad]) -> AeroResult {
        loads.removeAll(keepingCapacity: true)
        var res = AeroResult()
        let rho: Double = atm.density
        let speed: Double = simd_length(vb)
        res.q = 0.5 * rho * speed * speed
        res.mach = atm.speedOfSound > 1 ? speed / atm.speedOfSound : 0
        res.alpha = speed > 1 ? acos(clampd(vb.y / speed, -1, 1)) : 0
        res.copY = com.y
        if rho <= 0 || speed < 1e-3 { return res }
        if shape.kind == .bluff { return bluff(shape, vb: vb, w: w, com: com, rho: rho, res: res, loads: &loads) }
        let m: Double = res.mach
        let cf: Double = skinFriction(m)
        let cdb: Double = cdBase(m) * (plume ? plumeBaseFactor : 1)
        let flowSign: Double = vb.y >= 0 ? 1 : -1
        var F = DVec3.zero, T = DVec3.zero
        var slopeSum = 0.0, slopeMoment = 0.0
        let sinA: Double = speed > 1e-6 ? (vb.x * vb.x + vb.z * vb.z).squareRoot() / speed : 0
        let cdc: Double = cdCrossflow(m * sinA)
        for s in shape.sections {
            let p = DVec3(0, s.yc, 0)
            let r: DVec3 = p - com
            let wr: DVec3 = simd_cross(w, r)
            let u: DVec3 = vb + wr
            let ua: Double = u.y
            let un = DVec3(u.x, 0, u.z)
            let uL: Double = simd_length(u)
            let unL: Double = simd_length(un)
            // skin friction (axial)
            var fs = DVec3(0, -0.5 * rho * uL * ua * cf * s.wetted, 0)
            // pressure drag + potential normal force on area changes
            let fwdA: Double = -s.dA * (ua >= 0 ? 1 : -1)
            let qa: Double = 0.5 * rho * ua * ua
            let axialDir: Double = ua >= 0 ? -1 : 1
            if fwdA > 0 {
                fs.y += axialDir * qa * cdForebody(m, theta: s.theta) * fwdA
                let k: Double = bluntLift(s.theta)
                let fp: DVec3 = un * (-rho * fwdA * k * abs(ua))
                fs += fp
                let sl: Double = 2 * fwdA * k
                slopeSum += sl
                slopeMoment += sl * s.yc
            } else if fwdA < 0 {
                let aft: Double = -fwdA
                // the base at the bottom of an ascending vehicle sees the plume; blunt steps elsewhere do not
                let isBase: Bool = s.theta > 1.2 && flowSign > 0 && s.y0 <= shape.bottomY + 1e-3
                let cdAft: Double = isBase ? cdb : cdBase(m)
                fs.y += axialDir * qa * cdAft * aft
                let k: Double = 1 - smoothstepd(10 * Double.pi / 180, 25 * Double.pi / 180, s.theta)   // gentle boattails only
                if k > 0 {
                    fs += un * (rho * aft * k * abs(ua))
                    let sl: Double = -2 * aft * k
                    slopeSum += sl
                    slopeMoment += sl * s.yc
                }
            }
            // viscous crossflow + rotary damping (lateral)
            if s.planform > 0 {
                let fc: DVec3 = un * (-0.5 * rho * crossflowEta * cdc * s.planform * unL)
                let wrn = DVec3(wr.x, 0, wr.z)
                let fd: DVec3 = wrn * (-0.5 * rho * max(uL, 1) * rotaryDamping * s.planform)
                fs += fc + fd
                let sl: Double = 2 * crossflowEta * cdc * s.planform * sinA
                slopeSum += sl
                slopeMoment += sl * s.yc
            }
            F += fs
            T += simd_cross(r, fs)
            loads.append(AeroPointLoad(y: s.yc, point: p, force: fs))
        }
        // roll damping of the whole body (skin friction on a spinning cylinder)
        let rollD: Double = 0.5 * rho * max(speed, 1) * 0.02 * shape.refArea * shape.refRadius * shape.refRadius
        T.y -= rollD * w.y
        // lifting surfaces
        for (i, sf) in shape.surfaces.enumerated() {
            let deploy: Double = sf.deployable ? surf.deploy : 1
            if deploy <= 1e-3 { continue }
            let defl: Double = i < surf.deflection.count ? surf.deflection[i] : 0
            let out = surface(sf, deflection: defl, area: sf.area * deploy, vb: vb, w: w, com: com, rho: rho, mach: m)
            F += out.force
            T += simd_cross(sf.position - com, out.force)
            loads.append(AeroPointLoad(y: sf.position.y, point: sf.position, force: out.force))
            slopeSum += out.slope
            slopeMoment += out.slope * sf.position.y
        }
        res.force = F
        res.torque = T
        res.axialForce = F.y
        res.normalForce = (F.x * F.x + F.z * F.z).squareRoot()
        if abs(slopeSum) > 1e-6 {
            res.copY = slopeMoment / slopeSum
            res.staticMargin = (com.y - res.copY) * flowSign / (2 * shape.refRadius)
        }
        return res
    }

    /// One fin / flap / grid fin: force (body frame) and its normal-force slope × area (for the CoP sum).
    static func surface(_ sf: AeroSurface, deflection: Double, area: Double, vb: DVec3, w: DVec3, com: DVec3,
                        rho: Double, mach m: Double) -> (force: DVec3, slope: Double) {
        let r: DVec3 = sf.position - com
        let u: DVec3 = vb + simd_cross(w, r)
        let uL: Double = simd_length(u)
        if uL < 1e-3 { return (.zero, 0) }
        // deflected normal: rotate about the hinge axis (Rodrigues; normal ⟂ hinge)
        let c: Double = cos(deflection), s: Double = sin(deflection)
        let n: DVec3 = sf.normal * c + simd_cross(sf.hinge, sf.normal) * s
        let sinA: Double = clampd(simd_dot(u, n) / uL, -1, 1)
        let cosA: Double = (1 - sinA * sinA).squareRoot()
        let q: Double = 0.5 * rho * uL * uL
        var slope: Double
        var cdx: Double
        var stallLo = 12.0, stallHi = 25.0
        switch sf.kind {
        case .gridFin:
            slope = gridFinSlope(m)
            cdx = gridFinCd(m)
            stallLo = 18; stallHi = 35
        case .fin, .flap:
            slope = finLiftSlope(m, aspect: sf.aspect)
            cdx = 0.02 + 0.03 * smoothstepd(0.8, 1.2, m)
        }
        let cnLin: Double = slope * sinA * cosA
        let plate: Double = (1.2 + 0.6 * smoothstepd(0.8, 1.5, m)) * sinA * abs(sinA)
        let wgt: Double = smoothstepd(sin(stallLo * Double.pi / 180), sin(stallHi * Double.pi / 180), abs(sinA))
        let cn: Double = cnLin * (1 - wgt) + plate * wgt
        let qa: Double = q * area
        let fn: DVec3 = n * (-qa * cn)
        let cdTot: Double = cdx + 0.1 * cn * cn
        let dragMag: Double = -qa * cdTot / uL
        let fd: DVec3 = u * dragMag
        let lin: Double = slope * area * (1 - wgt)
        return (fn + fd, lin)
    }

    /// Bluff body: isotropic drag + rotary damping (fairing halves tumbling, the banana, shapeless debris).
    private static func bluff(_ shape: AeroShape, vb: DVec3, w: DVec3, com: DVec3, rho: Double, res r0: AeroResult,
                              loads: inout [AeroPointLoad]) -> AeroResult {
        var res = r0
        let speed: Double = simd_length(vb)
        let f: DVec3 = vb * (-0.5 * rho * speed * shape.bluffCd * shape.refArea)
        let L: Double = shape.bluffLength
        let L2: Double = L * L
        let dyn: Double = 0.5 * rho * max(speed, 1)
        let damp: Double = dyn * 1.2 * L2 * L2 / 48 * 0.2
        res.force = f
        res.torque = w * (-damp)
        res.axialForce = f.y
        res.normalForce = (f.x * f.x + f.z * f.z).squareRoot()
        loads.append(AeroPointLoad(y: com.y, point: com, force: f))
        return res
    }
}
