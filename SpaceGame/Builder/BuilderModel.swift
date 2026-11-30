import Foundation

/// Builder data model. Every dimension is real metres and every mass is real kilograms, matching the game's
/// engine data in parts.json (Raptor 3: 3.10 m tall, 1.33 m exit, 2.745 MN sea level, 1525 kg).
/// Vehicle base sits on the pad at y = 0; the bay and the 3D vehicle are built from these numbers.

/// Propellant combinations. The engine sets the vehicle's propellant and every tank follows it.
enum Propellant: String, CaseIterable, Identifiable {
    case methalox, kerolox, hydrolox
    var id: String { rawValue }

    var title: String {
        switch self {
        case .methalox: return "Methalox"
        case .kerolox: return "Kerolox"
        case .hydrolox: return "Hydrolox"
        }
    }

    var formula: String {
        switch self {
        case .methalox: return "CH₄ / LOX"
        case .kerolox: return "RP-1 / LOX"
        case .hydrolox: return "LH₂ / LOX"
        }
    }

    /// Oxidiser-to-fuel mass ratio at the engine's operating point.
    var mixtureRatio: Double {
        switch self {
        case .methalox: return 3.6
        case .kerolox: return 2.56
        case .hydrolox: return 6.0
        }
    }

    /// Real densities (kg/m³): LOX 1141, CH₄ 423 (liquid, ~112 K), RP-1 810, LH₂ 71.
    /// Mixture density is mass / volume for one kilogram-mixture at the mixture ratio.
    var mixtureDensity: Double {
        let lox = 1141.0
        let fuel: Double = {
            switch self {
            case .methalox: return 423
            case .kerolox: return 810
            case .hydrolox: return 71
            }
        }()
        let o = mixtureRatio, f = 1.0
        let volume = o / lox + f / fuel
        return (o + f) / volume
    }

    /// Vacuum specific impulse, seconds (nominal for each combination).
    var vacuumIsp: Double {
        switch self {
        case .methalox: return 380
        case .kerolox: return 340
        case .hydrolox: return 450
        }
    }
}

enum BuilderKind: String { case tank, engine, nose }

enum EngineKind: String { case raptor3, raptor3vac }

struct StackPart: Identifiable, Equatable {
    let id: UUID
    var kind: BuilderKind
    var name: String
    var engine: EngineKind?
    var x: Float            // centre offset from the vehicle axis, m
    var bottom: Float       // height of the part's base above the pad, m
    var width: Float        // diameter, m
    var height: Float       // length, m
    var top: Float { bottom + height }

    init(kind: BuilderKind, name: String, engine: EngineKind? = nil, x: Float = 0, bottom: Float = 0, width: Float, height: Float) {
        self.id = UUID()
        self.kind = kind
        self.name = name
        self.engine = engine
        self.x = x
        self.bottom = bottom
        self.width = width
        self.height = height
    }

    /// Tank: stainless, Ø up to 9 m (the TV-1 and TSR diameter).
    static func tank(width: Float, height: Float) -> StackPart {
        StackPart(kind: .tank, name: "Tank Ø\(Int(width)) m", width: width, height: height)
    }

    /// Engines take their size from parts.json: exit diameter is the drawn width, height is the real engine height.
    static func engine(_ e: EngineKind) -> StackPart {
        switch e {
        case .raptor3:
            return StackPart(kind: .engine, name: "Raptor 3", engine: e, width: 1.33, height: 3.10)
        case .raptor3vac:
            return StackPart(kind: .engine, name: "Raptor Vac", engine: e, width: 2.50, height: 4.40)
        }
    }

    static func nose() -> StackPart {
        StackPart(kind: .nose, name: "Nose cone", width: 9, height: 8)
    }

    /// Real mass and thrust of an engine (parts.json values; the vac variant uses the physics-side numbers).
    var engineMassKg: Double { engine == .raptor3vac ? 2100 : 1525 }
    var engineThrustN: Double { 2_745_000 }
}

enum BuilderLimits {
    /// Snap grid (1 m). Free mode turns it off; part-to-part welding still happens.
    static let grid: Float = 1
    /// Distance at which parts weld onto each other (m).
    static let snapRange: Float = 0.9
    static let tankWidth: ClosedRange<Float> = 3...9
    static let tankHeight: ClosedRange<Float> = 2...40
    /// Tank structure mass as a fraction of its propellant capacity (real tanks run around 3–6 %).
    static let structureFraction: Double = 0.05
}

/// Real-scale vehicle numbers computed from the part list.
struct BuilderStats {
    var heightM: Double = 0
    var diameterM: Double = 0
    var dryMassKg: Double = 0
    var propellantKg: Double = 0
    var thrustN: Double = 0            // sea-level thrust of every engine
    var vacuumThrustN: Double = 0
    var deltaVms: Double = 0           // vacuum Tsiolkovsky, using the propellant's vacuum Isp
    var thrustToWeight: Double = 0     // at liftoff, sea level, g0 = 9.80665

    static func compute(parts: [StackPart], propellant: Propellant) -> BuilderStats {
        var s = BuilderStats()
        guard !parts.isEmpty else { return s }
        let lo = parts.map(\.bottom).min() ?? 0
        let hi = parts.map(\.top).max() ?? 0
        s.heightM = Double(hi - lo)
        s.diameterM = Double(parts.map(\.width).max() ?? 0)
        let density = propellant.mixtureDensity
        for p in parts {
            switch p.kind {
            case .tank:
                let r = Double(p.width) / 2, h = Double(p.height)
                let propMass = Double.pi * r * r * h * density
                s.propellantKg += propMass
                s.dryMassKg += propMass * BuilderLimits.structureFraction
            case .nose:
                // conical shell: lateral area π·r·slant, at ~5 kg/m² of composite skin
                let r = Double(p.width) / 2, h = Double(p.height)
                let slant = (r * r + h * h).squareRoot()
                s.dryMassKg += Double.pi * r * slant * 5
            case .engine:
                s.dryMassKg += p.engineMassKg
                s.thrustN += p.engineThrustN
                s.vacuumThrustN += p.engineThrustN * 1.12
            }
        }
        let m0 = s.dryMassKg + s.propellantKg
        if s.dryMassKg > 0, m0 > s.dryMassKg {
            s.deltaVms = propellant.vacuumIsp * 9.80665 * log(m0 / s.dryMassKg)
        }
        let weight = m0 * 9.80665
        s.thrustToWeight = weight > 0 ? s.thrustN / weight : 0
        return s
    }
}

final class BuilderModel: ObservableObject {
    @Published private(set) var parts: [StackPart] = []
    @Published var propellant: Propellant = .methalox
    @Published var gridOn = true
    @Published var selected: UUID?

    var stats: BuilderStats { BuilderStats.compute(parts: parts, propellant: propellant) }
    var height: Float { Float(stats.heightM) }
    var width: Float { Float(stats.diameterM) }
    var hasEngine: Bool { parts.contains { $0.kind == .engine } }

    func part(_ id: UUID?) -> StackPart? {
        guard let id else { return nil }
        return parts.first { $0.id == id }
    }

    /// Plain-language prompt for the editor (nil when the stack is complete).
    var warning: String? {
        if parts.isEmpty { return "Add a tank, then an engine for the bottom" }
        if !hasEngine { return "Add an engine for the bottom stage" }
        if let lowest = parts.min(by: { $0.bottom < $1.bottom }), lowest.kind != .engine {
            return "The engine should be the bottom stage"
        }
        return nil
    }

    /// Adds a part on the stack: engines go under the lowest part, everything else on top. Returns its id.
    @discardableResult
    func add(_ template: StackPart) -> UUID {
        var p = template
        if p.kind == .engine {
            let lo = parts.map(\.bottom).min() ?? 0
            p.x = parts.first { $0.bottom == lo }?.x ?? 0
            p.bottom = lo - p.height
        } else {
            let hi = parts.map(\.top).max() ?? 0
            p.x = parts.first { $0.top == hi }?.x ?? 0
            p.bottom = hi
        }
        parts.append(p)
        normalize()
        selected = p.id
        return p.id
    }

    /// Moves a part. Returns true when it welded onto another part on this move.
    @discardableResult
    func move(_ id: UUID, toX x: Float, bottom b: Float) -> Bool {
        guard let i = parts.firstIndex(where: { $0.id == id }) else { return false }
        var nx = x, nb = b
        if gridOn { nx = snapGrid(nx); nb = snapGrid(nb) }
        let me = parts[i]
        var candidates: [(dist: Float, x: Float, bottom: Float)] = []
        for (j, q) in parts.enumerated() where j != i {
            // only weld where the two parts overlap across the axis
            guard abs(nx - q.x) < (me.width + q.width) / 2 - 0.5 else { continue }
            let onTop = abs(nb - q.top)
            if onTop < BuilderLimits.snapRange { candidates.append((onTop, q.x, q.top)) }
            let below = abs(nb + me.height - q.bottom)
            if below < BuilderLimits.snapRange { candidates.append((below, q.x, q.bottom - me.height)) }
        }
        var snapped = false
        if let best = candidates.min(by: { $0.dist < $1.dist }) {
            nx = best.x
            nb = best.bottom
            snapped = true
        }
        parts[i].x = nx
        parts[i].bottom = max(nb, 0)
        return snapped
    }

    /// Changes a tank's or nose's length (m) with its base fixed. Parts welded on top move with it.
    func resizeHeight(_ id: UUID, to newHeight: Float) {
        guard let i = parts.firstIndex(where: { $0.id == id }), parts[i].kind != .engine else { return }
        var h = clamp(newHeight, BuilderLimits.tankHeight)
        if gridOn { h = snapGrid(h) }
        let old = parts[i]
        let delta = h - old.height
        guard abs(delta) > 0.0001 else { return }
        parts[i].height = h
        carryAbove(id: id, fromTop: old.top, x: old.x, delta: delta)
    }

    /// Changes a tank's diameter (m), keeping its centre on the axis.
    func resizeWidth(_ id: UUID, to newWidth: Float) {
        guard let i = parts.firstIndex(where: { $0.id == id }), parts[i].kind != .engine else { return }
        var w = clamp(newWidth, BuilderLimits.tankWidth)
        if gridOn { w = snapGrid(w) }
        parts[i].width = w
    }

    func remove(_ id: UUID) {
        parts.removeAll { $0.id == id }
        if selected == id { selected = nil }
        normalize()
    }

    /// Parts stacked on `fromTop` on the same axis move by `delta` (recursive up the stack).
    private func carryAbove(id: UUID, fromTop: Float, x: Float, delta: Float) {
        for j in parts.indices where parts[j].id != id && abs(parts[j].bottom - fromTop) < 0.05 && abs(parts[j].x - x) < 0.05 {
            let oldTop = parts[j].top
            parts[j].bottom += delta
            carryAbove(id: parts[j].id, fromTop: oldTop, x: parts[j].x, delta: delta)
        }
    }

    /// Keeps the lowest part on the pad after adds and removals.
    private func normalize() {
        guard let lo = parts.map(\.bottom).min(), abs(lo) > 0.0001 else { return }
        for i in parts.indices { parts[i].bottom -= lo }
    }

    private func snapGrid(_ v: Float) -> Float { (v / BuilderLimits.grid).rounded() * BuilderLimits.grid }

    private func clamp(_ v: Float, _ r: ClosedRange<Float>) -> Float { min(max(v, r.lowerBound), r.upperBound) }
}
