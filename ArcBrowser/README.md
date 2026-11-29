# Arc Browser — macOS 26+ (Intel and Apple Silicon)

A native SwiftUI browser shell using Apple's WebKit (`WKWebView`). This is the first development foundation, not a finished 1:1 Arc replacement.

## Target

- Minimum deployment target: macOS 26.0
- Architectures: Intel `x86_64` and Apple Silicon `arm64` (universal build)
- UI: SwiftUI
- Web engine: WebKit / WKWebView
- Language: Swift

## Included in this starter

- Arc-inspired rounded browser window and warm gradient sidebar
- Favorites shortcuts
- Add, select, and close tabs
- Address/search field with web search fallback
- WebKit page rendering, back, forward, and reload controls
- Settings window with a macOS System Settings-inspired sidebar
- Appearance controls: gradient enable/disable, 2–5 color stops, angle, intensity, sidebar opacity, blur value, presets, and reset
- Gradient preferences saved with `UserDefaults`
- Basic app menu shortcuts for new tab and Settings

## Generate the Xcode project

This source bundle uses XcodeGen to create the `.xcodeproj` file.

1. Install Xcode 26 or newer on a Mac that can run it.
2. Install XcodeGen (`brew install xcodegen`).
3. In Terminal, change directory to this folder.
4. Run `xcodegen generate`.
5. Open `ArcBrowser.xcodeproj` in Xcode.
6. Select the `ArcBrowser` scheme and build for **My Mac**. The project is configured for both `x86_64` and `arm64`.

You can also run `./generate-project.sh` after installing XcodeGen.

## Important limitations in this first build

- The source has not been compiled or runtime-tested in this environment; an Xcode build is required to validate it.
- The tabs currently use a basic in-memory model. Persistent sessions, tab groups/Spaces, profiles, history, bookmarks, downloads UI, extension support, split view, Peek, and Little Arc are subsequent milestones.
- Several Settings categories are currently visual placeholders; Appearance is implemented.
- The blur slider is stored as a preference but needs to be connected to a custom material implementation in a later pass.
- This project targets macOS 26. A 2016 MacBook Pro is not officially compatible with macOS 26, so it cannot run this target on an unmodified supported macOS installation. The app's Intel architecture target does not make an unsupported Mac eligible for macOS 26.

## Product identity

This is an independent browser project. It uses WebKit, not Chromium, and is not affiliated with The Browser Company or Apple.
