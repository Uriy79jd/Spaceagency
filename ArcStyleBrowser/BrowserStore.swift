import SwiftUI
import WebKit

struct BrowserTab: Identifiable, Equatable {
    let id: UUID
    var title: String
    var urlText: String
    var isLoading: Bool = false

    init(id: UUID = UUID(), title: String = "New Tab", urlText: String = "") {
        self.id = id
        self.title = title
        self.urlText = urlText
    }
}

@MainActor
final class BrowserStore: ObservableObject {
    static let shared = BrowserStore()

    @Published var tabs: [BrowserTab] = [BrowserTab()]
    @Published var selectedTabID: UUID
    @Published var addressText = ""
    @Published var sidebarExpanded = true
    @Published var isFavorite = false
    @Published var showBookmarks = false
    @Published var showHistory = false

    private init() {
        let first = BrowserTab()
        selectedTabID = first.id
        tabs = [first]
    }

    var selectedTab: BrowserTab? { tabs.first { $0.id == selectedTabID } }

    func addTab() {
        let tab = BrowserTab()
        withAnimation(.spring(response: 0.38, dampingFraction: 0.82)) {
            tabs.append(tab)
            selectedTabID = tab.id
            addressText = ""
        }
    }

    func closeTab(_ id: UUID) {
        guard tabs.count > 1 else {
            tabs = [BrowserTab()]
            selectedTabID = tabs[0].id
            addressText = ""
            return
        }
        let index = tabs.firstIndex { $0.id == id } ?? 0
        tabs.removeAll { $0.id == id }
        if selectedTabID == id {
            selectedTabID = tabs[min(index, tabs.count - 1)].id
            addressText = selectedTab?.urlText ?? ""
        }
    }

    func select(_ tab: BrowserTab) {
        selectedTabID = tab.id
        addressText = tab.urlText
    }

    func update(_ id: UUID, title: String? = nil, url: String? = nil, loading: Bool? = nil) {
        guard let index = tabs.firstIndex(where: { $0.id == id }) else { return }
        if let title { tabs[index].title = title }
        if let url { tabs[index].urlText = url }
        if let loading { tabs[index].isLoading = loading }
        if id == selectedTabID, let url { addressText = url }
    }

    func navigate(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let destination: String
        if let url = URL(string: trimmed), url.scheme != nil {
            destination = trimmed
        } else if trimmed.contains(".") && !trimmed.contains(" ") {
            destination = "https://" + trimmed
        } else {
            destination = "https://www.google.com/search?q=" +
                (trimmed.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")
        }
        guard let id = selectedTabID as UUID? else { return }
        update(id, title: "Loading…", url: destination)
        NotificationCenter.default.post(name: .browserNavigate, object: id, userInfo: ["url": destination])
    }
}

extension Notification.Name {
    static let browserNavigate = Notification.Name("ArcStyleBrowserNavigate")
}
