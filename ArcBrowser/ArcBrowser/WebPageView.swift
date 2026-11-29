import SwiftUI
import WebKit

struct WebPageView: NSViewRepresentable {
    let url: URL
    let tabID: UUID
    @ObservedObject var model: BrowserModel

    func makeNSView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        WebViewRegistry.shared.register(view, for: tabID)
        view.allowsBackForwardNavigationGestures = true
        view.setValue(false, forKey: "drawsBackground")
        view.load(URLRequest(url: url))
        return view
    }
    func updateNSView(_ view: WKWebView, context: Context) {
        if view.url != url { view.load(URLRequest(url: url)) }
    }
    func makeCoordinator() -> Coordinator { Coordinator(model: model, tabID: tabID) }
    final class Coordinator: NSObject, WKNavigationDelegate {
        let model: BrowserModel; let tabID: UUID
        init(model: BrowserModel, tabID: UUID) { self.model = model; self.tabID = tabID }
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            Task { @MainActor in
                model.updateTitle(webView.title ?? "", for: tabID)
                if model.selectedTabID == tabID { model.addressText = webView.url?.absoluteString ?? "" }
            }
        }
    }
}
