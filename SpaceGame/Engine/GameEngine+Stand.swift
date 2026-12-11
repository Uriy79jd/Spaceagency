// GameEngine+Stand.swift — the hangar / outdoor test stand and the TV-1 hop: enter / leave pad, TV-1 launch, abort,
// engine start / stop, autopilot, stand camera framing, impingement surfaces, and engine placement on the mount
// (place / remove / drag ghost / quick place).
// Depends on: RaptorSim, TV1Flight (Physics/), Entity, OrbitCamera.
// Moved verbatim from GameEngine.swift (organize pass); no behaviour change.

import Foundation
import simd
import CoreGraphics
import QuartzCore

extension GameEngine {

    func enterPad() {
        leaveBuilder()
        outdoor = true
        tv1Mode = true
        configureImpingementSurfaces()
        if engineEntity == nil { placeEngine(at: mountPoint) }
        resetFlight()
        ui.site = "pad"
        ui.outdoor = true
        ui.cameraNames = ["MAIN"] + TV1Cameras.mounts.map { $0.name }
        ui.cameraMode = 0
        frameCamera()
        persistSite()
    }

    func leavePad() {
        tv1Mode = false
        flight = nil
        if let e = engineEntity {
            let s = RaptorSim(def: e.def)
            sim = s
            applyAltitude()
            e.position = mountPoint
        }
        ui.cameraNames = ["MAIN"] + StandCameras.mounts.map { $0.name }
        ui.cameraMode = 0
        camera.override = nil
        camera.overrideFov = nil
        camera.maxDistance = 120
    }

    /// New TV-1 flight on the pad with the selected profile / scenario (fresh engine, full tanks for the profile).
    func resetFlight() {
        guard tv1Mode, let e = engineEntity else { return }
        let s = RaptorSim(def: e.def)
        sim = s
        let f = TV1Flight(engine: s, surfaces: impingement, pad: TV1Site.padCenter, landingZone: TV1Site.landingZone,
                          profile: ui.tv1Profile, scenario: ui.tv1Scenario)
        if ui.tv1Profile == .tenK { f.landAtPad = ui.tv1LandAtPad }
        f.autopilot = ui.tv1Autopilot
        flight = f
        e.position = f.vehicle.mountWorld
        ui.running = false
        ui.starting = false
    }

    /// LAUNCH button: START AUTOPILOT runs the T-10 countdown; with the autopilot off it is a manual ignition.
    func tv1Launch() {
        guard let f = flight else { return }
        if f.autopilot { f.startCountdown() } else { f.manualStart() }
    }
    func tv1Abort() { flight?.abort() }
    func tv1EngineStart() { flight?.manualStart() }
    func tv1EngineStop() { flight?.manualShutdown() }
    func tv1SetAutopilot(_ on: Bool) {
        guard let f = flight else { return }
        if on { f.resumeAutopilot() } else {
            if f.phase == .countdown { f.abort() }          // turning the autopilot off holds the count
            f.autopilot = false
        }
    }

    func resetCamera() {
        ui.cameraMode = 0
        camera.override = nil
        camera.overrideFov = nil
        frameCamera()
    }

    func configureImpingementSurfaces() {
        if tsrMode {
            impingement.surfaces = padImpingementSurfaces()                  // Pad B trench / piers / deflector
            PotWalker.setPadSurfaces(impingement.surfaces)                    // the same solids for Pot
            return
        }
        impingement.surfaces = outdoor ? TestSiteMesh.impingementSurfaces()
                                       : [.plane(point: DVec3(0, 0, 0), normal: DVec3(0, 1, 0))]
    }

    /// Orbit pivot on the stand / in the hangar: the middle of the placed engine (the selectable object).
    var standPivot: DVec3? { engineEntity.map { $0.position + DVec3(0, -1.5, 0) } }
    /// Default lens shift around the pivot so the engine and its plume down to the deflector are framed.
    var standScreenOffset: SIMD2<Double> { SIMD2(0, outdoor ? -11.5 : -1.8) }

    func frameCamera() {
        if builderMode { frameBuilderCamera(); return }
        camera.stopFollowing()
        if tsrMode, let f = tsr {
            // zoom out to ~20,000 km to see the whole orbit around the round Earth
            camera.maxDistance = 2.0e7
            camera.planet = (GameEngine.earthCentreWorld, OrbitFrames.earthRadius)
            camera.yaw = 0.62; camera.pitch = 0.12; camera.distance = 170
            camera.screenOffset = SIMD2(0, 0)
            camera.distanceGoal = nil
            camera.mapBlend = 0
            camera.follow(tsrFocusWorld(f))
            return
        }
        if tv1Mode, let f = flight {
            camera.maxDistance = 3000
            camera.yaw = 0.55; camera.pitch = 0.10; camera.distance = 48
            camera.screenOffset = SIMD2(0, 2)
            camera.follow(f.vehicle.comWorld)           // orbit pivot = vehicle CoM
            return
        }
        camera.maxDistance = 120
        camera.panCenter = DVec3(0, 30, 0)
        if outdoor {
            // real-scale tripod: engine 38 m up, frame the engine and the plume down to the deflector
            camera.target = DVec3(0, 25, 0); camera.yaw = 0.42; camera.pitch = 0.07; camera.distance = 52
        } else {
            camera.target = DVec3(0, 5.0, 0); camera.yaw = 0.5; camera.pitch = 0.05; camera.distance = 15
        }
        if let p = standPivot {
            camera.screenOffset = standScreenOffset
            camera.follow(p)                            // orbit pivot = the engine
        }
    }

    // MARK: placement

    func placeEngine(at p: DVec3) {
        guard engineEntity == nil else { return }
        let def = ui.standEngine.def                 // the engine picked for the stand (StandEnginePicker)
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

    /// Picks the stand engine. While nothing is firing, an engine already on the stand is swapped in place.
    func setStandEngine(_ m: EngineModel) {
        ui.standEngine = m
        UserDefaults.standard.set(m.rawValue, forKey: "standEngine")
        guard engineEntity != nil else { return }
        if let s = sim, s.phase != .safed { return }
        removeEngine()
        placeEngine(at: mountPoint)
        frameCamera()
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
}
