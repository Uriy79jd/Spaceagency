import SwiftUI
import WebKit

struct SlingWebView: NSViewRepresentable {
    @ObservedObject var store: WebViewStore
    let tab: BrowserTab

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        let webView = store.webView(for: tab)
        attach(webView, to: container)
        store.sync(webView, with: tab)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        let webView = store.webView(for: tab)
        if webView.superview !== container {
            attach(webView, to: container)
        }
        store.sync(webView, with: tab)
    }

    private func attach(_ webView: WKWebView, to container: NSView) {
        for subview in container.subviews where subview !== webView {
            subview.removeFromSuperview()
        }
        webView.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(webView)
        NSLayoutConstraint.activate([
            webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            webView.topAnchor.constraint(equalTo: container.topAnchor),
            webView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
    }
}
