import Metal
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
    static let sunDirection = simd_normalize(Vec3(0.45, 0.62, 0.65))
    /// Apparent solar radius: 0.53 deg diameter.
    static let sunAngularRadius: Float = 0.53 * 0.5 * .pi / 180
    let device: MTLDevice
    let queue: MTLCommandQueue
    let engine: GameEngine
    private let library: MTLLibrary

    static let hdrFormat = MTLPixelFormat.rgba16Float
    static let depthFormat = MTLPixelFormat.depth32Float
    static let distortFormat = MTLPixelFormat.r16Float

    // pipelines
    private var pbrPipelines: [Int: MTLRenderPipelineState?] = [:]
    private var skyPipelines: [Int: MTLRenderPipelineState?] = [:]
    private var grassPipelines: [Int: MTLRenderPipelineState?] = [:]
    private var treePipelines: [Int: MTLRenderPipelineState?] = [:]
    private var treeImpostorPipelines: [Int: MTLRenderPipelineState?] = [:]
    private var treeMesh: GPUMesh?
    private var shadowPipeline: MTLRenderPipelineState?
    private var aoApplyPipeline: MTLRenderPipelineState?
    private var plumePipeline: MTLRenderPipelineState?
    private var plumeCorePipeline: MTLRenderPipelineState?   // full-res shock core + Mach diamonds (additive)
    /// The jets themselves (mode 0): same shader as plumePipeline, but MAX blending into the cleared half-res
    /// layer. One plume (test stand) = identical to before (max(0, src) = src); a cluster (TSR, up to 10 jets)
    /// shows each engine exactly as the stand draws it instead of summing overlapping jets into a white blob.
    private var plumeJetPipeline: MTLRenderPipelineState?
    private var plasmaPipeline: MTLRenderPipelineState?      // reentry bow shock (half res, premultiplied OVER)
    private var trailPipeline: MTLRenderPipelineState?       // reentry plasma trail ribbons (half res, premultiplied OVER)
    private var heatPipelines: [Int: MTLRenderPipelineState?] = [:]   // reentry glow on the hull meshes (additive, per MSAA count)
    private var trailBuffers: [MTLBuffer] = []
    private static let trailMaxTrails = 6
    private static let trailMaxPoints = 256
    private var particlePipeline: MTLRenderPipelineState?
    private var compositePipeline: MTLRenderPipelineState?
    private var compositeDrawablePipeline: MTLRenderPipelineState?
    private var transCompositePipeline: MTLRenderPipelineState?
    private var cloudPipeline: MTLRenderPipelineState?
    private var particleSpawnPipeline: MTLComputePipelineState?
    private var particleUpdatePipeline: MTLComputePipelineState?
    private var natureGroundPipeline: MTLComputePipelineState?
    private var natureGroundBuffer: MTLBuffer?
    /// Nature ground lattice: 72 × 72 nodes, 32 m apart (2.3 km, covers the largest tree impostor grid).
    static let natureNodes = 72
    static let natureSpacing: Float = 32
    private var noiseBasePipeline: MTLComputePipelineState?
    private var noiseDetailPipeline: MTLComputePipelineState?
    private var materialDetailPipeline: MTLComputePipelineState?
    private var fxaaPipeline: MTLRenderPipelineState?
    private var envGenPipeline: MTLComputePipelineState?
    private var envPrefilterPipeline: MTLComputePipelineState?
    private var ssaoPipeline: MTLComputePipelineState?
    private var lumPipeline: MTLComputePipelineState?
    private var bloomDownPipeline: MTLComputePipelineState?
    private var bloomUpPipeline: MTLComputePipelineState?
    private var depthWrite: MTLDepthStencilState?        // main pass, reversed-Z (greater)
    private var depthShadow: MTLDepthStencilState?       // shadow map, conventional orthographic depth (less)
    private var depthSky: MTLDepthStencilState?
    private var depthLine: MTLDepthStencilState?         // orbit line: tested, not written
    private var orbitLinePipelines: [Int: MTLRenderPipelineState?] = [:]
    private var orbitLineBuffers: [MTLBuffer] = []
    private var ringPipelines: [Int: MTLRenderPipelineState?] = [:]
    private var ringBuffers: [MTLBuffer] = []
    private var ringUniforms = RingUniforms.fromTokens()
    private var depthNone: MTLDepthStencilState?
    private let vertexDescriptor: MTLVertexDescriptor

    // scene meshes
    private var hangarMeshes: [GPUMesh] = []
    private var siteMeshes: [GPUMesh] = []
    private var f9PadMeshes: [GPUMesh] = []                  // TSR launch pad (pad frame, drawn at F9PadSite.center)
    private var terrain: PlanetTerrain?                       // whole-world terrain (TSR only), replaces the flat .field planes
    private var terrainPipelines: [Int: MTLRenderPipelineState?] = [:]
    private var ocean: PlanetOcean?                           // ocean surface (TSR only): wet terrain patches at sea level + near wave grid
    private var oceanPatchPipelines: [Int: MTLRenderPipelineState?] = [:]
    private var oceanGridPipelines: [Int: MTLRenderPipelineState?] = [:]
    private var oceanFogPipelines: [Int: MTLRenderPipelineState?] = [:]
    private var f9ComponentMeshes: [([GPUMesh], Bool)] = []  // per F9Model.all component: (meshes, double-sided)
    private var lastEnvOutdoor = true
    private var engineMeshes: [(GPUMesh, Bool, Bool)] = []    // (mesh, gimballed, interior liner: drawn double-sided)
    private var unitCylinder: GPUMesh?
    private var tv1Meshes: [(GPUMesh, Bool, Bool)] = []    // (mesh, double-sided, frosted tank)
    private var tv1SkirtMesh: GPUMesh?
    private var tv1SkirtBase: [Vertex] = []
    private var tv1LastDent: Float = 0
    // BUILDER: procedural part meshes by CraftMesh.key (built on demand), the Mega Bay pieces, the weld ring
    private var craftMeshes: [String: [(GPUMesh, Bool)]] = [:]     // (mesh, double-sided)
    private var craftMeshLastUse: [String: Int] = [:]
    private var bayGround: [GPUMesh] = []
    private var bayWallsIn: [GPUMesh] = []
    private var bayWallsOut: [GPUMesh] = []
    private var bayDoors: [GPUMesh] = []
    private var bayTopIn: [GPUMesh] = []
    private var bayTopOut: [GPUMesh] = []
    private var bayPlatform: [GPUMesh] = []
    private var weldRing: GPUMesh?

    // targets
    private var hdrMSAA: MTLTexture?
    private var hdr: MTLTexture?
    private var depthMSAA: MTLTexture?
    private var depth: MTLTexture?
    private var distort: MTLTexture?          // half-res heat-haze channel
    private var trans: MTLTexture?            // half-res premultiplied plume + particles
    private var cloudTex: [MTLTexture] = []   // half-res volumetric clouds: [0] this frame's march
    private var cloudHist: [MTLTexture] = []  // resolved clouds, ping-pong (temporal history)
    private var transHist: [MTLTexture] = []  // resolved plume + particles, ping-pong
    private var histIndex = 0
    private var cloudHistoryValid = false
    private var transHistoryValid = false
    private var prevViewProj = matrix_identity_float4x4
    private var prevCamWorld = SIMD3<Double>(0, 0, 0)
    private var temporalPipeline: MTLRenderPipelineState?
    /// Screen scale of the drawable (px per pt), set by the view.
    var drawableScale: Float = 2
    private var noiseBaseTex: MTLTexture?
    private var noiseDetailTex: MTLTexture?
    private var noiseReady = false
    private var materialDetailTex: MTLTexture?       // 512² tileable procedural PBR detail map (mipmapped)
    private var aoTex: MTLTexture?
    private var ldr: MTLTexture?
    private var bloomDown: [MTLTexture] = []
    private var bloomUp: [MTLTexture] = []
    private var shadowMap: MTLTexture?
    private var envBase: MTLTexture?
    private var envSpec: MTLTexture?
    private var envSpecViews: [MTLTexture] = []
    private let envSize = 128
    private let envMips = 6
    private var targetSize = CGSize.zero
    private var builtQuality = -1
    private var lastEnvAltitude: Double = -1
    private var lastEnvVacuum = false

    // frame pacing / buffers
    private let inFlight = DispatchSemaphore(value: 3)
    private var particleState: MTLBuffer?
    private var spawnBuffers: [MTLBuffer] = []
    private var lastDrawTime: CFTimeInterval = 0
    private var shadowKey = SIMD4<Float>(-1, -1, -1, -1)
    private var shadowValid = false
    private var thermalCap = 2
    private var thermalCheck = 0
    private var frameIndex = 0
    private let lumBuffer: MTLBuffer

    // quality / exposure
    private(set) var quality = 2
    private var gpuTimes: [Double] = []
    private var lastQualityChange: CFTimeInterval = 0
    private var goodSince: CFTimeInterval = 0
    private var exposure: Float = 0.5
    private let isSimulator: Bool
    private let lock = NSLock()
    private var gpuTimeLatest: Double = 0
    private var frameMsAvg: Double = 16.7

    /// Optional features switched off because a resource failed to build (logged once each). Read on the main
    /// thread only (setup / draw).
    private(set) var disabledFeatures: Set<String> = []
    private var loggedFailures: Set<String> = []
    // lazily allocated triple buffers: one attempt each (a failed allocation is not retried every frame)
    private var orbitLineBuffersTried = false
    private var ringBuffersTried = false
    private var trailBuffersTried = false
    /// MSAA sample count of the current HDR / depth targets (rebuildTargets); pipelines are picked to match it.
    private var builtMSAA = 1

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
    }

    // MARK: failure bookkeeping (setup / lazy creation only, never per frame once a result is cached)

    /// Log a resource failure once per key.
    private func logOnce(_ key: String, _ message: String) {
        guard !loggedFailures.contains(key) else { return }
        loggedFailures.insert(key)
        print("[Renderer] \(message)")
    }

    /// Switch an optional feature off (its draw is skipped because its resource is nil) and log it once.
    private func disable(_ feature: String, _ why: String) {
        disabledFeatures.insert(feature)
        logOnce("feature." + feature, "feature '\(feature)' disabled: \(why)")
    }

    /// Exactly `count` shared buffers of `length`, or [] (and the feature disabled) — attempted once per feature.
    private func makeFrameBuffers(_ feature: String, length: Int, count: Int = 3, tried: inout Bool) -> [MTLBuffer] {
        guard !tried else { return [] }
        tried = true
        var out: [MTLBuffer] = []
        for _ in 0..<count {
            guard let b = device.makeBuffer(length: length, options: .storageModeShared) else {
                disable(feature, "buffer allocation (\(length) B) failed")
                return []
            }
            out.append(b)
        }
        return out
    }

    // MARK: setup

    private func fn(_ name: String) -> MTLFunction? { library.makeFunction(name: name) }

    private func makeRender(_ v: String, _ f: String?, colors: [MTLPixelFormat], depth: MTLPixelFormat, samples: Int = 1,
                            vertexDesc: Bool = false, configure: ((MTLRenderPipelineDescriptor) -> Void)? = nil) -> MTLRenderPipelineState? {
        let d = MTLRenderPipelineDescriptor()
        guard let vf = fn(v) else {
            logOnce("fn." + v, "shader function \(v) missing: pipeline \(v)/\(f ?? "-") skipped")
            return nil
        }
        d.vertexFunction = vf
        if let f = f {
            guard let ff = fn(f) else {
                logOnce("fn." + f, "shader function \(f) missing: pipeline \(v)/\(f) skipped")
                return nil
            }
            d.fragmentFunction = ff
        }
        for (i, c) in colors.enumerated() { d.colorAttachments[i].pixelFormat = c }
        d.depthAttachmentPixelFormat = depth
        d.rasterSampleCount = samples
        if vertexDesc { d.vertexDescriptor = vertexDescriptor }
        configure?(d)
        do { return try device.makeRenderPipelineState(descriptor: d) } catch {
            logOnce("pso.\(v)/\(f ?? "-")/\(samples)", "pipeline \(v)/\(f ?? "-") ×\(samples) failed: \(error)")
            return nil
        }
    }

    private func makeNoiseTextures() {
        let b = MTLTextureDescriptor()
        b.textureType = .type3D
        b.pixelFormat = .rg16Float
        b.width = 64; b.height = 64; b.depth = 64
        b.usage = [.shaderRead, .shaderWrite]
        b.storageMode = .private
        noiseBaseTex = device.makeTexture(descriptor: b)
        let d = MTLTextureDescriptor()
        d.textureType = .type3D
        d.pixelFormat = .r16Float
        d.width = 32; d.height = 32; d.depth = 32
        d.usage = [.shaderRead, .shaderWrite]
        d.storageMode = .private
        noiseDetailTex = device.makeTexture(descriptor: d)
        let m = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: 512, height: 512, mipmapped: true)
        m.usage = [.shaderRead, .shaderWrite]
        m.storageMode = .private
        materialDetailTex = device.makeTexture(descriptor: m)
        if noiseBaseTex == nil || noiseDetailTex == nil { disable("volumetric noise", "3-D noise texture allocation failed") }
        if materialDetailTex == nil { disable("material detail", "detail texture allocation failed") }
    }

    /// Generates the tileable 3D noise once (first frame).
    private func ensureNoise(_ cb: MTLCommandBuffer) {
        guard !noiseReady, let bt = noiseBaseTex, let dt = noiseDetailTex,
              let bp = noiseBasePipeline, let dp = noiseDetailPipeline, let enc = cb.makeComputeCommandEncoder() else { return }
        enc.setComputePipelineState(bp)
        enc.setTexture(bt, index: 0)
        enc.dispatchThreads(MTLSize(width: 64, height: 64, depth: 64), threadsPerThreadgroup: MTLSize(width: 4, height: 4, depth: 4))
        enc.setComputePipelineState(dp)
        enc.setTexture(dt, index: 0)
        enc.dispatchThreads(MTLSize(width: 32, height: 32, depth: 32), threadsPerThreadgroup: MTLSize(width: 4, height: 4, depth: 4))
        if let mp = materialDetailPipeline, let mt = materialDetailTex {
            enc.setComputePipelineState(mp)
            enc.setTexture(mt, index: 0)
            enc.dispatchThreads(MTLSize(width: mt.width, height: mt.height, depth: 1), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
        }
        enc.endEncoding()
        if let mt = materialDetailTex, let blit = cb.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: mt)
            blit.endEncoding()
        }
        noiseReady = true
    }

    private func makeCompute(_ name: String) -> MTLComputePipelineState? {
        guard let f = fn(name) else {
            logOnce("fn." + name, "compute function \(name) missing: kernel skipped")
            return nil
        }
        do { return try device.makeComputePipelineState(function: f) } catch {
            logOnce("cpso." + name, "compute pipeline \(name) failed: \(error)")
            return nil
        }
    }

    private func pbrPipeline(samples: Int) -> MTLRenderPipelineState? {
        if let p = pbrPipelines[samples] { return p }
        let p = makeRender("pbrVertex", "pbrFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples, vertexDesc: true)
        pbrPipelines[samples] = p
        return p
    }

    /// Reentry heating on the vehicle's own meshes (ReentryHeat.metal): same vertex layout as the PBR pass, additive
    /// HDR (rgb only), depth-tested ≥ against the opaque pass (depthLine), no depth write.
    private func heatPipeline(samples: Int) -> MTLRenderPipelineState? {
        if let p = heatPipelines[samples] { return p }
        let p = makeRender("heatVertex", "heatFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples,
                           vertexDesc: true) { d in
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
            c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .one
            c.sourceAlphaBlendFactor = .zero; c.destinationAlphaBlendFactor = .one
        }
        heatPipelines[samples] = p
        return p
    }

    private func grassPipeline(samples: Int) -> MTLRenderPipelineState? {
        if let p = grassPipelines[samples] { return p }
        let p = makeRender("grassVertex", "grassFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples)
        grassPipelines[samples] = p
        return p
    }

    private func treePipeline(samples: Int) -> MTLRenderPipelineState? {
        if let p = treePipelines[samples] { return p }
        let p = makeRender("treeVertex", "treeFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples, vertexDesc: true)
        treePipelines[samples] = p
        return p
    }

    private func treeImpostorPipeline(samples: Int) -> MTLRenderPipelineState? {
        if let p = treeImpostorPipelines[samples] { return p }
        let p = makeRender("treeImpostorVertex", "treeImpostorFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples) { d in
            d.isAlphaToCoverageEnabled = samples > 1          // soft silhouette edge with MSAA, no sorting needed
        }
        treeImpostorPipelines[samples] = p
        return p
    }

    private func orbitLinePipeline(samples: Int) -> MTLRenderPipelineState? {
        if let p = orbitLinePipelines[samples] { return p }
        let p = makeRender("orbitLineVertex", "orbitLineFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples) { d in
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
            c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .one
            c.sourceAlphaBlendFactor = .zero; c.destinationAlphaBlendFactor = .one
        }
        orbitLinePipelines[samples] = p
        return p
    }

    /// Steering rings (SteeringRings.metal): additive glowing lines, no depth test, drawn last in the main pass.
    private func ringPipeline(samples: Int) -> MTLRenderPipelineState? {
        if let p = ringPipelines[samples] { return p }
        let p = makeRender("steeringRingVertex", "steeringRingFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples) { d in
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
            // premultiplied alpha: thin translucent lines (Juno), not additive glow
            c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.sourceAlphaBlendFactor = .zero; c.destinationAlphaBlendFactor = .one
        }
        ringPipelines[samples] = p
        return p
    }

    private func terrainPipeline(samples: Int) -> MTLRenderPipelineState? {
        if let p = terrainPipelines[samples] { return p }
        let p = makeRender("terrainVertex", "terrainFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples)
        terrainPipelines[samples] = p
        return p
    }

    /// Ocean surface pipelines: premultiplied-alpha blend over the seafloor (src one, dst 1 − src alpha), depth .greater + write.
    private func oceanPipeline(grid: Bool, samples: Int) -> MTLRenderPipelineState? {
        if let p = (grid ? oceanGridPipelines : oceanPatchPipelines)[samples] { return p }
        let p = makeRender(grid ? "oceanGridVertex" : "oceanPatchVertex", "oceanFragment", colors: [Renderer.hdrFormat],
                           depth: Renderer.depthFormat, samples: samples) { d in
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add
            c.alphaBlendOperation = .add
            c.sourceRGBBlendFactor = .one
            c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.sourceAlphaBlendFactor = .one
            c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        if grid { oceanGridPipelines[samples] = p } else { oceanPatchPipelines[samples] = p }
        return p
    }

    /// Under-water fog layers (Ocean.metal oceanFogVertex/Fragment): premultiplied-alpha blend, drawn with depthLine.
    private func oceanFogPipeline(samples: Int) -> MTLRenderPipelineState? {
        if let p = oceanFogPipelines[samples] { return p }
        let p = makeRender("oceanFogVertex", "oceanFogFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples) { d in
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.sourceRGBBlendFactor = .one
            c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.sourceAlphaBlendFactor = .one
            c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        }
        oceanFogPipelines[samples] = p
        return p
    }

    private func skyPipeline(samples: Int) -> MTLRenderPipelineState? {
        if let p = skyPipelines[samples] { return p }
        let p = makeRender("skyVertex", "skyFragment", colors: [Renderer.hdrFormat], depth: Renderer.depthFormat, samples: samples)
        skyPipelines[samples] = p
        return p
    }

    private func buildPipelines() {
        shadowPipeline = makeRender("shadowVertex", nil, colors: [], depth: Renderer.depthFormat, vertexDesc: true)
        aoApplyPipeline = makeRender("fullscreenVertex", "aoApplyFragment", colors: [Renderer.hdrFormat], depth: .invalid) { d in
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
            c.sourceRGBBlendFactor = .zero; c.destinationRGBBlendFactor = .sourceColor
            c.sourceAlphaBlendFactor = .zero; c.destinationAlphaBlendFactor = .one
        }
        transCompositePipeline = makeRender("fullscreenVertex", "transCompositeFragment", colors: [Renderer.hdrFormat], depth: .invalid) { d in
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
            c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.sourceAlphaBlendFactor = .zero; c.destinationAlphaBlendFactor = .one
        }
        cloudPipeline = makeRender("fullscreenVertex", "cloudFragment", colors: [Renderer.hdrFormat], depth: .invalid)
        temporalPipeline = makeRender("fullscreenVertex", "temporalResolveFragment", colors: [Renderer.hdrFormat], depth: .invalid)
        plumePipeline = makeRender("plumeVertex", "plumeFragment", colors: [Renderer.hdrFormat, Renderer.distortFormat], depth: .invalid) { d in
            // colour: premultiplied emission + absorption (dense far plume partly hides what is behind it)
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
            c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.sourceAlphaBlendFactor = .one; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            // heat-haze channel: additive
            guard let h = d.colorAttachments[1] else { return }
            h.isBlendingEnabled = true
            h.rgbBlendOperation = .add; h.alphaBlendOperation = .add
            h.sourceRGBBlendFactor = .one; h.destinationRGBBlendFactor = .one
            h.sourceAlphaBlendFactor = .zero; h.destinationAlphaBlendFactor = .one
        }
        plumeJetPipeline = makeRender("plumeVertex", "plumeFragment", colors: [Renderer.hdrFormat, Renderer.distortFormat], depth: .invalid) { d in
            // per pixel the strongest jet wins (colour, coverage and haze alike); order-independent, so the
            // instanced draw renders each engine exactly like the single test-stand plume
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .max; c.alphaBlendOperation = .max
            c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .one
            c.sourceAlphaBlendFactor = .one; c.destinationAlphaBlendFactor = .one
            guard let h = d.colorAttachments[1] else { return }
            h.isBlendingEnabled = true
            h.rgbBlendOperation = .max; h.alphaBlendOperation = .add
            h.sourceRGBBlendFactor = .one; h.destinationRGBBlendFactor = .one
            h.sourceAlphaBlendFactor = .zero; h.destinationAlphaBlendFactor = .one
        }
        plasmaPipeline = makeRender("plasmaVertex", "plasmaFragment", colors: [Renderer.hdrFormat, Renderer.distortFormat], depth: .invalid) { d in
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
            c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.sourceAlphaBlendFactor = .one; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            guard let h = d.colorAttachments[1] else { return }
            h.isBlendingEnabled = true
            h.rgbBlendOperation = .add; h.alphaBlendOperation = .add
            h.sourceRGBBlendFactor = .one; h.destinationRGBBlendFactor = .one
            h.sourceAlphaBlendFactor = .zero; h.destinationAlphaBlendFactor = .one
        }
        trailPipeline = makeRender("trailVertex", "trailFragment", colors: [Renderer.hdrFormat, Renderer.distortFormat], depth: .invalid) { d in
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
            c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.sourceAlphaBlendFactor = .one; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            guard let h = d.colorAttachments[1] else { return }
            h.isBlendingEnabled = true
            h.rgbBlendOperation = .add; h.alphaBlendOperation = .add
            h.sourceRGBBlendFactor = .one; h.destinationRGBBlendFactor = .one
            h.sourceAlphaBlendFactor = .zero; h.destinationAlphaBlendFactor = .one
        }
        // full-res supersonic core + Mach diamonds: pure emission, additive onto the HDR image
        plumeCorePipeline = makeRender("plumeVertex", "plumeCoreFragment", colors: [Renderer.hdrFormat], depth: .invalid) { d in
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
            c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .one
            c.sourceAlphaBlendFactor = .zero; c.destinationAlphaBlendFactor = .one
        }
        particlePipeline = makeRender("particleVertex", "particleFragment", colors: [Renderer.hdrFormat, Renderer.distortFormat], depth: .invalid) { d in
            guard let c = d.colorAttachments[0] else { return }
            c.isBlendingEnabled = true
            c.rgbBlendOperation = .add; c.alphaBlendOperation = .add
            c.sourceRGBBlendFactor = .one; c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.sourceAlphaBlendFactor = .one; c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            guard let h = d.colorAttachments[1] else { return }
            h.isBlendingEnabled = true
            h.rgbBlendOperation = .add; h.alphaBlendOperation = .add
            h.sourceRGBBlendFactor = .one; h.destinationRGBBlendFactor = .one
            h.sourceAlphaBlendFactor = .zero; h.destinationAlphaBlendFactor = .one
        }
        compositePipeline = makeRender("fullscreenVertex", "compositeFragment", colors: [.rgba8Unorm], depth: .invalid)
        compositeDrawablePipeline = makeRender("fullscreenVertex", "compositeFragment", colors: [.bgra8Unorm], depth: .invalid)
        particleSpawnPipeline = makeCompute("particleSpawn")
        particleUpdatePipeline = makeCompute("particleUpdate")
        natureGroundPipeline = makeCompute("natureGroundKernel")
        natureGroundBuffer = device.makeBuffer(length: Renderer.natureNodes * Renderer.natureNodes * MemoryLayout<SIMD4<Float>>.stride,
                                               options: .storageModePrivate)
        noiseBasePipeline = makeCompute("noiseBaseKernel")
        noiseDetailPipeline = makeCompute("noiseDetailKernel")
        materialDetailPipeline = makeCompute("materialDetailKernel")
        fxaaPipeline = makeRender("fullscreenVertex", "fxaaFragment", colors: [.bgra8Unorm], depth: .invalid)
        envGenPipeline = makeCompute("envGenerate")
        envPrefilterPipeline = makeCompute("envPrefilter")
        ssaoPipeline = makeCompute("ssaoKernel")
        lumPipeline = makeCompute("luminanceKernel")
        bloomDownPipeline = makeCompute("bloomDownsample")
        bloomUpPipeline = makeCompute("bloomUpsample")

        // main pass: reversed-Z with an infinite far plane (Camera.projection): nearer = larger depth, clear 0
        let dw = MTLDepthStencilDescriptor()
        dw.depthCompareFunction = .greater
        dw.isDepthWriteEnabled = true
        depthWrite = device.makeDepthStencilState(descriptor: dw)
        let dsh = MTLDepthStencilDescriptor()
        dsh.depthCompareFunction = .less
        dsh.isDepthWriteEnabled = true
        depthShadow = device.makeDepthStencilState(descriptor: dsh)
        let ds = MTLDepthStencilDescriptor()
        ds.depthCompareFunction = .greaterEqual
        ds.isDepthWriteEnabled = false
        depthSky = device.makeDepthStencilState(descriptor: ds)
        let dl = MTLDepthStencilDescriptor()
        dl.depthCompareFunction = .greaterEqual
        dl.isDepthWriteEnabled = false
        depthLine = device.makeDepthStencilState(descriptor: dl)
        let dn = MTLDepthStencilDescriptor()
        dn.depthCompareFunction = .always
        dn.isDepthWriteEnabled = false
        depthNone = device.makeDepthStencilState(descriptor: dn)

        // optional features: a missing pipeline skips that feature's draw (every use is `if let`); say so once
        let optional: [(String, Bool)] = [
            ("shadows", shadowPipeline != nil),
            ("ssao", ssaoPipeline != nil && aoApplyPipeline != nil),
            ("plume", plumePipeline != nil),
            ("plume jets", plumeJetPipeline != nil),
            ("plume core", plumeCorePipeline != nil),
            ("plasma", plasmaPipeline != nil),
            ("plasma trails", trailPipeline != nil),
            ("particles", particlePipeline != nil && particleSpawnPipeline != nil && particleUpdatePipeline != nil),
            ("translucent composite", transCompositePipeline != nil),
            ("clouds", cloudPipeline != nil && temporalPipeline != nil),
            ("nature ground", natureGroundPipeline != nil && natureGroundBuffer != nil),
            ("volumetric noise", noiseBasePipeline != nil && noiseDetailPipeline != nil),
            ("material detail", materialDetailPipeline != nil),
            ("fxaa", fxaaPipeline != nil && compositePipeline != nil),
            ("environment map", envGenPipeline != nil && envPrefilterPipeline != nil),
            ("auto exposure", lumPipeline != nil),
            ("bloom", bloomDownPipeline != nil && bloomUpPipeline != nil),
            ("depth states", depthShadow != nil && depthSky != nil && depthLine != nil && depthNone != nil),
        ]
        for (name, ok) in optional where !ok { disable(name, "pipeline / resource unavailable") }
    }

    private func buildScene() {
        for part in HangarMesh.buildHangar() + HangarMesh.buildStand() {
            if let m = GPUMesh(device: device, data: part.data, material: part.material, castsShadow: part.castsShadow) { hangarMeshes.append(m) }
        }
        for part in TestSiteMesh.buildSite() + TV1SiteMesh.build() {
            if let m = GPUMesh(device: device, data: part.data, material: part.material, castsShadow: part.castsShadow) { siteMeshes.append(m) }
        }
        for part in LaunchPadMesh.build() {
            if let m = GPUMesh(device: device, data: part.data, material: part.material, castsShadow: part.castsShadow) { f9PadMeshes.append(m) }
        }
        for comp in engine.tsrModel.all {
            var ms: [GPUMesh] = []
            for part in comp.parts {
                if let m = GPUMesh(device: device, data: part.data, material: part.material, castsShadow: part.castsShadow) { ms.append(m) }
            }
            f9ComponentMeshes.append((ms, comp.doubleSided))
        }
        let tv1 = TV1Mesh.build()
        for (i, (part, twoSided)) in tv1.parts.enumerated() {
            guard let m = GPUMesh(device: device, data: part.data, material: part.material, castsShadow: part.castsShadow) else { continue }
            tv1Meshes.append((m, twoSided, part.material.kind == .frostedSteel))
            if i == tv1.skirtIndex { tv1SkirtMesh = m; tv1SkirtBase = part.data.vertices }
        }
        let def = EngineModel.raptor3.def
        for part in PartMeshLibrary.build(def.mesh) {
            if let m = GPUMesh(device: device, data: part.data, material: part.material) {
                engineMeshes.append((m, !part.name.hasPrefix("fixed"), part.name == "nozzleInner"))
            }
        }
        unitCylinder = GPUMesh(device: device, data: MeshBuilder.cylinder(radius: 1, height: 1, segments: 20), material: .polishedSteel)
        func gpu(_ parts: [MeshPart], shadow: Bool = true) -> [GPUMesh] {
            parts.compactMap { GPUMesh(device: device, data: $0.data, material: $0.material, castsShadow: shadow && $0.castsShadow) }
        }
        bayGround = gpu(MegaBayMesh.ground())
        bayWallsIn = gpu(MegaBayMesh.walls(inner: true))
        bayWallsOut = gpu(MegaBayMesh.walls(inner: false), shadow: false)
        bayDoors = gpu(MegaBayMesh.doors())
        bayTopIn = gpu(MegaBayMesh.top(inner: true))
        bayTopOut = gpu(MegaBayMesh.top(inner: false))
        bayPlatform = gpu(MegaBayMesh.platform())
        weldRing = GPUMesh(device: device, data: MeshBuilder.torus(major: 1, minor: 0.018, majorSegments: 96, minorSegments: 6),
                           material: Material(baseColor: Vec3(1, 0.7, 0.4), metallic: 0, roughness: 0.5, kind: .emissive), castsShadow: false)
        treeMesh = GPUMesh(device: device, data: TreeMesh.build(), material: .darkSteel, castsShadow: false)
    }

    // MARK: targets

    private func makeTex(_ fmt: MTLPixelFormat, _ w: Int, _ h: Int, usage: MTLTextureUsage, samples: Int = 1, memoryless: Bool = false) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: fmt, width: max(w, 1), height: max(h, 1), mipmapped: false)
        d.usage = usage
        if samples > 1 {
            d.textureType = .type2DMultisample
            d.sampleCount = samples
        }
        d.storageMode = (memoryless && !isSimulator) ? .memoryless : .private
        return device.makeTexture(descriptor: d)
    }

    /// MSAA sample count for a quality level: 1 on the simulator, and 1 when the main pipeline cannot be built at
    /// the level's count (the core pipeline at 1 sample is guaranteed by init).
    private func effectiveMSAA(_ q: QualityLevel) -> Int {
        if isSimulator || q.msaa <= 1 { return 1 }
        if pbrPipeline(samples: q.msaa) == nil {
            disable("msaa \(q.msaa)x", "PBR pipeline at \(q.msaa) samples failed; rendering without MSAA")
            return 1
        }
        return q.msaa
    }

    private func rebuildTargets(drawableSize: CGSize) {
        let q = QualityLevel.levels[quality]
        let scale = min(q.renderScale / max(drawableScale, 1), 1)
        let w = Int(Float(drawableSize.width) * scale)
        let h = Int(Float(drawableSize.height) * scale)
        let msaa = effectiveMSAA(q)
        if msaa > 1 {
            hdrMSAA = makeTex(Renderer.hdrFormat, w, h, usage: .renderTarget, samples: msaa, memoryless: true)
            depthMSAA = makeTex(Renderer.depthFormat, w, h, usage: .renderTarget, samples: msaa, memoryless: true)
            if hdrMSAA == nil || depthMSAA == nil {
                disable("msaa \(msaa)x", "MSAA target allocation failed; rendering without MSAA")
                hdrMSAA = nil
                depthMSAA = nil
            }
        } else {
            hdrMSAA = nil
            depthMSAA = nil
        }
        builtMSAA = hdrMSAA != nil ? msaa : 1
        hdr = makeTex(Renderer.hdrFormat, w, h, usage: [.renderTarget, .shaderRead])
        depth = makeTex(Renderer.depthFormat, w, h, usage: [.renderTarget, .shaderRead])
        let hw = max(w / 2, 1), hh = max(h / 2, 1)
        distort = makeTex(Renderer.distortFormat, hw, hh, usage: [.renderTarget, .shaderRead])
        trans = makeTex(Renderer.hdrFormat, hw, hh, usage: [.renderTarget, .shaderRead])
        cloudTex = (0..<1).compactMap { _ in makeTex(Renderer.hdrFormat, hw, hh, usage: [.renderTarget, .shaderRead]) }
        cloudHist = (0..<2).compactMap { _ in makeTex(Renderer.hdrFormat, hw, hh, usage: [.renderTarget, .shaderRead]) }
        transHist = (0..<2).compactMap { _ in makeTex(Renderer.hdrFormat, hw, hh, usage: [.renderTarget, .shaderRead]) }
        cloudHistoryValid = false
        transHistoryValid = false
        aoTex = makeTex(.r16Float, max(w / 2, 1), max(h / 2, 1), usage: [.shaderRead, .shaderWrite])
        ldr = makeTex(.rgba8Unorm, Int(drawableSize.width), Int(drawableSize.height), usage: [.renderTarget, .shaderRead])
        bloomDown = []
        bloomUp = []
        var bw = w / 2, bh = h / 2
        for _ in 0..<q.bloomLevels {
            if let t = makeTex(Renderer.hdrFormat, max(bw, 1), max(bh, 1), usage: [.shaderRead, .shaderWrite]) { bloomDown.append(t) }
            bw /= 2; bh /= 2
        }
        for i in 0..<max(bloomDown.count - 1, 0) {
            if let t = makeTex(Renderer.hdrFormat, bloomDown[i].width, bloomDown[i].height, usage: [.shaderRead, .shaderWrite]) { bloomUp.append(t) }
        }
        if shadowMap?.width != q.shadowSize {
            shadowMap = makeTex(Renderer.depthFormat, q.shadowSize, q.shadowSize, usage: [.renderTarget, .shaderRead])
        }
        if engine.particles.capacity != q.particleCap {
            engine.particles.capacity = min(q.particleCap, QualityLevel.maxParticles)
            engine.particles.reset()
        }
        engine.particles.rateScale = q.particleRate
        shadowValid = false
        targetSize = drawableSize
        builtQuality = quality
        DispatchQueue.main.async { [weak self] in
            guard let self = self else { return }
            self.engine.ui.qualityName = QualityLevel.levels[self.quality].name
        }
    }

    private func ensureEnv(_ cb: MTLCommandBuffer, altitude: Double, vacuum: Bool, time: Double, outdoor: Bool) {
        if envBase == nil {
            let d = MTLTextureDescriptor.textureCubeDescriptor(pixelFormat: Renderer.hdrFormat, size: envSize, mipmapped: true)
            d.usage = [.shaderRead, .shaderWrite]
            d.storageMode = .private
            envBase = device.makeTexture(descriptor: d)
            let s = MTLTextureDescriptor.textureCubeDescriptor(pixelFormat: Renderer.hdrFormat, size: envSize, mipmapped: true)
            s.mipmapLevelCount = envMips
            s.usage = [.shaderRead, .shaderWrite]
            s.storageMode = .private
            envSpec = device.makeTexture(descriptor: s)
            if let spec = envSpec {
                envSpecViews = (0..<envMips).compactMap { lvl in
                    spec.makeTextureView(pixelFormat: Renderer.hdrFormat, textureType: .typeCube, levels: lvl..<(lvl + 1), slices: 0..<6)
                }
            }
        }
        let altKm = altitude / 1000
        let changed = lastEnvAltitude < 0 || abs(altKm - lastEnvAltitude) > 0.8 || vacuum != lastEnvVacuum || outdoor != lastEnvOutdoor
        guard changed, let base = envBase, let gen = envGenPipeline, let pre = envPrefilterPipeline else { return }
        lastEnvAltitude = altKm
        lastEnvVacuum = vacuum
        lastEnvOutdoor = outdoor
        var envP: [Vec4] = [Vec4(Float(altKm), vacuum ? 1 : 0, Float(time), outdoor ? 2 : 1), Vec4(Renderer.sunDirection, 0)]
        if let enc = cb.makeComputeCommandEncoder() {
            enc.setComputePipelineState(gen)
            enc.setTexture(base, index: 0)
            enc.setBytes(&envP, length: MemoryLayout<Vec4>.stride * 2, index: 0)
            enc.dispatchThreads(MTLSize(width: envSize, height: envSize, depth: 6), threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
            enc.endEncoding()
        }
        if let blit = cb.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: base)
            blit.endEncoding()
        }
        if let enc = cb.makeComputeCommandEncoder() {
            enc.setComputePipelineState(pre)
            enc.setTexture(base, index: 0)
            for (lvl, view) in envSpecViews.enumerated() {
                var p = Vec4(Float(lvl) / Float(envMips - 1), Float(base.mipmapLevelCount - 1), 0, 0)
                enc.setTexture(view, index: 1)
                enc.setBytes(&p, length: MemoryLayout<Vec4>.stride, index: 0)
                let sz = max(envSize >> lvl, 1)
                enc.dispatchThreads(MTLSize(width: sz, height: sz, depth: 6), threadsPerThreadgroup: MTLSize(width: min(8, sz), height: min(8, sz), depth: 1))
            }
            enc.endEncoding()
        }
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
        if builtQuality != quality || targetSize != size { rebuildTargets(drawableSize: size) }
        engine.viewSize = view.bounds.size
        let now = CACurrentMediaTime()
        let fs = engine.frame(now: now)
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
        ensureEnv(cb, altitude: fs.altitude, vacuum: fs.vacuum, time: fs.time, outdoor: outdoor)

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
        let lightDir = Renderer.sunDirection                     // the one sun: key light, sky, env, flare
        fu.sunDir = Vec4(lightDir, Renderer.sunAngularRadius)
        fu.selA = fs.selA
        fu.selB = fs.selB
        let altKm = Float(fs.altitude / 1000)
        let sunDim: Float = fs.vacuum ? 1.15 : 1.0
        fu.lightDir = Vec4(lightDir, (outdoor ? 4.6 : 3.0) * sunDim)
        fu.lightColor = Vec4(1.0, 0.94, 0.86, 1)
        // y: per-frame golden-ratio offset of every ray-march start (accumulated by the temporal resolve)
        fu.scene = Vec4(outdoor ? 1 : 0, Float((Double(frameIndex % 4096) * 0.6180339887).truncatingRemainder(dividingBy: 1)), 0, 0)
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
        fu.sky = Vec4(altKm, fs.vacuum ? 1 : 0, Float(fs.time.truncatingRemainder(dividingBy: 1000)), 1.0)
        fu.earthMisc = Vec4(1, 0, 0, 0)
        if let ec = fs.earthCentre {
            // round Earth: centre camera-relative (double → float), local vertical and altitude of the CAMERA
            let rel = ec - fs.cameraWorld
            let rl = simd_length(rel)
            let up: DVec3 = rl > 1 ? -rel / rl : DVec3(0, 1, 0)
            fu.earth = Vec4(rel.float, Float(F9Frames.earthRadius))
            fu.earthUp = Vec4(up.float, Float(max(fs.cameraAltitude, 0)))
            let stars = Float(smoothstepd(60_000, 90_000, fs.cameraAltitude))
            // z: the flat site's ground plane (y = 0) means nothing for a vehicle high up / far downrange on the sphere
            let freeFlight: Float = fs.altitude > 5_000 ? 1 : 0
            fu.earthMisc = Vec4(fs.siteFade, stars, freeFlight, 0)
            fu.sky.x = Float(fs.cameraAltitude / 1000)          // sky colour from where the camera is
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
            enc.setDepthStencilState(depthShadow)
            enc.setFrontFacing(.counterClockwise)
            enc.setCullMode(.none)
            enc.setDepthBias(0.002, slopeScale: 2.0, clamp: 0.01)
            enc.setVertexBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            drawScene(enc, fs: fs, shadowPass: true)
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
            drawScene(enc, fs: fs, shadowPass: false)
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
                if !wet.isEmpty, let oc = ocean, let ppso = oceanPipeline(grid: false, samples: msaa) {
                    let pixAng = 2 / max(proj.columns.1.y * Float(hdr.height), 1)
                    var op = PlanetOcean.params(camera: fs.cameraWorld, earthCentre: ec, time: fs.oceanTime, quality: quality,
                                                pixelAngle: pixAng)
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
                        enc.drawIndexedPrimitives(type: .triangle, indexCount: g.count, indexType: .uint32,
                                                  indexBuffer: g.buffer, indexBufferOffset: 0)
                    }
                    enc.setCullMode(.back)
                }
            }
            // instanced grass around the camera (skipped high above the ground)
            let camHeight: Double = fs.earthCentre != nil ? fs.cameraAltitude : fs.cameraWorld.y
            if outdoor && camHeight < 150 && fs.siteFade > 0.99, let gp = grassPipeline(samples: msaa) {
                let n = q.grassCells
                let cell = q.grassCell
                let half = Float(n) * cell * 0.5
                let fwd = Vec3(-viewM.columns.0.z, -viewM.columns.1.z, -viewM.columns.2.z)
                var fl = SIMD2<Float>(fwd.x, fwd.z)
                fl = simd_length(fl) > 1e-3 ? simd_normalize(fl) : SIMD2<Float>(0, -1)
                let camXZ = SIMD2<Float>(Float(fs.cameraWorld.x), Float(fs.cameraWorld.z))
                var c = camXZ + fl * half * 0.55
                c = (c / cell).rounded(.toNearestOrAwayFromZero) * cell
                let impW = fs.impingement + fs.cameraWorld.float
                var gpar = GrassParams(grid: Vec4(c.x, c.y, cell, Float(n)),
                                       blast: Vec4(impW.x, impW.z, Float(pl.wallJetRadius), Float(pl.groundFactor) * Float(pl.active)),
                                       misc: Vec4(Float(fs.time.truncatingRemainder(dividingBy: 1000)), fs.wind.x, fs.wind.z, impW.y))
                enc.setRenderPipelineState(gp)
                enc.setCullMode(.none)
                enc.setVertexBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                enc.setVertexBytes(&gpar, length: MemoryLayout<GrassParams>.stride, index: 2)
                enc.setVertexBuffer(natureGroundBuffer, offset: 0, index: 3)
                enc.setVertexBytes(&natureG, length: MemoryLayout<NatureGround>.stride, index: 4)
                enc.setFragmentBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                enc.setFragmentTexture(shadowMap, index: 0)
                enc.setFragmentTexture(envSpec, index: 1)          // image-based irradiance, as on the ground
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 7, instanceCount: n * n)
                enc.setCullMode(.back)
            }
            // South-Texas scrub trees: near instanced meshes + far impostors around the camera (skipped high up)
            if outdoor && camHeight < 2500 && fs.siteFade > 0.99, let tm = treeMesh, let tp = treePipeline(samples: msaa),
               let ip = treeImpostorPipeline(samples: msaa) {
                let cell: Float = 16
                let camXZ = SIMD2<Float>(Float(fs.cameraWorld.x), Float(fs.cameraWorld.z))
                let c = (camXZ / cell).rounded(.toNearestOrAwayFromZero) * cell
                let nearHalf = Float(q.treeNear) * cell * 0.5
                let farHalf = Float(q.treeFar) * cell * 0.5
                let tmisc = Vec4(Float(fs.time.truncatingRemainder(dividingBy: 1000)), fs.wind.x, fs.wind.z, q.treeDensity)
                let tlod = Vec4(nearHalf * 0.55, nearHalf * 0.85, farHalf * 0.95, 0)
                var near = TreeParams(grid: Vec4(c.x, c.y, cell, Float(q.treeNear)), misc: tmisc, lod: tlod)
                var far = TreeParams(grid: Vec4(c.x, c.y, cell, Float(q.treeFar)), misc: tmisc, lod: tlod)
                enc.setCullMode(.none)
                enc.setRenderPipelineState(tp)
                enc.setVertexBuffer(tm.vertexBuffer, offset: 0, index: 0)
                enc.setVertexBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                enc.setVertexBytes(&near, length: MemoryLayout<TreeParams>.stride, index: 2)
                enc.setVertexBuffer(natureGroundBuffer, offset: 0, index: 3)
                enc.setVertexBytes(&natureG, length: MemoryLayout<NatureGround>.stride, index: 4)
                enc.setFragmentBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
                enc.setFragmentTexture(shadowMap, index: 0)
                enc.setFragmentTexture(envSpec, index: 1)
                enc.drawIndexedPrimitives(type: .triangle, indexCount: tm.indexCount, indexType: .uint32, indexBuffer: tm.indexBuffer,
                                          indexBufferOffset: 0, instanceCount: q.treeNear * q.treeNear)
                enc.setRenderPipelineState(ip)
                enc.setVertexBytes(&far, length: MemoryLayout<TreeParams>.stride, index: 2)
                enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: q.treeFar * q.treeFar)
                enc.setCullMode(.back)
            }
            // orbit line (TSR): the active vehicle's Kepler orbit around the round Earth, additive, depth-tested
            if !fs.orbitLine.isEmpty, let lp = orbitLinePipeline(samples: msaa) {
                let n = min(fs.orbitLine.count, 1024)
                let len = MemoryLayout<Vec4>.stride * 1024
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
            // camera under water (D1): stepped blue fog over everything already drawn, sky included
            if var op = oceanFrame, op.misc.x > 0.5, let fp = oceanFogPipeline(samples: msaa) {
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
            let cloudCover: Float = fs.earthCentre != nil ? 0.42 * Float(1 - smoothstepd(12_000, 25_000, fs.cameraAltitude)) : 0.42
            var cp = CloudParams(p: Vec4(cloudCover, tm, Float(q.cloudSteps), Float(q.cloudLightSteps)),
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
                                      p: Vec4(0.12, cloudHistoryValid ? 1 : 0, 0, 0))
            if resolveTemporal(cb, fu: &fu, params: &tpar, current: raw, history: cloudHist[hiPrev], out: cloudHist[hi], pso: tpso) {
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
                // (no cluster step scaling), one instanced draw (≤ 10 × 208 B < 4 KB setBytes); max blending above
                // makes the instanced draw identical to drawing each stand plume alone
                let live = plumeInsts.filter { $0.plume.active > 0.01 || $0.plume.flash > 0.01 }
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
            enc.endEncoding()
        }

        // ---------- temporal resolve of the translucent layer (reprojected at the plume's distance) ----------
        var transOut: MTLTexture = trans
        if transHist.count == 2, let tpso = temporalPipeline {
            let L = Float(pl.length)
            let zImp = pl.groundFactor > 0.02 ? Float(pl.impingementDistance) : L
            let mid = fs.plumeExit + fs.plumeAxis * (0.35 * min(L, zImp + 1))
            let dist = anyPlume ? max(simd_length(mid), 2) : max(simd_length(fs.plumeExit), 5)
            // the sheath flickers: keep 40 % of the new frame (the shock core is not in this layer), clipped to its neighbourhood (no smear)
            // thin-air plume: smooth glow, so lean a little more on history to average the jittered march
            let ratioRep = pl.exitPressure / max(pl.ambientPressure, 1e-3)
            let softRep = Float(max(smoothstepd(0.15, 2.0, log10(max(ratioRep, 1))), pl.vacuumness))
            var tpar = TemporalParams(prevViewProj: pvp, camDelta: Vec4(camDelta, dist),
                                      p: Vec4(0.40 - 0.12 * softRep, transHistoryValid ? 1 : 0, 0, 0))
            if resolveTemporal(cb, fu: &fu, params: &tpar, current: trans, history: transHist[hiPrev], out: transHist[hi], pso: tpso) {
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
                    .filter { $0.boundsMax.w > 0.2 && $0.bell.w > 0.001 }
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
        let targetExp = clampf((fs.outdoor ? 0.19 : 0.16) / measured, 0.04, 2.2)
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
        var cpar = CompositeParams(p: Vec4(exposure, 0.9, Float(fs.time.truncatingRemainder(dividingBy: 1000)), 1.0),
                                   q: Vec4(Float(max(bloomDown.count, 1)) * 0.5, 0.35, q.fxaa ? 1 : 0, 0.75))
        // sun flare: project the sun DIRECTION (w = 0, a point at infinity); off when behind the camera or well off-screen
        let sunClip = fu.viewProj * Vec4(fu.sunDir.x, fu.sunDir.y, fu.sunDir.z, 0)
        if outdoor, sunClip.w > 1e-4 {
            let ndc = SIMD2<Float>(sunClip.x, sunClip.y) / sunClip.w
            if abs(ndc.x) < 1.1, abs(ndc.y) < 1.1 {
                // flare strength in HDR radiance units: the composite multiplies by exposure, so a dark-adapted
                // (high exposure) view flares more, a bright daytime one less
                cpar.r = Vec4(ndc.x * 0.5 + 0.5, 0.5 - ndc.y * 0.5, 1.6, aspect)
            }
        }
        // FXAA needs both the LDR composite and the FXAA pass; without either, composite straight to the drawable
        let useFXAA = (q.fxaa || isSimulator) && compositePipeline != nil && fxaaPipeline != nil
        if useFXAA {
            let cp = MTLRenderPassDescriptor()
            cp.colorAttachments[0].texture = ldr
            cp.colorAttachments[0].loadAction = .dontCare
            cp.colorAttachments[0].storeAction = .store
            if let pso = compositePipeline, let enc = cb.makeRenderCommandEncoder(descriptor: cp) {
                enc.setRenderPipelineState(pso)
                enc.setFragmentTexture(hdr, index: 0)
                enc.setFragmentTexture(bloomTex, index: 1)
                enc.setFragmentTexture(distort, index: 2)
                enc.setFragmentBytes(&cpar, length: MemoryLayout<CompositeParams>.stride, index: 0)
                enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                enc.endEncoding()
            }
        }
        if let rpd = view.currentRenderPassDescriptor, let drawable = view.currentDrawable {
            rpd.colorAttachments[0].loadAction = .dontCare
            rpd.colorAttachments[0].storeAction = .store
            if let enc = cb.makeRenderCommandEncoder(descriptor: rpd) {
                if useFXAA, let pso = fxaaPipeline {
                    var p = Vec4(1, 0, 0, 0)
                    enc.setRenderPipelineState(pso)
                    enc.setFragmentTexture(ldr, index: 0)
                    enc.setFragmentBytes(&p, length: MemoryLayout<Vec4>.stride, index: 0)
                    enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
                } else if let pso = compositeDrawablePipeline {
                    enc.setRenderPipelineState(pso)
                    enc.setFragmentTexture(hdr, index: 0)
                    enc.setFragmentTexture(bloomTex, index: 1)
                    enc.setFragmentTexture(distort, index: 2)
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

    // MARK: drawing helpers

    /// Half-res temporal resolve: `current` (this frame's jittered march) + reprojected `history` → `out`.
    @discardableResult
    private func resolveTemporal(_ cb: MTLCommandBuffer, fu: inout FrameUniforms, params: inout TemporalParams,
                                 current: MTLTexture, history: MTLTexture, out: MTLTexture, pso: MTLRenderPipelineState) -> Bool {
        let rp = MTLRenderPassDescriptor()
        rp.colorAttachments[0].texture = out
        rp.colorAttachments[0].loadAction = .dontCare
        rp.colorAttachments[0].storeAction = .store
        guard let enc = cb.makeRenderCommandEncoder(descriptor: rp) else { return false }
        enc.setRenderPipelineState(pso)
        enc.setFragmentBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentBytes(&params, length: MemoryLayout<TemporalParams>.stride, index: 0)
        enc.setFragmentTexture(current, index: 0)
        enc.setFragmentTexture(history, index: 1)
        enc.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        enc.endEncoding()
        return true
    }

    /// Engine model on the test stand / TV-1 (EngineLook): the stand goes through the same per-model look as flight.
    private func standEngineLook(_ fs: FrameState) -> (model: EngineModel, bell: EngineLook.Bell, expansion: Double) {
        let def: PartDefinition = fs.engineDef ?? EngineModel.raptor3.def
        let m: EngineModel = GameEngine.engineModel(of: def)
        return (m, EngineLook.bell(m), def.expansionRatio)
    }

    private func drawMesh(_ enc: MTLRenderCommandEncoder, _ m: GPUMesh, model: float4x4, highlight: Float = 0, ghost: Bool = false,
                          wallTemp: Float = 293, materialOverride: Material? = nil, combustion: Float = 0,
                          extraZW: SIMD2<Float> = .zero, site: Bool = false, propellant: Propellant = .methalox) {
        let mat = materialOverride ?? m.material
        var du = DrawUniforms()
        du.model = model
        du.normalMatrix = model.upperLeftNormalMatrix
        // baseColor.w: 1 + propellant code (EngineLook.propellantCode; PBR.metal kind 9 bell glow). 1 = methalox.
        du.baseColor = Vec4(mat.baseColor, 1 + EngineLook.propellantCode(propellant))
        du.params = Vec4(mat.metallic, mat.roughness, mat.kind.rawValue, highlight)
        du.emissive = Vec4(mat.emissive, wallTemp)
        // extra.x: 1 = ghost, −1 = flat-site mesh (dithered out with altitude on the round Earth, PBR.metal)
        du.extra = Vec4(ghost ? 1 : (site ? -1 : 0), combustion, extraZW.x, extraZW.y)
        enc.setVertexBuffer(m.vertexBuffer, offset: 0, index: 0)
        enc.setVertexBytes(&du, length: MemoryLayout<DrawUniforms>.stride, index: 2)
        enc.setFragmentBytes(&du, length: MemoryLayout<DrawUniforms>.stride, index: 2)
        enc.drawIndexedPrimitives(type: .triangle, indexCount: m.indexCount, indexType: .uint32, indexBuffer: m.indexBuffer, indexBufferOffset: 0)
    }

    private func drawScene(_ enc: MTLRenderCommandEncoder, fs: FrameState, shadowPass: Bool) {
        let rel = float4x4(translation: -fs.cameraWorld.float)
        // TSR (round Earth): PlanetTerrain is the ground, so the flat .field planes are skipped and the pads / stands
        // stay on it for good (no site dither). Flat-site mode keeps the old behaviour.
        let onPlanet = fs.earthCentre != nil && terrain != nil
        let siteOn = onPlanet || (fs.siteFade > 0.001 && (!shadowPass || fs.siteFade > 0.5))
        let dither = fs.outdoor && !onPlanet
        if siteOn || !fs.outdoor {
            for m in (fs.outdoor ? siteMeshes : hangarMeshes) where (!shadowPass || m.castsShadow) {
                if onPlanet && m.material.kind == .field { continue }
                drawMesh(enc, m, model: rel, site: dither)
            }
        }
        if fs.outdoor && siteOn {
            let padModel = float4x4(translation: (F9PadSite.center - fs.cameraWorld).float)
            for m in f9PadMeshes where (!shadowPass || m.castsShadow) { drawMesh(enc, m, model: padModel, site: dither) }
            if let bay = fs.bay { drawBay(enc, bay, fs: fs, shadowPass: shadowPass, dither: dither) }
        }
        drawCraft(enc, fs: fs, shadowPass: shadowPass)
        let nF9E = engine.tsrModel.engines.count
        let iF9Rvac = 1 + nF9E + 2
        for (idx, model) in fs.f9Draws where idx < f9ComponentMeshes.count {
            let (ms, twoSided) = f9ComponentMeshes[idx]
            if twoSided && !shadowPass { enc.setCullMode(.none) }
            // engines: per-engine nozzle wall temperature + combustion → white/orange-hot bell interior (as on the
            // stand), fading with the wall after shutdown; extra.zw = liner exit / throat y (mesh-local) for kind 9
            let glow = fs.f9Glow[idx] ?? SIMD2<Float>(293, 0)
            var liner = SIMD2<Float>.zero
            if idx >= 1 && idx <= nF9E {
                liner = EngineLook.bell(.raptor3).liner          // same Raptor (and glow) as the stand / crafts
            } else if idx == iF9Rvac {
                liner = EngineLook.bell(.raptor3Vac).liner
            }
            for m in ms where (!shadowPass || m.castsShadow) {
                if liner == .zero {
                    drawMesh(enc, m, model: model)
                } else {
                    drawMesh(enc, m, model: model, wallTemp: glow.x, combustion: glow.y, extraZW: liner)
                }
            }
            if twoSided && !shadowPass { enc.setCullMode(.back) }
        }
        if let vm = fs.vehicleModel {
            for (m, twoSided, frosted) in tv1Meshes {
                if twoSided && !shadowPass { enc.setCullMode(.none) }
                drawMesh(enc, m, model: vm, extraZW: frosted ? SIMD2<Float>(1, fs.vehicleFrost) : .zero)
                if twoSided && !shadowPass { enc.setCullMode(.back) }
            }
        }
        if let fixed = fs.engineFixedModel, let gim = fs.engineGimbalModel {
            let standLook = standEngineLook(fs)
            for (m, gimballed, inner) in engineMeshes {
                if inner && !shadowPass { enc.setCullMode(.none) }
                defer { if inner && !shadowPass { enc.setCullMode(.back) } }
                drawMesh(enc, m, model: gimballed ? gim : fixed, highlight: fs.engineHighlight, ghost: fs.engineGhost, wallTemp: fs.wallTemp,
                         combustion: Float(fs.plume.brightness) + Float(fs.plume.flash), extraZW: standLook.bell.liner,
                         propellant: standLook.model.propellant)
            }
        }
        // gimbal actuators: housing fixed to the stand, polished rod to the engine
        if let cyl = unitCylinder {
            for i in 0..<2 {
                guard let (a, b) = (i == 0 ? fs.actuator0 : fs.actuator1) else { continue }
                let d = b - a
                let len = simd_length(d)
                guard len > 0.01 else { continue }
                let dir = d / len
                let axis = simd_cross(Vec3(0, 1, 0), dir)
                let s = simd_length(axis)
                let rot = s > 1e-5 ? float4x4(rotationAxis: axis / s, angle: atan2f(s, simd_dot(Vec3(0, 1, 0), dir))) : matrix_identity_float4x4
                let housingLen: Float = 0.55
                let housing = float4x4(translation: a) * rot * float4x4(translation: Vec3(0, housingLen / 2, 0)) * float4x4(scaling: Vec3(0.05, housingLen, 0.05))
                let rod = float4x4(translation: a) * rot * float4x4(translation: Vec3(0, len / 2, 0)) * float4x4(scaling: Vec3(0.022, len, 0.022))
                drawMesh(enc, cyl, model: housing, materialOverride: .darkSteel)
                drawMesh(enc, cyl, model: rod, materialOverride: .polishedSteel)
                let eye = float4x4(translation: b) * rot * float4x4(scaling: Vec3(0.04, 0.06, 0.04))
                drawMesh(enc, cyl, model: eye, materialOverride: .darkSteel)
            }
        }
    }

    /// Mega Bay: static floor / mount / apron, unit-height walls and doors scaled to the current height, roof +
    /// cranes riding on top, a work platform every 10 m. Cutaway (building inside): no outer cladding / roof.
    private func drawBay(_ enc: MTLRenderCommandEncoder, _ bay: BayState, fs: FrameState, shadowPass: Bool, dither: Bool) {
        let base = float4x4(translation: (bay.origin - fs.cameraWorld).float)
        let H = bay.height
        let doorH = max(H - MegaBayMesh.headerHeight, 1)
        for m in bayGround where !shadowPass || m.castsShadow { drawMesh(enc, m, model: base, site: dither) }
        let walls = base * float4x4(scaling: Vec3(1, H, 1))
        for m in bayWallsIn where !shadowPass || m.castsShadow { drawMesh(enc, m, model: walls, site: dither) }
        if !bay.cutaway { for m in bayWallsOut where !shadowPass || m.castsShadow { drawMesh(enc, m, model: walls, site: dither) } }
        if !shadowPass { enc.setCullMode(.none) }
        let doors = base * float4x4(scaling: Vec3(1, doorH, 1))
        for m in bayDoors where !shadowPass || m.castsShadow { drawMesh(enc, m, model: doors, site: dither) }
        if !shadowPass { enc.setCullMode(.back) }
        let top = base * float4x4(translation: Vec3(0, H, 0))
        for m in bayTopIn where !shadowPass || m.castsShadow { drawMesh(enc, m, model: top, site: dither) }
        if !bay.cutaway { for m in bayTopOut where !shadowPass || m.castsShadow { drawMesh(enc, m, model: top, site: dither) } }
        if !shadowPass {
            var lv: Float = 10
            while lv < H - 9 {
                let pm = base * float4x4(translation: Vec3(0, lv, 0))
                for m in bayPlatform { drawMesh(enc, m, model: pm, site: dither) }
                lv += 10
            }
        }
    }

    /// Builder parts (in the bay, or a builder craft in flight) + the weld flash rings.
    private func drawCraft(_ enc: MTLRenderCommandEncoder, fs: FrameState, shadowPass: Bool) {
        guard !fs.craftDraws.isEmpty || !fs.welds.isEmpty else { return }
        for d in fs.craftDraws {
            if shadowPass && d.ghost { continue }
            let key = CraftMesh.key(d.part, half: d.half)
            var list = craftMeshes[key]
            if list == nil {
                var built: [(GPUMesh, Bool)] = []
                for part in CraftMesh.build(d.part, half: d.half) {
                    guard let m = GPUMesh(device: device, data: part.data, material: part.material, castsShadow: part.castsShadow) else { continue }
                    let twoSided = part.name.contains("Inner") || part.name.contains("Liner") || part.name.contains("fairing")
                    built.append((m, twoSided))
                }
                craftMeshes[key] = built
                list = built
            }
            craftMeshLastUse[key] = frameIndex
            let em: EngineModel = d.part.engine ?? .raptor3
            let liner: SIMD2<Float> = d.part.kind == .engine ? EngineLook.bell(em).liner : .zero
            let hl: Float = d.pulse > 0 ? 2 + d.pulse : 0
            for (m, twoSided) in list ?? [] where !shadowPass || m.castsShadow {
                if twoSided && !shadowPass { enc.setCullMode(.none) }
                if d.part.kind == .engine {
                    drawMesh(enc, m, model: d.model, highlight: hl, ghost: d.ghost, wallTemp: d.glow.x, combustion: d.glow.y, extraZW: liner,
                             propellant: em.propellant)
                } else {
                    drawMesh(enc, m, model: d.model, highlight: hl, ghost: d.ghost, combustion: d.frost)
                }
                if twoSided && !shadowPass { enc.setCullMode(.back) }
            }
        }
        // weld flash: a white-hot ring at the seam that cools to orange and fades (~0.45 s)
        if !shadowPass, let ring = weldRing {
            for w in fs.welds {
                let t = Float(w.age / WeldFX.life)
                let heat: Float = (1 - t) * (1 - t)
                let col: Vec3 = simd_mix(Vec3(1.0, 0.45, 0.12), Vec3(1.0, 0.92, 0.8), Vec3(repeating: heat)) * (60 * heat + 2)
                let ax = simd_normalize(w.axis.float)
                let up = Vec3(0, 1, 0)
                let c = simd_cross(up, ax)
                let sn = simd_length(c)
                let rot: float4x4 = sn > 1e-5 ? float4x4(rotationAxis: c / sn, angle: atan2f(sn, simd_dot(up, ax))) : matrix_identity_float4x4
                let r = Float(w.radius) * (1.0 + 0.04 * t) + 0.02
                let model = float4x4(translation: (w.center - fs.cameraWorld).float) * rot * float4x4(scaling: Vec3(r, 1.5, r))
                let mat = Material(baseColor: Vec3(1, 0.7, 0.4), metallic: 0, roughness: 0.5, kind: .emissive, emissive: col)
                drawMesh(enc, ring, model: model, materialOverride: mat)
            }
        }
        // evict meshes unused for ~10 s (resizing makes a new key per size)
        if !shadowPass && craftMeshes.count > 40 {
            let stale = craftMeshLastUse.filter { frameIndex - $0.value > 30 }.map { $0.key }
            for k in stale { craftMeshes[k] = nil; craftMeshLastUse[k] = nil }
        }
    }

    /// Terrain cut-outs (camera-relative, double → float): the F9 flame pit and the TV-1 flame trench go below the pad
    /// plane, so the terrain over them is discarded and the site meshes show their walls and floors.
    private func terrainParams(fs: FrameState, earthCentre: DVec3) -> TerrainParams {
        let cam = fs.cameraWorld
        func box(_ lo: DVec3, _ hi: DVec3) -> (SIMD4<Float>, SIMD4<Float>) {
            (SIMD4<Float>((lo - cam).float, 1), SIMD4<Float>((hi - cam).float, 1))
        }
        let oh = Double(LaunchPadConfig.standard.openingHalf) + 0.02
        let pd = Double(LaunchPadConfig.standard.openingDepth) + 1
        let pit = box(F9PadSite.center + DVec3(-oh, -pd, -oh), F9PadSite.center + DVec3(oh, 0.5, oh))
        let tc = TV1Site.trenchCenter, th = TV1Site.trenchHalf
        let tr = box(DVec3(tc.x - th.x - 0.02, tc.y - th.y - 1, tc.z - th.z - 0.02), DVec3(tc.x + th.x + 0.02, 0.5, tc.z + th.z + 0.02))
        // detail-noise origin: camera world mod 4096 m (Double), so the close-range detail stays precise anywhere
        func wrap(_ x: Double) -> Float { let m = x.truncatingRemainder(dividingBy: 4096); return Float(m < 0 ? m + 4096 : m) }
        let octaves: Float = quality <= 0 ? 3 : (quality == 1 ? 4 : 5)
        return TerrainParams(cut0Min: pit.0, cut0Max: pit.1, cut1Min: tr.0, cut1Max: tr.1,
                             earth: SIMD4<Float>((earthCentre - cam).float, Float(PlanetSurface.radius)),
                             detail: SIMD4<Float>(wrap(cam.x), wrap(cam.y), wrap(cam.z), octaves))
    }

    private func plumeUniforms(_ fs: FrameState, _ inst: PlumeInstance, mode: Int, steps: Int) -> PlumeUniforms {
        let pl = inst.plume
        var u = PlumeUniforms()
        let re = inst.exitRadiusVisual
        let reScale = re / max(inst.exitRadiusPhysical, 0.01)
        let rjVis = Float(max(pl.jetRadius, Double(inst.exitRadiusPhysical))) * reScale
        let gf = Float(pl.groundFactor)
        let zImp = gf > 0.02 ? Float(pl.impingementDistance) : 1e4
        let L = Float(pl.length)
        let spreadTan = tanf(clampf(Float(pl.boundaryAngle), 0.05, 1.15)) * 0.85
        u.exitPos = Vec4(inst.exit, re)
        u.axis = Vec4(inst.axis, L)
        u.axisFar = Vec4(inst.axisFar, zImp)
        // visual shock-cell spacing: sea-level methalox shows diamonds ~1–1.5 exit diameters apart; allow
        // them to stretch out as the jet becomes under-expanded with altitude
        let vacF = Float(pl.vacuumness)
        // altitude look: under-expansion 0 (sea level / near ideal, look unchanged) → 1 (Pe/Pa ≳ 100, ~34 km).
        // Shock cells stretch and fade, the sheath balloons into a smooth wide glow (Plume.metal, bell.z).
        let peRatio = pl.exitPressure / max(pl.ambientPressure, 1e-3)
        let under = Float(smoothstepd(0.15, 2.0, log10(max(peRatio, 1))))
        let soft = max(under, vacF)
        var sVis = clampf(Float(pl.shockSpacing) * reScale, 2 * re * 1.0, 2 * re * (1.5 + 4.5 * vacF))
        sVis *= 1 + 2.0 * under
        // diamonds: weaker with altitude, none in vacuum
        let dstr = Float(pl.diamondStrength) * (1 - 0.6 * under) * (1 - vacF)
        u.shape = Vec4(rjVis, sVis, dstr, spreadTan)
        u.look = Vec4(vacF, Float(pl.brightness), Float(pl.afterburn), inst.copper)
        u.anim = Vec4(Float(fs.time.truncatingRemainder(dividingBy: 1000)), Float(pl.flash), Float(steps), Float(mode))
        u.ground = Vec4(inst.impingement, gf)
        let h = SIMD2<Float>(inst.axis.x, inst.axis.z)
        let hl = simd_length(h)
        let hn = hl > 1e-4 ? h / hl : SIMD2<Float>(1, 0)
        u.ground2 = Vec4(Float(pl.wallJetRadius), Float(pl.wallJetSpeed) * 0.16, fs.shockRingAge, hl)
        u.ground3 = Vec4(hn.x, hn.y, Float(fs.cameraWorld.y), inst.rich)
        // core gain: full at sea level, dimmer with altitude, gone in vacuum (the cores draw is skipped at 0)
        let coreGain = (1 - vacF) * (1 - 0.75 * under)
        // cold-gas RCS jets (prop.w < 0) have no shock core
        u.bell = Vec4(inst.bellLength, inst.throatRadius, under, inst.prop.w < 0 ? 0 : coreGain)
        u.prop = inst.prop
        let camY = Float(fs.cameraWorld.y)
        if mode == 2 {
            // shock core capsule: first 6 cells at sea level → 2 in thin air / vacuum (ends between two diamonds),
            // cut short by the pad. The diamonds' width is capped near the exit radius (no giant serrated disks).
            let cells = Float(Int(6 - 4 * soft + 0.5))
            let rjCore = min(rjVis, re * (1.15 + 0.5 * under))
            u.shape.x = rjCore
            let rc = max(re, rjCore) * 1.05
            let len = max(min(cells * sVis, zImp - 0.3), 0)
            u.anim.z = Float(min(max(steps, Int(cells) * 7), 48))
            let a = inst.exit
            let b = inst.exit + inst.axis * len
            u.boundsMin = Vec4(simd_min(a, b) - Vec3(repeating: rc), rc)
            u.boundsMax = Vec4(simd_max(a, b) + Vec3(repeating: rc), len)
        } else if mode == 0 {
            // thin air / vacuum (Plume.metal, same numbers): short visible length, wide fan Re + z·tanFan
            let lThin: Float = re * (30 - 16 * vacF)
            let tanFan: Float = 0.5 + 0.5 * under + 0.6 * vacF
            let lCutThin: Float = min(L, 2.75 * lThin)
            let lCut: Float = L + (lCutThin - L) * soft
            let reach = min(lCut, zImp + 1)
            let rmaxSL: Float = max(re, rjVis) * 4.0 + 0.2 * reach
            let rFan: Float = 1.5 * (re + reach * tanFan)
            var rmax: Float = max(rmaxSL, rmaxSL * (1 - soft) + rFan * soft)
            rmax = min(rmax, 80)
            // more (jittered) steps through the bigger, softer volume: no step banding
            u.anim.z = Float(steps) * (1 + 0.6 * soft)
            let a = inst.exit - inst.axis * (inst.bellLength + 0.16)   // include the bell interior up to the throat
            let b = inst.exit + inst.axis * reach
            var lo = simd_min(a, b) - Vec3(repeating: rmax)
            let hi = simd_max(a, b) + Vec3(repeating: rmax)
            if !(fs.earthCentre != nil && fs.altitude > 5_000) {
                lo.y = max(lo.y, -camY - 4.0)      // down into the TV-1 flame trench (flat site only)
            }
            u.boundsMin = Vec4(lo, rmax)                       // w: bounding-cylinder radius around the axis
            u.boundsMax = Vec4(hi, 0)
        } else {
            let rw = max(Float(pl.wallJetRadius), 2) * 1.3
            let c = inst.impingement
            u.boundsMin = Vec4(c.x - rw, min(c.y - 0.5, -camY - 0.01), c.z - rw, 0)
            u.boundsMax = Vec4(c.x + rw, c.y + max(3.0, 0.40 * rw), c.z + rw, 0)
        }
        return u
    }

    /// Proxy box + parameters of one body's bow shock (Plasma.metal: same stand-off formulas: shock capsule shifted
    /// upstream by 0.65 δ, radius R + 0.35 δ, δ ≤ 0.28 R).
    private func plasmaUniforms(_ fs: FrameState, _ p: PlasmaInstance, octaves: Int) -> PlasmaUniforms {
        var u = PlasmaUniforms()
        let I: Float = min(max(p.strength, 0), 1)
        u.a = Vec4(p.base, p.radius)
        u.b = Vec4(p.top, I)
        u.flow = Vec4(p.flow, p.speedKms)
        let R: Float = max(p.radius, 0.1)
        let shift: Vec3 = p.flow * (-0.65 * 0.28 * R)                       // upstream = −flow
        let a2: Vec3 = p.base + shift
        let b2: Vec3 = p.top + shift
        let pad = Vec3(repeating: R * 1.35 + 0.5)
        let lo: Vec3 = simd_min(simd_min(p.base, p.top), simd_min(a2, b2)) - pad
        let hi: Vec3 = simd_max(simd_max(p.base, p.top), simd_max(a2, b2)) + pad
        u.boundsMin = Vec4(lo, Float(octaves))
        u.boundsMax = Vec4(hi, Float(fs.time.truncatingRemainder(dividingBy: 1000)))
        return u
    }

    /// Per-body parameters of the hull heating pass (ReentryHeat.metal).
    private func heatUniforms(_ fs: FrameState, _ p: PlasmaInstance, octaves: Int) -> HeatUniforms {
        var u = HeatUniforms()
        let ax: Vec3 = p.top - p.base
        let L: Float = max(simd_length(ax), 0.1)
        let ua: Vec3 = ax / L
        let cw: Float = simd_dot(ua, p.flow)
        let sw: Float = sqrtf(max(1 - cw * cw, 0))
        let R: Float = max(p.radius, 0.1)
        let hAlong: Float = 0.5 * L * abs(cw) + R * sw
        let centre: Vec3 = (p.base + p.top) * 0.5
        u.flow = Vec4(p.flow, p.speedKms)
        u.centre = Vec4(centre, hAlong)
        u.heat = Vec4(min(max(p.strength, 0), 1), p.skinTemp, p.qNorm, Float(fs.time.truncatingRemainder(dividingBy: 1000)))
        u.shape = Vec4(R, L, Float(octaves), p.seed)
        u.axis = Vec4(ua, p.fluxNorm)
        return u
    }

    /// Reentry glow ON the vehicle: re-draws every mesh of each hot body (TSR preset components and builder-craft parts
    /// alike, mapped through FrameState.f9DrawHeat / craftDrawHeat) with the additive heat shader. Meshes come from the
    /// same caches the opaque pass just used (drawScene / drawCraft), so the glow sits exactly on the hull.
    private func drawReentryHeat(_ enc: MTLRenderCommandEncoder, fs: FrameState, fu: inout FrameUniforms, samples: Int, octaves: Int) {
        guard noiseReady, let noise = noiseBaseTex, let pso = heatPipeline(samples: samples) else { return }
        let hus: [HeatUniforms] = fs.plasmas.map { heatUniforms(fs, $0, octaves: octaves) }
        enc.setRenderPipelineState(pso)
        enc.setDepthStencilState(depthLine)
        enc.setCullMode(.back)
        enc.setVertexBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentTexture(noise, index: 0)
        var lastBody: Int = -1
        func draw(_ m: GPUMesh, _ model: float4x4, _ k: Int, _ twoSided: Bool) {
            var du = DrawUniforms()
            du.model = model
            du.normalMatrix = model.upperLeftNormalMatrix
            if k != lastBody {
                var hu: HeatUniforms = hus[k]
                enc.setFragmentBytes(&hu, length: MemoryLayout<HeatUniforms>.stride, index: 3)
                lastBody = k
            }
            if twoSided { enc.setCullMode(.none) }
            enc.setVertexBuffer(m.vertexBuffer, offset: 0, index: 0)
            enc.setVertexBytes(&du, length: MemoryLayout<DrawUniforms>.stride, index: 2)
            enc.drawIndexedPrimitives(type: .triangle, indexCount: m.indexCount, indexType: .uint32, indexBuffer: m.indexBuffer, indexBufferOffset: 0)
            if twoSided { enc.setCullMode(.back) }
        }
        for (i, entry) in fs.f9Draws.enumerated() {
            let idx: Int = entry.0
            let k: Int = i < fs.f9DrawHeat.count ? fs.f9DrawHeat[i] : -1
            guard k >= 0, k < hus.count, idx < f9ComponentMeshes.count else { continue }
            let (ms, twoSided) = f9ComponentMeshes[idx]
            for m in ms { draw(m, entry.1, k, twoSided) }
        }
        for (i, d) in fs.craftDraws.enumerated() where !d.ghost {
            let k: Int = i < fs.craftDrawHeat.count ? fs.craftDrawHeat[i] : -1
            guard k >= 0, k < hus.count else { continue }
            guard let list = craftMeshes[CraftMesh.key(d.part, half: d.half)] else { continue }
            for (m, twoSided) in list { draw(m, d.model, k, twoSided) }
        }
        enc.setCullMode(.back)
    }

    /// Decimate a trail to the tier's point budget, denser near the head (where it is brightest and most detailed).
    static func trailIndices(count n: Int, budget: Int) -> [Int] {
        if n <= budget { return Array(0..<n) }
        var out: [Int] = []
        out.reserveCapacity(budget)
        let last: Double = Double(n - 1)
        var prev = -1
        for k in 0..<budget {
            let fr: Double = Double(k) / Double(budget - 1)
            var idx = Int((pow(fr, 1.6) * last).rounded())
            idx = max(idx, prev + 1)
            if idx > n - 1 { break }
            out.append(idx)
            prev = idx
        }
        if out.last != n - 1 { out[out.count - 1] = n - 1 }
        return out
    }

    /// Plasma trail ribbons into the half-res translucent layer (Plasma.metal trailVertex / trailFragment).
    private func drawPlasmaTrails(_ enc: MTLRenderCommandEncoder, fs: FrameState, fu: inout FrameUniforms, pso: MTLRenderPipelineState,
                                  budget: Int, octaves: Int) {
        guard noiseReady, let noise = noiseBaseTex else { return }
        let perTrail: Int = min(max(budget, 8), Renderer.trailMaxPoints)
        let stride: Int = MemoryLayout<TrailPoint>.stride
        let len: Int = stride * Renderer.trailMaxPoints * Renderer.trailMaxTrails
        if trailBuffers.isEmpty {
            trailBuffers = makeFrameBuffers("plasma trails", length: len, tried: &trailBuffersTried)
        }
        guard !trailBuffers.isEmpty else { return }
        let buf = trailBuffers[frameIndex % trailBuffers.count]
        let base = buf.contents().bindMemory(to: TrailPoint.self, capacity: Renderer.trailMaxPoints * Renderer.trailMaxTrails)
        enc.setRenderPipelineState(pso)
        enc.setCullMode(.none)
        enc.setVertexBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentBytes(&fu, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        enc.setFragmentTexture(depth, index: 0)
        enc.setFragmentTexture(noise, index: 1)
        let time: Float = Float(fs.time.truncatingRemainder(dividingBy: 1000))
        for (t, tr) in fs.trails.prefix(Renderer.trailMaxTrails).enumerated() {
            let ids = Renderer.trailIndices(count: tr.points.count, budget: perTrail)
            if ids.count < 2 { continue }
            let slot: Int = t * Renderer.trailMaxPoints
            for (j, id) in ids.enumerated() { base[slot + j] = tr.points[id] }
            var tu = TrailUniforms()
            tu.p = Vec4(Float(ids.count), tr.speedKms, time, tr.seed)
            tu.q = Vec4(tr.ion, Float(octaves), tr.headGlow, tr.headArc)
            tu.r = Vec4(1.6, 0, 0, 0)
            enc.setVertexBuffer(buf, offset: slot * stride, index: 2)
            enc.setVertexBytes(&tu, length: MemoryLayout<TrailUniforms>.stride, index: 3)
            enc.setFragmentBytes(&tu, length: MemoryLayout<TrailUniforms>.stride, index: 3)
            enc.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 2 * ids.count)
        }
    }

    static func matricesClose(_ a: float4x4, _ b: float4x4) -> Bool {
        var d: Float = 0
        for i in 0..<4 {
            let ca = a[i], cb = b[i]
            d = max(d, simd_reduce_max(simd_abs(ca - cb)))
        }
        return d < 1e-4
    }

    // MARK: quality

    /// Simple thermal tiers: fair → at most Medium, serious/critical → Low.
    private func updateThermalCap() {
        thermalCheck += 1
        guard thermalCheck % 30 == 1 else { return }
        let st = ProcessInfo.processInfo.thermalState
        var cap = QualityLevel.levels.count - 1
        var name = "OK"
        switch st {
        case .nominal: cap = QualityLevel.levels.count - 1; name = "OK"
        case .fair: cap = 1; name = "WARM"
        case .serious: cap = 0; name = "HOT"
        case .critical: cap = 0; name = "CRIT"
        @unknown default: cap = 1; name = "?"
        }
        thermalCap = cap
        if quality > cap {
            quality = cap
            lastQualityChange = CACurrentMediaTime()
            gpuTimes.removeAll()
        }
        // GPU time from the command buffer; when the driver reports none (simulator, or a frame whose handler
        // carried no timestamps) show the measured frame interval instead of "0.0 MS"
        lock.lock(); var gms = gpuTimeLatest * 1000; lock.unlock()
        if gms < 0.05 { gms = frameMsAvg }
        DispatchQueue.main.async { [weak self] in
            guard let ui = self?.engine.ui else { return }
            if ui.thermalName != name { ui.thermalName = name }
            if abs(ui.gpuMs - gms) > 0.3 { ui.gpuMs = gms }
        }
    }

    private func adaptQuality() {
        // Settings: a fixed tier overrides the automatic one (still capped by the thermal state)
        if let fixed = GameSettings.fixedQualityIndex {
            let q = min(fixed, max(thermalCap, 0))
            if quality != q { quality = q; lastQualityChange = CACurrentMediaTime() }
            return
        }
        lock.lock(); let t = gpuTimeLatest; lock.unlock()
        guard t > 0, !isSimulator else { return }
        gpuTimes.append(t)
        if gpuTimes.count > 45 { gpuTimes.removeFirst(gpuTimes.count - 45) }
        guard gpuTimes.count >= 45 else { return }
        let avg = gpuTimes.reduce(0, +) / Double(gpuTimes.count)
        let now = CACurrentMediaTime()
        if avg > 0.0135 && quality > 0 && now - lastQualityChange > 1.5 {
            quality -= 1
            lastQualityChange = now
            gpuTimes.removeAll()
            goodSince = now
        } else if avg < 0.0080 && quality < min(QualityLevel.levels.count - 1, thermalCap) {
            if goodSince == 0 { goodSince = now }
            if now - goodSince > 6 && now - lastQualityChange > 10 {
                quality += 1
                lastQualityChange = now
                gpuTimes.removeAll()
                goodSince = now
            }
        } else {
            goodSince = now
        }
    }
}
