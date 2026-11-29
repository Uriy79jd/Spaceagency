import SwiftUI
import WebKit

struct BrowserTab: Identifiable, Equatable {
    let id: UUID
    var title: String
    var url: URL
    var isLoading = false

    init(id: UUID = UUID(), title: String = "New Tab", url: URL = URL(string: "https://www.google.com")!) {
        self.id = id; self.title = title; self.url = url
    }
}

@MainActor final class BrowserModel: ObservableObject {
    static let shared = BrowserModel()
    @Published var tabs: [BrowserTab] = [BrowserTab()]
    @Published var selectedTabID: UUID?
    @Published var addressText = "https://www.google.com"
    @Published var reloadToken = UUID()

    private init() { selectedTabID = tabs.first?.id }
    var selectedTab: BrowserTab? { tabs.first { $0.id == selectedTabID } }

    func addTab() {
        let tab = BrowserTab()
        tabs.append(tab); selectedTabID = tab.id; addressText = tab.url.absoluteString
    }
    func select(_ tab: BrowserTab) { selectedTabID = tab.id; addressText = tab.url.absoluteString }
    func close(_ tab: BrowserTab) {
        guard tabs.count > 1 else { tabs = [BrowserTab()]; selectedTabID = tabs[0].id; return }
        tabs.removeAll { $0.id == tab.id }
        if selectedTabID == tab.id { selectedTabID = tabs.last?.id; addressText = selectedTab?.url.absoluteString ?? "" }
    }
    func navigate(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let candidate: String
        if trimmed.contains(" ") { candidate = "https://www.google.com/search?q=" + (trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed) }
        else if trimmed.contains("://") { candidate = trimmed }
        else if trimmed == "localhost" || trimmed.hasPrefix("localhost:") || trimmed.contains(".") { candidate = "https://" + trimmed }
        else { candidate = "https://www.google.com/search?q=" + (trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? trimmed) }
        guard let url = URL(string: candidate), let id = selectedTabID else { return }
        if let index = tabs.firstIndex(where: { $0.id == id }) { tabs[index].url = url; tabs[index].title = url.host ?? "Loading…" }
        addressText = url.absoluteString
    }
    func updateTitle(_ title: String, for id: UUID) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        tabs[index].title = title.isEmpty ? (tabs[index].url.host ?? "New Tab") : title
    }
}
