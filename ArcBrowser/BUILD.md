# ArcBrowser macOS build

This directory contains the supplied SwiftUI/WebKit source bundle. GitHub Actions builds it on a macOS 26 runner and publishes `ArcBrowser-macOS.zip` as a workflow artifact.

## Local build

Install Xcode 26 or newer and XcodeGen, then run:

```bash
brew install xcodegen
xcodegen generate
xcodebuild -project ArcBrowser.xcodeproj -scheme ArcBrowser -configuration Release -destination 'generic/platform=macOS' build
```

The generated app is unsigned for distribution. The CI artifact is ad-hoc signed and is intended for local testing; it is not notarized.
