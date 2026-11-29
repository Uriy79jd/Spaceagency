import SwiftUI

@main
struct ArcBrowserApp: App {
    @StateObject private var appearance = AppearanceStore.shared

    var body: some Scene {
        WindowGroup {
            BrowserWindow()
                .environmentObject(appearance)
                .frame(minWidth: 980, minHeight: 640)
        }
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Tab") { BrowserModel.shared.addTab() }
                    .keyboardShortcut("t", modifiers: .command)
            }
            CommandGroup(after: .appSettings) {
                Button("Settings…") { NotificationCenter.default.post(name: .showArcSettings, object: nil) }
                    .keyboardShortcut(",", modifiers: .command)
            }
        }
        Settings {
            SettingsView()
                .environmentObject(appearance)
        }
    }
}

extension Notification.Name {
    static let showArcSettings = Notification.Name("showArcSettings")
}
