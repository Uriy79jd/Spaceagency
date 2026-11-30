import simd
import Foundation

/// Giga Bay: a large open-front assembly building beside the outdoor test stand (Starship Giga Bay style).
///
/// World frame matches the outdoor stand: the stand centre (the pad) is at the origin, +Y up. The bay sits on
/// the +X side with its open face looking back at the pad, so the stand stays fully visible from the flight camera.
/// Sizing follows the vehicle it is built for:
///   - the open face keeps a baseline of 30 m from the pad centre (the apron ends at 18 m, the grass at 30 m),
///     and every metre of vehicle height above 30 m adds 0.2 m of standoff for fall and blast margin;
///   - the bay widens and the roof rises to clear the vehicle top by 15 m.
enum GigaBay {
    /// Depth of the bay from the open face to the back wall.
    static let depth: Float = 60

    /// Distance from the pad centre to the open face (never less than 30 m).
    static func standoff(vehicleHeight h: Float) -> Float { 30 + 0.2 * max(0, h - 30) }
    /// X of the bay centre (where the builder's vehicle stands).
    static func centreX(vehicleHeight h: Float) -> Float { standoff(vehicleHeight: h) + depth / 2 }
    /// Width of the bay across the stand line.
    static func width(vehicleHeight h: Float) -> Float { 48 + 0.4 * max(0, h - 30) }
    /// Roof (clear) height. At least 30 m, and always 15 m above the vehicle top.
    static func roofHeight(vehicleHeight h: Float) -> Float { max(30, h + 15) }

    static func build(vehicleHeight h: Float) -> [MeshPart] {
        let g = standoff(vehicleHeight: h)
        let w = width(vehicleHeight: h)
        let roof = roofHeight(vehicleHeight: h)
        let far = g + depth
        let halfW = w / 2
        let midX = g + depth / 2

        // floor slab
        var floor = MeshData()
        floor.append(MeshBuilder.box(size: Vec3(depth, 0.4, w)), transform: float4x4(translation: Vec3(midX, 0.2, 0)))

        // corrugated walls: the back wall faces the open front (−X), the side walls face into the bay
        var walls = MeshData()
        walls.append(HangarMesh.corrugatedWall(width: w, height: roof),
                     transform: float4x4(translation: Vec3(far, 0, 0)) * float4x4(rotationAxis: Vec3(0, 1, 0), angle: -.pi / 2))
        walls.append(HangarMesh.corrugatedWall(width: depth, height: roof),
                     transform: float4x4(translation: Vec3(midX, 0, -halfW)))
        walls.append(HangarMesh.corrugatedWall(width: depth, height: roof),
                     transform: float4x4(translation: Vec3(midX, 0, halfW)) * float4x4(rotationAxis: Vec3(0, 1, 0), angle: .pi))

        // steel: roof girders, transverse trusses, wall columns
        var structure = MeshData()
        for z in [-halfW, 0, halfW] {
            structure.append(MeshBuilder.beam(from: Vec3(g, roof, z), to: Vec3(far, roof, z), width: 0.6))
        }
        for x in stride(from: g, through: far, by: 8) {
            structure.append(MeshBuilder.beam(from: Vec3(x, roof, -halfW), to: Vec3(x, roof, halfW), width: 0.45))
        }
        for x in stride(from: g, through: far, by: 10) {
            for z in [-halfW, halfW] {
                structure.append(MeshBuilder.beam(from: Vec3(x, 0, z), to: Vec3(x, roof, z), width: 0.5))
            }
        }
        for z in stride(from: -halfW, through: halfW, by: 10) {
            structure.append(MeshBuilder.beam(from: Vec3(far, 0, z), to: Vec3(far, roof, z), width: 0.5))
        }

        return [
            MeshPart(name: "bayFloor", data: floor, material: .concrete),
            MeshPart(name: "bayWalls", data: walls, material: .corrugated),
            MeshPart(name: "bayStructure", data: structure, material: .structureGray),
        ]
    }
}
