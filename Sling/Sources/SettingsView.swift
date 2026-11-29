import SwiftUI
import AppKit

enum SettingsPane: String, CaseIterable, Identifiable, Hashable {
    case general
    case appearance
    case search
    case privacy
    case passwords
    case safariImport
    case defaultBrowser
    case advanced
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .appearance: return "Appearance"
        case .search: return "Search"
        case .privacy: return "Privacy"
        case .passwords: return "Passwords"
        case .safariImport: return "Safari Import"
        case .defaultBrowser: return "Default Browser"
        case .advanced: return "Advanced"
        case .about: return "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .appearance: return "paintpalette.fill"
        case .search: return "magnifyingglass"
        case .privacy: return "hand.raised.fill"
        case .passwords: return "key.fill"
        case .safariImport: return "safari.fill"
        case .defaultBrowser: return "globe"
        case .advanced: return "slider.horizontal.3"
        case .about: return "info.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .general: return .gray
        case .appearance: return .blue
        case .search: return .purple
        case .privacy: return .green
        case .passwords: return .yellow
        case .safariImport: return .cyan
        case .defaultBrowser: return .blue
        case .advanced: return .orange
        case .about: return .gray
        }
    }
}

enum SlingAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: return "Automatic"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var browser: BrowserModel
    @EnvironmentObject private var vault: PasswordVault
    @EnvironmentObject private var library: BrowserLibrary
    @EnvironmentObject private var migration: SafariMigrationController

    @State private var selection: SettingsPane? = .general
    @State private var search = ""

    private var panes: [SettingsPane] {
        guard !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return SettingsPane.allCases
        }
        return SettingsPane.allCases.filter {
            $0.title.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 7) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .frame(width: 22, height: 22)
                        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    Text("Sling Settings")
                        .font(.system(size: 12.5, weight: .semibold))
                    Spacer()
                }
                .padding(.horizontal, 13)
                .padding(.top, 12)
                .padding(.bottom, 7)

                HStack(spacing: 5) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    TextField("Search", text: $search)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11.5))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 7))
                .padding(.horizontal, 10)
                .padding(.bottom, 8)

                List(panes, selection: $selection) { pane in
                    Label {
                        Text(pane.title)
                            .font(.system(size: 12))
                    } icon: {
                        SettingsIcon(pane: pane)
                    }
                    .tag(pane)
                }
                .listStyle(.sidebar)
            }
            .navigationSplitViewColumnWidth(min: 195, ideal: 215, max: 245)
        } detail: {
            ScrollView {
                detailPane
                    .padding(.horizontal, 26)
                    .padding(.vertical, 22)
                    .frame(maxWidth: 620, alignment: .leading)
            }
            .navigationTitle(selection?.title ?? "Settings")
        }
        .frame(width: 840, height: 620)
        .background(Color(nsColor: .windowBackgroundColor))
        .alert("Sling", isPresented: Binding(
            get: { browser.statusMessage != nil },
            set: { if !$0 { browser.statusMessage = nil } }
        )) {
            Button("OK") { browser.statusMessage = nil }
        } message: {
            Text(browser.statusMessage ?? "")
        }
    }

    @ViewBuilder
    private var detailPane: some View {
        switch selection ?? .general {
        case .general:
            GeneralSettingsView()
        case .appearance:
            AppearanceSettingsView()
        case .search:
            SearchSettingsView()
        case .privacy:
            PrivacySettingsView()
        case .passwords:
            PasswordsSettingsView()
        case .safariImport:
            SafariImportSettingsView()
        case .defaultBrowser:
            DefaultBrowserSettingsView()
        case .advanced:
            AdvancedSettingsView()
        case .about:
            AboutSettingsView()
        }
    }
}

struct SettingsIcon: View {
    let pane: SettingsPane

    var body: some View {
        Image(systemName: pane.symbol)
            .font(.system(size: 10.5, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 21, height: 21)
            .background(pane.color.gradient, in: RoundedRectangle(cornerRadius: 5.5, style: .continuous))
    }
}

struct SettingsSection<Content: View>: View {
    let title: String
    let footer: String?
    let content: Content

    init(title: String, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.footer = footer
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 4)

            VStack(spacing: 0) {
                content
            }
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.primary.opacity(0.06))
            }

            if let footer {
                Text(footer)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct SettingsRow<Content: View>: View {
    let title: String
    let subtitle: String?
    let content: Content

    init(title: String, subtitle: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12))
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            content
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }
}

struct SettingsDivider: View {
    var body: some View {
        Divider().padding(.leading, 12)
    }
}

struct SettingsToggleRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        SettingsRow(title: title, subtitle: subtitle) {
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
        }
    }
}

struct GeneralSettingsView: View {
    @EnvironmentObject private var browser: BrowserModel
    @StateObject private var launchAtLogin = LaunchAtLoginManager()
    @State private var settingDefault = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsSection(title: "Startup") {
                SettingsRow(title: "On startup") {
                    Picker("", selection: $browser.startupBehavior) {
                        ForEach(SlingStartupBehavior.allCases) { behavior in
                            Text(behavior.title).tag(behavior)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 235)
                }
                SettingsDivider()
                SettingsRow(title: "Homepage", subtitle: "Used for new tabs and when Sling opens to your homepage.") {
                    TextField("https://www.apple.com", text: $browser.homepage)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 235)
                }
            }

            SettingsSection(title: "Browser", footer: "macOS asks for confirmation before changing the default web browser. Installing Sling in /Applications gives the most reliable result.") {
                SettingsToggleRow(
                    title: "Open Sling at login",
                    subtitle: "Start Sling automatically when you sign in to your Mac.",
                    isOn: Binding(
                        get: { launchAtLogin.isEnabled },
                        set: { launchAtLogin.setEnabled($0) }
                    )
                )
                SettingsDivider()
                SettingsRow(
                    title: "Default web browser",
                    subtitle: browser.isDefaultBrowser ? "Sling is your default web browser." : "Another browser is currently the default."
                ) {
                    HStack(spacing: 8) {
                        if browser.isDefaultBrowser {
                            Label("Default", systemImage: "checkmark.circle.fill")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(.green)
                        } else {
                            Button(settingDefault ? "Setting…" : "Set as Default") {
                                settingDefault = true
                                Task {
                                    do {
                                        try await DefaultBrowserManager.setAsDefault()
                                    } catch {
                                        browser.statusMessage = "Could not set the default browser: \(error.localizedDescription)"
                                    }
                                    settingDefault = false
                                    browser.refreshDefaultBrowserStatus()
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(settingDefault)
                        }
                    }
                }
            }

            if let error = launchAtLogin.errorMessage {
                Text(error)
                    .font(.system(size: 10))
                    .foregroundStyle(.red)
            }

            SettingsSection(title: "Sling", footer: "Sling is built on WebKit, the same browser engine that powers Safari. It does not reuse Safari's private data stores.") {
                SettingsRow(title: "Version", subtitle: "macOS 26 · Universal (Intel and Apple Silicon)") {
                    Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .onAppear {
            browser.refreshDefaultBrowserStatus()
            launchAtLogin.refresh()
        }
    }
}

struct AppearanceSettingsView: View {
    @EnvironmentObject private var browser: BrowserModel
    @AppStorage("Sling.appearance") private var appearanceRaw = SlingAppearance.system.rawValue

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsSection(title: "Layout", footer: "Mac-like keeps navigation compact at the top. Sidebar keeps tabs, Favorites, Reading List, and history beside the page.") {
                HStack(spacing: 10) {
                    ForEach(SlingLayoutMode.allCases) { mode in
                        LayoutChoiceCard(mode: mode, selected: browser.layoutMode == mode) {
                            browser.layoutMode = mode
                        }
                    }
                }
                .padding(12)
            }

            SettingsSection(title: "Appearance") {
                SettingsRow(title: "Theme", subtitle: "Follow the system appearance or choose a fixed theme.") {
                    Picker("", selection: $appearanceRaw) {
                        ForEach(SlingAppearance.allCases) { appearance in
                            Text(appearance.title).tag(appearance.rawValue)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 150)
                }
                SettingsDivider()
                SettingsRow(title: "Window materials", subtitle: "Sling uses Liquid Glass on macOS 26 and system materials on earlier releases.") {
                    Label("Liquid Glass", systemImage: "sparkles")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.blue)
                }
            }
        }
    }
}

struct LayoutChoiceCard: View {
    let mode: SlingLayoutMode
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(0.055))
                        .frame(height: 62)
                    MiniLayoutPreview(mode: mode)
                        .padding(7)
                }
                HStack(spacing: 5) {
                    Image(systemName: mode.symbol)
                        .font(.system(size: 10))
                    Text(mode.title)
                        .font(.system(size: 11.5, weight: .semibold))
                    Spacer()
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(Color.accentColor)
                    }
                }
                Text(mode.subtitle)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(selected ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: selected ? 1.5 : 1)
            }
        }
        .buttonStyle(.plain)
    }
}

struct MiniLayoutPreview: View {
    let mode: SlingLayoutMode

    var body: some View {
        HStack(spacing: 3) {
            if mode == .sidebar {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.accentColor.opacity(0.22))
                    .frame(width: 28)
            }
            VStack(spacing: 3) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.primary.opacity(0.14))
                    .frame(height: 8)
                RoundedRectangle(cornerRadius: 2)
                    .fill(Color.primary.opacity(0.07))
                    .frame(maxHeight: .infinity)
            }
        }
    }
}

struct SearchSettingsView: View {
    @EnvironmentObject private var browser: BrowserModel

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsSection(title: "Search", footer: "Predictive typing combines your bookmarks and history with suggestions from the selected search engine.") {
                SettingsRow(title: "Search engine") {
                    Picker("", selection: $browser.searchEngine) {
                        ForEach(SlingSearchEngine.allCases) { engine in
                            Label(engine.title, systemImage: engine.symbol).tag(engine)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 190)
                }
                SettingsDivider()
                SettingsToggleRow(
                    title: "Predictive typing",
                    subtitle: "Show address-bar suggestions from favorites, history, and the web as you type.",
                    isOn: $browser.predictiveTypingEnabled
                )
                SettingsDivider()
                SettingsRow(title: "Homepage", subtitle: "The page Sling opens for a new homepage tab.") {
                    TextField("https://www.apple.com", text: $browser.homepage)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 235)
                }
            }

            SettingsSection(title: "How suggestions work") {
                SettingsRow(title: "Local matches", subtitle: "Sling searches your bookmarks and browsing history on this Mac.") {
                    Image(systemName: "internaldrive")
                        .foregroundStyle(.secondary)
                }
                SettingsDivider()
                SettingsRow(title: "Web suggestions", subtitle: "Queries are sent directly to your selected search engine. No suggestion data is stored by Sling.") {
                    Image(systemName: "network")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}
