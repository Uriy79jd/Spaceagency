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
        // Full-screen layers (same coordinates as the Metal view): the 3-D view, the tap-a-part card / map markers in
        // flight, the resize handles in the builder. Everything else is laid out INSIDE the safe area (Dynamic Island
        // side, home indicator), scaled to the screen (Theme.scale) and to the Settings UI size. Every layer gets the
        // same uiScale, so overlays and panels always match.
        GeometryReader { outer in
            let sc = Theme.scale(for: outer.size)
            ZStack {
                MetalView(engine: controller.engine)
                    .ignoresSafeArea()

                if ui.menuStage == nil && !ui.uiHidden && ui.site == "tsr" && ui.explore == nil {
                    TSRMapOverlay(ui: ui, engine: controller.engine)
                        .ignoresSafeArea()
                    TSRPartBubble(ui: ui, engine: controller.engine)
                        .ignoresSafeArea()
                    SteeringMarkersLayer(ui: ui)
                        .ignoresSafeArea()
                }
                if ui.menuStage == nil && ui.site == "builder" {
                    BuilderHandlesLayer(ui: ui, engine: controller.engine)
                        .ignoresSafeArea()
                }

                GeometryReader { geo in
                    ZStack {
                        if ui.menuStage != nil {
                            MainMenuView(ui: ui, engine: controller.engine)
                                .transition(.opacity)
                        } else if ui.site == "builder" {
                            BuilderUI(ui: ui, engine: controller.engine, size: geo.size)
                                .transition(.opacity)
                        } else if ui.site == "tsr" && ui.explore != nil {
                            ExploreHUD(ui: ui, engine: controller.engine, size: geo.size)
                                .transition(.opacity)
                        } else if ui.site == "tsr" {
                            FlightHUD(ui: ui, engine: controller.engine, size: geo.size)
                                .transition(.opacity)
                        } else {
                            standUI(geo.size, sc)
                        }
                        if showFPS {
                            SceneText(text: String(format: "%3.0f FPS · %4.1f MS · %@ · %@", ui.fps, ui.gpuMs, ui.qualityName.uppercased(), ui.thermalName)
                                        + (ui.simHealth.isEmpty ? "" : " · " + ui.simHealth),
                                      size: 8, soft: true, numeric: true)
                                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                                .allowsHitTesting(false)
                        }
                        if let err = ui.renderError {
                            RenderErrorCard(message: err)
                        }
                    }
                    .frame(width: geo.size.width, height: geo.size.height)
                    .animation(Theme.spring, value: ui.menuStage)
                    .animation(Theme.spring, value: ui.site)
                    .animation(Theme.spring, value: ui.explore)
                }
            }
            .frame(width: outer.size.width, height: outer.size.height)
            .environment(\.uiScale, sc)
        }
        .onAppear { Haptics.install() }
        .onChange(of: ui.altitudeSlider) { _, _ in controller.engine.applyAltitude() }
        .onChange(of: soundEnabled) { _, on in controller.engine.audio.setEnabled(on) }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .preferredColorScheme(.dark)
    }

    /// Test stand / TV-1 pad / hangar: the same top bar, cards and telemetry strip as the rest of the game, inside the
    /// safe area. Panels get the height left between the top bar and the strip and collapse when it is tight.
    @ViewBuilder private func standUI(_ size: CGSize, _ s: CGFloat) -> some View {
        let topH: CGFloat = 52 * s
        let hudH: CGFloat = ui.uiHidden ? 0 : 74 * s
        let midH: CGFloat = max(size.height - topH - hudH - 8, 100)
        ZStack {
            topBar(s)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            if !ui.uiHidden {
                StandHUD(ui: ui, width: size.width)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)

                if ui.showHint && !ui.enginePlaced {
                    Toast(text: "Drag the " + ui.standEngine.name + " from the tray onto the test stand")
                        .padding(.top, topH)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .allowsHitTesting(false)
                }

                // right side: parts tray / engine card / TV-1 controls, movable, between the top bar and the strip
                DraggablePanel(id: "stand.right", alignment: .topTrailing, bounds: CGSize(width: size.width, height: midH)) {
                    rightPanel(maxHeight: midH - 70 * s)
                }
                .padding(.top, topH)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                CameraBar(ui: ui)
                    .padding(.top, topH)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

                if let b = ui.buildingFocus {
                    BuildingCard(id: b, engine: controller.engine)
                        .padding(.bottom, hudH + 6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                // left side: altitude slider + gimbal stick (stand) / TV-1 telemetry + manual stick (pad)
                HStack(alignment: .bottom, spacing: 8 * s) {
                    if ui.site == "pad" {
                        TV1LeftPanel(ui: ui, maxHeight: midH - 60 * s)
                        if !ui.tv1Autopilot {
                            GimbalJoystick { v in controller.engine.joystick = v }
                        }
                    } else {
                        AltitudeSlider(value: $ui.altitudeSlider, height: min(96, max(midH / s - 110, 40)))
                        if ui.gimbalMode && ui.enginePlaced {
                            GimbalJoystick { v in controller.engine.joystick = v }
                        }
                    }
                }
                .padding(.bottom, hudH + 6)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
        }
    }

    @ViewBuilder private func rightPanel(maxHeight: CGFloat) -> some View {
        if ui.site == "pad" {
            TV1Panel(ui: ui, engine: controller.engine, maxHeight: maxHeight)
        } else if ui.showStandPicker {
            StandEnginePicker(ui: ui, engine: controller.engine, maxHeight: maxHeight - 40)
        } else if ui.engineSelected && ui.enginePlaced {
            EnginePanel(ui: ui, engine: controller.engine, maxHeight: maxHeight)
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

    private func topBar(_ s: CGFloat) -> some View {
        HStack(spacing: 4 * s) {
            IconButton(symbol: "line.3.horizontal", label: "Menu", enabled: !(ui.running || ui.starting)) { controller.engine.showMenu() }
            IconButton(symbol: "arrow.triangle.swap", label: nextSiteName, enabled: !(ui.running || ui.starting)) {
                // the engine owns the site (and persists it); the UI only asks for the next one
                controller.engine.cycleSite()
            }
            IconButton(symbol: ui.uiHidden ? "eye" : "eye.slash", label: ui.uiHidden ? "Show UI" : "Hide UI", active: ui.uiHidden, toggles: true) { ui.uiHidden.toggle() }
            IconButton(symbol: soundEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill", label: "Sound", active: !soundEnabled, toggles: true) { soundEnabled.toggle() }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 0) {
                SceneText(text: "SPACE AGENCY", size: 11)
                SceneText(text: siteLabel, size: 8, soft: true)
            }
        }
    }
}

/// Shared panel width (× uiScale) for the stand / pad side cards.
enum UIMetrics {
    static let panelWidth: CGFloat = 180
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
        default: return ("Vertical test stand", "Static-fire an engine", "TEST ENGINE", "bolt.fill")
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
                SmallIconButton(symbol: "xmark") { engine.clearBuildingFocus() }
            }
        }
    }
}
