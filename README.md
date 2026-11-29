# ArcStyleBrowser

A native macOS browser starter inspired by the visual language of Arc: a soft translucent sidebar, compact controls, rounded address field, tab list, and subtle SwiftUI motion.

## Target
- macOS 15.0+ (runs on macOS 26)
- Intel Macs (`x86_64`) and Apple silicon (`arm64`)
- Native SwiftUI shell with Apple's WebKit (`WKWebView`)

## Open and build
1. Open `ArcStyleBrowser.xcodeproj` in Xcode.
2. Select the **ArcStyleBrowser** scheme.
3. In Build Settings, confirm **Architectures** is `Standard Architectures` or `x86_64` if you only want Intel.
4. Select **My Mac** and press Run.
5. To make an Intel-only build, set `ARCHS = x86_64` and `ONLY_ACTIVE_ARCH = YES` for the Release configuration.

## Current starter features
- Web browsing through WebKit
- Address/search field (URLs and Google searches)
- Sidebar show/hide animation
- Multiple tabs in the sidebar
- New/close/select tab controls
- Back/forward/reload toolbar appearance
- macOS keyboard shortcut for New Tab (`⌘T`)

## Notes
This is a starter project, not a signed or notarized `.app`. You need Xcode on a Mac to compile and sign a macOS application. The browser uses WebKit rather than bundling Chromium.
