import Foundation
import Metal
import simd

// Ocean SURFACE render (TSR mode only). Water is its own physical system: the surface shape comes from the same
// Gerstner swell the sim uses (PlanetSurface.waveDisplacement / ps* mirror in ShaderCommon.h), never from a texture.
//
// - Far: the terrain quadtree's own selection; every patch with a vertex below PlanetSurface.oceanEps ("wet") is
//   drawn again by the ocean pass, flattened onto the sea-level sphere (pos − up·h). Fragments over land (h > eps,
//   incl. the pad plane at −0.05 m) are discarded, and dry terrain above sea level wins the depth test → coastline.
// - Near: a camera-centred polar grid (quadratic ring spacing) on the sea-level sphere under the camera, displaced by
//   the Gerstner waves; displacement fades out toward the grid edge, on the shore and with camera altitude. Patches
//   discard inside the grid disc so nothing doubles. Beyond it only the wave NORMAL is used (fading to flat).
// - From orbit the grid is off and the patches are a flat sphere.
// - Wave phase coordinate p = pad-frame (x, z) of the camera wrapped mod 1024 m (the swell tiles every 1024 m) plus the
//   camera-tangent offset, so float phase stays precise anywhere on Earth.

/// Per-draw constants for Ocean.metal (mirrored there as OceanDraw).
struct OceanDraw {
    var offset: SIMD4<Float>   // xyz patch centre − camera (camera-relative, double → float), w vertex spacing (m)
    var centre: SIMD4<Float>   // xyz patch centre Earth-centred (float: radial directions only), w unused
}

/// Per-frame constants for Ocean.metal (mirrored there as OceanParams).
struct OceanParams {
    var grid: SIMD4<Float>     // x near-grid radius L (m; 0 = grid off), y rings, z segments, w displacement fade start (fraction of L)
    var wave: SIMD4<Float>     // xy camera pad-frame (x, z) mod 1024, z wave time (s), w camera altitude above the datum (signed m)
    var misc: SIMD4<Float>     // x camera under water (1/0), y wave-normal fade distance (m), z wave amplitude scale, w camera depth below the wave surface (m)
}

final class PlanetOcean {
    /// Near wave-grid resolution per quality tier (rings × segments): Low 48×64, Medium 80×128, High 128×192.
    static func tier(_ quality: Int) -> (rings: Int, segments: Int) {
        switch quality {
        case ..<1: return (48, 64)
        case 1: return (80, 128)
        default: return (128, 192)
        }
    }

    /// Wave clock shared by the renderer and (piece E) the water sim, so the drawn surface is the simulated one.
    static func waveTime(_ t: Double) -> Float { Float(t.truncatingRemainder(dividingBy: 86_400)) }

    /// Wave phase coordinate of a pad-frame world point (x, z wrapped into [0, 1024)).
    static func wavePhase(_ p: DVec3) -> SIMD2<Float> {
        func w(_ x: Double) -> Float { let m = x.truncatingRemainder(dividingBy: 1024); return Float(m < 0 ? m + 1024 : m) }
        return SIMD2<Float>(w(p.x), w(p.z))
    }

    let device: MTLDevice
    private var gridIndex: [Int: (buffer: MTLBuffer, count: Int)] = [:]

    init(device: MTLDevice) { self.device = device }

    /// Index buffer of the polar grid for a tier: vertex id = ring * segments + seg (ring 0 = centre, degenerate).
    func gridIndices(quality: Int) -> (buffer: MTLBuffer, count: Int, rings: Int, segments: Int)? {
        let t = PlanetOcean.tier(quality)
        if let g = gridIndex[quality] { return (g.buffer, g.count, t.rings, t.segments) }
        let S = t.segments
        var idx = [UInt32]()
        idx.reserveCapacity(t.rings * S * 6)
        for i in 0..<t.rings {
            for j in 0..<S {
                let a = UInt32(i * S + j), b = UInt32(i * S + (j + 1) % S)
                let c = UInt32((i + 1) * S + j), d = UInt32((i + 1) * S + (j + 1) % S)
                idx += [a, c, b, b, c, d]
            }
        }
        guard let buf = device.makeBuffer(bytes: idx, length: idx.count * MemoryLayout<UInt32>.stride, options: .storageModeShared) else { return nil }
        gridIndex[quality] = (buf, idx.count)
        return (buf, idx.count, t.rings, t.segments)
    }

    /// Frame constants. `camera` / `earthCentre` in double world (pad frame).
    static func params(camera: DVec3, earthCentre: DVec3, time: Double, quality: Int) -> OceanParams {
        let rel = camera - earthCentre
        let alt = simd_length(rel) - PlanetSurface.radius
        let t = waveTime(time)
        let p = wavePhase(camera)
        let tr = tier(quality)
        // grid radius grows with altitude (keeps the displaced band in view), off above 8 km: flat sphere + normal only
        let L: Float = alt < 8_000 ? Float(max(1_500, min(abs(alt) * 6, 12_000))) : 0
        let amp = Float(1 - smoothstepd(2_000, 8_000, alt))
        // camera under water: below the local Gerstner surface over real ocean (never on land / the pad plane)
        let waveH = Double(PlanetSurface.waveHeight(p, t)) * Double(amp)
        let under = alt < waveH + 0.05 && PlanetSurface.isOcean(rel)
        return OceanParams(grid: SIMD4<Float>(L, Float(tr.rings), Float(tr.segments), 0.45),
                           wave: SIMD4<Float>(p.x, p.y, t, Float(alt)),
                           misc: SIMD4<Float>(under ? 1 : 0, 15_000, amp, Float(max(waveH - alt, 0))))
    }
}
