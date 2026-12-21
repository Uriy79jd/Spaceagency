// Renderer.swift — the Renderer class: stored GPU state, init, MTKViewDelegate and the frame (draw(in:)).
// The rest of the renderer lives in extensions next to this file:
//   Renderer+Pipelines.swift  pipeline factories + buildPipelines, failure bookkeeping
//   Renderer+Resources.swift  scene meshes, render targets, environment map
//   Renderer+SceneDraw.swift  opaque scene / bay / craft drawing helpers
//   Renderer+Plumes.swift     exhaust plumes, reentry plasma, hull heat, plasma trails
//   Renderer+Quality.swift    thermal cap + adaptive quality
// Depends on: GameEngine.frame() → FrameState (Engine/), Shaders.metal, Metal-shared structs, Parts/ mesh builders.
import Metal
#if !targetEnvironment(simulator)
import MetalFX
#endif
import MetalKit
import simd
import QuartzCore

/// Forward PBR renderer: shadow map (cached while nothing moves) → MSAA HDR scene (sky, PBR) → SSAO →
/// GPU particle simulation (compute) → HALF-RES translucent layer (volumetric plume + particles) → upsample onto
/// the HDR image → auto-exposure → bloom → composite (heat haze, ACES) → [FXAA] → drawable.
/// Frame pacing: capped at 60 fps (30 when idle), quality drops on GPU time or thermal state.
/// Why the renderer could not start. Only the required core can fail init (Metal device, command queue, shader
/// library, the lum buffer, the main PBR pipeline, the drawable composite, the main depth state); every other
/// resource is optional and only switches its own feature off (see `disabledFeatures`).
enum RendererError: Error, CustomStringConvertible {
    case noDevice
    case noCommandQueue
    case noShaderLibrary
    case bufferAllocation(String)
    case corePipeline(String)

    var description: String {
        switch self {
        case .noDevice: return "This device has no Metal GPU available."
        case .noCommandQueue: return "The GPU command queue could not be created."
        case .noShaderLibrary: return "The shader library could not be loaded."
        case .bufferAllocation(let what): return "Out of GPU memory (\(what))."
        case .corePipeline(let what): return "A required GPU pipeline failed to build (\(what))."
        }
    }
}

final class Renderer: NSObject, MTKViewDelegate {
    /// The single sun direction (world, pad frame: x E, y up, z S), unit vector toward the sun. Fed to FrameUniforms.sunDir
    /// and lightDir and to the environment generator; nothing else may hard-code it.
    /// Set every frame from the time of day (FrameState.sunDir, Engine/SkyClock.swift) before anything reads it.
    static var sunDirection = Renderer.defaultSunDirection
    /// The original fixed mid-morning sun (hangar key light, and the default before the first frame).
    static let defaultSunDirection = simd_normalize(Vec3(0.45, 0.62, 0.65))
    /// Apparent solar radius: 0.53 deg diameter.
    static let sunAngularRadius: Float = 0.53 * 0.5 * .pi / 180
    let device: MTLDevice
    let queue: MTLCommandQueue
    let engine: GameEngine
    let library: MTLLibrary

    static let hdrFormat = MTLPixelFormat.rgba16Float
    static let depthFormat = MTLPixelFormat.depth32Float
    static let distortFormat = MTLPixelFormat.r16Float

    // pipelines
    var pbrPipelines: [Int: MTLRenderPipelineState?] = [:]
    var skyPipelines: [Int: MTLRenderPipelineState?] = [:]
    var grassPipelines: [Int: MTLRenderPipelineState?] = [:]
    var treePipelines: [Int: MTLRenderPipelineState?] = [:]
    var treeImpostorPipelines: [Int: MTLRenderPipelineState?] = [:]
    var bushPipelines: [Int: MTLRenderPipelineState?] = [:]
    var treeShadowPipelines: [Int: MTLRenderPipelineState?] = [:]
    var rockPipelines: [Int: MTLRenderPipelineState?] = [:]
    var cloudShellPipelines: [Int: MTLRenderPipelineState?] = [:]
    var moonOverPipelines: [Int: MTLRenderPipelineState?] = [:]
    var underwaterPipeline: MTLRenderPipelineState?
    var underwaterAbsorbPipeline: MTLRenderPipelineState?
    var printPipeline: MTLRenderPipelineState?
    var potMeshes: [GPUMesh?] = []                // Pot's parts (Parts/PotMesh.swift), built on first use
    var potTwoSided: [Bool] = []
    var potSkin: PotSkin? = nil                     // CPU skinning of Pot's one-piece suit (Renderer+Pot)
    var potSuitFrames: [GPUMesh] = []               // three vertex buffers it writes in turn
    var potSuitSlot = 0
    var potSkinnedFrame = -1
    var moonGround: MoonGround? = nil               // the Moon's ground round Pot (Renderer+Moon)
    var pbrBlendPipelines: [Int: MTLRenderPipelineState?] = [:]
    var lastEnvSun = Vec3.zero
    static let astronomicalUnit = 1.495978707e11
    static let sunRadius = 6.957e8
    var treeMesh: GPUMesh?
    var shadowPipeline: MTLRenderPipelineState?
    var aoApplyPipeline: MTLRenderPipelineState?
    var plumePipeline: MTLRenderPipelineState?
    var plumeCorePipeline: MTLRenderPipelineState?   // full-res shock core + Mach diamonds (additive)
    /// The jets themselves (mode 0): same shader as plumePipeline, but MAX blending into the cleared half-res
    /// layer. One plume (test stand) = identical to before (max(0, src) = src); a cluster (TSR, up to 10 jets)
    /// shows each engine exactly as the stand draws it instead of summing overlapping jets into a white blob.
    var plumeJetPipeline: MTLRenderPipelineState?
    var plasmaPipeline: MTLRenderPipelineState?      // reentry bow shock (half res, premultiplied OVER)
    var trailPipeline: MTLRenderPipelineState?       // reentry plasma trail ribbons (half res, premultiplied OVER)
    var heatPipelines: [Int: MTLRenderPipelineState?] = [:]   // reentry glow on the hull meshes (additive, per MSAA count)
    var trailBuffers: [MTLBuffer] = []
    static let trailMaxTrails = 6
    static let trailMaxPoints = 256
    var particlePipeline: MTLRenderPipelineState?
    // crashes (Renderer+Crash.swift, Shaders/CrashFX.metal, Renderer/DebrisMesh.swift)
    var crashSpritePipeline: MTLRenderPipelineState?
    var crashDecalPipeline: MTLRenderPipelineState?
    var crashSpriteBuffers: [MTLBuffer] = []
    var crashSpriteBuffersTried = false
    var crashDecalBuffers: [MTLBuffer] = []
    var crashDecalBuffersTried = false
    var debrisMeshes: [Int: (GPUMesh, Bool)] = [:]
    var compositePipeline: MTLRenderPipelineState?
    var compositeDrawablePipeline: MTLRenderPipelineState?
    var transCompositePipeline: MTLRenderPipelineState?
    var cloudPipeline: MTLRenderPipelineState?
    var particleSpawnPipeline: MTLComputePipelineState?
    var particleUpdatePipeline: MTLComputePipelineState?
    var natureGroundPipeline: MTLComputePipelineState?
    var natureGroundBuffer: MTLBuffer?
    // GPU culling of the near trees and the two grass layers (Renderer+NatureCull.swift): the instances each draw
    // keeps (private, [0] trees, [1] near grass, [2] far grass) and the indirect draw arguments, one set per frame
    var treeCullPipeline: MTLComputePipelineState?
    var grassCullPipeline: MTLComputePipelineState?
    var natureCullIds: [MTLBuffer] = []
    var natureCullArgs: [MTLBuffer] = []
    var natureCullArgsTried = false
    /// Nature ground lattice: 112 × 112 nodes, 32 m apart (3.6 km: covers the cartoony far trees and the boulders).
    static let natureNodes = 112
    static let natureSpacing: Float = 32
    var noiseBasePipeline: MTLComputePipelineState?
    var noiseDetailPipeline: MTLComputePipelineState?
    var materialDetailPipeline: MTLComputePipelineState?
    var fxaaPipeline: MTLRenderPipelineState?
    var envGenPipeline: MTLComputePipelineState?
    var envPrefilterPipeline: MTLComputePipelineState?
    var ssaoPipeline: MTLComputePipelineState?
    var lumPipeline: MTLComputePipelineState?
    var bloomDownPipeline: MTLComputePipelineState?
    var bloomUpPipeline: MTLComputePipelineState?
    var depthWrite: MTLDepthStencilState?        // main pass, reversed-Z (greater)
    var depthShadow: MTLDepthStencilState?       // shadow map, conventional orthographic depth (less)
    var depthSky: MTLDepthStencilState?
    var depthLine: MTLDepthStencilState?         // orbit line: tested, not written
    var orbitLinePipelines: [Int: MTLRenderPipelineState?] = [:]
    private var orbitLineBuffers: [MTLBuffer] = []
    var ringPipelines: [Int: MTLRenderPipelineState?] = [:]
    private var ringBuffers: [MTLBuffer] = []
    private var ringUniforms = RingUniforms.fromTokens()
    var depthNone: MTLDepthStencilState?
    let vertexDescriptor: MTLVertexDescriptor

    // scene meshes
    var hangarMeshes: [GPUMesh] = []
    var siteMeshes: [GPUMesh] = []
    // TSR launch pad (Renderer+Pad.swift): static batches by material / mover, instanced member groups, mover pivots
    var padBatches: [PadGPUBatch] = []
    var padGroups: [PadGPUGroup] = []
    var padPivots: [PadMover: (point: Vec3, axis: Vec3)] = [:]
    var padInstancedPipelines: [Int: MTLRenderPipelineState?] = [:]
    var padInstancedShadowPipeline: MTLRenderPipelineState?
    var padTextures: [MTLTexture] = []                   // brushed_concrete_2 diff / nor_gl / arm (Poly Haven, CC0)
    var treeTextures: [MTLTexture] = []                  // tree_small_02 trunk / branch bark, leaf clusters (Poly Haven, CC0)
    var groundAlbedo: MTLTexture?                        // ground detail layers (Renderer+Ground.swift): 2D array, sRGB albedo
    var groundNormalHeight: MTLTexture?                  // 2D array: normal x,y + height (parallax / height blending)
    var padRestorePipeline: MTLRenderPipelineState?      // the PBR / shadow PSO to go back to after the instanced draws
    var terrain: PlanetTerrain?                       // whole-world terrain (TSR only), replaces the flat .field planes
    var terrainPipelines: [Int: MTLRenderPipelineState?] = [:]
    private var ocean: PlanetOcean?                           // ocean surface (TSR only): wet terrain patches at sea level + near wave grid
    var oceanPatchPipelines: [Int: MTLRenderPipelineState?] = [:]
    var oceanGridPipelines: [Int: MTLRenderPipelineState?] = [:]
    var oceanFogPipelines: [Int: MTLRenderPipelineState?] = [:]
    var stackComponentMeshes: [([GPUMesh], Bool)] = []  // per StackModel.all component: (meshes, double-sided)
    var lastEnvOutdoor = true
    var engineMeshes: [(GPUMesh, Bool, Bool)] = []    // (mesh, gimballed, interior liner: drawn double-sided)
    /// Test-stand meshes of the other engines (StandEnginePicker), built on first use: (mesh, gimballed, double-sided).
    var standEngineMeshCache: [EngineModel: [(GPUMesh, Bool, Bool)]] = [:]
    var unitCylinder: GPUMesh?
    var tv1Meshes: [(GPUMesh, Bool, Bool)] = []    // (mesh, double-sided, frosted tank)
    var frostZeroBuffer: MTLBuffer? = nil          // zeroed FrostUniforms (count 0) bound for every non-frosted draw
    var tv1SkirtMesh: GPUMesh?
    var tv1SkirtBase: [Vertex] = []
    private var tv1LastDent: Float = 0
    // BUILDER: procedural part meshes by CraftMesh.key (built on demand), the Mega Bay pieces, the weld ring
    var craftMeshes: [String: [(GPUMesh, Bool)]] = [:]     // (mesh, double-sided)
    var craftMeshLastUse: [String: Int] = [:]
    var bayGround: [GPUMesh] = []
    var bayWallsIn: [GPUMesh] = []
    var bayWallsOut: [GPUMesh] = []
    var bayDoors: [GPUMesh] = []
    var bayTopIn: [GPUMesh] = []
    var bayTopOut: [GPUMesh] = []
    var bayPlatform: [GPUMesh] = []
    var weldRing: GPUMesh?

    // targets
    var hdrMSAA: MTLTexture?
    var hdr: MTLTexture?
    var depthMSAA: MTLTexture?
    var depth: MTLTexture?
    var distort: MTLTexture?          // half-res heat-haze channel
    var trans: MTLTexture?            // half-res premultiplied plume + particles
    var cloudTex: [MTLTexture] = []   // half-res volumetric clouds: [0] this frame's march
    var cloudHist: [MTLTexture] = []  // resolved clouds, ping-pong (temporal history)
    var transHist: [MTLTexture] = []  // resolved plume + particles, ping-pong
    private var histIndex = 0
    var cloudHistoryValid = false
    var transHistoryValid = false
    private var prevViewProj = matrix_identity_float4x4
    private var prevCamWorld = SIMD3<Double>(0, 0, 0)
    var temporalPipeline: MTLRenderPipelineState?
    /// Screen scale of the drawable (px per pt), set by the view.
    var drawableScale: Float = 2
    var noiseBaseTex: MTLTexture?
    var noiseDetailTex: MTLTexture?
    var noiseReady = false
    var materialDetailTex: MTLTexture?       // 512² tileable procedural PBR detail map (mipmapped)
    var aoTex: MTLTexture?
    var ldr: MTLTexture?
    /// MetalFX spatial upscaling: the composite is drawn at RENDER resolution into `ldrLow`, the scaler reconstructs the
    /// drawable-sized `ldr` from it, and a passthrough pass presents that. nil → the old path (composite at drawable size).
    var ldrLow: MTLTexture?
    #if !targetEnvironment(simulator)
    var spatialScaler: MTLFXSpatialScaler?
    #else
    var spatialScaler: AnyObject? = nil     // MetalFX is not used on the simulator
    #endif
    var bloomDown: [MTLTexture] = []
    var bloomUp: [MTLTexture] = []
    var shadowMap: MTLTexture?
    var envBase: MTLTexture?
    var envSpec: MTLTexture?
    var envSpecViews: [MTLTexture] = []
    let envSize = 128
    let envMips = 6
    var targetSize = CGSize.zero
    var builtQuality = -1
    var builtCartoony = false            // art style the targets were built for (the tiers differ: Settings → Art style)
    var lastEnvAltitude: Double = -1
    var lastEnvVacuum = false

    // frame pacing / buffers
    private let inFlight = DispatchSemaphore(value: 3)
    private var particleState: MTLBuffer?
    private var spawnBuffers: [MTLBuffer] = []
    private var lastDrawTime: CFTimeInterval = 0
    private var shadowKey = SIMD4<Float>(-1, -1, -1, -1)
    var shadowValid = false
    var thermalCap = 2
    var thermalCheck = 0
    var frameIndex = 0
    private let lumBuffer: MTLBuffer

    // quality / exposure
    var quality = 2
    var gpuTimes: [Double] = []
    var lastQualityChange: CFTimeInterval = 0
    var goodSince: CFTimeInterval = 0
    var sceneClass = -1                // Renderer+Quality.sceneKind of the last frame
    var settledSince = 0                // 1 + the tier last stored as settled for this scene (0 = none yet)
    /// The current pass's view volume for Renderer.offScreen (set around drawScene only; nil = draw everything).
    var cullMatrix: float4x4? = nil
    var graceFrames = 0                 // frames whose GPU time adaptQuality ignores (scene / tier just changed)
    private var exposure: Float = 0.5
    let isSimulator: Bool
    let lock = NSLock()
    var gpuTimeLatest: Double = 0
    var frameMsAvg: Double = 16.7

    /// Optional features switched off because a resource failed to build (logged once each). Read on the main
    /// thread only (setup / draw).
    var disabledFeatures: Set<String> = []
    var loggedFailures: Set<String> = []
    let logLock = NSLock()
    /// Guards the per-MSAA pipeline caches (Renderer+Pipelines cachedPSO) and the set of pipelines being compiled.
    let psoCond = NSCondition()
    var psoBuilding: Set<String> = []
    // lazily allocated triple buffers: one attempt each (a failed allocation is not retried every frame)
    private var orbitLineBuffersTried = false
    private var ringBuffersTried = false
    var trailBuffersTried = false
    /// MSAA sample count of the current HDR / depth targets (rebuildTargets); pipelines are picked to match it.
    var builtMSAA = 1

    /// Throws `RendererError` when the required core cannot be built (MetalView surfaces it to the UI instead of
    /// crashing). Optional resources never throw: they log once and disable their feature.
    init(view: MTKView, engine: GameEngine) throws {
        guard let device = view.device ?? MTLCreateSystemDefaultDevice() else { throw RendererError.noDevice }
        guard let queue = device.makeCommandQueue() else { throw RendererError.noCommandQueue }
        guard let library = device.makeDefaultLibrary() else { throw RendererError.noShaderLibrary }
        guard let lum = device.makeBuffer(length: 16, options: .storageModeShared) else {
            throw RendererError.bufferAllocation("exposure buffer")
        }
        self.device = device
        self.queue = queue
        self.library = library
        self.engine = engine
        self.lumBuffer = lum
        lum.contents().storeBytes(of: Float(0.4), as: Float.self)
        #if targetEnvironment(simulator)
        isSimulator = true
        #else
        isSimulator = false
        #endif
        let vd = MTLVertexDescriptor()
        for i in 0..<3 {
            vd.attributes[i].format = .float4
            vd.attributes[i].offset = i * 16
            vd.attributes[i].bufferIndex = 0
        }
        vd.layouts[0].stride = MemoryLayout<Vertex>.stride
        vertexDescriptor = vd
        super.init()
        view.device = device
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .invalid
        view.sampleCount = 1
        view.framebufferOnly = true
        view.preferredFramesPerSecond = 60
        if isSimulator { quality = 0 } else { quality = 1 }   // start at Medium, climb if the GPU has headroom
        buildPipelines()
        // required core: without these nothing can be drawn at all
        if pbrPipeline(samples: 1) == nil { throw RendererError.corePipeline("pbr") }
        if compositeDrawablePipeline == nil { throw RendererError.corePipeline("composite") }
        if depthWrite == nil { throw RendererError.corePipeline("depth state") }
        buildScene()
        terrain = PlanetTerrain(device: device)
        ocean = PlanetOcean(device: device)
        let stateLen = MemoryLayout<GPUParticle>.stride * QualityLevel.maxParticles
        if let b = device.makeBuffer(length: stateLen, options: .storageModeShared) {
            memset(b.contents(), 0, stateLen)       // life = 0: every slot starts dead
            particleState = b
        } else {
            disable("particles", "particle state buffer allocation failed")
        }
        var spawns: [MTLBuffer] = []
        for _ in 0..<3 {
            if let b = device.makeBuffer(length: MemoryLayout<ParticleSpawn>.stride * ParticleSystem.maxSpawnsPerFrame, options: .storageModeShared) {
                spawns.append(b)
            }
        }
        // all three or none: fewer than the 3 frames in flight would overwrite a buffer the GPU is still reading
        if spawns.count == 3 { spawnBuffers = spawns } else { disable("particles", "spawn buffer allocation failed") }
        if terrain == nil { disable("terrain", "PlanetTerrain init failed") }
        if ocean == nil { disable("ocean", "PlanetOcean init failed") }
        makeNoiseTextures()
        warmPipelines()                 // compile the scene pipelines in the background (Renderer+Pipelines)
    }

    // MARK: MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {
        rebuildTargets(drawableSize: size)
    }

    func draw(in view: MTKView) {
        let size = view.drawableSize
        guard size.width > 8, size.height > 8 else { return }
        let ds = Float(view.contentScaleFactor)
        if abs(ds - drawableScale) > 0.01 { drawableScale = ds; builtQuality = -1 }
        inFlight.wait()
        updateThermalCap()
        adaptQuality()
        let cartoony = GameSettings.cartoony
        if builtQuality != quality || targetSize != size || builtCartoony != cartoony { rebuildTargets(drawableSize: size) }
        engine.viewSize = view.bounds.size
        let now = CACurrentMediaTime()
        let fs = engine.frame(now: now)
        noteScene(fs)                                   // Renderer+Quality: start a new scene at its settled tier
        engine.updateAudio()
        let frameDt = Float(lastDrawTime > 0 ? min(max(now - lastDrawTime, 0.001), 0.05) : 1.0 / 60.0)
        frameMsAvg += (Double(frameDt) * 1000 - frameMsAvg) * 0.1
        lastDrawTime = now
        // frame pacing: 60 fps cap while anything is happening, 30 fps when the scene is idle (less heat)
        let busy = fs.plume.active > 0.01 || fs.plume.flash > 0.01 || fs.vent > 0.01 || now - fs.lastInteraction < 3
            || engine.ui.dragging || (engine.sim.map { $0.phase != .safed } ?? false) || engine.flightActive
        let wantFPS = min((busy && thermalCap > 0) || fs.lastInteraction > now - 3 || engine.ui.menuStage != nil ? 60 : 30,
                          GameSettings.fpsCap)
        if view.preferredFramesPerSecond != wantFPS { view.preferredFramesPerSecond = wantFPS }

        guard let cb = queue.makeCommandBuffer() else { inFlight.signal(); return }
        let sem = inFlight
        cb.addCompletedHandler { [weak self] buf in
            let t = buf.gpuEndTime - buf.gpuStartTime
            // keep the last valid reading: a buffer without timestamps (0) must not zero the readout
            if t > 0, let s = self { s.lock.lock(); s.gpuTimeLatest = t; s.lock.unlock() }
            sem.signal()
        }
        guard let hdr = hdr, let depth = depth, let distort = distort, let trans = trans, let ldr = ldr, let shadowMap = shadowMap else { cb.commit(); return }
        ensureNoise(cb)
        let q = QualityLevel.levels[quality]
        let outdoor = fs.outdoor
        Renderer.sunDirection = outdoor ? simd_normalize(fs.sunDir.float) : Renderer.defaultSunDirection
        ensureEnv(cb, altitude: fs.altitude, vacuum: fs.vacuum, time: fs.time, outdoor: outdoor,
                  key: outdoor ? simd_normalize(fs.keyLightDir.float) : Renderer.defaultSunDirection,
                  keyIntensity: outdoor ? Float(fs.keyLightIntensity) : 3.0)

        // ---------- uniforms ----------
        let aspect = Float(size.width / size.height)
        let proj = engine.camera.projection(aspect: aspect)
        let viewM = fs.view
        var fu = FrameUniforms()
        fu.view = viewM
        fu.proj = proj
        fu.viewProj = proj * viewM
        fu.invViewProj = fu.viewProj.inverse
        fu.cameraWorld = Vec4(fs.cameraWorld.float, 1)
        // the Sun (sky, env, flare) and the key light that lights the scene: the Sun by day, the Moon by night
        // (Engine/SkyClock.swift); the hangar keeps its fixed lamp
        let lightDir: Vec3 = outdoor ? simd_normalize(fs.keyLightDir.float) : Renderer.defaultSunDirection
        fu.sunDir = Vec4(Renderer.sunDirection, Renderer.sunAngularRadius)
        fu.selA = fs.selA
        fu.selB = fs.selB
        let altKm = Float(fs.altitude / 1000)
        let sunDim: Float = fs.vacuum ? 1.15 : 1.0
        fu.lightDir = Vec4(lightDir, (outdoor ? Float(fs.keyLightIntensity) : 3.0) * sunDim)
        fu.lightColor = Vec4(outdoor ? fs.keyLightColor.float : Vec3(1.0, 0.94, 0.86), 1)
        // y: per-frame golden-ratio offset of every ray-march start (accumulated by the temporal resolve)
        // z: how cloudy the planet is (Explore → Clouds slider), shared by the volumetric clouds and the shell from orbit
        // w: the cartoony art style (toon lighting in every lit shader; ShaderCommon.h toonSun …), 0 = realistic
        fu.scene = Vec4(outdoor ? 1 : 0, Float((Double(frameIndex % 4096) * 0.6180339887).truncatingRemainder(dividingBy: 1)),
                        Float(GameSettings.cloudAmount), GameSettings.cartoony ? 1 : 0)
        // light matrix in absolute world space, then shifted to camera-relative (stable shadows)
        let center = fs.shadowCenter ?? (outdoor ? Vec3(0, 22, 0) : Vec3(0, 4, 0))
        let ext: Float = fs.shadowExtent ?? (fs.shadowCenter != nil ? 26 : (outdoor ? 36 : 22))
        let lv = float4x4.lookAt(eye: center + lightDir * 80, center: center, up: Vec3(0, 1, 0))
        let lp = float4x4.orthographic(left: -ext, right: ext, bottom: -ext, top: ext, near: 1, far: 180)
        fu.lightViewProj = lp * lv * float4x4(translation: fs.cameraWorld.float)
        if let cw = fs.shadowCenterWorld, simd_length(fs.cameraWorld) > 50_000 {
            // far from the world origin (TSR climbing / in orbit): absolute float coordinates lose metres of
            // precision, so build the light matrix camera-relative instead (double subtraction, then float)
            let cRel = (cw - fs.cameraWorld).float
            let lvRel = float4x4.lookAt(eye: cRel + lightDir * 80, center: cRel, up: Vec3(0, 1, 0))
            fu.lightViewProj = lp * lvRel
        }
        let pl = fs.plume
        let bright = Float(pl.brightness)
        let rich = Float(engine.sim?.richness ?? 0)
        // light spill from the emissive column: blue-violet core + magenta/pink sheath (no cream)
        var c0 = simd_mix(Vec3(0.62, 0.58, 1.0), Vec3(1.0, 0.55, 0.80), Vec3(repeating: Float(pl.afterburn) * 0.85))
        c0 = simd_mix(c0, Vec3(1.0, 0.45, 0.15), Vec3(repeating: rich))
        // a cluster lights its surroundings harder (≈ √N: the engines overlap from most viewpoints)
        let nLit = Float(max(fs.plumes.filter { $0.plume.active > 0.05 && $0.prop.w >= 0 }.count, 1)).squareRoot()   // RCS jets don't light
        fu.plumeLight0 = Vec4(fs.plumeExit + fs.plumeAxis * 1.5, 150 * bright * nLit + Float(pl.flash) * 1800)
        fu.plumeLight0Color = Vec4(c0, 1)
        fu.plumeLight1 = Vec4(fs.impingement + Vec3(0, 0.8, 0), 260 * bright * Float(pl.groundFactor))
        fu.plumeLight1Color = Vec4(1.0, 0.60, 0.62, 1)
        applyCrashLight(&fu, fs)                // a crash fire outshining the ground light takes its slot (Renderer+Crash)
        if let fl = fs.potFlood { fu.potFlood = fl.pos; fu.potFloodDir = fl.dir }   // Pot's suit floodlights (PotLight.h)
        if let lamp = fs.potLamp, lamp.w > fu.plumeLight1.w {   // Pot's helmet lamp (night, under water)
            fu.plumeLight1 = lamp
            fu.plumeLight1Color = Vec4(1.0, 0.95, 0.86, 1)
        }
        fu.sky = Vec4(altKm, fs.vacuum ? 1 : 0, Float(fs.time.truncatingRemainder(dividingBy: 1000)), 1.0)
        // on the Moon there is no sky to light the shadows: only the sunlit dust round about (a dim fill) — shadows go
        // near black, as in every Apollo photograph
        if fs.moonSurface != nil { fu.sky.w = 0.22 }
        fu.earthMisc = Vec4(1, 0, 0, 0)
        if let ec = fs.earthCentre {
            // round Earth: centre camera-relative (double → float), local vertical and altitude of the CAMERA
            let rel = ec - fs.cameraWorld
            let rl = simd_length(rel)
            let up: DVec3 = rl > 1 ? -rel / rl : DVec3(0, 1, 0)
            fu.earth = Vec4(rel.float, Float(OrbitFrames.earthRadius))
            fu.earthUp = Vec4(up.float, Float(max(fs.cameraAltitude, 0)))
            // stars: above the air, or at night (from the ground too)
            let stars = Float(max(smoothstepd(60_000, 90_000, fs.cameraAltitude), fs.night))
            // z: the flat site's ground plane (y = 0) means nothing for a vehicle high up / far downrange on the sphere
            let freeFlight: Float = fs.altitude > 5_000 ? 1 : 0
            fu.earthMisc = Vec4(fs.siteFade, stars, freeFlight, 0)
            fu.sky.x = Float(fs.cameraAltitude / 1000)          // sky colour from where the camera is
            // the Sun as a sphere 1 AU away along the sun direction, the Moon where the ephemeris puts it (Shaders/Space.h)
            let sunW = ec + fs.sunDir * Renderer.astronomicalUnit
            let sRel = sunW - fs.cameraWorld
            fu.sunCentre = Vec4(sRel.float, Float(Renderer.sunRadius))
            let sunDist = simd_length(sRel)
            fu.space.y = Float(1 - smoothstepd(25 * Renderer.sunRadius, 60 * Renderer.sunRadius, sunDist))   // close-up Sun (white light)
            if let mc = fs.moonCentre {
                // seen from the ground the Moon is drawn larger than its true 0.52° (the eye judges it by the horizon
                // and the landscape and finds it big; a true-size disk on a phone screen reads as a dot), easing to its
                // real size on the way up to 60 km. Never while Pot is on or near it.
                let big = fs.moonSurface == nil ? 1 + 1.3 * (1 - smoothstepd(2_000, 60_000, fs.cameraAltitude)) : 1
                fu.moonCentre = Vec4((mc - fs.cameraWorld).float, Float(CelestialBody.moon.radius * big))
            }
        }
        // pixel angle (stars, Sun / Moon edges), Milky Way, star gain (the exposure opens up at night: keep stars points)
        fu.space.x = 2 / max(proj.columns.1.y * Float(hdr.height), 1)
        fu.space.z = 1
        fu.space.w = Float(1 - 0.9 * fs.night)
        if outdoor {
            let upL: DVec3 = fs.earthCentre.map { ec -> DVec3 in
                let r = fs.cameraWorld - ec
                return simd_length(r) > 1 ? simd_normalize(r) : DVec3(0, 1, 0)
            } ?? DVec3(0, 1, 0)
            let moonI = fs.keyLightIntensity * (fs.night > 0.5 ? 1 : 0)
            let a = SkyClock.skyAmbient(sunSin: simd_dot(simd_normalize(fs.sunDir), upL), moonIntensity: moonI,
                                        altitude: fs.earthCentre != nil ? fs.cameraAltitude : fs.cameraWorld.y)
            fu.ambient = Vec4(Float(a.x), Float(a.y), Float(a.z), 0)
        }
        fu.screen = Vec4(Float(hdr.width), Float(hdr.height), 1 / Float(hdr.width), 1 / Float(hdr.height))
        let standLk = standEngineLook(fs)
        let reVis = standLk.bell.exitRadius
        let reScale = reVis / max(fs.exitRadius, 0.01)
        let rjVis = Float(max(pl.jetRadius, Double(fs.exitRadius))) * reScale
        // every plume this frame (TSR: one per burning engine); otherwise the single test-stand / TV-1 plume
        var plumeInsts = fs.plumes
        if plumeInsts.isEmpty {
            var p = PlumeInstance()
            p.plume = pl
            p.exit = fs.plumeExit
            p.axis = fs.plumeAxis
            p.axisFar = fs.plumeAxisFar
            p.impingement = fs.impingement
            p.exitRadiusPhysical = fs.exitRadius
            p.setEngine(standLk.model, expansion: standLk.expansion)       // same numbers as the TSR / craft jets
            p.rich = rich
            p.copper = Float(engine.sim?.engineRich ?? 0)
            plumeInsts = [p]
        }
        let anyPlume = plumeInsts.contains { $0.plume.active > 0.01 || $0.plume.flash > 0.01 }
        let groundInst: PlumeInstance = {
            var g = plumeInsts[0]
            g.plume = pl; g.exit = fs.plumeExit; g.axis = fs.plumeAxis; g.axisFar = fs.plumeAxisFar
            g.impingement = fs.impingement; g.exitRadiusPhysical = fs.exitRadius
            if fs.plumes.isEmpty { g.exitRadiusVisual = reVis }
            return g
        }()
        fu.pad = Vec4(fs.padCenterWorld.x, fs.padCenterWorld.y, fs.padTemp, fs.scorch)
        fu.pad2 = Vec4(rjVis * 1.2, Float(pl.wallJetRadius), Float(pl.groundFactor), fs.shockRingAge)
        fu.misc = Vec4(1 / Float(shadowMap.width), Float(envMips), exposure, q.shadowTaps)
        // reprojection for the temporal resolve: last frame's camera-relative viewProj + camera motion
        let camDeltaD = fs.cameraWorld - prevCamWorld
        let camJump = simd_length(camDeltaD) > 60          // site switch / reset: drop history
        if camJump { cloudHistoryValid = false; transHistoryValid = false }
        let camDelta = Vec3(Float(camDeltaD.x), Float(camDeltaD.y), Float(camDeltaD.z))
        let pvp = prevViewProj
        defer { prevViewProj = fu.viewProj; prevCamWorld = fs.cameraWorld }
        let hi = histIndex, hiPrev = 1 - histIndex
        defer { histIndex = 1 - histIndex }

        // TV-1 skirt crumple after a hard landing: rewrite the skirt vertices once per new dent
        if abs(fs.vehicleDent - tv1LastDent) > 0.002, let sk = tv1SkirtMesh, !tv1SkirtBase.isEmpty {
            tv1LastDent = fs.vehicleDent
            let verts = TV1Mesh.dentSkirt(tv1SkirtBase, dent: fs.vehicleDent)
            verts.withUnsafeBytes { raw in
                if let b = raw.baseAddress { sk.vertexBuffer.contents().copyMemory(from: b, byteCount: min(raw.count, sk.vertexBuffer.length)) }
            }
        }
        // ---------- shadow pass (only when the engine moved / scene changed: the sun and stand are static) ----------
        var key = SIMD4<Float>(fs.outdoor ? 1 : 0, fs.engineFixedModel == nil ? 0 : 1, 0, 0) + fs.vehicleKey * 1e-3
        if let g = fs.engineGimbalModel {
            let c2 = g.columns.2
            let c3 = g.columns.3 + Vec4(fs.cameraWorld.float, 0)
            key.z = (c2.x * 1000).rounded() + (c2.z * 1000).rounded() * 0.001
            key.w = (c3.x * 100).rounded() + (c3.y * 100).rounded() * 7 + (c3.z * 100).rounded() * 0.0001
        }
        key.x += (lightDir.x * 3.1 + lightDir.y * 5.7 + lightDir.z * 11.3) * 1000      // time of day moves the key light
        let shadowNeeded = !shadowValid || key != shadowKey
        shadowKey = key
        shadowValid = true
        let sp = MTLRenderPassDescriptor()
        sp.depthAttachment.texture = shadowMap
        sp.depthAttachment.loadAction = .clear
        sp.depthAttachment.storeAction = .store
        sp.depthAttachment.clearDepth = 1
        if shadowNeeded, let pso = shadowPipeline, let enc = cb.makeRenderCommandEncoder(descriptor: sp) {
            enc.setRenderPipelineState(pso)
            padRestorePipeline = pso                       // Renderer+Pad switches to its instanced PSO and back
            enc.setDepthStencilState(depthShadow)
            enc.setFrontFacing(.counterClockwise)
            enc.setCullMode(.none)
            enc.setDepthBias(0.002, slopeScale: 2.0, clamp: 0.01)
            enc.setVertexBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            cullMatrix = fu.lightViewProj
            drawScene(enc, fs: fs, shadowPass: true)
            cullMatrix = nil
            enc.endEncoding()
        }

        // ---------- nature ground lattice (trees / grass sit on PlanetSurface.height, the terrain's own function) ----------
        var natureG = NatureGround()                       // grid.w = 0: flat site, ground y = 0
        if outdoor, let ec = fs.earthCentre, fs.cameraAltitude < 2_500, fs.siteFade > 0.99,
           let np = natureGroundPipeline, let nb = natureGroundBuffer, let cenc = cb.makeComputeCommandEncoder() {
            let N = Renderer.natureNodes
            let sp = Renderer.natureSpacing
            let camXZ = SIMD2<Float>(Float(fs.cameraWorld.x), Float(fs.cameraWorld.z))
            let snapped = (camXZ / sp).rounded(.toNearestOrAwayFromZero) * sp
            let origin = snapped - SIMD2<Float>(repeating: Float(N / 2) * sp)
            let R = PlanetSurface.radius
            natureG = NatureGround(grid: Vec4(origin.x, origin.y, sp, Float(N)),
                                   earth: Vec4(Float(ec.x), Float(ec.z), Float(ec.y + R), Float(R)))
            cenc.setComputePipelineState(np)
            cenc.setBuffer(nb, offset: 0, index: 0)
            cenc.setBytes(&natureG, length: MemoryLayout<NatureGround>.stride, index: 1)
            let tg = MTLSize(width: 8, height: 8, depth: 1)
            let groups = MTLSize(width: (N + 7) / 8, height: (N + 7) / 8, depth: 1)
            cenc.dispatchThreadgroups(groups, threadsPerThreadgroup: tg)
            cenc.endEncoding()
        }
        // ---------- GPU culling of the near trees and the grass (Renderer+NatureCull.swift) ----------
        let natureHeight: Double = fs.earthCentre != nil ? fs.cameraAltitude : fs.cameraWorld.y
        let nature = Renderer.natureLayout(fs, q)
        let tuftVerts = 9 * max(q.grassBlades, 1) - 2                    // B-blade tufts (Grass.metal)
        let culled = cullNature(cb, q: q, layout: nature, fu: &fu, natureG: &natureG,
                                grass: outdoor && natureHeight < 150 && fs.siteFade > 0.99,
                                trees: outdoor && natureHeight < 2500 && fs.siteFade > 0.99 && treeTextures.count == 5,
                                tuftVerts: tuftVerts)
        let cullArgs = culled.trees || culled.grass ? natureArgs() : nil

        // ---------- main HDR pass ----------
        let msaa = builtMSAA                           // the sample count the current targets were built with
        let mp = MTLRenderPassDescriptor()
        if msaa > 1, let cm = hdrMSAA, let dm = depthMSAA {
            mp.colorAttachments[0].texture = cm
            mp.colorAttachments[0].resolveTexture = hdr
            mp.colorAttachments[0].storeAction = .multisampleResolve
            mp.depthAttachment.texture = dm
            mp.depthAttachment.resolveTexture = depth
            mp.depthAttachment.storeAction = .multisampleResolve
            mp.depthAttachment.depthResolveFilter = .sample0
        } else {
            mp.colorAttachments[0].texture = hdr
            mp.colorAttachments[0].storeAction = .store
            mp.depthAttachment.texture = depth
            mp.depthAttachment.storeAction = .store
        }
        mp.colorAttachments[0].loadAction = .clear
        mp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        mp.depthAttachment.loadAction = .clear
        mp.depthAttachment.clearDepth = 0              // reversed-Z: 0 = infinitely far
        var oceanFrame: OceanParams? = nil             // set by the ocean pass; drives the under-water fog
        if let pso = pbrPipeline(samples: msaa), let enc = cb.makeRenderCommandEncoder(descriptor: mp) {
            enc.setRenderPipelineState(pso)
            enc.setDepthStencilState(depthWrite)
            enc.setFrontFacing(.counterClockwise)
            enc.setCullMode(.back)
            enc.setVertexBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            enc.setFragmentBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            enc.setFragmentTexture(shadowMap, index: 0)
            enc.setFragmentTexture(envSpec, index: 1)
            enc.setFragmentTexture(materialDetailTex, index: 2)
            bindPadTextures(enc)                           // pad concrete (PBR kind 16): textures 3…5
            padRestorePipeline = pso
            cullMatrix = fu.viewProj
            drawScene(enc, fs: fs, shadowPass: false)
            cullMatrix = nil
            // whole-world terrain (TSR): cube-sphere patches, each drawn camera-relative (double offset on the CPU)
            if outdoor, let ec = fs.earthCentre, let tr = terrain, let tpso = terrainPipeline(samples: msaa) {
                let items = tr.update(camera: fs.cameraWorld, earthCentre: ec, viewProj: fu.viewProj, projYScale: proj.columns.1.y,
                                      screenHeight: Float(hdr.height), quality: quality)
                if !items.isEmpty {
                    var tpar = terrainParams(fs: fs, earthCentre: ec)
                    enc.setRenderPipelineState(tpso)
                    enc.setCullMode(.none)                       // skirts face both ways; also no winding risk
                    enc.setVertexBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                    enc.setFragmentBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                    enc.setFragmentBytes(&tpar, length: MemoryLayout<TerrainParams>.stride, index: 3)
                    bindGroundTextures(enc, at: 2)               // ground detail arrays (GroundMaterials.h): textures 2, 3
                    for it in items {
                        var d = it.draw
                        enc.setVertexBuffer(it.buffer, offset: 0, index: 0)
                        enc.setVertexBytes(&d, length: MemoryLayout<TerrainDraw>.stride, index: 2)
                        enc.drawIndexedPrimitives(type: .triangle, indexCount: tr.indexCount, indexType: .uint16,
                                                  indexBuffer: tr.indexBuffer, indexBufferOffset: 0)
                    }
                    enc.setCullMode(.back)
                }
                // ocean surface (piece D1): after the opaque terrain / seafloor, depth-tested + written, blended.
                // Wet patches flattened to the sea-level sphere, plus the near Gerstner grid under the camera. Writing
                // depth also keeps the sky pass's analytic ocean (drawn last, depth ≥ test) from showing through.
                let wet = items.filter { $0.wet }
                let seaNear = PlanetSurface.isOcean(fs.cameraWorld - ec) || !wet.isEmpty
                if seaNear, let oc = ocean, let ppso = oceanPipeline(grid: false, samples: msaa) {
                    let pixAng = 2 / max(proj.columns.1.y * Float(hdr.height), 1)
                    var op = PlanetOcean.params(camera: fs.cameraWorld, earthCentre: ec, time: fs.oceanTime, quality: quality,
                                                pixelAngle: pixAng)
                    if !fs.potRipples.isEmpty {
                        var rp = Array(fs.potRipples.suffix(12))
                        while rp.count < 12 { rp.append(.zero) }
                        op.ripples = (rp[0], rp[1], rp[2], rp[3], rp[4], rp[5], rp[6], rp[7], rp[8], rp[9], rp[10], rp[11])
                    }
                    var waveTable = PlanetOcean.waves(camera: fs.cameraWorld, time: fs.oceanTime)
                    let waveBytes = waveTable.count * MemoryLayout<SIMD4<Float>>.stride
                    oceanFrame = op
                    enc.setRenderPipelineState(ppso)
                    enc.setCullMode(.none)                       // seen from below when the camera is under water
                    enc.setVertexBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                    enc.setVertexBytes(&op, length: MemoryLayout<OceanParams>.stride, index: 3)
                    enc.setFragmentBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                    enc.setFragmentBytes(&op, length: MemoryLayout<OceanParams>.stride, index: 3)
                    enc.setVertexBytes(&waveTable, length: waveBytes, index: 4)
                    enc.setFragmentBytes(&waveTable, length: waveBytes, index: 4)
                    for it in wet {
                        var od = OceanDraw(offset: it.draw.offset, centre: SIMD4<Float>(it.centre, 0), edges: it.draw.edges)
                        enc.setVertexBuffer(it.buffer, offset: 0, index: 0)
                        enc.setVertexBytes(&od, length: MemoryLayout<OceanDraw>.stride, index: 2)
                        enc.drawIndexedPrimitives(type: .triangle, indexCount: PlanetTerrain.gridIndexCount, indexType: .uint16,
                                                  indexBuffer: tr.indexBuffer, indexBufferOffset: 0)
                    }
                    if op.grid.x > 0, let g = oc.gridIndices(quality: quality), let gpso = oceanPipeline(grid: true, samples: msaa) {
                        enc.setRenderPipelineState(gpso)
                        // near (displaced) grid, then the flat far grid out past the horizon
                        for var gp in [PlanetOcean.nearGrid(op), PlanetOcean.farGrid(op)] {
                            enc.setVertexBytes(&gp, length: MemoryLayout<OceanParams>.stride, index: 3)
                            enc.setFragmentBytes(&gp, length: MemoryLayout<OceanParams>.stride, index: 3)
                            enc.drawIndexedPrimitives(type: .triangle, indexCount: g.count, indexType: .uint32,
                                                      indexBuffer: g.buffer, indexBufferOffset: 0)
                        }
                    }
                    enc.setCullMode(.back)
                }
            }
            // instanced grass around the camera (skipped high above the ground)
            let camHeight: Double = fs.earthCentre != nil ? fs.cameraAltitude : fs.cameraWorld.y
            if outdoor && camHeight < 150 && fs.siteFade > 0.99, let gp = grassPipeline(samples: msaa) {
                let n = q.grassCells
                // centred ON the camera: the patch does not move when the view turns (it used to sit ahead of the
                // camera, so spinning the view swept it round and the grass near the camera popped in and out).
                // The grids come from Renderer.natureLayout, the same ones the cull kernel used.
                let impW = fs.impingement + fs.cameraWorld.float
                var gpar = GrassParams(grid: nature.grassNear,
                                       blast: Vec4(impW.x, impW.z, Float(pl.wallJetRadius), Float(pl.groundFactor) * Float(pl.active)),
                                       misc: Vec4(Float(fs.time.truncatingRemainder(dividingBy: 1000)), fs.wind.x, fs.wind.z, impW.y))
                gpar.band = nature.grassNearBand
                gpar.style.y = culled.grass ? 1 : 0                // draw from the cull list
                // Pot treading the grass down (where he stands + his recent steps)
                withUnsafeMutableBytes(of: &gpar.trample) { raw in
                    let t = raw.bindMemory(to: Vec4.self)
                    for i in 0..<min(fs.potTrample.count, t.count) { t[i] = fs.potTrample[i] }
                }
                // the sparse far layer: 4× the cell, wider tufts, handing over across the near layer's outer band
                let farN = Int(nature.grassFar.w)
                var gfar = gpar
                gfar.grid = nature.grassFar
                gfar.band = nature.grassFarBand
                gfar.style = Vec4(2.4, culled.grass ? 1 : 0, 0, 0)
                enc.setRenderPipelineState(gp)
                enc.setCullMode(.none)
                enc.setVertexBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                enc.setVertexBytes(&gpar, length: MemoryLayout<GrassParams>.stride, index: 2)
                enc.setVertexBuffer(natureGroundBuffer, offset: 0, index: 3)
                enc.setVertexBytes(&natureG, length: MemoryLayout<NatureGround>.stride, index: 4)
                enc.setFragmentBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                enc.setFragmentTexture(shadowMap, index: 0)
                enc.setFragmentTexture(envSpec, index: 1)          // image-based irradiance, as on the ground
                enc.setVertexBuffer(natureIds(1), offset: 0, index: 5)
                if culled.grass, let ab = cullArgs {
                    enc.drawPrimitives(type: .triangleStrip, indirectBuffer: ab, indirectBufferOffset: Renderer.natureArgsStride)
                } else {
                    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: tuftVerts, instanceCount: n * n)
                }
                enc.setVertexBytes(&gfar, length: MemoryLayout<GrassParams>.stride, index: 2)
                enc.setVertexBuffer(natureIds(2), offset: 0, index: 5)
                if culled.grass, let ab = cullArgs {
                    enc.drawPrimitives(type: .triangleStrip, indirectBuffer: ab, indirectBufferOffset: 2 * Renderer.natureArgsStride)
                } else {
                    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 25, instanceCount: farN * farN)
                }
                enc.setCullMode(.back)
            }
            // South-Texas scrub trees: near instanced meshes + far impostors around the camera (skipped high up)
            if outdoor && camHeight < 2500 && fs.siteFade > 0.99, treeTextures.count == 5, let tm = treeMesh, let tp = treePipeline(samples: msaa),
               let ip = treeImpostorPipeline(samples: msaa) {
                let camXZ = SIMD2<Float>(Float(fs.cameraWorld.x), Float(fs.cameraWorld.z))
                let tmisc = nature.treeNear.misc
                PotWalker.treeDensity = q.treeDensity          // the trunks he bumps into are the ones drawn (PotColliders)
                // 16 m world cells round the camera (Renderer.natureLayout, the same grid the cull kernel used)
                var near = nature.treeNear
                near.lod.w = culled.trees ? 1 : 0                // draw from the cull list
                var far = nature.treeFar
                enc.setCullMode(.none)
                // soft ground shadows first (the tree meshes cast none): blended, tested against the ground, not written
                if let sp = treeShadowPipeline(samples: msaa) {
                    enc.setRenderPipelineState(sp)
                    enc.setDepthStencilState(depthLine)
                    enc.setVertexBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                    enc.setVertexBytes(&far, length: MemoryLayout<TreeParams>.stride, index: 2)
                    enc.setVertexBuffer(natureGroundBuffer, offset: 0, index: 3)
                    enc.setVertexBytes(&natureG, length: MemoryLayout<NatureGround>.stride, index: 4)
                    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: q.treeFar * q.treeFar)
                    enc.setDepthStencilState(depthWrite)
                }
                enc.setRenderPipelineState(tp)
                enc.setVertexBuffer(tm.vertexBuffer, offset: 0, index: 0)
                enc.setVertexBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                enc.setVertexBytes(&near, length: MemoryLayout<TreeParams>.stride, index: 2)
                enc.setVertexBuffer(natureGroundBuffer, offset: 0, index: 3)
                enc.setVertexBytes(&natureG, length: MemoryLayout<NatureGround>.stride, index: 4)
                enc.setFragmentBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                enc.setFragmentTexture(shadowMap, index: 0)
                enc.setFragmentTexture(envSpec, index: 1)
                for (i, t) in treeTextures.prefix(3).enumerated() { enc.setFragmentTexture(t, index: 2 + i) }
                enc.setVertexBuffer(natureIds(0), offset: 0, index: 5)
                if culled.trees, let ab = cullArgs {
                    enc.drawIndexedPrimitives(type: .triangle, indexType: .uint32, indexBuffer: tm.indexBuffer, indexBufferOffset: 0,
                                              indirectBuffer: ab, indirectBufferOffset: 0)
                } else {
                    enc.drawIndexedPrimitives(type: .triangle, indexCount: tm.indexCount, indexType: .uint32, indexBuffer: tm.indexBuffer,
                                              indexBufferOffset: 0, instanceCount: q.treeNear * q.treeNear)
                }
                // leafy shrubs round the tree clumps and across the grass (36 leaf cards each, same lighting as the trees)
                if q.bushCells > 0, let bp = bushPipeline(samples: msaa) {
                    let bcell: Float = 6
                    let bc = (camXZ / bcell).rounded(.toNearestOrAwayFromZero) * bcell
                    let bHalf = Float(q.bushCells) * bcell * 0.5
                    var bush = TreeParams(grid: Vec4(bc.x, bc.y, bcell, Float(q.bushCells)), misc: tmisc,
                                          lod: Vec4(bHalf * 0.6, bHalf * 0.95, 0, 0))
                    enc.setRenderPipelineState(bp)
                    enc.setVertexBytes(&bush, length: MemoryLayout<TreeParams>.stride, index: 2)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 36 * 6, instanceCount: q.bushCells * q.bushCells)
                }
                enc.setRenderPipelineState(ip)
                enc.setFragmentTexture(treeTextures[3], index: 5)    // impostor atlas: pictures of the same tree
                enc.setFragmentTexture(treeTextures[4], index: 6)
                enc.setVertexBytes(&far, length: MemoryLayout<TreeParams>.stride, index: 2)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: q.treeFar * q.treeFar)
                enc.setCullMode(.back)
            }
            // rocks and boulders on the planet (Rocks.metal): stones round the camera, boulders further out, thickest on
            // the mountains; the same placement as PotColliders.earthRocks (what Pot stands on / bumps into)
            if outdoor && camHeight < 2500 && fs.siteFade > 0.99 && natureG.grid.w > 1.5, let rp = rockPipeline(samples: msaa) {
                let camXZ = SIMD2<Float>(Float(fs.cameraWorld.x), Float(fs.cameraWorld.z))
                let qi = min(max(quality, 0), 2)
                let layers: [(cell: Float, n: Int, scale: Float, density: Float)] = [
                    (PotWalker.rockLayers[0].cell, [36, 48, 64][qi], PotWalker.rockLayers[0].scale, PotWalker.rockLayers[0].density),
                    (PotWalker.rockLayers[1].cell, [28, 36, 48][qi], PotWalker.rockLayers[1].scale, PotWalker.rockLayers[1].density)]
                enc.setRenderPipelineState(rp)
                enc.setCullMode(.none)
                enc.setVertexBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                enc.setVertexBuffer(natureGroundBuffer, offset: 0, index: 3)
                enc.setVertexBytes(&natureG, length: MemoryLayout<NatureGround>.stride, index: 4)
                enc.setFragmentBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                enc.setFragmentTexture(shadowMap, index: 0)
                enc.setFragmentTexture(envSpec, index: 1)
                for l in layers {
                    let c = (camXZ / l.cell).rounded(.toNearestOrAwayFromZero) * l.cell
                    let half = Float(l.n) * l.cell * 0.5
                    var rpar = RockParams(grid: Vec4(c.x, c.y, l.cell, Float(l.n)), misc: Vec4(l.scale, l.density, half * 0.7, half * 0.95))
                    enc.setVertexBytes(&rpar, length: MemoryLayout<RockParams>.stride, index: 2)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 60, instanceCount: l.n * l.n)
                }
                enc.setCullMode(.back)
            }
            // orbit line (TSR): the active vehicle's Kepler orbit around the round Earth, additive, depth-tested
            if !fs.orbitLine.isEmpty, let lp = orbitLinePipeline(samples: msaa) {
                let n = min(fs.orbitLine.count, 2048)            // vehicles + Moon orbit + Moon patches (GameEngine+Orbit)
                let len = MemoryLayout<Vec4>.stride * 2048
                if orbitLineBuffers.isEmpty {
                    orbitLineBuffers = makeFrameBuffers("orbit line", length: len, tried: &orbitLineBuffersTried)
                }
                if !orbitLineBuffers.isEmpty {
                    let ob = orbitLineBuffers[frameIndex % orbitLineBuffers.count]
                    fs.orbitLine.withUnsafeBytes { raw in
                        if let base = raw.baseAddress { ob.contents().copyMemory(from: base, byteCount: n * MemoryLayout<Vec4>.stride) }
                    }
                    enc.setRenderPipelineState(lp)
                    enc.setDepthStencilState(depthLine)
                    enc.setCullMode(.none)
                    enc.setVertexBuffer(ob, offset: 0, index: 0)
                    enc.setVertexBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                    enc.setFragmentBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                    // one strip per vehicle (TSR map: focused vehicle + the others)
                    let ranges: [Range<Int>] = fs.orbitLineRanges.isEmpty ? [0..<n] : fs.orbitLineRanges
                    for r in ranges where r.lowerBound < n {
                        let cnt = min(r.upperBound, n) - r.lowerBound
                        if cnt >= 2 { enc.drawPrimitives(type: .lineStrip, vertexStart: r.lowerBound, vertexCount: cnt) }
                    }
                }
            }
            // reentry heating ON the vehicle meshes (after every opaque draw, before the sky): additive, depth ≥
            if !fs.plasmas.isEmpty {
                let octaves: Int = max(1, min(3, q.plasmaSteps / 8))
                drawReentryHeat(enc, fs: fs, fu: &fu, samples: msaa, octaves: octaves)
            }
            if let sky = skyPipeline(samples: msaa) {
                enc.setRenderPipelineState(sky)
                enc.setDepthStencilState(depthSky)
                enc.setCullMode(.none)
                enc.setFragmentBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
            // the global cloud shell seen from high up (the volumetric clouds hand over to it above ~12 km)
            if outdoor && fs.earthCentre != nil && fs.cameraAltitude > 12_000, let cs = cloudShellPipeline(samples: msaa) {
                enc.setRenderPipelineState(cs)
                enc.setDepthStencilState(depthLine)
                enc.setCullMode(.none)
                enc.setFragmentBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                // the volumetric clouds' site cover and wind drift (Clouds.metal), so the shell shows the same cumulus
                let tmS = Float(fs.time.truncatingRemainder(dividingBy: 100_000))
                var shellP = Vec4(0.42, tmS * 9, tmS * 3, 0)
                enc.setFragmentBytes(&shellP, length: MemoryLayout<Vec4>.stride, index: 0)
                enc.setFragmentTexture(noiseBaseTex, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
            // the Moon wherever it passes in front of the planet (terrain, sea and cloud shell were drawn before the sky)
            if outdoor && fs.earthCentre != nil && fs.moonCentre != nil, let mo = moonOverPipeline(samples: msaa) {
                enc.setRenderPipelineState(mo)
                enc.setDepthStencilState(depthLine)
                enc.setCullMode(.none)
                enc.setFragmentBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
            // Pot's helmet glass and jetpack exhaust (blended, after the sky so the sky never paints over them)
            if !fs.potParts.isEmpty {
                drawPotBlended(enc, fs: fs, fu: &fu, samples: msaa)
            }
            // camera under water (D1): stepped blue fog over everything already drawn, sky included — only when the
            // per-pixel water pass (after this pass, below) is unavailable
            if underwaterPipeline == nil, var op = oceanFrame, op.misc.x > 0.5, let fp = oceanFogPipeline(samples: msaa) {
                enc.setRenderPipelineState(fp)
                enc.setDepthStencilState(depthLine)
                enc.setCullMode(.none)
                enc.setVertexBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                enc.setFragmentBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                enc.setFragmentBytes(&op, length: MemoryLayout<OceanParams>.stride, index: 3)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3, instanceCount: 4)
            }
            // manual-flight steering rings: over everything (no depth test), additive glow
            if !fs.steeringRings.isEmpty, let rp = ringPipeline(samples: msaa) {
                let maxPts = 2048
                let n = min(fs.steeringRings.count, maxPts) & ~1
                let len = MemoryLayout<Vec4>.stride * maxPts
                if ringBuffers.isEmpty {
                    ringBuffers = makeFrameBuffers("steering rings", length: len, tried: &ringBuffersTried)
                }
                if !ringBuffers.isEmpty && n >= 2 {
                    let rb = ringBuffers[frameIndex % ringBuffers.count]
                    fs.steeringRings.withUnsafeBytes { raw in
                        if let base = raw.baseAddress { rb.contents().copyMemory(from: base, byteCount: n * MemoryLayout<Vec4>.stride) }
                    }
                    enc.setRenderPipelineState(rp)
                    enc.setDepthStencilState(depthNone)
                    enc.setCullMode(.none)
                    enc.setVertexBuffer(rb, offset: 0, index: 0)
                    enc.setVertexBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                    ringUniforms.centre = fs.ringCentre
                    enc.setVertexBytes(&ringUniforms, length: MemoryLayout<RingUniforms>.stride, index: 2)
                    enc.setFragmentBytes(&ringUniforms, length: MemoryLayout<RingUniforms>.stride, index: 2)
                    enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: n / 2)
                }
            }
            enc.endEncoding()
        }

        // ---------- boot prints: deferred decals re-shading the ground under them (Shaders/Prints.metal) ----------
        if !fs.potPrints.isEmpty, let pso = printPipeline {
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = hdr
            rp.colorAttachments[0].loadAction = .load
            rp.colorAttachments[0].storeAction = .store
            if let enc = cb.makeRenderCommandEncoder(descriptor: rp) {
                let all = Array(fs.potPrints.prefix(180))
                enc.setRenderPipelineState(pso)
                enc.setFrontFacing(.counterClockwise)
                enc.setCullMode(.front)                    // back faces only: each pixel once, camera inside or not
                enc.setVertexBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                enc.setFragmentBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                enc.setFragmentTexture(depth, index: 0)
                enc.setFragmentTexture(shadowMap, index: 1)
                // in batches of 60 (setBytes stays under its 4 KB limit): boot prints plus the rocks' hollows and tracks
                var start = 0
                while start < all.count {
                    var prints = Array(all[start..<min(start + 60, all.count)])
                    let len = MemoryLayout<PrintInstance>.stride * prints.count
                    enc.setVertexBytes(&prints, length: len, index: 2)
                    enc.setFragmentBytes(&prints, length: len, index: 2)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 36, instanceCount: prints.count)
                    start += 60
                }
                enc.endEncoding()
            }
        }

        // ---------- under water: per-pixel absorption, glow and light shafts over the resolved image ----------
        if var op = oceanFrame, op.misc.x > 0.5, let wp = underwaterPipeline {
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = hdr
            rp.colorAttachments[0].loadAction = .load
            rp.colorAttachments[0].storeAction = .store
            if let enc = cb.makeRenderCommandEncoder(descriptor: rp) {
                enc.setFragmentBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                enc.setFragmentBytes(&op, length: MemoryLayout<OceanParams>.stride, index: 3)
                var helmet = fs.potHelmet
                enc.setFragmentBytes(&helmet, length: MemoryLayout<Vec4>.stride, index: 5)
                enc.setFragmentTexture(depth, index: 0)
                if let ap = underwaterAbsorbPipeline {             // per-colour absorption, then the scattered light
                    enc.setRenderPipelineState(ap)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                }
                enc.setRenderPipelineState(wp)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
            }
        }

        // ---------- SSAO ----------
        let useAO = q.ssao && aoTex != nil
        if useAO, let ao = aoTex, let pso = ssaoPipeline, let enc = cb.makeComputeCommandEncoder() {
            var p = SSAOParams(proj: proj, invProj: proj.inverse, p: Vec4(0.55, 0.85, Float(hdr.width), Float(hdr.height)))
            enc.setComputePipelineState(pso)
            enc.setTexture(depth, index: 0)
            enc.setTexture(ao, index: 1)
            enc.setBytes(&p, length: MemoryLayout<SSAOParams>.stride, index: 0)
            enc.dispatchThreads(MTLSize(width: ao.width, height: ao.height, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
            enc.endEncoding()
        }

        // ---------- volumetric clouds at real altitudes (half res, jittered march + reprojected temporal resolve) ----------
        var cloudOut: MTLTexture? = nil
        let cloudsVisible = fs.earthCentre == nil || fs.cameraAltitude < 25_000
        if outdoor && cloudsVisible && cloudTex.count == 1 && cloudHist.count == 2, let pso = cloudPipeline, let tpso = temporalPipeline {
            let raw = cloudTex[0]
            let tm = Float(fs.time.truncatingRemainder(dividingBy: 100_000))
            // x: fade with altitude (the cover itself comes from the planet's weather field, per ray, in the shader)
            let cloudCover: Float = fs.earthCentre != nil ? Float(1 - smoothstepd(12_000, 25_000, fs.cameraAltitude)) : 1
            // High: a finer march and a longer light march (towers are 3 km tall now; iPhone 15/16 class GPUs)
            let cSteps = q.name == "High" ? max(q.cloudSteps, 40) : q.cloudSteps
            let cLight = q.name == "High" ? max(q.cloudLightSteps, 4) : q.cloudLightSteps
            var cp = CloudParams(p: Vec4(cloudCover, tm, Float(cSteps), Float(cLight)),
                                 q: Vec4(0, tm * 9, tm * 3, 0))
            let rp = MTLRenderPassDescriptor()
            rp.colorAttachments[0].texture = raw
            rp.colorAttachments[0].loadAction = .dontCare
            rp.colorAttachments[0].storeAction = .store
            if let enc = cb.makeRenderCommandEncoder(descriptor: rp) {
                enc.setRenderPipelineState(pso)
                enc.setFragmentBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                enc.setFragmentBytes(&cp, length: MemoryLayout<CloudParams>.stride, index: 0)
                enc.setFragmentTexture(depth, index: 0)
                enc.setFragmentTexture(noiseBaseTex, index: 1)
                enc.setFragmentTexture(noiseDetailTex, index: 2)
                enc.setFragmentTexture(cloudHist[hiPrev], index: 3)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
            }
            // clouds are kilometres away: reproject at 3 km; 12 % of the new frame per frame (~8-frame average)
            var tpar = TemporalParams(prevViewProj: pvp, camDelta: Vec4(camDelta, 3000),
                                      p: Vec4(0.12, cloudHistoryValid ? 1 : 0, 1, 0))   // z: depth-aware (no halo round the tower, Pot, trees)
            if resolveTemporal(cb, fu: &fu, params: &tpar, current: raw, history: cloudHist[hiPrev], depth: depth, out: cloudHist[hi], pso: tpso) {
                cloudOut = cloudHist[hi]
                cloudHistoryValid = true
            }
        } else {
            cloudHistoryValid = false
        }

        // site collision shapes for the GPU, packed from the same surface list the CPU raycast uses
        var siteShapes = engine.impingement.gpuShapes()
        let siteLen = MemoryLayout<SIMD4<Float>>.stride * siteShapes.count

        // ---------- GPU particles: spawn this frame's queue into the ring, integrate + collide ----------
        let pcap = min(engine.particles.capacity, QualityLevel.maxParticles)
        var psim = fs.particleSim
        psim.imp.w = frameDt
        psim.counts.x = Float(pcap)
        let nSpawn = min(engine.particles.spawnCount, ParticleSystem.maxSpawnsPerFrame)
        psim.counts.y = Float(nSpawn)
        if let state = particleState, !spawnBuffers.isEmpty, let spawnP = particleSpawnPipeline, let updP = particleUpdatePipeline,
           let enc = cb.makeComputeCommandEncoder() {
            let sbuf = spawnBuffers[frameIndex % spawnBuffers.count]
            if nSpawn > 0 {
                engine.particles.spawns.withUnsafeBytes { raw in
                    if let base = raw.baseAddress { sbuf.contents().copyMemory(from: base, byteCount: nSpawn * MemoryLayout<ParticleSpawn>.stride) }
                }
                enc.setComputePipelineState(spawnP)
                enc.setBuffer(state, offset: 0, index: 0)
                enc.setBuffer(sbuf, offset: 0, index: 1)
                enc.setBytes(&psim, length: MemoryLayout<ParticleSimUniforms>.stride, index: 2)
                enc.dispatchThreads(MTLSize(width: nSpawn, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
            }
            enc.setComputePipelineState(updP)
            enc.setBuffer(state, offset: 0, index: 0)
            enc.setBytes(&psim, length: MemoryLayout<ParticleSimUniforms>.stride, index: 2)
            enc.setBytes(&siteShapes, length: siteLen, index: 3)
            enc.dispatchThreads(MTLSize(width: pcap, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))
            enc.endEncoding()
        }
        engine.particles.consumeSpawns()

        // ---------- half-res translucent layer: plume (jet + ground interaction), particles ----------
        let tp = MTLRenderPassDescriptor()
        tp.colorAttachments[0].texture = trans
        tp.colorAttachments[0].loadAction = .clear
        tp.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        tp.colorAttachments[0].storeAction = .store
        tp.colorAttachments[1].texture = distort
        tp.colorAttachments[1].loadAction = .clear
        tp.colorAttachments[1].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        tp.colorAttachments[1].storeAction = .store
        if let enc = cb.makeRenderCommandEncoder(descriptor: tp) {
            enc.setDepthStencilState(depthNone)
            enc.setFrontFacing(.counterClockwise)
            if anyPlume, let pso = plumePipeline {
                let jetPso: MTLRenderPipelineState = plumeJetPipeline ?? pso
                enc.setRenderPipelineState(jetPso)
                enc.setCullMode(.front)
                enc.setVertexBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                enc.setFragmentBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                enc.setFragmentTexture(depth, index: 0)
                enc.setFragmentTexture(noiseBaseTex, index: 1)
                enc.setFragmentTexture(noiseDetailTex, index: 2)
                enc.setFragmentBytes(&siteShapes, length: siteLen, index: 3)
                // every jet is the test-stand plume: same uniforms function, the stand's own step count per jet
                // (no cluster step scaling), one instanced draw (≤ 10 × 224 B < 4 KB setBytes); max blending above
                // makes the instanced draw identical to drawing each stand plume alone
                // setBytes takes ≤ 4 KB: 18 × 224 B (the strongest jets first when a big cluster has more)
                let maxJets: Int = 4096 / MemoryLayout<PlumeUniforms>.stride
                var live = plumeInsts.filter { $0.plume.active > 0.01 || $0.plume.flash > 0.01 }
                if live.count > maxJets { live = Array(live.sorted { $0.plume.brightness > $1.plume.brightness }.prefix(maxJets)) }
                let jetSteps: Int = q.plumeSteps
                var jets = live.map { plumeUniforms(fs, $0, mode: 0, steps: jetSteps) }
                enc.setVertexBytes(&jets, length: MemoryLayout<PlumeUniforms>.stride * jets.count, index: 2)
                enc.setFragmentBytes(&jets, length: MemoryLayout<PlumeUniforms>.stride * jets.count, index: 2)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 36, instanceCount: jets.count)
                if pl.groundFactor > 0.02 {
                    enc.setRenderPipelineState(pso)        // ground interaction composites OVER the jets (as before)
                    var gr = [plumeUniforms(fs, groundInst, mode: 1, steps: q.groundSteps)]
                    enc.setVertexBytes(&gr, length: MemoryLayout<PlumeUniforms>.stride, index: 2)
                    enc.setFragmentBytes(&gr, length: MemoryLayout<PlumeUniforms>.stride, index: 2)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 36, instanceCount: 1)
                }
            }
            // reentry plasma around each glowing body (after the jets: composites OVER them, before particles)
            if !fs.plasmas.isEmpty, let pso = plasmaPipeline {
                enc.setRenderPipelineState(pso)
                enc.setCullMode(.front)
                enc.setVertexBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                enc.setFragmentBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                enc.setFragmentTexture(depth, index: 0)
                enc.setFragmentTexture(noiseBaseTex, index: 1)
                let octaves: Int = max(1, min(3, q.plasmaSteps / 8))
                let shocked: [PlasmaInstance] = fs.plasmas.filter { $0.strength > 0.005 }
                var pls: [PlasmaUniforms] = shocked.prefix(6).map { plasmaUniforms(fs, $0, octaves: octaves) }
                if !pls.isEmpty {
                    let plsLen: Int = MemoryLayout<PlasmaUniforms>.stride * pls.count
                    enc.setVertexBytes(&pls, length: plsLen, index: 2)
                    enc.setFragmentBytes(&pls, length: plsLen, index: 2)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 36, instanceCount: pls.count)
                }
            }
            // plasma trails (ionised wakes) streaming behind the bodies: one triangle strip each
            if !fs.trails.isEmpty, let tpso = trailPipeline {
                drawPlasmaTrails(enc, fs: fs, fu: &fu, pso: tpso, budget: q.trailPoints, octaves: max(1, min(3, q.plasmaSteps / 8)))
            }
            if let state = particleState, let pso = particlePipeline, pcap > 0 {
                enc.setRenderPipelineState(pso)
                enc.setCullMode(.none)
                enc.setVertexBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                enc.setFragmentBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                enc.setVertexBuffer(state, offset: 0, index: 2)
                enc.setVertexBytes(&psim, length: MemoryLayout<ParticleSimUniforms>.stride, index: 3)
                enc.setFragmentTexture(depth, index: 0)
                enc.setFragmentTexture(noiseBaseTex, index: 1)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: pcap)
            }
            // crash effects: ground effects, then the sorted sprites (over the particles)
            if !fs.crashDecals.isEmpty || !fs.crashSprites.isEmpty {
                drawCrashFX(enc, fs: fs, fu: &fu)
            }
            enc.endEncoding()
        }

        // ---------- temporal resolve of the translucent layer (reprojected at the plume's distance) ----------
        var transOut: MTLTexture = trans
        if transHist.count == 2, let tpso = temporalPipeline {
            let L = Float(pl.length)
            let zImp = pl.groundFactor > 0.02 ? Float(pl.impingementDistance) : L
            let mid = fs.plumeExit + fs.plumeAxis * (0.35 * min(L, zImp + 1))
            var dist = anyPlume ? max(simd_length(mid), 2) : max(simd_length(fs.plumeExit), 5)
            if !anyPlume, let cd = fs.crashFocusDistance { dist = max(cd, 5) }   // a crash is what the layer shows
            // the sheath flickers: keep 40 % of the new frame (the shock core is not in this layer), clipped to its neighbourhood (no smear)
            // thin-air plume: smooth glow, so lean a little more on history to average the jittered march
            let ratioRep = pl.exitPressure / max(pl.ambientPressure, 1e-3)
            let softRep = Float(max(smoothstepd(0.15, 2.0, log10(max(ratioRep, 1))), pl.vacuumness))
            var tpar = TemporalParams(prevViewProj: pvp, camDelta: Vec4(camDelta, dist),
                                      p: Vec4(0.40 - 0.12 * softRep, transHistoryValid ? 1 : 0, 0, 0))
            if resolveTemporal(cb, fu: &fu, params: &tpar, current: trans, history: transHist[hiPrev], depth: depth, out: transHist[hi], pso: tpso) {
                transOut = transHist[hi]
                transHistoryValid = true
            }
        }
        var ups = UpsampleParams(p: Vec4(proj.columns.2.z, proj.columns.3.z, Float(hdr.width) / Float(max(trans.width, 1)), 0))

        // ---------- full-res: AO multiply, then the upsampled translucent layer over the HDR image ----------
        let up = MTLRenderPassDescriptor()
        up.colorAttachments[0].texture = hdr
        up.colorAttachments[0].loadAction = .load
        up.colorAttachments[0].storeAction = .store
        if let enc = cb.makeRenderCommandEncoder(descriptor: up) {
            enc.setDepthStencilState(depthNone)
            enc.setCullMode(.none)
            if useAO, let ao = aoTex, let pso = aoApplyPipeline {
                enc.setRenderPipelineState(pso)
                enc.setFragmentTexture(ao, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
            if let pso = transCompositePipeline, let ct = cloudOut {
                enc.setRenderPipelineState(pso)
                enc.setFragmentTexture(ct, index: 0)
                enc.setFragmentTexture(depth, index: 1)
                enc.setFragmentBytes(&ups, length: MemoryLayout<UpsampleParams>.stride, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
            if let pso = transCompositePipeline {
                enc.setRenderPipelineState(pso)
                enc.setFragmentTexture(transOut, index: 0)
                enc.setFragmentTexture(depth, index: 1)
                enc.setFragmentBytes(&ups, length: MemoryLayout<UpsampleParams>.stride, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            }
            // crisp shock core + Mach-diamond train at FULL resolution (skips the half-res march, upsample and
            // temporal resolve); additive, so it can go after the translucent layer
            if anyPlume, let pso = plumeCorePipeline {
                var cores = plumeInsts.filter { $0.plume.active > 0.01 }
                    .map { plumeUniforms(fs, $0, mode: 2, steps: q.coreSteps) }
                    .filter { $0.boundsMax.w > 0.2 && $0.bell.w > 0.001 && $0.shape.z > 0.001 }
                if cores.count > 4096 / MemoryLayout<PlumeUniforms>.stride {
                    cores = Array(cores.prefix(4096 / MemoryLayout<PlumeUniforms>.stride))
                }
                if !cores.isEmpty {
                    enc.setRenderPipelineState(pso)
                    enc.setCullMode(.front)
                    enc.setVertexBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                    enc.setFragmentBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                    enc.setVertexBytes(&cores, length: MemoryLayout<PlumeUniforms>.stride * cores.count, index: 2)
                    enc.setFragmentBytes(&cores, length: MemoryLayout<PlumeUniforms>.stride * cores.count, index: 2)
                    enc.setFragmentTexture(depth, index: 0)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 36, instanceCount: cores.count)
                }
            }
            enc.endEncoding()
        }

        // ---------- auto exposure (metered from the HDR image; read back next frame) ----------
        let measured = max(lumBuffer.contents().load(as: Float.self), 1e-4)
        // the eye adapts further at night (moonlit ground, stars); the close-up of the Sun stays fixed
        let maxExp: Float = fs.outdoor ? 2.2 + 4.8 * Float(fs.night) : 2.2
        var targetExp = clampf((fs.outdoor ? 0.19 : 0.16) / measured, 0.04, maxExp)
        if fu.space.y > 0.5 { targetExp = 2.0 }
        let k: Float = targetExp < exposure ? 0.08 : 0.03
        exposure += (targetExp - exposure) * k
        if let pso = lumPipeline, let enc = cb.makeComputeCommandEncoder() {
            enc.setComputePipelineState(pso)
            enc.setTexture(hdr, index: 0)
            enc.setBuffer(lumBuffer, offset: 0, index: 0)
            enc.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))
            enc.endEncoding()
        }

        // ---------- bloom ----------
        if !bloomDown.isEmpty, let down = bloomDownPipeline, let up = bloomUpPipeline, let enc = cb.makeComputeCommandEncoder() {
            enc.setComputePipelineState(down)
            var src: MTLTexture = hdr
            for (i, dst) in bloomDown.enumerated() {
                var p = Vec4(1.0, 0.5, i == 0 ? 1 : 0, exposure)
                enc.setTexture(src, index: 0)
                enc.setTexture(dst, index: 1)
                enc.setBytes(&p, length: MemoryLayout<Vec4>.stride, index: 0)
                enc.dispatchThreads(MTLSize(width: dst.width, height: dst.height, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
                src = dst
            }
            enc.setComputePipelineState(up)
            var low: MTLTexture = bloomDown[bloomDown.count - 1]
            for i in stride(from: bloomUp.count - 1, through: 0, by: -1) {
                var p = Vec4(1.0, 0, 0, 0)
                enc.setTexture(low, index: 0)
                enc.setTexture(bloomDown[i], index: 1)
                enc.setTexture(bloomUp[i], index: 2)
                enc.setBytes(&p, length: MemoryLayout<Vec4>.stride, index: 0)
                enc.dispatchThreads(MTLSize(width: bloomUp[i].width, height: bloomUp[i].height, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
                low = bloomUp[i]
            }
            enc.endEncoding()
        }
        let bloomTex: MTLTexture? = bloomUp.first ?? bloomDown.first

        // ---------- composite (→ LDR → FXAA, or straight to the drawable when FXAA is off) ----------
        let toon: Float = GameSettings.cartoony ? 1 : 0
        var cpar = CompositeParams(p: Vec4(exposure, 0.9, Float(fs.time.truncatingRemainder(dividingBy: 1000)), 1.0),
                                   q: Vec4(Float(max(bloomDown.count, 1)) * 0.5, toon > 0 ? 0.18 : 0.35, q.fxaa ? 1 : 0, 0.75))
        // cartoony: ink outlines round everything solid (from the scene depth) and a brighter colour grade
        cpar.s = Vec4(toon, outdoor ? 0.8 : 0.65, 0.12, fu.proj.columns.3.z)     // w: near plane (depth → metres)
        // sun flare: project the sun DIRECTION (w = 0, a point at infinity); off when behind the camera or well off-screen
        let sunClip = fu.viewProj * Vec4(fu.sunDir.x, fu.sunDir.y, fu.sunDir.z, 0)
        var sunUp = fu.sunDir.y > -0.01
        if fs.earthCentre != nil {
            let h = Double(max(fu.earthUp.w, 0))
            let R = OrbitFrames.earthRadius
            let muH = -(h * (2 * R + h)).squareRoot() / (R + h)
            sunUp = Double(fu.sunDir.x * fu.earthUp.x + fu.sunDir.y * fu.earthUp.y + fu.sunDir.z * fu.earthUp.z) > muH + 0.004
        }
        if outdoor, sunUp, fu.space.y < 0.5, sunClip.w > 1e-4 {
            let ndc = SIMD2<Float>(sunClip.x, sunClip.y) / sunClip.w
            if abs(ndc.x) < 1.1, abs(ndc.y) < 1.1 {
                // flare strength in HDR radiance units: the composite multiplies by exposure, so a dark-adapted
                // (high exposure) view flares more, a bright daytime one less
                cpar.r = Vec4(ndc.x * 0.5 + 0.5, 0.5 - ndc.y * 0.5, 1.6, aspect)
            }
        }
        // FXAA needs both the LDR composite and the FXAA pass; without either, composite straight to the drawable
        // MetalFX: composite at render resolution, upscale to the drawable size, present through the (disabled) FXAA pass
        let useMetalFX = spatialScaler != nil && ldrLow != nil && compositePipeline != nil && fxaaPipeline != nil
        let useFXAA = !useMetalFX && (q.fxaa || isSimulator) && compositePipeline != nil && fxaaPipeline != nil
        if useMetalFX || useFXAA {
            let cp = MTLRenderPassDescriptor()
            cp.colorAttachments[0].texture = useMetalFX ? ldrLow : ldr
            cp.colorAttachments[0].loadAction = .dontCare
            cp.colorAttachments[0].storeAction = .store
            if let pso = compositePipeline, let enc = cb.makeRenderCommandEncoder(descriptor: cp) {
                enc.setRenderPipelineState(pso)
                enc.setFragmentTexture(hdr, index: 0)
                enc.setFragmentTexture(bloomTex, index: 1)
                enc.setFragmentTexture(distort, index: 2)
                enc.setFragmentTexture(depth, index: 3)               // cartoony ink outlines
                enc.setFragmentBytes(&cpar, length: MemoryLayout<CompositeParams>.stride, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
            }
            #if !targetEnvironment(simulator)
            if useMetalFX { spatialScaler?.encode(commandBuffer: cb) }
            #endif
        }
        if let rpd = view.currentRenderPassDescriptor, let drawable = view.currentDrawable {
            rpd.colorAttachments[0].loadAction = .dontCare
            rpd.colorAttachments[0].storeAction = .store
            if let enc = cb.makeRenderCommandEncoder(descriptor: rpd) {
                if (useFXAA || useMetalFX), let pso = fxaaPipeline {
                    var p = Vec4(useMetalFX ? 0 : 1, 0, 0, 0)               // x = FXAA on (0: plain copy of the upscaled image)
                    enc.setRenderPipelineState(pso)
                    enc.setFragmentTexture(ldr, index: 0)
                    enc.setFragmentBytes(&p, length: MemoryLayout<Vec4>.stride, index: 0)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                } else if let pso = compositeDrawablePipeline {
                    enc.setRenderPipelineState(pso)
                    enc.setFragmentTexture(hdr, index: 0)
                    enc.setFragmentTexture(bloomTex, index: 1)
                    enc.setFragmentTexture(distort, index: 2)
                    enc.setFragmentTexture(depth, index: 3)
                    enc.setFragmentBytes(&cpar, length: MemoryLayout<CompositeParams>.stride, index: 0)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                }
                enc.endEncoding()
            }
            cb.present(drawable)
        }
        cb.commit()
        frameIndex += 1
    }
}
