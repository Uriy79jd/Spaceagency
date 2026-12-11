// GameEngine+Explore.swift — EXPLORE: Pot (Engine/Pot.swift) on the launch site, in low Earth orbit, out where the
// whole Earth fits in view, at the Moon, or near the Sun (solar-filter view). The TSR scene keeps running behind it
// (the rocket waits on the pad); the camera follows Pot GTA-style (swings in behind him as he moves, drag to look
// around, pinch out to third person / far views, pinch all the way in for first person through his helmet).
// Also the time of day (Engine/SkyClock.swift) and the Moon's world position.
// Depends on: PotWalker, SkyClock, MoonEphemeris / OrbitFrames, OrbitCamera, GameUIModel (explore / time UI).

import Foundation
import simd
import QuartzCore

enum ExploreSpot: String, CaseIterable, Identifiable {
    case pad, orbit, earth, moon, sun
    var id: String { rawValue }
    var title: String {
        switch self {
        case .pad: return "Launch site"
        case .orbit: return "Low orbit"
        case .earth: return "Whole Earth"
        case .moon: return "The Moon"
        case .sun: return "The Sun"
        }
    }
    var symbol: String {
        switch self {
        case .pad: return "figure.walk"
        case .orbit: return "circle.dashed"
        case .earth: return "globe.americas.fill"
        case .moon: return "moon.fill"
        case .sun: return "sun.max.fill"
        }
    }
}

extension GameEngine {

    /// The Moon's centre in the render world (TSR scene: where the flight sim's ephemeris puts it right now).
    func moonWorld() -> DVec3? {
        guard tsrMode, let f = tsr else { return nil }
        return tsrWorld(OrbitFrames.padPosition(MoonEphemeris.state(at: f.time).position, time: f.time))
    }

    var sunWorld: DVec3 { GameEngine.earthCentreWorld + SkyClock.sunDirection(hours: timeOfDay) * Renderer.astronomicalUnit }

    /// Exploring is possible whenever no flight is in progress.
    var canExplore: Bool {
        if let t = tsr, tsrMode, t.tPlus != nil, t.phase != "done" { return false }
        return true
    }

    func openExplore(_ spot: ExploreSpot) {
        if !tsrMode || tsrPlan != nil { enterTSR() }
        guard canExplore else { return }
        hideMenu()
        explore = spot
        ui.explore = spot.rawValue
        ui.tsrSelected = nil
        tsrSetWarp(1)
        camera.override = nil
        camera.overrideFov = nil
        camera.distanceGoal = nil
        camera.screenOffset = .zero
        camera.mapBlend = 0
        ui.tsrMapBlend = 0
        potJumpRequest = false
        let ec = GameEngine.earthCentreWorld
        let sunD = SkyClock.sunDirection(hours: timeOfDay)
        /// Floating start: Pot `dist` from `centre` along `v`, facing the body, upright across the view.
        func floatAt(_ centre: DVec3, _ v: DVec3, _ dist: Double) {
            let vv = simd_normalize(v)
            var u = DVec3(0, 1, 0) - vv * simd_dot(DVec3(0, 1, 0), vv)
            if simd_length(u) < 1e-3 { u = DVec3(1, 0, 0) - vv * vv.x }
            pot.float(at: centre + vv * dist, up: simd_normalize(u), face: -vv)
        }
        switch spot {
        case .pad:
            pot.reset(at: PotWalker.startPoint)
            camera.distance = 4.2
            camera.pitch = 0.2
        case .orbit:
            // 420 km over the Gulf east of the pad, feet toward the Earth: the classic ISS view of the limb
            let dir = simd_normalize(DVec3(0.09, 1, 0.05))
            let east = simd_normalize(simd_cross(DVec3(0, 0, 1), dir))
            pot.float(at: ec + dir * (OrbitFrames.earthRadius + 420_000), up: dir, face: east)
            camera.distance = 5
            camera.pitch = 0.32
        case .earth:
            floatAt(ec, sunD * 0.55 + DVec3(0, 1, 0) * 0.8, 2.2e7)
            camera.distance = 6
            camera.pitch = 0.12
        case .moon:
            if let mc = moonWorld() {
                let toE = simd_normalize(ec - mc)
                floatAt(mc, sunD + (-toE) * 0.6, CelestialBody.moon.radius * 3.0)
                lastMoonWorld = mc
            }
            camera.distance = 6
            camera.pitch = 0.12
        case .sun:
            floatAt(sunWorld, -sunD, Renderer.sunRadius * 2.0)
            camera.distance = 6
            camera.pitch = 0.08
        }
        // camera behind Pot
        camera.frame = GameEngine.upFrame(pot.up)
        camera.yaw = behindYaw()
        potFirstPerson = false
        frameExploreCamera()
    }

    func leaveExplore() {
        guard explore != nil else { return }
        explore = nil
        ui.explore = nil
        potStick = .zero
        potUp = false
        potDown = false
        camera.override = nil
        camera.overrideFov = nil
        camera.minDistance = 2.5
        camera.floorY = 0.25
        camera.pitchMin = -0.35
        camera.pitchMax = 1.45
        frameCamera()
    }

    /// Camera yaw (in the up-aligned orbit frame) that puts the eye behind Pot.
    func behindYaw() -> Double {
        let hl = simd_act(camera.frame.inverse, pot.heading)
        return atan2(-hl.x, -hl.z)
    }

    /// The direction the camera looks (world), from the orbit frame's yaw / pitch (same in first and third person).
    var exploreViewDir: DVec3 {
        let pe = camera.effectivePitch
        let cp = cos(pe)
        return -simd_act(camera.frame, DVec3(cp * sin(camera.yaw), sin(pe), cp * cos(camera.yaw)))
    }

    private func frameExploreCamera() {
        camera.minDistance = 0.55
        camera.maxDistance = 3.0e7
        camera.pitchMin = -1.2
        camera.pitchMax = 1.35
        camera.near = 0.05
        if pot.underwater {
            // under water the eye may go below the sea surface (it stays above the sea floor)
            camera.planet = nil
            camera.floorY = pot.position.y - 0.2
        } else {
            camera.planet = (GameEngine.earthCentreWorld, OrbitFrames.earthRadius)
            camera.floorY = 0.25
        }
        camera.follow(pot.position + pot.up * 0.9)
    }

    /// Per frame (updateCameraRig): follow Pot; first person once pinched all the way in; GTA swing-behind while moving.
    func updateExploreCamera() {
        camera.animate(dt: camAnimDt)
        camera.mapBlend = 0
        if ui.tsrMapBlend != 0 { ui.tsrMapBlend = 0 }
        // the orbit frame turns with Pot's local vertical (round planet / Moon), eased so it never snaps
        let target = GameEngine.upFrame(pot.up)
        camera.frame = simd_slerp(camera.frame, target, min(1, camAnimDt * 6))
        frameExploreCamera()
        let fp = camera.distance < 1.0
        if fp != potFirstPerson { potFirstPerson = fp; ui.potFirstPerson = fp }
        if fp {
            let fwd = exploreViewDir
            camera.override = (eye: pot.eyeWorld, forward: fwd, up: pot.up)
            camera.overrideFov = 1.05
        } else {
            camera.override = nil
            camera.overrideFov = nil
            // GTA-style: while Pot moves and the player is not dragging the view, the camera swings in behind him
            let moving = simd_length(potStick) > 0.15
            if moving && CACurrentMediaTime() - lastInteraction > 0.8 {
                var d = behindYaw() - camera.yaw
                d = atan2(sin(d), cos(d))
                camera.yaw += d * (1 - exp(-camAnimDt * 1.8))
            }
        }
    }

    /// Fixed step: Pot's controls → motion (camera-relative joystick), the Moon carrying him along.
    func stepExplore(_ dt: Double) {
        guard explore != nil else { return }
        let moonNow = moonWorld()
        if let m = moonNow, let last = lastMoonWorld {
            // near the Moon (on it, or within ~60,000 km) Pot moves with it round the Earth; close to it he also turns
            // with it (in the Earth-fixed render frame its body turns once a day: ~130 m/s at the surface — standing
            // still on the ground must mean standing still on the craters)
            if simd_length(pot.position - m) < 6.0e7 {
                if simd_length(pot.position - last) < MoonTerrain.R + 60_000 {
                    let ec = GameEngine.earthCentreWorld
                    let f0 = MoonTerrain.frame(moon: last, earth: ec), f1 = MoonTerrain.frame(moon: m, earth: ec)
                    func carry(_ v: DVec3) -> DVec3 { f1.toWorld(f0.toBody(v)) }
                    pot.position = m + carry(pot.position - last)
                    pot.velocity = carry(pot.velocity)
                    pot.heading = carry(pot.heading)
                    pot.up = carry(pot.up)
                } else {
                    pot.position += m - last
                }
            }
        }
        lastMoonWorld = moonNow
        if potHoverDemo, pot.realm == .earth {
            let ec = GameEngine.earthCentreWorld
            let n = simd_normalize(pot.position - ec)
            let alt = simd_length(pot.position - ec) - PlanetSurface.surfaceRadius(n)
            potUp = alt < 5 || simd_dot(pot.velocity, n) < -1.5
        }
        let up = pot.up
        var fwd = exploreViewDir
        fwd -= up * simd_dot(fwd, up)
        if simd_length(fwd) < 1e-4 { fwd = pot.heading }
        fwd = simd_normalize(fwd)
        let right = simd_normalize(simd_cross(fwd, up))
        let move = fwd * potStick.y + right * potStick.x
        let face: DVec3? = potFirstPerson ? fwd : nil
        pot.step(dt: dt, move: move, jetOn: potUp, down: potDown, jump: potJumpRequest, faceDir: face, moon: moonNow, sun: sunWorld)
        potJumpRequest = false
    }

    /// Frame output: Pot's parts (camera-relative), shadows around him on the ground, no flight overlays.
    func exploreFrame(into f: inout FrameState, cam: DVec3) {
        guard explore != nil else { return }
        let base = float4x4(translation: (pot.position - cam).float) * pot.basis
        let pp = pot.pose(firstPerson: potFirstPerson)
        f.potParts = pp.parts.map { ($0.0, base * $0.1) }
        f.potBones = pp.bones
        f.orbitLine = []
        f.orbitLineRanges = []
        f.steeringRings = []
        f.moonSurface = nil
        if pot.realm == .moon, let mc = lastMoonWorld {
            let fr = MoonTerrain.frame(moon: mc, earth: GameEngine.earthCentreWorld)
            f.moonSurface = MoonSurfaceFrame(centre: mc, frame: fr, focus: fr.toBody(pot.position - mc))
            let c = pot.position + pot.up * 0.8
            f.shadowCenter = c.float
            f.shadowCenterWorld = c
            f.shadowExtent = 22
            let p = pot.position - mc
            f.vehicleKey = SIMD4<Float>(Float((p.x * 40).rounded()), Float((p.y * 40).rounded()), Float((p.z * 40).rounded()),
                                        Float((pot.time * 30).rounded()))
        }
        if pot.realm == .earth {
            let c = pot.position + pot.up * 0.8
            f.shadowCenter = c.float
            f.shadowCenterWorld = c
            f.shadowExtent = 16
            let p = pot.position
            f.vehicleKey = SIMD4<Float>(Float((p.x * 40).rounded()), Float((p.y * 40).rounded()), Float((p.z * 40).rounded()),
                                        Float((pot.time * 30).rounded()))
        }
    }

    /// HUD line for the explore view (pushed at ~10 Hz).
    func exploreInfoText() -> String {
        let ec = GameEngine.earthCentreWorld
        let p = pot.position
        switch pot.realm {
        case .earth:
            let alt = simd_length(p - ec) - PlanetSurface.surfaceRadius(simd_normalize(p - ec))
            if pot.underwater { return "UNDER WATER" }
            return alt < 2 ? "ON THE GROUND" : String(format: "%.0f M UP", alt)
        case .moon:
            if let m = moonWorld() {
                let alt = simd_length(p - m) - CelestialBody.moon.radius
                return alt < 2 ? "ON THE MOON" : String(format: "%.1f KM ABOVE THE MOON", alt / 1000)
            }
            return "THE MOON"
        case .space:
            let dS = simd_length(p - sunWorld)
            if dS < 1.0e10 { return String(format: "%.1f SUN RADII FROM THE SUN · SOLAR FILTER", dS / Renderer.sunRadius) }
            if let m = moonWorld(), simd_length(p - m) < simd_length(p - ec) * 0.5 {
                return String(format: "%.0f KM FROM THE MOON", (simd_length(p - m) - CelestialBody.moon.radius) / 1000)
            }
            return String(format: "%.0f KM ABOVE THE EARTH", (simd_length(p - ec) - OrbitFrames.earthRadius) / 1000)
        }
    }

    // MARK: time of day

    func setTimeOfDay(_ hours: Double) {
        var h = hours.truncatingRemainder(dividingBy: 24)
        if h < 0 { h += 24 }
        timeOfDay = h
        if abs(ui.timeOfDay - h) > 1e-6 { ui.timeOfDay = h }
        UserDefaults.standard.set(h, forKey: "timeOfDay")
    }

    /// Sky for this frame: the Sun from the time of day, the Moon (TSR scene), the key light, night. Day / night is
    /// the launch site's; once the camera is above the air (15–40 km) the Sun lights everything at full strength
    /// (night is then just the planet's dark side) and the eye's night adaptation no longer applies.
    func applySky(into f: inout FrameState, cam: DVec3) {
        let sunD = SkyClock.sunDirection(hours: timeOfDay)
        var moonDir: DVec3? = nil
        if let mw = (explore != nil ? lastMoonWorld : nil) ?? moonWorld() {
            // exploring: the Moon exactly where Pot's last step had it (render interpolation shifts the sim clock, and
            // in the Earth-fixed render frame the Moon sweeps ~28 km/s — Pot would end up inside it)
            f.moonCentre = mw
            moonDir = simd_normalize(mw - LaunchPadSite.center)
        }
        var key = SkyClock.keyLight(sun: sunD, moon: moonDir)
        let camAlt = simd_length(cam - GameEngine.earthCentreWorld) - OrbitFrames.earthRadius
        let space = smoothstepd(15_000, 40_000, camAlt)
        if space > 0 {
            if space > 0.5 { key.direction = sunD }
            key.intensity = key.intensity + (4.6 * 1.1 - key.intensity) * space
            key.color = key.color + (SIMD3<Double>(1.0, 0.97, 0.93) - key.color) * space
            key.night *= 1 - space
        }
        f.sunDir = sunD
        f.keyLightDir = key.direction
        f.keyLightIntensity = key.intensity
        f.keyLightColor = key.color
        f.night = key.night
    }
}
