import Foundation
import simd
import CoreGraphics

/// Orbit camera: one-finger orbit, two-finger pan, pinch zoom. World positions in double precision.
final class OrbitCamera {
    var target = DVec3(0, 5.0, 0)
    var yaw: Double = 0.5
    var pitch: Double = 0.05
    var distance: Double = 15
    var fovY: Float = 0.92
    var near: Float = 0.05
    var far: Float = 60000
    var shake = DVec3.zero
    /// Vehicle-mounted camera pose (world eye, forward, up) — replaces the orbit while set.
    var override: (eye: DVec3, forward: DVec3, up: DVec3)? = nil
    var overrideFov: Float? = nil
    var maxDistance: Double = 120
    /// Round planet (world centre, radius) when the scene has one (TSR): the eye is kept above its surface instead of
    /// above the flat y = 0 ground (which only exists within ~30 km of the sites).
    var planet: (centre: DVec3, radius: Double)? = nil
    /// Orientation of the orbit frame: maps the camera's local "up" (+Y) to the local vertical at the target, so the
    /// orbit / pitch controls stay level with the horizon anywhere around a round Earth. Identity on the flat sites.
    var frame = simd_quatd(ix: 0, iy: 0, iz: 0, r: 1)

    /// Map view blend 0…1 (TSR): the rig moves the pivot from the vehicle toward the Earth's centre as the player
    /// zooms out, and the eye then sits `distance` beyond the planet's radius from that pivot, so one continuous
    /// pinch goes from the vehicle to a whole-Earth view that drags around the planet (no hard switch).
    var mapBlend: Double = 0
    var mapRadius: Double = 0
    /// Eased distance target (MAP button); any pinch cancels it.
    var distanceGoal: Double? = nil
    var pitchMin: Double = -0.35
    /// Closest zoom (the builder scales it with the craft size).
    var minDistance: Double = 2.5
    /// Flat-ground scenes: lowest eye height (world y). The builder lets the eye go down to the bay floor and look up.
    var floorY: Double = 0.25
    var pitchMax: Double = 1.45

    /// Pitch actually used: in the map the view lifts toward "above the vehicle" (≈ +1.2 rad at full blend) so the
    /// zoom-out keeps the vehicle under the camera instead of swinging it to the limb.
    var effectivePitch: Double { clampd(pitch + mapBlend * 1.2, -1.5, 1.5) }

    /// Distance from the pivot to the eye (orbit distance + the map blend's planet radius).
    var pivotDistance: Double { distance + mapBlend * mapRadius }

    /// Ease `distance` toward `distanceGoal` in log space (≈ 1.2 s for any range).
    func animate(dt: Double) {
        guard let g = distanceGoal else { return }
        let ld: Double = log(max(distance, 1e-3))
        let lg: Double = log(max(g, 1e-3))
        let k: Double = 1 - exp(-dt * 3.5)
        let next: Double = ld + (lg - ld) * k
        distance = clampd(exp(next), minDistance, maxDistance)
        if abs(lg - next) < 0.01 { distance = clampd(g, minDistance, maxDistance); distanceGoal = nil }
    }

    /// Local vertical (world) the camera treats as up.
    var upVector: DVec3 { simd_act(frame, DVec3(0, 1, 0)) }

    var eye: DVec3 {
        if let o = override { return o.eye }
        let pe = effectivePitch
        let cp = cos(pe)
        let local = DVec3(cp * sin(yaw), sin(pe), cp * cos(yaw))
        var e = target + simd_act(frame, local) * pivotDistance
        if let pl = planet {
            let rel = e - pl.centre
            let r = simd_length(rel)
            // above the real terrain / sea (PlanetSurface: the one height function the mesh, contact and nature use)
            let minR = r > 1 ? PlanetSurface.solidOrWaterRadius(rel / r) + 0.3 : pl.radius + 0.25
            if r < minR && r > 1 { e = pl.centre + rel * (minR / r) }
            // the flat site ground only exists near the pads: keep the eye above it there too
            let hx = e.x - pl.centre.x, hz = e.z - pl.centre.z
            if hx * hx + hz * hz < 30_000.0 * 30_000.0 && e.y > -2_000 { e.y = max(e.y, 0.25) }
        } else {
            e.y = max(e.y, floorY)
        }
        return e + shake
    }

    func orbit(dx: Double, dy: Double) {
        yaw -= dx * 0.008
        pitch = clampd(pitch + dy * 0.006, pitchMin, pitchMax)
        applyPivot()            // the view shift rotates with the camera; the pivot stays on the object
    }

    /// Orbit pivot (world): while set, swipes orbit AROUND this point (the vehicle's CoM, the engine on the
    /// stand) in a frame centred on it, and pinch zooms toward it. A two-finger pan is a screen-space shift of
    /// the view (`screenOffset`, metres along the camera's right / up), so it re-frames without moving the
    /// pivot: orbiting after a pan still circles the object. The site pan box is only used without a pivot.
    var followAnchor: DVec3? = nil
    var screenOffset = SIMD2<Double>(0, 0)
    var followPanRadius: Double = 40
    /// Site pan box (world) used without a pivot.
    var panCenter = DVec3(0, 30, 0)
    var panHalfExtent = DVec3(60, 30, 60)

    /// Camera right / up for the current yaw and pitch (independent of the target, so no feedback loop).
    private var basis: (right: DVec3, up: DVec3) {
        let pe = effectivePitch
        let cp = cos(pe)
        let back = simd_act(frame, DVec3(cp * sin(yaw), sin(pe), cp * cos(yaw)))       // pivot → eye
        let fwd = -back
        let right = simd_normalize(simd_cross(fwd, upVector))
        return (right, simd_cross(right, fwd))
    }

    private func applyPivot() {
        guard let a = followAnchor else { return }
        let b = basis
        target = a + b.right * screenOffset.x + b.up * screenOffset.y
    }

    func pan(dx: Double, dy: Double, viewHeight: Double) {
        let scale = distance * 2 * tan(Double(fovY) / 2) / max(viewHeight, 1)
        if followAnchor != nil {
            screenOffset += SIMD2(-dx, dy) * scale
            let l = simd_length(screenOffset)
            if l > followPanRadius { screenOffset *= followPanRadius / l }
            applyPivot()
            return
        }
        let fwd = simd_normalize(target - eye)
        let right = simd_normalize(simd_cross(fwd, DVec3(0, 1, 0)))
        let up = simd_cross(right, fwd)
        target += (-right * dx + up * dy) * scale
        let lo = panCenter - panHalfExtent, hi = panCenter + panHalfExtent
        target.x = clampd(target.x, lo.x, hi.x)
        target.y = clampd(target.y, max(lo.y, 0.5), hi.y)
        target.z = clampd(target.z, lo.z, hi.z)
    }

    /// Set / move the orbit pivot (the camera rig calls this every frame for a moving vehicle).
    func follow(_ anchor: DVec3) {
        followAnchor = anchor
        applyPivot()
    }

    func stopFollowing() {
        followAnchor = nil
        screenOffset = .zero
    }

    func zoom(scale: Double) {
        // far out (orbit views) one pinch covers more ground: exaggerate the gesture above 5 km
        distanceGoal = nil
        let s = max(scale, 0.01)
        let k: Double = distance > 5_000 ? 2.0 : 1.0
        distance = clampd(distance / pow(s, k), minDistance, maxDistance)
    }

    /// View matrix in camera-relative space (camera at origin) — avoids float precision loss far from origin.
    func viewMatrixRelative() -> float4x4 {
        if let o = override {
            return float4x4.lookAt(eye: .zero, center: o.forward.float, up: o.up.float)
        }
        let e = eye
        let f = (target + shake * 0.5 - e).float
        return float4x4.lookAt(eye: .zero, center: f, up: upVector.float)
    }

    func projection(aspect: Float) -> float4x4 {
        // near plane scales with the orbit distance so a 10 km flight keeps depth precision; mounted cameras sit close.
        // It is also kept under half the eye's height above the ground: zoomed out to hundreds of metres the near plane
        // was metres away while the eye, pushed down by a low orbit, rode 0.3 m above the ground, so the plane sliced
        // the ground and the pad's concrete in front of the camera and the analytic sea drawn behind everything showed
        // through (the "ocean under the ground" while turning or flying). Reversed-Z float depth keeps its precision
        // with a small near plane, so lowering it costs nothing.
        // reversed-Z, infinite far plane (see float4x4.perspectiveReversedInfinite): `far` is no longer a limit
        let n: Float = override != nil ? 0.05 : max(near, min(Float(distance) * 0.004, Float(clearance(eye)) * 0.5))
        return float4x4.perspectiveReversedInfinite(fovyRadians: overrideFov ?? fovY, aspect: aspect, near: n)
    }

    /// Height of the eye above the nearest ground it can sit on: the round planet's land / sea and, near the pads,
    /// the flat site ground at y = 0 (same rules as `eye`). Flat-ground scenes: height above `floorY`'s ground.
    private func clearance(_ e: DVec3) -> Double {
        guard let pl = planet else { return max(e.y, 0) }
        let rel = e - pl.centre
        let r = simd_length(rel)
        var c = r > 1 ? r - PlanetSurface.solidOrWaterRadius(rel / r) : Double.greatestFiniteMagnitude
        let hx = e.x - pl.centre.x, hz = e.z - pl.centre.z
        if hx * hx + hz * hz < 30_000.0 * 30_000.0 && e.y > -2_000 { c = min(c, e.y) }
        return max(c, 0)
    }

    /// World-space ray through a point in view coordinates (points, origin top-left).
    func ray(at p: CGPoint, viewSize: CGSize) -> Ray {
        let aspect = Float(viewSize.width / max(viewSize.height, 1))
        let ndc = SIMD2<Float>(Float(p.x / viewSize.width) * 2 - 1, 1 - Float(p.y / viewSize.height) * 2)
        let inv = (projection(aspect: aspect) * viewMatrixRelative()).inverse
        // reversed-Z: depth 1 = near plane, 0 = infinity (w = 0), so take the near plane and a mid depth
        let a = inv * Vec4(ndc.x, ndc.y, 1, 1)
        let b = inv * Vec4(ndc.x, ndc.y, 0.5, 1)
        let pa = Vec3(a.x, a.y, a.z) / a.w
        let pb = Vec3(b.x, b.y, b.z) / b.w
        let d = simd_normalize(pb - pa).double
        return Ray(origin: eye, direction: d)
    }
}
