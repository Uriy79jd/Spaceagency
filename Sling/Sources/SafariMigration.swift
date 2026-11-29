import Foundation
import AppKit
import SQLite3
import UniformTypeIdentifiers
import Combine

struct SafariImportedTab: Identifiable, Hashable, Sendable {
    let id: UUID
    var title: String
    var url: String

    init(id: UUID = UUID(), title: String, url: String) {
        self.id = id
        self.title = title
        self.url = url
    }
}

struct SafariImportOptions: OptionSet {
    let rawValue: Int
    static let bookmarks = SafariImportOptions(rawValue: 1 << 0)
    static let readingList = SafariImportOptions(rawValue: 1 << 1)
    static let history = SafariImportOptions(rawValue: 1 << 2)
    static let tabs = SafariImportOptions(rawValue: 1 << 3)
    static let settings = SafariImportOptions(rawValue: 1 << 4)
    static let passwords = SafariImportOptions(rawValue: 1 << 5)
    static let all: SafariImportOptions = [.bookmarks, .readingList, .history, .tabs, .settings, .passwords]
}

struct SafariImportSummary: Identifiable {
    let id = UUID()
    var bookmarks = 0
    var readingList = 0
    var history = 0
    var tabs = 0
    var passwords = 0
    var settingsApplied = false
    var messages: [String] = []
    var errors: [String] = []
    var date = Date()

    var total: Int { bookmarks + readingList + history + tabs + passwords }
    var hasFailures: Bool { !errors.isEmpty }
}

struct SafariSettings {
    var homepage: String?
    var searchEngine: SlingSearchEngine?
}

enum SafariDataReader {
    static func bookmarks(from url: URL) throws -> (bookmarks: [Bookmark], readingList: [Bookmark]) {
        let data = try Data(contentsOf: url)
        guard let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            throw SafariImportError.invalidBookmarks
        }

        var bookmarks: [Bookmark] = []
        var readingList: [Bookmark] = []
        var seenBookmarks = Set<String>()
        var seenReading = Set<String>()

        func dateValue(_ value: Any?) -> Date? {
            if let date = value as? Date { return date }
            if let number = value as? Double { return Date(timeIntervalSinceReferenceDate: number) }
            if let number = value as? Int { return Date(timeIntervalSinceReferenceDate: Double(number)) }
            return nil
        }

        func walk(_ node: Any, folder: String, inReadingList: Bool) {
            guard let dictionary = node as? [String: Any] else { return }
            let type = dictionary["WebBookmarkType"] as? String ?? ""
            let uriDictionary = dictionary["URIDictionary"] as? [String: Any]
            let title = (uriDictionary?["title"] as? String) ?? (dictionary["Title"] as? String) ?? ""

            if type == "WebBookmarkTypeLeaf", let urlString = dictionary["URLString"] as? String, !urlString.isEmpty {
                let readingMetadata = dictionary["ReadingList"] as? [String: Any]
                let item = Bookmark(
                    title: title.isEmpty ? urlString : title,
                    url: urlString,
                    folder: inReadingList ? "Reading List" : folder,
                    dateAdded: dateValue(readingMetadata?["DateAdded"]) ?? dateValue(dictionary["DateAdded"]) ?? Date()
                )
                if inReadingList || readingMetadata != nil {
                    if seenReading.insert(urlString).inserted { readingList.append(item) }
                } else if seenBookmarks.insert(urlString).inserted {
                    bookmarks.append(item)
                }
                return
            }

            if type == "WebBookmarkTypeList" {
                let listTitle = dictionary["Title"] as? String ?? folder
                let nextIsReading = inReadingList || listTitle == "com.apple.ReadingList" || listTitle.localizedCaseInsensitiveContains("Reading List")
                for child in dictionary["Children"] as? [Any] ?? [] {
                    walk(child, folder: nextIsReading ? "Reading List" : listTitle, inReadingList: nextIsReading)
                }
            }
        }

        if let children = plist["Children"] as? [Any] {
            for child in children { walk(child, folder: "Favorites", inReadingList: false) }
        } else {
            walk(plist, folder: "Favorites", inReadingList: false)
        }
        return (bookmarks, readingList)
    }

    static func history(from url: URL) throws -> [HistoryEntry] {
        let temporaryFolder = FileManager.default.temporaryDirectory.appendingPathComponent("SlingSafariImport-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryFolder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporaryFolder) }

        let copy = temporaryFolder.appendingPathComponent("History.db")
        try FileManager.default.copyItem(at: url, to: copy)
        for suffix in ["-wal", "-shm"] {
            let sidecar = URL(fileURLWithPath: url.path + suffix)
            if FileManager.default.fileExists(atPath: sidecar.path) {
                try? FileManager.default.copyItem(at: sidecar, to: URL(fileURLWithPath: copy.path + suffix))
            }
        }

        var database: OpaquePointer?
        // The copy lives in a temporary folder, so SQLite may safely recover its WAL there.
        guard sqlite3_open_v2(copy.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let database else {
            if let database { sqlite3_close(database) }
            throw SafariImportError.couldNotReadHistory
        }
        defer { sqlite3_close(database) }

        let query = """
        SELECT hi.url, COALESCE(hv.title, ''), hv.visit_time
        FROM history_visits hv
        JOIN history_items hi ON hi.id = hv.history_item
        ORDER BY hv.visit_time DESC
        LIMIT 10000;
        """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, query, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw SafariImportError.couldNotReadHistory
        }
        defer { sqlite3_finalize(statement) }

        func stringColumn(_ index: Int32) -> String {
            guard let text = sqlite3_column_text(statement, index) else { return "" }
            return String(decodingCString: text, as: UTF8.self)
        }

        var entries: [HistoryEntry] = []
        var seen = Set<String>()
        while sqlite3_step(statement) == SQLITE_ROW {
            let url = stringColumn(0)
            let title = stringColumn(1)
            let visitTime = sqlite3_column_double(statement, 2)
            guard !url.isEmpty else { continue }
            let date = visitTime > 0 ? Date(timeIntervalSinceReferenceDate: visitTime) : Date()
            let key = "\(url)|\(date.timeIntervalSince1970)"
            guard seen.insert(key).inserted else { continue }
            entries.append(HistoryEntry(title: title.isEmpty ? url : title, url: url, visitedAt: date))
        }
        return entries
    }

    static func tabs(from url: URL) throws -> [SafariImportedTab] {
        let data = try Data(contentsOf: url)
        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        var tabs: [SafariImportedTab] = []
        var seen = Set<String>()

        func walk(_ node: Any, inheritedTitle: String) {
            if let dictionary = node as? [String: Any] {
                let uriDictionary = dictionary["URIDictionary"] as? [String: Any]
                let title = (dictionary["Title"] as? String) ?? (uriDictionary?["title"] as? String) ?? inheritedTitle
                let candidate = (dictionary["URL"] as? String) ?? (dictionary["URLString"] as? String) ?? (dictionary["url"] as? String)
                if let candidate, candidate.hasPrefix("http"), seen.insert(candidate).inserted {
                    tabs.append(SafariImportedTab(title: title.isEmpty ? candidate : title, url: candidate))
                }
                for value in dictionary.values { walk(value, inheritedTitle: title) }
            } else if let array = node as? [Any] {
                for value in array { walk(value, inheritedTitle: inheritedTitle) }
            }
        }

        walk(plist, inheritedTitle: "Safari Tab")
        return tabs
    }

    static func settings(from url: URL) -> SafariSettings? {
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any] else {
            return nil
        }
        let homepage = plist["HomePage"] as? String
        let provider = (plist["SearchProviderIdentifier"] as? String ?? "").lowercased()
        var engine: SlingSearchEngine?
        if provider.contains("google") { engine = .google }
        else if provider.contains("bing") { engine = .bing }
        else if provider.contains("duckduckgo") { engine = .duckDuckGo }
        else if provider.contains("ecosia") { engine = .ecosia }
        else if provider.contains("yahoo") { engine = .yahoo }
        return SafariSettings(homepage: homepage, searchEngine: engine)
    }

    enum SafariImportError: LocalizedError {
        case invalidBookmarks
        case couldNotReadHistory
        case invalidFile

        var errorDescription: String? {
            switch self {
            case .invalidBookmarks: return "The Safari bookmarks file could not be read."
            case .couldNotReadHistory: return "The Safari history database could not be read. Grant Full Disk Access or choose the Safari folder."
            case .invalidFile: return "The selected file is not a supported Safari data file."
            }
        }
    }
}

@MainActor
final class SafariMigrationController: ObservableObject {
    @Published var isImporting = false
    @Published var progress = ""
    @Published var lastSummary: SafariImportSummary?
    @Published var lastError: String?

    var defaultSafariFolder: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Safari", isDirectory: true)
    }

    var safariPreferencesURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Preferences", isDirectory: true)
            .appendingPathComponent("com.apple.Safari.plist")
    }

    func chooseSafariFolder() async -> URL? {
        let urls = await choose(directories: true, types: [.folder])
        return urls.first
    }

    func importEverything(from folder: URL, into browser: BrowserModel, library: BrowserLibrary, vault: PasswordVault) async {
        guard !isImporting else { return }
        isImporting = true
        progress = "Reading Safari data…"
        lastError = nil
        var summary = SafariImportSummary()
        let accessed = folder.startAccessingSecurityScopedResource()
        defer {
            if accessed { folder.stopAccessingSecurityScopedResource() }
            isImporting = false
            progress = ""
            lastSummary = summary
        }

        let bookmarksURL = folder.appendingPathComponent("Bookmarks.plist")
        if FileManager.default.isReadableFile(atPath: bookmarksURL.path) {
            do {
                let parsed = try SafariDataReader.bookmarks(from: bookmarksURL)
                let beforeBookmarks = library.bookmarks.count
                let beforeReading = library.readingList.count
                library.merge(bookmarks: parsed.bookmarks, readingList: parsed.readingList, history: [])
                summary.bookmarks = max(0, library.bookmarks.count - beforeBookmarks)
                summary.readingList = max(0, library.readingList.count - beforeReading)
                summary.messages.append("Imported Safari bookmarks and Reading List.")
            } catch {
                summary.errors.append(error.localizedDescription)
            }
        } else {
            summary.messages.append("Safari bookmarks were not readable. Choose the Safari folder with the folder picker or grant Full Disk Access.")
        }

        progress = "Reading Safari history…"
        let historyURL = folder.appendingPathComponent("History.db")
        if FileManager.default.isReadableFile(atPath: historyURL.path) {
            do {
                let parsed = try SafariDataReader.history(from: historyURL)
                let before = library.history.count
                library.merge(bookmarks: [], readingList: [], history: parsed)
                summary.history = max(0, library.history.count - before)
                summary.messages.append("Imported \(summary.history) Safari history entries.")
            } catch {
                summary.errors.append(error.localizedDescription)
            }
        } else {
            summary.messages.append("Safari history was not readable. Grant Full Disk Access to Sling or choose a copied History.db file.")
        }

        progress = "Reading Safari tabs…"
        let sessionURL = folder.appendingPathComponent("LastSession.plist")
        if FileManager.default.isReadableFile(atPath: sessionURL.path) {
            do {
                let tabs = try SafariDataReader.tabs(from: sessionURL)
                browser.importTabs(tabs)
                summary.tabs = tabs.count
                summary.messages.append("Imported \(tabs.count) open Safari tabs.")
            } catch {
                summary.errors.append("Open tabs: \(error.localizedDescription)")
            }
        } else {
            summary.messages.append("Safari's last session could not be read. Open tabs can be imported individually from LastSession.plist.")
        }

        if let safariSettings = SafariDataReader.settings(from: safariPreferencesURL) {
            browser.applySafariSettings(homepage: safariSettings.homepage, searchEngine: safariSettings.searchEngine)
            summary.settingsApplied = safariSettings.homepage != nil || safariSettings.searchEngine != nil
            if summary.settingsApplied { summary.messages.append("Applied Safari homepage and search engine settings.") }
        }

        progress = "Looking for exported passwords…"
        var passwordCandidates: [URL] = [
            folder.appendingPathComponent("Passwords.csv"),
            folder.appendingPathComponent("passwords.csv")
        ]
        if let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first {
            passwordCandidates.append(downloads.appendingPathComponent("Passwords.csv"))
        }
        if let passwordURL = passwordCandidates.first(where: { FileManager.default.isReadableFile(atPath: $0.path) }) {
            do {
                summary.passwords = try vault.importApplePasswordsCSV(from: passwordURL)
                summary.messages.append("Imported \(summary.passwords) passwords from Apple Passwords.")
            } catch {
                summary.errors.append(error.localizedDescription)
            }
        } else {
            summary.messages.append("Apple Passwords are not readable by third-party browsers. Export them from Passwords (File > Export All Passwords to File) and import the CSV in Sling.")
        }
    }

    func importBookmarks(into library: BrowserLibrary) async {
        let urls = await choose(directories: false, types: [.propertyList, UTType(filenameExtension: "plist") ?? .data])
        guard let url = urls.first else { return }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        await runSingle(title: "bookmarks") {
            let parsed = try SafariDataReader.bookmarks(from: url)
            let beforeBookmarks = library.bookmarks.count
            let beforeReading = library.readingList.count
            library.merge(bookmarks: parsed.bookmarks, readingList: parsed.readingList, history: [])
            var summary = SafariImportSummary()
            summary.bookmarks = max(0, library.bookmarks.count - beforeBookmarks)
            summary.readingList = max(0, library.readingList.count - beforeReading)
            summary.messages = ["Imported \(summary.bookmarks) bookmarks and \(summary.readingList) Reading List items."]
            return summary
        }
    }

    func importHistory(into library: BrowserLibrary) async {
        let urls = await choose(directories: false, types: [.data])
        guard let url = urls.first else { return }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        await runSingle(title: "history") {
            let parsed = try SafariDataReader.history(from: url)
            let before = library.history.count
            library.merge(bookmarks: [], readingList: [], history: parsed)
            var summary = SafariImportSummary()
            summary.history = max(0, library.history.count - before)
            summary.messages = ["Imported \(summary.history) history entries."]
            return summary
        }
    }

    func importTabs(into browser: BrowserModel) async {
        let urls = await choose(directories: false, types: [.propertyList, UTType(filenameExtension: "plist") ?? .data])
        guard let url = urls.first else { return }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        await runSingle(title: "open tabs") {
            let tabs = try SafariDataReader.tabs(from: url)
            browser.importTabs(tabs)
            var summary = SafariImportSummary()
            summary.tabs = tabs.count
            summary.messages = ["Imported \(tabs.count) Safari tabs."]
            return summary
        }
    }

    func importSettings(into browser: BrowserModel) async {
        let urls = await choose(directories: false, types: [.propertyList, UTType(filenameExtension: "plist") ?? .data])
        guard let url = urls.first else { return }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        await runSingle(title: "Safari settings") {
            guard let settings = SafariDataReader.settings(from: url) else {
                throw SafariDataReader.SafariImportError.invalidFile
            }
            browser.applySafariSettings(homepage: settings.homepage, searchEngine: settings.searchEngine)
            var summary = SafariImportSummary()
            summary.settingsApplied = true
            summary.messages = ["Applied Safari homepage and search engine settings."]
            return summary
        }
    }

    func importPasswords(into vault: PasswordVault) async {
        let urls = await choose(directories: false, types: [.commaSeparatedText, .plainText])
        guard let url = urls.first else { return }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        await runSingle(title: "passwords") {
            let count = try vault.importApplePasswordsCSV(from: url)
            var summary = SafariImportSummary()
            summary.passwords = count
            summary.messages = ["Imported \(count) passwords from Apple Passwords."]
            return summary
        }
    }

    @discardableResult
    func importSafariFolder(into browser: BrowserModel, library: BrowserLibrary, vault: PasswordVault) async -> Bool {
        guard let folder = await chooseSafariFolder() else { return false }
        await importEverything(from: folder, into: browser, library: library, vault: vault)
        return true
    }

    private func runSingle(title: String, operation: @escaping () throws -> SafariImportSummary) async {
        isImporting = true
        progress = "Importing \(title)…"
        lastError = nil
        do {
            let summary = try operation()
            lastSummary = summary
        } catch {
            var summary = SafariImportSummary()
            summary.errors = [error.localizedDescription]
            lastSummary = summary
            lastError = error.localizedDescription
        }
        isImporting = false
        progress = ""
    }

    private func choose(directories: Bool, types: [UTType]) async -> [URL] {
        await withCheckedContinuation { continuation in
            let panel = NSOpenPanel()
            panel.canChooseFiles = !directories
            panel.canChooseDirectories = directories
            panel.allowsMultipleSelection = false
            panel.allowedContentTypes = types
            panel.prompt = "Import"
            panel.message = directories ? "Choose your Safari data folder (usually ~/Library/Safari)." : "Choose a Safari data or Apple Passwords CSV file."
            panel.begin { response in
                continuation.resume(returning: response == .OK ? panel.urls : [])
            }
        }
    }
}
