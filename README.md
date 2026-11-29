# Sling

Sling is a lightweight browser for macOS 26, built with SwiftUI and WebKit, the engine behind Safari. It is a native Xcode application with a universal `x86_64 arm64` build, Liquid Glass materials, two browser layouts, default-on content blocking, a Keychain-backed password vault, Safari migration, predictive typing, and an Apple-style Settings window.

The app is intentionally small: no Electron, no Chromium download, no third-party runtime, and no bundled web server. WebKit is provided by macOS, so the browser shell stays light while rendering pages with Safari's engine.

## What is included

| Area | Details |
| --- | --- |
| App | SwiftUI `@main` app named **Sling**, bundle identifier `com.sling.browser`, macOS 26 deployment target, Intel and Apple Silicon architectures |
| Browser engine | `WKWebView` with WebKit content rule lists, native WebAuthn/passkeys, downloads, file uploads, JavaScript dialogs, and pop-up handling |
| Layouts | **Mac-like** mode with a floating tab strip and compact toolbar; **Sidebar** mode with tabs, Favorites, Reading List, and history beside the page |
| Design | Liquid Glass toolbar and overlays on macOS 26, system materials as a fallback, custom Finder-over-globe app icon in ten macOS sizes |
| Content blocking | Default-on bundled `WKContentRuleList` targeting major ad, tracker, and analytics domains; toggle from the toolbar shield or Settings |
| Passwords | Keychain-encrypted vault, Apple Passwords CSV import/export, site matching, login-form detection, one-click fill, and save-login prompts |
| Safari migration | Bookmarks, Favorites, Reading List, history, open tabs, homepage, search engine, and Apple Passwords CSV |
| Predictive typing | Local bookmark/history matches plus live suggestions from Google, Bing, or DuckDuckGo |
| Default browser | `http`/`https` registration and a one-click `NSWorkspace` request in Settings |
| Settings | Apple-style sidebar with search and General, Appearance, Search, Privacy, Passwords, Safari Import, Default Browser, Advanced, and About panes |
| Installer | Double-clickable `Install Sling.command`, terminal `build.sh`, and `uninstall.command` |

## Build and install

The package contains source code and installation tooling, not a precompiled `.app`. It was assembled in a Linux sandbox, where Apple's Xcode toolchain is unavailable. On a Mac, the installer compiles the project locally with Xcode and installs the result.

### Fast path

1. Double-click **Install Sling.command**.
2. Approve opening the script if Gatekeeper asks.
3. Wait for the build, then Sling opens from `/Applications` or `~/Applications`.

### Terminal path

```bash
./build.sh
open .build/Build/Products/Release/Sling.app
```

### Xcode path

Open `Sling.xcodeproj`, select the **Sling** scheme and **My Mac**, choose a development team if Xcode asks, and press Command-R. The shared scheme is already checked in.

Requirements are macOS 26, Xcode 26.x, and command-line tools selected. Xcode 26 is the last Xcode release that runs on Intel Macs; Xcode 27 requires Apple Silicon. See [INSTALL.md](INSTALL.md) for signing, default-browser, Safari import, and troubleshooting details.

## Using Sling

The address bar accepts full URLs, bare domains, and search queries. Press Command-L to focus it, Command-T for a new tab, Command-W to close the current tab, Command-R to reload, and Command-[ / Command-] to navigate back and forward. The layout menu in the toolbar switches between Mac-like and Sidebar modes; the choice is remembered.

The shield menu controls ad/tracker blocking and pop-up blocking. Blocking is on by default. The key button opens Sling's password popover for the current site, where you can fill a saved login or open the full password manager. When a login field is focused, matching credentials appear in a panel above the page.

Settings uses an Apple-style sidebar and grouped rows. Search filters the pane list. General controls startup, homepage, launch at login, and the default browser. Appearance switches the layout and theme. Search controls the engine, predictive typing, and homepage. Privacy clears history and website data. Passwords imports and manages credentials. Safari Import handles migration. Advanced exposes JavaScript, data-folder, Full Disk Access, and welcome-screen controls.

## Apple Passwords: what is possible on macOS

Apple's public documentation says WebKit handles Web Authentication challenges and requests credentials from the person using the browser. The browser-specific Authentication Services APIs cover **passkeys and security keys**, not Safari's stored website passwords. On macOS, iCloud Keychain website passwords are readable only by Safari; there is no supported API for a third-party browser to query them for arbitrary domains. The `com.apple.developer.web-browser` entitlement is an iOS/iPadOS/Mac Catalyst managed entitlement, not a native macOS password-autofill hook.

Sling is therefore honest about the boundary:

- **Passkeys and security keys** work through WebKit's native WebAuthn support.
- **Website passwords** live in Sling's own Keychain-encrypted vault.
- **Apple Passwords migration** uses the Passwords app's supported CSV export (`File > Export All Passwords to File`), imported in Settings > Passwords.
- Sling detects login forms, shows matching saved logins, fills them, and offers to save new credentials after submission.

This is the same practical approach used by other WebKit-based third-party browsers. It does not pretend to read Safari's protected password database.

## Safari migration details

Sling reads Safari's `Bookmarks.plist`, `History.db`, `LastSession.plist`, and `com.apple.Safari.plist` only after you select a file or the Safari folder in an open panel. The import covers bookmarks, Favorites, Reading List, browsing history, open tabs, homepage, search engine, and an Apple Passwords CSV if one is present.

Safari cookies and signed-in sessions cannot be moved: websites bind them to Safari's protected cookie storage. Safari extensions are not compatible with Sling, credit cards are not exported by Safari, and iCloud tabs are synced through Safari's private CloudKit store. Those limitations are stated in the Safari Import pane.

History reads may require Full Disk Access because macOS protects Safari's database. Sling copies `History.db` and its WAL/SHM sidecars to a temporary directory and opens the copy, so the live Safari database is not changed.

## Architecture

```text
Sling/
├── Sling.xcodeproj/                  Xcode project and shared scheme
├── Sling/
│   ├── Info.plist                    Bundle metadata and http/https registration
│   ├── Sling.entitlements            App Sandbox, network, Downloads, user-selected reads/writes
│   ├── Resources/
│   │   ├── blocker.json              Bundled WebKit content blocker
│   │   └── Assets.xcassets/          Finder-over-globe app icon
│   └── Sources/
│       ├── SlingApp.swift            App entry point, commands, Settings scene
│       ├── BrowserModel.swift        Tabs, settings, session, URL/search logic, suggestions
│       ├── BrowserLibrary.swift      Bookmarks, Reading List, history persistence
│       ├── WebViewStore.swift        WKWebView tabs, blocker, downloads, dialogs, popups
│       ├── WebViewRepresentable.swift SwiftUI/AppKit WebKit container
│       ├── ContentView.swift         Mac-like and Sidebar browser UI
│       ├── PasswordVault.swift       Keychain vault and Apple Passwords CSV
│       ├── PasswordAutofill.swift    Login-form JavaScript bridge
│       ├── PasswordViews.swift       Password popover, manager, editors, save sheet
│       ├── SafariMigration.swift     Safari plist/SQLite readers and importer
│       ├── DefaultBrowserManager.swift Default browser and launch-at-login
│       ├── SettingsView.swift        Settings shell and General/Appearance/Search
│       ├── SettingsPanes.swift       Privacy/Passwords/Safari/Default/Advanced/About
│       └── WelcomeView.swift         First-run welcome and Safari import
├── Install Sling.command             Double-click installer
├── build.sh                          Terminal build and ad-hoc signing
├── uninstall.command                 App and optional data removal
├── INSTALL.md                        Installation and troubleshooting
└── README.md                         This file
```

Sling uses no third-party Swift packages. WebKit, Security, ServiceManagement, SQLite3, AppKit, and SwiftUI are system frameworks. `project.pbxproj` links `libsqlite3` for Safari history reads.

## Privacy and security notes

Sling stores its own bookmarks, Reading List, history, and session as JSON in its Application Support folder inside the app sandbox container. The password vault is a single JSON payload encrypted at rest by the macOS Keychain as a generic-password item with service `com.sling.browser.password-vault`. The app is sandboxed, has outgoing network access, can read and write user-selected files, can use the camera and microphone only after a website asks and macOS approves, and can read/write the Downloads folder for downloads. It does not include analytics, telemetry, or a remote update service.

The bundled blocker is deliberately modest and maintained in `Sling/Resources/blocker.json`. It is a starter list, not a complete EasyList replacement. A production browser should add a signed, updatable ruleset and a privacy review process.

Sling is an independent browser shell. Safari, Apple Passwords, Finder, macOS, and WebKit are trademarks or products of Apple Inc. WebKit is an open-source browser engine.
