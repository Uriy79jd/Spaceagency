// GameEngine+Input.swift — tap routing (buildings, TSR parts, stand) and the stand engine controls (start, starve,
// refill, shutdown, throttle), plus the ambient atmosphere sample for the current altitude.
// Depends on: Camera rays (Camera.swift), RaptorSim, Atmosphere.
// Moved verbatim from GameEngine.swift (organize pass); no behaviour change.

import Foundation
import simd
import CoreGraphics
import QuartzCore

extension GameEngine {

    // MARK: input

    func tap(at p: CGPoint) {
        if builderMode { builderTap(at: p); return }
        if explore != nil { exploreTap(at: p); return }   // exploring: tap Pot's helmet (GameEngine+PotInteract); no part picking
        if tsrMode, let f = tsr {
            if ringTap(at: p) { return }
            let picked = tsrPick(camera.ray(at: p, viewSize: viewSize), f)
            if picked != nil { UIFeedback.play(.select) } else if ui.tsrSelected != nil { UIFeedback.play(.back) }
            ui.tsrSelected = picked
            return
        }
        // buildings on the McGregor site (outdoor stand scene): tap = focus the camera on it + its actions
        if outdoor && !tv1Mode, let b = pickBuilding(camera.ray(at: p, viewSize: viewSize)) {
            focusBuilding(b)
            return
        }
        if ui.buildingFocus != nil { clearBuildingFocus() }
        guard let e = engineEntity else { ui.engineSelected = false; return }
        let ray = camera.ray(at: p, viewSize: viewSize)
        let r = e.def.pickRadius
        let minB = e.position + DVec3(-r, -e.def.heightM - 0.1, -r)
        let maxB = e.position + DVec3(r, 0.1, r)
        ui.engineSelected = intersectAABB(ray: ray, minB: minB, maxB: maxB) != nil
    }

    func start() { sim?.requestStart() }
    /// Green-copper test: starve the methane side (fuel-pump inlet pressure collapses → oxidiser-rich).
    func starveMethane() { sim?.starveFuel() }
    func refillRunTank() { sim?.refill() }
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
}
