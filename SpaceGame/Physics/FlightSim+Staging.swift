// FlightSim+Staging.swift — fairing (two clamshell halves hinge open about their base, then fly free: fairingStep,
// halfPose, releaseFairing) and staging / deployment (stageSeparation, payloadSeparation).
// Depends on: FlightBody / FlightSegment, OrbitFrames, the bodies list in FlightSim.swift.
// FlightSim flies every craft: the TSR preset and builder crafts (naming history: docs/ARCHITECTURE.md).
// Moved verbatim from FlightSim.swift (organize pass); no behaviour change. Foundation + simd only.

import Foundation
import simd

extension FlightSim {

    // MARK: fairing (two clamshell halves hinge open about their base, then fly free)

    func fairingStep(_ dt: Double) {
        guard fairing == "opening", let ub = body(of: segU) else { return }
        let m = fairingPlusSpec.mass, c = fairingPlusSpec.com, I = fairingPlusSpec.inertia
        let fr: Double = fairingPlusSpec.radius
        let dx = abs(c.x) - fr, dy = c.y
        let ih = I.z + m * (dx * dx + dy * dy)
        let th = fairingTheta
        let fl = fairingPlusSpec.length
        let spring: Double = th < 8 * Double.pi / 180 ? 120_000 : 0
        let aeroArea: Double = 2 * fr * fl * 0.8
        let aeroT: Double = ub.dynamicPressure * aeroArea * 1.2 * sin(th + 0.02) * 0.45 * fl
        let ay = ub.nonGravAccelBody.y
        let cx = dx * cos(th) + dy * sin(th)
        let torque = spring + aeroT + m * ay * cx
        fairingRate += torque / ih * dt
        fairingRate = max(fairingRate, 0)
        fairingTheta += fairingRate * dt
        if fairingTheta >= 25 * Double.pi / 180 { releaseFairing(ub) }
    }

    /// Hinge pose of a half at opening angle th (segment frame → its place in the upper-stage frame, about the hinge).
    static func halfPose(side: Double, theta th: Double, radius: Double = StackAssembly.radius) -> (simd_quatd, DVec3) {
        let rot = simd_quatd(angle: -side * th, axis: DVec3(0, 0, 1))
        let hinge = DVec3(side * radius, 0, 0)
        return (rot, hinge - simd_act(rot, hinge))
    }

    private func releaseFairing(_ ub: FlightBody) {
        let th = fairingTheta, wrel = fairingRate
        fairing = "separated"
        bodyF = []
        let ubCom = ub.com
        for seg in [segFp, segFm] {
            let side = seg.spec.side
            let (rot, trans) = FlightSim.halfPose(side: side, theta: th, radius: fairingPlusSpec.radius)
            ub.segments.removeAll { $0 === seg }
            let base = seg.offset + trans
            let nb = FlightBody(name: seg.name, segments: [FlightSegment(seg.spec, offset: .zero, fresh: false)])
            nb.orientation = ub.orientation * rot
            nb.position = ub.toWorld(base)
            let comB = base + simd_act(rot, seg.spec.com)
            let hingeB = seg.offset + DVec3(side * fairingPlusSpec.radius, 0, 0)
            let wrelB = DVec3(0, 0, -side * wrel)
            let vpt = ub.velocity + simd_act(ub.orientation, simd_cross(ub.omega, comB - ubCom))
            let vrot = simd_act(ub.orientation, simd_cross(wrelB, comB - hingeB))
            let kick = simd_act(ub.orientation, DVec3(side * 1.0, 0.3, 0))
            nb.velocity = vpt + vrot + kick
            nb.omega = simd_act(rot.inverse, ub.omega + wrelB)
            nb.updateMass()
            nb.altitude = ub.altitude
            bodies.append(nb)
            bodyF.append(nb)
        }
        ub.updateMass()
        event("fairingFree", String(format: "Fairing halves free (opened %.0f deg)", th * 180 / Double.pi))
    }

    // MARK: staging / deployment

    func stageSeparation() {
        let st = bodies[0]
        let ub = FlightBody(name: "upper", segments: st.segments.filter { $0 !== segB })
        for s in ub.segments { s.offset -= DVec3(0, boosterTop, 0) }
        ub.orientation = st.orientation
        ub.position = st.toWorld(DVec3(0, boosterTop, 0))
        ub.omega = st.omega
        ub.updateMass()
        ub.altitude = st.altitude
        st.segments = [segB]
        st.name = "booster"
        let comS = st.comWorld
        st.updateMass()
        let vS = st.velocity
        let wW = simd_act(st.orientation, st.omega)
        ub.velocity = vS + simd_cross(wW, ub.comWorld - comS)
        st.velocity = vS + simd_cross(wW, st.comWorld - comS)
        let J = 160_000.0                                      // pneumatic pushers, N·s along the axis
        let ax = simd_act(st.orientation, DVec3(0, 1, 0))
        ub.velocity += ax * (J / ub.mass)
        st.velocity -= ax * (J / st.mass)
        bodies.append(ub)
        bodyB = st
        bodyU = ub
    }

    func payloadSeparation() {
        guard let ub = body(of: segU) else { return }
        ub.segments.removeAll { $0 === segP }
        let pb = FlightBody(name: "payload", segments: [FlightSegment(payloadSpec, offset: .zero, fresh: false)])
        pb.orientation = ub.orientation
        pb.position = ub.toWorld(segP.offset)
        pb.omega = ub.omega
        let comU = ub.comWorld
        ub.updateMass(); pb.updateMass()
        let wW = simd_act(ub.orientation, ub.omega)
        let v0 = ub.velocity
        pb.velocity = v0 + simd_cross(wW, pb.comWorld - comU)
        ub.velocity = v0 + simd_cross(wW, ub.comWorld - comU)
        let ax = simd_act(ub.orientation, DVec3(0, 1, 0))
        let J = 0.3 * pb.mass * ub.mass / (pb.mass + ub.mass)    // 0.3 m/s relative
        pb.velocity += ax * (J / pb.mass)
        ub.velocity -= ax * (J / ub.mass)
        pb.altitude = ub.altitude
        bodies.append(pb)
        bodyP = pb
        payloadSep = true
    }
}
