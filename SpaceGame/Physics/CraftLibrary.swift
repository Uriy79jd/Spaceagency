import Foundation

// Craft save / load (Ren 2026-12-02, build 190): named designs as JSON in Application Support/Crafts, the built-in
// presets (TSR, read-only), and the autosaved working craft on the builder floor. Foundation only: the builder, the
// start chooser and the load list all read this one store.
//
// Reliability (engine-hardening round): every file is a versioned envelope (CraftSave.swift: schemaVersion,
// migrations v0 → v1, validation with repair / reject). Writes are atomic (temp file + rename) and keep the previous
// good save as `<key>.craft.json.bak`; a load that finds the file corrupt moves it aside as
// `<key>.craft.json.corrupt-<timestamp>` (never deleted) and restores the backup. A file from a newer app version is
// left untouched. The working craft (UserDefaults) gets the same treatment with `.bak` / `.corrupt` keys.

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

/// rename(2) at file scope (inside CraftStore the name resolves to its own `rename(key:to:)`); Darwin and Glibc
/// both come in through Foundation.
private func posixRename(_ from: String, _ to: String) -> Int32 { rename(from, to) }

enum CraftStore {
    static let builtInPrefix = "builtin."
    static let fileSuffix = ".craft.json"
    static let backupSuffix = ".craft.json.bak"
    static let corruptMarker = ".corrupt-"

    /// Tests point the store at a scratch directory (nil = Application Support/Crafts).
    static var directoryOverride: URL?
    /// Tests use their own defaults suite.
    static var defaults: UserDefaults = .standard

    private static var dir: URL? {
        let fm = FileManager.default
        let d: URL
        if let o = directoryOverride {
            d = o
        } else {
            guard let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
            d = base.appendingPathComponent("Crafts", isDirectory: true)
        }
        try? fm.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    /// File key for a name: case-insensitive, so "My Rocket" and "my rocket" are the same save.
    static func key(_ name: String) -> String {
        let safe = name.lowercased().map { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" ? $0 : "_" }
        return String(safe)
    }
    private static func url(_ key: String) -> URL? { dir?.appendingPathComponent(key + fileSuffix) }
    private static func backupURL(_ key: String) -> URL? { dir?.appendingPathComponent(key + backupSuffix) }

    static func clean(_ name: String) -> String {
        let t = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? "Untitled" : String(t.prefix(32))
    }

    // MARK: built-in presets

    static var builtIns: [(key: String, craft: Craft)] { [(builtInPrefix + "tsr", Craft.tsr())] }

    // MARK: recovery notices (main thread; the builder turns them into a toast)

    /// What the store had to do on the last reads, per key ("restored from backup", "repaired: …").
    private(set) static var notices: [String: String] = [:]
    /// The notice for `key`, cleared once taken.
    static func takeNotice(_ key: String) -> String? { notices.removeValue(forKey: key) }

    private static func log(_ m: String) { print("[CraftStore] \(m)") }

    // MARK: list / load

    static func entry(key: String, craft c: Craft, date: Date?, builtIn: Bool) -> CraftEntry {
        let st = c.stats()
        return CraftEntry(id: key, name: c.name, date: date, partCount: c.parts.count, massKg: st.totalMass,
                          deltaV: st.totalDeltaV, stages: st.stages.count, builtIn: builtIn)
    }

    /// Keys on disk: every primary file, plus any key that only has a backup left (recovered on read).
    private static func diskKeys() -> [String] {
        guard let d = dir, let files = try? FileManager.default.contentsOfDirectory(atPath: d.path) else { return [] }
        var keys = Set<String>()
        for f in files {
            if f.hasSuffix(fileSuffix) { keys.insert(String(f.dropLast(fileSuffix.count))) }
            else if f.hasSuffix(backupSuffix) { keys.insert(String(f.dropLast(backupSuffix.count))) }
        }
        return keys.sorted()
    }

    /// Presets first, then saved designs newest first.
    static func list() -> [CraftEntry] {
        var out: [CraftEntry] = builtIns.map { entry(key: $0.key, craft: $0.craft, date: nil, builtIn: true) }
        var mine: [CraftEntry] = []
        for k in diskKeys() {
            guard let r = read(k) else { continue }
            mine.append(entry(key: k, craft: r.envelope.craft, date: r.envelope.savedAt, builtIn: false))
        }
        mine.sort { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        out.append(contentsOf: mine)
        return out
    }

    private enum FileRead {
        case ok(CraftLoadResult, Data)
        case missing
        case failed(CraftSaveError)
    }

    private static func readFile(_ u: URL) -> FileRead {
        let fm = FileManager.default
        guard fm.fileExists(atPath: u.path) else { return .missing }
        guard let data = try? Data(contentsOf: u) else { return .failed(.notJSON) }
        let date = (try? fm.attributesOfItem(atPath: u.path)[.modificationDate] as? Date) ?? nil
        switch CraftSaveFormat.decode(data, fallbackDate: date) {
        case .success(let r): return .ok(r, data)
        case .failure(let e): return .failed(e)
        }
    }

    /// Move a corrupt file aside (never delete it). Returns false when it could not be moved (left in place).
    @discardableResult
    static func quarantine(_ u: URL, reason: String) -> Bool {
        let fm = FileManager.default
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = f.string(from: Date())
        var target = URL(fileURLWithPath: u.path + corruptMarker + stamp)
        var n = 2
        while fm.fileExists(atPath: target.path) {
            target = URL(fileURLWithPath: u.path + corruptMarker + stamp + "-\(n)")
            n += 1
        }
        do {
            try fm.moveItem(at: u, to: target)
            log("quarantined \(u.lastPathComponent) → \(target.lastPathComponent) (\(reason))")
            return true
        } catch {
            log("could not quarantine \(u.lastPathComponent) (\(reason)): \(error) — left in place")
            return false
        }
    }

    /// Read a saved design with recovery: primary → (corrupt: quarantine) → backup (restored as the primary).
    /// A file written by a newer app version is left alone and not loaded.
    static func read(_ key: String) -> CraftLoadResult? {
        guard let u = url(key), let b = backupURL(key) else { return nil }
        switch readFile(u) {
        case .ok(let r, _):
            if !r.repairs.isEmpty {
                notices[key] = "Repaired: " + r.repairs.joined(separator: "; ")
                log("\(key): repaired on load: \(r.repairs.joined(separator: "; "))")
            }
            return r
        case .failed(let e) where !e.isCorruption:
            log("\(key): not loaded (\(e)); file left untouched")
            return nil
        case .failed(let e):
            // keep the corrupt file for inspection; if it cannot be moved, do not overwrite it with the backup
            guard quarantine(u, reason: e.description) else { return nil }
        case .missing:
            break
        }
        switch readFile(b) {
        case .ok(let r, let data):
            // the backup becomes the primary again (its own .bak copy stays)
            do { try atomicWrite(data, to: u) } catch { log("\(key): backup loaded but not restored: \(error)") }
            notices[key] = "Restored from backup"
            log("\(key): restored from backup")
            return r
        case .failed(let e) where e.isCorruption:
            quarantine(b, reason: e.description)
            return nil
        case .failed, .missing:
            return nil
        }
    }

    static func load(key: String) -> Craft? {
        if let b = builtIns.first(where: { $0.key == key }) { return b.craft }
        return read(key)?.envelope.craft
    }

    static func exists(_ name: String) -> Bool {
        let k = key(name)
        guard let u = url(k), let b = backupURL(k) else { return false }
        let fm = FileManager.default
        return fm.fileExists(atPath: u.path) || fm.fileExists(atPath: b.path)
    }

    // MARK: atomic file writes

    /// Write `data` to a temp file in the same directory, flush it, then rename it over `target` (atomic replace).
    static func atomicWrite(_ data: Data, to target: URL) throws {
        let fm = FileManager.default
        let tmp = target.deletingLastPathComponent()
            .appendingPathComponent(".tmp-\(UUID().uuidString)-" + target.lastPathComponent)
        do {
            try data.write(to: tmp, options: [.withoutOverwriting])
            if let h = try? FileHandle(forWritingTo: tmp) {
                try? h.synchronize()                      // on disk before the rename makes it visible
                try? h.close()
            }
            // POSIX rename(2): atomic replace within one directory (the target is either the old or the new file,
            // never missing or partial). FileManager.replaceItemAt is avoided on purpose: its swift-corelibs
            // implementation can leave the target missing when it fails.
            if posixRename(tmp.path, target.path) != 0 {
                let code = errno
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(code),
                              userInfo: [NSFilePathErrorKey: target.path])
            }
        } catch {
            try? fm.removeItem(at: tmp)                   // only ever our own temp file
            throw error
        }
    }

    // MARK: save / rename / delete / duplicate

    /// Saves under the craft's name (overwrites a save with the same name: the UI confirms first). The previous
    /// good file becomes `.bak`; nothing is written unless the new bytes read back as a valid save.
    @discardableResult
    static func save(_ c: Craft) -> Bool {
        var craft = c
        craft.name = clean(c.name)
        switch CraftValidator.validate(craft) {
        case .failure(let e):
            log("save refused: \(e)")
            return false
        case .success(let fixed):
            if !fixed.repairs.isEmpty { log("save: repaired before writing: \(fixed.repairs.joined(separator: "; "))") }
            craft = fixed.craft
        }
        let st = craft.stats()
        let env = CraftSaveEnvelope(name: craft.name, savedAt: Date(), craft: craft,
                                    summary: .init(partCount: craft.parts.count, massKg: st.totalMass,
                                                   deltaV: st.totalDeltaV, stages: st.stages.count))
        guard let k = Optional(key(craft.name)), let u = url(k), let b = backupURL(k),
              let data = CraftSaveFormat.encode(env) else { return false }
        // round trip: never write bytes this app could not read back
        guard case .success = CraftSaveFormat.decode(data) else { log("save refused: round trip failed"); return false }
        // previous good save → .bak (a corrupt previous file is quarantined instead, so it never replaces a good .bak)
        switch readFile(u) {
        case .ok(_, let old):
            do { try atomicWrite(old, to: b) } catch { log("\(k): backup not written: \(error)") }
        case .failed(let e) where e.isCorruption:
            quarantine(u, reason: e.description)
        case .failed(let e):
            // a newer app's file: do not silently replace it
            log("save refused: existing \(k) is \(e)")
            return false
        case .missing:
            break
        }
        do {
            try atomicWrite(data, to: u)
            return true
        } catch {
            log("save failed: \(error)")
            return false
        }
    }

    /// The user deleted a design: the save and its backup go (quarantined copies stay for inspection).
    static func delete(key: String) {
        guard !key.hasPrefix(builtInPrefix), let u = url(key), let b = backupURL(key) else { return }
        try? FileManager.default.removeItem(at: u)
        try? FileManager.default.removeItem(at: b)
    }

    /// Rename a saved design (false: a preset, or the new name is taken by another save).
    @discardableResult
    static func rename(key: String, to newName: String) -> Bool {
        guard !key.hasPrefix(builtInPrefix), var c = read(key)?.envelope.craft else { return false }
        let n = clean(newName)
        let nk = Self.key(n)
        if nk != key && exists(n) { return false }
        c.name = n
        guard save(c) else { return false }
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

    static let currentKey = "builderCraft"
    static let currentBackupKey = "builderCraft.bak"
    static let currentCorruptKey = "builderCraft.corrupt"
    static let currentSourceKey = "builderCraftSource"
    /// Last working-craft bytes known good (written or loaded this session): becomes the .bak on the next autosave.
    private static var lastGoodCurrent: Data?

    static func saveCurrent(_ c: Craft, source: String?) {
        // compact envelope; a craft that does not encode (NaN) leaves the previous autosave in place
        let env = CraftSaveEnvelope(name: c.name, savedAt: Date(), craft: c, summary: nil)
        guard let data = try? JSONEncoder().encode(env) else { log("autosave skipped: craft not encodable"); return }
        let d = defaults
        if let prev = lastGoodCurrent, prev != data { d.set(prev, forKey: currentBackupKey) }
        d.set(data, forKey: currentKey)
        d.set(source, forKey: currentSourceKey)
        lastGoodCurrent = data
    }

    static func loadCurrent() -> (craft: Craft, source: String?)? {
        let d = defaults
        let source = d.string(forKey: currentSourceKey)
        if let data = d.data(forKey: currentKey) {
            switch CraftSaveFormat.decode(data) {
            case .success(let r):
                lastGoodCurrent = data
                if !r.repairs.isEmpty { log("working craft repaired: \(r.repairs.joined(separator: "; "))") }
                return (r.envelope.craft, source)
            case .failure(let e) where !e.isCorruption:
                log("working craft not loaded (\(e)); left untouched")
                return nil
            case .failure(let e):
                // keep the bad bytes (never delete), then fall back to the previous autosave
                d.set(data, forKey: currentCorruptKey)
                log("working craft corrupt (\(e)); kept under \(currentCorruptKey)")
            }
        }
        guard let bak = d.data(forKey: currentBackupKey), case .success(let r) = CraftSaveFormat.decode(bak) else { return nil }
        d.set(bak, forKey: currentKey)
        lastGoodCurrent = bak
        notices[currentKey] = "Restored the previous autosave"
        log("working craft restored from backup")
        return (r.envelope.craft, source)
    }
}
