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
            .background(Theme.panel(Theme.cardRadius * s).shadow(color: Theme.shadow, radius: 5 * s, x: 0, y: 3 * s))
    }
}

// MARK: chunky face (cartoony buttons, Camren 2026-12-11)

/// The face every button wears: a fill with a soft top gloss and a thick ink outline, sitting on a darker lip of the
/// same colour so it reads as a pressable game button.
struct ChunkyFace: View {
    @Environment(\.uiScale) private var s
    var fill: Color
    var radius: CGFloat
    var circle = false
    var body: some View {
        let d: CGFloat = Theme.lipDepth * s
        ZStack {
            shape.fill(fill).overlay(shape.fill(Theme.lipShade))
                .overlay(shape.stroke(Theme.cardStroke, lineWidth: Theme.outline))
                .offset(y: d)
            shape.fill(fill)
                .overlay(shape.fill(Theme.gloss))
                .overlay(shape.stroke(Theme.cardStroke, lineWidth: Theme.outline))
        }
    }
    private var shape: AnyShape {
        circle ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

// MARK: buttons

/// Rail / bar icon button: a bold glyph on a chunky rounded square; cyan when active. The label is shown as a small
/// outlined caption under it only where a screen passes one.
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
            VStack(spacing: 2 * s) {
                Image(systemName: symbol)
                    .font(Theme.icon(16 * s, .bold))
                    .foregroundColor(active ? Theme.onAccent : Theme.ink)
                    .frame(width: Theme.railButton * s, height: Theme.railButton * s)
                    .background(ChunkyFace(fill: active ? Theme.accent : Theme.cardStrong, radius: Theme.buttonRadius * s))
                    .padding(.bottom, Theme.lipDepth * s)
                if let l = label {
                    Text(l.uppercased()).font(Theme.label(6.8 * s)).tracking(0.4).foregroundColor(Theme.onScene)
                        .shadow(color: Theme.sceneShadow, radius: 0, x: 0, y: 1.2)
                        .shadow(color: Theme.sceneShadow, radius: 1.5)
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

/// Press feedback: the button squashes down onto its lip and springs back (cartoony).
struct BouncyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.92 : 1)
            .offset(y: configuration.isPressed ? 2 : 0)
            .brightness(configuration.isPressed ? 0.08 : 0)
            .animation(Theme.spring, value: configuration.isPressed)
    }
}

/// The primary action (LAUNCH, PLAY, STAGE): a big sunny-yellow chunky button with dark rounded type.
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
                if let sy = symbol { Image(systemName: sy).font(Theme.icon(14 * s, .bold)).foregroundColor(Theme.onAccent) }
                Text(title.uppercased()).font(Theme.display(14 * s)).tracking(0.6).foregroundColor(Theme.onAccent)
                    .lineLimit(1).fixedSize()
            }
            .padding(.horizontal, 18 * s)
            .frame(height: min(max(height, 40), 50) * s)
            .background(ChunkyFace(fill: Theme.sunny, radius: Theme.buttonRadius * 1.2 * s))
            .padding(.bottom, Theme.lipDepth * s)
            .frame(minHeight: Theme.minTap)
            .contentShape(Rectangle())
        }
        .buttonStyle(BouncyStyle())
        .disabled(!enabled)
        .saturation(enabled ? 1 : 0)
        .opacity(enabled ? 1 : 0.5)
    }
}

/// Big round thumb button (manual flight STAGE): sunny disc with a chunky lip, symbol over a short label.
struct BigRoundButton: View {
    @Environment(\.uiScale) private var s
    let title: String
    var symbol: String = "chevron.up.2"
    var size: CGFloat = 78
    let action: () -> Void
    var body: some View {
        Button {
            Haptics.primary()
            action()
        } label: {
            VStack(spacing: 0) {
                Image(systemName: symbol).font(Theme.icon(20 * s, .bold))
                Text(title.uppercased()).font(Theme.display(12 * s)).lineLimit(1).minimumScaleFactor(0.6)
            }
            .foregroundColor(Theme.onAccent)
            .frame(width: size * s, height: size * s)
            .background(ChunkyFace(fill: Theme.sunny, radius: size * s / 2, circle: true))
            .padding(.bottom, Theme.lipDepth * s)
            .contentShape(Circle())
        }
        .buttonStyle(BouncyStyle())
    }
}

/// Secondary button: chunky navy face with a white label (filled = a chunky face in the tint).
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
                if let sy = symbol { Image(systemName: sy).font(Theme.icon(11.5 * s)) }
                if !title.isEmpty { Text(title).font(Theme.label(10.5 * s)).lineLimit(1).minimumScaleFactor(0.7) }
            }
            .foregroundColor(filled ? Theme.onAccent : Theme.ink)
            .padding(.horizontal, 8 * s)
            .frame(maxWidth: .infinity)
            .frame(height: 32 * s)
            .background(ChunkyFace(fill: filled ? tint : Theme.cardStrong, radius: Theme.buttonRadius * s))
            .padding(.bottom, Theme.lipDepth * s)
            .frame(minHeight: Theme.minTap)
            .contentShape(Rectangle())
        }
        .buttonStyle(BouncyStyle())
    }
}
