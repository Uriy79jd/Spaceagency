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
    /// Fuel-rich test: starve the LOX side (sooty orange, smoky flame, low chamber pressure).
    func starveLox() { sim?.starveOx() }
    /// Refill also clears the armed start faults below.
    func refillRunTank() { sim?.refill(); sim?.startOvershoot = 0; sim?.ignitionFailures = 0; ui.standFault = "" }
    /// Hard-start test: the next start spikes chamber pressure as excess propellant lights at once (fireball).
    func armHardStart() { sim?.startOvershoot = 0.7; ui.standFault = "Next start: hard start" }
    /// Failed-ignition test: the next start's main chamber does not light; the engine purges and safes itself.
    func armFailedIgnition() { sim?.ignitionFailures = 1; ui.standFault = "Next start: no light" }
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
