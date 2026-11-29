import AppKit
import ServiceManagement
import SwiftUI

enum DefaultBrowserManager {
    static var currentDefaultApplicationName: String {
        guard let probe = URL(string: "https://www.apple.com"),
              let handler = NSWorkspace.shared.urlForApplication(toOpen: probe) else {
            return ""
        }
        return FileManager.default.displayName(atPath: handler.path)
    }

    static var isDefault: Bool {
        guard let probe = URL(string: "https://www.apple.com") else { return false }
        guard let handler = NSWorkspace.shared.urlForApplication(toOpen: probe) else { return false }
        return handler.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL
    }

    static func setAsDefault() async throws {
        let applicationURL = Bundle.main.bundleURL
        try await NSWorkspace.shared.setDefaultApplication(at: applicationURL, toOpenURLsWithScheme: "http")
        try await NSWorkspace.shared.setDefaultApplication(at: applicationURL, toOpenURLsWithScheme: "https")
    }

    static func openDefaultBrowserSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Desktop-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    static func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}

@MainActor
final class LaunchAtLoginManager: ObservableObject {
    @Published var isEnabled = false
    @Published var errorMessage: String?

    nonisolated init() {}

    func refresh() {
        isEnabled = SMAppService.mainApp.status == .enabled
    }

    func setEnabled(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            refresh()
        } catch {
            errorMessage = error.localizedDescription
            refresh()
        }
    }
}
