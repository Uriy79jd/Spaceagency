# Installing Sling

Sling is a macOS 26 application built with SwiftUI and WebKit. This package contains the complete Xcode project, source code, app icon, content blocker, and installer scripts. It does **not** contain a precompiled `.app`: the package was assembled in a Linux environment, so the app must be compiled locally with Xcode on a Mac. This is normal for an open-source Xcode project and only takes a minute on a current Mac.

## Requirements

- A Mac running macOS 26 Tahoe or later.
- Xcode 26.x, installed from the App Store or Apple Developer downloads. Xcode 26 is the last release that runs on Intel Macs; Xcode 27 requires Apple Silicon.
- Xcode's command-line tools selected. Open Xcode once and accept its license, or run `sudo xcode-select -s /Applications/Xcode.app/Contents/Developer`.
- An Intel Mac supported by macOS 26 or an Apple Silicon Mac. The project builds a universal `x86_64 arm64` app.

## Install with the installer

1. Double-click **Install Sling.command**.
2. If macOS says the script cannot be opened because it is from an unidentified developer, right-click it, choose **Open**, and confirm. The script is readable plain text.
3. Terminal opens and runs the build. The first build can take a minute or two.
4. Sling is copied to `/Applications` when that folder is writable, otherwise to `~/Applications`.
5. Sling opens automatically.

The installer builds with an ad-hoc signature and applies the app's sandbox entitlements. It is suitable for running Sling on the Mac that built it. If you distribute Sling to other people, sign it with your Apple Developer team and notarize it in Xcode; ad-hoc signed apps are not notarized.

## Build from Terminal

From the package folder:

```bash
./build.sh
open .build/Build/Products/Release/Sling.app
```

To build and run from Xcode, open `Sling.xcodeproj`, select the **Sling** scheme and **My Mac**, choose your development team under **Signing & Capabilities** if Xcode asks, and press Command-R. The project is already configured for macOS 26, Swift 5 mode, universal architectures, WebKit, and the bundled content blocker.

If Xcode reports that no development team is available, either select your personal team in the target's signing settings or use `./build.sh`, which does not require a team for a local ad-hoc build.

## First launch

Sling opens a welcome screen. You can import Safari data immediately or start browsing and import later from **Sling > Settings > Safari Import**.

The welcome screen and Settings explain the password situation: Apple does not expose Safari's password store to third-party browsers on macOS. Sling therefore provides a Keychain-backed vault, imports Apple Passwords CSV exports, and supports passkeys through WebKit's native WebAuthn implementation.

## Make Sling the default browser

Open **Sling > Settings > Default Browser** and click **Set Sling as Default Browser**. macOS may ask you to confirm. Installing Sling in `/Applications` gives the most reliable result. Sling registers both `http` and `https` URL schemes in its `Info.plist`.

If macOS does not offer Sling, open **System Settings > Desktop & Dock > Default web browser** and choose Sling there. If Sling does not appear, launch it once from `/Applications`, then check again.

## Import Safari data

Open **Sling > Settings > Safari Import**. The recommended path is **Import Everything** and then choose your Safari folder, normally `~/Library/Safari`. Safari should be quit first. Sling reads the files only after you select the folder; it does not silently scan Safari's private storage.

The import covers bookmarks, Favorites, Reading List, history, open tabs from `LastSession.plist`, the homepage, and the search engine. Safari cookies, signed-in sessions, extensions, credit cards, and iCloud tabs cannot be transferred: websites bind cookies to Safari's protected storage, and Safari extensions are not WebKit browser extensions that another app can load.

For history, macOS privacy protection may require Full Disk Access for Sling, or you can copy `History.db` to another folder and choose that file. Sling copies the database and its `-wal`/`-shm` sidecars to a temporary folder and reads the copy, so Safari's live database is not modified.

## Import Apple Passwords

In the Passwords app, choose **File > Export All Passwords to File**, authenticate, and save the CSV. Then open **Sling > Settings > Passwords > Import CSV** and choose that file. Sling imports `Title`, `URL`, `Username`, `Password`, `Notes`, and `OTPAuth` columns into its Keychain vault.

You can also export Sling's vault as a plain CSV from the password manager. That export is unencrypted; delete it after moving the data to another password manager.

Sling shows matching saved logins above a login form, fills the username and password, and offers to save a new login after submission. Passkeys and security keys work through WebKit's native WebAuthn support; Sling does not need to read Apple's passkey store to use them.

## Troubleshooting

**The installer says Xcode was not found.** Install Xcode 26, open it once, and run `sudo xcode-select -s /Applications/Xcode.app/Contents/Developer`. Then run the installer again.

**The build fails with a signing error.** Use `./build.sh`, which builds without a team and ad-hoc signs locally. Or open the project in Xcode and select your team under Signing & Capabilities.

**macOS blocks the app after installation.** Right-click Sling in Finder and choose Open once. The installer removes the quarantine attribute, but Gatekeeper can still ask for confirmation for an ad-hoc signed app.

**Safari data is not readable.** Quit Safari, grant Sling Full Disk Access in System Settings > Privacy & Security, or use the folder picker to select `~/Library/Safari` explicitly. For history, you can also copy `History.db` to your Desktop and choose that file.

**A site does not work with the content blocker.** Turn off **Block ads and trackers** in the toolbar shield menu or Settings > Privacy. The bundled list is a lightweight starter set, not a full EasyList replacement.

## Uninstall

Double-click **uninstall.command**. It removes Sling from `/Applications` and `~/Applications` and asks whether to delete Sling's library, preferences, and Keychain vault. Choosing No keeps your data for a future reinstall.
