# Sling implementation notes and platform constraints

These notes record the Apple platform behavior that shaped Sling's password, default-browser, and Safari-migration features.

## Apple Passwords and Safari password storage

- Apple's **Password use in web browsers** documentation says that when a browser uses `WKWebView`, WebKit automatically handles Web Authentication challenges and requests credentials from the person using the browser. It also says the Authentication Services browser APIs are intended for alternative browser engines, and that `ASAuthorizationController` works with passwords stored in the keychain or managed by third-party credential managers.
  - https://developer.apple.com/documentation/authenticationservices/password-use-in-web-browsers
- Apple's **Passkey use in web browsers** documentation states that the browser-specific APIs cover passkeys and security keys. It describes `ASAuthorizationWebBrowserPublicKeyCredentialManager` for requesting access to a person's passkeys.
  - https://developer.apple.com/documentation/authenticationservices/passkey-use-in-web-browsers
- A detailed July 2026 investigation in the cmux project concluded that there is no supported way for a native macOS, WKWebView-based third-party browser to surface Apple Passwords/iCloud Keychain autofill for arbitrary domains:
  - iCloud Keychain website passwords are readable only by Safari; other apps have no query API.
  - `com.apple.developer.web-browser` is an iOS/iPadOS/Mac Catalyst managed entitlement, not a native macOS autofill hook.
  - The Authentication Services browser APIs opened to third parties cover passkeys/security keys only.
  - WebKit-based browsers such as Kagi's Orion ship their own credential store for this reason.
  - https://github.com/manaflow-ai/cmux/issues/2154
- Apple's **Password AutoFill** overview describes associated domains and text-content types for app and web login forms, and notes that third-party password managers participate through credential-provider extensions.
  - https://developer.apple.com/documentation/security/password-autofill

### What Sling does instead

- Uses WebKit's native WebAuthn/passkey support for passkeys stored in Apple Passwords.
- Ships a Keychain-backed credential vault for website passwords.
- Imports Apple Passwords logins through the supported CSV export:
  - In Passwords: **File > Export All Passwords to File**.
  - Apple's export instructions: https://support.apple.com/guide/passwords/export-passwords-mchl35b12625/mac
  - Export columns are `Title, URL, Username, Password, Notes, OTPAuth`.
  - CSV format reference: https://github.com/rsgill1978/1PasswordExporter/blob/main/docs/ApplePasswords/ApplePasswords.md
- Shows a Safari-style login suggestion card when a login field is focused, fills the selected credential, and offers to save new logins after form submission.

## Default browser on macOS

- Apple's **Preparing your app to be the default web browser** article requires HTTP and HTTPS schemes in `Info.plist`, no `UIWebView`, and a URL/search/bookmark entry point on launch. It describes `com.apple.developer.web-browser` as a managed entitlement for iOS/iPadOS default-browser selection.
  - https://developer.apple.com/documentation/xcode/preparing-your-app-to-be-the-default-browser
- For native macOS, `NSWorkspace.setDefaultApplication(at:toOpenURLsWithScheme:completion:)` is available from macOS 12 and sets the default app for a URL scheme. macOS may ask for consent asynchronously.
  - https://developer.apple.com/documentation/appkit/nsworkspace/setdefaultapplication(at:toopenurlswithscheme:completion:)
- Sling registers `http` and `https` in `CFBundleURLTypes`, provides an address field and search, and requests the default role with `NSWorkspace`.

## Safari data locations and formats

- Safari data folder: `~/Library/Safari`.
- Bookmarks and Reading List: `Bookmarks.plist` (binary property list). Leaves use `WebBookmarkTypeLeaf`, `URLString`, and `URIDictionary.title`; folders use `WebBookmarkTypeList` with `Children`; Reading List entries include a `ReadingList` dictionary.
  - https://www.browserforensics.app/en/blog/safari-bookmarks-plist-forensics
- History: `History.db` SQLite database. `history_items` has `id`, `url`, `visit_count`, etc.; `history_visits` has `history_item`, `visit_time`, `title`, etc. `visit_time` is a Mac absolute time value (seconds since 2001-01-01).
  - https://gist.github.com/l1x/68e206f56bcc22cde3d76cc8fed49f3f
  - https://www.foxtonforensics.com/browser-history-examiner/safari-history-location
- Session data: `LastSession.plist` and `RecentlyClosedTabs.plist`.
- Preferences: `~/Library/Preferences/com.apple.Safari.plist` (for example `HomePage` and `SearchProviderIdentifier`).
- Safari data is protected by macOS privacy controls. Sling uses `NSOpenPanel` so the person explicitly selects the Safari folder or individual files, and documents Full Disk Access for direct history reads.
- Cookies, signed-in sessions, extensions, credit cards, and iCloud tabs are not transferable through these files.

## Sling implementation choices

- `SafariDataReader` parses `Bookmarks.plist`, copies `History.db` plus WAL/SHM sidecars to a temporary folder before opening the copy, parses `LastSession.plist` generically, and reads Safari preferences.
- `SafariMigrationController` imports into Sling's `BrowserLibrary` and `BrowserModel`, and imports Apple Passwords CSV files into the Keychain vault.
- `Info.plist` declares `http` and `https`; `DefaultBrowserManager` uses `NSWorkspace` and reports the current handler.
