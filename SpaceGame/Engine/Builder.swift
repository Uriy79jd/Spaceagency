// Builder.swift — the Builder class: craft + selection state, undo / redo, new / load / save / rename, per-frame
// tick (lift, bay height, welds, bounce), world poses + draws, picking and multi-select. Extensions:
// Builder+Placement (tray add, drag & snap, weld), Builder+Inspector (part edits, action groups), Builder+UIState;
// reported value types in BuilderState.swift. Routed from GameEngine+Builder.swift; UI in UI/Builder/.

import Foundation
import simd

/// The BUILDER (Ren 2026-12-02): Juno / KSP style craft editing inside the Mega Bay. Owns the craft being built,
/// selection, drag-and-snap placement, resize handles, symmetry, undo, and the bay's size. Foundation + simd only;
/// GameEngine routes input here and draws what it reports.
final class Builder {
    var craft: Craft
    var selected: Int? = nil
    var gridSnap = true
    var symmetry = 1
    var undoStack: [Craft] = []
    var redoStack: [Craft] = []
    private(set) var stats = CraftStats()
    private(set) var poses: [Int: CraftPose] = [:]
    /// Craft origin height above the bay floor (root base on the build mount; lifted if engines would hit the floor).
    private(set) var lift: Double = MegaBayMesh.mountHeight
    private var liftGoal: Double = MegaBayMesh.mountHeight
    private(set) var bayHeight: Double = MegaBayMesh.minHeight
    private var bayGoal: Double = MegaBayMesh.minHeight
    var welds: [WeldFX] = []
    var attachCount = 0
    private(set) var toast: String? = nil
    private var toastTime = 0.0
    private var time = 0.0
    /// Parts that just attached: small scale bounce (part id → age).
    var bounce: [Int: Double] = [:]

    // drag
    struct Drag {
        var ids: [Int]                     // dragged part + subtree (ids in `craft`, or in `carried` for new parts)
        var isNew: Bool
        var original: Craft                // to restore when dropped nowhere
        var freePose = CraftPose()         // where the part floats under the finger (craft frame)
        var target: (parent: Int, attach: CraftAttach)? = nil
        var overTray = false
    }
    var drag: Drag? = nil
    /// The part being carried in from the tray (not in the craft until it attaches).
    var carried: Craft? = nil

    // interior mounting (Builder+Interior.swift)
    /// Tank the camera is inside (or whose hull the near plane cuts): interior placement is unlocked there.
    var interiorTank: Int? = nil
    /// The camera eye in that tank's frame (quick-add aims at the wall it looks at).
    var interiorEye: DVec3? = nil
    /// X-ray fade per tank part id (0 = solid hull, 1 = see-through shell), eased every frame.
    var xray: [Int: Double] = [:]

    /// Saved design the working craft came from (file key; nil = never saved / a preset). Save defaults to it.
    private(set) var sourceKey: String? = nil
    /// The craft as last saved / loaded (unsaved-changes dot in the top bar).
    private var savedCraft: Craft? = nil

    init() {
        if let cur = CraftStore.loadCurrent() {
            craft = cur.craft
            sourceKey = cur.source
            savedCraft = cur.source.flatMap { CraftStore.load(key: $0) }
        } else {
            craft = Craft.tsr()
        }
        refresh()
        lift = liftGoal
        bayHeight = bayGoal
        if let n = CraftStore.takeNotice(CraftStore.currentKey) { say(n) }
    }

    var origin: DVec3 { MegaBayMesh.center + DVec3(0, lift, 0) }

    // MARK: derived state

    /// Bumps whenever the craft or a dragged part changes (shadow cache key).
    var revision = 0

    func refresh() {
        revision += 1
        craft.syncInterior()                       // interior parts fitted, tanks' displaced volume current
        poses = craft.layout()
        stats = craft.stats()
        let ext = craft.extent(poses)
        // build stand: the root sits on the mount ring; a craft with parts hanging low is raised so its lowest part
        // clears the floor by 4 m (room for the camera to look up at the engines from below)
        liftGoal = max(MegaBayMesh.mountHeight, -ext.lo + 4.0)
        bayGoal = MegaBayMesh.height(forRocketTop: liftGoal + ext.hi)
    }

    func commit(_ msg: String? = nil) {
        refresh()
        CraftStore.saveCurrent(craft, source: sourceKey)
        if let m = msg { say(m) }
    }

    func pushUndo() {
        undoStack.append(craft)
        if undoStack.count > 40 { undoStack.removeFirst() }
        redoStack.removeAll()
    }

    func say(_ m: String) { toast = m; toastTime = time }

    func undo() {
        guard let c = undoStack.popLast() else { return }
        redoStack.append(craft)
        craft = c
        if let s = selected, craft.part(s) == nil { selected = nil }
        commit("Undone")
    }

    func redo() {
        guard let c = redoStack.popLast() else { return }
        undoStack.append(craft)
        craft = c
        if let s = selected, craft.part(s) == nil { selected = nil }
        commit("Redone")
    }

    /// Empty bay: a new rocket (the previous working craft stays one Undo away).
    func newCraft() {
        pushUndo()
        craft = Craft(name: CraftStore.uniqueName("New rocket"))
        selected = nil
        multi = []
        sourceKey = nil
        savedCraft = nil
        commit("New rocket: tap Tank in the parts tray to start")
    }

    /// Load a saved design or a built-in preset (presets load as an unsaved copy: Save asks for a name).
    @discardableResult
    func load(key: String) -> Bool {
        guard let c = CraftStore.load(key: key) else { say("Couldn't open that rocket"); return false }
        pushUndo()
        craft = c
        selected = nil
        multi = []
        let builtIn = key.hasPrefix(CraftStore.builtInPrefix)
        sourceKey = builtIn ? nil : key
        savedCraft = builtIn ? nil : c
        // the store may have repaired the file or restored its backup: say so instead of the plain "Loaded"
        commit(CraftStore.takeNotice(key).map { "“\(c.name)”: \($0)" } ?? "Loaded “\(c.name)”")
        return true
    }

    func rename(_ n: String) {
        craft.name = CraftStore.clean(n)
        commit()
    }

    /// Saving under `name` would replace a different saved design (the UI asks before overwriting).
    func saveWouldOverwrite(_ name: String) -> Bool {
        CraftStore.exists(name) && CraftStore.key(name) != sourceKey
    }

    /// Save under `name` (nil = the current name). Afterwards Save goes to this file without asking.
    func save(as name: String? = nil) {
        if let n = name { craft.name = CraftStore.clean(n) }
        if CraftStore.save(craft) {
            sourceKey = CraftStore.key(craft.name)
            savedCraft = craft
            CraftStore.saveCurrent(craft, source: sourceKey)
            say("Saved “\(craft.name)”")
        } else {
            say("Couldn't save (storage full?)")
        }
    }

    /// The working craft was saved before (Save writes straight to it).
    var hasSaveFile: Bool { sourceKey != nil }
    var unsaved: Bool { savedCraft != craft }

    /// A saved design was renamed / deleted from the load list: keep the working craft's link to it right.
    func libraryChanged(renamed old: String?, to new: String?) {
        guard let o = old, o == sourceKey else { return }
        sourceKey = new
        if let n = new, let c = CraftStore.load(key: n) { craft.name = c.name; savedCraft = c } else { savedCraft = nil }
        CraftStore.saveCurrent(craft, source: sourceKey)
    }

    // MARK: per-frame

    func tick(_ dt: Double) {
        time += dt
        let k: Double = 1 - exp(-dt * 4)
        lift += (liftGoal - lift) * k
        let kb: Double = 1 - exp(-dt * 2.2)
        bayHeight += (bayGoal - bayHeight) * kb
        if abs(bayGoal - bayHeight) < 0.01 { bayHeight = bayGoal }
        for i in welds.indices { welds[i].age += dt }
        welds.removeAll { $0.age > WeldFX.life }
        for (id, a) in bounce { bounce[id] = a + dt }
        bounce = bounce.filter { $0.value < 0.35 }
        if toast != nil && time - toastTime > 2.4 { toast = nil }
    }

    /// World pose of a part.
    func worldPose(_ id: Int) -> CraftPose? {
        guard let p = poses[id] else { return nil }
        return CraftPose(position: origin + p.position, rotation: p.rotation)
    }

    /// World centre and size of a part (camera focus).
    func focusPoint(_ id: Int) -> (DVec3, Double)? {
        guard let p = craft.part(id), let w = worldPose(id) else { return nil }
        let mid: Double = (p.bottomY + p.topY) / 2
        let size: Double = max(p.topY - p.bottomY, p.outerRadius * 2)
        return (w.point(DVec3(0, mid, 0)), size)
    }

    /// World bounds of the craft for the builder camera: lowest / highest point (world y), radius around the axis,
    /// and a point on the axis (the build-mount centre at the craft origin height).
    func worldBounds() -> (lo: Double, hi: Double, radius: Double, axis: DVec3) {
        let o = origin
        if craft.parts.isEmpty { return (o.y, o.y + 4, 4, o) }
        let ext = craft.extent(poses)
        return (o.y + ext.lo, o.y + ext.hi, max(ext.radius, 1.5), o)
    }

    /// World centre and size of the whole craft.
    func craftFocus() -> (DVec3, Double) {
        let ext = craft.extent(poses)
        let mid: Double = (ext.lo + ext.hi) / 2
        return (origin + DVec3(0, mid, 0), max(ext.hi - ext.lo, 2 * ext.radius, 8))
    }

    /// Draw list for this frame (camera-relative).
    func draws(cam: DVec3) -> [CraftDraw] {
        var out: [CraftDraw] = []
        let pulse: Float = Float(0.5 + 0.5 * sin(time * 2 * Double.pi * 1.0))       // ~1 Hz fade in / out
        let dragged = Set(drag?.ids ?? [])
        for p in craft.parts where !dragged.contains(p.id) || drag?.isNew == true {
            guard let w = worldPose(p.id) else { continue }
            var m = model(w, cam: cam)
            if let a = bounce[p.id] {
                // weld "click": the part settles with a small squash bounce
                let s: Float = 1 + Float(0.035 * sin(a / 0.35 * Double.pi * 2) * exp(-a * 8))
                m = m * float4x4(scaling: Vec3(s, 2 - s, s))
            }
            var d = CraftDraw(part: p, model: m)
            let isSel = (p.id == selected || multi.contains(p.id)) && drag == nil
            // x-ray hull: a tank the camera is in (or whose interior part is selected / placed) fades to a glass shell
            if p.kind.hostsInterior, let x = xray[p.id], x > 0.002 { d.xray = Float(x) }
            // parts inside a see-through tank read through it with a faint accent shell
            if let h = p.isInterior ? p.parent : nil, let x = xray[h], x > 0.002 { d.pulse = Float(0.22 * x) }
            // Juno selection shell: a steady translucent cyan fresnel shell with a slow, subtle breath (PBR.metal)
            if isSel { d.pulse = 0.55 + 0.25 * pulse }
            out.append(d)
        }
        // dragged part(s): at the snap target (solid + rim) or floating under the finger (ghost)
        if let dr = drag {
            let src = dr.isNew ? (carried ?? craft) : craft
            let srcPoses = src.layout()
            guard let headID = dr.ids.first, let headPose = srcPoses[headID] else { return out }
            let place = targetPose(dr) ?? dr.freePose
            let delta = place.then(headPose.inverse)                // moves the whole dragged subtree rigidly
            for id in dr.ids {
                guard let p = src.part(id), let sp = srcPoses[id] else { continue }
                let cp = delta.then(sp)
                var d = CraftDraw(part: p, model: model(CraftPose(position: origin + cp.position, rotation: cp.rotation), cam: cam))
                d.ghost = dr.target == nil
                d.snapped = dr.target != nil
                if dr.target != nil { d.pulse = 0.35 }
                out.append(d)
            }
        }
        return out
    }

    private func model(_ w: CraftPose, cam: DVec3) -> float4x4 {
        let q = w.rotation
        let qf = simd_quatf(ix: Float(q.imag.x), iy: Float(q.imag.y), iz: Float(q.imag.z), r: Float(q.real))
        return float4x4(translation: (w.position - cam).float) * float4x4(qf)
    }

    var bay: BayState { BayState(origin: MegaBayMesh.center, height: Float(bayHeight), cutaway: true) }

    // MARK: picking

    /// Part under a world ray (capped cylinders), nearest first.
    func pick(_ ray: Ray, excluding ex: Set<Int> = []) -> (id: Int, t: Double, point: DVec3)? {
        // parts inside a see-through tank come first (the glass shell doesn't catch the tap)
        if let h = pickInterior(ray, excluding: ex) { return h }
        var best: (Int, Double)? = nil
        for p in craft.parts where !ex.contains(p.id) {
            guard let w = worldPose(p.id) else { continue }
            let a = w.point(DVec3(0, p.bottomY, 0)), b = w.point(DVec3(0, p.topY, 0))
            let r: Double = p.kind == .rcs ? 0.45 : p.outerRadius
            let ca: DVec3 = p.kind == .rcs ? w.point(DVec3(0.17, -0.45, 0)) : a
            let cb: DVec3 = p.kind == .rcs ? w.point(DVec3(0.17, 0.45, 0)) : b
            if let t = rayCappedCylinder(ray.origin, ray.direction, ca, cb, r), best == nil || t < best!.1 { best = (p.id, t) }
        }
        guard let b = best else { return nil }
        return (b.0, b.1, ray.origin + ray.direction * b.1)
    }

    func select(_ id: Int?) {
        selected = id
        if id == nil { multi = [] } else { multi.removeAll { $0 == id } }
    }

    /// Multi-select (inspector toggle): taps add / remove parts to `multi` while the inspector keeps `selected`.
    /// "Add to action" applies to the whole selection (each part with its symmetry siblings).
    var multi: [Int] = []
    var multiSelect = false { didSet { if !multiSelect { multi = [] } } }
    var selection: [Int] { (selected.map { [$0] } ?? []) + multi.filter { $0 != selected } }
    func toggleMulti(_ id: Int) {
        if id == selected { return }
        if let i = multi.firstIndex(of: id) { multi.remove(at: i) } else { multi.append(id) }
    }
}

extension Builder {
    var preflight: CraftFlightPlan.Preflight { CraftFlightPlan.preflight(craft) }
}
