// Feedback.swift — transient / error surfaces: Toast and RenderErrorCard (shown when the Renderer cannot start).
// Depends on: Theme tokens (Theme.swift), RendererError text from the Renderer.
// Moved verbatim from Theme.swift (organize pass); no behaviour change. Looks come only from Theme tokens (Theme.swift).

import SwiftUI
import UIKit

// MARK: toast

struct Toast: View {
    @Environment(\.uiScale) private var s
    let text: String
    var body: some View {
        Text(text).font(Theme.label(10 * s)).foregroundColor(Theme.ink)
            .padding(.horizontal, 12 * s).frame(height: 26 * s)
            .background(Theme.panel(Theme.tileRadius * s))
            .transition(.move(edge: .top).combined(with: .opacity))
    }
}

// MARK: renderer failure

/// Shown over the (black) scene when the renderer's required GPU core could not start (RendererError): the app keeps
/// running instead of crashing. Centered card, title + message, no actions.
struct RenderErrorCard: View {
    @Environment(\.uiScale) private var s
    let message: String
    var body: some View {
        Card(padding: 14) {
            VStack(alignment: .leading, spacing: 6 * s) {
                CardTitle(text: "Graphics unavailable")
                Text(message).font(Theme.body(10 * s)).foregroundColor(Theme.ink).fixedSize(horizontal: false, vertical: true)
                Text("Restart the app. If it keeps happening, free some memory or update iOS.")
                    .font(Theme.body(9 * s)).foregroundColor(Theme.inkSoft).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: 320 * s, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
