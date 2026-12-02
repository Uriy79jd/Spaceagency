import Foundation

// Craft save / load (Ren 2026-12-02, build 190): named designs as JSON in Application Support/Crafts, the built-in
// presets (TSR, read-only), and the autosaved working craft on the builder floor. Foundation only: the builder, the
// start chooser and the load list all read this one store.

/// One saved design on disk: the craft plus a summary for the list (recomputed on save; the list never trusts an
/// old summary over the craft itself).
struct SavedCraftFile: Codable {
    var version = 1
    var name: String
    var savedAt: Date
    var craft: Craft
    var partCount = 0
    var massKg: Double = 0
    var deltaV: Double = 0
    var stages = 0
}

/// A row of the load list.
struct CraftEntry: Identifiable, Equatable {
    var id: String                    // file key ("builtin.tsr" for presets)
    var name: String
    var date: Date?
    var partCount: Int
    var massKg: Double
    var deltaV: Double
    var stages: Int
    var builtIn: Bool
}

enum CraftStore {
    static let builtInPrefix = "builtin."

    private static var dir: URL? {
        guard let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        let d = base.appendingPathComponent("Crafts", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// File key for a name: case-insensitive, so "My Rocket" and "my rocket" are the same save.
    static func key(_ name: String) -> String {
        let safe = name.lowercased().map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" }
        return String(safe)
    }
    private static func url(_ key: String) -> URL? { dir?.appendingPathComponent(key + ".craft.json") }

    static func clean(_ name: String) -> String {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "Untitled" : String(t.prefix(32))
    }

    // MARK: built-in presets

    static var builtIns: [(key: String, craft: Craft)] { [(builtInPrefix + "tsr", Craft.tsr())] }

    // MARK: list / load

    static func entry(key: String, craft c: Craft, date: Date?, builtIn: Bool) -> CraftEntry {
        let st = c.stats()
        return CraftEntry(id: key, name: c.name, date: date, partCount: c.parts.count, massKg: st.totalMass,
                          deltaV: st.totalDeltaV, stages: st.stages.count, builtIn: builtIn)
    }

    /// Presets first, then saved designs newest first.
    static func list() -> [CraftEntry] {
        var out: [CraftEntry] = builtIns.map { entry(key: $0.key, craft: $0.craft, date: nil, builtIn: true) }
        var mine: [CraftEntry] = []
        if let d = dir, let files = try? FileManager.default.contentsOfDirectory(atPath: d.path) {
            for f in files where f.hasSuffix(".craft.json") {
                let k = String(f.dropLast(".craft.json".count))
                guard let file = read(k) else { continue }
                mine.append(entry(key: k, craft: file.craft, date: file.savedAt, builtIn: false))
            }
        }
        mine.sort { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        out.append(contentsOf: mine)
        return out
    }

    private static func read(_ key: String) -> SavedCraftFile? {
        guard let u = url(key), let data = try? Data(contentsOf: u) else { return nil }
        if let f = try? JSONDecoder().decode(SavedCraftFile.self, from: data) { return f }
        // older saves were a bare Craft
        guard let c = try? JSONDecoder().decode(Craft.self, from: data) else { return nil }
        let date = (try? FileManager.default.attributesOfItem(atPath: u.path)[.modificationDate] as? Date) ?? nil
        return SavedCraftFile(name: c.name, savedAt: date ?? Date(), craft: c)
    }

    static func load(key: String) -> Craft? {
        if let b = builtIns.first(where: { $0.key == key }) { return b.craft }
        return read(key)?.craft
    }

    static func exists(_ name: String) -> Bool {
        guard let u = url(key(name)) else { return false }
        return FileManager.default.fileExists(atPath: u.path)
    }

    // MARK: save / rename / delete / duplicate

    /// Saves under the craft's name (overwrites a save with the same name: the UI confirms first).
    @discardableResult
    static func save(_ c: Craft) -> Bool {
        var craft = c
        craft.name = clean(c.name)
        let st = craft.stats()
        let f = SavedCraftFile(name: craft.name, savedAt: Date(), craft: craft, partCount: craft.parts.count,
                               massKg: st.totalMass, deltaV: st.totalDeltaV, stages: st.stages.count)
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let u = url(key(craft.name)), let data = try? enc.encode(f) else { return false }
        return (try? data.write(to: u, options: .atomic)) != nil
    }

    static func delete(key: String) {
        guard !key.hasPrefix(builtInPrefix), let u = url(key) else { return }
        try? FileManager.default.removeItem(at: u)
    }

    /// Rename a saved design (false: a preset, or the new name is taken by another save).
    @discardableResult
    static func rename(key: String, to newName: String) -> Bool {
        guard !key.hasPrefix(builtInPrefix), var f = read(key) else { return false }
        let n = clean(newName)
        let nk = Self.key(n)
        if nk != key && exists(n) { return false }
        f.craft.name = n
        guard save(f.craft) else { return false }
        if nk != key { delete(key: key) }
        return true
    }

    /// Copy of a design (presets too) saved as "Name copy" / "Name copy 2" …; returns the new name.
    @discardableResult
    static func duplicate(key: String) -> String? {
        guard var c = load(key: key) else { return nil }
        c.name = uniqueName(c.name + " copy")
        return save(c) ? c.name : nil
    }

    static func uniqueName(_ base: String) -> String {
        let b = clean(base)
        if !exists(b) && !builtIns.contains(where: { $0.craft.name.lowercased() == b.lowercased() }) { return b }
        var i = 2
        while exists("\(b) \(i)") { i += 1 }
        return "\(b) \(i)"
    }

    // MARK: working craft (autosave on every builder edit; restored by "Continue")

    static func saveCurrent(_ c: Craft, source: String?) {
        guard let data = try? JSONEncoder().encode(c) else { return }
        let d = UserDefaults.standard
        d.set(data, forKey: "builderCraft")
        d.set(source, forKey: "builderCraftSource")
    }
    static func loadCurrent() -> (craft: Craft, source: String?)? {
        guard let data = UserDefaults.standard.data(forKey: "builderCraft"),
              let c = try? JSONDecoder().decode(Craft.self, from: data) else { return nil }
        return (c, UserDefaults.standard.string(forKey: "builderCraftSource"))
    }
}
