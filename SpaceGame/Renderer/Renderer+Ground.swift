import Metal
import ImageIO
import CoreGraphics
import Foundation

/// Ground detail texture arrays (tools/ground/gen_ground.py): 8 tileable layers, each an albedo (sRGB JPEG) and a
/// normal + height map (linear PNG: R,G normal x,y, B height). Layers: 0 grass, 1 dry grass, 2 dirt, 3 sand, 4 rock,
/// 5 gravel, 6 old cracked concrete, 7 forest floor. Terrain.metal (GroundMaterials.h) blends them close up with
/// height-blending and parallax depth; PBR kind 16 (pad concrete) mixes in the old cracked concrete.
/// Shipped at 1024 px; devices with less than ~6 GB of memory get them halved to 512 (same look, softer up close).
extension Renderer {
    static let groundLayerCount = 8

    func loadGroundTextures() {
        let big = !isSimulator && ProcessInfo.processInfo.physicalMemory >= 5_500_000_000
        let size = big ? 1024 : 512
        groundAlbedo = makeGroundArray(prefix: "ground_alb_", ext: "jpg", size: size, srgb: true, flat: [110, 100, 80, 255])
        groundNormalHeight = makeGroundArray(prefix: "ground_nh_", ext: "png", size: size, srgb: false, flat: [128, 128, 128, 255])
    }

    /// Bind the two arrays at fragment texture indices `alb` and `alb + 1`.
    func bindGroundTextures(_ enc: MTLRenderCommandEncoder, at alb: Int) {
        if let t = groundAlbedo { enc.setFragmentTexture(t, index: alb) }
        if let t = groundNormalHeight { enc.setFragmentTexture(t, index: alb + 1) }
    }

    private func makeGroundArray(prefix: String, ext: String, size: Int, srgb: Bool, flat: [UInt8]) -> MTLTexture? {
        let n = Renderer.groundLayerCount
        var images: [[UInt8]] = []
        for i in 0..<n {
            guard let url = Bundle.main.url(forResource: "\(prefix)\(i)", withExtension: ext),
                  let px = Renderer.decodeRGBA(url: url, size: size) else {
                logOnce("groundtex." + prefix, "ground texture \(prefix)\(i).\(ext) missing: flat fallback")
                return makeFlatArray(srgb: srgb, flat: flat)
            }
            images.append(px)
        }
        let d = MTLTextureDescriptor()
        d.textureType = .type2DArray
        d.pixelFormat = srgb ? .rgba8Unorm_srgb : .rgba8Unorm
        d.width = size; d.height = size; d.arrayLength = n
        d.mipmapLevelCount = Int(log2(Double(size))) + 1
        d.usage = .shaderRead
        d.storageMode = .private
        let rowBytes = size * 4, sliceBytes = rowBytes * size
        guard let tex = device.makeTexture(descriptor: d),
              let staging = device.makeBuffer(length: sliceBytes * n, options: .storageModeShared),
              let cb = queue.makeCommandBuffer(), let blit = cb.makeBlitCommandEncoder() else {
            return makeFlatArray(srgb: srgb, flat: flat)
        }
        let dst = staging.contents()
        for (i, px) in images.enumerated() {
            px.withUnsafeBytes { src in
                if let b = src.baseAddress { memcpy(dst + i * sliceBytes, b, min(src.count, sliceBytes)) }
            }
            blit.copy(from: staging, sourceOffset: i * sliceBytes, sourceBytesPerRow: rowBytes, sourceBytesPerImage: sliceBytes,
                      sourceSize: MTLSize(width: size, height: size, depth: 1),
                      to: tex, destinationSlice: i, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        }
        blit.generateMipmaps(for: tex)
        blit.endEncoding()
        cb.commit()
        cb.waitUntilCompleted()
        return tex
    }

    private func makeFlatArray(srgb: Bool, flat: [UInt8]) -> MTLTexture? {
        let n = Renderer.groundLayerCount
        let d = MTLTextureDescriptor()
        d.textureType = .type2DArray
        d.pixelFormat = srgb ? .rgba8Unorm_srgb : .rgba8Unorm
        d.width = 1; d.height = 1; d.arrayLength = n
        d.usage = .shaderRead
        d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        var px = flat
        for i in 0..<n {
            t.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, slice: i, withBytes: &px, bytesPerRow: 4, bytesPerImage: 4)
        }
        return t
    }

    /// Decode an image file to tightly packed RGBA8 at size × size, with no colour conversion (the sRGB space is the
    /// files' own, so albedo bytes stay sRGB-encoded and the normal / height bytes stay as written).
    static func decodeRGBA(url: URL, size: Int) -> [UInt8]? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
              let cs = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var px = [UInt8](repeating: 255, count: size * size * 4)
        let ok: Bool = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                                      space: cs, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.setBlendMode(.copy)
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: size, height: size))
            return true
        }
        if !ok { return nil }
        for i in stride(from: 3, to: px.count, by: 4) { px[i] = 255 }
        return px
    }
}
