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
var problemsExtra = 0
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

// the TSR standing on the clamps: release it with no thrust and let it settle (penalty contact, 50 Hz)
do {
    let f = FlightSim()
    let b = f.stack
    b.held = false
    for _ in 0..<(50 * 6) { f.advance(0.02) }
    let p = OrbitFrames.padPosition(b.position, time: f.time)
    let sag = LaunchMount.seatHeight - p.y
    print(String(format: "settle: released on the pad, aft plane at y %.3f m after 6 s (seat %.3f m, sag %.1f cm = clamp seat gap %.0f mm + contact spring), off-axis %.2f m",
                 p.y, LaunchMount.seatHeight, sag * 100, LaunchMount.seatGap * 1000, (p.x * p.x + p.z * p.z).squareRoot()))
    if sag > 0.06 || sag < 0 { print("  FLOATING/SUNK: the stack does not stand on the clamp ring"); problemsExtra += 1 }
}
// engine-start lead (GameEngine.padStartLead) vs the sim: launch() → liftoff
do {
    let f = FlightSim()
    f.launch()
    var tIgn: Double? = nil
    while f.tLiftoff == nil && f.time < 20 {
        f.advance(0.02)
        if tIgn == nil, f.boosterEngines.contains(where: { $0.sim.combustion > 0.05 }) { tIgn = f.time }
    }
    let p = EngineStartProfile.fullFlow
    let lead = p.chillFast + p.spin + p.preburner + p.mainIgnition + p.rampHold
    print(String(format: "count: sim ignition event at T−%.2f s (deluge on), main-chamber light at T−%.2f s, liftoff %.2f s after launch(); padStartLead %.2f s",
                 f.tLiftoff ?? -1, (f.tLiftoff ?? 0) - (tIgn ?? 0), f.tLiftoff ?? -1, lead))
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
exit(problems.isEmpty && problemsExtra == 0 ? 0 : 1)
