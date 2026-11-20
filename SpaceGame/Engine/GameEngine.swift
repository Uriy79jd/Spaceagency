import Foundation
import simd
import CoreGraphics
import QuartzCore

/// A placed part instance.
final class Entity {
    let id: Int
    let def: PartDefinition
    var position: DVec3      // world position of the part origin (top of gimbal block for engines)

    init(id: Int, def: PartDefinition, position: DVec3) {
        self.id = id
        self.def = def
        self.position = position
    }
}

/// Everything the renderer needs for one frame (camera-relative where noted).
struct FrameState {
    var cameraWorld = DVec3.zero
    var view = matrix_identity_float4x4
    var engineFixedModel: float4x4? = nil         // camera-relative
    var engineGimbalModel: float4x4? = nil
    var engineHighlight: Float = 0
    var engineGhost = false
    var engineDef: PartDefinition? = nil
    var actuator0: (Vec3, Vec3)? = nil            // camera-relative endpoints (stand end, engine end)
    var actuator1: (Vec3, Vec3)? = nil
    var particleSim = ParticleSimUniforms()        // GPU particle flow field / collision parameters
    var lastInteraction: CFTimeInterval = 0
    var plume = PlumeState()
    var plumeExit = Vec3.zero                     // camera-relative
    var plumeAxis = Vec3(0, -1, 0)
    var plumeAxisFar = Vec3(0, -1, 0)
    var impingement = Vec3.zero                   // camera-relative point on pad
    var exitRadius: Float = 0.665
    var wallTemp: Float = 293
    var padTemp: Float = 293
    var padCenterWorld = SIMD2<Float>(0, 0)
    var scorch: Float = 0
    var shockRingAge: Float = 99
    var altitude: Double = 0
    var vacuum = false
    var outdoor = true
    var time: Double = 0
    var thrustFraction: Float = 0
    var vent: Float = 0
}

/// Game/editor core: owns the world, fixed-timestep simulation, camera, input and selection.
final class GameEngine {
    let ui: GameUIModel
    let camera = OrbitCamera()
    let particles = ParticleSystem()
    let audio = SynthAudio()
    let impingement = ImpingementSystem()

    private(set) var engineEntity: Entity?
    private(set) var sim: RaptorSim?
    private var nextId = 1
    private(set) var outdoor = true
    var mountPoint: DVec3 { DVec3(0, Double(outdoor ? TestSiteMesh.mountHeight : HangarMesh.mountHeight), 0) }

    // fixed timestep
    let simDt = 1.0 / 120.0
    private var accumulator = 0.0
    private(set) var simTime = 0.0
    private var lastFrame: CFTimeInterval = 0
    private var lastUIPush: CFTimeInterval = 0
    private var fpsAccum = 0.0
    private var fpsFrames = 0

    // drag-from-tray ghost
    private var ghostPos: DVec3?
    private var ghostSnaps = false
    var viewSize = CGSize(width: 1, height: 1)

    // gimbal input
    var joystick = SIMD2<Double>(0, 0)
    private var patternTime = 0.0
    private var farAxis = DVec3(0, -1, 0)
    private var shakePhase = 0.0

    // demo / screenshot mode
    let demoScreenshot: Bool
    let demoFire: Bool
    private var demoStarted = false
    private var lastClock = "T+ 00:00:00"

    static func clock(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        return String(format: "%02d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
    }

    init(ui: GameUIModel) {
        self.ui = ui
        let args = ProcessInfo.processInfo.arguments
        demoScreenshot = args.contains("-demoScreenshot")
        demoFire = args.contains("-demoFire")
        outdoor = UserDefaults.standard.object(forKey: "sceneOutdoor") as? Bool ?? true
        if args.contains("-hangar") { outdoor = false }
        ui.outdoor = outdoor
        configureImpingementSurfaces()
        frameCamera()
        if demoScreenshot {
            placeEngine(at: mountPoint)
            ui.showHint = false
            ui.engineSelected = false
        }
        let enabled = UserDefaults.standard.object(forKey: "soundEnabled") as? Bool ?? true
        audio.setEnabled(enabled)
    }

    // MARK: scene

    /// Switch between the outdoor McGregor-style test stand and the indoor hangar (only while the engine is safed).
    func setScene(outdoor o: Bool) {
        if let s = sim, s.phase != .safed { return }
        outdoor = o
        configureImpingementSurfaces()
        if let e = engineEntity { e.position = mountPoint }
        frameCamera()
    }

    private func configureImpingementSurfaces() {
        impingement.surfaces = outdoor ? TestSiteMesh.impingementSurfaces()
                                       : [.plane(point: DVec3(0, 0, 0), normal: DVec3(0, 1, 0))]
    }

    func frameCamera() {
        if outdoor {
            camera.target = DVec3(0, 5.8, 0); camera.yaw = 0.42; camera.pitch = 0.06; camera.distance = 23
        } else {
            camera.target = DVec3(0, 5.0, 0); camera.yaw = 0.5; camera.pitch = 0.05; camera.distance = 15
        }
    }

    // MARK: placement

    func placeEngine(at p: DVec3) {
        guard engineEntity == nil, let def = PartCatalog.shared.part("raptor3") else { return }
        engineEntity = Entity(id: nextId, def: def, position: p)
        nextId += 1
        let s = RaptorSim(def: def)
        s.fastStart = demoFire
        sim = s
        applyAltitude()
        ui.enginePlaced = true
        ui.showHint = false
        ui.engineSelected = true
    }

    func removeEngine() {
        engineEntity = nil
        sim = nil
        ui.enginePlaced = false
        ui.engineSelected = false
        ui.running = false
        ui.starting = false
    }

    // tray drag (points in the Metal view's coordinate space)
    func dragUpdate(_ p: CGPoint) {
        guard engineEntity == nil else { return }
        let ray = camera.ray(at: p, viewSize: viewSize)
        // plane through the mount point facing the camera horizontally
        let planeY = mountPoint.y - 1.5
        var hit: DVec3
        if abs(ray.direction.y) > 1e-4 {
            let t = (planeY - ray.origin.y) / ray.direction.y
            hit = t > 0 ? ray.origin + ray.direction * t : ray.origin + ray.direction * 12
        } else {
            hit = ray.origin + ray.direction * 12
        }
        hit.y += 1.5
        let d = simd_length(DVec3(hit.x - mountPoint.x, 0, hit.z - mountPoint.z))
        ghostSnaps = d < 4.0
        ghostPos = ghostSnaps ? mountPoint : hit
        if ui.dragSnaps != ghostSnaps { ui.dragSnaps = ghostSnaps }
        if !ui.dragging { ui.dragging = true }
    }

    func dragEnd(_ p: CGPoint, overTray: Bool) {
        if let _ = ghostPos, ghostSnaps, !overTray { placeEngine(at: mountPoint) }
        ghostPos = nil
        ghostSnaps = false
        ui.dragging = false
        ui.dragSnaps = false
    }

    func quickPlace() { placeEngine(at: mountPoint) }

    // MARK: input

    func tap(at p: CGPoint) {
        guard let e = engineEntity else { ui.engineSelected = false; return }
        let ray = camera.ray(at: p, viewSize: viewSize)
        let r = e.def.pickRadius
        let minB = e.position + DVec3(-r, -e.def.heightM - 0.1, -r)
        let maxB = e.position + DVec3(r, 0.1, r)
        ui.engineSelected = intersectAABB(ray: ray, minB: minB, maxB: maxB) != nil
    }

    func start() { sim?.requestStart() }
    func shutdown() { sim?.requestShutdown() }
    func setThrottle(_ t: Double) { sim?.throttleCmd = t }

    func applyAltitude() {
        let (alt, vac) = GameUIModel.altitude(forSlider: ui.altitudeSlider)
        sim?.ambient = Atmosphere.sample(altitude: alt, vacuum: vac)
    }

    var currentAmbient: AtmosphereSample {
        let (alt, vac) = GameUIModel.altitude(forSlider: ui.altitudeSlider)
        return Atmosphere.sample(altitude: alt, vacuum: vac)
    }

    // MARK: frame

    /// Called once per rendered frame. Steps the simulation at a fixed rate, independent of frame rate.
    func frame(now: CFTimeInterval) -> FrameState {
        if lastFrame == 0 { lastFrame = now }
        let realDt = min(now - lastFrame, 0.1)
        lastFrame = now
        accumulator += realDt
        var steps = 0
        while accumulator >= simDt && steps < 12 {
            fixedStep(simDt)
            accumulator -= simDt
            steps += 1
        }
        if steps == 12 { accumulator = 0 }

        fpsAccum += realDt; fpsFrames += 1
        if now - lastUIPush > 0.1 { pushUI(now: now) }
        return buildFrameState()
    }

    private func gimbalCommand() {
        guard let s = sim else { return }
        let maxA = s.gimbal.maxAngle
        if ui.gimbalMode {
            if simd_length(joystick) > 0.02 {
                s.gimbal.cmdPitch = -joystick.y * maxA
                s.gimbal.cmdYaw = -joystick.x * maxA
            } else if ui.gimbalPattern != .none {
                let c = ui.gimbalPattern.command(time: patternTime, amplitude: maxA * 0.8)
                s.gimbal.cmdPitch = c.0
                s.gimbal.cmdYaw = c.1
            } else {
                s.gimbal.cmdPitch = 0; s.gimbal.cmdYaw = 0
            }
        } else {
            s.gimbal.cmdPitch = 0; s.gimbal.cmdYaw = 0
        }
    }

    private func fixedStep(_ dt: Double) {
        simTime += dt
        patternTime += dt
        if demoFire, !demoStarted, simTime > 0.6, let s = sim {
            demoStarted = true
            s.requestStart()
        }
        gimbalCommand()
        guard let s = sim, let e = engineEntity else { return }
        let geo = engineGeometry(e, s)
        s.exitHeight = max(geo.exit.y, 0.5)
        s.impingement = geo.hit
        s.step(dt: dt)
        // far plume lags the nozzle (gas inertia / transport delay)
        farAxis += (s.gimbal.exhaustAxis - farAxis) * (1 - exp(-dt / 0.25))
        farAxis = simd_normalize(farAxis)
        emitParticles(dt: dt, sim: s, geo: geo)
    }

    struct EngineGeometry {
        var exit: DVec3
        var axis: DVec3
        var impingement: DVec3
        var rotation: simd_quatd
        var hit: ImpingementHit
    }

    private func engineGeometry(_ e: Entity, _ s: RaptorSim) -> EngineGeometry {
        let q = s.gimbal.rotation
        let pivot = DVec3(0, Double(RaptorMesh.pivotY), 0)
        let exitLocal = DVec3(0, -Double(RaptorMesh.height), 0)
        let exit = e.position + pivot + simd_act(q, exitLocal - pivot)
        let axis = s.gimbal.exhaustAxis
        let hit = impingement.cast(origin: exit, direction: axis)
        let imp: DVec3 = hit.hit ? hit.point : exit + axis * 200
        return EngineGeometry(exit: exit, axis: axis, impingement: imp, rotation: q, hit: hit)
    }

    private func emitParticles(dt: Double, sim s: RaptorSim, geo: EngineGeometry) {
        let fdt = Float(dt)
        let p = s.plume
        let exit = geo.exit.float
        let imp = geo.impingement.float
        let axis = geo.axis.float
        let thr = Float(s.thrust / s.def.thrustSeaLevelN)
        let gf = Float(p.groundFactor)
        let re = Float(s.exitRadiusPhysical)
        let rj = Float(max(p.jetRadius, s.exitRadiusPhysical)) * 1.15
        let rw = Float(max(p.wallJetRadius, 1))
        let air = Float(clampd(s.ambient.pressure / Atmosphere.p0, 0, 1))
        let uVis = Float(p.wallJetSpeed) * 0.16
        let horiz = SIMD2<Float>(axis.x, axis.z)
        let tiltS = simd_length(horiz)
        let phiAxis = atan2f(axis.z, axis.x)

        // Cryogenic venting: cold vapour pours from the head bleed points and the nozzle.
        if s.vent > 0.01 && air > 0.02 {
            let head = (engineEntity?.position ?? .zero).float + Vec3(0, -0.9, 0)
            particles.emit(.vapor, rate: Float(s.vent) * 90 * air, dt: fdt) { r in
                let a = r.unit() * 2 * .pi
                let fromNozzle = r.unit() < 0.45
                let rad: Float = fromNozzle ? re * (0.6 + 0.4 * r.unit()) : 0.35 + 0.2 * r.unit()
                let base = fromNozzle ? exit + Vec3(0, 0.2 + r.unit() * 0.8, 0) : head + Vec3(0, r.signed() * 0.25, 0)
                let pos = base + Vec3(cosf(a) * rad, 0, sinf(a) * rad)
                let vel = Vec3(cosf(a) * (0.3 + r.unit() * 0.5), -0.2 - r.unit() * 0.6, sinf(a) * (0.3 + r.unit() * 0.5))
                return Particle(pos: pos, vel: vel, age: 0, life: 2.5 + r.unit() * 2.5, size0: 0.12, size1: 1.0 + r.unit() * 1.2,
                                kind: .vapor, rot: r.unit() * 6.28, seed: r.unit())
            }
        }

        guard p.active > 0.05 else { return }

        func radialDir(_ r: inout XorShift) -> (Float, SIMD2<Float>, Float) {
            // oblique impingement throws more flow downstream of the tilt
            var a = r.unit() * 2 * .pi
            if tiltS > 0.02, r.unit() < tiltS * 2.5 { a = phiAxis + r.signed() * 1.2 }
            let d = SIMD2<Float>(cosf(a), sinf(a))
            let asym = 1 + 2.5 * tiltS * cosf(a - phiAxis)
            return (a, d, max(asym, 0.25))
        }

        if gf > 0.02 {
            // dust / grit stripped off the pad by the stagnation flow
            particles.emit(.dust, rate: 260 * gf * min(thr, 1.2), dt: fdt) { r in
                let (_, d, asym) = radialDir(&r)
                let rr = rj * (0.7 + r.unit() * 1.0)
                let pos = imp + Vec3(d.x * rr, 0.05 + r.unit() * 0.25, d.y * rr)
                let sp = uVis * asym * (0.5 + r.unit() * 0.6)
                return Particle(pos: pos, vel: Vec3(d.x * sp, 0.5 + r.unit() * 2.0, d.y * sp), age: 0, life: 1.0 + r.unit() * 1.4,
                                size0: 0.25, size1: 1.6 + r.unit() * 2.2, kind: .dust, rot: r.unit() * 6.28, seed: r.unit())
            }
            // steam / smoke billows rolling out with the wall jet, deflected upward at the edges
            particles.emit(.cloud, rate: 32 * gf * min(thr, 1.2), dt: fdt) { r in
                let (_, d, asym) = radialDir(&r)
                let rr = rj * 1.2 + r.unit() * rw * 0.35
                let pos = imp + Vec3(d.x * rr, 0.4 + r.unit() * 1.2, d.y * rr)
                let sp = uVis * 0.55 * asym * (0.6 + r.unit() * 0.5)
                return Particle(pos: pos, vel: Vec3(d.x * sp, 1.0 + r.unit() * 3.0, d.y * sp), age: 0, life: 4.5 + r.unit() * 4.0,
                                size0: 1.6, size1: 6.0 + r.unit() * 6.0, kind: .cloud, rot: r.unit() * 6.28, seed: r.unit())
            }
            // sparks: hot grit / concrete spall from the stagnation zone
            particles.emit(.spark, rate: 110 * gf * min(thr, 1.2), dt: fdt) { r in
                let (_, d, asym) = radialDir(&r)
                let rr = rj * r.unit() * 0.9
                let pos = imp + Vec3(d.x * rr, 0.05, d.y * rr)
                let sp = (14 + r.unit() * 30) * asym
                return Particle(pos: pos, vel: Vec3(d.x * sp, 3 + r.unit() * 12, d.y * sp), age: 0, life: 0.5 + r.unit() * 1.0,
                                size0: 0.05, size1: 0.025, kind: .spark, rot: 0, seed: r.unit())
            }
            particles.emit(.debris, rate: 10 * gf * min(thr, 1.2), dt: fdt) { r in
                let (_, d, asym) = radialDir(&r)
                let rr = rj * (0.8 + r.unit())
                let pos = imp + Vec3(d.x * rr, 0.1, d.y * rr)
                let sp = (8 + r.unit() * 18) * asym
                return Particle(pos: pos, vel: Vec3(d.x * sp, 2 + r.unit() * 9, d.y * sp), age: 0, life: 1.5 + r.unit() * 1.5,
                                size0: 0.06 + r.unit() * 0.08, size1: 0.06, kind: .debris, rot: r.unit() * 6.28, seed: r.unit())
            }
            // ignition overpressure: dust ring kicked out across the pad
            if s.shockRingAge < dt * 1.5 {
                particles.burst(count: 150) { r in
                    let a = r.unit() * 2 * .pi
                    let rr = rj * (1 + r.unit())
                    let pos = imp + Vec3(cosf(a) * rr, 0.1 + r.unit() * 0.3, sinf(a) * rr)
                    let sp = 28 + r.unit() * 16
                    return Particle(pos: pos, vel: Vec3(cosf(a) * sp, 0.5 + r.unit() * 2.5, sinf(a) * sp), age: 0, life: 1.6 + r.unit() * 1.2,
                                    size0: 0.4, size1: 3.0 + r.unit() * 2, kind: .dust, rot: r.unit() * 6.28, seed: r.unit())
                }
            }
        }

    }

    /// Flow-field / collision parameters for the GPU particle kernel (world space).
    private func particleSimUniforms(geo: EngineGeometry, sim s: RaptorSim) -> ParticleSimUniforms {
        let p = s.plume
        var u = ParticleSimUniforms()
        let rj = Float(max(p.jetRadius, s.exitRadiusPhysical)) * 1.15
        let axis = geo.axis.float
        let horiz = SIMD2<Float>(axis.x, axis.z)
        let hl = simd_length(horiz)
        let hn: SIMD2<Float> = hl > 1e-4 ? horiz / hl : SIMD2<Float>(1, 0)
        u.imp = Vec4(geo.impingement.float, 0)
        u.jet = Vec4(rj, Float(max(p.wallJetRadius, 1)), Float(p.wallJetSpeed) * 0.16, Float(simTime.truncatingRemainder(dividingBy: 1000)))
        u.tilt = Vec4(hn.x, hn.y, hl, Float(p.groundFactor))
        u.counts = Vec4(0, 0, Float(s.engineRich), Float(p.active))
        u.axis = Vec4(axis, outdoor ? 1 : 0)
        u.exitPos = Vec4(geo.exit.float, 0)
        return u
    }

    private(set) var lastInteraction: CFTimeInterval = 0
    /// Touch / gesture activity (keeps the frame rate at 60 while the user is moving the camera).
    func noteInteraction() { lastInteraction = CACurrentMediaTime() }

    private func buildFrameState() -> FrameState {
        var f = FrameState()
        f.lastInteraction = lastInteraction
        f.particleSim.axis = Vec4(0, -1, 0, outdoor ? 1 : 0)
        f.time = simTime
        f.outdoor = outdoor
        // camera shake: thrust-scaled, boosted by ground reflection, falls off with distance
        if let s = sim {
            let thr = s.thrust / s.def.thrustSeaLevelN
            let air = clampd(s.ambient.pressure / Atmosphere.p0, 0, 1)
            let dist = simd_length(camera.eye - mountPoint)
            let ring = s.shockRingAge < 1.0 ? (1 - s.shockRingAge) * 2.5 : 0
            let base: Double = 0.010 * thr * (0.25 + 0.75 * air) * (1 + 0.8 * s.plume.groundFactor)
            let jolt: Double = 0.02 * s.flash + 0.01 * ring * s.plume.groundFactor
            let amp: Double = (base + jolt) * (12 / max(dist, 6))
            shakePhase = simTime
            let t = shakePhase
            let sx: Double = sin(t * 71.3) + 0.5 * sin(t * 113.7)
            let sy: Double = sin(t * 89.1) + 0.5 * sin(t * 131.9)
            let sz: Double = sin(t * 97.7)
            camera.shake = DVec3(sx, sy, sz) * amp
        } else {
            camera.shake = .zero
        }
        let cam = camera.eye
        f.cameraWorld = cam
        f.view = camera.viewMatrixRelative()
        let (alt, vac) = GameUIModel.altitude(forSlider: ui.altitudeSlider)
        f.altitude = alt
        f.vacuum = vac
        f.engineDef = engineEntity?.def ?? PartCatalog.shared.part("raptor3")

        let pivot = Vec3(0, RaptorMesh.pivotY, 0)
        if let e = engineEntity, let s = sim {
            let q = s.gimbal.rotation
            let qf = simd_quatf(ix: Float(q.imag.x), iy: Float(q.imag.y), iz: Float(q.imag.z), r: Float(q.real))
            let base = float4x4(translation: (e.position - cam).float)
            f.engineFixedModel = base
            f.engineGimbalModel = base * float4x4(translation: pivot) * float4x4(qf) * float4x4(translation: -pivot)
            f.engineHighlight = ui.engineSelected ? 1 : 0
            let geo = engineGeometry(e, s)
            f.plume = s.plume
            f.plumeExit = (geo.exit - cam).float
            f.plumeAxis = geo.axis.float
            f.plumeAxisFar = farAxis.float
            f.impingement = (geo.impingement - cam).float
            f.padCenterWorld = SIMD2<Float>(Float(geo.impingement.x), Float(geo.impingement.z))
            f.exitRadius = Float(s.exitRadiusPhysical)
            f.wallTemp = Float(s.wallTemp)
            f.padTemp = Float(s.padTemp)
            f.scorch = Float(s.scorch)
            f.shockRingAge = Float(s.shockRingAge)
            f.thrustFraction = Float(s.thrust / s.def.thrustSeaLevelN)
            f.vent = Float(s.vent)
            for i in 0..<2 {
                let standEnd: DVec3 = e.position + RaptorMesh.actuatorStandEnds[i].double
                let engLocal: Vec3 = pivot + simd_act(qf, RaptorMesh.actuatorEngineEnds[i] - pivot)
                let engEnd: DVec3 = e.position + engLocal.double
                let pair: (Vec3, Vec3) = ((standEnd - cam).float, (engEnd - cam).float)
                if i == 0 { f.actuator0 = pair } else { f.actuator1 = pair }
            }
            f.particleSim = particleSimUniforms(geo: geo, sim: s)
        } else if let g = ghostPos {
            let base = float4x4(translation: (g - cam).float)
            f.engineFixedModel = base
            f.engineGimbalModel = base
            f.engineGhost = true
            f.engineHighlight = ghostSnaps ? 1 : 0.5
        }
        return f
    }

    private func pushUI(now: CFTimeInterval) {
        lastUIPush = now
        if fpsAccum > 0.5 {
            let fps = Double(fpsFrames) / fpsAccum
            fpsAccum = 0; fpsFrames = 0
            if abs(ui.fps - fps) > 0.5 { ui.fps = fps }
        }
        guard let s = sim else { return }
        var t = Telemetry()
        t.phase = s.phase.rawValue
        t.chamberPressureBar = s.chamberPressureBar
        t.thrustKN = s.thrust / 1000
        t.oxRPM = s.oxRPM
        t.fuelRPM = s.fuelRPM
        t.massFlow = s.massFlow
        t.oxFlow = s.oxFlow
        t.fuelFlow = s.fuelFlow
        t.isp = s.isp
        t.exitPressureBar = s.exitPressure / 1e5
        t.ambientPressurePa = s.ambient.pressure
        t.expansionState = s.combustion > 0.1 ? s.plume.expansionState : "—"
        t.nozzleTempK = s.wallTemp
        t.padTempK = s.padTemp
        t.gimbalPitchDeg = s.gimbal.pitch * 180 / .pi
        t.gimbalYawDeg = s.gimbal.yaw * 180 / .pi
        t.sideForceKN = s.sideForce / 1000
        t.throttleActual = s.throttleActualValue
        t.shockSpacing = s.plume.shockSpacing
        // webcast clock + timeline
        if let cd = s.countdownToIgnition {
            t.clockText = "T- " + GameEngine.clock(cd)
        } else if s.timeSinceIgnition >= 0 {
            if s.phase != .safed { lastClock = "T+ " + GameEngine.clock(s.timeSinceIgnition) }
            t.clockText = lastClock
        } else {
            t.clockText = "T- " + GameEngine.clock(s.chillDuration + 1.5)
        }
        switch s.phase {
        case .safed: t.timelineProgress = s.timeSinceIgnition >= 0 ? 4 : 0
        case .chilldown: t.timelineProgress = min(s.phaseTime / s.chillDuration, 1)
        case .spinStart: t.timelineProgress = 1 + min(s.phaseTime / 0.9, 1) * 0.6
        case .preburnerIgnition: t.timelineProgress = 1.6 + min(s.phaseTime / 0.6, 1) * 0.4
        case .mainIgnition: t.timelineProgress = 2 + min(s.phaseTime / 0.25, 1) * 0.15
        case .ramp: t.timelineProgress = 2.15 + min(s.phaseTime / 1.45, 1) * 0.85
        case .mainstage: t.timelineProgress = 3 + min(s.phaseTime / 60, 0.9)
        case .shutdown, .purge, .failure: t.timelineProgress = 4
        }
        t.engineState = s.phase.isRunning ? 2 : ((s.phase == .safed) ? 0 : 1)
        t.vacuum = s.ambient.pressure <= 0
        if t != ui.telemetry { ui.telemetry = t }
        let running = s.phase.isRunning
        let starting = s.phase.isStarting || s.phase == .shutdown
        if ui.running != running { ui.running = running }
        if ui.starting != starting { ui.starting = starting }
    }

    /// Audio parameters, called every frame.
    func updateAudio() {
        guard let s = sim else {
            audio.update(SynthParams())
            return
        }
        var p = SynthParams()
        p.vent = Float(s.vent)
        p.rpm = Float(s.rpmFrac)
        p.combustion = Float(s.combustion)
        p.pc = Float(s.chamberPressureBar / s.def.chamberPressureBar)
        p.air = Float(clampd(s.ambient.pressure / Atmosphere.p0, 0, 1))
        p.ground = Float(s.plume.groundFactor)
        p.ignitionEvents = s.ignitionEvents
        p.popEvents = s.popEvents
        let dist = Float(simd_length(camera.eye - mountPoint))
        p.distanceGain = min(1.0, 14 / max(dist, 4))
        audio.update(p)
    }
}
