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
    static let glove = 8, cuff = 9, boot = 10, chestBox = 11, chestLights = 12, flame = 13
    static let count = 14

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

        // jetpack: twin thruster cans on the suit's back hump, flared nozzles, a cross brace and a cover plate
        var jp = MeshData()
        for sx in [Float(-1), 1] {
            jp.append(MeshBuilder.cylinder(radius: 0.05, height: 0.25, segments: 24), transform: float4x4(translation: Vec3(sx * 0.12, 0.635, -0.31)))
            let bell: [SIMD2<Float>] = [SIMD2(0.032, 0.51), SIMD2(0.036, 0.505), SIMD2(0.05, 0.47), SIMD2(0.046, 0.468), SIMD2(0.03, 0.50)]
            jp.append(MeshBuilder.lathe(bell, segments: 24, creaseDegrees: 20), transform: float4x4(translation: Vec3(sx * 0.12, 0, -0.31)))
            jp.append(MeshBuilder.torus(major: 0.052, minor: 0.008, majorSegments: 24, minorSegments: 6),
                      transform: float4x4(translation: Vec3(sx * 0.12, 0.71, -0.31)))
        }
        jp.append(MeshBuilder.box(size: Vec3(0.28, 0.035, 0.03)), transform: float4x4(translation: Vec3(0, 0.67, -0.345)))
        parts[jetpack] = (jp, alu, false)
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

        // helmet: aluminium neck ring on the suit's collar seat, gold sun visor raised over the top, clear bubble
        parts[collar] = (MeshBuilder.torus(major: 0.19, minor: 0.032, majorSegments: 48, minorSegments: 12), alu, false)
        var vis = MeshData()
        vis.append(cap(radius: 0.278, maxAngle: 0.92, rings: 12, segments: 48), transform: float4x4(rotationAxis: Vec3(1, 0, 0), angle: 0.38))
        parts[visor] = (vis, gold, false)
        parts[glass] = (ellipsoid(Vec3(repeating: 0.27), rings: 28, segments: 56), glassMat, false)

        // mitten gloves (white, a thumb), chunky rounded boots with a thick sole, orange cuffs over the suit's ends
        var gl = ellipsoid(Vec3(0.062, 0.072, 0.056), at: Vec3(0, -0.035, 0.004), rings: 14, segments: 28)
        gl.append(ellipsoid(Vec3(0.024, 0.036, 0.024), at: Vec3(0, -0.03, 0.05), rings: 8, segments: 16),
                  transform: float4x4(rotationAxis: Vec3(1, 0, 0), angle: -0.5))
        parts[glove] = (tagged(gl, 0), gloveMat, false)
        parts[cuff] = (MeshBuilder.torus(major: 0.07, minor: 0.02, majorSegments: 32, minorSegments: 10), orange, false)
        var bt = ellipsoid(Vec3(0.088, 0.07, 0.135), at: Vec3(0, -0.045, 0.035), rings: 16, segments: 32)
        bt.append(ellipsoid(Vec3(0.094, 0.026, 0.142), at: Vec3(0, -0.092, 0.035), rings: 8, segments: 32))
        parts[boot] = (bt, bootMat, false)

        // chest control unit with status lights
        parts[chestBox] = (MeshBuilder.box(size: Vec3(0.16, 0.09, 0.05)), panel, false)
        var lt = MeshData()
        for x in [Float(-0.045), 0, 0.045] {
            lt.append(ellipsoid(Vec3(0.01, 0.01, 0.006), at: Vec3(x, -0.012, 0.026), rings: 6, segments: 10))
        }
        parts[chestLights] = (lt, lights, false)
        return parts
    }
}
