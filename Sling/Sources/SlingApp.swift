import SwiftUI
import AppKit
import Combine

extension Notification.Name {
    static let slingFocusAddressBar = Notification.Name("Sling.focusAddressBar")
}

@MainActor
final class URLRouter: ObservableObject {
    static let shared = URLRouter()
    @Published private(set) var pendingURLs: [URL] = []

    private init() {}

    func enqueue(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        pendingURLs.append(contentsOf: urls)
    }

    func consume() -> [URL] {
        let urls = pendingURLs
        pendingURLs.removeAll()
        return urls
    }
}

@MainActor
final class SlingAppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, open urls: [URL]) {
        URLRouter.shared.enqueue(urls)
    }
}

@main
@MainActor
struct SlingApp: App {
    @NSApplicationDelegateAdaptor(SlingAppDelegate.self) private var appDelegate
    @StateObject private var browser: BrowserModel
    @StateObject private var vault: PasswordVault
    @StateObject private var library: BrowserLibrary
    @StateObject private var migration: SafariMigrationController
    @StateObject private var webStore: WebViewStore
    @AppStorage("Sling.appearance") private var appearanceRaw = SlingAppearance.system.rawValue

    init() {
        let browser = BrowserModel()
        let vault = PasswordVault()
        let library = BrowserLibrary()
        let migration = SafariMigrationController()
        _browser = StateObject(wrappedValue: browser)
        _vault = StateObject(wrappedValue: vault)
        _library = StateObject(wrappedValue: library)
        _migration = StateObject(wrappedValue: migration)
        _webStore = StateObject(wrappedValue: WebViewStore(browser: browser, vault: vault, library: library))
    }

    private var appearance: SlingAppearance {
        SlingAppearance(rawValue: appearanceRaw) ?? .system
    }

    var body: some Scene {
        WindowGroup("Sling") {
            ContentView()
                .environmentObject(browser)
                .environmentObject(vault)
                .environmentObject(library)
                .environmentObject(migration)
                .environmentObject(webStore)
                .environmentObject(URLRouter.shared)
                .preferredColorScheme(appearance.colorScheme)
                .frame(minWidth: 900, minHeight: 580)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Tab") { browser.addTab() }
                    .keyboardShortcut("t", modifiers: .command)
                Button("Close Tab") { browser.closeCurrentTab() }
                    .keyboardShortcut("w", modifiers: .command)
            }

            CommandGroup(after: .textEditing) {
                Button("Focus Address Bar") {
                    NotificationCenter.default.post(name: .slingFocusAddressBar, object: nil)
                }
                .keyboardShortcut("l", modifiers: .command)
            }

            CommandMenu("Navigate") {
                Button("Back") { webStore.goBack(tabID: browser.selectedTabID) }
                    .keyboardShortcut("[", modifiers: .command)
                    .disabled(!webStore.canGoBack)
                Button("Forward") { webStore.goForward(tabID: browser.selectedTabID) }
                    .keyboardShortcut("]", modifiers: .command)
                    .disabled(!webStore.canGoForward)
                Button("Reload Page") { webStore.reload(tabID: browser.selectedTabID) }
                    .keyboardShortcut("r", modifiers: .command)
                Divider()
                Button("Home") {
                    if let url = URL(string: browser.homepage) { browser.addTab(url: url) }
                }
                .keyboardShortcut("h", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView()
                .environmentObject(browser)
                .environmentObject(vault)
                .environmentObject(library)
                .environmentObject(migration)
                .preferredColorScheme(appearance.colorScheme)
        }
    }
}
