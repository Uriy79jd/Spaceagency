import SwiftUI

final class GameController: ObservableObject {
    let ui: GameUIModel
    let engine: GameEngine
    init() {
        let ui = GameUIModel()
        self.ui = ui
        self.engine = GameEngine(ui: ui)
    }
}

struct ContentView: View {
    let controller: GameController
    @ObservedObject var ui: GameUIModel
    @AppStorage("soundEnabled") private var soundEnabled = true
    @AppStorage(GameSettings.Key.showFPS) private var showFPS = false

    var body: some View {
        // Full-screen layers (same coordinates as the Metal view): the 3-D view, the tap-a-part bubble / map markers in
        // flight, the resize handles in the builder. Everything else is laid out INSIDE the safe area (Dynamic Island
        // side, home indicator), scaled to the screen (Theme.scale) and to the Settings UI size.
        ZStack {
            MetalView(engine: controller.engine)
                .ignoresSafeArea()

            if ui.menuStage == nil && !ui.uiHidden && ui.site == "tsr" {
                TSRMapOverlay(ui: ui, engine: controller.engine)
                    .ignoresSafeArea()
                TSRPartBubble(ui: ui, engine: controller.engine)
                    .ignoresSafeArea()
            }
            if ui.menuStage == nil && ui.site == "builder" {
                BuilderHandlesLayer(ui: ui, engine: controller.engine)
                    .ignoresSafeArea()
            }
            if ui.menuStage == nil && !ui.uiHidden && ui.site != "tsr" && ui.site != "builder" {
                WebcastHUD(ui: ui)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .ignoresSafeArea()
            }

            GeometryReader { geo in
                let sc = Theme.scale(for: geo.size)
                ZStack {
                    if ui.menuStage != nil {
                        MainMenuView(ui: ui, engine: controller.engine)
                            .transition(.opacity)
                    } else if ui.site == "builder" {
                        BuilderUI(ui: ui, engine: controller.engine, size: geo.size)
                            .transition(.opacity)
                    } else if ui.site == "tsr" {
                        FlightHUD(ui: ui, engine: controller.engine, size: geo.size)
                            .transition(.opacity)
                    } else {
                        legacyStandUI(geo)
                    }
                    if showFPS {
                        Text(String(format: "%3.0f FPS · %4.1f MS · %@ · %@", ui.fps, ui.gpuMs, ui.qualityName.uppercased(), ui.thermalName))
                            .font(.system(size: 8, weight: .medium)).monospacedDigit().foregroundColor(.white.opacity(0.7))
                            .shadow(color: .black, radius: 1)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                            .allowsHitTesting(false)
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height)
                .environment(\.uiScale, sc)
                .animation(Theme.spring, value: ui.menuStage)
                .animation(Theme.spring, value: ui.site)
            }
        }
        .onChange(of: ui.altitudeSlider) { _, _ in controller.engine.applyAltitude() }
        .onChange(of: soundEnabled) { _, on in controller.engine.audio.setEnabled(on) }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .preferredColorScheme(.dark)
    }

    /// Test stand / TV-1 pad / hangar: the existing panels, now inside the safe area with the game top bar.
    @ViewBuilder private func legacyStandUI(_ geo: GeometryProxy) -> some View {
        ZStack {
            topBar
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            if !ui.uiHidden {
                if ui.showHint && !ui.enginePlaced {
                    Text("Drag the Raptor 3 from the tray onto the test stand")
                        .font(.system(size: 10, weight: .medium)).foregroundColor(.white)
                        .padding(.horizontal, 10).padding(.vertical, 6)
                        .background(Capsule().fill(Color.black.opacity(0.5)))
                        .padding(.top, 52)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .allowsHitTesting(false)
                }

                // right side: parts tray or engine panel, movable, height capped above the HUD strip
                DraggablePanel(id: "stand.right", alignment: .topTrailing, bounds: CGSize(width: geo.size.width, height: max(geo.size.height - 60, 120))) {
                    rightPanel
                        .frame(width: UIMetrics.panelWidth, alignment: .topTrailing)
                        .frame(maxHeight: max(geo.size.height - 52 - 84, 120), alignment: .top)
                }
                .padding(.top, 50)

                CameraBar(ui: ui)
                    .padding(.top, 50)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                if let b = ui.buildingFocus {
                    BuildingCard(id: b, engine: controller.engine)
                        .padding(.bottom, 8)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                // left side: altitude slider + gimbal joystick (stand) / TV-1 telemetry + manual stick (pad)
                HStack(alignment: .bottom, spacing: 10) {
                    if ui.site == "pad" {
                        TV1LeftPanel(ui: ui)
                        if !ui.tv1Autopilot {
                            GimbalJoystick { v in controller.engine.joystick = v }
                        }
                    } else {
                        AltitudeSlider(value: $ui.altitudeSlider)
                            .frame(height: 124)
                        if ui.gimbalMode && ui.enginePlaced {
                            GimbalJoystick { v in controller.engine.joystick = v }
                        }
                    }
                }
                .padding(.bottom, 70)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
        }
    }

    @ViewBuilder private var rightPanel: some View {
        if ui.site == "tsr" {
            TSRPanel(ui: ui, engine: controller.engine)
        } else if ui.site == "pad" {
            TV1Panel(ui: ui, engine: controller.engine)
        } else if ui.engineSelected && ui.enginePlaced {
            EnginePanel(ui: ui, engine: controller.engine)
        } else {
            PartsTray(ui: ui, engine: controller.engine)
        }
    }

    private var siteLabel: String {
        switch ui.site {
        case "tsr": return "Texas site · TSR launch pad"
        case "builder": return "McGregor · Mega Bay"
        case "pad": return "McGregor · TV-1 launch pad"
        default: return ui.outdoor ? "McGregor · Vertical test stand" : "Hangar · Test stand A"
        }
    }

    private var nextSiteName: String {
        switch ui.site {
        case "stand": return "TV-1 PAD"
        case "pad": return "TSR PAD"
        case "tsr": return "HANGAR"
        case "builder": return "STAND"
        default: return "TEST STAND"
        }
    }

    private var topBar: some View {
        HStack(spacing: 4) {
            IconButton(symbol: "line.3.horizontal", label: "Menu", enabled: !(ui.running || ui.starting)) { controller.engine.showMenu() }
            IconButton(symbol: "arrow.triangle.swap", label: nextSiteName, enabled: !(ui.running || ui.starting)) {
                // the engine owns the site (and persists it); the UI only asks for the next one
                controller.engine.cycleSite()
            }
            IconButton(symbol: ui.uiHidden ? "eye" : "eye.slash", label: ui.uiHidden ? "Show UI" : "Hide UI") { ui.uiHidden.toggle() }
            IconButton(symbol: soundEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill", label: "Sound") { soundEnabled.toggle() }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 0) {
                Text("SPACE AGENCY").font(Theme.title(11)).foregroundColor(.white)
                Text(siteLabel).font(Theme.body(8)).foregroundColor(.white.opacity(0.75))
            }
            .shadow(color: .black.opacity(0.7), radius: 2)
        }
    }
}

/// Shared HUD sizing (UI scaled ~27 % down from build 179; tap targets stay ≥ 36 pt).
enum UIMetrics {
    static let panelWidth: CGFloat = 180
    static let gauge: CGFloat = 48
    static let minTap: CGFloat = 36
}

/// Context card for a tapped building on the site (camera glides to it).
struct BuildingCard: View {
    let id: String
    let engine: GameEngine
    @Environment(\.uiScale) private var s
    private var info: (String, String, String, String) {
        switch id {
        case "megabay": return ("Mega Bay", "Build and stack rockets", "ENTER BUILDER", "wrench.and.screwdriver.fill")
        case "tsrpad": return ("TSR launch pad", "Orbital launch site", "LAUNCH", "flame.fill")
        default: return ("Vertical test stand", "Static-fire a Raptor", "TEST ENGINE", "bolt.fill")
        }
    }
    var body: some View {
        Card(padding: 10) {
            HStack(spacing: 10 * s) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(info.0.uppercased()).font(Theme.display(13 * s)).foregroundColor(Theme.ink)
                    Text(info.1).font(Theme.body(9 * s)).foregroundColor(Theme.inkSoft)
                }
                GlowButton(title: info.2, symbol: info.3, height: 38) { engine.buildingAction(id) }
                Button {
                    Haptics.tap()
                    engine.clearBuildingFocus()
                } label: {
                    Image(systemName: "xmark").font(.system(size: 12 * s, weight: .bold)).foregroundColor(Theme.inkSoft)
                        .frame(width: 40, height: 40).contentShape(Rectangle())
                }
            }
        }
    }
}
