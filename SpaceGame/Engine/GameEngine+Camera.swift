// GameEngine+Camera.swift — updateCameraRig(): MAIN orbit follow and the named mount cameras with thrust shake.
// Depends on: OrbitCamera (Camera.swift), CameraRig.swift, GameUIModel.cameraMode.
// Moved verbatim from GameEngine.swift (organize pass); no behaviour change.

import Foundation
import simd
import CoreGraphics
import QuartzCore

extension GameEngine {

    /// MAIN follows the vehicle (free orbit/zoom around it); other modes ride a named mount with thrust shake.
    func updateCameraRig() {
        let mode = ui.cameraMode
        let vib: Double = {
            guard let s = sim else { return 0 }
            return s.thrust / s.def.thrustSeaLevelN + s.flash
        }()
        if builderMode {
            camera.override = nil
            camera.overrideFov = nil
            return
        }
        if tsrMode, explore != nil, ui.menuStage == nil {
            updateExploreCamera()                      // Pot (GameEngine+Explore)
            return
        }
        if tsrMode, let fl = tsr {
            camera.override = nil
            camera.overrideFov = nil
            if ui.menuStage != nil { menuBackdropCamera(camAnimDt) }
            camera.animate(dt: camAnimDt)
            let vehicle = tsrFocusWorld(fl)
            // orbit frame follows the local vertical under the vehicle, so pitch / yaw stay level with the horizon
            let ec = GameEngine.earthCentreWorld
            camera.planet = (ec, OrbitFrames.earthRadius)
            let rel = vehicle - ec
            let rl = simd_length(rel)
            if rl > 1 { camera.frame = GameEngine.upFrame(rel / rl) }
            // seamless map: zooming out past ~100 km slides the pivot to the Earth's centre by ~2,000 km
            let w: Double = smoothstepd(1.0e5, 2.0e6, camera.distance)
            camera.mapBlend = w
            camera.mapRadius = OrbitFrames.earthRadius
            let inMap = w > 0.5
            camera.pitchMin = inMap ? -2.7 : -0.35
            camera.pitchMax = inMap ? 0.3 : 1.45
            if camera.pitch < camera.pitchMin || camera.pitch > camera.pitchMax {
                let c: Double = clampd(camera.pitch, camera.pitchMin, camera.pitchMax)
                camera.pitch += (c - camera.pitch) * 0.15
            }
            // lunar space (GameEngine+Orbit): zoom out far enough for the trip, pivot on the Moon inside its SOI
            camera.maxDistance = tsrMapMaxDistance(fl, vehicle: vehicle)
            let mapCentre: DVec3 = tsrMapCentre(fl)
            let target: DVec3 = vehicle + (mapCentre - vehicle) * w
            camera.follow(target)
            if abs(ui.tsrMapBlend - w) > 0.02 || (w == 0) != (ui.tsrMapBlend == 0) { ui.tsrMapBlend = w }
            camera.near = 0.5
            return
        }
        if tv1Mode, let fl = flight {
            let v = fl.vehicle
            if mode > 0 && mode <= TV1Cameras.mounts.count {
                let m = TV1Cameras.mounts[mode - 1]
                camera.override = CameraRigMath.pose(m, origin: v.position, orientation: v.orientation, vibration: vib, time: simTime)
                camera.overrideFov = m.fovY
            } else {
                camera.override = nil
                camera.overrideFov = nil
                // MAIN follows the vehicle rigidly (pad, liftoff, ascent, apogee, landing): the orbit target is the
                // vehicle's CoM + the player's pan offset, so orbit / pinch-zoom / pan stay free while it tracks.
                // (Build 180 lerped the target and the stand-centred pan clamp of ±60 m around the origin then
                // yanked it back toward the test stand on any pinch/pan: the pad is at x = −400.)
                camera.follow(v.comWorld)
                // keep the whole vehicle in frame when it is far up / fast (zoom eases out, never in)
                let speed = simd_length(v.velocity)
                let want = 48 + min(speed * 0.08, 40)
                if fl.missionTime >= 0 && camera.distance < want { camera.distance += (want - camera.distance) * 0.02 }
            }
            return
        }
        // a tapped building: glide the orbit pivot to it (BuildingFocus card offers its actions)
        if let goal = buildingFocusGoal {
            camera.override = nil
            camera.overrideFov = nil
            let k: Double = 1 - exp(-camAnimDt * 3)
            buildingFocusPoint += (goal - buildingFocusPoint) * k
            camera.animate(dt: camAnimDt)
            camera.follow(buildingFocusPoint)
            return
        }
        // stand / hangar: swipes orbit around the placed engine; without one, the free site camera
        if let p = standPivot {
            if camera.followAnchor == nil { camera.screenOffset = standScreenOffset }
            camera.follow(p)
        } else {
            camera.stopFollowing()
        }
        if mode > 0 && mode <= StandCameras.mounts.count, engineEntity != nil {
            let m = StandCameras.mounts[mode - 1]
            camera.override = CameraRigMath.pose(m, origin: mountPoint, orientation: simd_quatd(ix: 0, iy: 0, iz: 0, r: 1),
                                                 vibration: vib, time: simTime)
            camera.overrideFov = m.fovY
        } else {
            camera.override = nil
            camera.overrideFov = nil
        }
    }
}
