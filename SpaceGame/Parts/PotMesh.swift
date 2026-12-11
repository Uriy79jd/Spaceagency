// PotMesh.swift — Pot the explorer, a friendly space turtle in an animated-film style: one smooth, soft white pressure
// suit (sculpted, Resources/Models/pot_suit.bin, skinned to his skeleton so knees, hips, elbows and shoulders bend
// as one body — no separate blocks) that covers his shell completely in a rounded back hump carrying a twin-nozzle
// jetpack; a big glass bubble helmet with a raised gold sun visor; inside it his big round turtle head
// (pot_head.bin) with a friendly, almost human face — large forward-looking eyes with lids that blink, soft brows, a
// button nose, rosy cheeks and a smile (painted by PBR.metal kind 21 on the face tag), smooth green skin with a pale
// face and throat. Chunky rounded boots and mitten gloves with orange cuffs hiding the suit's ends.
// Rigid parts are built around their joint (origin at the pivot) so Engine/Pot.swift poses each with one matrix.
// Depends on: MeshBuilder, Mesh (MeshData, Material, MaterialKind), PotModel. simd only.

import simd
import Foundation

enum PotMesh {
    // mesh ids (index into build()); `suit` is the skinned body (Renderer+Pot skins it every frame)
    static let suit = 0, jetpack = 1, head = 2, eye = 3, eyelid = 4, collar = 5, visor = 6, glass = 7
    static let glove = 8, cuff = 9, boot = 10, chestBox = 11, chestLights = 12, flame = 13, lamp = 14
    static let gloveR = 15, bootR = 16          // glove / boot = the left ones (fingers and toes are handed)
    static let jetTanks = 17, nozzle = 18, harness = 19
    // EVA gear (Parts/PotGear.swift): helmet shell and its EVA lights, life-support pack, hoses, shoulder floodlights
    static let helmetShell = 20, helmetLens = 21, plss = 22, plssDetail = 23, hoseBlue = 24, hoseRed = 25
    static let hoseFittings = 26, floodHousing = 27, floodLens = 28
    static let count = 29
    /// Jetpack tanks (tools/pot/gen_jetpack.py prints these: the frame mesh is welded to tanks exactly here).
    static let jetTankX: [Float] = [-0.12, 0, 0.12]
    static let jetTankZ: [Float] = [-0.33374, -0.34898, -0.33374]
    static let jetTankY0: Float = 0.6, jetTankY1: Float = 0.955, jetTankR: Float = 0.054
    /// The jet nozzles' exit centres in Pot's frame (the jetpack rides on the torso), pointing down.
    static let nozzleExits: [Vec3] = [Vec3(-0.12, 0.415, -0.33374), Vec3(0.12, 0.415, -0.33374)]

    // head layout (head pivot frame: x right, y up, z forward), as sculpted (tools/pot/gen_pot.py × 1.30)
    static let eyeOffset = Vec3(0.0676, 0.0286, 0.1001)
    static let eyeRadius: Float = 0.0533

    // materials
    static let suitMat = Material(baseColor: Vec3(0.86, 0.86, 0.84), metallic: 0, roughness: 0.74, kind: .potSuit)
    static let skin = Material(baseColor: Vec3(0.30, 0.52, 0.22), metallic: 0, roughness: 0.5, kind: .potSkin)
    static let glassMat = Material(baseColor: Vec3(1, 1, 1), metallic: 0, roughness: 0.03, kind: .potGlass)
    static let gold = Material(baseColor: Vec3(1.0, 0.77, 0.34), metallic: 1, roughness: 0.10)
    static let alu = Material(baseColor: Vec3(0.80, 0.80, 0.82), metallic: 1, roughness: 0.28, kind: .brushed)
    static let bootMat = Material(baseColor: Vec3(0.20, 0.21, 0.24), metallic: 0, roughness: 0.62)
    static let gloveMat = Material(baseColor: Vec3(0.92, 0.92, 0.90), metallic: 0, roughness: 0.7, kind: .potSuit)
    static let orange = Material(baseColor: Vec3(0.95, 0.42, 0.10), metallic: 0, roughness: 0.48)
    static let eyeMat = Material(baseColor: Vec3(0.94, 0.94, 0.92), metallic: 0, roughness: 0.06, kind: .potEye)
    static let panel = Material(baseColor: Vec3(0.30, 0.34, 0.40), metallic: 0.2, roughness: 0.4)
    static let lights = Material(baseColor: Vec3(0.2, 1.0, 0.4), metallic: 0, roughness: 0.4, kind: .emissive, emissive: Vec3(0.4, 4.0, 1.2))
    static let harnessMat = Material(baseColor: Vec3(0.07, 0.075, 0.085), metallic: 0, roughness: 0.82)   // webbing
    static let tankMat = Material(baseColor: Vec3(0.9, 0.9, 0.88), metallic: 0.1, roughness: 0.35)
    static let nozzleMat = Material(baseColor: Vec3(0.30, 0.25, 0.24), metallic: 1, roughness: 0.38)   // heat-tinted steel
    static let lampMat = Material(baseColor: Vec3(1, 1, 1), metallic: 0, roughness: 0.3, kind: .emissive, emissive: Vec3(6.0, 5.8, 5.2))
    static let shellMat = Material(baseColor: Vec3(0.90, 0.90, 0.88), metallic: 0, roughness: 0.3)        // hard helmet shell
    static let plssMat = Material(baseColor: Vec3(0.88, 0.88, 0.86), metallic: 0, roughness: 0.72, kind: .potSuit)  // fabric cover
    static let hoseBlueMat = Material(baseColor: Vec3(0.10, 0.26, 0.62), metallic: 0, roughness: 0.42)
    static let hoseRedMat = Material(baseColor: Vec3(0.62, 0.10, 0.08), metallic: 0, roughness: 0.42)
    static let flameMat = Material(baseColor: Vec3(1, 1, 1), metallic: 0, roughness: 1, kind: .potJet, emissive: Vec3(14.0, 14.5, 16.0))

    /// Unit-sphere lathe (top → bottom) scaled to an ellipsoid, centred at `c`.
    static func ellipsoid(_ r: Vec3, at c: Vec3 = .zero, rings: Int = 18, segments: Int = 36) -> MeshData {
        var prof: [SIMD2<Float>] = []
        for i in 0...rings {
            let a = Float(i) / Float(rings) * .pi
            prof.append(SIMD2(sinf(a), cosf(a)))
        }
        var m = MeshData()
        m.append(MeshBuilder.lathe(prof, segments: segments, creaseDegrees: 60), transform: float4x4(translation: c) * float4x4(scaling: r))
        return m
    }

    /// Spherical cap of radius R from the pole (+Y) down to `maxAngle` (rad).
    static func cap(radius R: Float, maxAngle: Float, rings: Int = 12, segments: Int = 36) -> MeshData {
        var prof: [SIMD2<Float>] = []
        for i in 0...rings {
            let a = Float(i) / Float(rings) * maxAngle
            prof.append(SIMD2(R * sinf(a), R * cosf(a)))
        }
        return MeshBuilder.lathe(prof, segments: segments, creaseDegrees: 60)
    }

    /// uv.xyz = the vertex position (rigid parts paint their pattern in their own space), uv.w = tag.
    static func tagged(_ m: MeshData, _ tag: Float) -> MeshData {
        var o = m
        for i in 0..<o.vertices.count {
            let p = o.vertices[i].position
            o.vertices[i].uv = Vec4(p.x, p.y, p.z, tag)
        }
        return o
    }

    /// The sculpted suit (rest pose) for the skinned draw; nil if the model is missing from the bundle.
    static let suitModel: PotModelData? = PotModelData.load("pot_suit")
    static let headModel: PotModelData? = PotModelData.load("pot_head")

    /// (geometry, material, two-sided) for every mesh id. The suit slot holds the rest pose (skinned per frame).
    static func build() -> [(MeshData, Material, Bool)] {
        var parts = [(MeshData, Material, Bool)](repeating: (MeshData(), suitMat, false), count: count)

        if let s = suitModel {
            var md = MeshData()
            md.vertices = (0..<s.positions.count).map { Vertex(position: Vec4(s.positions[$0], 1), normal: Vec4(s.normals[$0], 0),
                                                               uv: Vec4(s.positions[$0], 2)) }
            md.indices = s.indices
            parts[suit] = (md, suitMat, false)
        } else {
            // fallback (model missing): a plain rounded body so Pot is never invisible
            parts[suit] = (tagged(ellipsoid(Vec3(0.24, 0.33, 0.2), at: Vec3(0, 0.7, 0)), 2), suitMat, false)
        }

        // jetpack, rocket-belt style (tools/pot/gen_jetpack.py): a back plate moulded to the suit's hump and pressed
        // into it, the frame welded together and onto the tanks (bands, webs, mounting rails, manifold and valve block,
        // the gas generators — smooth weld fillets wherever metal meets metal), a webbing harness (shoulder straps under
        // the collar, hip belt and buckle); the three painted tanks are lathed here at the same centres, and a real
        // convergent–divergent nozzle hangs from each generator (Renderer draws a true engine plume from each)
        var plateFallback = MeshData()
        plateFallback.append(MeshBuilder.box(size: Vec3(0.34, 0.38, 0.03)), transform: float4x4(translation: Vec3(0, 0.79, -0.3)))
        parts[jetpack] = (PotModelData.load("pot_jetpack_frame")?.meshData(tag: 0) ?? plateFallback, alu, false)
        parts[harness] = (PotModelData.load("pot_jetpack_harness")?.meshData(tag: 0) ?? MeshBuilder.box(size: Vec3(repeating: 0.001)),
                          harnessMat, false)
        var tanks = MeshData()
        for (k, x) in jetTankX.enumerated() {
            var prof: [SIMD2<Float>] = []
            for i in 0...8 { let a = Float(i) / 8 * .pi / 2; prof.append(SIMD2(jetTankR * sinf(a), jetTankY1 + jetTankR * cosf(a))) }
            for i in 0...8 { let a = Float(i) / 8 * .pi / 2; prof.append(SIMD2(jetTankR * cosf(a), jetTankY0 - jetTankR * sinf(a))) }
            tanks.append(MeshBuilder.lathe(prof, segments: 40, creaseDegrees: 40), transform: float4x4(translation: Vec3(x, 0, jetTankZ[k])))
        }
        var noz = MeshData()
        for e in nozzleExits {
            // throat at y 0.475 inside the generator, exit plane (Ø 7 cm) at y 0.415
            let bell: [SIMD2<Float>] = [SIMD2(0.022, 0.50), SIMD2(0.015, 0.475), SIMD2(0.02, 0.455), SIMD2(0.035, 0.415),
                                        SIMD2(0.032, 0.415), SIMD2(0.018, 0.455), SIMD2(0.012, 0.475)]
            noz.append(MeshBuilder.lathe(bell, segments: 24, creaseDegrees: 25), transform: float4x4(translation: Vec3(e.x, 0, e.z)))
        }
        parts[jetTanks] = (tanks, tankMat, false)
        parts[nozzle] = (noz, nozzleMat, true)
        // jet exhaust (drawn additive, PBR kind 23): a white cold-gas jet with Mach diamonds along it
        parts[flame] = (MeshBuilder.lathe([SIMD2(0.0, 0.0), SIMD2(0.034, -0.004), SIMD2(0.048, -0.05), SIMD2(0.05, -0.2),
                                          SIMD2(0.04, -0.42), SIMD2(0.018, -0.58), SIMD2(0.0, -0.64)], segments: 18, creaseDegrees: 70), flameMat, true)

        // head: the sculpted turtle head (face painted by the shader: tag 1); eyes with blinking lids
        if let h = headModel {
            parts[head] = (h.meshData(tag: 1), skin, false)
        } else {
            parts[head] = (tagged(ellipsoid(Vec3(0.15, 0.15, 0.155)), 1), skin, false)
        }
        parts[eye] = (ellipsoid(Vec3(repeating: eyeRadius), rings: 18, segments: 36), eyeMat, false)
        parts[eyelid] = (tagged(cap(radius: eyeRadius * 1.07, maxAngle: 1.62, rings: 10, segments: 32), 0), skin, true)

        // helmet, like a real EVA helmet: a sealed aluminium neck ring locking the bubble onto the suit, the clear
        // bubble, a hard white shell over it with EVA lights, and a gold sun visor that slides down over his face
        parts[collar] = (PotGear.neckRing(), alu, false)
        parts[visor] = (PotGear.visor(), gold, true)
        parts[glass] = (ellipsoid(Vec3(repeating: 0.27), rings: 28, segments: 56), glassMat, false)
        parts[helmetShell] = (PotGear.helmetShell(), shellMat, false)
        parts[helmetLens] = (PotGear.helmetLens(), lampMat, false)
        // life support (NASA-style): the backpack on the jetpack, the cooling-water and oxygen hoses to the chest unit
        parts[plss] = (tagged(PotGear.plss(), 0), plssMat, false)
        parts[plssDetail] = (PotGear.plssDetail(), panel, false)
        parts[hoseBlue] = (PotGear.hose(side: -1), hoseBlueMat, false)
        parts[hoseRed] = (PotGear.hose(side: 1), hoseRedMat, false)
        parts[hoseFittings] = (PotGear.hoseFittings(), alu, false)
        // floodlights on the shoulder straps (the lenses glow when they are on; the light itself is a spot light)
        parts[floodHousing] = (PotGear.floodHousings(), alu, false)
        parts[floodLens] = (PotGear.floodLenses(), lampMat, false)

        // gloves with five chubby fingers (four and a thumb, relaxed and a little curled) and soft boots with five toes
        // (sculpted, pot_glove_*.bin / pot_boot_*.bin, left and right), orange cuffs over the suit's ends
        func sculpted(_ name: String, tag: Float, fallback: MeshData) -> MeshData {
            PotModelData.load(name)?.meshData(tag: tag) ?? fallback
        }
        let mitten = tagged(ellipsoid(Vec3(0.05, 0.07, 0.05), at: Vec3(0, -0.06, 0.004), rings: 14, segments: 28), 0)
        parts[glove] = (sculpted("pot_glove_l", tag: 0, fallback: mitten), gloveMat, false)
        parts[gloveR] = (sculpted("pot_glove_r", tag: 0, fallback: mitten), gloveMat, false)
        parts[cuff] = (MeshBuilder.torus(major: 0.07, minor: 0.02, majorSegments: 32, minorSegments: 10), orange, false)
        let shoe = ellipsoid(Vec3(0.08, 0.06, 0.13), at: Vec3(0, -0.05, 0.035), rings: 16, segments: 32)
        parts[boot] = (sculpted("pot_boot_l", tag: 0, fallback: shoe), bootMat, false)
        parts[bootR] = (sculpted("pot_boot_r", tag: 0, fallback: shoe), bootMat, false)

        // chest display and control unit: knobs, purge valve, hose connectors, a lit display and status lights
        parts[chestBox] = (PotGear.chestUnit(), panel, false)
        parts[chestLights] = (PotGear.chestDisplay(), lights, false)
        // helmet lamps: little round LED heads facing forward (+z) in an aluminium cup
        var lp = MeshData()
        lp.append(MeshBuilder.lathe([SIMD2(0.0, 0.03), SIMD2(0.022, 0.03), SIMD2(0.026, 0.0)], segments: 20, creaseDegrees: 40),
                  transform: float4x4(rotationAxis: Vec3(1, 0, 0), angle: .pi / 2))
        parts[lamp] = (lp, lampMat, false)
        return parts
    }
}
