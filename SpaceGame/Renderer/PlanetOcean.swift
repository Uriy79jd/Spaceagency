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
// - Far grid: a second, flat polar grid from the edge of the near one out past the horizon, so the sea reaches the
//   horizon in one continuous surface even where the terrain patches are still coarse or loading (the patches then only
//   carry the ocean beyond the horizon / from orbit). Each draw keeps its own band of horizontal distance (ring.y…z).
// - From orbit the grid is off and the patches are a flat sphere.
// - Swell = PlanetSurface.waves: 12 non-commensurate components (never tiles). Phase = Double phase at the camera
//   (PlanetSurface.gpuWaves, buffer 4) + float dot(k, camera-relative xz): continuous and precise anywhere on Earth.
// - Wet patches draw their 33×33 grid only (PlanetTerrain.gridIndexCount, no skirts) and are edge-stitched like the
//   terrain, so tile borders show neither water curtains nor depth / colour steps.

/// Per-draw constants for Ocean.metal (mirrored there as OceanDraw).
struct OceanDraw {
    var offset: SIMD4<Float>   // xyz patch centre − camera (camera-relative, double → float), w vertex spacing (m)
    var centre: SIMD4<Float>   // xyz patch centre Earth-centred (float: radial directions only), w unused
    var edges: SIMD4<Float>    // edge stitch steps, = TerrainDraw.edges
}

/// Per-frame constants for Ocean.metal (mirrored there as OceanParams).
struct OceanParams {
    var grid: SIMD4<Float>     // x near-grid radius L (m; 0 = grid off), y rings, z segments, w displacement fade start (fraction of L)
    var wave: SIMD4<Float>     // x pixel angle (rad per px), y wave count, z wave time (s), w camera altitude above the datum (signed m)
    var misc: SIMD4<Float>     // x camera under water (1/0), y wave-normal fade distance (m), z wave amplitude scale, w camera depth below the wave surface (m)
    var ring = SIMD4<Float>(0, 0, 1e12, 0)  // x inner radius of this grid draw (m, 0 = the near grid), y / z keep fragments with horizontal distance in [y, z), w far grid outer radius (0 = none)
    // rings spreading from Pot's water hits: camera-relative x, z, age (s), strength (0 = none)
    var ripples: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>,
                  SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) =
        (.zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero, .zero)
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

    /// Wave clock shared by the renderer and the water sim, so the drawn surface is the simulated one.
    static func waveTime(_ t: Double) -> Double { PlanetSurface.waveTime(t) }

    /// Swell table for buffer(4) of the ocean shaders this frame.
    static func waves(camera: DVec3, time: Double) -> [SIMD4<Float>] {
        PlanetSurface.gpuWaves(camera: camera, time: waveTime(time))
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
    /// `pixelAngle` = radians per pixel at the screen centre (2 / (proj[1][1] · height)).
    static func params(camera: DVec3, earthCentre: DVec3, time: Double, quality: Int, pixelAngle: Float) -> OceanParams {
        let rel = camera - earthCentre
        let alt = simd_length(rel) - PlanetSurface.radius
        let t = waveTime(time)
        let tr = tier(quality)
        // grid radius grows with altitude (keeps the displaced band in view), off above 8 km: flat sphere + normal only
        let L: Float = alt < 8_000 ? Float(max(1_500, min(abs(alt) * 6, 12_000))) : 0
        let amp = Float(1 - smoothstepd(2_000, 8_000, alt))
        // camera under water: below the local Gerstner surface over real ocean (never on land / the pad plane)
        let waveH = PlanetSurface.waveHeight(world: camera, time: t) * Double(amp)
        let under = alt < waveH + 0.05 && PlanetSurface.isOcean(rel)
        // far grid out past the horizon (distance to the sea-level horizon from this height, + margin)
        let horizon = (max(alt, 2) * (2 * PlanetSurface.radius + max(alt, 2))).squareRoot()
        let Lf: Float = L > 0 ? max(L * 1.05, Float(horizon * 1.15)) : 0
        var p = OceanParams(grid: SIMD4<Float>(L, Float(tr.rings), Float(tr.segments), 0.45),
                            wave: SIMD4<Float>(pixelAngle, Float(PlanetSurface.waveCount), Float(t.truncatingRemainder(dividingBy: 86_400)), Float(alt)),
                            misc: SIMD4<Float>(under ? 1 : 0, 15_000, amp, Float(max(waveH - alt, 0))))
        // patches: only beyond the grids; near grid: inside 0.995 L
        p.ring = SIMD4<Float>(0, L > 0 ? 0.995 * Lf : 0, 1e12, Lf)
        return p
    }

    /// The near grid's draw: horizontal distance [0, 0.995 L).
    static func nearGrid(_ p: OceanParams) -> OceanParams {
        var q = p
        q.ring = SIMD4<Float>(0, 0, 0.995 * p.grid.x, p.ring.w)
        return q
    }

    /// The far grid's draw: from just inside the near grid's edge (its inscribed polygon) to 0.995 of its own radius.
    static func farGrid(_ p: OceanParams) -> OceanParams {
        var q = p
        q.grid.x = p.ring.w
        q.ring = SIMD4<Float>(0.985 * p.grid.x, 0.995 * p.grid.x, 0.995 * p.ring.w, p.ring.w)
        return q
    }
}
