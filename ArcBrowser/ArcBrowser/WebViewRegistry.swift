import WebKit

@MainActor final class WebViewRegistry {
    static let shared = WebViewRegistry()
    private var views: [UUID: WKWebView] = [:]
    private init() {
        NotificationCenter.default.addObserver(forName: .arcGoBack, object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.selectedView()?.goBack() } }
        NotificationCenter.default.addObserver(forName: .arcGoForward, object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.selectedView()?.goForward() } }
        NotificationCenter.default.addObserver(forName: .arcReload, object: nil, queue: .main) { [weak self] _ in Task { @MainActor in self?.selectedView()?.reload() } }
    }
    func register(_ view: WKWebView, for id: UUID) { views[id] = view }
    func remove(_ id: UUID) { views[id] = nil }
    private func selectedView() -> WKWebView? { views[BrowserModel.shared.selectedTabID ?? UUID()] }
}
