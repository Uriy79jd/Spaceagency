// GameEngine+TSR.swift — TSR (launch to orbit) mode: enter / leave / reset, launch, part actions, time warp, the
// earth / pad frames, tap picking of TSR parts (capped-cylinder part volumes, ray tests), the selection outline,
// and the per-frame mesh draws for the stack components and builder crafts flown via CraftFlightPlan.
// Depends on: FlightSim (Physics/), CraftFlightPlan, StackMesh / TSRRender, FrameState.
// Moved verbatim from GameEngine.swift (organize pass); no behaviour change.

import Foundation
import simd
import CoreGraphics
import QuartzCore

extension GameEngine {

    // MARK: TSR (launch to orbit)

    func enterTSR(plan: CraftFlightPlan? = nil) {
        leaveBuilder()
        tsrPlan = plan
        buildingFocusGoal = nil
        if ui.buildingFocus != nil { ui.buildingFocus = nil }
        if tv1Mode { leavePad() }
        outdoor = true
        tsrMode = true
        configureImpingementSurfaces()
        engineEntity = nil
        ui.enginePlaced = false
        ui.engineSelected = false
        resetTSR()
        ui.site = "tsr"
        ui.outdoor = true
        ui.cameraNames = ["MAIN"]
        ui.cameraMode = 0
        frameCamera()
        UserDefaults.standard.set(true, forKey: "sceneOutdoor")
    }

    func leaveTSR() {
        tsrMode = false
        tsr = nil
        sim = nil
        ui.tsrSelected = nil
        camera.maxDistance = 120
        camera.near = 0.05
        camera.planet = nil
        camera.frame = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
    }

    /// World (renderer) centre of the round Earth: straight below the TSR pad by R⊕. FlightSim's pad frame is the
    /// Earth-fixed tangent frame with its origin on the pad deck at radius R⊕, and the renderer places the pad frame at
    /// LaunchPadSite.center, so this sphere is exactly the sim's planet (and does not rotate in render space).
    static var earthCentreWorld: DVec3 { LaunchPadSite.center + DVec3(0, -OrbitFrames.earthRadius, 0) }

    /// Shortest-arc rotation taking +Y to the unit vector `up` (the camera's local-vertical frame).
    static func upFrame(_ up: DVec3) -> simd_quatd {
        let y = DVec3(0, 1, 0)
        let c = simd_dot(y, up)
        if c < -0.999999 { return simd_quatd(ix: 1, iy: 0, iz: 0, r: 0) }
        let ax = simd_cross(y, up)
        return simd_normalize(simd_quatd(ix: ax.x, iy: ax.y, iz: ax.z, r: 1 + c))
    }

    /// Fresh vehicle on the pad (full tanks, every part enabled), autopilot armed.
    func resetTSR() {
        let f = tsrPlan.map { FlightSim(design: $0.design) } ?? FlightSim()
        f.waveOrigin = LaunchPadSite.center
        f.applyStructuralBreakups(GameSettings.structuralBreakups)
        tsr = f
        resetPadSequence()
        sim = f.engines[0].sim
        tsrFocus = nil
        ui.tsrMarkers = []
        ui.tsrMarkerPicked = nil
        tsrWarp = 1
        ui.tsrWarp = 1
        ui.tsrSelected = nil
        ui.running = false
        ui.starting = false
        frameCamera()
    }

    /// Launch (TSR): starts the pad terminal count (GameEngine+PadSequence), which calls FlightSim.launch() at the
    /// engine-start lead before T−0; a second tap during the count skips to T−6.
    func tsrLaunch() { if let f = tsr { padLaunchPressed(f) } }

    /// Settings → Structural breakups changed: applied to the live flight at once (and to every new one, resetTSR).
    func applyFlightSettings() { tsr?.applyStructuralBreakups(GameSettings.structuralBreakups) }

    func tsrPerform(_ action: FlightPartInfo.Action, on id: String) {
        guard let f = tsr else { return }
        f.perform(action, on: id)
        pushTSR(f)
    }

    func tsrSetWarp(_ w: Double) {
        let v: Double = tsr.map { min(w, tsrMaxWarp($0)) } ?? w
        tsrWarp = v
        if ui.tsrWarp != v { ui.tsrWarp = v }
    }

    /// World (renderer) position of a pad-frame point.
    func tsrWorld(_ p: DVec3) -> DVec3 { LaunchPadSite.center + p }

    /// The engine whose plume / sound the single-plume renderer shows: the centre booster engine (or the first one
    /// still burning) while the booster flies, the RVac after staging.
    func tsrRepresentativeEngine(_ f: FlightSim) -> FlightEngine {
        if f.bodyU != nil { return f.rvac }
        let b = f.boosterEngines
        if b[0].running || b[0].sim.combustion > 0.05 { return b[0] }
        return b.first { $0.running } ?? b[0]
    }

    /// Every tappable physical part of the TSR as a capped cylinder in its segment frame: each engine (exit → just
    /// above the gimbal), the booster engine skirt, the four propellant tanks, the interstage, each flush RCS port
    /// (a small disc on the skin), the fairing while attached, the payload once it is exposed.
    private func tsrPartVolumes(_ f: FlightSim) -> [TSRPartVolume] {
        if let plan = tsrPlan { return craftPartVolumes(f, plan) }
        var v: [TSRPartVolume] = []
        let R: Double = StackAssembly.radius
        let A = StackAssembly.self
        for e in f.engines {
            let isRvac = e.segment === f.segU
            let rr: Double = Double(EngineLook.bell(GameEngine.engineModel(of: e.sim.def, rvac: isRvac)).exitRadius)
            let top = DVec3(e.slot.pivot.x, e.slot.pivot.y + 0.3, e.slot.pivot.z)
            v.append(TSRPartVolume(id: e.id, segment: e.segment, a: e.slot.exit, b: top, r: rr * 0.92))
        }
        func axial(_ id: String, _ seg: FlightSegment, _ y0: Double, _ y1: Double) {
            v.append(TSRPartVolume(id: id, segment: seg, a: DVec3(0, y0, 0), b: DVec3(0, y1, 0), r: R))
        }
        let bLoxTop: Double = A.boosterSkirt + A.boosterLOXHeight
        let uLoxTop: Double = A.upperSkirt + A.upperLOXHeight
        axial("booster.skirt", f.segB, 0, A.boosterSkirt)
        axial("booster.lox", f.segB, A.boosterSkirt, bLoxTop)
        axial("booster.ch4", f.segB, bLoxTop, A.boosterTankTop)
        axial("interstage", f.segB, A.boosterTankTop, A.boosterTop)
        axial("upper.lox", f.segU, A.upperSkirt, uLoxTop)
        axial("upper.ch4", f.segU, uLoxTop, A.upperTankTop)
        // the stages' N₂ COPVs on the skin (StackAssembly.boosterCOPV / upperCOPV)
        for (id, seg, c) in [("booster.n2", f.segB, A.boosterCOPV), ("upper.n2", f.segU, A.upperCOPV)] {
            let h: Double = A.copvLength / 2
            v.append(TSRPartVolume(id: id, segment: seg, a: c - DVec3(0, h, 0), b: c + DVec3(0, h, 0), r: A.copvDiameter / 2))
        }
        for t in f.thrusters {
            guard let port = tsrRCSPort(t, f) else { continue }
            let out = simd_normalize(DVec3(port.position.x, 0, port.position.z))
            v.append(TSRPartVolume(id: t.id, segment: t.segment, a: port.position - out * 0.15, b: port.position + out * 0.15, r: 0.2))
        }
        if f.fairing == "attached" { axial("fairing", f.segFp, 0, A.fairingLength * 0.9) }
        if f.fairing == "separated" && !f.payloadSep {
            v.append(TSRPartVolume(id: "payload", segment: f.segP, a: DVec3(0, 0, 0), b: DVec3(0, 0.25, 0), r: 0.6))
        }
        return v
    }

    /// World endpoints of a part volume (nil when its segment has no pose).
    private func tsrVolumeWorld(_ pv: TSRPartVolume, _ poses: [String: FlightSim.Pose]) -> (DVec3, DVec3)? {
        guard let pose = poses[pv.segment.name] else { return nil }
        let s = pv.segment
        let la: DVec3 = s.toBody(pv.a) - s.offset
        let lb: DVec3 = s.toBody(pv.b) - s.offset
        let wa: DVec3 = tsrWorld(pose.position + simd_act(pose.orientation, la))
        let wb: DVec3 = tsrWorld(pose.position + simd_act(pose.orientation, lb))
        return (wa, wb)
    }

    /// Ray vs capped cylinder a→b, radius r: nearest positive hit distance.
    static func rayCylinder(_ o: DVec3, _ d: DVec3, _ a: DVec3, _ b: DVec3, _ r: Double) -> Double? {
        rayCappedCylinder(o, d, a, b, r)
    }

    func tsrPick(_ ray: Ray, _ f: FlightSim) -> String? {
        let poses = f.segmentPoses()
        var best: (Double, String)? = nil
        for pv in tsrPartVolumes(f) {
            guard let w = tsrVolumeWorld(pv, poses) else { continue }
            if let t = GameEngine.rayCylinder(ray.origin, ray.direction, w.0, w.1, pv.r), best == nil || t < best!.0 { best = (t, pv.id) }
        }
        return best?.1
    }

    /// Selected part: blue pulse volume for the renderer and the bubble's screen anchor (points, top-left origin).
    func tsrSelection(_ fl: FlightSim, cam: DVec3, view: float4x4, into f: inout FrameState) {
        guard let sel = ui.tsrSelected, let pv = tsrPartVolumes(fl).first(where: { $0.id == sel }),
              let w = tsrVolumeWorld(pv, fl.segmentPoses()) else {
            if ui.tsrSelectedAnchor != nil { ui.tsrSelectedAnchor = nil }
            return
        }
        let pulse: Double = 0.55 + 0.45 * sin(simTime * 6.0)
        f.selA = Vec4((w.0 - cam).float, Float(pv.r))
        f.selB = Vec4((w.1 - cam).float, Float(pulse))
        let mid: DVec3 = (w.0 + w.1) * 0.5 - cam
        let aspect = Float(viewSize.width / max(viewSize.height, 1))
        let vp: float4x4 = camera.projection(aspect: aspect) * view
        let clip: Vec4 = vp * Vec4(mid.float, 1)
        var anchor: CGPoint? = nil
        if clip.w > 1e-4 {
            let nx = Double(clip.x / clip.w), ny = Double(clip.y / clip.w)
            let sx: Double = (nx * 0.5 + 0.5) * Double(viewSize.width)
            let sy: Double = (0.5 - ny * 0.5) * Double(viewSize.height)
            anchor = CGPoint(x: sx, y: sy)
        }
        let old = ui.tsrSelectedAnchor
        let moved: Bool = {
            guard let a = anchor, let o = old else { return (anchor == nil) != (old == nil) }
            return abs(a.x - o.x) > 0.5 || abs(a.y - o.y) > 0.5
        }()
        if moved { ui.tsrSelectedAnchor = anchor }
    }

    /// Builder craft in flight: every part drawn from its segment's pose (CraftFlightPlan placements); engines swung
    /// about their gimbal pivot; fairing halves from their own segments; tank parts carry their tanks' frost.
    func tsrCraftDraws(_ f: FlightSim, _ plan: CraftFlightPlan, cam: DVec3) -> [CraftDraw] {
        let poses = f.segmentPoses()
        let states = f.engineStates
        var out: [CraftDraw] = []
        func segMatrix(_ name: String) -> float4x4? {
            guard let p = poses[name] else { return nil }
            let q = p.orientation
            let qf = simd_quatf(ix: Float(q.imag.x), iy: Float(q.imag.y), iz: Float(q.imag.z), r: Float(q.real))
            return float4x4(translation: (tsrWorld(p.position) - cam).float) * float4x4(qf)
        }
        func local(_ cp: CraftPose) -> float4x4 {
            let q = cp.rotation
            let qf = simd_quatf(ix: Float(q.imag.x), iy: Float(q.imag.y), iz: Float(q.imag.z), r: Float(q.real))
            return float4x4(translation: cp.position.float) * float4x4(qf)
        }
        let seg: [String: FlightSegment] = ["booster": f.segB, "upper": f.segU, "payload": f.segP]
        var segs: [String] = []
        defer { tsrCraftSegs = segs }
        for (id, pl) in plan.placements {
            guard let part = plan.craft.part(id) else { continue }
            if part.kind == .fairing {
                for (h, name) in [(1, "fairing.plusX"), (2, "fairing.minusX")] {
                    guard let m = segMatrix(name) else { continue }
                    out.append(CraftDraw(part: part, half: h, model: m * local(pl.pose)))
                    segs.append(name)
                }
                continue
            }
            guard let m = segMatrix(pl.segment) else { continue }
            var model = m * local(pl.pose)
            var d = CraftDraw(part: part, model: model)
            if part.kind == .engine, let k = plan.engineParts.firstIndex(of: id), k < states.count {
                let st = states[k]
                let piv = Vec3(0, -0.25, 0)
                let g = float4x4(rotationAxis: Vec3(0, 0, 1), angle: Float(st.gimbalYaw)) * float4x4(rotationAxis: Vec3(1, 0, 0), angle: Float(st.gimbalPitch))
                model = model * float4x4(translation: piv) * g * float4x4(translation: -piv)
                d.model = model
                d.glow = craftGlow[id] ?? SIMD2<Float>(293, 0)
            }
            if part.kind.articulated {
                d.articulation = craftArticulation(f, part: part, segment: seg[pl.segment], model: model)
            }
            if part.kind == .tank, seg[pl.segment] != nil {
                // frost of this part's own oxidiser / fuel tanks: up to each liquid level, lagging as it drains
                // (GameEngine+Frost; kerolox: the LOX side only)
                d.frostDraw = craftTankFrost(segment: pl.segment, partID: id, partPose: local(pl.pose))
            }
            out.append(d)
            segs.append(pl.segment)
        }
        return out
    }

    /// Tappable volumes of a builder craft in flight: each part as a capped cylinder in its segment frame, mapped to
    /// the FlightSim part ids (engines, booster / upper tanks, interstage, fairing, payload, RCS pods).
    private func craftPartVolumes(_ f: FlightSim, _ plan: CraftFlightPlan) -> [TSRPartVolume] {
        var v: [TSRPartVolume] = []
        let seg: [String: FlightSegment] = ["booster": f.segB, "upper": f.segU, "payload": f.segP, "fairing.plusX": f.segFp]
        var podIndex: [String: Int] = [:]
        for id in plan.placements.keys.sorted() {
            guard let pl = plan.placements[id], let part = plan.craft.part(id), let s = seg[pl.segment] else { continue }
            let a: DVec3 = pl.pose.point(DVec3(0, part.bottomY, 0))
            let b: DVec3 = pl.pose.point(DVec3(0, part.topY, 0))
            var pid: String? = nil
            switch part.kind {
            case .engine:
                if let k = plan.engineParts.firstIndex(of: id), k < f.engines.count { pid = f.engines[k].id }
            case .tank: pid = pl.segment == "booster" ? "booster.lox" : (pl.segment == "upper" ? "upper.lox" : nil)
            case .interstage, .decoupler: pid = pl.segment == "booster" ? "interstage" : nil
            case .fairing: pid = f.fairing == "attached" ? "fairing" : nil
            case .payload: pid = (f.fairing == "separated" || plan.fairingPart == nil) && !f.payloadSep ? "payload" : nil
            case .rcsTank: pid = pl.segment == "booster" || pl.segment == "upper" ? pl.segment + ".n2" : nil
            case .rcs:
                let prefix = pl.segment
                // podIndex counts PORTS (an RCS part has 1, 4 or 5): its first port's id stands for the part
                let n = podIndex[prefix, default: 0]
                podIndex[prefix] = n + part.rcsKind.portCount
                pid = "\(prefix).rcs.\(n)"
                let st: RCSStyle = part.rcsKind
                let c: DVec3 = pl.pose.point(DVec3(max(st.standOff * 0.5, 0.05), 0, 0))
                v.append(TSRPartVolume(id: pid!, segment: s, a: c - DVec3(0, st.topY, 0), b: c + DVec3(0, st.topY, 0),
                                       r: st.outerRadius + 0.05))
                continue
            default: break
            }
            guard let i = pid else { continue }
            v.append(TSRPartVolume(id: i, segment: s, a: a, b: b, r: part.outerRadius))
        }
        return v
    }

    func tsrComponentDraws(_ f: FlightSim, cam: DVec3) -> [(Int, float4x4)] {
        let poses = f.segmentPoses()
        let m = tsrModel
        let cfg = m.config
        func segModel(_ name: String, meshOrigin: Float) -> float4x4? {
            guard let p = poses[name] else { return nil }
            let q = p.orientation
            let qf = simd_quatf(ix: Float(q.imag.x), iy: Float(q.imag.y), iz: Float(q.imag.z), r: Float(q.real))
            return float4x4(translation: (tsrWorld(p.position) - cam).float) * float4x4(qf) * float4x4(translation: Vec3(0, -meshOrigin, 0))
        }
        var out: [(Int, float4x4)] = []
        // component indices follow StackModel.all: booster, engines 0…8, interstage, s2, rvac, fairingA, fairingB, adapter, banana
        let nE = m.engines.count
        let iInter = 1 + nE, iS2 = iInter + 1, iRvac = iS2 + 1, iFA = iRvac + 1, iFB = iFA + 1, iAd = iFB + 1, iBan = iAd + 1
        let states = f.engineStates
        func gimbalRot(_ st: FlightEngineState) -> float4x4 {
            float4x4(rotationAxis: Vec3(0, 0, 1), angle: Float(st.gimbalYaw)) * float4x4(rotationAxis: Vec3(1, 0, 0), angle: Float(st.gimbalPitch))
        }
        if let b = segModel("booster", meshOrigin: 0) {
            out.append((0, b * m.booster.restTransform))
            out.append((iInter, b * m.interstage.restTransform))
            for (k, comp) in m.engines.enumerated() {
                // the sim's engine k sits where the mesh's engine k sits (same ring layout)
                let st: FlightEngineState? = k < states.count ? states[k] : nil
                let g = st.map { gimbalRot($0) } ?? matrix_identity_float4x4
                out.append((1 + k, b * comp.restTransform * g))
            }
        }
        if let u = segModel("upper", meshOrigin: cfg.s2Base) {
            out.append((iS2, u * m.s2.restTransform))
            let g = states.last.map { gimbalRot($0) } ?? matrix_identity_float4x4
            out.append((iRvac, u * m.rvac.restTransform * g))
            out.append((iAd, u * m.payloadAdapter.restTransform))
        }
        // fairing halves: the segment frame is the fairing base centre; StackMesh parts hang off the hinge
        if let a = segModel("fairing.plusX", meshOrigin: cfg.s2Top) { out.append((iFA, a * m.fairingA.restTransform)) }
        if let bb = segModel("fairing.minusX", meshOrigin: cfg.s2Top) { out.append((iFB, bb * m.fairingB.restTransform)) }
        if let p = segModel("payload", meshOrigin: cfg.s2Top + cfg.adapterHeight) { out.append((iBan, p * m.banana.restTransform)) }
        // segment of each draw (reentry heating: which body's glow it takes)
        tsrComponentSegs = out.map { (idx, _) -> String in
            if idx == iS2 || idx == iRvac || idx == iAd { return "upper" }
            if idx == iFA { return "fairing.plusX" }
            if idx == iFB { return "fairing.minusX" }
            if idx == iBan { return "payload" }
            return "booster"                                   // booster, its engines, the interstage
        }
        return out
    }
}
