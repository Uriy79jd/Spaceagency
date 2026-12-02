import SwiftUI

// Title flow (Ren 2026-12-02): WELCOME (in space: the game's real Earth from ~12,000 km with the stars, slow drift,
// ambient music) → PLAY → choice BUILDER / LAUNCH (+ Settings) → launch picker (site + vehicle). Smooth springy
// transitions. Everything sits inside the safe area; looks come from Theme.swift.

struct MainMenuView: View {
    @ObservedObject var ui: GameUIModel
    let engine: GameEngine
    @Environment(\.uiScale) private var s
    @State private var site: LaunchSite = LaunchSite.all[0]
    @State private var vehicleID: String = VehicleChoice.tsr.id
    @State private var floatUp = false

    var body: some View {
        GeometryReader { geo in
            ZStack {
                // readability: a soft dark wash on the menu side only, the Earth stays clear
                LinearGradient(colors: [Color.black.opacity(0.55), Color.black.opacity(0.0)], startPoint: .leading, endPoint: .trailing)
                    .ignoresSafeArea()
                    .allowsHitTesting(false)
                Group {
                    switch ui.menuStage ?? "welcome" {
                    case "choice": choice
                    case "launch": launchPicker
                    case "settings": SettingsView(ui: ui, engine: engine, size: geo.size)
                    default: welcome
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .padding(.leading, 8 * s)
                .transition(.asymmetric(insertion: .move(edge: .leading).combined(with: .opacity), removal: .opacity))
                .id(ui.menuStage ?? "welcome")
            }
            .animation(Theme.spring, value: ui.menuStage)
        }
    }

    private func go(_ stage: String) {
        withAnimation(Theme.spring) { ui.menuStage = stage }
    }

    // MARK: welcome

    private var title: some View {
        VStack(alignment: .leading, spacing: 2 * s) {
            Text("WELCOME TO").font(Theme.label(11 * s)).tracking(3).foregroundColor(.white.opacity(0.75))
            Text("SPACE AGENCY").font(Theme.display(34 * s)).tracking(2).foregroundColor(.white)
                .shadow(color: Theme.accentBright.opacity(0.6), radius: 12)
                .lineLimit(1).minimumScaleFactor(0.6)
            Text("Build it. Light it. Fly it.").font(Theme.body(11 * s)).foregroundColor(.white.opacity(0.7))
        }
        .offset(y: floatUp ? -3 : 3)
        .onAppear { withAnimation(.easeInOut(duration: 2.6).repeatForever(autoreverses: true)) { floatUp = true } }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 18 * s) {
            Spacer(minLength: 0)
            title
            HStack(spacing: 10 * s) {
                GlowButton(title: "PLAY", symbol: "play.fill", height: 50) { go("choice") }
                IconButton(symbol: "gearshape.fill") { go("settings") }
            }
            Spacer(minLength: 0)
        }
    }

    // MARK: choice

    private var choice: some View {
        VStack(alignment: .leading, spacing: 14 * s) {
            Spacer(minLength: 0)
            title
            HStack(spacing: 12 * s) {
                bigChoice("BUILDER", "Mega Bay · build your rocket", kind: .tank) { engine.openBuilder() }
                bigChoice("LAUNCH", "Go to the pad", kind: .engine, primary: true) { go("launch") }
            }
            HStack(spacing: 8 * s) {
                IconButton(symbol: "chevron.left", label: "Back") { go("welcome") }
                IconButton(symbol: "gearshape.fill", label: "Settings") { go("settings") }
            }
            Spacer(minLength: 0)
        }
    }

    private func bigChoice(_ title: String, _ sub: String, kind: CraftPartKind, primary: Bool = false, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            VStack(spacing: 4 * s) {
                PartGlyph(kind: kind).frame(width: 40 * s, height: 40 * s)
                Text(title).font(Theme.display(15 * s)).foregroundColor(primary ? .white : Theme.ink)
                Text(sub).font(Theme.body(8.5 * s)).foregroundColor(primary ? .white.opacity(0.85) : Theme.inkSoft).lineLimit(1)
            }
            .frame(width: 150 * s, height: 110 * s)
            .background(
                RoundedRectangle(cornerRadius: Theme.cardRadius * s, style: .continuous)
                    .fill(primary ? AnyShapeStyle(Theme.primaryGradient) : AnyShapeStyle(Theme.card))
                    .shadow(color: primary ? Theme.accentBright.opacity(0.6) : Theme.shadow, radius: 10 * s, x: 0, y: 3 * s)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(BouncyStyle())
    }

    // MARK: launch picker

    private var launchPicker: some View {
        let vehicles = VehicleChoice.available(craft: engine.builder.craft)
        let chosen = vehicles.first { $0.id == vehicleID } ?? VehicleChoice.tsr
        let flyable = chosen.siteIDs.contains(site.id)
        return VStack(alignment: .leading, spacing: 8 * s) {
            Spacer(minLength: 0)
            Card(padding: 10) {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 6 * s) {
                        Text("LAUNCH SITE").font(Theme.label(8 * s)).foregroundColor(Theme.inkSoft)
                        ForEach(LaunchSite.all) { st in
                            row(st.name, st.detail, selected: st == site) { site = st }
                        }
                        Text("VEHICLE").font(Theme.label(8 * s)).foregroundColor(Theme.inkSoft)
                        ForEach(vehicles) { v in
                            row(v.name, v.detail, selected: v.id == vehicleID, enabled: v.siteIDs.contains(site.id)) { vehicleID = v.id }
                        }
                    }
                }
                .frame(width: 290 * s)
                .frame(maxHeight: 210 * s)
            }
            HStack(spacing: 8 * s) {
                IconButton(symbol: "chevron.left", label: "Back") { go("choice") }
                GlowButton(title: "GO", symbol: "flame.fill", enabled: flyable) { engine.openLaunch(site: site, vehicle: chosen) }
            }
            Spacer(minLength: 0)
        }
    }

    private func row(_ title: String, _ sub: String, selected: Bool, enabled: Bool = true, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            action()
        } label: {
            HStack(spacing: 6 * s) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(Theme.title(10.5 * s)).foregroundColor(Theme.ink).lineLimit(1)
                    Text(sub).font(Theme.body(8 * s)).foregroundColor(enabled ? Theme.inkSoft : Theme.warn).lineLimit(2)
                }
                Spacer(minLength: 4)
                Image(systemName: selected ? "checkmark.circle.fill" : "circle").font(.system(size: 14 * s))
                    .foregroundColor(selected ? Theme.accent : Theme.inkSoft)
            }
            .padding(.horizontal, 8 * s).frame(minHeight: Theme.minTap)
            .background(RoundedRectangle(cornerRadius: 10 * s).fill(selected ? Theme.accent.opacity(0.12) : Color.clear))
            .contentShape(Rectangle())
        }
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.6)
    }
}

/// Settings (from the welcome / choice screens and the in-game menu): graphics tier, fps cap, music / SFX volume,
/// haptics, UI size, units, camera sensitivity, FPS counter, reset moved panels. Saved in UserDefaults, applied live.
struct SettingsView: View {
    @ObservedObject var ui: GameUIModel
    let engine: GameEngine
    let size: CGSize
    @Environment(\.uiScale) private var s
    @AppStorage(GameSettings.Key.quality) private var quality = "auto"
    @AppStorage(GameSettings.Key.fpsCap) private var fpsCap = 60
    @AppStorage(GameSettings.Key.music) private var music = 0.6
    @AppStorage(GameSettings.Key.sfx) private var sfx = 1.0
    @AppStorage(GameSettings.Key.haptics) private var haptics = true
    @AppStorage(GameSettings.Key.uiScale) private var uiScaleName = "medium"
    @AppStorage(GameSettings.Key.units) private var units = "metric"
    @AppStorage(GameSettings.Key.cameraSensitivity) private var camSens = 1.0
    @AppStorage(GameSettings.Key.showFPS) private var showFPS = false
    @AppStorage("soundEnabled") private var soundEnabled = true

    private let qualities = ["auto", "low", "mid", "high"]
    private let scales = ["small", "medium", "large"]

    var body: some View {
        VStack(alignment: .leading, spacing: 6 * s) {
            Card(padding: 10) {
                VStack(alignment: .leading, spacing: 6 * s) {
                    HStack {
                        Text("SETTINGS").font(Theme.display(14 * s)).foregroundColor(Theme.ink)
                        Spacer()
                        Button {
                            Haptics.tap()
                            withAnimation(Theme.spring) { ui.menuStage = "choice" }
                        } label: {
                            Image(systemName: "xmark").font(.system(size: 12 * s, weight: .bold)).foregroundColor(Theme.inkSoft)
                                .frame(width: 40, height: 40).contentShape(Rectangle())
                        }
                    }
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 9 * s) {
                            section("Graphics quality")
                            SegmentedPills(options: ["Auto", "Low", "Mid", "High"], selected: qualities.firstIndex(of: quality) ?? 0) { quality = qualities[$0] }
                            section("Frame rate cap")
                            SegmentedPills(options: ["30 fps", "60 fps"], selected: fpsCap == 30 ? 0 : 1) { fpsCap = $0 == 0 ? 30 : 60 }
                            section("Sound")
                            Toggle(isOn: $soundEnabled) { Text("Sound on").font(Theme.label(10 * s)).foregroundColor(Theme.ink) }
                                .tint(Theme.accent)
                            slider("Music", $music) { engine.audio.setMusicVolume($0) }
                            slider("Effects", $sfx) { engine.audio.setSFXVolume($0) }
                            section("Controls")
                            Toggle(isOn: $haptics) { Text("Haptics").font(Theme.label(10 * s)).foregroundColor(Theme.ink) }.tint(Theme.accent)
                            slider("Camera sensitivity", $camSens, range: 0.4...2.5) { _ in }
                            section("Interface")
                            SegmentedPills(options: ["Small", "Medium", "Large"], selected: scales.firstIndex(of: uiScaleName) ?? 1) { uiScaleName = scales[$0] }
                            SegmentedPills(options: ["Metric", "Imperial"], selected: units == "imperial" ? 1 : 0) { units = $0 == 1 ? "imperial" : "metric" }
                            Toggle(isOn: $showFPS) { Text("Show FPS counter").font(Theme.label(10 * s)).foregroundColor(Theme.ink) }.tint(Theme.accent)
                            SoftButton(title: "Reset moved panels", symbol: "rectangle.3.group") { GameSettings.resetPanels() }
                        }
                        .padding(.bottom, 6)
                    }
                }
                .frame(width: min(300 * s, size.width - 32))
                .frame(maxHeight: size.height - 24)
            }
        }
        .frame(maxHeight: .infinity, alignment: .center)
        .onChange(of: soundEnabled) { _, on in engine.audio.setEnabled(on) }
    }

    private func section(_ t: String) -> some View {
        Text(t.uppercased()).font(Theme.label(8 * s)).foregroundColor(Theme.inkSoft)
    }

    private func slider(_ title: String, _ v: Binding<Double>, range: ClosedRange<Double> = 0...1, apply: @escaping (Double) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(title).font(Theme.label(10 * s)).foregroundColor(Theme.ink)
                Spacer()
                Text(range.upperBound > 1 ? String(format: "%.1f×", v.wrappedValue) : String(format: "%.0f%%", v.wrappedValue * 100))
                    .font(Theme.number(9.5 * s)).monospacedDigit().foregroundColor(Theme.accent)
            }
            Slider(value: Binding(get: { v.wrappedValue }, set: { v.wrappedValue = $0; apply($0) }), in: range).tint(Theme.accent)
        }
    }
}
