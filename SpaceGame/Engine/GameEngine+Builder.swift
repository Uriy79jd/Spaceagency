import Foundation
import simd
import CoreGraphics

/// BUILDER routing (Mega Bay scene): input → Builder, camera focus, weld FX, handles, UI push.
extension GameEngine {

    // MARK: scene

    // Builder camera (Ren build-189 feedback, Juno / KSP style): the orbit pivot rides on the craft. One finger orbits
    // around it, two fingers drag it up / down the whole craft (and a little sideways), pinch zooms toward it.
    // The pivot is clamped to the craft's bounds (+ margin) every frame, so it follows the craft as it grows;
    // pitch goes from straight above down to −77°, with the eye stopping at the bay floor and looking up (the craft
    // stands on a build stand with ≥ 4 m under its lowest part). Zoom limits scale with the craft.

    /// Zoom limits for the current craft size.
    private func builderZoomLimits() -> (lo: Double, hi: Double, frame: Double) {
        let b = builder.worldBounds()
        let size: Double = max(b.hi - b.lo, 2 * b.radius, 6)
        // the eye may go right up to (and into) a tank: interior mounting (Builder+Interior) is unlocked from inside
        let lo: Double = 0.35
        let hi: Double = min(max(size * 3.2, 60), 420)
        let frame: Double = min(max(size * 1.15, 12), hi)
        return (lo, hi, frame)
    }

    /// Camera inside the Mega Bay, framing the whole craft.
    func frameBuilderCamera() {
        camera.stopFollowing()
        camera.planet = nil
        camera.frame = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)
        camera.near = 0.05
        camera.mapBlend = 0
        camera.pitchMin = -1.35
        camera.pitchMax = 1.45
        camera.floorY = 0.45
        let z = builderZoomLimits()
        camera.minDistance = z.lo
        camera.maxDistance = z.hi
        let (c, _) = builder.craftFocus()
        // looking at the craft from the door side (the stand behind the camera's shoulder), slightly from below
        camera.yaw = -1.25
        camera.pitch = 0.12
        camera.distance = z.frame
        camera.distanceGoal = nil
        camera.screenOffset = .zero
        builderFocus = c
        builderFocusGoal = nil
        camera.follow(c)
    }

    /// Camera defaults for the other scenes (the builder widens them).
    func resetBuilderCameraLimits() {
        camera.pitchMin = -0.35
        camera.minDistance = 2.5
        camera.floorY = 0.25
    }

    /// Smoothly move the orbit pivot to a part (double tap) or frame the whole craft (nil: "Frame craft").
    func builderFocusOn(_ id: Int?) {
        let z = builderZoomLimits()
        if let id = id, let (c, size) = builder.focusPoint(id) {
            builderFocusGoal = c
            // a part inside a tank: close in (its tank stays see-through while it is selected)
            let interior: Bool = builder.craft.part(id)?.isInterior ?? false
            let d: Double = interior ? max(size * 1.8, 2.2) : max(size * 2.6, 6, z.lo)
            camera.distanceGoal = min(d, z.hi)
        } else {
            let (c, _) = builder.craftFocus()
            builderFocusGoal = c
            camera.distanceGoal = z.frame
        }
    }

    /// Two-finger drag in the bay: vertical moves the pivot up / down the craft, horizontal slides it sideways
    /// (the scene follows the fingers). Bumps a detent tick when it reaches the top or bottom of the craft.
    func builderPan(dx: Double, dy: Double, viewHeight: Double) {
        builderFocusGoal = nil
        let mpp: Double = camera.distance * 2 * tan(Double(camera.fovY) / 2) / max(viewHeight, 1)
        let right = DVec3(cos(camera.yaw), 0, -sin(camera.yaw))
        let before = builderFocus
        builderFocus += DVec3(0, dy * mpp, 0) - right * (dx * mpp)
        let wasClamped = clampBuilderFocus()
        if wasClamped && abs(builderFocus.y - before.y) < 1e-6 && abs(dy) > 0.5 && !builderFocusAtEnd {
            UIFeedback.play(.detent)
        }
        builderFocusAtEnd = wasClamped
        camera.follow(builderFocus)
    }

    /// Keeps the pivot on the craft: y within its bottom…top (+ margin), sideways within its radius (+ margin).
    @discardableResult
    func clampBuilderFocus() -> Bool {
        let b = builder.worldBounds()
        let margin: Double = max(2, 0.06 * (b.hi - b.lo))
        var f = builderFocus
        f.y = clampd(f.y, b.lo - margin, b.hi + margin)
        var h = SIMD2<Double>(f.x - b.axis.x, f.z - b.axis.z)
        let maxH: Double = b.radius + 3
        let hl = simd_length(h)
        if hl > maxH { h *= maxH / hl }
        f.x = b.axis.x + h.x
        f.z = b.axis.z + h.y
        let moved = simd_length(f - builderFocus) > 1e-9
        builderFocus = f
        return moved
    }

    /// Double tap in the bay: a part = focus on it; empty space = frame the whole craft.
    func builderDoubleTap(at p: CGPoint) {
        let ray = camera.ray(at: p, viewSize: viewSize)
        if let h = builder.pick(ray) {
            builder.select(h.id)
            builderFocusOn(h.id)
            UIFeedback.play(.select)
        } else {
            builderFocusOn(nil)
            UIFeedback.play(.tap)
        }
        pushBuilderUI(force: true)
    }

    /// Per frame (real time): builder animations, focus easing, weld sparks + click.
    func builderFrame(_ dt: Double) {
        builder.tick(dt)
        if let g = builderFocusGoal {
            let k: Double = 1 - exp(-dt * 5)
            builderFocus += (g - builderFocus) * k
            if simd_length(g - builderFocus) < 0.01 { builderFocus = g; builderFocusGoal = nil }
        }
        // the craft grows / shrinks: zoom limits and the pivot follow it
        let z = builderZoomLimits()
        camera.minDistance = z.lo
        camera.maxDistance = z.hi
        if camera.distanceGoal == nil { camera.distance = clampd(camera.distance, z.lo, z.hi) }
        if builderFocusGoal == nil { clampBuilderFocus() }
        camera.animate(dt: dt)
        camera.follow(builderFocus)
        // inside a tank (or the near plane cutting its hull): x-ray fade + interior placement (Builder+Interior)
        let nearM: Double = max(Double(camera.near), camera.distance * 0.004)
        let tf: Double = tan(Double(camera.fovY) / 2)
        let aspect: Double = Double(viewSize.width / max(viewSize.height, 1))
        let reach: Double = nearM * (1 + tf * tf * (1 + aspect * aspect)).squareRoot()
        builder.updateInteriorCamera(eye: camera.eye, nearReach: reach, dt: dt)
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
                builder.select(h.id)            // select only: the camera stays put (double tap focuses)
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
        guard builderMoveMode else { return false }
        let ray = camera.ray(at: p, viewSize: viewSize)
        guard let h = builder.pick(ray), builder.beginMove(h.id) else { return false }
        builder.updateDrag(ray: ray, camDist: camera.distance, overTray: false)
        pushBuilderUI(force: true)
        return true
    }

    /// Gizmo hand handle: start moving the selected part (then builderPanMoved / builderPanEnded as for a drag).
    func builderGizmoMoveBegan() -> Bool {
        guard let s = builder.selected, builder.beginMove(s) else {
            builder.say("The base part stays on the stand: move the parts on it")
            pushBuilderUI(force: true)
            return false
        }
        UIFeedback.play(.tap)
        pushBuilderUI(force: true)
        return true
    }

    func builderPanMoved(to p: CGPoint, overTray: Bool) {
        let ray = camera.ray(at: p, viewSize: viewSize)
        let wasSnapped = builder.drag?.target != nil
        builder.updateDrag(ray: ray, camDist: camera.distance, overTray: overTray,
                           finger: SIMD2<Double>(Double(p.x), Double(p.y)), project: builderProjector())
        // light tick when the dragged part finds / loses an attach point (the weld click comes on drop)
        let snapped = builder.drag?.target != nil
        if snapped != wasSnapped { UIFeedback.play(snapped ? .detent : .back) }
        pushBuilderUI(force: false)
    }

    func builderPanEnded(overTray: Bool) {
        builder.endDrag()                   // the camera stays where the player put it
        if !ui.builderNodes.isEmpty { ui.builderNodes = [] }
        pushBuilderUI(force: true)
    }

    /// World → view points for the current builder camera (nil behind the camera).
    func builderProjector() -> (DVec3) -> SIMD2<Double>? {
        let aspect = Float(viewSize.width / max(viewSize.height, 1))
        let vp: float4x4 = camera.projection(aspect: aspect) * camera.viewMatrixRelative()
        let eye = camera.eye
        let w = Double(viewSize.width), h = Double(viewSize.height)
        return { p in
            let rel: DVec3 = p - eye
            let clip: Vec4 = vp * Vec4(rel.float, 1)
            guard clip.w > 0.01 else { return nil }
            let nx = Double(clip.x / clip.w), ny = Double(clip.y / clip.w)
            let sx: Double = (nx * 0.5 + 0.5) * w
            let sy: Double = (0.5 - ny * 0.5) * h
            return SIMD2<Double>(sx, sy)
        }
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
        // attach points while dragging (bottom nodes / thrust planes visible from any angle)
        var nodes: [BuilderNodeMarker] = []
        if builder.isDragging {
            let pr = builderProjector()
            for m in builder.nodeMarkers() {
                guard let p = pr(m.world) else { continue }
                nodes.append(BuilderNodeMarker(id: m.id, x: (p.x * 2).rounded() / 2, y: (p.y * 2).rounded() / 2, on: m.on))
            }
        }
        if nodes != ui.builderNodes { ui.builderNodes = nodes }
        // gizmo cluster anchor: the selected part's centre on screen (+ its on-screen half height)
        var g: BuilderGizmo? = nil
        if !builder.isDragging, let s = builder.selected, let (c, size) = builder.focusPoint(s) {
            let pr = builderProjector()
            if let a = pr(c), let t = pr(c + DVec3(0, size / 2, 0)) {
                g = BuilderGizmo(x: (a.x * 2).rounded() / 2, y: (a.y * 2).rounded() / 2, halfH: max(abs(a.y - t.y), 14).rounded())
            }
        }
        if g != ui.builderGizmo { ui.builderGizmo = g }
    }

    // MARK: start chooser + save / load (Physics/CraftLibrary.swift)

    func builderStartNew() {
        builder.newCraft()
        ui.builderStart = false
        frameBuilderCamera()
        pushBuilderUI(force: true)
    }

    func builderContinue() {
        ui.builderStart = false
        pushBuilderUI(force: true)
    }

    /// Load a saved design / preset onto the floor (from the start card or the builder's Load sheet).
    func builderLoad(key: String) {
        builder.load(key: key)
        ui.builderStart = false
        frameBuilderCamera()
        pushBuilderUI(force: true)
    }

    func builderLibrary() -> [CraftEntry] { CraftStore.list() }

    func builderSave(as name: String?) {
        builder.save(as: name)
        pushBuilderUI(force: true)
    }

    func builderDeleteSaved(key: String) {
        CraftStore.delete(key: key)
        builder.libraryChanged(renamed: key, to: nil)
        pushBuilderUI(force: true)
    }

    /// false: that name is taken (or a preset).
    func builderRenameSaved(key: String, to name: String) -> Bool {
        guard CraftStore.rename(key: key, to: name) else { return false }
        builder.libraryChanged(renamed: key, to: CraftStore.key(CraftStore.clean(name)))
        pushBuilderUI(force: true)
        return true
    }

    func builderDuplicateSaved(key: String) -> String? { CraftStore.duplicate(key: key) }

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
