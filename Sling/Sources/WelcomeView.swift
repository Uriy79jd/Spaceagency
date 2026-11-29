import SwiftUI
import AppKit

struct WelcomeView: View {
    @EnvironmentObject private var browser: BrowserModel
    @EnvironmentObject private var migration: SafariMigrationController
    @EnvironmentObject private var library: BrowserLibrary
    @EnvironmentObject private var vault: PasswordVault
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .frame(width: 92, height: 92)
                    .clipShape(RoundedRectangle(cornerRadius: 21, style: .continuous))
                    .shadow(color: .black.opacity(0.2), radius: 16, y: 8)

                Text("Welcome to Sling")
                    .font(.system(size: 27, weight: .bold, design: .rounded))

                Text("A lightweight browser for macOS 26, built on Apple's WebKit engine.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
            }
            .padding(.top, 30)

            VStack(alignment: .leading, spacing: 13) {
                feature(symbol: "sparkles", color: .blue, title: "Liquid Glass design", detail: "A sleek interface with Mac-like and Sidebar layouts.")
                feature(symbol: "shield.lefthalf.filled", color: .green, title: "Privacy by default", detail: "Ad and tracker blocking is enabled from the first launch.")
                feature(symbol: "key.fill", color: .yellow, title: "Passwords that stay with you", detail: "Import Apple Passwords, fill logins, and save new accounts.")
                feature(symbol: "safari", color: .cyan, title: "Bring Safari with you", detail: "Import bookmarks, Reading List, history, open tabs, and settings.")
                feature(symbol: "text.magnifyingglass", color: .purple, title: "Predictive address bar", detail: "Suggestions from your history, favorites, and the web as you type.")
            }
            .padding(.horizontal, 36)
            .padding(.top, 24)

            Spacer(minLength: 18)

            HStack(spacing: 10) {
                Button("Import from Safari") {
                    Task {
                        if await migration.importSafariFolder(into: browser, library: library, vault: vault) {
                            browser.completeOnboarding()
                            dismiss()
                        }
                    }
                }
                .buttonStyle(.bordered)

                Button("Start Browsing") {
                    browser.completeOnboarding()
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
            .controlSize(.large)
            .padding(.bottom, 26)
        }
        .frame(width: 540, height: 530)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func feature(symbol: String, color: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 27, height: 27)
                .background(color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
