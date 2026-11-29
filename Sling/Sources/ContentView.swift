import SwiftUI
import AppKit
import Combine

struct ContentView: View {
    @EnvironmentObject private var browser: BrowserModel
    @EnvironmentObject private var vault: PasswordVault
    @EnvironmentObject private var library: BrowserLibrary
    @EnvironmentObject private var migration: SafariMigrationController
    @EnvironmentObject private var webStore: WebViewStore
    @EnvironmentObject private var router: URLRouter

    var body: some View {
        Group {
            if browser.layoutMode == .sidebar {
                SidebarBrowserView()
            } else {
                MacLikeBrowserView()
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $browser.showPasswordManager) {
            PasswordManagerView()
                .environmentObject(browser)
                .environmentObject(vault)
                .environmentObject(webStore)
        }
        .sheet(item: $webStore.pendingLogin) { login in
            SaveLoginSheet(login: login)
                .environmentObject(vault)
        }
        .sheet(isPresented: $browser.showWelcome) {
            WelcomeView()
                .environmentObject(browser)
                .environmentObject(migration)
                .environmentObject(library)
                .environmentObject(vault)
        }
        .alert("Sling", isPresented: Binding(
            get: { browser.statusMessage != nil },
            set: { if !$0 { browser.statusMessage = nil } }
        )) {
            Button("OK") { browser.statusMessage = nil }
        } message: {
            Text(browser.statusMessage ?? "")
        }
        .onAppear { openPendingURLs() }
        .onChange(of: router.pendingURLs) { _, _ in openPendingURLs() }
    }

    private func openPendingURLs() {
        for url in router.consume() {
            browser.addTab(url: url)
        }
    }
}

struct MacLikeBrowserView: View {
    var body: some View {
        VStack(spacing: 0) {
            TabStrip()
            BrowserToolbar()
            WebContent()
        }
    }
}

struct SidebarBrowserView: View {
    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 215, ideal: 245, max: 300)
        } detail: {
            VStack(spacing: 0) {
                BrowserToolbar()
                WebContent()
            }
        }
        .navigationSplitViewStyle(.balanced)
    }
}

struct WebContent: View {
    @EnvironmentObject private var browser: BrowserModel
    @EnvironmentObject private var vault: PasswordVault
    @EnvironmentObject private var webStore: WebViewStore

    var body: some View {
        ZStack(alignment: .top) {
            if let tab = browser.selectedTab {
                SlingWebView(store: webStore, tab: tab)
                    .id(tab.id)
                    .ignoresSafeArea(edges: .bottom)
            } else {
                ContentUnavailableView("No Tab Open", systemImage: "globe", description: Text("Press Command-T to open a new tab."))
            }

            if webStore.showLoginSuggestions, let host = webStore.loginFormHost {
                LoginSuggestionPanel(host: host)
                    .padding(.top, 12)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(5)
            }

            VStack {
                Spacer()
                if let message = webStore.fillMessage {
                    Toast(message: message) { webStore.fillMessage = nil }
                        .padding(.bottom, 18)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: webStore.fillMessage)
        }
        .animation(.snappy(duration: 0.22), value: webStore.showLoginSuggestions)
    }
}

struct TabStrip: View {
    @EnvironmentObject private var browser: BrowserModel

    var body: some View {
        HStack(spacing: 7) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(browser.tabs) { tab in
                        TabChip(tab: tab)
                    }
                }
                .padding(.vertical, 2)
            }
            Button {
                browser.addTab()
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .semibold))
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("New Tab (⌘T)")
            Spacer(minLength: 0)
        }
        .padding(.leading, 78)
        .padding(.trailing, 10)
        .padding(.top, 6)
    }
}

struct TabChip: View {
    @EnvironmentObject private var browser: BrowserModel
    let tab: BrowserTab
    private var active: Bool { tab.id == browser.selectedTabID }

    var body: some View {
        HStack(spacing: 6) {
            if tab.isLoading {
                ProgressView().controlSize(.mini)
            } else {
                Image(systemName: "globe")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(active ? Color.accentColor : .secondary)
            }
            Text(tab.title)
                .font(.system(size: 11.5, weight: active ? .semibold : .regular))
                .lineLimit(1)
                .truncationMode(.tail)
            if active {
                Button {
                    browser.closeTab(tab)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 7.5, weight: .bold))
                        .frame(width: 14, height: 14)
                        .background(Color.primary.opacity(0.08), in: Circle())
                }
                .buttonStyle(.plain)
                .help("Close Tab")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .frame(maxWidth: 195, alignment: .leading)
        .background {
            if active {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color(nsColor: .textBackgroundColor).opacity(0.72))
                    .overlay(RoundedRectangle(cornerRadius: 9).stroke(Color.primary.opacity(0.07)))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { browser.select(tab) }
    }
}

struct BrowserToolbar: View {
    @EnvironmentObject private var browser: BrowserModel
    @EnvironmentObject private var webStore: WebViewStore
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        HStack(spacing: 5) {
            ToolbarIconButton(systemName: "chevron.left", help: "Back") {
                webStore.goBack(tabID: browser.selectedTabID)
            }
            .disabled(!webStore.canGoBack)

            ToolbarIconButton(systemName: "chevron.right", help: "Forward") {
                webStore.goForward(tabID: browser.selectedTabID)
            }
            .disabled(!webStore.canGoForward)

            ToolbarIconButton(systemName: webStore.isLoading ? "xmark" : "arrow.clockwise", help: webStore.isLoading ? "Stop" : "Reload") {
                if webStore.isLoading {
                    webStore.stopLoading(tabID: browser.selectedTabID)
                } else {
                    webStore.reload(tabID: browser.selectedTabID)
                }
            }

            AddressBar()

            BookmarkToolbarButton()

            PasswordToolbarButton()

            Menu {
                Toggle("Block Ads and Trackers", isOn: $browser.blockerEnabled)
                Toggle("Block Pop-up Windows", isOn: $browser.blockPopups)
                Divider()
                Button("Content Blocker Settings…") { openSettings() }
            } label: {
                Image(systemName: browser.blockerEnabled ? "shield.fill" : "shield.slash")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(browser.blockerEnabled ? Color.green : Color.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Content Blocker")

            Menu {
                Picker("Layout", selection: $browser.layoutMode) {
                    ForEach(SlingLayoutMode.allCases) { mode in
                        Label(mode.title, systemImage: mode.symbol).tag(mode)
                    }
                }
            } label: {
                Image(systemName: browser.layoutMode.symbol)
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Switch Layout")

            ToolbarIconButton(systemName: "gearshape", help: "Settings") {
                openSettings()
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .slingGlass(cornerRadius: 15)
        .padding(.horizontal, 10)
        .padding(.bottom, 7)
    }
}

struct AddressBar: View {
    @EnvironmentObject private var browser: BrowserModel
    @EnvironmentObject private var library: BrowserLibrary
    @EnvironmentObject private var webStore: WebViewStore
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: browser.selectedTab?.url.scheme == "https" ? "lock.fill" : "globe")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.secondary)

            TextField("Search or enter website address", text: $browser.addressText)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($focused)
                .onSubmit(submit)
                .onReceive(NotificationCenter.default.publisher(for: .slingFocusAddressBar)) { _ in
                    focused = true
                }
                .onChange(of: browser.addressText) { _, newValue in
                    guard focused else { return }
                    browser.updateSuggestions(for: newValue, library: library)
                }

            if browser.isLoadingSuggestions {
                ProgressView().controlSize(.mini)
            }

            if browser.blockerEnabled {
                Image(systemName: "shield.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.green)
                    .help("Content blocker is on")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.62), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.06), lineWidth: 1)
        }
        .frame(minWidth: 220, maxWidth: .infinity)
        .overlay(alignment: .topLeading) {
            if focused && !browser.suggestions.isEmpty {
                SuggestionList()
                    .offset(y: 36)
                    .zIndex(50)
            }
        }
    }

    private func submit() {
        browser.cancelSuggestions()
        focused = false
        guard let url = browser.navigate() else { return }
        if let scheme = url.scheme?.lowercased(), !["http", "https", "about", "data", "blob", "file"].contains(scheme) {
            NSWorkspace.shared.open(url)
            return
        }
        browser.load(url)
        webStore.load(url, in: browser.selectedTabID)
    }
}

struct SuggestionList: View {
    @EnvironmentObject private var browser: BrowserModel
    @EnvironmentObject private var webStore: WebViewStore

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(browser.suggestions) { suggestion in
                Button {
                    choose(suggestion)
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: suggestion.symbol)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .frame(width: 16)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(suggestion.title).font(.system(size: 12.5)).lineLimit(1)
                            Text(suggestion.subtitle).font(.system(size: 10)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        if suggestion.id == browser.suggestions.first?.id {
                            Text("↵").font(.system(size: 10)).foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if suggestion.id != browser.suggestions.last?.id { Divider().padding(.leading, 34) }
            }
        }
        .padding(.vertical, 4)
        .frame(width: 520)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
    }

    private func choose(_ suggestion: AddressSuggestion) {
        browser.addressText = suggestion.url?.absoluteString ?? suggestion.title
        browser.cancelSuggestions()
        guard let url = suggestion.url ?? browser.navigate() else { return }
        if let scheme = url.scheme?.lowercased(), !["http", "https", "about", "data", "blob", "file"].contains(scheme) {
            NSWorkspace.shared.open(url)
            return
        }
        browser.load(url)
        webStore.load(url, in: browser.selectedTabID)
    }
}

struct BookmarkToolbarButton: View {
    @EnvironmentObject private var browser: BrowserModel
    @EnvironmentObject private var library: BrowserLibrary

    private var tab: BrowserTab? { browser.selectedTab }
    private var url: String { tab?.url.absoluteString ?? "" }
    private var bookmarked: Bool { !url.isEmpty && library.isBookmarked(url: url) }
    private var inReadingList: Bool { !url.isEmpty && library.isInReadingList(url: url) }

    var body: some View {
        Menu {
            Button(bookmarked ? "Remove Bookmark" : "Add Bookmark") {
                guard let tab else { return }
                library.toggleBookmark(title: tab.title, url: tab.url.absoluteString)
            }
            Button(inReadingList ? "Remove from Reading List" : "Add to Reading List") {
                guard let tab else { return }
                library.toggleReadingList(title: tab.title, url: tab.url.absoluteString)
            }
        } label: {
            Image(systemName: bookmarked ? "bookmark.fill" : "bookmark")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(bookmarked ? Color.accentColor : Color.primary)
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Bookmark")
        .disabled(tab == nil)
    }
}

struct PasswordToolbarButton: View {
    @EnvironmentObject private var browser: BrowserModel
    @EnvironmentObject private var vault: PasswordVault
    @EnvironmentObject private var webStore: WebViewStore
    @State private var showingPopover = false

    private var matchCount: Int {
        vault.credentials(for: webStore.currentHost ?? "").count
    }

    var body: some View {
        Button {
            showingPopover.toggle()
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: matchCount > 0 ? "key.fill" : "key")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 28, height: 28)
                if matchCount > 0 {
                    Text("\(matchCount)")
                        .font(.system(size: 7, weight: .bold))
                        .foregroundStyle(.white)
                        .padding(3)
                        .background(Color.accentColor, in: Circle())
                        .offset(x: 4, y: -3)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Passwords")
        .popover(isPresented: $showingPopover, arrowEdge: .bottom) {
            PasswordPopoverView()
                .environmentObject(browser)
                .environmentObject(vault)
                .environmentObject(webStore)
        }
    }
}

struct LoginSuggestionPanel: View {
    @EnvironmentObject private var browser: BrowserModel
    @EnvironmentObject private var vault: PasswordVault
    @EnvironmentObject private var webStore: WebViewStore
    let host: String

    private var matches: [Credential] { vault.credentials(for: host) }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                Image(systemName: "key.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.yellow)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Log in to \(host)")
                        .font(.system(size: 12.5, weight: .semibold))
                    Text("Use a saved password")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    webStore.dismissLoginSuggestions()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Dismiss")
            }

            ForEach(matches.prefix(3)) { credential in
                Button {
                    webStore.fill(credential, in: browser.selectedTabID)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "person.crop.circle")
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(credential.username.isEmpty ? credential.displayTitle : credential.username)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                            Text(credential.displayTitle)
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer()
                        Text("Fill")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Color.accentColor)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            HStack {
                Button("Manage Passwords") {
                    browser.showPasswordManager = true
                }
                .font(.system(size: 10.5))
                Spacer()
                Text("\(matches.count) saved for this site")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(11)
        .frame(width: 390)
        .slingGlass(cornerRadius: 16)
        .shadow(color: .black.opacity(0.2), radius: 20, y: 9)
    }
}

struct SidebarView: View {
    @EnvironmentObject private var browser: BrowserModel
    @EnvironmentObject private var library: BrowserLibrary
    @EnvironmentObject private var vault: PasswordVault
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 26, height: 26)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                Text("Sling")
                    .font(.system(size: 16, weight: .semibold, design: .rounded))
                Spacer()
                Button {
                    browser.addTab()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 24, height: 24)
                        .background(Color.primary.opacity(0.07), in: Circle())
                }
                .buttonStyle(.plain)
                .help("New Tab")
            }
            .padding(.horizontal, 14)
            .padding(.top, 30)
            .padding(.bottom, 8)

            List {
                Section {
                    ForEach(browser.tabs) { tab in
                        SidebarRow(symbol: tab.id == browser.selectedTabID ? "globe" : "circle", title: tab.title, subtitle: tab.url.host) {
                            browser.select(tab)
                        }
                    }
                } header: {
                    Text("Tabs")
                }

                Section {
                    if library.bookmarks.isEmpty {
                        Text("Bookmark pages to keep them here.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(library.bookmarks.prefix(6)) { bookmark in
                            SidebarRow(symbol: "bookmark.fill", title: bookmark.title, subtitle: URL(string: bookmark.url)?.host) {
                                open(bookmark.url)
                            }
                        }
                    }
                } header: {
                    Text("Favorites")
                }

                Section {
                    if library.readingList.isEmpty {
                        Text("Save pages to your Reading List.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(library.readingList.prefix(5)) { item in
                            SidebarRow(symbol: "eyeglasses", title: item.title, subtitle: URL(string: item.url)?.host) {
                                open(item.url)
                            }
                        }
                    }
                } header: {
                    Text("Reading List")
                }

                Section {
                    if library.history.isEmpty {
                        Text("Pages you visit appear here.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(library.history.prefix(5)) { entry in
                            SidebarRow(symbol: "clock", title: entry.title, subtitle: URL(string: entry.url)?.host) {
                                open(entry.url)
                            }
                        }
                    }
                } header: {
                    Text("History")
                }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)

            HStack(spacing: 4) {
                Button {
                    browser.showPasswordManager = true
                } label: {
                    Label("Passwords", systemImage: "key.fill")
                        .labelStyle(.iconOnly)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .help("Passwords (\(vault.credentials.count))")

                Button {
                    NSWorkspace.shared.open(FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser)
                } label: {
                    Image(systemName: "arrow.down.circle")
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .help("Downloads")

                Spacer()

                Button {
                    openSettings()
                } label: {
                    Image(systemName: "gearshape")
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .help("Settings")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(.thinMaterial)
        }
    }

    private func open(_ string: String) {
        guard let url = URL(string: string) else { return }
        browser.addTab(url: url)
    }
}

struct SidebarRow: View {
    let symbol: String
    let title: String
    var subtitle: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: symbol)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .frame(width: 14)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 11.5))
                        .lineLimit(1)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct ToolbarIconButton: View {
    let systemName: String
    let help: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12.5, weight: .medium))
                .frame(width: 27, height: 27)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

struct Toast: View {
    let message: String
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text(message)
                .font(.system(size: 11.5))
                .lineLimit(2)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().stroke(Color.primary.opacity(0.08)))
        .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
    }
}

struct GlassPanelModifier: ViewModifier {
    var cornerRadius: CGFloat = 12

    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
        } else {
            content.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
    }
}

extension View {
    func slingGlass(cornerRadius: CGFloat = 12) -> some View {
        modifier(GlassPanelModifier(cornerRadius: cornerRadius))
    }
}
