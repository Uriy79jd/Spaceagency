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

// Cartoony mobile restyle (Camren 2026-12-11: "the UI doesn't look good, I want a cartoony UI that fits mobile"):
// friendly mobile-game look, our own design. Deep navy panels with a thick dark ink outline, a soft top gloss and a
// darker "lip" under every button so it looks pressable; rounded heavy type (SF Pro Rounded); bold saturated colours
// (sky cyan, sunny yellow for the main action, orange, lime, coral); bigger thumb-sized targets. The tokens and the
// shared widgets (ChunkyFace, Buttons.swift) carry the look, so every screen follows; the steering-ring colours are
// still shared with the renderer (StyleTokens).
// Compact pass (Camren 2026-12-11 19:12: "the UI is too distracting, too big, it takes up the screen and looks
// cheap"): kept the friendly rounded shapes and colours, dropped the chunk — see-through dark glass panels with a
// hairline edge, no lips or thick outlines, a faint gloss, medium-weight rounded type and smaller controls, so the
// rocket keeps the screen.
enum Theme {
    // MARK: colours — cartoony mobile (Camren 2026-12-11): navy panels, ink outlines, glossy chunky buttons
    /// Panel fill (deep navy, ~94 % opaque), its lighter top (panel gradient) and the raised fill (rows, tiles, idle
    /// buttons).
    static let card = Color(red: 0.055, green: 0.085, blue: 0.150).opacity(0.62)
    static let cardTop = Color(red: 0.110, green: 0.150, blue: 0.240).opacity(0.70)
    static let cardStrong = Color(red: 0.150, green: 0.200, blue: 0.310).opacity(0.80)
    /// Hairline edge round panels and buttons (a faint light line, glass-like) and dividers inside panels.
    static let cardStroke = Color.white.opacity(0.16)
    static let divider = Color.white.opacity(0.14)
    /// Text: white, soft periwinkle secondary, dark wells (tracks, empty bars).
    static let ink = Color(red: 0.98, green: 0.99, blue: 1.0)
    static let inkSoft = Color(red: 0.69, green: 0.79, blue: 0.98)
    static let inkFaint = Color.black.opacity(0.32)
    /// RGB shared with the renderer (Engine/StyleTokens.swift: steering rings use the same cyan / orange / green).
    static func rgb(_ v: SIMD3<Double>) -> Color { Color(red: v.x, green: v.y, blue: v.z) }
    static let accent = rgb(StyleTokens.accent)            // = the 3-D tap pulse, the pitch ring
    static let accentBright = rgb(StyleTokens.accentBright)
    static let warn = rgb(StyleTokens.warn)                // = the heading ring, secondary accent
    static let danger = rgb(StyleTokens.danger)            // = retrograde
    static let good = rgb(StyleTokens.good)                // = prograde
    /// Sunny yellow: the one big main action (LAUNCH, STAGE, PLAY).
    static let sunny = Color(red: 1.0, green: 0.800, blue: 0.300)
    static let shadow = Color.black.opacity(0.35)
    static let scrim = Color.black.opacity(0.45)
    /// "Gradient" primary (kept as a ShapeStyle so every screen that fills with it follows).
    static let primaryGradient = LinearGradient(colors: [accentBright, accent], startPoint: .top, endPoint: .bottom)
    /// Selected-row / carried-tile wash, glow halo of accent elements, a pill on a filled accent surface.
    static let accentWash = accent.opacity(0.22)
    static let glow = accent.opacity(0.45)
    static let onAccentWash = Color.white.opacity(0.30)
    /// Text / glyphs on a filled accent, sunny, danger or gradient surface (dark navy).
    static let onAccent = Color(red: 0.03, green: 0.07, blue: 0.17)
    /// Text drawn straight over the 3-D scene (clock, titles) + its legibility shadow (an ink outline).
    static let onScene = Color(red: 0.98, green: 0.99, blue: 1.0)
    static let onSceneSoft = Color(red: 0.86, green: 0.91, blue: 1.0).opacity(0.85)
    static let sceneShadow = Color(red: 0.02, green: 0.04, blue: 0.10).opacity(0.9)
    /// Menu backdrop: darkens the left side behind the title over the 3-D Earth.
    static let menuScrim = LinearGradient(colors: [Color.black.opacity(0.6), Color.black.opacity(0.0)], startPoint: .leading, endPoint: .trailing)
    /// Disabled / spent element opacity, and the "off" fill (engine switched off, empty dot).
    static let dimmed: Double = 0.45
    static let inactive = Color.white.opacity(0.18)
    static let idle = Color(red: 0.90, green: 0.93, blue: 1.0)
    /// Map / vehicle markers: the vehicle you control vs the others.
    static let markerFocused = accent
    static let markerOther = warn
    /// Glossy top half on chunky faces, and the hairline highlight on the primary button (top edge).
    static let gloss = LinearGradient(colors: [Color.white.opacity(0.10), Color.white.opacity(0.0)], startPoint: .top, endPoint: .center)
    static let bevel = LinearGradient(colors: [Color.white.opacity(0.45), Color.white.opacity(0.0)], startPoint: .top, endPoint: .bottom)
    /// Chunky faces: ink outline width, depth of the darker lip under a button, the lip's shade.
    static let outline: CGFloat = 1
    static let lipDepth: CGFloat = 0
    static let lipShade = Color.black.opacity(0.40)
    /// Stainless part thumbnails (PartGlyph) — light on dark like the part icons.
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

    // MARK: type — SF Pro Rounded, heavy weights (cartoony), digits monospaced
    static func display(_ s: CGFloat) -> Font { .system(size: s, weight: .bold, design: .rounded) }
    static func title(_ s: CGFloat) -> Font { .system(size: s, weight: .semibold, design: .rounded) }
    static func label(_ s: CGFloat) -> Font { .system(size: s, weight: .semibold, design: .rounded) }
    static func body(_ s: CGFloat) -> Font { .system(size: s, weight: .medium, design: .rounded) }
    static func number(_ s: CGFloat) -> Font { .system(size: s, weight: .semibold, design: .rounded).monospacedDigit() }
    /// SF Symbol glyphs: medium weight (regular for the light ones), rounded.
    static func icon(_ s: CGFloat, _ w: Font.Weight = .regular) -> Font {
        let weight: Font.Weight = (w == .light || w == .ultraLight || w == .thin) ? .regular : .medium
        return .system(size: s, weight: weight, design: .rounded)
    }
    /// Small-caps caption tracking.
    static let tracking: CGFloat = 0.8

    // MARK: metrics (multiplied by the UI scale)
    static let cardRadius: CGFloat = 12
    static let tileRadius: CGFloat = 9
    static let buttonRadius: CGFloat = 9
    static let minTap: CGFloat = 44
    /// Edge rails (builder tools / flight edge controls): width and button size.
    static let railWidth: CGFloat = 44
    static let railButton: CGFloat = 32
    static let spring = Animation.spring(response: 0.28, dampingFraction: 0.68)

    /// UI scale from the screen height (375 pt small phones … 440 pt big ones) and the Settings size.
    static func scale(for size: CGSize) -> CGFloat {
        let h = min(size.width, size.height)
        let base = min(max(h / 414, 0.86), 1.05)
        return base * CGFloat(GameSettings.uiScale)
    }

    /// Panel background (one place for every panel): dark frosted glass (the scene blurred behind it), a faint navy
    /// tint and a hairline edge.
    static func panel(_ r: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: r, style: .continuous).fill(.ultraThinMaterial)
                .environment(\.colorScheme, .dark)
            RoundedRectangle(cornerRadius: r, style: .continuous)
                .fill(LinearGradient(colors: [cardTop, card], startPoint: .top, endPoint: .bottom))
            RoundedRectangle(cornerRadius: r, style: .continuous).strokeBorder(cardStroke, lineWidth: outline)
        }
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
