import simd
import Foundation

/// Starbase-style "Mega Bay" high bay (Ren calls it the giga bay): the BUILDER's hangar, on the McGregor site next to
/// the vertical test stand (130 m east of it, the big door facing the stand). Corrugated steel cladding on a steel frame,
/// a full-height sliding door, bridge cranes, work platforms and light rows. It GROWS with the rocket: walls and door
/// are unit-height meshes scaled to the current bay height (corrugation ribs are vertical, and the cladding shader takes
/// its height coordinate from world y, uv.w = 2), and the roof / cranes / header ride on top at that height, so the
/// renderer animates the height without rebuilding anything.
/// Local frame: origin on the floor at the build-mount centre, the door wall faces −X (toward the stand).
enum MegaBayMesh {
    /// World position of the local origin (McGregor flat site: test stand at the world origin).
    static let center = DVec3(130, 0, -20)
    /// Interior half extents: depth (x) and width (z).
    static let halfDepth: Float = 22
    static let halfWidth: Float = 24
    static let doorHalfWidth: Float = 15
    static let headerHeight: Float = 6
    /// Build mount: the craft's root base sits on its ring (like a launch mount), so engines hang free below it.
    static let mountHeight: Double = 6
    static let mountRadius: Float = 4.6
    static let minHeight: Double = 40
    static let maxHeight: Double = 220

    /// Bay height for a rocket whose top is `top` m above the floor: ≥ 14 m headroom above it (crane hook clearance),
    /// in 5 m steps (the engine animates between them).
    static func height(forRocketTop top: Double) -> Double {
        let want: Double = top + 16
        let stepped: Double = (want / 5).rounded(.up) * 5
        return min(max(stepped, minHeight), maxHeight)
    }

    // MARK: materials
    static let cladding = Material(baseColor: Vec3(0.82, 0.83, 0.84), metallic: 0.85, roughness: 0.36, kind: .corrugated)
    static let frame = Material(baseColor: Vec3(0.36, 0.37, 0.38), metallic: 0.0, roughness: 0.55, kind: .paint)
    static let craneYellow = Material(baseColor: Vec3(0.86, 0.62, 0.08), metallic: 0.0, roughness: 0.5, kind: .paint)
    static let floorConcrete = Material(baseColor: Vec3(0.50, 0.49, 0.46), metallic: 0.0, roughness: 0.8, kind: .concrete)
    static let doorPanel = Material(baseColor: Vec3(0.88, 0.88, 0.87), metallic: 0.6, roughness: 0.4, kind: .corrugated)
    static let light = Material(baseColor: Vec3(0.9, 0.9, 0.9), metallic: 0, roughness: 0.5, kind: .emissive, emissive: Vec3(16, 15.4, 14.6))
    static let marking = Material(baseColor: Vec3(0.85, 0.72, 0.10), metallic: 0, roughness: 0.6, kind: .paint)

    /// Corrugated sheet of unit height (y 0…1), width w along x, facing +Z; uv.w = 2 → the shader uses world y.
    static func unitWall(width: Float, period: Float = 0.25, amplitude: Float = 0.03) -> MeshData {
        var m = MeshData()
        let cols = max(8, Int(width / period * 6))
        let k = 2 * Float.pi / period
        for i in 0...cols {
            let x = -width / 2 + Float(i) / Float(cols) * width
            let s = sinf(k * x)
            let shaped = tanhf(2.2 * s) / tanhf(2.2)
            let dz = amplitude * shaped
            let th = tanhf(2.2 * s)
            let dshape = (2.2 * k * cosf(k * x)) * (1 - th * th) / tanhf(2.2)
            let n = simd_normalize(Vec3(-amplitude * dshape, 0, 1))
            for y in [Float(0), 1] {
                m.vertices.append(Vertex(position: Vec4(x, y, dz, 1), normal: Vec4(n, shaped * 0.5 + 0.5), uv: Vec4(x, y, 0, 2)))
            }
        }
        for i in 0..<UInt32(cols) {
            let a = i * 2
            m.indices += [a, a + 2, a + 1, a + 1, a + 2, a + 3]
        }
        return m
    }

    /// Wall panel of width w centred at `c` (floor level) facing `facing` (unit, horizontal).
    private static func wall(_ m: inout MeshData, width: Float, at c: Vec3, facing: Vec3) {
        let ang = atan2f(facing.x, facing.z)                       // +Z → facing
        m.append(unitWall(width: width), transform: float4x4(translation: c) * float4x4(rotationAxis: Vec3(0, 1, 0), angle: ang))
    }

    // MARK: walls (unit height; draw scaled to the bay height)

    /// Cladding: `inner` faces the inside (always drawn), else the outside (hidden while building so the camera
    /// sees through the near walls: dollhouse cutaway, the far walls' inner faces still show).
    static func walls(inner: Bool) -> [MeshPart] {
        let hx = halfDepth, hz = halfWidth, dw = doorHalfWidth
        let s: Float = inner ? -1 : 1           // facing sign (outward = +1)
        let off: Float = inner ? -0.05 : 0.05
        var clad = MeshData(), cols = MeshData()
        wall(&clad, width: 2 * hz, at: Vec3(hx + off, 0, 0), facing: Vec3(s, 0, 0))                 // back wall (+X)
        wall(&clad, width: 2 * hx, at: Vec3(0, 0, hz + off), facing: Vec3(0, 0, s))                 // +Z side
        wall(&clad, width: 2 * hx, at: Vec3(0, 0, -hz - off), facing: Vec3(0, 0, -s))               // −Z side
        let side = hz - dw
        for sz in [Float(-1), 1] {                                                                     // door wall pieces (−X)
            wall(&clad, width: side, at: Vec3(-hx - off, 0, sz * (dw + side / 2)), facing: Vec3(-s, 0, 0))
        }
        if inner {
            // steel frame columns inside, every 8 m, unit height
            var z: Float = -hz
            while z <= hz + 0.01 {
                cols.append(MeshBuilder.box(size: Vec3(0.8, 1, 0.8)), transform: float4x4(translation: Vec3(hx - 0.5, 0.5, z)))
                z += 8
            }
            var x: Float = -hx + 6
            while x < hx {
                for sz in [Float(-1), 1] {
                    cols.append(MeshBuilder.box(size: Vec3(0.8, 1, 0.8)), transform: float4x4(translation: Vec3(x, 0.5, sz * (hz - 0.5))))
                }
                x += 8
            }
            for sz in [Float(-1), 1] {                                                                 // door jambs
                cols.append(MeshBuilder.box(size: Vec3(1.4, 1, 1.4)), transform: float4x4(translation: Vec3(-hx, 0.5, sz * (dw + 0.7))))
            }
        }
        var parts = [MeshPart(name: inner ? "bayCladIn" : "bayCladOut", data: clad, material: cladding)]
        if !cols.vertices.isEmpty { parts.append(MeshPart(name: "bayColumns", data: cols, material: frame)) }
        return parts
    }

    /// Sliding door leaves (unit height; draw scaled to height − header), slid open outside the door wall, plus their
    /// external guide gantries.
    static func doors() -> [MeshPart] {
        let hx = halfDepth, dw = doorHalfWidth
        var leaves = MeshData(), frames = MeshData()
        for sz in [Float(-1), 1] {
            let zc = sz * (dw + dw / 2 + 0.6)
            leaves.append(unitWall(width: dw, period: 0.6, amplitude: 0.05),
                          transform: float4x4(translation: Vec3(-hx - 2.2, 0, zc)) * float4x4(rotationAxis: Vec3(0, 1, 0), angle: -.pi / 2))
            leaves.append(unitWall(width: dw, period: 0.6, amplitude: 0.05),
                          transform: float4x4(translation: Vec3(-hx - 1.6, 0, zc)) * float4x4(rotationAxis: Vec3(0, 1, 0), angle: .pi / 2))
            // guide gantry: two posts outside the leaves
            for dz in [Float(-dw / 2 - 0.8), dw / 2 + 0.8] {
                frames.append(MeshBuilder.box(size: Vec3(0.7, 1, 0.7)), transform: float4x4(translation: Vec3(-hx - 4.0, 0.5, zc + dz)))
            }
        }
        return [
            MeshPart(name: "bayDoors", data: leaves, material: doorPanel),
            MeshPart(name: "bayDoorFrames", data: frames, material: frame),
        ]
    }

    // MARK: top (origin = top of the walls; draw translated to the bay height)

    static func top(inner: Bool) -> [MeshPart] {
        let hx = halfDepth, hz = halfWidth, dw = doorHalfWidth, hh = headerHeight
        var roof = MeshData(), steel = MeshData(), crane = MeshData(), lights = MeshData(), clad = MeshData()
        if inner {
            roof.append(MeshBuilder.plane(minX: -hx, maxX: hx, minZ: -hz, maxZ: hz, y: -0.05, normalUp: false))
            // roof trusses across the width every 6 m
            var x: Float = -hx + 3
            while x < hx {
                steel.append(MeshBuilder.beam(from: Vec3(x, -0.4, -hz), to: Vec3(x, -0.4, hz), width: 0.5))
                steel.append(MeshBuilder.beam(from: Vec3(x, -3.0, -hz), to: Vec3(x, -3.0, hz), width: 0.35))
                var z: Float = -hz
                while z < hz - 0.1 {
                    steel.append(MeshBuilder.beam(from: Vec3(x, -3.0, z), to: Vec3(x, -0.4, z + 3), width: 0.12))
                    steel.append(MeshBuilder.beam(from: Vec3(x, -0.4, z + 3), to: Vec3(x, -3.0, z + 6), width: 0.12))
                    z += 6
                }
                // light rows hanging under the trusses
                var lz: Float = -hz + 6
                while lz < hz - 3 {
                    lights.append(MeshBuilder.box(size: Vec3(0.6, 0.1, 2.6)), transform: float4x4(translation: Vec3(x, -3.6, lz)))
                    steel.append(MeshBuilder.box(size: Vec3(0.8, 0.2, 2.8)), transform: float4x4(translation: Vec3(x, -3.45, lz)))
                    lz += 8
                }
                x += 6
            }
            // two bridge cranes on runway beams along the side walls, girders across the bay, trolleys + hooks
            for sz in [Float(-1), 1] {
                steel.append(MeshBuilder.box(size: Vec3(2 * hx, 1.0, 0.8)), transform: float4x4(translation: Vec3(0, -5.0, sz * (hz - 1.2))))
            }
            for xc in [Float(-8), 9] {
                crane.append(MeshBuilder.box(size: Vec3(1.6, 1.8, 2 * hz - 2)), transform: float4x4(translation: Vec3(xc, -4.1, 0)))
                crane.append(MeshBuilder.box(size: Vec3(3.4, 1.2, 3.0)), transform: float4x4(translation: Vec3(xc, -5.6, xc < 0 ? 4 : -6)))
                let hookZ: Float = xc < 0 ? 4 : -6
                for dz in [Float(-0.5), 0.5] {
                    steel.append(MeshBuilder.beam(from: Vec3(xc, -6.2, hookZ + dz), to: Vec3(xc, -13.5, hookZ + dz), width: 0.05))
                }
                crane.append(MeshBuilder.box(size: Vec3(1.2, 1.4, 1.6)), transform: float4x4(translation: Vec3(xc, -14.2, hookZ)))
            }
            // door header (inside face)
            clad.append(MeshBuilder.box(size: Vec3(0.6, hh, 2 * dw)), transform: float4x4(translation: Vec3(-hx + 0.3, -hh / 2, 0)))
        } else {
            roof.append(MeshBuilder.plane(minX: -hx - 0.3, maxX: hx + 0.3, minZ: -hz - 0.3, maxZ: hz + 0.3, y: 0.05))
            // parapet / cornice band and roof units
            for sz in [Float(-1), 1] {
                steel.append(MeshBuilder.box(size: Vec3(2 * hx + 0.8, 1.2, 0.4)), transform: float4x4(translation: Vec3(0, 0.6, sz * (hz + 0.2))))
            }
            for sx in [Float(-1), 1] {
                steel.append(MeshBuilder.box(size: Vec3(0.4, 1.2, 2 * hz + 0.8)), transform: float4x4(translation: Vec3(sx * (hx + 0.2), 0.6, 0)))
            }
            for i in 0..<3 {
                steel.append(MeshBuilder.box(size: Vec3(3, 1.6, 2.4)), transform: float4x4(translation: Vec3(-10 + Float(i) * 10, 0.85, 8)))
            }
            // exterior door header over the opening
            clad.append(MeshBuilder.box(size: Vec3(0.8, hh, 2 * dw + 2)), transform: float4x4(translation: Vec3(-hx - 0.3, -hh / 2, 0)))
            // door-track beam across the top of the leaves
            steel.append(MeshBuilder.box(size: Vec3(1.0, 0.9, 4 * dw + 6)), transform: float4x4(translation: Vec3(-hx - 2.6, -hh + 0.4, 0)))
        }
        var parts: [MeshPart] = [
            MeshPart(name: inner ? "bayCeiling" : "bayRoof", data: roof, material: frame, castsShadow: false),
            MeshPart(name: "bayTopSteel", data: steel, material: frame, castsShadow: false),
            MeshPart(name: "bayHeader", data: clad, material: doorPanel, castsShadow: !inner),
        ]
        if !crane.vertices.isEmpty { parts.append(MeshPart(name: "bayCranes", data: crane, material: craneYellow, castsShadow: false)) }
        if !lights.vertices.isEmpty { parts.append(MeshPart(name: "bayLights", data: lights, material: light, castsShadow: false)) }
        return parts
    }

    // MARK: work platform (one level; drawn at every 10 m up the back wall and the two sides)

    static func platform() -> [MeshPart] {
        let hx = halfDepth, hz = halfWidth
        var grate = MeshData(), rail = MeshData()
        grate.append(MeshBuilder.box(size: Vec3(3.0, 0.15, 2 * hz - 4)), transform: float4x4(translation: Vec3(hx - 2.0, 0, 0)))
        for sz in [Float(-1), 1] {
            grate.append(MeshBuilder.box(size: Vec3(2 * hx - 8, 0.15, 2.4)), transform: float4x4(translation: Vec3(2, 0, sz * (hz - 1.7))))
        }
        // railings along the inner edges
        rail.append(MeshBuilder.beam(from: Vec3(hx - 3.5, 1.1, -hz + 3), to: Vec3(hx - 3.5, 1.1, hz - 3), width: 0.06))
        rail.append(MeshBuilder.beam(from: Vec3(hx - 3.5, 0.55, -hz + 3), to: Vec3(hx - 3.5, 0.55, hz - 3), width: 0.04))
        var z: Float = -hz + 3
        while z <= hz - 3 {
            rail.append(MeshBuilder.beam(from: Vec3(hx - 3.5, 0, z), to: Vec3(hx - 3.5, 1.1, z), width: 0.05))
            z += 2.5
        }
        for sz in [Float(-1), 1] {
            rail.append(MeshBuilder.beam(from: Vec3(-hx + 6, 1.1, sz * (hz - 2.9)), to: Vec3(hx - 3.5, 1.1, sz * (hz - 2.9)), width: 0.06))
        }
        return [
            MeshPart(name: "bayPlatform", data: grate, material: frame, castsShadow: false),
            MeshPart(name: "bayRail", data: rail, material: craneYellow, castsShadow: false),
        ]
    }

    // MARK: floor, build mount, apron, road to the stand (static)

    static func ground() -> [MeshPart] {
        let hx = halfDepth, hz = halfWidth
        var floor = MeshData(), mount = MeshData(), marks = MeshData(), apron = MeshData()
        floor.append(MeshBuilder.box(size: Vec3(2 * hx + 1, 0.3, 2 * hz + 1)), transform: float4x4(translation: Vec3(0, 0.0, 0)))
        // apron in front of the door + road west to the test-stand apron (the stand is at local (−130, 0, 20))
        apron.append(MeshBuilder.plane(minX: -hx - 40, maxX: -hx, minZ: -hz - 4, maxZ: hz + 4, y: 0.06))
        apron.append(MeshBuilder.plane(minX: -112, maxX: -hx - 40, minZ: 13, maxZ: 27, y: 0.06))
        // build mount: six legs, a ring deck at mountHeight, hold-down clamps
        let mh = Float(mountHeight), mr = mountRadius
        for i in 0..<6 {
            let a = Float(i) / 6 * 2 * .pi
            let p = Vec3(sinf(a) * mr, 0, cosf(a) * mr)
            mount.append(MeshBuilder.box(size: Vec3(0.9, mh, 0.9)), transform: float4x4(translation: Vec3(p.x, mh / 2, p.z)))
            mount.append(MeshBuilder.box(size: Vec3(0.5, 0.8, 1.0)), transform: float4x4(translation: Vec3(p.x * 0.86, mh + 0.4, p.z * 0.86))
                         * float4x4(rotationAxis: Vec3(0, 1, 0), angle: a))
        }
        mount.append(MeshBuilder.lathe([SIMD2(mr + 0.6, mh), SIMD2(mr + 0.6, mh - 1.2), SIMD2(mr - 1.0, mh - 1.2), SIMD2(mr - 1.0, mh)], segments: 72))
        mount.append(MeshBuilder.lathe([SIMD2(mr - 1.0, mh), SIMD2(mr + 0.6, mh)], segments: 72))
        // floor markings: yellow circle around the mount + safety lines to the door
        marks.append(MeshBuilder.torus(major: mr + 3, minor: 0.08, majorSegments: 96, minorSegments: 3), transform: float4x4(translation: Vec3(0, 0.15, 0)))
        for sz in [Float(-1), 1] {
            marks.append(MeshBuilder.box(size: Vec3(2 * hx - 2, 0.02, 0.15)), transform: float4x4(translation: Vec3(0, 0.16, sz * (hz - 4))))
        }
        return [
            MeshPart(name: "bayFloor", data: floor, material: floorConcrete),
            MeshPart(name: "bayApron", data: apron, material: Material(baseColor: Vec3(0.48, 0.46, 0.42), metallic: 0, roughness: 0.85, kind: .concrete)),
            MeshPart(name: "bayMount", data: mount, material: frame),
            MeshPart(name: "bayMarks", data: marks, material: marking, castsShadow: false),
        ]
    }

    /// Whether a world point is inside the bay interior (camera clamp).
    static func interiorContains(_ p: DVec3, height: Double) -> Bool {
        let l = p - center
        return abs(l.x) < Double(halfDepth) && abs(l.z) < Double(halfWidth) && l.y > 0 && l.y < height
    }
}
