import Foundation
import simd
import CoreGraphics

/// Orbit camera: one-finger orbit, two-finger pan, pinch zoom. World positions in double precision.
final class OrbitCamera {
    var target = DVec3(0, 5.4, 0)
    var yaw: Double = 0.62
    var pitch: Double = 0.10
    var distance: Double = 17
    var fovY: Float = 0.92
    var near: Float = 0.05
    var far: Float = 2000
    var shake = DVec3.zero

    var eye: DVec3 {
        let cp = cos(pitch)
        var e = target + distance * DVec3(cp * sin(yaw), sin(pitch), cp * cos(yaw))
        e.y = max(e.y, 0.25)
        return e + shake
    }

    func orbit(dx: Double, dy: Double) {
        yaw -= dx * 0.008
        pitch = clampd(pitch + dy * 0.006, -0.35, 1.45)
    }

    func pan(dx: Double, dy: Double, viewHeight: Double) {
        let fwd = simd_normalize(target - eye)
        let right = simd_normalize(simd_cross(fwd, DVec3(0, 1, 0)))
        let up = simd_cross(right, fwd)
        let scale = distance * 2 * tan(Double(fovY) / 2) / max(viewHeight, 1)
        target += (-right * dx + up * dy) * scale
        target.x = clampd(target.x, -30, 30)
        target.y = clampd(target.y, 0.5, 18)
        target.z = clampd(target.z, -14, 30)
    }

    func zoom(scale: Double) {
        distance = clampd(distance / max(scale, 0.01), 2.5, 70)
    }

    /// View matrix in camera-relative space (camera at origin) — avoids float precision loss far from origin.
    func viewMatrixRelative() -> float4x4 {
        let e = eye
        let f = (target + shake * 0.5 - e).float
        return float4x4.lookAt(eye: .zero, center: f, up: Vec3(0, 1, 0))
    }

    func projection(aspect: Float) -> float4x4 {
        float4x4.perspective(fovyRadians: fovY, aspect: aspect, near: near, far: far)
    }

    /// World-space ray through a point in view coordinates (points, origin top-left).
    func ray(at p: CGPoint, viewSize: CGSize) -> Ray {
        let aspect = Float(viewSize.width / max(viewSize.height, 1))
        let ndc = SIMD2<Float>(Float(p.x / viewSize.width) * 2 - 1, 1 - Float(p.y / viewSize.height) * 2)
        let inv = (projection(aspect: aspect) * viewMatrixRelative()).inverse
        let a = inv * Vec4(ndc.x, ndc.y, 0, 1)
        let b = inv * Vec4(ndc.x, ndc.y, 1, 1)
        let pa = Vec3(a.x, a.y, a.z) / a.w
        let pb = Vec3(b.x, b.y, b.z) / b.w
        let d = simd_normalize(pb - pa).double
        return Ray(origin: eye, direction: d)
    }
}
