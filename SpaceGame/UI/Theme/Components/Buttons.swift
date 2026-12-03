// Buttons.swift — Card (the flat panel container) and the shared buttons: IconButton, BouncyStyle, GlowButton,
// SoftButton. Depends on: Theme tokens + Haptics (Theme.swift), UIFeedback sounds.
// Moved verbatim from Theme.swift (organize pass); no behaviour change. Looks come only from Theme tokens (Theme.swift).

import SwiftUI
import UIKit

// MARK: card

struct Card<Content: View>: View {
    @Environment(\.uiScale) private var s
    var padding: CGFloat = 10
    let content: Content
    init(padding: CGFloat = 10, @ViewBuilder _ content: () -> Content) {
        self.padding = padding
        self.content = content()
    }
    var body: some View {
        content
            .padding(padding * 0.8 * s)
            .background(Theme.panel(Theme.cardRadius * s).shadow(color: Theme.shadow, radius: 6 * s, x: 0, y: 2 * s))
    }
}

// MARK: buttons

/// Rail / bar icon button: thin line glyph in a small flat square; cyan when active (Juno). The label is shown as a
/// tiny caption only where a screen passes one.
struct IconButton: View {
    @Environment(\.uiScale) private var s
    let symbol: String
    var label: String? = nil
    var active = false
    var enabled = true
    /// A switch (Events, Map, Rings…): toggle-on / toggle-off sounds instead of the plain tap.
    var toggles = false
    let action: () -> Void

    var body: some View {
        Button {
            if toggles { Haptics.toggle(!active) } else if Theme.isBackSymbol(symbol) { Haptics.back() } else { Haptics.tap() }
            action()
        } label: {
            VStack(spacing: 1 * s) {
                Image(systemName: symbol)
                    .font(Theme.icon(15 * s, .light))
                    .foregroundColor(active ? Theme.onAccent : Theme.ink)
                    .frame(width: Theme.railButton * s, height: Theme.railButton * s)
                    .background(
                        RoundedRectangle(cornerRadius: Theme.buttonRadius * s, style: .continuous)
                            .fill(active ? Theme.accent : Theme.card)
                            .overlay(RoundedRectangle(cornerRadius: Theme.buttonRadius * s, style: .continuous)
                                .strokeBorder(active ? Color.clear : Theme.cardStroke, lineWidth: 1))
                            .shadow(color: active ? Theme.glow : Color.clear, radius: 5 * s)
                    )
                if let l = label {
                    Text(l.uppercased()).font(Theme.label(6.5 * s)).tracking(0.6).foregroundColor(Theme.onSceneSoft)
                        .shadow(color: Theme.sceneShadow, radius: 2)
                        .lineLimit(1).fixedSize()
                }
            }
            .frame(minWidth: Theme.minTap, minHeight: Theme.minTap)
            .contentShape(Rectangle())
        }
        .buttonStyle(BouncyStyle())
        .disabled(!enabled)
        .opacity(enabled ? 1 : Theme.dimmed)
    }
}

/// Press feedback: a small press-in + spring back (subtle, no cartoon squash).
struct BouncyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.95 : 1)
            .brightness(configuration.isPressed ? 0.06 : 0)
            .animation(Theme.spring, value: configuration.isPressed)
    }
}

/// The primary action (LAUNCH, PLAY, STAGE): flat cyan, crisp, slight glow.
struct GlowButton: View {
    @Environment(\.uiScale) private var s
    let title: String
    var symbol: String? = nil
    var enabled = true
    var height: CGFloat = 36
    let action: () -> Void

    var body: some View {
        Button {
            Haptics.primary()
            action()
        } label: {
            HStack(spacing: 6 * s) {
                if let sy = symbol { Image(systemName: sy).font(Theme.icon(12 * s, .medium)).foregroundColor(Theme.onAccent) }
                Text(title.uppercased()).font(Theme.display(12 * s)).tracking(Theme.tracking).foregroundColor(Theme.onAccent)
                    .lineLimit(1).fixedSize()
            }
            .padding(.horizontal, 14 * s)
            .frame(height: min(height, 40) * s)
            .background(
                RoundedRectangle(cornerRadius: Theme.buttonRadius * s, style: .continuous)
                    .fill(Theme.accent)
                    .overlay(RoundedRectangle(cornerRadius: Theme.buttonRadius * s, style: .continuous).stroke(Theme.bevel, lineWidth: 1))
                    .shadow(color: Theme.glow.opacity(enabled ? 1 : 0), radius: 8 * s)
            )
            .frame(minHeight: Theme.minTap)
            .contentShape(Rectangle())
        }
        .buttonStyle(BouncyStyle())
        .disabled(!enabled)
        .saturation(enabled ? 1 : 0)
        .opacity(enabled ? 1 : 0.5)
    }
}

/// Secondary button: flat dark with a hairline border and tinted label (filled = tinted fill).
struct SoftButton: View {
    @Environment(\.uiScale) private var s
    let title: String
    var symbol: String? = nil
    var tint: Color = Theme.accent
    var filled = false
    let action: () -> Void
    var body: some View {
        Button {
            if let sy = symbol, Theme.isBackSymbol(sy) { Haptics.back() } else { Haptics.tap() }
            action()
        } label: {
            HStack(spacing: 4 * s) {
                if let sy = symbol { Image(systemName: sy).font(Theme.icon(10.5 * s)) }
                if !title.isEmpty { Text(title).font(Theme.label(10 * s)).lineLimit(1).minimumScaleFactor(0.7) }
            }
            .foregroundColor(filled ? Theme.onAccent : tint)
            .padding(.horizontal, 8 * s)
            .frame(maxWidth: .infinity)
            .frame(height: 28 * s)
            .background(RoundedRectangle(cornerRadius: Theme.buttonRadius * s, style: .continuous)
                .fill(filled ? AnyShapeStyle(tint) : AnyShapeStyle(Theme.cardStrong))
                .overlay(RoundedRectangle(cornerRadius: Theme.buttonRadius * s, style: .continuous)
                    .strokeBorder(filled ? Color.clear : Theme.cardStroke, lineWidth: 1)))
            .frame(minHeight: Theme.minTap)
            .contentShape(Rectangle())
        }
        .buttonStyle(BouncyStyle())
    }
}
