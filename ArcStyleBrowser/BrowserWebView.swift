import SwiftUI
import WebKit

struct BrowserWebView: NSViewRepresentable {
    let tabID: UUID
    let initialURL: String

    func makeCoordinator() -> Coordinator { Coordinator(tabID: tabID) }

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = true
        webView.setValue(false, forKey: "drawsBackground")
        if !initialURL.isEmpty, let url = URL(string: initialURL) {
            webView.load(URLRequest(url: url))
        }
        context.coordinator.webView = webView
        context.coordinator.observeNavigation()
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.tabID = tabID
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var tabID: UUID
        weak var webView: WKWebView?
        private var observer: NSObjectProtocol?

        init(tabID: UUID) { self.tabID = tabID }

        func observeNavigation() {
            observer = NotificationCenter.default.addObserver(
                forName: .browserNavigate, object: nil, queue: .main
            ) { [weak self] note in
                guard let self, let id = note.object as? UUID, id == self.tabID,
                      let raw = note.userInfo?["url"] as? String,
                      let url = URL(string: raw) else { return }
                self.webView?.load(URLRequest(url: url))
            }
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            Task { @MainActor in BrowserStore.shared.update(tabID, loading: true) }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            let title = webView.title ?? "New Tab"
            let url = webView.url?.absoluteString ?? ""
            Task { @MainActor in BrowserStore.shared.update(tabID, title: title, url: url, loading: false) }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            Task { @MainActor in BrowserStore.shared.update(tabID, loading: false) }
        }

        deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }
    }
}
