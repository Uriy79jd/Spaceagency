import Foundation
import WebKit
import AppKit
import Combine

@MainActor
final class WebViewStore: NSObject, ObservableObject {
    @Published var loginFormHost: String?
    @Published var showLoginSuggestions = false
    @Published var pendingLogin: CapturedLogin?
    @Published var fillMessage: String?
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var isLoading = false
    @Published var pageTitle = ""

    private let browser: BrowserModel
    private let vault: PasswordVault
    private let library: BrowserLibrary
    private var views: [UUID: WKWebView] = [:]
    private var requestedURLs: [UUID: String] = [:]
    private var blocker: WKContentRuleList?
    private var blockerReady = false
    private var blockerLoading = false
    private var cancellables = Set<AnyCancellable>()

    init(browser: BrowserModel, vault: PasswordVault, library: BrowserLibrary) {
        self.browser = browser
        self.vault = vault
        self.library = library
        super.init()
        browser.$blockerEnabled
            .dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    self.applyBlockerToAll()
                    self.views[self.browser.selectedTabID]?.reload()
                }
            }
            .store(in: &cancellables)

        browser.$tabs
            .sink { [weak self] tabs in
                guard let self else { return }
                let liveIDs = Set(tabs.map(\.id))
                self.views = self.views.filter { liveIDs.contains($0.key) }
                self.requestedURLs = self.requestedURLs.filter { liveIDs.contains($0.key) }
            }
            .store(in: &cancellables)

        browser.$selectedTabID
            .sink { [weak self] tabID in
                guard let self else { return }
                let view = self.views[tabID]
                self.canGoBack = view?.canGoBack ?? false
                self.canGoForward = view?.canGoForward ?? false
                self.isLoading = view?.isLoading ?? false
                self.pageTitle = self.browser.tabs.first(where: { $0.id == tabID })?.title ?? ""
                self.loginFormHost = nil
                self.showLoginSuggestions = false
            }
            .store(in: &cancellables)
    }

    var currentHost: String? { browser.selectedTab?.url.host }

    func webView(for tab: BrowserTab) -> WKWebView {
        if let existing = views[tab.id] {
            return existing
        }

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        configuration.defaultWebpagePreferences.allowsContentJavaScript = browser.javascriptEnabled
        configuration.preferences.isElementFullscreenEnabled = true
        // WebKit is Safari's engine. Advertising the Safari-compatible token
        // avoids sites that reject the bare WKWebView user agent during OAuth.
        configuration.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"

        let controller = WKUserContentController()
        controller.addUserScript(WKUserScript(source: PasswordAutofillScript.source, injectionTime: .atDocumentEnd, forMainFrameOnly: false))
        controller.add(self, name: "slingLoginFocus")
        controller.add(self, name: "slingLoginSubmit")
        configuration.userContentController = controller

        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsBackForwardNavigationGestures = true
        view.allowsMagnification = true
        views[tab.id] = view
        applyBlocker(to: view)
        loadBlockerIfNeeded()

        // A tab can be asked to load before SwiftUI has created its web view
        // (for example, when a tab is opened from an external link). Start that
        // pending load now so the new view is never left blank.
        let initialURL = requestedURLs[tab.id].flatMap { URL(string: $0) } ?? tab.url
        requestedURLs[tab.id] = initialURL.absoluteString
        view.load(URLRequest(url: initialURL))
        return view
    }

    func sync(_ view: WKWebView, with tab: BrowserTab) {
        if view.url == nil {
            if requestedURLs[tab.id] != tab.url.absoluteString {
                load(tab.url, in: tab.id, using: view)
            }
            return
        }
        if view.url?.absoluteString != tab.url.absoluteString,
           requestedURLs[tab.id] != tab.url.absoluteString,
           !view.isLoading {
            load(tab.url, in: tab.id, using: view)
        }
    }

    func load(_ url: URL, in tabID: UUID, using view: WKWebView? = nil) {
        requestedURLs[tabID] = url.absoluteString
        (view ?? views[tabID])?.load(URLRequest(url: url))
    }

    func goBack(tabID: UUID) { views[tabID]?.goBack() }
    func goForward(tabID: UUID) { views[tabID]?.goForward() }
    func reload(tabID: UUID) { views[tabID]?.reload() }
    func stopLoading(tabID: UUID) { views[tabID]?.stopLoading() }

    func refreshBlocker() {
        applyBlockerToAll()
        views[browser.selectedTabID]?.reload()
    }

    func fill(_ credential: Credential, in tabID: UUID) {
        guard let view = views[tabID] else { return }
        let script = PasswordAutofillScript.fillScript(username: credential.username, password: credential.password)
        view.evaluateJavaScript(script) { [weak self] result, error in
            Task { @MainActor in
                guard let self else { return }
                if let error {
                    self.fillMessage = "Could not fill this login: \(error.localizedDescription)"
                } else if let success = result as? Bool, success {
                    self.vault.markUsed(credential)
                    self.showLoginSuggestions = false
                    self.fillMessage = "Filled \(credential.username) for \(credential.domain)"
                } else {
                    self.fillMessage = "No password field was found on this page."
                }
            }
        }
    }

    func captureLogin(in tabID: UUID) async -> CapturedLogin? {
        guard let view = views[tabID] else { return nil }
        return await withCheckedContinuation { (continuation: CheckedContinuation<CapturedLogin?, Never>) in
            view.evaluateJavaScript(PasswordAutofillScript.captureScript) { result, _ in
                guard let string = result as? String,
                      let data = string.data(using: .utf8),
                      let login = try? JSONDecoder().decode(CapturedLogin.self, from: data) else {
                    continuation.resume(returning: nil)
                    return
                }
                continuation.resume(returning: login)
            }
        }
    }

    func dismissLoginSuggestions() { showLoginSuggestions = false }

    private func applyBlockerToAll() {
        for view in views.values { applyBlocker(to: view) }
    }

    private func applyBlocker(to view: WKWebView) {
        let controller = view.configuration.userContentController
        controller.removeAllContentRuleLists()
        if browser.blockerEnabled, let blocker { controller.add(blocker) }
    }

    private func loadBlockerIfNeeded() {
        guard !blockerLoading, !blockerReady else { return }
        blockerLoading = true
        guard let url = Bundle.main.url(forResource: "blocker", withExtension: "json"),
              let json = try? String(contentsOf: url, encoding: .utf8) else {
            blockerLoading = false
            return
        }
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "SlingDefaultBlocker", encodedContentRuleList: json) { [weak self] list, error in
            Task { @MainActor in
                guard let self else { return }
                self.blockerLoading = false
                if let list {
                    self.blocker = list
                    self.blockerReady = true
                    self.applyBlockerToAll()
                    if self.browser.blockerEnabled {
                        self.views[self.browser.selectedTabID]?.reload()
                    }
                } else if let error {
                    self.fillMessage = "Content blocker could not load: \(error.localizedDescription)"
                }
            }
        }
    }

    private func tabID(for webView: WKWebView) -> UUID? {
        views.first(where: { $0.value === webView })?.key
    }

    private func handleScriptMessage(name: String, body: [String: String]) {
        switch name {
        case "slingLoginFocus":
            guard let host = body["host"], !host.isEmpty else { return }
            loginFormHost = host
            showLoginSuggestions = !vault.credentials(for: host).isEmpty
        case "slingLoginSubmit":
            guard browser.offerToSaveLogins,
                  let password = body["password"], !password.isEmpty,
                  let host = body["host"], !host.isEmpty else { return }
            let username = body["username"] ?? ""
            let existing = vault.credentials(for: host).contains { $0.username == username && $0.password == password }
            if !existing {
                pendingLogin = CapturedLogin(
                    username: username,
                    password: password,
                    host: host,
                    url: body["url"] ?? "",
                    title: body["title"] ?? host
                )
            }
        default:
            break
        }
    }

    private func uniqueDownloadDestination(_ suggestedFilename: String) -> URL {
        let safeName = URL(fileURLWithPath: suggestedFilename).lastPathComponent
        let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser
        var candidate = folder.appendingPathComponent(safeName.isEmpty ? "Sling Download" : safeName)
        let base = candidate.deletingPathExtension().lastPathComponent
        let ext = candidate.pathExtension
        var counter = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            let name = ext.isEmpty ? "\(base) \(counter)" : "\(base) \(counter).\(ext)"
            candidate = folder.appendingPathComponent(name)
            counter += 1
        }
        return candidate
    }
}

extension WebViewStore: WKScriptMessageHandler {
    nonisolated func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        MainActor.assumeIsolated {
            var body: [String: String] = [:]
            if let payload = message.body as? [String: Any] {
                for (key, value) in payload {
                    if let string = value as? String { body[key] = string }
                }
            }
            handleScriptMessage(name: message.name, body: body)
        }
    }
}

extension WebViewStore: WKNavigationDelegate {
    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        isLoading = true
        showLoginSuggestions = false
        loginFormHost = nil
        if let id = tabID(for: webView) { browser.update(tabID: id, isLoading: true) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let id = tabID(for: webView), let url = webView.url else { return }
        let title = webView.title?.isEmpty == false ? webView.title! : (url.host ?? "Untitled")
        browser.update(tabID: id, url: url, title: title, isLoading: false)
        library.recordVisit(url: url.absoluteString, title: title)
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
        isLoading = false
        pageTitle = title
        loginFormHost = nil
        showLoginSuggestions = false
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        isLoading = false
        if let id = tabID(for: webView) { browser.update(tabID: id, isLoading: false) }
        fillMessage = error.localizedDescription
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code == NSURLErrorCancelled { return }
        isLoading = false
        if let id = tabID(for: webView) { browser.update(tabID: id, isLoading: false) }
        fillMessage = error.localizedDescription
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.allow)
            return
        }
        let scheme = url.scheme?.lowercased() ?? ""
        if ["http", "https", "about", "data", "blob", "file"].contains(scheme) {
            decisionHandler(.allow)
        } else {
            NSWorkspace.shared.open(url)
            decisionHandler(.cancel)
        }
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(navigationResponse.canShowMIMEType ? .allow : .download)
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }
}

extension WebViewStore: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let url = navigationAction.request.url {
            if browser.blockPopups, navigationAction.navigationType != .linkActivated {
                return nil
            }
            browser.addTab(url: url)
        }
        return nil
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.begin { response in
            completionHandler(response == .OK ? panel.urls : nil)
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        if let window = webView.window {
            alert.beginSheetModal(for: window) { _ in completionHandler() }
        } else {
            alert.runModal()
            completionHandler()
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        if let window = webView.window {
            alert.beginSheetModal(for: window) { response in completionHandler(response == .alertFirstButtonReturn) }
        } else {
            completionHandler(alert.runModal() == .alertFirstButtonReturn)
        }
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (String?) -> Void) {
        let alert = NSAlert()
        alert.messageText = prompt
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = defaultText ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        if let window = webView.window {
            alert.beginSheetModal(for: window) { response in completionHandler(response == .alertFirstButtonReturn ? field.stringValue : nil) }
        } else {
            completionHandler(alert.runModal() == .alertFirstButtonReturn ? field.stringValue : nil)
        }
    }
}

extension WebViewStore: WKDownloadDelegate {
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        completionHandler(uniqueDownloadDestination(suggestedFilename))
    }

    func downloadDidFinish(_ download: WKDownload) { fillMessage = "Download finished." }
    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) { fillMessage = "Download failed: \(error.localizedDescription)" }
}
