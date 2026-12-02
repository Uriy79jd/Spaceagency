import Foundation
import simd
import CoreGraphics

/// BUILDER routing (Mega Bay scene): input → Builder, camera focus, weld FX, handles, UI push.
extension GameEngine {

    // MARK: scene

    /// Camera inside the Mega Bay, orbiting the craft (or the tapped part).
    func frameBuilderCamera() {
        camera.stopFollowing()
        camera.planet = nil
        camera.frame = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
        camera.maxDistance = 420
        camera.near = 0.05
        camera.mapBlend = 0
        camera.pitchMin = -0.35
        camera.pitchMax = 1.45
        let (c, size) = builder.craftFocus()
        // looking at the craft from the door side (the stand behind the camera's shoulder), slightly from below
        camera.yaw = -1.25
        camera.pitch = 0.12
        camera.distance = min(max(size * 1.15, 14), 240)
        camera.distanceGoal = nil
        camera.screenOffset = .zero
        builderFocus = c
        camera.follow(c)
    }

    /// Smoothly move the orbit pivot to a part (tap focus) or the whole craft.
    func builderFocusOn(_ id: Int?) {
        if let id = id, let (c, size) = builder.focusPoint(id) {
            builderFocusGoal = c
            camera.distanceGoal = min(max(size * 2.6, 6), 200)
        } else {
            let (c, size) = builder.craftFocus()
            builderFocusGoal = c
            camera.distanceGoal = min(max(size * 1.15, 14), 240)
        }
    }

    /// Per frame (real time): builder animations, focus easing, weld sparks + click.
    func builderFrame(_ dt: Double) {
        builder.tick(dt)
        if let g = builderFocusGoal {
            let k: Double = 1 - exp(-dt * 5)
            builderFocus += (g - builderFocus) * k
            if simd_length(g - builderFocus) < 0.01 { builderFocus = g; builderFocusGoal = nil }
        }
        camera.animate(dt: dt)
        camera.follow(builderFocus)
        // new welds: spark burst around the seam + the click / clunk + haptic (UI watches attachCount)
        if builder.attachCount != lastAttachSeen {
            lastAttachSeen = builder.attachCount
            audio.click()
            for w in builder.welds where w.age < 0.05 { emitWeldSparks(w) }
        }
    }

    private func emitWeldSparks(_ w: WeldFX) {
        let c = w.center.float
        let ax = simd_normalize(w.axis).float
        // two vectors spanning the seam plane
        let ref: Vec3 = abs(ax.y) < 0.9 ? Vec3(0, 1, 0) : Vec3(1, 0, 0)
        let u = simd_normalize(simd_cross(ax, ref))
        let v = simd_cross(ax, u)
        let r = Float(w.radius)
        let n = Int(30 + min(r, 5) * 22)
        particles.burst(count: n) { g in
            let a: Float = g.unit() * 2 * .pi
            let radial: Vec3 = u * cosf(a) + v * sinf(a)
            let pos: Vec3 = c + radial * (r + 0.03)
            let speed: Float = 2.5 + g.unit() * 5.5
            let vel: Vec3 = (radial * 0.8 + ax * (g.signed() * 0.6) + Vec3(0, 0.6, 0)) * speed
            let life: Float = 0.25 + g.unit() * 0.5
            return Particle(pos: pos, vel: vel, age: 0, life: life, size0: 0.035, size1: 0.01, kind: .spark,
                            rot: g.unit() * 6.28, seed: g.unit())
        }
    }

    // MARK: input

    func builderTap(at p: CGPoint) {
        let ray = camera.ray(at: p, viewSize: viewSize)
        if let h = builder.pick(ray) {
            if builder.multiSelect && builder.selected != nil {
                builder.toggleMulti(h.id)          // multi-select: add / remove, inspector stays on its part
            } else {
                builder.select(h.id)
                builderFocusOn(h.id)
            }
            UIFeedback.play(.select)                // the shared UI click + light haptic (blue pulse on the part)
        } else {
            if builder.selected != nil { UIFeedback.play(.back) }
            builder.select(nil)
        }
        pushBuilderUI(force: true)
    }

    /// One-finger pan began at `p`: true = it grabbed a part (the pan moves it instead of orbiting).
    func builderPanBegan(at p: CGPoint) -> Bool {
        let ray = camera.ray(at: p, viewSize: viewSize)
        guard let h = builder.pick(ray), builder.beginMove(h.id) else { return false }
        builder.updateDrag(ray: ray, camDist: camera.distance, overTray: false)
        pushBuilderUI(force: true)
        return true
    }

    func builderPanMoved(to p: CGPoint, overTray: Bool) {
        let ray = camera.ray(at: p, viewSize: viewSize)
        builder.updateDrag(ray: ray, camDist: camera.distance, overTray: overTray)
        pushBuilderUI(force: false)
    }

    func builderPanEnded(overTray: Bool) {
        builder.endDrag()
        if let s = builder.selected { builderFocusOn(s) }
        pushBuilderUI(force: true)
    }

    /// Carry a new part in from the tray (`p` in the Metal view's points).
    func builderTrayDrag(_ kind: CraftPartKind, engine: EngineModel, at p: CGPoint, overTray: Bool) {
        if !builder.isDragging { builder.beginTrayDrag(kind, engine: engine) }
        builderPanMoved(to: p, overTray: overTray)
    }

    func builderTrayDragEnd(overTray: Bool) {
        builder.updateDragOverTray(overTray)
        builderPanEnded(overTray: overTray)
    }

    func builderQuickAdd(_ kind: CraftPartKind, engine: EngineModel) {
        builder.quickAdd(kind, engine: engine)
        if let s = builder.selected { builderFocusOn(s) }
        pushBuilderUI(force: true)
    }

    /// Resize-handle drag (screen translation since the gesture began, points).
    func builderHandleDrag(_ id: String, translation t: CGSize, phase: Int) {
        guard let s = builder.selected, let part = builder.craft.part(s), let (c, _) = builder.focusPoint(s) else { return }
        if phase == 0 {
            builder.beginLiveEdit()
            handleStart = (part.height, part.diameter)
        }
        let dist: Double = max(simd_length(camera.eye - c), 1)
        let mpp: Double = 2 * dist * tan(Double(camera.fovY) / 2) / max(Double(viewSize.height), 1)   // metres per point
        if id == "height" {
            builder.setHeight(handleStart.0 - Double(t.height) * mpp, live: true)
        } else {
            builder.setDiameter(handleStart.1 + 2 * Double(t.width) * mpp, live: true)
        }
        if phase == 2 { builder.endLiveEdit() }
        pushBuilderUI(force: phase != 1)
    }

    // MARK: UI push

    func pushBuilderUI(force: Bool) {
        let u = builder.uiState()
        if force || u != ui.builder { ui.builder = u }
    }

    /// Screen positions of the resize handles (throttled to 0.5 pt changes).
    func updateBuilderHandles(cam: DVec3, view: float4x4) {
        let aspect = Float(viewSize.width / max(viewSize.height, 1))
        let vp: float4x4 = camera.projection(aspect: aspect) * view
        // camera right (world) from the view matrix rows
        let right = DVec3(Double(view.columns.0.x), Double(view.columns.1.x), Double(view.columns.2.x))
        var list: [BuilderHandle] = []
        for (id, w) in builder.handleWorldPoints(camRight: right) {
            let rel: DVec3 = w - cam
            let clip: Vec4 = vp * Vec4(rel.float, 1)
            guard clip.w > 0.01 else { continue }
            let nx = Double(clip.x / clip.w), ny = Double(clip.y / clip.w)
            let sx: Double = (nx * 0.5 + 0.5) * Double(viewSize.width)
            let sy: Double = (0.5 - ny * 0.5) * Double(viewSize.height)
            list.append(BuilderHandle(id: id, x: (sx * 2).rounded() / 2, y: (sy * 2).rounded() / 2))
        }
        if list != ui.builderHandles { ui.builderHandles = list }
    }

    // MARK: actions

    func builderLaunch() {
        guard let plan = CraftFlightPlan.make(builder.craft) else {
            builder.say(CraftFlightPlan.problem(builder.craft) ?? "This craft can't fly yet")
            pushBuilderUI(force: true)
            return
        }
        builder.save()
        enterTSR(plan: plan)
        hideMenu()
    }
}

extension Builder {
    func updateDragOverTray(_ over: Bool) { setOverTray(over) }
}

extension GameEngine {
    /// UI edits on the builder: run, then publish the new state.
    func builderEdit(_ f: (Builder) -> Void) {
        f(builder)
        pushBuilderUI(force: true)
    }
}
