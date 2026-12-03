import Foundation
import simd
// Earth-preview harness: fly the nominal TSR mission, dump pad-frame trajectory + orbit line (pad frame) as JSON.
let f = FlightSim()
f.launch()
var traj: [[Double]] = []
var last = -10.0
var snaps: [String: [[Double]]] = [:]
func orbitPad() -> [[Double]] {
    let b = f.activeBody
    return OrbitFrames.orbitPoints(b.comWorld, b.velocity, count: 256).map { (p: DVec3) -> [Double] in
        let q = OrbitFrames.padPosition(p, time: f.time); return [q.x, q.y, q.z] }
}
var tookMid = false
while f.time < 3000 {
    f.step()
    if f.time - last >= 2 { last = f.time; let p = f.activeCoMPad; traj.append([f.time, p.x, p.y, p.z, f.activeBody.altitude]) }
    if !tookMid, let tp = f.tPlus, tp > 400 { tookMid = true; snaps["mid"] = orbitPad() }
    if f.phase == "done" { break }
}
snaps["final"] = orbitPad()
let p = f.activeCoMPad
let q = OrbitFrames.padOrientation(f.activeBody.orientation, time: f.time)
let out: [String: Any] = ["traj": traj, "orbit": snaps["final"]!, "orbitMid": snaps["mid"] ?? [], "vehicle": [p.x, p.y, p.z],
    "vehicleQ": [q.imag.x, q.imag.y, q.imag.z, q.real], "time": f.time, "tPlus": f.tPlus ?? -1, "alt": f.activeBody.altitude,
    "events": f.events.map { $0.text }]
let d = try! JSONSerialization.data(withJSONObject: out)
try! d.write(to: URL(fileURLWithPath: "/tmp/earthh/flight.json"))
let ap = OrbitFrames.apsides(f.activeBody.comWorld, f.activeBody.velocity)
print("phase", f.phase, "t", f.time, "alt", f.activeBody.altitude, "apo", ap.apoapsis ?? -1, "peri", ap.periapsis ?? -1)
