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

    var body: some View {
        ZStack {
            MetalView(engine: controller.engine)
                .ignoresSafeArea()

            VStack {
                Spacer()
                WebcastHUD(ui: ui)
            }
            .ignoresSafeArea()

            // top bar
            VStack {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("SPACE AGENCY").font(.system(size: 12, weight: .semibold)).tracking(2).foregroundColor(.white)
                        TinyLabel(text: ui.outdoor ? "McGregor · Vertical test stand" : "Hangar · Test stand A")
                    }
                    Spacer()
                    Button {
                        let o = !ui.outdoor
                        controller.engine.setScene(outdoor: o)
                        ui.outdoor = controller.engine.outdoor
                        UserDefaults.standard.set(ui.outdoor, forKey: "sceneOutdoor")
                    } label: {
                        Text(ui.outdoor ? "HANGAR" : "TEST STAND")
                            .font(.system(size: 10, weight: .semibold)).tracking(1).foregroundColor(.white)
                            .padding(.horizontal, 10).frame(height: 34)
                            .background(Capsule().fill(Color.black.opacity(0.45)))
                    }
                    .disabled(ui.running || ui.starting)
                    .opacity(ui.running || ui.starting ? 0.4 : 1)
                    .padding(.trailing, 8)
                    Text(String(format: "%.0f FPS · %.1f MS · %@ · %@", ui.fps, ui.gpuMs, ui.qualityName.uppercased(), ui.thermalName))
                        .font(.system(size: 9, weight: .medium)).monospacedDigit().foregroundColor(.white.opacity(0.5))
                        .padding(.trailing, 8)
                    Button {
                        soundEnabled.toggle()
                    } label: {
                        Image(systemName: soundEnabled ? "speaker.wave.2.fill" : "speaker.slash.fill")
                            .font(.system(size: 13)).foregroundColor(.white)
                            .frame(width: 34, height: 34)
                            .background(Circle().fill(Color.black.opacity(0.45)))
                    }
                }
                Spacer()
            }
            .padding(.horizontal, 18)
            .padding(.top, 10)

            if ui.showHint && !ui.enginePlaced {
                VStack {
                    Text("Drag the Raptor 3 from the tray onto the test stand")
                        .font(.system(size: 12, weight: .medium)).foregroundColor(.white)
                        .padding(.horizontal, 14).padding(.vertical, 8)
                        .background(Capsule().fill(Color.black.opacity(0.5)))
                        .padding(.top, 54)
                    Spacer()
                }
                .allowsHitTesting(false)
            }

            // right side: parts tray or engine panel (above the HUD strip)
            HStack {
                Spacer()
                VStack {
                    if ui.engineSelected && ui.enginePlaced {
                        EnginePanel(ui: ui, engine: controller.engine)
                    } else {
                        PartsTray(ui: ui, engine: controller.engine)
                    }
                    Spacer()
                }
                .padding(.top, 52)
                .padding(.bottom, 110)
            }
            .padding(.trailing, 14)

            // left side: altitude slider + gimbal joystick
            HStack(alignment: .bottom) {
                VStack {
                    Spacer()
                    HStack(alignment: .bottom, spacing: 14) {
                        AltitudeSlider(value: $ui.altitudeSlider)
                            .frame(height: 170)
                        if ui.gimbalMode && ui.enginePlaced {
                            GimbalJoystick { v in controller.engine.joystick = v }
                        }
                    }
                    .padding(.bottom, 112)
                }
                Spacer()
            }
            .padding(.leading, 18)
        }
        .onChange(of: ui.altitudeSlider) { _, _ in controller.engine.applyAltitude() }
        .onChange(of: soundEnabled) { _, on in controller.engine.audio.setEnabled(on) }
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .preferredColorScheme(.dark)
    }
}
