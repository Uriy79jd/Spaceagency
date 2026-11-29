import SwiftUI
import AppKit
import WebKit
import UniformTypeIdentifiers

struct PrivacySettingsView: View {
    @EnvironmentObject private var browser: BrowserModel
    @EnvironmentObject private var library: BrowserLibrary
    @State private var clearingWebsiteData = false
    @State private var showClearHistoryConfirmation = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsSection(title: "Content Blocking", footer: "Sling ships with a bundled WebKit content rule list that blocks common advertising, tracking, and pop-up domains. It is a starter list, not a full EasyList replacement.") {
                SettingsToggleRow(
                    title: "Block ads and trackers",
                    subtitle: "Use Sling's bundled content blocker on every website.",
                    isOn: $browser.blockerEnabled
                )
                SettingsDivider()
                SettingsToggleRow(
                    title: "Block pop-up windows",
                    subtitle: "Allow pop-ups you open by clicking a link, but block scripted windows.",
                    isOn: $browser.blockPopups
                )
            }

            SettingsSection(title: "Browsing Data") {
                SettingsRow(title: "History", subtitle: "\(library.history.count) visited pages stored on this Mac.") {
                    Button("Clear History", role: .destructive) {
                        showClearHistoryConfirmation = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                SettingsDivider()
                SettingsRow(title: "Website data", subtitle: "Cookies, caches, local storage, and service workers.") {
                    Button(clearingWebsiteData ? "Clearing…" : "Clear Website Data") {
                        clearingWebsiteData = true
                        Task {
                            await browser.clearBrowsingData()
                            clearingWebsiteData = false
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(clearingWebsiteData)
                }
            }

            SettingsSection(title: "Privacy") {
                SettingsRow(title: "Passwords and passkeys", subtitle: "Sling stores saved logins in your macOS Keychain. Passkeys use WebKit's native WebAuthn support.") {
                    Image(systemName: "lock.shield.fill")
                        .foregroundStyle(.green)
                }
                SettingsDivider()
                SettingsRow(title: "Safari data", subtitle: "Sling never reads Safari's private databases without your explicit file or folder selection.") {
                    Image(systemName: "hand.raised.fill")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .confirmationDialog("Clear all browsing history?", isPresented: $showClearHistoryConfirmation) {
            Button("Clear History", role: .destructive) {
                library.clearHistory()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This removes the history Sling has stored. It does not change Safari's history.")
        }
    }
}

struct PasswordsSettingsView: View {
    @EnvironmentObject private var browser: BrowserModel
    @EnvironmentObject private var vault: PasswordVault
    @State private var showingManager = false
    @State private var importing = false
    @State private var alertMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsSection(title: "Password Vault", footer: "Sling's vault is encrypted by the macOS Keychain. It is separate from Safari's password store.") {
                SettingsRow(title: "Saved passwords", subtitle: "\(vault.credentials.count) logins available to Sling.") {
                    Button("Open Password Manager") { showingManager = true }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                SettingsDivider()
                SettingsToggleRow(
                    title: "Offer to save logins",
                    subtitle: "After you submit a login form, ask whether to save the new password.",
                    isOn: $browser.offerToSaveLogins
                )
            }

            SettingsSection(title: "Apple Passwords", footer: "Apple does not expose Safari's password store to third-party browsers on macOS. Export your logins from the Passwords app, then import the CSV here. Passkeys continue to work through WebKit.") {
                SettingsRow(title: "Import from Apple Passwords", subtitle: "Choose the CSV exported with File > Export All Passwords to File.") {
                    Button(importing ? "Importing…" : "Import CSV…") { importCSV() }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(importing)
                }
                SettingsDivider()
                SettingsRow(title: "Open Apple Passwords", subtitle: "View or export your logins in the system Passwords app.") {
                    Button("Open Passwords") { vault.openApplePasswords() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                SettingsDivider()
                SettingsRow(title: "System AutoFill settings", subtitle: "Choose credential providers and manage AutoFill for macOS.") {
                    Button("Open Settings") { vault.openAutoFillSettings() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }

            if let message = vault.lastMessage {
                Label(message, systemImage: "checkmark.circle.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.green)
            }
            if let error = vault.lastError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.orange)
            }

            SettingsSection(title: "How autofill works") {
                SettingsRow(title: "Safari-style suggestions", subtitle: "When a login form is focused, Sling shows matching saved logins above the page.") {
                    Image(systemName: "key.horizontal.fill")
                        .foregroundStyle(.yellow)
                }
                SettingsDivider()
                SettingsRow(title: "One-click fill", subtitle: "Choose a login to fill the username and password fields.") {
                    Image(systemName: "cursorarrow.click.2")
                        .foregroundStyle(.secondary)
                }
                SettingsDivider()
                SettingsRow(title: "Save new logins", subtitle: "After submitting a form, Sling can offer to save the credentials to your vault.") {
                    Image(systemName: "square.and.arrow.down")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .sheet(isPresented: $showingManager) {
            PasswordManagerView()
                .environmentObject(browser)
                .environmentObject(vault)
        }
        .alert("Sling Passwords", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("OK") { alertMessage = nil }
        } message: {
            Text(alertMessage ?? "")
        }
    }

    private func importCSV() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        panel.message = "Choose the CSV exported from Apple Passwords."
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                importing = true
                do {
                    let count = try vault.importApplePasswordsCSV(from: url)
                    alertMessage = "Imported \(count) passwords into Sling's Keychain vault."
                } catch {
                    alertMessage = error.localizedDescription
                }
                importing = false
            }
        }
    }
}

struct SafariImportSettingsView: View {
    @EnvironmentObject private var browser: BrowserModel
    @EnvironmentObject private var library: BrowserLibrary
    @EnvironmentObject private var vault: PasswordVault
    @EnvironmentObject private var migration: SafariMigrationController

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsSection(title: "Migrate from Safari", footer: "Sling reads Safari files only when you choose the Safari folder or individual files. Safari should be quit for the most reliable import.") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Bring your bookmarks, Reading List, history, open tabs, homepage, search engine, and Apple Passwords CSV into Sling.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: 8) {
                        Button("Import Everything") { importEverything() }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                            .disabled(migration.isImporting)

                        Button("Choose Safari Folder…") {
                            Task { await migration.importSafariFolder(into: browser, library: library, vault: vault) }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(migration.isImporting)
                    }

                    if migration.isImporting {
                        HStack(spacing: 7) {
                            ProgressView().controlSize(.small)
                            Text(migration.progress)
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .padding(12)
            }

            SettingsSection(title: "Individual Imports") {
                importRow("Bookmarks and Reading List", subtitle: "Safari's Bookmarks.plist", symbol: "bookmark.fill") {
                    Task { await migration.importBookmarks(into: library) }
                }
                SettingsDivider()
                importRow("History", subtitle: "Safari's History.db", symbol: "clock.arrow.circlepath") {
                    Task { await migration.importHistory(into: library) }
                }
                SettingsDivider()
                importRow("Open tabs", subtitle: "Safari's LastSession.plist", symbol: "square.on.square") {
                    Task { await migration.importTabs(into: browser) }
                }
                SettingsDivider()
                importRow("Safari settings", subtitle: "Homepage and search engine", symbol: "gearshape.2.fill") {
                    Task { await migration.importSettings(into: browser) }
                }
                SettingsDivider()
                importRow("Apple Passwords CSV", subtitle: "Exported from the Passwords app", symbol: "key.fill") {
                    Task { await migration.importPasswords(into: vault) }
                }
            }

            if let summary = migration.lastSummary {
                SafariImportSummaryView(summary: summary)
            }

            SettingsSection(title: "What transfers", footer: "Cookies and signed-in sessions cannot be transferred because websites bind them to Safari's protected storage. Safari extensions are not compatible with Sling.") {
                transferRow("Bookmarks and Favorites", true)
                SettingsDivider()
                transferRow("Reading List", true)
                SettingsDivider()
                transferRow("Browsing history", true)
                SettingsDivider()
                transferRow("Open tabs", true)
                SettingsDivider()
                transferRow("Homepage and search engine", true)
                SettingsDivider()
                transferRow("Passwords (CSV export and import)", true)
                SettingsDivider()
                transferRow("Cookies, sessions, and extensions", false)
            }

            HStack(spacing: 8) {
                Image(systemName: "lock.doc")
                    .foregroundStyle(.secondary)
                Text("If Safari's files are not readable, grant Sling Full Disk Access or choose the Safari folder manually.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Full Disk Access") { DefaultBrowserManager.openFullDiskAccessSettings() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
    }

    private func importEverything() {
        Task {
            let folder = migration.defaultSafariFolder
            let bookmarks = folder.appendingPathComponent("Bookmarks.plist")
            if FileManager.default.isReadableFile(atPath: bookmarks.path) {
                await migration.importEverything(from: folder, into: browser, library: library, vault: vault)
            } else if let chosen = await migration.chooseSafariFolder() {
                await migration.importEverything(from: chosen, into: browser, library: library, vault: vault)
            }
        }
    }

    private func importRow(_ title: String, subtitle: String, symbol: String, action: @escaping () -> Void) -> some View {
        SettingsRow(title: title, subtitle: subtitle) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .foregroundStyle(.secondary)
                Button("Import…", action: action)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
        }
    }

    private func transferRow(_ title: String, _ supported: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: supported ? "checkmark.circle.fill" : "xmark.circle.fill")
                .foregroundStyle(supported ? .green : .secondary)
            Text(title)
                .font(.system(size: 11.5))
            Spacer()
            Text(supported ? "Included" : "Not transferable")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }
}

struct SafariImportSummaryView: View {
    let summary: SafariImportSummary

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Label("Last Import", systemImage: "checkmark.seal.fill")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.green)
                Spacer()
                Text(summary.date.formatted(date: .abbreviated, time: .shortened))
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 7) {
                count("Bookmarks", summary.bookmarks)
                count("Reading List", summary.readingList)
                count("History", summary.history)
                count("Tabs", summary.tabs)
                count("Passwords", summary.passwords)
            }

            ForEach(summary.messages, id: \.self) { message in
                Label(message, systemImage: "checkmark.circle")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
            ForEach(summary.errors, id: \.self) { error in
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.06)))
    }

    private func count(_ label: String, _ value: Int) -> some View {
        VStack(spacing: 1) {
            Text("\(value)")
                .font(.system(size: 14, weight: .semibold, design: .rounded))
            Text(label)
                .font(.system(size: 8.5))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 6))
    }
}

struct DefaultBrowserSettingsView: View {
    @EnvironmentObject private var browser: BrowserModel
    @State private var settingDefault = false
    @State private var currentDefault = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 14) {
                Image(systemName: browser.isDefaultBrowser ? "checkmark.seal.fill" : "globe")
                    .font(.system(size: 38))
                    .foregroundStyle(browser.isDefaultBrowser ? Color.green : Color.accentColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text(browser.isDefaultBrowser ? "Sling is your default browser" : "Make Sling your default browser")
                        .font(.system(size: 16, weight: .semibold))
                    Text(browser.isDefaultBrowser ? "Links from Mail, Messages, and other apps open in Sling." : "Currently, \(currentDefault.isEmpty ? "another browser" : currentDefault) opens web links.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor).opacity(0.55), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.06)))

            HStack(spacing: 8) {
                Button(settingDefault ? "Setting…" : "Set Sling as Default Browser") {
                    settingDefault = true
                    Task {
                        do {
                            try await DefaultBrowserManager.setAsDefault()
                        } catch {
                            browser.statusMessage = "Could not change the default browser: \(error.localizedDescription)"
                        }
                        settingDefault = false
                        browser.refreshDefaultBrowserStatus()
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(settingDefault)

                Button("Open System Settings") {
                    DefaultBrowserManager.openDefaultBrowserSettings()
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }

            SettingsSection(title: "How it works", footer: "macOS may ask you to confirm the change. Sling must be installed in /Applications for the most reliable registration, and the app must declare the http and https URL schemes.") {
                SettingsRow(title: "Web links", subtitle: "Sling registers as a handler for http:// and https:// links.") {
                    Image(systemName: "link")
                        .foregroundStyle(.secondary)
                }
                SettingsDivider()
                SettingsRow(title: "System confirmation", subtitle: "macOS controls the default browser choice. Sling requests the change through NSWorkspace.") {
                    Image(systemName: "checkmark.shield")
                        .foregroundStyle(.secondary)
                }
                SettingsDivider()
                SettingsRow(title: "Current handler", subtitle: currentDefault.isEmpty ? "Unknown" : currentDefault) {
                    Button("Refresh") {
                        browser.refreshDefaultBrowserStatus()
                        currentDefault = DefaultBrowserManager.currentDefaultApplicationName
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .onAppear {
            browser.refreshDefaultBrowserStatus()
            currentDefault = DefaultBrowserManager.currentDefaultApplicationName
        }
    }
}

struct AdvancedSettingsView: View {
    @EnvironmentObject private var browser: BrowserModel
    @EnvironmentObject private var library: BrowserLibrary
    @State private var clearingWebsiteData = false
    @State private var showWelcomeConfirmation = false

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SettingsSection(title: "Web Content", footer: "Changes to JavaScript apply to newly opened tabs. Reload a tab after changing the content blocker.") {
                SettingsToggleRow(
                    title: "Enable JavaScript",
                    subtitle: "Allow websites to run scripts. Required by most modern sites.",
                    isOn: $browser.javascriptEnabled
                )
                SettingsDivider()
                SettingsRow(title: "Content blocker rules", subtitle: "Bundled blocker.json starter list") {
                    Button("Reveal in Finder") {
                        if let url = Bundle.main.url(forResource: "blocker", withExtension: "json") {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            SettingsSection(title: "Data") {
                SettingsRow(title: "Sling data folder", subtitle: "Session, bookmarks, Reading List, and history are stored here.") {
                    Button("Reveal") { library.revealDataFolder() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                SettingsDivider()
                SettingsRow(title: "Website data", subtitle: "Cookies, caches, local storage, and service workers.") {
                    Button(clearingWebsiteData ? "Clearing…" : "Clear") {
                        clearingWebsiteData = true
                        Task {
                            await browser.clearBrowsingData()
                            clearingWebsiteData = false
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(clearingWebsiteData)
                }
                SettingsDivider()
                SettingsRow(title: "Full Disk Access", subtitle: "Needed only for direct Safari history imports.") {
                    Button("Open Settings") { DefaultBrowserManager.openFullDiskAccessSettings() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }

            SettingsSection(title: "Setup") {
                SettingsRow(title: "Welcome screen", subtitle: "Show the first-run introduction again.") {
                    Button("Show") { showWelcomeConfirmation = true }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }

            SettingsSection(title: "Engine") {
                SettingsRow(title: "Rendering engine", subtitle: "WebKit, provided by macOS") {
                    Text("WebKit")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                SettingsDivider()
                SettingsRow(title: "Architecture", subtitle: "Universal binary") {
                    Text("Intel + Apple Silicon")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .confirmationDialog("Show the Welcome screen again?", isPresented: $showWelcomeConfirmation) {
            Button("Show Welcome Screen") {
                browser.showWelcome = true
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Close Sling Settings to see the welcome screen on the main window.")
        }
    }
}

struct AboutSettingsView: View {
    private var version: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
    }
    private var build: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    }

    var body: some View {
        VStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 86, height: 86)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .shadow(color: .black.opacity(0.18), radius: 14, y: 7)

            VStack(spacing: 3) {
                Text("Sling")
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                Text("Version \(version) (\(build))")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Text("A lightweight browser for macOS 26")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            SettingsSection(title: "Details") {
                SettingsRow(title: "Engine") { Text("WebKit").foregroundStyle(.secondary) }
                SettingsDivider()
                SettingsRow(title: "Architecture") { Text("Universal").foregroundStyle(.secondary) }
                SettingsDivider()
                SettingsRow(title: "Minimum macOS") { Text("26.0").foregroundStyle(.secondary) }
                SettingsDivider()
                SettingsRow(title: "Design") { Text("Liquid Glass").foregroundStyle(.secondary) }
            }
            .frame(maxWidth: 460)

            Text("Sling is an independent browser shell built with SwiftUI and WebKit. Safari, Apple Passwords, and macOS are trademarks of Apple Inc. WebKit is an open-source browser engine.")
                .font(.system(size: 9.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 430)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
    }
}
