import simd
import Foundation

/// The builder's vehicle as 3D geometry, at real scale in bay world space (metres, +Y up, base on the floor).
/// Tanks are stainless cylinders, noses are cones, and engines use the game's Raptor mesh with its mount at the
/// top of the engine's real height and the nozzle pointing down.
enum BuilderMesh {
    static func build(parts: [StackPart], centreX: Float) -> [MeshPart] {
        var tanks = MeshData()
        var noses = MeshData()
        var out: [MeshPart] = []
        for p in parts {
            switch p.kind {
            case .tank:
                let centre = Vec3(centreX + p.x, p.bottom + p.height / 2, 0)
                tanks.append(MeshBuilder.cylinder(radius: p.width / 2, height: p.height, segments: 48),
                             transform: float4x4(translation: centre))
            case .nose:
                let centre = Vec3(centreX + p.x, p.bottom + p.height / 2, 0)
                noses.append(MeshBuilder.lathe([SIMD2(0, p.height / 2), SIMD2(p.width / 2, -p.height / 2), SIMD2(0, -p.height / 2)],
                                               segments: 48),
                             transform: float4x4(translation: centre))
            case .engine:
                // Raptor mesh origin is its mount; the part's top is the mount, the nozzle reaches the base
                let mount = Vec3(centreX + p.x, p.top, 0)
                for var part in RaptorMesh.build() {
                    var d = MeshData()
                    d.append(part.data, transform: float4x4(translation: mount))
                    part.data = d
                    out.append(part)
                }
            }
        }
        if !tanks.vertices.isEmpty { out.append(MeshPart(name: "builderTanks", data: tanks, material: .brushedSteel)) }
        if !noses.vertices.isEmpty { out.append(MeshPart(name: "builderNoses", data: noses, material: .brushedSteel)) }
        return out
    }
}
