// Pad connectivity check (Ren 2026-12-08: "make sure parts are actually connected and not floating"):
// builds the launch-pad assembly headless and lists every piece / instanced member that does not touch its declared
// support within PadAssembly.tolerance (2 cm), plus the TSR seat on the clamp jaws. Exit code 1 when anything floats.
// `pad_check dump <file>` also writes the triangles (float32 xyz ×3 + uint8 material per triangle) for the offline
// preview renderer (work/pad_preview.py).
// Build: tools/pad_check/build.sh (Linux / macOS Swift toolchain).
import Foundation
import simd

let a = LaunchPadMesh.assembly()
let (problems, checked) = a.connectivityReport()
var tris = 0
for p in a.pieces { tris += p.data.indices.count / 3 }
var instTris = 0, nInst = 0
for g in a.groups { instTris += g.instances.count * g.lod0.indices.count / 3; nInst += g.instances.count }
print("pad: \(a.pieces.count) pieces (\(tris) tris), \(a.groups.count) instanced groups (\(nInst) members, \(instTris) tris at LOD0)")
for g in a.groups { print(String(format: "  %-22@ %5d × %4d tris (LOD1 %d)", g.name, g.instances.count, g.lod0.indices.count / 3, g.lod1.indices.count / 3)) }
print("seat: clamp jaws at y = \(LaunchMount.seatHeight) m, TSR aft plane (OrbitFrames.mountHeight) = \(OrbitFrames.mountHeight) m, gap \(abs(LaunchMount.seatHeight - OrbitFrames.mountHeight)) m")
print("connectivity: \(checked) checked, \(problems.count) not touching their support")
for p in problems.prefix(200) { print("  FLOATING " + p) }
if ProcessInfo.processInfo.environment["PAD_BOUNDS"] != nil {
    for p in a.pieces { let b = PadAssembly.bounds(p.data); print(String(format: "  bounds %@: (%.2f %.2f %.2f) – (%.2f %.2f %.2f)", p.name, b.lo.x, b.lo.y, b.lo.z, b.hi.x, b.hi.y, b.hi.z)) }
}

if CommandLine.arguments.count > 2 && CommandLine.arguments[1] == "dump" {
    var out = Data()
    func put(_ m: MeshData, _ xf: float4x4, _ mat: UInt8) {
        let v = m.vertices
        var i = 0
        while i + 2 < m.indices.count {
            for k in 0..<3 {
                let p = v[Int(m.indices[i + k])].position
                let q = xf * Vec4(p.x, p.y, p.z, 1)
                for c in [q.x, q.y, q.z] { var f = c; withUnsafeBytes(of: &f) { out.append(contentsOf: $0) } }
            }
            out.append(mat)
            i += 3
        }
    }
    for p in a.pieces where p.name != "tower.impostor" { put(p.data, matrix_identity_float4x4, UInt8(p.mat.rawValue)) }
    for g in a.groups { for inst in g.instances { put(g.lod0, inst.xform, UInt8(g.mat.rawValue)) } }
    try! out.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
    print("dumped \(out.count / 37) triangles")
}
exit(problems.isEmpty ? 0 : 1)
