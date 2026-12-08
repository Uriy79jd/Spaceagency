import Foundation
import simd

// Craft save format, migrations and validation (sim core: Foundation + simd only; headless-tested by
// work/hardening/tests/saves). CraftStore (CraftLibrary.swift) does the file handling on top of this.
//
// Schema history
//   v0  unversioned: either a bare `Craft` JSON object (the first saves) or the build-190 `SavedCraftFile`
//       ({version: 1, name, savedAt, craft, partCount, massKg, deltaV, stages}) — neither has `schemaVersion`.
//   v1  `CraftSaveEnvelope`: {schemaVersion: 1, kind: "craft", name, savedAt, craft, summary?}.
// Adding v2: bump `CraftSaveEnvelope.currentSchema`, append a `(from: 1) { … }` step to `CraftSaveFormat.migrations`
// that rewrites the JSON dictionary in place, and keep every older step: a v0 file then walks v0 → v1 → v2.

/// Top-level on-disk envelope (schema v1).
struct CraftSaveEnvelope: Codable {
    static let currentSchema = 1
    static let kindCraft = "craft"

    struct Summary: Codable, Equatable {
        var partCount: Int
        var massKg: Double
        var deltaV: Double
        var stages: Int
    }

    var schemaVersion: Int = CraftSaveEnvelope.currentSchema
    var kind: String = CraftSaveEnvelope.kindCraft
    var name: String
    var savedAt: Date
    var craft: Craft
    /// Informational only (the list recomputes from the craft); optional so a missing summary never fails a load.
    var summary: Summary?
}

enum CraftSaveError: Error, Equatable, CustomStringConvertible {
    case notJSON
    case unrecognized                      // valid JSON, but no known save shape
    case newerSchema(Int)                  // written by a newer app: leave the file alone
    case migrationFailed(Int)
    case decodeFailed(String)
    case invalid(String)                   // failed validation beyond repair

    var description: String {
        switch self {
        case .notJSON: return "not JSON"
        case .unrecognized: return "unrecognized save"
        case .newerSchema(let v): return "schema v\(v) is newer than this app (v\(CraftSaveEnvelope.currentSchema))"
        case .migrationFailed(let v): return "migration from v\(v) failed"
        case .decodeFailed(let m): return "decode failed: \(m)"
        case .invalid(let m): return "invalid: \(m)"
        }
    }

    /// Whether the file should be quarantined (corrupt) rather than left in place.
    var isCorruption: Bool {
        if case .newerSchema = self { return false }
        return true
    }
}

/// A successfully read save: the craft after migration + validation, and what was done to it.
struct CraftLoadResult {
    var envelope: CraftSaveEnvelope
    /// Schema version found on disk (0 = unversioned).
    var sourceSchema: Int
    /// Repairs applied by validation (empty = the file was clean).
    var repairs: [String]
    var migrated: Bool { sourceSchema < CraftSaveEnvelope.currentSchema }
}

enum CraftSaveFormat {
    typealias JSONObject = [String: Any]

    /// Migration steps, each taking a JSON object at schema `from` to `from + 1` in place.
    static let migrations: [(from: Int, step: (inout JSONObject) throws -> Void)] = [
        (from: 0, step: migrateV0toV1),
    ]

    /// v0 → v1: wrap a bare craft, or re-key a SavedCraftFile, into the envelope.
    static func migrateV0toV1(_ obj: inout JSONObject) throws {
        if let craft = obj["craft"] as? JSONObject {
            // build-190 SavedCraftFile
            var out: JSONObject = [:]
            out["schemaVersion"] = 1
            out["kind"] = CraftSaveEnvelope.kindCraft
            out["name"] = (obj["name"] as? String) ?? (craft["name"] as? String) ?? "Untitled"
            out["savedAt"] = obj["savedAt"] ?? 0.0                     // JSONEncoder default date: seconds since 2001
            out["craft"] = craft
            if let pc = obj["partCount"] as? NSNumber, let m = obj["massKg"] as? NSNumber,
               let dv = obj["deltaV"] as? NSNumber, let st = obj["stages"] as? NSNumber,
               m.doubleValue.isFinite, dv.doubleValue.isFinite {
                out["summary"] = ["partCount": pc.intValue, "massKg": m.doubleValue, "deltaV": dv.doubleValue,
                                  "stages": st.intValue] as JSONObject
            }
            obj = out
        } else if obj["parts"] != nil || obj["nextID"] != nil {
            // bare Craft
            var out: JSONObject = [:]
            out["schemaVersion"] = 1
            out["kind"] = CraftSaveEnvelope.kindCraft
            out["name"] = (obj["name"] as? String) ?? "Untitled"
            out["savedAt"] = 0.0
            out["craft"] = obj
            obj = out
        } else {
            throw CraftSaveError.unrecognized
        }
    }

    /// Schema version of a decoded JSON object (0 = unversioned).
    static func schemaVersion(of obj: JSONObject) -> Int {
        if let v = obj["schemaVersion"] as? Int { return v }
        if let n = obj["schemaVersion"] as? NSNumber {
            let d = n.doubleValue
            if d.isFinite, d == d.rounded(), abs(d) < 1e6 { return Int(d) }
            return -1
        }
        if obj["schemaVersion"] != nil { return -1 }
        return 0
    }

    /// Bytes → migrated, validated envelope. `fallbackDate` stands in for a v0 bare craft's missing save date.
    static func decode(_ data: Data, fallbackDate: Date? = nil) -> Result<CraftLoadResult, CraftSaveError> {
        guard let any = try? JSONSerialization.jsonObject(with: data, options: []),
              var obj = any as? JSONObject else { return .failure(.notJSON) }
        let source = schemaVersion(of: obj)
        if source > CraftSaveEnvelope.currentSchema { return .failure(.newerSchema(source)) }
        if source < 0 { return .failure(.unrecognized) }
        var v = source
        while v < CraftSaveEnvelope.currentSchema {
            guard let m = migrations.first(where: { $0.from == v }) else { return .failure(.migrationFailed(v)) }
            do { try m.step(&obj) } catch let e as CraftSaveError { return .failure(e) } catch { return .failure(.migrationFailed(v)) }
            v += 1
            obj["schemaVersion"] = v
        }
        // current-schema files decode from the original bytes (exact numbers); migrated ones from the rewritten JSON
        let migrated: Data
        if source == CraftSaveEnvelope.currentSchema {
            migrated = data
        } else {
            guard JSONSerialization.isValidJSONObject(obj),
                  let d = try? JSONSerialization.data(withJSONObject: obj, options: []) else {
                return .failure(.migrationFailed(source))
            }
            migrated = d
        }
        var env: CraftSaveEnvelope
        do { env = try JSONDecoder().decode(CraftSaveEnvelope.self, from: migrated) } catch {
            return .failure(.decodeFailed(String(describing: error).prefix(160).description))
        }
        if env.kind != CraftSaveEnvelope.kindCraft { return .failure(.unrecognized) }
        if source == 0, let d = fallbackDate, env.savedAt.timeIntervalSinceReferenceDate == 0 { env.savedAt = d }
        switch CraftValidator.validate(env.craft) {
        case .failure(let e): return .failure(e)
        case .success(let fixed):
            env.craft = fixed.craft
            env.name = fixed.craft.name
            if !env.savedAt.timeIntervalSinceReferenceDate.isFinite { env.savedAt = Date(timeIntervalSinceReferenceDate: 0) }
            return .success(CraftLoadResult(envelope: env, sourceSchema: source, repairs: fixed.repairs))
        }
    }

    /// Envelope → bytes (pretty, sorted keys: diff-friendly). Fails (never writes NaN) when the craft is not encodable.
    static func encode(_ env: CraftSaveEnvelope) -> Data? {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? enc.encode(env)
    }
}

/// Structural + numeric validation of a craft, with repair of small problems and rejection of large ones.
enum CraftValidator {
    /// Hard limits (safety bounds, wider than the builder's own ranges so legit designs are never clamped).
    static let maxParts = 4_000
    static let diameterRange: ClosedRange<Double> = 0.05...50
    static let heightRange: ClosedRange<Double> = 0.01...200
    static let skirtRange: ClosedRange<Double> = 0...50
    static let payloadRange: ClosedRange<Double> = 0...10_000_000
    static let gimbalRange: ClosedRange<Double> = 0...45
    static let positionLimit: Double = 2_000
    /// More than this fraction of parts unreachable from the root = too damaged to repair (fall back to .bak).
    static let maxDroppedFraction = 0.5

    struct Fixed {
        var craft: Craft
        var repairs: [String]
    }

    static func validate(_ input: Craft) -> Result<Fixed, CraftSaveError> {
        var c = input
        var repairs: [String] = []

        let cleanName = CraftStore.clean(c.name)
        if cleanName != c.name { c.name = cleanName; repairs.append("name cleaned") }
        if c.parts.count > maxParts { return .failure(.invalid("\(c.parts.count) parts > \(maxParts)")) }

        // 1. duplicate ids: keep the first, drop the rest
        var seen = Set<Int>()
        let beforeDup = c.parts.count
        c.parts = c.parts.filter { seen.insert($0.id).inserted }
        if c.parts.count != beforeDup { repairs.append("\(beforeDup - c.parts.count) duplicate part id(s) dropped") }

        // 2. tree: exactly one root; keep what is reachable from it (drops dangling parents, cycles, extra roots)
        if !c.parts.isEmpty {
            let roots = c.parts.filter { $0.parent == nil }
            guard let root = roots.first else { return .failure(.invalid("no root part (parent cycle)")) }
            var children: [Int: [Int]] = [:]
            for p in c.parts { if let par = p.parent, par != p.id { children[par, default: []].append(p.id) } }
            var reachable = Set<Int>([root.id])
            var queue = [root.id]
            var qi = 0
            while qi < queue.count {
                let cur = queue[qi]
                qi += 1
                for ch in children[cur] ?? [] where reachable.insert(ch).inserted { queue.append(ch) }
            }
            let dropped = c.parts.count - reachable.count
            if dropped > 0 {
                let frac: Double = Double(dropped) / Double(c.parts.count)
                if frac > maxDroppedFraction {
                    return .failure(.invalid("\(dropped) of \(c.parts.count) parts detached from the root"))
                }
                c.parts.removeAll { !reachable.contains($0.id) }
                repairs.append("\(dropped) detached part(s) dropped (dangling parent / cycle / extra root)")
            }
            // root first (Craft.root is the first parentless part; keep the file order otherwise)
            if let ri = c.parts.firstIndex(where: { $0.id == root.id }), ri != 0 {
                let r = c.parts.remove(at: ri)
                c.parts.insert(r, at: 0)
            }
        }

        // 3. per-part fields
        for i in c.parts.indices {
            var p = c.parts[i]
            let before = p
            fixPart(&p)
            if p != before { repairs.append("part \(p.id): out-of-range values repaired") }
            c.parts[i] = p
        }

        // 4. counters and action groups
        let maxID = c.parts.map { $0.id }.max() ?? 0
        if c.nextID <= maxID { c.nextID = maxID + 1; repairs.append("nextID raised") }
        let maxSym = c.parts.compactMap { $0.symmetryGroup }.max() ?? 0
        if c.nextSymmetry <= maxSym { c.nextSymmetry = maxSym + 1; repairs.append("nextSymmetry raised") }
        var seenActions = Set<Int>()
        let beforeActions = c.actions.count
        c.actions = c.actions.filter { seenActions.insert($0.id).inserted }
        if c.actions.count != beforeActions { repairs.append("duplicate action id(s) dropped") }
        let live = Set(c.parts.map { $0.id })
        for i in c.actions.indices {
            let n = c.actions[i].parts.count
            var seenP = Set<Int>()
            c.actions[i].parts = c.actions[i].parts.filter { live.contains($0) && seenP.insert($0).inserted }
            if c.actions[i].parts.count != n { repairs.append("action \(c.actions[i].id): missing part refs removed") }
            if c.actions[i].name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                c.actions[i].name = "Action \(c.actions[i].id)"
                repairs.append("action \(c.actions[i].id): empty name")
            }
        }
        let maxAction = c.actions.map { $0.id }.max() ?? 0
        if c.nextActionID <= maxAction { c.nextActionID = maxAction + 1; repairs.append("nextActionID raised") }
        c.syncInterior()                 // interior parts (build 194) fitted into their tanks after any repair above
        return .success(Fixed(craft: c, repairs: repairs))
    }

    private static func finite(_ v: Double, _ fallback: Double) -> Double { v.isFinite ? v : fallback }

    private static func clamp(_ v: Double, _ r: ClosedRange<Double>, _ fallback: Double) -> Double {
        guard v.isFinite else { return fallback }
        return min(max(v, r.lowerBound), r.upperBound)
    }

    /// Angle wrapped into (-2π, 2π); non-finite → 0.
    private static func angle(_ a: Double) -> Double {
        guard a.isFinite else { return 0 }
        return a.truncatingRemainder(dividingBy: 2 * Double.pi)
    }

    static func fixPart(_ p: inout CraftPart) {
        p.diameter = clamp(p.diameter, diameterRange, 5.8)
        p.height = clamp(p.height, heightRange, 10)
        p.aftSkirt = clamp(p.aftSkirt, skirtRange, 0)
        p.forwardSkirt = clamp(p.forwardSkirt, skirtRange, 0)
        p.fill = clamp(p.fill, 0...1, 1)
        p.payloadMass = clamp(p.payloadMass, payloadRange, 5_000)
        p.roll = angle(p.roll)
        if let g = p.gimbalLimit { p.gimbalLimit = g.isFinite ? min(max(g, gimbalRange.lowerBound), gimbalRange.upperBound) : nil }
        if p.kind == .engine && p.engine == nil { p.engine = .raptor3 }
        // the root has no parent and attaches as .root; every other part needs a real attachment
        if p.parent == nil {
            p.attach = .root
        } else {
            switch p.attach {
            case .root:
                p.attach = .stackTop
            case .stackTop, .stackBottom:
                break
            case .surface(let theta, let y):
                p.attach = .surface(theta: angle(theta), y: clamp(y, -positionLimit...positionLimit, 0))
            case .mount(let r, let theta):
                p.attach = .mount(radius: clamp(r, 0...diameterRange.upperBound, 0), theta: angle(theta))
            case .interior(let y, let off, let theta):
                // fitted into its tank by Craft.syncInterior (decode); here only the numbers are made sane
                p.attach = .interior(y: clamp(y, -positionLimit...positionLimit, 0), offset: clamp(off, 0...diameterRange.upperBound, 0),
                                     theta: angle(theta))
            case .free(let pos, let rot):
                let lim = positionLimit
                let fp = DVec3(clamp(pos.x, -lim...lim, 0), clamp(pos.y, -lim...lim, 0), clamp(pos.z, -lim...lim, 0))
                var q = rot
                let n2: Double = q.x * q.x + q.y * q.y + q.z * q.z + q.w * q.w
                if !n2.isFinite || n2 < 1e-12 {
                    q = SIMD4<Double>(0, 0, 0, 1)
                } else if abs(n2 - 1) > 1e-6 {          // leave float-dust norms alone (no spurious "repair")
                    let inv: Double = 1 / n2.squareRoot()
                    q = q * inv
                }
                p.attach = .free(position: fp, rotation: q)
            }
        }
    }
}
