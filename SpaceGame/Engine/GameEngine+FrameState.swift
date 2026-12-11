// GameEngine+FrameState.swift — buildFrameState(): assembles the FrameState the Renderer draws (camera matrices,
// scene mode, meshes, plumes, particles, HUD overlays), plus the frame-rate keep-alive flags (flightActive,
// noteInteraction).
// Depends on: FrameState.swift, every mode extension (TSR, Reentry, Particles, Builder, Manual).
// Moved verbatim from GameEngine.swift (organize pass); no behaviour change.

import Foundation
import simd
import CoreGraphics
import QuartzCore

extension GameEngine {

    /// A TV-1 flight is in progress (keeps the frame rate at 60 even while the engine is off in a coast).
    var flightActive: Bool {
        guard tv1Mode, let f = flight else { return false }
        return f.missionTime >= 0 && f.phase != .done && f.phase != .aborted
    }
    /// Touch / gesture activity (keeps the frame rate at 60 while the user is moving the camera).
    func noteInteraction() { lastInteraction = CACurrentMediaTime() }

    func buildFrameState() -> FrameState {
        var f = FrameState()
        f.lastInteraction = lastInteraction
        f.particleSim.axis = Vec4(0, -1, 0, outdoor ? 1 : 0)
        f.time = simTime
        f.oceanTime = (tsrMode ? tsr?.waveClock : nil) ?? simTime
        f.outdoor = outdoor
        // camera shake: thrust-scaled, boosted by ground reflection, falls off with distance
        updateCameraRig()
        if let s = sim {
            let thr = s.thrust / s.def.thrustSeaLevelN
            let air = clampd(s.ambient.pressure / Atmosphere.p0, 0, 1)
            let dist = simd_length(camera.eye - (engineEntity?.position ?? mountPoint))
            let ring = s.shockRingAge < 1.0 ? (1 - s.shockRingAge) * 2.5 : 0
            let base: Double = 0.010 * thr * (0.25 + 0.75 * air) * (1 + 0.8 * s.plume.groundFactor)
            let jolt: Double = 0.02 * s.flash + 0.01 * ring * s.plume.groundFactor
            let amp: Double = (base + jolt) * (12 / max(dist, 6))
            shakePhase = simTime
            let t = shakePhase
            let sx: Double = sin(t * 71.3) + 0.5 * sin(t * 113.7)
            let sy: Double = sin(t * 89.1) + 0.5 * sin(t * 131.9)
            let sz: Double = sin(t * 97.7)
            camera.shake = camera.override != nil ? .zero : DVec3(sx, sy, sz) * amp
        } else {
            camera.shake = .zero
        }
        if tsrMode && camera.override == nil { camera.shake += crashShake() }       // blast waves (GameEngine+Crash)
        let cam = camera.eye
        f.cameraWorld = cam
        f.view = camera.viewMatrixRelative()
        applySky(into: &f, cam: cam)                      // time of day, the Moon, key light (GameEngine+Explore)
        let (alt, vac) = GameUIModel.altitude(forSlider: ui.altitudeSlider)
        f.altitude = alt
        f.vacuum = vac
        f.engineDef = engineEntity?.def ?? ui.standEngine.def   // the drag ghost shows the picked engine
        // the Mega Bay stands on the McGregor site in every outdoor scene (cut away while building inside it)
        f.bay = BayState(origin: MegaBayMesh.center, height: Float(builder.bayHeight), cutaway: builderMode)
        if builderMode {
            f.craftDraws = builder.draws(cam: cam)
            f.welds = builder.welds
            let bh: Double = builder.bayHeight
            f.shadowCenter = (MegaBayMesh.center + DVec3(0, bh * 0.45, 0)).float
            f.shadowExtent = Float(min(max(bh * 0.62, 40), 120))
            f.vehicleKey = SIMD4<Float>(Float(builder.revision % 100_000), Float((builder.lift * 50).rounded()), Float((bh * 10).rounded()),
                                        builder.isDragging || !builder.welds.isEmpty ? Float(simTime * 60) : 0)
            // the Raptor on the test stand next door stays drawn (same engine meshes + liner as everywhere; cold, no plume)
            if let e = engineEntity, !tv1Mode {
                let base = float4x4(translation: (e.position - cam).float)
                f.engineFixedModel = base
                f.engineGimbalModel = base
                f.wallTemp = Float(sim?.wallTemp ?? 293)
            }
            updateBuilderHandles(cam: cam, view: f.view)
            return f
        }

        let pivot = Vec3(0, RaptorMesh.pivotY, 0)
        // body rotation of whatever the engine is mounted on (identity on the stand)
        var qBody = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
        if tv1Mode, let fl = flight {
            let v = fl.vehicle
            let qd = v.orientation
            qBody = simd_quatf(ix: Float(qd.imag.x), iy: Float(qd.imag.y), iz: Float(qd.imag.z), r: Float(qd.real))
            f.vehicleModel = float4x4(translation: (v.position - cam).float) * float4x4(qBody)
            f.vehicleFrost = Float(v.frost)
            f.vehicleFrostDraw = tv1FrostDraw(v)
            f.vehicleDent = Float(v.dent)
            f.shadowCenter = v.comWorld.float
            let p = v.position
            f.vehicleKey = SIMD4<Float>(Float((p.x * 50).rounded()), Float((p.y * 50).rounded()), Float((p.z * 50).rounded()),
                                        Float((qd.imag.x * 2000).rounded() + (qd.imag.z * 2000).rounded() * 0.001))
        }
        if tsrMode, let fl = tsr {
            f.stackDraws = tsrPlan == nil ? tsrComponentDraws(fl, cam: cam) : []
            f.stackFrost = tsrPlan == nil ? tsrStackFrost(fl) : [:]
            tsrSelection(fl, cam: cam, view: f.view, into: &f)
            let ec = GameEngine.earthCentreWorld
            f.earthCentre = ec
            let camAlt = simd_length(cam - ec) - OrbitFrames.earthRadius
            f.cameraAltitude = camAlt
            // the flat Texas site (30 km ground plane, pads, stand) fades out onto the sphere between 6 and 22 km
            f.siteFade = Float(1 - smoothstepd(6_000, 22_000, camAlt))
            let lines = tsrOrbitLines(fl, cam: cam)
            f.orbitLine = lines.points
            f.orbitLineRanges = lines.ranges
            tsrUpdateMarkers(fl, cam: cam, view: f.view)
            f.steeringRings = tsrSteeringRings(fl, cam: cam, view: f.view)
            f.ringCentre = ringCentre
            let ab = tsrFocusBody(fl)
            f.altitude = ab.altitude
            f.vacuum = ab.altitude > 120_000
            let com = tsrFocusWorld(fl)
            f.shadowCenter = com.float
            f.shadowCenterWorld = com
            f.shadowExtent = 70
            f.vehicleKey = SIMD4<Float>(Float((com.x * 20).rounded()), Float((com.y * 20).rounded()), Float((com.z * 20).rounded()),
                                        Float((fl.time * 10).rounded()))
            let rep = tsrRepresentativeEngine(fl)
            let s = rep.sim
            if let pose = fl.segmentPoses()[rep.segment.name] {
                let exitW = tsrWorld(pose.position + simd_act(pose.orientation, rep.segment.toBody(rep.slot.exit) - rep.segment.offset))
                let axis = simd_act(pose.orientation, s.gimbal.exhaustAxis)
                let hit = s.impingement
                let imp = hit.hit ? hit.point : exitW + axis * 200
                f.plume = s.plume
                f.plumeExit = (exitW - cam).float
                f.plumeAxis = axis.float
                f.plumeAxisFar = axis.float
                f.impingement = (imp - cam).float
                f.padCenterWorld = SIMD2<Float>(Float(imp.x), Float(imp.z))
                f.exitRadius = Float(s.exitRadiusPhysical)
                f.wallTemp = Float(s.wallTemp)
                f.padTemp = Float(s.padTemp)
                f.scorch = Float(s.scorch)
                f.shockRingAge = Float(s.shockRingAge)
                f.thrustFraction = Float(s.thrust / s.def.thrustSeaLevelN)
                f.vent = Float(s.vent)
            }
            f.pad = padState
            // particle flow / collisions around the deflector (deluge steam rides the representative plume's wall jet)
            if let pose = fl.segmentPoses()[rep.segment.name] {
                let exitW = tsrWorld(pose.position + simd_act(pose.orientation, rep.segment.toBody(rep.slot.exit) - rep.segment.offset))
                let axis = simd_act(pose.orientation, s.gimbal.exhaustAxis)
                let hit = s.impingement
                let geo = EngineGeometry(exit: exitW, axis: axis, impingement: hit.hit ? hit.point : exitW + axis * 200,
                                         rotation: pose.orientation, hit: hit)
                f.particleSim = particleSimUniforms(geo: geo, sim: s)
                f.particleSim.axis.w = 1
            }
            tsrCrystalFrame(fl, cam: cam, into: &f.particleSim)        // RCS ice crystals ride the controlled craft
            tsrPlumes(fl, cam: cam, into: &f)
            tsrRCSJets(fl, cam: cam, into: &f)
            tsrPlasmas(fl, cam: cam, into: &f)
            crashFrame(fl, cam: cam, into: &f)              // explosions, fires, debris (GameEngine+Crash)
            if let plan = tsrPlan {
                f.craftDraws = tsrCraftDraws(fl, plan, cam: cam)
                f.craftDrawHeat = f.craftDraws.indices.map { i in
                    i < tsrCraftSegs.count ? (plasmaSegHeat[tsrCraftSegs[i]] ?? -1) : -1
                }
            }
            exploreFrame(into: &f, cam: cam)              // Pot + his shadows (GameEngine+Explore)
            return f
        }
        if let e = engineEntity, let s = sim {
            let q = s.gimbal.rotation
            let qf = simd_quatf(ix: Float(q.imag.x), iy: Float(q.imag.y), iz: Float(q.imag.z), r: Float(q.real))
            let base = float4x4(translation: (e.position - cam).float) * float4x4(qBody)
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
            f.copper = Float(s.engineRich)
            // stand actuators are sized for the Raptor head; the other engines carry their own (or none)
            for i in 0..<2 where GameEngine.engineModel(of: e.def) == .raptor3 {
                let standEnd: DVec3 = e.position + simd_act(qBody, RaptorMesh.actuatorStandEnds[i]).double
                let engLocal: Vec3 = simd_act(qBody, pivot + simd_act(qf, RaptorMesh.actuatorEngineEnds[i] - pivot))
                let engEnd: DVec3 = e.position + engLocal.double
                let pair: (Vec3, Vec3) = ((standEnd - cam).float, (engEnd - cam).float)
                if i == 0 { f.actuator0 = pair } else { f.actuator1 = pair }
            }
            f.particleSim = particleSimUniforms(geo: geo, sim: s)
            f.wind = Vec3(f.particleSim.wind.x, f.particleSim.wind.y, f.particleSim.wind.z)
        } else if let g = ghostPos {
            let base = float4x4(translation: (g - cam).float)
            f.engineFixedModel = base
            f.engineGimbalModel = base
            f.engineGhost = true
            f.engineHighlight = ghostSnaps ? 1 : 0.5
        }
        return f
    }
}
