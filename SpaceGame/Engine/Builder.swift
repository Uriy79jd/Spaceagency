import Foundation
import simd

/// One builder part to draw this frame (camera-relative model matrix).
struct CraftDraw {
    var part: CraftPart
    var half: Int = 0                 // fairing halves in flight (CraftMesh.build half)
    var model: float4x4
    var pulse: Float = 0              // > 0: builder tap pulse (DrawUniforms.params.w = 2 + pulse)
    var ghost = false                 // being dragged and not attached (blue see-through)
    var snapped = false               // being dragged onto a valid attach point
    var glow = SIMD2<Float>(293, 0)   // engines: wall temperature, combustion
    var frost: Float = 0              // cryo tanks: frost amount (loaded)
}

/// Mega Bay draw state (renderer).
struct BayState {
    var origin: DVec3                 // world, floor at the mount centre
    var height: Float                 // current (animated) wall height
    var cutaway: Bool                 // builder camera: hide the outer cladding / roof so the near walls see-through
}

/// Weld / snap flash where two parts were just joined.
struct WeldFX {
    var center: DVec3                 // world, on the axis at the seam
    var axis: DVec3
    var radius: Double
    var age: Double = 0
    static let life = 0.45
}

/// A drag handle drawn over the selected part (screen points).
struct BuilderHandle: Equatable, Identifiable {
    var id: String                    // "height", "diameter"
    var x: Double
    var y: Double
}

/// Where the selection gizmo cluster sits (screen points): the selected part's centre and on-screen half height.
struct BuilderGizmo: Equatable {
    var x: Double
    var y: Double
    var halfH: Double
}

/// An attach point shown while dragging a part (screen points); `on` = the dragged part snaps here.
struct BuilderNodeMarker: Equatable, Identifiable {
    var id: String
    var x: Double
    var y: Double
    var on: Bool
}

/// Builder state for the SwiftUI layer (pushed when something changes).
struct BuilderUIState: Equatable {
    var selected: CraftPart? = nil
    var selectedName = ""
    var selectedMass: Double = 0
    var selectedProp: Double = 0
    var selectedThrustSL: Double = 0
    var selectedThrustVac: Double = 0
    var selectedIspSL: Double = 0
    var selectedIspVac: Double = 0
    var selectedStage = 0
    var symmetryCount = 1
    var gridSnap = true
    var partCount = 0
    var totalMassT: Double = 0
    var heightM: Double = 0
    var deltaV: Double = 0
    var liftoffTWR: Double = 0
    var stages: [BuilderStageRow] = []
    var launchProblem: String? = nil
    var craftName = "Untitled"
    var unsaved = false
    var hasSaveFile = false
    var canUndo = false
    var canRedo = false
    var dragging = false
    var dragSnapped = false
    var actions: [BuilderActionRow] = []
    var selectedActions: [Int] = []        // action ids the selected part belongs to
    var selectedActionable = false
    var selectionCount = 0                 // inspector part + multi-selected parts
    var multiSelect = false
    var toast: String? = nil
    var attachCount = 0               // bumps on every attach (haptic + click in the UI)
    var preflight: CraftFlightPlan.Preflight? = nil
}

struct BuilderActionRow: Equatable, Identifiable {
    var id: Int
    var name: String
    var parts: [BuilderActionPart]
    var count: Int = 0                     // parts in the action (symmetry siblings counted)
}

struct BuilderActionPart: Equatable, Identifiable {
    var id: Int
    var name: String
}

struct BuilderStageRow: Equatable, Identifiable {
    var id: Int
    var engines: Int
    var engineName: String
    var propellant: String
    var massT: Double
    var deltaV: Double
    var twr: Double
    var burn: Double
}

/// The BUILDER (Ren 2026-12-02): Juno / KSP style craft editing inside the Mega Bay. Owns the craft being built,
/// selection, drag-and-snap placement, resize handles, symmetry, undo, and the bay's size. Foundation + simd only;
/// GameEngine routes input here and draws what it reports.
final class Builder {
    private(set) var craft: Craft
    private(set) var selected: Int? = nil
    var gridSnap = true
    var symmetry = 1
    private var undoStack: [Craft] = []
    private var redoStack: [Craft] = []
    private(set) var stats = CraftStats()
    private(set) var poses: [Int: CraftPose] = [:]
    /// Craft origin height above the bay floor (root base on the build mount; lifted if engines would hit the floor).
    private(set) var lift: Double = MegaBayMesh.mountHeight
    private var liftGoal: Double = MegaBayMesh.mountHeight
    private(set) var bayHeight: Double = MegaBayMesh.minHeight
    private var bayGoal: Double = MegaBayMesh.minHeight
    private(set) var welds: [WeldFX] = []
    private(set) var attachCount = 0
    private(set) var toast: String? = nil
    private var toastTime = 0.0
    private var time = 0.0
    /// Parts that just attached: small scale bounce (part id → age).
    private var bounce: [Int: Double] = [:]

    // drag
    struct Drag {
        var ids: [Int]                     // dragged part + subtree (ids in `craft`, or in `carried` for new parts)
        var isNew: Bool
        var original: Craft                // to restore when dropped nowhere
        var freePose = CraftPose()         // where the part floats under the finger (craft frame)
        var target: (parent: Int, attach: CraftAttach)? = nil
        var overTray = false
    }
    private(set) var drag: Drag? = nil
    /// The part being carried in from the tray (not in the craft until it attaches).
    private var carried: Craft? = nil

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
    }

    var origin: DVec3 { MegaBayMesh.center + DVec3(0, lift, 0) }

    // MARK: derived state

    /// Bumps whenever the craft or a dragged part changes (shadow cache key).
    private(set) var revision = 0

    private func refresh() {
        revision += 1
        poses = craft.layout()
        stats = craft.stats()
        let ext = craft.extent(poses)
        // build stand: the root sits on the mount ring; a craft with parts hanging low is raised so its lowest part
        // clears the floor by 4 m (room for the camera to look up at the engines from below)
        liftGoal = max(MegaBayMesh.mountHeight, -ext.lo + 4.0)
        bayGoal = MegaBayMesh.height(forRocketTop: liftGoal + ext.hi)
    }

    private func commit(_ msg: String? = nil) {
        refresh()
        CraftStore.saveCurrent(craft, source: sourceKey)
        if let m = msg { say(m) }
    }

    private func pushUndo() {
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
        commit("Loaded “\(c.name)”")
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
            if isSel { d.pulse = 0.08 + 0.25 * pulse }          // gentle breathing; the shell carries the selection
            out.append(d)
            if isSel {
                // Juno selection: a translucent cyan shell a little larger than the part (the ghost pass)
                let grow: Float = 1 + Float(0.12 / max(p.outerRadius, 0.3))
                let mid: Float = Float((p.bottomY + p.topY) / 2)
                let shell: float4x4 = m * float4x4(translation: Vec3(0, mid, 0)) * float4x4(scaling: Vec3(grow, 1 + 0.06 / max(Float(p.topY - p.bottomY), 0.5), grow))
                    * float4x4(translation: Vec3(0, -mid, 0))
                var sd = CraftDraw(part: p, model: shell)
                sd.ghost = true
                out.append(sd)
            }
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
    private(set) var multi: [Int] = []
    var multiSelect = false { didSet { if !multiSelect { multi = [] } } }
    var selection: [Int] { (selected.map { [$0] } ?? []) + multi.filter { $0 != selected } }
    func toggleMulti(_ id: Int) {
        if id == selected { return }
        if let i = multi.firstIndex(of: id) { multi.remove(at: i) } else { multi.append(id) }
    }

    // MARK: tray: add a part (tap = auto-place, drag = carry in)

    /// Tap on a tray item: attach it somewhere sensible (KSP-style "next free node"): engines under the selected /
    /// lowest tank, RCS around the selected / top tank with 4-way symmetry, stack parts on the selected part's top
    /// node or the topmost free top node; an empty floor makes it the root.
    func quickAdd(_ kind: CraftPartKind, engine: EngineModel = .raptor3) {
        var p = Craft.template(kind, engine: engine)
        pushUndo()
        if craft.parts.isEmpty {
            if kind == .engine { say("Start with a tank, then add engines under it"); undoStack.removeLast(); return }
            let id = craft.add(p)
            selected = id
            weldAt(id)
            commit("\(kind.name) placed")
            return
        }
        // match the selected / root diameter for stack parts
        if let s = selected.flatMap({ craft.part($0) }) ?? craft.root, kind.resizableDiameter && kind != .payload && s.kind != .engine && s.kind != .rcs {
            p.diameter = s.diameter
        }
        switch kind {
        case .engine:
            guard let tank = engineTarget() else { say("Add a tank first"); undoStack.removeLast(); return }
            p.propellant = craft.part(tank)?.propellant ?? .methalox
            p.engine = engine.switched(to: p.propellant)
            let taken = craft.children(tank).filter { if case .mount = $0.attach { return true }; return false }
            if taken.isEmpty {
                attachNew(p, parent: tank, attach: .mount(radius: 0, theta: 0), symmetryN: 1)
            } else {
                let tr = craft.part(tank)?.radius ?? 2.9
                let ringR: Double = max(min(tr * 0.68, tr - (p.engine?.def.exitDiameterM ?? 1.3) / 2 - 0.05), 0.5)
                attachNew(p, parent: tank, attach: .mount(radius: ringR, theta: 0), symmetryN: max(symmetry, 3))
            }
        case .rcs:
            guard let tank = selectedOr(.tank) else { say("Add a tank first"); undoStack.removeLast(); return }
            let t = craft.part(tank)!
            attachNew(p, parent: tank, attach: .surface(theta: Double.pi / 4, y: t.topY - 1.2), symmetryN: max(symmetry, 4))
        default:
            guard let node = freeTopNode() else { say("No free node: select a part with an open top"); undoStack.removeLast(); return }
            attachNew(p, parent: node, attach: .stackTop, symmetryN: 1)
        }
        commit("\(kind.name) attached")
    }

    private func selectedOr(_ kind: CraftPartKind) -> Int? {
        if let s = selected, craft.part(s)?.kind == kind { return s }
        // the topmost part of that kind
        var best: (Int, Double)? = nil
        for p in craft.parts where p.kind == kind {
            let y = poses[p.id]?.position.y ?? 0
            if best == nil || y > best!.1 { best = (p.id, y) }
        }
        return best?.0
    }

    /// Tank (or separator) the next engine hangs from: the selected one, else the lowest tank.
    private func engineTarget() -> Int? {
        if let s = selected, let p = craft.part(s), p.mountY != nil { return s }
        var best: (Int, Double)? = nil
        for p in craft.parts where p.kind == .tank {
            let y = poses[p.id]?.position.y ?? 0
            if best == nil || y < best!.1 { best = (p.id, y) }
        }
        return best?.0
    }

    private func freeTopNode() -> Int? {
        let open = craft.openNodes(poses, excluding: []).filter { $0.top }
        if let s = selected, open.contains(where: { $0.part == s }) { return s }
        return open.max { $0.position.y < $1.position.y }?.part
    }

    /// Add a new part with optional radial symmetry (n copies around the parent's axis).
    @discardableResult
    private func attachNew(_ p: CraftPart, parent: Int, attach: CraftAttach, symmetryN n: Int) -> Int {
        var q = p
        q.parent = parent
        q.attach = attach
        var group: Int? = nil
        if n > 1 { group = craft.nextSymmetry; craft.nextSymmetry += 1 }
        q.symmetryGroup = group
        let id = craft.add(q)
        if n > 1 {
            for k in 1..<n {
                let a = Craft.rotated(attach, by: Double(k) * 2 * Double.pi / Double(n))
                _ = craft.cloneSubtree(id, parent: parent, attach: a, symmetryGroup: group)
            }
        }
        selected = id
        refresh()
        weldAt(id)
        if let g = group { for c in craft.parts where c.symmetryGroup == g && c.id != id { weldAt(c.id) } }
        return id
    }

    // MARK: drag & snap

    /// Start carrying a new part from the tray.
    func beginTrayDrag(_ kind: CraftPartKind, engine: EngineModel = .raptor3) {
        var c = Craft()
        var p = Craft.template(kind, engine: engine)
        if let s = selected.flatMap({ craft.part($0) }) ?? craft.root, kind.resizableDiameter && kind != .payload {
            p.diameter = s.kind == .engine || s.kind == .rcs ? p.diameter : s.diameter
        }
        if kind == .engine, let t = engineTarget().flatMap({ craft.part($0) }) {
            p.engine = engine.switched(to: t.propellant)
            p.propellant = t.propellant
        }
        let id = c.add(p)
        carried = c
        drag = Drag(ids: [id], isNew: true, original: craft)
    }

    /// Start moving an existing part (one-finger drag that began on it). The root is not moved (orbit instead).
    func beginMove(_ id: Int) -> Bool {
        guard let p = craft.part(id), p.parent != nil else { return false }
        drag = Drag(ids: craft.subtree(id), isNew: false, original: craft)
        selected = id
        return true
    }

    /// Finger moved: float the part under it and look for a snap target.
    /// `ray` from the camera through the finger; `camFwd` horizontal camera forward; `camDist` orbit distance.
    /// `finger` (view points) + `project` (world → view points) let snapping work in screen space too, so nodes
    /// snap from any camera angle (from below, side-on), not only when the part floats near them in 3-D.
    func updateDrag(ray: Ray, camDist: Double, overTray: Bool, finger: SIMD2<Double>? = nil,
                    project: ((DVec3) -> SIMD2<Double>?)? = nil) {
        guard var dr = drag else { return }
        dr.overTray = overTray
        let src = dr.isNew ? (carried ?? craft) : craft
        guard let head = dr.ids.first, let hp = src.part(head) else { return }
        // float on the vertical plane through the craft axis that faces the camera
        let o = origin
        var n = DVec3(ray.direction.x, 0, ray.direction.z)
        let nl = simd_length(n)
        n = nl > 1e-6 ? n / nl : DVec3(0, 0, 1)
        let denom = simd_dot(ray.direction, n)
        var hit: DVec3 = ray.origin + ray.direction * min(camDist, 60)
        if abs(denom) > 1e-5 {
            let t = simd_dot(o - ray.origin, n) / denom
            if t > 0.5 { hit = ray.origin + ray.direction * t }
        }
        let mid: Double = (hp.bottomY + hp.topY) / 2
        let rollQ = simd_quatd(angle: hp.roll, axis: DVec3(0, 1, 0))
        dr.freePose = CraftPose(position: hit - o - DVec3(0, mid, 0), rotation: rollQ)
        dr.target = overTray ? nil : findTarget(dr, ray: ray, camDist: camDist, part: hp, finger: finger, project: project)
        drag = dr
        revision += 1
    }

    /// Snap search: stack nodes first (bottom node onto an open top node and vice versa), then engine mount planes,
    /// then radial surface attach where the finger ray hits a part. Grid mode quantises angles (15°) and heights
    /// (0.25 m); free mode keeps the exact point and, with nothing hit, attaches to the nearest part where it floats.
    private func findTarget(_ dr: Drag, ray: Ray, camDist: Double, part hp: CraftPart,
                            finger: SIMD2<Double>?, project: ((DVec3) -> SIMD2<Double>?)?) -> (parent: Int, attach: CraftAttach)? {
        let excluded: Set<Int> = dr.isNew ? [] : Set(dr.ids)
        if craft.parts.isEmpty || (craft.parts.count == excluded.count) { return nil }
        let free = dr.freePose
        let snapR: Double = max(1.2, 0.07 * camDist)
        let o = origin
        /// Normalised snap distance (< 1 = snaps): the 3-D gap between the two nodes, their on-screen gap (40 pt) or
        /// the finger's distance to the target node on screen (34 pt), whichever is closest.
        func nodeScore(_ mine: DVec3, _ target: DVec3) -> Double {
            var best: Double = simd_length(mine - target) / snapR
            if let pr = project, let tp = pr(o + target) {
                if let mp = pr(o + mine) { best = min(best, simd_length(mp - tp) / 40) }
                if let f = finger { best = min(best, simd_length(f - tp) / 34) }
            }
            return best
        }
        // 1. stack nodes (grid mode and free mode alike: nodes are what makes a rocket)
        if hp.kind != .rcs && hp.kind != .engine {
            var best: (Int, CraftAttach, Double)? = nil
            for node in craft.openNodes(poses, excluding: excluded) {
                let parentPart = craft.part(node.part)
                if parentPart?.kind == .engine { continue }
                if node.top, let by = hp.bottomNode {
                    let d = nodeScore(free.point(DVec3(0, by, 0)), node.position)
                    if d < 1 && (best == nil || d < best!.2) { best = (node.part, .stackTop, d) }
                } else if !node.top, let ty = hp.topNode, hp.kind != .engine {
                    let d = nodeScore(free.point(DVec3(0, ty, 0)), node.position)
                    if d < 1 && (best == nil || d < best!.2) { best = (node.part, .stackBottom, d) }
                }
            }
            if let b = best { return (b.0, b.1) }
        }
        // 2. engines: a tank's / separator's thrust plane (the finger near or under its base disk)
        if hp.kind == .engine {
            // 2a. the finger ray through the thrust plane (works from below and from low angles: you point at the
            //     spot under the tank where the engine goes), or the finger on the plane's centre on screen
            var bestM: (Int, Double, Double, Double)? = nil         // part, radius, theta, score
            for p in craft.parts where !excluded.contains(p.id) {
                guard let my = p.mountY, let pose = poses[p.id] else { continue }
                let centre: DVec3 = pose.point(DVec3(0, my, 0))
                let maxR: Double = max(p.radius - hp.outerRadius - 0.05, 0)
                if abs(ray.direction.y) > 0.12 {
                    let t: Double = (o.y + centre.y - ray.origin.y) / ray.direction.y
                    if t > 0.3 {
                        let w: DVec3 = ray.origin + ray.direction * t
                        let local: DVec3 = pose.inverse.point(w - o)
                        let rr: Double = simd_length(SIMD2<Double>(local.x, local.z))
                        if rr < p.radius + 0.6 {
                            var r = rr
                            var th = atan2(local.z, local.x)
                            if gridSnap {
                                r = r < 0.6 ? 0 : (r / 0.1).rounded() * 0.1
                                th = (th / (Double.pi / 12)).rounded() * (Double.pi / 12)
                            }
                            r = min(r, maxR)
                            let sc: Double = rr / (p.radius + 0.6)
                            if bestM == nil || sc < bestM!.3 { bestM = (p.id, r, r < 0.01 ? 0 : th, sc) }
                        }
                    }
                }
                if let pr = project, let f = finger, let cp = pr(o + centre) {
                    let sc: Double = simd_length(f - cp) / 48
                    if sc < 1 && (bestM == nil || sc < bestM!.3) { bestM = (p.id, 0, 0, sc) }
                }
            }
            if let b = bestM { return (b.0, .mount(radius: b.1, theta: b.2)) }
            for p in craft.parts where !excluded.contains(p.id) {
                guard let my = p.mountY, let pose = poses[p.id] else { continue }
                let local: DVec3 = pose.inverse.point(free.position)
                let dy: Double = abs(local.y - my)
                let rr: Double = simd_length(SIMD2<Double>(local.x, local.z))
                if dy < max(2.5, snapR) && rr < p.radius + 0.3 {
                    var r = rr
                    var th = atan2(local.z, local.x)
                    let maxR: Double = max(p.radius - hp.outerRadius - 0.05, 0)
                    if gridSnap {
                        r = r < 0.6 ? 0 : (r / 0.1).rounded() * 0.1
                        th = (th / (Double.pi / 12)).rounded() * (Double.pi / 12)
                    }
                    r = min(r, maxR)
                    return (p.id, .mount(radius: r, theta: r < 0.01 ? 0 : th))
                }
            }
        }
        // 3. radial surface attach where the ray hits a part's side
        if let h = pick(ray, excluding: excluded), let p = craft.part(h.id), p.kind != .engine, let pose = poses[h.id] {
            let local: DVec3 = pose.inverse.point(h.point - origin)
            var th = atan2(local.z, local.x)
            var y = local.y
            if gridSnap {
                th = (th / (Double.pi / 12)).rounded() * (Double.pi / 12)
                y = (y / 0.25).rounded() * 0.25
            }
            y = min(max(y, p.bottomY), p.topY)
            return (h.id, .surface(theta: th, y: y))
        }
        // 4. free mode: anywhere, attached to the nearest part
        if !gridSnap {
            var best: (Int, Double)? = nil
            for p in craft.parts where !excluded.contains(p.id) {
                guard let pose = poses[p.id] else { continue }
                let d = simd_length(pose.position - free.position)
                if best == nil || d < best!.1 { best = (p.id, d) }
            }
            if let b = best, let pp = poses[b.0] {
                let local = pp.inverse.then(free)
                return (b.0, .free(position: local.position, rotation: CraftPose.vec(local.rotation)))
            }
        }
        return nil
    }

    /// Craft-frame pose the dragged head part would take at its target.
    private func targetPose(_ dr: Drag) -> CraftPose? {
        guard let t = dr.target, let pp = poses[t.parent] else { return nil }
        let src = dr.isNew ? (carried ?? craft) : craft
        guard let head = dr.ids.first, var hp = src.part(head) else { return nil }
        hp.parent = t.parent
        hp.attach = t.attach
        var tmp = craft
        if let i = tmp.index(head), !dr.isNew { tmp.parts[i] = hp } else { tmp.parts.append(hp) }
        return pp.then(tmp.localPose(hp))
    }

    /// Finger lifted: attach at the target (with symmetry), delete over the tray, or put it back.
    func endDrag() {
        guard let dr = drag else { return }
        drag = nil
        defer { carried = nil }
        if dr.overTray {
            if !dr.isNew, let head = dr.ids.first {
                pushUndo()
                craft.remove(head)
                selected = nil
                commit("Part removed")
            }
            return
        }
        guard let t = dr.target else {
            if dr.isNew && craft.parts.isEmpty, let c = carried, let p = c.parts.first {
                pushUndo()
                let id = craft.add(p)
                selected = id
                weldAt(id)
                commit("\(p.kind.name) placed")
            } else if dr.isNew {
                say("Drop it near a node or on a part to attach")
            }
            return
        }
        pushUndo()
        let n: Int = {
            switch t.attach {
            case .surface, .free: return symmetry
            case .mount(let r, _): return r < 0.01 ? 1 : symmetry
            default: return 1
            }
        }()
        if dr.isNew, let c = carried, let p = c.parts.first {
            attachNew(p, parent: t.parent, attach: t.attach, symmetryN: n)
            commit("\(p.kind.name) attached")
        } else if let head = dr.ids.first {
            // moving an existing part: drop its old symmetry siblings' link, re-parent it
            if let i = craft.index(head) { craft.parts[i].symmetryGroup = nil }
            if craft.reattach(head, to: t.parent, attach: t.attach) {
                if n > 1 {
                    let g = craft.nextSymmetry
                    craft.nextSymmetry += 1
                    if let i = craft.index(head) { craft.parts[i].symmetryGroup = g }
                    for k in 1..<n {
                        let a = Craft.rotated(t.attach, by: Double(k) * 2 * Double.pi / Double(n))
                        _ = craft.cloneSubtree(head, parent: t.parent, attach: a, symmetryGroup: g)
                    }
                }
                refresh()
                weldAt(head)
                commit("Attached")
            } else {
                craft = dr.original
                undoStack.removeLast()
                commit("Can't attach a part to itself")
            }
        }
    }

    func cancelDrag() {
        if let dr = drag, !dr.isNew { craft = dr.original; refresh() }
        drag = nil
        carried = nil
    }

    var isDragging: Bool { drag != nil }

    /// Where the dragged part can go (world points; shown as rings while dragging so bottom nodes are visible):
    /// open stack nodes for stack parts, thrust-plane centres for engines. `on` = the current snap target.
    func nodeMarkers() -> [(id: String, world: DVec3, on: Bool)] {
        guard let dr = drag, !dr.overTray else { return [] }
        let src = dr.isNew ? (carried ?? craft) : craft
        guard let head = dr.ids.first, let hp = src.part(head) else { return [] }
        let excluded: Set<Int> = dr.isNew ? [] : Set(dr.ids)
        let o = origin
        var out: [(String, DVec3, Bool)] = []
        if hp.kind == .engine {
            for p in craft.parts where !excluded.contains(p.id) {
                guard let my = p.mountY, let pose = poses[p.id] else { continue }
                out.append(("m\(p.id)", o + pose.point(DVec3(0, my, 0)), dr.target?.parent == p.id))
            }
        } else if hp.kind != .rcs {
            for n in craft.openNodes(poses, excluding: excluded) {
                if craft.part(n.part)?.kind == .engine { continue }
                if n.top ? hp.bottomNode == nil : (hp.topNode == nil) { continue }
                let on: Bool = {
                    guard let t = dr.target, t.parent == n.part else { return false }
                    if case .stackTop = t.attach { return n.top }
                    if case .stackBottom = t.attach { return !n.top }
                    return false
                }()
                out.append(("\(n.top ? "t" : "b")\(n.part)", o + n.position, on))
            }
        }
        return out
    }

    func setOverTray(_ over: Bool) {
        guard var d = drag else { return }
        d.overTray = over
        if over { d.target = nil }
        drag = d
    }

    // MARK: weld flash

    private func weldAt(_ id: Int) {
        guard let p = craft.part(id), let w = worldPose(id) else { return }
        attachCount += 1
        bounce[id] = 0
        let seamY: Double
        switch p.attach {
        case .stackTop: seamY = p.bottomNode ?? p.bottomY
        case .stackBottom: seamY = p.topNode ?? p.topY
        case .mount: seamY = 0
        default: seamY = (p.bottomY + p.topY) / 2
        }
        let r: Double = p.kind == .engine ? 0.35 : (p.kind == .rcs ? 0.4 : p.outerRadius)
        welds.append(WeldFX(center: w.point(DVec3(0, seamY, 0)), axis: w.vector(DVec3(0, 1, 0)), radius: r))
    }

    // MARK: inspector edits (selected part; symmetry siblings follow)

    func setPropellant(_ prop: Propellant) {
        guard let s = selected else { return }
        pushUndo()
        craft.setPropellant(prop, forStageOf: s)
        commit("\(prop.name): tanks and engines in this stage switched")
    }

    func setEngine(_ e: EngineModel) {
        guard let s = selected, craft.part(s)?.kind == .engine else { return }
        pushUndo()
        craft.edit(s) { $0.engine = e; $0.propellant = e.propellant }
        // the fuel rule: the tanks feeding it follow the engine's propellant
        craft.setPropellant(e.propellant, forStageOf: s)
        craft.edit(s) { $0.engine = e }
        commit("\(e.name) · tanks set to \(e.propellant.name)")
    }

    func setHeight(_ h: Double, live: Bool = false) {
        guard let s = selected else { return }
        if !live { pushUndo() }
        let q: Double = gridSnap ? (h / 0.25).rounded() * 0.25 : (h / 0.05).rounded() * 0.05
        craft.resize(s, height: q)
        if live { refresh() } else { commit() }
    }

    func setDiameter(_ d: Double, live: Bool = false) {
        guard let s = selected else { return }
        if !live { pushUndo() }
        let q: Double = gridSnap ? (d / 0.1).rounded() * 0.1 : (d / 0.02).rounded() * 0.02
        craft.resize(s, diameter: q)
        if live { refresh() } else { commit() }
    }

    /// Start of a handle drag / slider scrub (one undo step for the whole gesture).
    func beginLiveEdit() { pushUndo() }
    func endLiveEdit() { commit() }

    func setSkirts(aft: Double? = nil, forward: Double? = nil) {
        guard let s = selected else { return }
        pushUndo()
        craft.edit(s) { p in
            if let a = aft { p.aftSkirt = max(0, min(a, 8)) }
            if let f = forward { p.forwardSkirt = max(0, min(f, 8)) }
        }
        commit()
    }

    /// Engines: gimbal range limit (deg; the engine's full range = no limit). Symmetry siblings follow.
    func setGimbalLimit(_ deg: Double, live: Bool = false) {
        guard let s = selected, let p = craft.part(s), let e = p.engine else { return }
        let full: Double = e.def.maxGimbalDeg
        let v: Double = (min(max(deg, 0), full) * 2).rounded() / 2
        for id in siblings(s) { craft.edit(id) { $0.gimbalLimit = v >= full - 0.01 ? nil : v } }
        if live { refresh(); CraftStore.saveCurrent(craft, source: sourceKey) } else { pushUndo(); commit() }
    }

    /// PART STYLE: skin finish (nil = automatic). Symmetry siblings follow.
    func setFinish(_ f: PartFinish?) {
        guard let s = selected else { return }
        pushUndo()
        for id in siblings(s) { craft.edit(id) { $0.finish = f } }
        commit()
    }

    /// Engine type stepper (< Raptor 3 >): the next / previous model; the fuel rule switches the stage's tanks.
    func stepEngine(_ dir: Int) {
        guard let s = selected, let e = craft.part(s)?.engine else { return }
        let all = EngineModel.allCases
        let i = all.firstIndex(of: e) ?? 0
        let n = all.count
        setEngine(all[((i + dir) % n + n) % n])
    }

    /// Activation group stepper (< None >): the selection leaves every action, then joins `id` (nil = none).
    func setActivation(_ id: Int?) {
        let ids = selection
        guard !ids.isEmpty else { return }
        pushUndo()
        for a in craft.actions { for pid in ids { craft.unassign(pid, fromAction: a.id) } }
        if let aid = id, craft.actions.contains(where: { $0.id == aid }) {
            for pid in ids where craft.part(pid).map({ Craft.actionable($0.kind) }) ?? false { craft.assign(pid, toAction: aid) }
        }
        commit(id == nil ? "No action group" : "Added to \(craft.actions.first { $0.id == id }?.name ?? "action")")
    }

    /// The part and its symmetry siblings.
    private func siblings(_ id: Int) -> [Int] {
        guard let g = craft.part(id)?.symmetryGroup else { return [id] }
        return craft.parts.filter { $0.symmetryGroup == g }.map { $0.id }
    }

    func setPayloadMass(_ m: Double) {
        guard let s = selected else { return }
        craft.edit(s) { $0.payloadMass = max(100, min(m, 150_000)) }
        refresh()
        CraftStore.saveCurrent(craft, source: sourceKey)
    }

    func roll(by a: Double) {
        guard let s = selected else { return }
        pushUndo()
        let step: Double = gridSnap ? (a / (Double.pi / 12)).rounded() * (Double.pi / 12) : a
        craft.edit(s) { p in
            switch p.attach {
            case .surface(let th, let y): p.attach = .surface(theta: th + step, y: y)
            case .mount(let r, let th): p.attach = .mount(radius: r, theta: th + step)
            default: p.roll += step
            }
        }
        commit()
    }

    func deleteSelected() {
        guard let s = selected else { return }
        pushUndo()
        craft.remove(s)
        selected = nil
        multi = []
        commit("Deleted")
    }

    func duplicateSelected() {
        guard let s = selected, let p = craft.part(s) else { return }
        pushUndo()
        switch p.attach {
        case .surface, .mount, .free:
            guard let par = p.parent else { break }
            let a = Craft.rotated(p.attach, by: Double.pi / 2)
            if let nid = craft.cloneSubtree(s, parent: par, attach: a, symmetryGroup: nil) { selected = nid; refresh(); weldAt(nid) }
        default:
            // stack parts: a copy on the topmost free top node
            guard let node = freeTopNode() else { say("No free node for a copy"); undoStack.removeLast(); return }
            if let nid = craft.cloneSubtree(s, parent: node, attach: .stackTop, symmetryGroup: nil) { selected = nid; refresh(); weldAt(nid) }
        }
        commit("Duplicated")
    }

    // MARK: action groups (optional: only what the player assigns from the inspector)

    func addAction() -> Int {
        pushUndo()
        let id = craft.addAction()
        commit()
        return id
    }
    func renameAction(_ id: Int, _ name: String) {
        guard let i = craft.actions.firstIndex(where: { $0.id == id }) else { return }
        let n = name.trimmingCharacters(in: .whitespaces)
        craft.actions[i].name = n.isEmpty ? "Action \(i + 1)" : String(n.prefix(24))
        commit()
    }
    func removeAction(_ id: Int) {
        pushUndo()
        craft.actions.removeAll { $0.id == id }
        commit()
    }
    func moveAction(_ id: Int, by d: Int) {
        guard let i = craft.actions.firstIndex(where: { $0.id == id }) else { return }
        let j = i + d
        guard j >= 0 && j < craft.actions.count else { return }
        pushUndo()
        craft.actions.swapAt(i, j)
        commit()
    }
    /// Actionable parts of the selection (the inspector's part + multi-selected ones).
    private var actionableSelection: [Int] {
        selection.filter { craft.part($0).map { Craft.actionable($0.kind) } ?? false }
    }
    /// Inspector → "Add to action": every selected part (with its symmetry siblings) joins action `id`
    /// (grouping: two engines in "Engine 1" fire together).
    func assignSelected(toAction id: Int) {
        let ids = actionableSelection
        guard !ids.isEmpty, craft.actions.contains(where: { $0.id == id }) else { return }
        pushUndo()
        for pid in ids { craft.assign(pid, toAction: id) }
        commit("Added to \(craft.actions.first { $0.id == id }?.name ?? "action")")
    }
    /// "New action" row: an existing name joins that group (no duplicates), otherwise a new action with the name.
    func assignSelected(toActionNamed name: String) {
        let ids = actionableSelection
        guard !ids.isEmpty else { return }
        pushUndo()
        let trimmed = String(name.trimmingCharacters(in: .whitespaces).prefix(24))
        let aid: Int = craft.action(named: trimmed)?.id ?? craft.addAction(trimmed.isEmpty ? nil : trimmed)
        for pid in ids { craft.assign(pid, toAction: aid) }
        commit("Added to \(craft.actions.first { $0.id == aid }?.name ?? "action")")
    }
    func unassignSelected(fromAction id: Int) {
        let ids = selection
        guard !ids.isEmpty else { return }
        pushUndo()
        for pid in ids { craft.unassign(pid, fromAction: id) }
        commit("Removed from action")
    }
    func unassign(_ part: Int, fromAction id: Int) {
        pushUndo()
        craft.unassign(part, fromAction: id)
        commit()
    }

    // MARK: handles (screen points via a projector supplied by the engine)

    /// Height handle at the top of the selected resizable part, diameter handle on its side (facing the camera).
    func handleWorldPoints(camRight: DVec3) -> [(String, DVec3)] {
        guard drag == nil, let s = selected, let p = craft.part(s), let w = worldPose(s) else { return [] }
        var out: [(String, DVec3)] = []
        if p.kind.resizableHeight { out.append(("height", w.point(DVec3(0, p.topY, 0)))) }
        if p.kind.resizableDiameter {
            let mid: Double = (p.bottomY + p.topY) / 2
            out.append(("diameter", w.point(DVec3(0, mid, 0)) + camRight * p.radius))
        }
        return out
    }

    // MARK: UI

    func uiState() -> BuilderUIState {
        var u = BuilderUIState()
        u.symmetryCount = symmetry
        u.gridSnap = gridSnap
        u.partCount = craft.parts.count
        u.totalMassT = stats.totalMass / 1000
        u.heightM = stats.height
        u.deltaV = stats.totalDeltaV
        u.liftoffTWR = stats.liftoffTWR
        u.craftName = craft.name
        u.unsaved = unsaved
        u.hasSaveFile = hasSaveFile
        u.canUndo = !undoStack.isEmpty
        u.canRedo = !redoStack.isEmpty
        u.dragging = drag != nil
        u.dragSnapped = drag?.target != nil
        u.toast = toast
        u.attachCount = attachCount
        u.launchProblem = CraftFlightPlan.problem(craft)
        u.preflight = CraftFlightPlan.preflight(craft)
        for st in stats.stages {
            let eName: String = st.engines.first.flatMap { craft.part($0)?.engine?.name } ?? "—"
            u.stages.append(BuilderStageRow(id: st.index, engines: st.engines.count, engineName: eName,
                                            propellant: st.propellantType?.name ?? "—", massT: st.massAtIgnition / 1000,
                                            deltaV: st.deltaV, twr: st.twr, burn: st.burnTime))
        }
        for a in craft.actions {
            var seenGroups = Set<Int>()
            var rows: [BuilderActionPart] = []
            for pid in a.parts {
                guard let p = craft.part(pid) else { continue }
                if let g = p.symmetryGroup { if seenGroups.contains(g) { continue }; seenGroups.insert(g) }
                let n = craft.parts.filter { p.symmetryGroup != nil && $0.symmetryGroup == p.symmetryGroup }.count
                let base: String = p.displayName
                rows.append(BuilderActionPart(id: pid, name: n > 1 ? "\(base) ×\(n)" : base))
            }
            u.actions.append(BuilderActionRow(id: a.id, name: a.name, parts: rows, count: a.parts.count))
        }
        if let s = selected, let p = craft.part(s) {
            u.selected = p
            u.selectedActionable = Craft.actionable(p.kind)
            let sel = Set(selection)
            u.selectedActions = craft.actions.filter { a in a.parts.contains { sel.contains($0) } }.map { $0.id }
            u.selectedName = p.displayName
            u.selectionCount = selection.count
            u.multiSelect = multiSelect
            u.selectedMass = p.wetMass
            u.selectedProp = p.propellantMass
            if let e = p.engine {
                let sl = e.performance(ambient: Atmosphere.p0), v = e.performance(ambient: 0)
                u.selectedThrustSL = sl.thrust; u.selectedThrustVac = v.thrust
                u.selectedIspSL = sl.isp; u.selectedIspVac = v.isp
            }
            u.selectedStage = (stats.stages.firstIndex { $0.parts.contains(s) } ?? 0) + 1
        }
        return u
    }
}

extension Builder {
    var preflight: CraftFlightPlan.Preflight { CraftFlightPlan.preflight(craft) }
}
