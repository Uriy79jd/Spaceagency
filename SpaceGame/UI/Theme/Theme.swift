import SwiftUI
import UIKit

// ONE place for the look. Direction decided by Ren 2026-12-02 13:08: "Juno: New Origins, but a bit more modern" —
// dark charcoal flat panels (slight translucency, 1 px borders, 4–8 pt radii), slim icon rails on the screen edges,
// thin monochrome line icons, one cyan accent (#18B4E8) + orange secondary, small clean SF Pro type with tracked
// small-caps labels and monospaced digits, subtle blur, springy transitions. Every colour, font, size and the shared
// widgets live here; screens only compose them. Swap the tokens below to re-theme.
//
// Layout (organize pass): this file holds the tokens (Theme: colours, type, metrics, panel), the UI-scale environment
// key and Haptics. The shared widgets live next to it: Theme/Components/ (Buttons, Readouts, DraggablePanel, Feedback,
// Widgets, FlightControls, Rails) and Theme/Glyphs.swift (PartGlyph). Screens only compose these.

enum Theme {
    // MARK: colours — "Juno: New Origins, a bit more modern" (Ren 2026-12-02 13:08): dark charcoal flat panels with
    // slight translucency, 1 px lighter borders, small radii, thin light-grey line icons, one cyan accent (#18B4E8)
    // for active / primary, orange secondary. Every screen reads these; nothing else defines a colour.
    /// Panel fill (#14171C, ~90 % opaque over a light blur) and the slightly lighter raised fill (rows, tiles).
    static let card = Color(red: 0.078, green: 0.090, blue: 0.110).opacity(0.90)
    static let cardStrong = Color(red: 0.125, green: 0.141, blue: 0.169)
    /// 1 px panel border / divider.
    static let cardStroke = Color.white.opacity(0.10)
    static let divider = Color.white.opacity(0.08)
    /// Text: primary light grey, secondary, faint fills (tracks, empty bars).
    static let ink = Color(red: 0.88, green: 0.90, blue: 0.92)
    static let inkSoft = Color(red: 0.88, green: 0.90, blue: 0.92).opacity(0.55)
    static let inkFaint = Color.white.opacity(0.09)
    /// RGB shared with the renderer (Engine/StyleTokens.swift: steering rings use the same cyan / orange / green).
    static func rgb(_ v: SIMD3<Double>) -> Color { Color(red: v.x, green: v.y, blue: v.z) }
    static let accent = rgb(StyleTokens.accent)            // = the 3-D tap pulse, the pitch ring
    static let accentBright = rgb(StyleTokens.accentBright)
    static let warn = rgb(StyleTokens.warn)                // = the heading ring, secondary accent
    static let danger = rgb(StyleTokens.danger)            // = retrograde
    static let good = rgb(StyleTokens.good)                // = prograde
    static let shadow = Color.black.opacity(0.35)
    static let scrim = Color.black.opacity(0.45)
    /// "Gradient" primary is a flat cyan now (kept as a ShapeStyle so every screen that fills with it follows).
    static let primaryGradient = LinearGradient(colors: [accent, accent], startPoint: .top, endPoint: .bottom)
    /// Selected-row / carried-tile wash, glow halo of accent elements, a pill on a filled accent surface.
    static let accentWash = accent.opacity(0.16)
    static let glow = accent.opacity(0.45)
    static let onAccentWash = Color.white.opacity(0.25)
    /// Text / glyphs on a filled accent, danger or gradient surface.
    static let onAccent = Color(red: 0.03, green: 0.06, blue: 0.09)
    /// Text drawn straight over the 3-D scene (clock, titles) + its legibility shadow.
    static let onScene = Color(red: 0.92, green: 0.94, blue: 0.96)
    static let onSceneSoft = Color(red: 0.92, green: 0.94, blue: 0.96).opacity(0.72)
    static let sceneShadow = Color.black.opacity(0.7)
    /// Menu backdrop: darkens the left side behind the title over the 3-D Earth.
    static let menuScrim = LinearGradient(colors: [Color.black.opacity(0.6), Color.black.opacity(0.0)], startPoint: .leading, endPoint: .trailing)
    /// Disabled / spent element opacity, and the "off" fill (engine switched off, empty dot).
    static let dimmed: Double = 0.38
    static let inactive = Color.white.opacity(0.16)
    static let idle = Color(red: 0.88, green: 0.90, blue: 0.92)
    /// Map / vehicle markers: the vehicle you control vs the others.
    static let markerFocused = accent
    static let markerOther = warn
    /// Hairline highlight on the primary button (top edge).
    static let bevel = LinearGradient(colors: [Color.white.opacity(0.35), Color.white.opacity(0.0)], startPoint: .top, endPoint: .bottom)
    /// Stainless part thumbnails (PartGlyph) — light on dark like Juno's part icons.
    static let steel = LinearGradient(colors: [Color(white: 0.92), Color(white: 0.62), Color(white: 0.84)],
                                      startPoint: .leading, endPoint: .trailing)
    static let steelLine = Color(white: 0.45)
    static let steelDark = Color(white: 0.30)
    static let glyphMid = Color(white: 0.55)
    static let glyphDeep = Color(white: 0.20)
    static let glyphLight = Color(white: 0.90)
    static let payloadGold = Color(red: 0.86, green: 0.66, blue: 0.25)
    static let payloadPanel = Color(red: 0.15, green: 0.2, blue: 0.4)
    /// Translucent cyan "selected part" wash on 2-D glyphs; the 3-D highlight shell uses the same accent.
    static let selectShell = accent.opacity(0.28)

    /// Propellant colour (fuel bars, inspector pills).
    static func fuel(_ name: String) -> Color {
        switch name.lowercased() {
        case "kerolox": return warn
        case "hydrolox": return Color(red: 0.62, green: 0.52, blue: 0.98)
        default: return accent          // methalox
        }
    }

    // MARK: type — SF Pro (default design), medium weights, small caps labels with tracking, mono digits
    static func display(_ s: CGFloat) -> Font { .system(size: s, weight: .semibold, design: .default) }
    static func title(_ s: CGFloat) -> Font { .system(size: s, weight: .medium, design: .default) }
    static func label(_ s: CGFloat) -> Font { .system(size: s, weight: .medium, design: .default) }
    static func body(_ s: CGFloat) -> Font { .system(size: s, weight: .regular, design: .default) }
    static func number(_ s: CGFloat) -> Font { .system(size: s, weight: .medium, design: .monospaced) }
    /// SF Symbol glyphs: thin line icons (light / regular).
    static func icon(_ s: CGFloat, _ w: Font.Weight = .regular) -> Font {
        let weight: Font.Weight = (w == .bold || w == .heavy || w == .black) ? .medium : (w == .semibold ? .regular : w)
        return .system(size: s, weight: weight, design: .default)
    }
    /// Small-caps caption tracking.
    static let tracking: CGFloat = 1.1

    // MARK: metrics (multiplied by the UI scale)
    static let cardRadius: CGFloat = 6
    static let tileRadius: CGFloat = 5
    static let buttonRadius: CGFloat = 5
    static let minTap: CGFloat = 44
    /// Edge rails (builder tools / flight edge controls): width and button size.
    static let railWidth: CGFloat = 40
    static let railButton: CGFloat = 34
    static let spring = Animation.spring(response: 0.3, dampingFraction: 0.82)

    /// UI scale from the screen height (375 pt small phones … 440 pt big ones) and the Settings size.
    static func scale(for size: CGSize) -> CGFloat {
        let h = min(size.width, size.height)
        let base = min(max(h / 414, 0.86), 1.05)
        return base * CGFloat(GameSettings.uiScale)
    }

    /// Panel background: dark translucent fill over a light blur + 1 px border (one place for every panel).
    static func panel(_ r: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: r, style: .continuous)
            .fill(.ultraThinMaterial)
            .environment(\.colorScheme, .dark)
            .overlay(RoundedRectangle(cornerRadius: r, style: .continuous).fill(card))
            .overlay(RoundedRectangle(cornerRadius: r, style: .continuous).strokeBorder(cardStroke, lineWidth: 1))
    }
}

// MARK: environment

private struct UIScaleKey: EnvironmentKey { static let defaultValue: CGFloat = 1 }
extension EnvironmentValues {
    var uiScale: CGFloat {
        get { self[UIScaleKey.self] }
        set { self[UIScaleKey.self] = newValue }
    }
}

// MARK: haptics

/// UI feedback = a short game-style sound (SynthAudio via UIFeedback, Settings SFX volume) + a light haptic
/// (Settings haptics). Every Theme widget calls this; screens never make their own clicks.
enum Haptics {
    private static let light = UIImpactFeedbackGenerator(style: .light)
    private static let rigid = UIImpactFeedbackGenerator(style: .rigid)
    private static let medium = UIImpactFeedbackGenerator(style: .medium)
    private static let selection = UISelectionFeedbackGenerator()
    private static let heavy = UIImpactFeedbackGenerator(style: .heavy)

    /// Connect the UIKit generators to UIFeedback (ContentView calls it once; GameEngine's 3-D taps use it too).
    static func install() {
        UIFeedback.haptic = { s in fire(s) }
        UIFeedback.impactHaptic = { k in heavy.impactOccurred(intensity: CGFloat(k)) }   // crash blast (GameEngine+Crash)
    }

    static func fire(_ s: UISound) {
        switch s.hapticWeight {
        case 0: selection.selectionChanged()
        case 1: light.impactOccurred(intensity: 0.75)
        case 2: rigid.impactOccurred(intensity: 0.9)
        default: medium.impactOccurred()
        }
    }

    /// Sound + haptic of a kind (pitch shifts detent ticks).
    static func play(_ s: UISound, pitch: Double = 1) {
        if UIFeedback.haptic == nil { install() }
        UIFeedback.play(s, pitch: pitch)
    }
    /// Plain button / menu item / card / tab.
    static func tap() { play(.tap) }
    /// Back / close / dismiss.
    static func back() { play(.back) }
    /// LAUNCH / STAGE / PLAY.
    static func primary() { play(.primary) }
    /// Toggle switched to `on`.
    static func toggle(_ on: Bool) { play(on ? .toggleOn : .toggleOff) }
    /// Detent tick (slider / ring); `fraction` 0…1 raises the pitch a little.
    static func detent(_ fraction: Double = 0.5) { play(.detent, pitch: 0.8 + 0.5 * min(max(fraction, 0), 1)) }
    /// Strong detent (end stop, snap to prograde / retrograde).
    static func lock() { play(.snap) }
    /// Part snapped / welded on (the weld click itself is SynthAudio.click()).
    static func snap() { if GameSettings.haptics { rigid.impactOccurred(intensity: 0.9) } }
}

extension Theme {
    /// Glyphs that mean back / close (their buttons get the back sound).
    static func isBackSymbol(_ s: String) -> Bool {
        s.contains("xmark") || s == "chevron.left" || s == "arrow.backward" || s.hasPrefix("arrow.uturn.backward")
    }
}
