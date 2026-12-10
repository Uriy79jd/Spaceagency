// PotMesh.swift — Pot's body parts as smooth meshes (lathe / ellipsoid / torus primitives), one material each.
// Pot is ~1.28 m tall: a white pressure suit with orange cuffs, a domed turtle shell on his back with a twin-nozzle
// jetpack, a glass bubble helmet with a raised gold sun visor, and inside it his turtle head: big glossy eyes with
// lids that blink, a dark beak, scaly green skin. Surface detail (suit weave and seams, shell scutes and growth rings,
// skin scales) is painted by PBR.metal kinds 19–22 in each part's own mesh space. Every part is built around its joint
// (limbs hang down −Y from the joint, origin at the pivot) so Engine/Pot.swift can pose it with one matrix.
// Depends on: MeshBuilder, Mesh (MeshData, Material, MaterialKind). simd only.

import simd
import Foundation

enum PotMesh {
    // mesh ids (index into build())
    static let torso = 0, shell = 1, jetpack = 2, head = 3, beak = 4, eyeWhite = 5, pupil = 6, eyelid = 7
    static let collar = 8, visor = 9, glass = 10, upperArm = 11, forearm = 12, glove = 13, cuff = 14
    static let thigh = 15, shin = 16, boot = 17, chestBox = 18, chestLights = 19, tail = 20, flame = 21
    static let count = 22

    // materials
    static let suit = Material(baseColor: Vec3(0.83, 0.83, 0.81), metallic: 0, roughness: 0.78, kind: .potSuit)
    static let shellMat = Material(baseColor: Vec3(0.25, 0.21, 0.10), metallic: 0, roughness: 0.42, kind: .potShell)
    static let skin = Material(baseColor: Vec3(0.24, 0.35, 0.14), metallic: 0, roughness: 0.55, kind: .potSkin)
    static let glassMat = Material(baseColor: Vec3(1, 1, 1), metallic: 0, roughness: 0.03, kind: .potGlass)
    static let gold = Material(baseColor: Vec3(1.0, 0.77, 0.34), metallic: 1, roughness: 0.10)
    static let alu = Material(baseColor: Vec3(0.78, 0.78, 0.80), metallic: 1, roughness: 0.30, kind: .brushed)
    static let bootMat = Material(baseColor: Vec3(0.15, 0.15, 0.16), metallic: 0, roughness: 0.70)
    static let gloveMat = Material(baseColor: Vec3(0.30, 0.32, 0.35), metallic: 0, roughness: 0.65)
    static let orange = Material(baseColor: Vec3(0.92, 0.36, 0.08), metallic: 0, roughness: 0.50)
    static let pupilMat = Material(baseColor: Vec3(0.012, 0.010, 0.009), metallic: 0, roughness: 0.05)
    static let eyeMat = Material(baseColor: Vec3(0.86, 0.85, 0.80), metallic: 0, roughness: 0.18)
    static let beakMat = Material(baseColor: Vec3(0.10, 0.10, 0.06), metallic: 0, roughness: 0.32)
    static let panel = Material(baseColor: Vec3(0.55, 0.56, 0.58), metallic: 0.2, roughness: 0.45)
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

    /// A limb segment hanging down from its joint at the origin: rounded top of radius r0, tapering to r1 at −L,
    /// rounded bottom.
    static func limb(length L: Float, r0: Float, r1: Float, segments: Int = 24) -> MeshData {
        var prof: [SIMD2<Float>] = []
        for i in 0...6 {
            let a = Float(i) / 6 * .pi / 2
            prof.append(SIMD2(r0 * sinf(a), r0 * cosf(a)))
        }
        for i in 1...6 {
            let t = Float(i) / 6
            prof.append(SIMD2(r0 + (r1 - r0) * t, -L * t))
        }
        for i in 1...6 {
            let a = Float(i) / 6 * .pi / 2
            prof.append(SIMD2(r1 * cosf(a), -L - r1 * sinf(a)))
        }
        return MeshBuilder.lathe(prof, segments: segments, creaseDegrees: 60)
    }

    /// (geometry, material, two-sided) for every mesh id.
    static func build() -> [(MeshData, Material, Bool)] {
        var parts = [(MeshData, Material, Bool)](repeating: (MeshData(), suit, false), count: count)

        // torso: rounded suit body from the hips (0.44 m) to the neck ring (1.0 m), a little deeper than wide
        let tp: [SIMD2<Float>] = [SIMD2(0, 1.0), SIMD2(0.10, 0.996), SIMD2(0.155, 0.98), SIMD2(0.20, 0.952), SIMD2(0.235, 0.905),
                                  SIMD2(0.25, 0.84), SIMD2(0.256, 0.76), SIMD2(0.252, 0.67), SIMD2(0.24, 0.59), SIMD2(0.22, 0.52),
                                  SIMD2(0.185, 0.47), SIMD2(0.12, 0.445), SIMD2(0, 0.44)]
        var torsoM = MeshData()
        torsoM.append(MeshBuilder.lathe(tp, segments: 40, creaseDegrees: 50), transform: float4x4(scaling: Vec3(1, 1, 0.86)))
        parts[torso] = (torsoM, suit, false)

        // shell: a domed carapace over the back, wider than the body so its rim wraps the sides
        parts[shell] = (ellipsoid(Vec3(0.34, 0.39, 0.21), rings: 22, segments: 44), shellMat, false)

        // jetpack: twin thruster cans on the lower shell with flared nozzles and a cross brace
        var jp = MeshData()
        for sx in [Float(-1), 1] {
            jp.append(MeshBuilder.cylinder(radius: 0.048, height: 0.24, segments: 20), transform: float4x4(translation: Vec3(sx * 0.12, 0.63, -0.30)))
            let bell: [SIMD2<Float>] = [SIMD2(0.03, 0.51), SIMD2(0.034, 0.505), SIMD2(0.048, 0.47), SIMD2(0.044, 0.468), SIMD2(0.028, 0.50)]
            jp.append(MeshBuilder.lathe(bell, segments: 20, creaseDegrees: 20), transform: float4x4(translation: Vec3(sx * 0.12, 0, -0.30)))
            jp.append(MeshBuilder.torus(major: 0.05, minor: 0.008, majorSegments: 20, minorSegments: 6),
                      transform: float4x4(translation: Vec3(sx * 0.12, 0.70, -0.30)))
        }
        jp.append(MeshBuilder.box(size: Vec3(0.28, 0.035, 0.03)), transform: float4x4(translation: Vec3(0, 0.66, -0.335)))
        parts[jetpack] = (jp, alu, false)
        // jet exhaust (drawn additive, PBR kind 23): a white cold-gas jet with Mach diamonds along it
        parts[flame] = (MeshBuilder.lathe([SIMD2(0.0, 0.0), SIMD2(0.034, -0.004), SIMD2(0.048, -0.05), SIMD2(0.05, -0.2),
                                          SIMD2(0.04, -0.42), SIMD2(0.018, -0.58), SIMD2(0.0, -0.64)], segments: 18, creaseDegrees: 70), flameMat, true)

        // head: rounded turtle head with a dark beak; big eyes with lids
        parts[head] = (ellipsoid(Vec3(0.105, 0.10, 0.125), rings: 20, segments: 40), skin, false)
        var bk = ellipsoid(Vec3(0.058, 0.032, 0.05), at: Vec3(0, -0.035, 0.098), rings: 12, segments: 24)
        bk.append(ellipsoid(Vec3(0.050, 0.020, 0.04), at: Vec3(0, -0.058, 0.090), rings: 10, segments: 20))
        parts[beak] = (bk, beakMat, false)
        parts[eyeWhite] = (ellipsoid(Vec3(0.042, 0.042, 0.042), rings: 14, segments: 28), eyeMat, false)
        parts[pupil] = (ellipsoid(Vec3(0.027, 0.027, 0.026), rings: 12, segments: 24), pupilMat, false)
        parts[eyelid] = (cap(radius: 0.0455, maxAngle: 1.62, rings: 10, segments: 28), skin, true)

        // helmet: aluminium neck ring, gold sun visor raised over the top, clear bubble
        parts[collar] = (MeshBuilder.torus(major: 0.165, minor: 0.03, majorSegments: 40, minorSegments: 10), alu, false)
        var vis = MeshData()
        vis.append(cap(radius: 0.222, maxAngle: 0.96, rings: 12, segments: 40), transform: float4x4(rotationAxis: Vec3(1, 0, 0), angle: 0.35))
        parts[visor] = (vis, gold, false)
        parts[glass] = (ellipsoid(Vec3(0.215, 0.215, 0.215), rings: 24, segments: 48), glassMat, false)

        // arms and legs (suit), gloves, boots, orange cuffs
        parts[upperArm] = (limb(length: 0.20, r0: 0.074, r1: 0.064), suit, false)
        parts[forearm] = (limb(length: 0.17, r0: 0.064, r1: 0.057), suit, false)
        parts[glove] = (ellipsoid(Vec3(0.055, 0.066, 0.05), at: Vec3(0, -0.03, 0.006), rings: 12, segments: 24), gloveMat, false)
        parts[cuff] = (MeshBuilder.torus(major: 0.064, minor: 0.017, majorSegments: 28, minorSegments: 8), orange, false)
        parts[thigh] = (limb(length: 0.22, r0: 0.092, r1: 0.08), suit, false)
        parts[shin] = (limb(length: 0.21, r0: 0.08, r1: 0.07), suit, false)
        var bt = ellipsoid(Vec3(0.074, 0.058, 0.118), at: Vec3(0, -0.042, 0.032), rings: 14, segments: 28)
        bt.append(MeshBuilder.box(size: Vec3(0.13, 0.022, 0.22)), transform: float4x4(translation: Vec3(0, -0.089, 0.032)))
        parts[boot] = (bt, bootMat, false)

        // chest control unit with status lights, little tail
        parts[chestBox] = (MeshBuilder.box(size: Vec3(0.15, 0.09, 0.05)), panel, false)
        var lt = MeshData()
        for x in [Float(-0.04), 0, 0.04] {
            lt.append(ellipsoid(Vec3(0.009, 0.009, 0.006), at: Vec3(x, -0.012, 0.026), rings: 6, segments: 10))
        }
        parts[chestLights] = (lt, lights, false)
        parts[tail] = (ellipsoid(Vec3(0.045, 0.042, 0.10), at: Vec3(0, 0, -0.07), rings: 12, segments: 20), skin, false)
        return parts
    }
}
