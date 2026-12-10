import Foundation
import simd

/// Scanned scrub tree (Poly Haven tree_small_02, CC0; credits in CREDITS.md), baked offline by
/// Tools/TreeBake/bake_tree.py into `Resources/Trees/tree_small_02.tmsh`: four REAL-geometry LODs (no billboards)
/// in one vertex / index stream. Foundation-only parser; Renderer+Trees uploads it and draws it instanced
/// (Trees.metal, asset path). If the file is missing or malformed, `load` returns nil and the renderer keeps the
/// procedural `TreeMesh` + impostor path.
///
/// File (little-endian): "TMSH", u32 version (1), u32 vertexCount, u32 indexCount, u32 lodCount, f32×6 bounds,
/// lodCount × u32×6 (wood first index, wood index count, leaf first index, leaf index count, error µm, vertices used),
/// vertexCount × 32-byte records, indexCount × u16.
/// Record: f32×3 position (m, trunk base at the origin) · i16×3 normal (snorm) · u8 part (0 trunk, 1 twig, 2 leaf)
/// · u8 random · u16×2 uv (/16384) · u16 AO (/65535) · u16 sway (/65535) · u32 reserved.
/// Expanded to `Vertex`: position.w = AO, normal.w = part, uv = (u, v, sway weight, random).
struct TreeAssetData {
    struct LOD {
        var woodStart: Int
        var woodCount: Int
        var leafStart: Int
        var leafCount: Int
        var vertices: Int
        /// Geometric error against LOD 0 (m at model scale; p99 symmetric surface distance of wood + opaque leaf texels).
        /// The renderer switches to this LOD only where it projects under ~1 px (screen-space error).
        var error: Float
        var triangles: Int { (woodCount + leafCount) / 3 }
    }
    var vertices: [Vertex]
    var indices: [UInt16]
    var lods: [LOD]
    var boundsLo: Vec3
    var boundsHi: Vec3

    static let recordSize = 32
    static let headerSize = 44
    static let lodEntrySize = 24

    static func load(url: URL) -> TreeAssetData? {
        guard let d = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return parse(d)
    }

    static func parse(_ d: Data) -> TreeAssetData? {
        let bytes = [UInt8](d)
        guard bytes.count >= headerSize, bytes[0] == 0x54, bytes[1] == 0x4D, bytes[2] == 0x53, bytes[3] == 0x48 else { return nil }
        func u16(_ o: Int) -> UInt16 {
            let lo = UInt16(bytes[o])
            let hi = UInt16(bytes[o + 1]) << 8
            return lo | hi
        }
        func u32(_ o: Int) -> Int {
            let lo = UInt32(u16(o))
            let hi = UInt32(u16(o + 2)) << 16
            return Int(lo | hi)
        }
        func f32(_ o: Int) -> Float { Float(bitPattern: UInt32(u32(o))) }
        func s16(_ o: Int) -> Float { max(Float(Int16(bitPattern: u16(o))) / 32767, -1) }
        let version = u32(4), nv = u32(8), ni = u32(12), nl = u32(16)
        guard version == 1, nv > 0, nv < 65_536, ni > 0, ni % 3 == 0, nl > 0, nl <= 8 else { return nil }
        let lodBase = headerSize
        let vBase = lodBase + nl * lodEntrySize
        let iBase = vBase + nv * recordSize
        guard bytes.count >= iBase + ni * 2 else { return nil }
        var lods: [LOD] = []
        for l in 0..<nl {
            let o = lodBase + l * lodEntrySize
            let lod = LOD(woodStart: u32(o), woodCount: u32(o + 4), leafStart: u32(o + 8), leafCount: u32(o + 12), vertices: u32(o + 20),
                          error: Float(u32(o + 16)) * 1e-6)
            guard lod.woodStart + lod.woodCount <= ni, lod.leafStart + lod.leafCount <= ni,
                  lod.woodCount % 3 == 0, lod.leafCount % 3 == 0 else { return nil }
            lods.append(lod)
        }
        var verts: [Vertex] = []
        verts.reserveCapacity(nv)
        for i in 0..<nv {
            let o = vBase + i * recordSize
            let p = Vec3(f32(o), f32(o + 4), f32(o + 8))
            let n = Vec3(s16(o + 12), s16(o + 14), s16(o + 16))
            let part = Float(bytes[o + 18])
            let rnd = Float(bytes[o + 19]) / 255
            let uv = SIMD2<Float>(Float(u16(o + 20)), Float(u16(o + 22))) / 16384
            let ao = Float(u16(o + 24)) / 65535
            let sway = Float(u16(o + 26)) / 65535
            let nl2 = simd_length(n)
            let nn = nl2 > 1e-6 ? n / nl2 : Vec3(0, 1, 0)
            verts.append(Vertex(position: Vec4(p, ao), normal: Vec4(nn, part), uv: Vec4(uv.x, uv.y, sway, rnd)))
        }
        var idx = [UInt16](repeating: 0, count: ni)
        for i in 0..<ni {
            let v = u16(iBase + i * 2)
            if Int(v) >= nv { return nil }
            idx[i] = v
        }
        let lo = Vec3(f32(20), f32(24), f32(28)), hi = Vec3(f32(32), f32(36), f32(40))
        return TreeAssetData(vertices: verts, indices: idx, lods: lods, boundsLo: lo, boundsHi: hi)
    }
}

/// KTX 1.1 container (block-compressed textures with a baked mip chain; Tools/TreeBake writes ASTC sRGB).
/// Foundation-only parse; the renderer maps `glInternalFormat` to an MTLPixelFormat and uploads each level.
struct KTX1Image {
    var glInternalFormat: Int
    var width: Int
    var height: Int
    var levels: [Data]

    static func load(url: URL) -> KTX1Image? {
        guard let d = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
        return parse(d)
    }

    static func parse(_ d: Data) -> KTX1Image? {
        let magic: [UInt8] = [0xAB, 0x4B, 0x54, 0x58, 0x20, 0x31, 0x31, 0xBB, 0x0D, 0x0A, 0x1A, 0x0A]
        guard d.count >= 64, [UInt8](d.prefix(12)) == magic else { return nil }
        let b = [UInt8](d)
        func u32(_ o: Int) -> Int {
            let b0 = UInt32(b[o]), b1 = UInt32(b[o + 1]) << 8
            let b2 = UInt32(b[o + 2]) << 16, b3 = UInt32(b[o + 3]) << 24
            return Int(b0 | b1 | b2 | b3)
        }
        guard u32(12) == 0x0403_0201 else { return nil }             // little-endian files only (we write them)
        let fmt = u32(28), w = u32(36), h = u32(40)
        let faces = u32(52), mips = max(u32(56), 1), kv = u32(60)
        guard faces == 1, w > 0, h > 0, mips <= 16 else { return nil }
        var o = 64 + kv
        var levels: [Data] = []
        for _ in 0..<mips {
            guard o + 4 <= b.count else { return nil }
            let n = u32(o)
            o += 4
            guard n > 0, o + n <= b.count else { return nil }
            levels.append(d.subdata(in: d.startIndex + o ..< d.startIndex + o + n))
            o += (n + 3) & ~3
        }
        return KTX1Image(glInternalFormat: fmt, width: w, height: h, levels: levels)
    }

    /// ASTC block footprint for a KHR_texture_compression_astc_ldr internal format (linear or sRGB), else nil.
    var astcBlock: (w: Int, h: Int, srgb: Bool)? {
        switch glInternalFormat {
        case 0x93B0: return (4, 4, false)
        case 0x93B2: return (5, 5, false)
        case 0x93B4: return (6, 6, false)
        case 0x93B7: return (8, 8, false)
        case 0x93D0: return (4, 4, true)
        case 0x93D2: return (5, 5, true)
        case 0x93D4: return (6, 6, true)
        case 0x93D7: return (8, 8, true)
        default: return nil
        }
    }
}
