import Foundation
import SwiftUI
import WebKit

enum SlingLayoutMode: String, CaseIterable, Identifiable, Codable {
    case macLike
    case sidebar

    var id: String { rawValue }
    var title: String {
        switch self {
        case .macLike: return "Mac-like"
        case .sidebar: return "Sidebar"
        }
    }
    var subtitle: String {
        switch self {
        case .macLike: return "A compact toolbar with tabs across the top."
        case .sidebar: return "A persistent sidebar for tabs, favorites, and history."
        }
    }
    var symbol: String {
        switch self {
        case .macLike: return "macwindow"
        case .sidebar: return "sidebar.left"
        }
    }
}

enum SlingSearchEngine: String, CaseIterable, Identifiable, Codable {
    case google
    case bing
    case duckDuckGo
    case ecosia
    case yahoo

    var id: String { rawValue }
    var title: String {
        switch self {
        case .google: return "Google"
        case .bing: return "Bing"
        case .duckDuckGo: return "DuckDuckGo"
        case .ecosia: return "Ecosia"
        case .yahoo: return "Yahoo"
        }
    }
    var symbol: String {
        switch self {
        case .google: return "g.circle.fill"
        case .bing: return "b.circle.fill"
        case .duckDuckGo: return "shield.lefthalf.filled"
        case .ecosia: return "leaf.fill"
        case .yahoo: return "y.circle.fill"
        }
    }
    func searchURL(for query: String) -> URL? {
        guard let encoded = query.addingPercentEncoding(withAllowedCharacters: Self.queryAllowedCharacters) else { return nil }
        let base: String
        switch self {
        case .google: base = "https://www.google.com/search?q="
        case .bing: base = "https://www.bing.com/search?q="
        case .duckDuckGo: base = "https://duckduckgo.com/?q="
        case .ecosia: base = "https://www.ecosia.org/search?q="
        case .yahoo: base = "https://search.yahoo.com/search?p="
        }
        return URL(string: base + encoded)
    }
    static var queryAllowedCharacters: CharacterSet {
        var allowed = CharacterSet.urlQueryAllowed
        allowed.remove(charactersIn: "&?=#%")
        return allowed
    }
    var suggestionURL: URL? {
        switch self {
        case .google:
            return URL(string: "https://suggestqueries.google.com/complete/search?client=safari&q=")
        case .duckDuckGo:
            return URL(string: "https://duckduckgo.com/ac/?type=list&q=")
        case .bing:
            return URL(string: "https://api.bing.com/osjson.aspx?query=")
        case .ecosia, .yahoo:
            return nil
        }
    }
}

enum SlingStartupBehavior: String, CaseIterable, Identifiable, Codable {
    case newTab
    case homepage
    case restoreSession

    var id: String { rawValue }
    var title: String {
        switch self {
        case .newTab: return "New Tab"
        case .homepage: return "Homepage"
        case .restoreSession: return "Reopen All Windows from Last Session"
        }
    }
}

struct BrowserTab: Identifiable, Equatable, Codable {
    var id: UUID
    var title: String
    var url: URL
    var isLoading: Bool
    var lastAccessed: Date

    init(id: UUID = UUID(), title: String = "New Tab", url: URL = URL(string: "https://www.apple.com")!, isLoading: Bool = false, lastAccessed: Date = Date()) {
        self.id = id
        self.title = title
        self.url = url
        self.isLoading = isLoading
        self.lastAccessed = lastAccessed
    }
}

@MainActor
final class BrowserModel: ObservableObject {
    private enum Key {
        static let layout = "Sling.layoutMode"
        static let search = "Sling.searchEngine"
        static let homepage = "Sling.homepage"
        static let startup = "Sling.startupBehavior"
        static let blocker = "Sling.blockerEnabled"
        static let popups = "Sling.blockPopups"
        static let javascript = "Sling.javascriptEnabled"
        static let saveLogins = "Sling.offerToSaveLogins"
        static let predictiveTyping = "Sling.predictiveTyping"
        static let onboarding = "Sling.hasCompletedOnboarding"
    }

    @Published var tabs: [BrowserTab]
    @Published var selectedTabID: UUID
    @Published var layoutMode: SlingLayoutMode {
        didSet { defaults.set(layoutMode.rawValue, forKey: Key.layout) }
    }
    @Published var searchEngine: SlingSearchEngine {
        didSet { defaults.set(searchEngine.rawValue, forKey: Key.search) }
    }
    @Published var homepage: String {
        didSet { defaults.set(homepage, forKey: Key.homepage) }
    }
    @Published var startupBehavior: SlingStartupBehavior {
        didSet { defaults.set(startupBehavior.rawValue, forKey: Key.startup) }
    }
    @Published var blockerEnabled: Bool {
        didSet { defaults.set(blockerEnabled, forKey: Key.blocker) }
    }
    @Published var blockPopups: Bool {
        didSet { defaults.set(blockPopups, forKey: Key.popups) }
    }
    @Published var javascriptEnabled: Bool {
        didSet { defaults.set(javascriptEnabled, forKey: Key.javascript) }
    }
    @Published var offerToSaveLogins: Bool {
        didSet { defaults.set(offerToSaveLogins, forKey: Key.saveLogins) }
    }
    @Published var predictiveTypingEnabled: Bool {
        didSet { defaults.set(predictiveTypingEnabled, forKey: Key.predictiveTyping) }
    }

    @Published var addressText: String = ""
    @Published var showSettings = false
    @Published var showPasswordManager = false
    @Published var showWelcome: Bool
    @Published var isDefaultBrowser = false
    @Published var statusMessage: String?
    @Published var isSidebarVisible = true
    @Published var suggestions: [AddressSuggestion] = []
    @Published var isLoadingSuggestions = false

    private let defaults = UserDefaults.standard
    private let sessionURL: URL
    private var suggestionTask: Task<Void, Never>?

    init() {
        let layout = SlingLayoutMode(rawValue: defaults.string(forKey: Key.layout) ?? "") ?? .macLike
        let search = SlingSearchEngine(rawValue: defaults.string(forKey: Key.search) ?? "") ?? .google
        let startup = SlingStartupBehavior(rawValue: defaults.string(forKey: Key.startup) ?? "") ?? .newTab
        let home = defaults.string(forKey: Key.homepage) ?? "https://www.apple.com"

        layoutMode = layout
        searchEngine = search
        startupBehavior = startup
        homepage = home
        blockerEnabled = defaults.object(forKey: Key.blocker) as? Bool ?? true
        blockPopups = defaults.object(forKey: Key.popups) as? Bool ?? true
        javascriptEnabled = defaults.object(forKey: Key.javascript) as? Bool ?? true
        offerToSaveLogins = defaults.object(forKey: Key.saveLogins) as? Bool ?? true
        predictiveTypingEnabled = defaults.object(forKey: Key.predictiveTyping) as? Bool ?? true
        showWelcome = !defaults.bool(forKey: Key.onboarding)

        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser
        let folder = support.appendingPathComponent("Sling", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        sessionURL = folder.appendingPathComponent("session.json")

        let restored = Self.loadSession(from: sessionURL)
        if startup == .restoreSession, let restored, !restored.tabs.isEmpty {
            tabs = restored.tabs
            if let selected = restored.selectedTabID, restored.tabs.contains(where: { $0.id == selected }) {
                selectedTabID = selected
            } else {
                selectedTabID = restored.tabs[0].id
            }
        } else {
            let start = URL(string: startup == .homepage ? home : "https://www.apple.com") ?? URL(string: "https://www.apple.com")!
            let first = BrowserTab(title: startup == .newTab ? "New Tab" : "Sling", url: start)
            tabs = [first]
            selectedTabID = first.id
        }
        addressText = tabs.first(where: { $0.id == selectedTabID })?.url.absoluteString ?? ""
    }

    var selectedTab: BrowserTab? {
        tabs.first { $0.id == selectedTabID }
    }

    var selectedTabIndex: Int? {
        tabs.firstIndex { $0.id == selectedTabID }
    }

    func completeOnboarding() {
        defaults.set(true, forKey: Key.onboarding)
        showWelcome = false
    }

    func addTab(url: URL? = nil) {
        let target = url ?? URL(string: homepage) ?? URL(string: "https://www.apple.com")!
        let tab = BrowserTab(title: url == nil ? "New Tab" : "Loading…", url: target)
        tabs.append(tab)
        selectedTabID = tab.id
        addressText = target.absoluteString
        saveSession()
    }

    func closeTab(_ tab: BrowserTab) {
        guard tabs.count > 1, let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        let wasSelected = tab.id == selectedTabID
        tabs.remove(at: index)
        if wasSelected {
            let replacement = tabs[min(index, tabs.count - 1)]
            selectedTabID = replacement.id
            addressText = replacement.url.absoluteString
        }
        saveSession()
    }

    func closeCurrentTab() {
        if let tab = selectedTab { closeTab(tab) }
    }

    func select(_ tab: BrowserTab) {
        selectedTabID = tab.id
        if let index = tabs.firstIndex(where: { $0.id == tab.id }) {
            tabs[index].lastAccessed = Date()
        }
        addressText = tab.url.absoluteString
        saveSession()
    }

    func update(tabID: UUID, url: URL? = nil, title: String? = nil, isLoading: Bool? = nil) {
        guard let index = tabs.firstIndex(where: { $0.id == tabID }) else { return }
        if let url { tabs[index].url = url }
        if let title, !title.isEmpty { tabs[index].title = title }
        if let isLoading { tabs[index].isLoading = isLoading }
        tabs[index].lastAccessed = Date()
        if tabID == selectedTabID {
            if let url { addressText = url.absoluteString }
            if let title, !title.isEmpty { statusMessage = nil }
        }
        saveSession()
    }

    func navigate() -> URL? {
        let trimmed = addressText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("about:") {
            return URL(string: trimmed)
        }
        if let url = URL(string: trimmed),
           let scheme = url.scheme?.lowercased(),
           ["mailto", "tel", "ftp", "file", "data", "blob"].contains(scheme) {
            return url
        }
        if trimmed.contains(" ") || (!trimmed.contains(".") && !trimmed.contains(":") && !lower.hasPrefix("localhost")) {
            return searchEngine.searchURL(for: trimmed)
        }
        if lower.hasPrefix("localhost") || lower.hasPrefix("127.0.0.1") {
            return URL(string: "http://" + trimmed)
        }
        return URL(string: "https://" + trimmed)
    }

    func load(_ url: URL) {
        guard let index = tabs.firstIndex(where: { $0.id == selectedTabID }) else { return }
        tabs[index].url = url
        tabs[index].isLoading = true
        addressText = url.absoluteString
        saveSession()
    }

    func applySafariSettings(homepage newHomepage: String?, searchEngine newSearch: SlingSearchEngine?) {
        if let newHomepage, !newHomepage.isEmpty { homepage = newHomepage }
        if let newSearch { searchEngine = newSearch }
    }

    func importTabs(_ imported: [SafariImportedTab]) {
        for item in imported where !tabs.contains(where: { $0.url.absoluteString == item.url }) {
            let tab = BrowserTab(title: item.title.isEmpty ? "Safari Tab" : item.title, url: URL(string: item.url) ?? URL(string: "https://www.apple.com")!)
            tabs.append(tab)
        }
        if !imported.isEmpty, let last = tabs.last {
            selectedTabID = last.id
            addressText = last.url.absoluteString
        }
        saveSession()
    }

    func saveSession() {
        let snapshot = SlingSavedSession(tabs: tabs, selectedTabID: selectedTabID)
        do {
            let data = try JSONEncoder().encode(snapshot)
            try data.write(to: sessionURL, options: .atomic)
        } catch {
            statusMessage = "Could not save session: \(error.localizedDescription)"
        }
    }

    func refreshDefaultBrowserStatus() {
        isDefaultBrowser = DefaultBrowserManager.isDefault
    }

    func clearBrowsingData() async {
        let store = WKWebsiteDataStore.default()
        await withCheckedContinuation { continuation in
            store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {
                continuation.resume()
            }
        }
        statusMessage = "Website data cleared."
    }

    func updateSuggestions(for text: String, library: BrowserLibrary) {
        suggestionTask?.cancel()
        suggestionTask = nil
        isLoadingSuggestions = false
        guard predictiveTypingEnabled else {
            suggestions = []
            return
        }
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            suggestions = []
            return
        }

        var local: [AddressSuggestion] = []
        for bookmark in library.bookmarks where bookmark.title.localizedCaseInsensitiveContains(query) || bookmark.url.localizedCaseInsensitiveContains(query) {
            local.append(AddressSuggestion(kind: .bookmark, title: bookmark.title, subtitle: bookmark.url, url: URL(string: bookmark.url)))
        }
        for entry in library.history where entry.title.localizedCaseInsensitiveContains(query) || entry.url.localizedCaseInsensitiveContains(query) {
            if !local.contains(where: { $0.url?.absoluteString == entry.url }) {
                local.append(AddressSuggestion(kind: .history, title: entry.title.isEmpty ? entry.url : entry.title, subtitle: entry.url, url: URL(string: entry.url)))
            }
            if local.count >= 6 { break }
        }
        suggestions = Array(local.prefix(6))

        guard let base = searchEngine.suggestionURL,
              let encoded = query.addingPercentEncoding(withAllowedCharacters: SlingSearchEngine.queryAllowedCharacters),
              let url = URL(string: base.absoluteString + encoded) else { return }

        isLoadingSuggestions = true
        suggestionTask = Task { [weak self] in
            guard let self else { return }
            do {
                var request = URLRequest(url: url)
                request.timeoutInterval = 2.5
                request.setValue("Sling/1.0", forHTTPHeaderField: "User-Agent")
                let (data, _) = try await URLSession.shared.data(for: request)
                guard !Task.isCancelled else { return }
                let remote = Self.parseSuggestions(data, engine: self.searchEngine)
                let existing = Set(self.suggestions.compactMap { $0.url?.absoluteString })
                let extras = remote.filter { suggestion in
                    guard let target = suggestion.url?.absoluteString else { return false }
                    return !existing.contains(target)
                }
                self.suggestions.append(contentsOf: extras.prefix(6))
                self.isLoadingSuggestions = false
            } catch {
                if !Task.isCancelled {
                    self.isLoadingSuggestions = false
                }
            }
        }
    }

    func cancelSuggestions() {
        suggestionTask?.cancel()
        suggestionTask = nil
        suggestions = []
        isLoadingSuggestions = false
    }

    private static func parseSuggestions(_ data: Data, engine: SlingSearchEngine) -> [AddressSuggestion] {
        guard let object = try? JSONSerialization.jsonObject(with: data) else { return [] }
        var phrases: [String] = []
        if let array = object as? [Any], array.count > 1, let list = array[1] as? [String] {
            phrases = list
        } else if let array = object as? [Any], array.count > 1, let list = array[1] as? [[String: Any]] {
            phrases = list.compactMap { $0["phrase"] as? String }
        }
        return phrases.prefix(6).compactMap { phrase in
            guard let url = engine.searchURL(for: phrase) else { return nil }
            return AddressSuggestion(kind: .search, title: phrase, subtitle: "Search with \(engine.title)", url: url)
        }
    }

    private static func loadSession(from url: URL) -> SlingSavedSession? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SlingSavedSession.self, from: data)
    }
}

private struct SlingSavedSession: Codable {
    var tabs: [BrowserTab]
    var selectedTabID: UUID?
}

struct AddressSuggestion: Identifiable, Equatable {
    enum Kind: Equatable { case bookmark, history, search }
    let id = UUID()
    let kind: Kind
    let title: String
    let subtitle: String
    let url: URL?

    var symbol: String {
        switch kind {
        case .bookmark: return "bookmark.fill"
        case .history: return "clock.arrow.circlepath"
        case .search: return "magnifyingglass"
        }
    }
}
