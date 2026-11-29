import SwiftUI

@main
struct ArcStyleBrowserApp: App {
    var body: some Scene {
        WindowGroup {
            BrowserWindow()
                .frame(minWidth: 980, minHeight: 650)
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Tab") { BrowserStore.shared.addTab() }
                    .keyboardShortcut("t", modifiers: .command)
                Button("New Window") { }
                    .keyboardShortcut("n", modifiers: .command)
            }
            CommandGroup(replacing: .saveItem) { }
        }
    }
}
