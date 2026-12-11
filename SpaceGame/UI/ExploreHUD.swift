import SwiftUI

/// EXPLORE overlay (Engine/GameEngine+Explore.swift): where to go (launch site, low orbit, whole Earth, the Moon,
/// the Sun), the time of day, and Pot's controls — move stick, jump, jetpack up / down. Pinch in for first person.
struct ExploreHUD: View {
    @ObservedObject var ui: GameUIModel
    let engine: GameEngine
    let size: CGSize
    @Environment(\.uiScale) private var s
    @State private var showTime = false
    @AppStorage(GameSettings.Key.clouds) private var clouds: Double = 0.5

    var body: some View {
        ZStack {
            topBar
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            if showTime && !ui.inCabin {
                timePanel
                    .padding(.top, 56 * s)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            if !ui.uiHidden {
                HStack(alignment: .bottom) {
                    Joystick(title: "Move") { v in engine.potStick = v }
                    Spacer(minLength: 0)
                    VStack(alignment: .trailing, spacing: 6 * s) {
                        SceneText(text: ui.potFirstPerson ? "Pinch out: third person" : "Pinch in: first person", size: 7, soft: true)
                            .allowsHitTesting(false)
                        HStack(alignment: .bottom, spacing: 8 * s) {
                            HoldButton(symbol: "arrow.down.to.line", title: "Down") { engine.potDown = $0 }
                            HoldButton(symbol: "figure.jumprope", title: "Jump") { if $0 { engine.potJumpRequest = true } }
                            if ui.inCabin {
                                HoldButton(symbol: "arrow.up", title: "Up", big: true) { engine.potUp = $0 }
                            } else {
                                HoldButton(symbol: "flame.fill", title: "Jet", big: true) { engine.potUp = $0 }
                            }
                        }
                    }
                }
                .padding(.horizontal, 6 * s)
                .padding(.bottom, 8 * s)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            }
        }
        .animation(Theme.spring, value: showTime)
    }

    private var topBar: some View {
        HStack(spacing: 4 * s) {
            IconButton(symbol: "chevron.left", label: ui.inCabin ? "Leave cabin" : "Back") { engine.leaveExplore() }
            if !ui.inCabin {
            HStack(spacing: 2 * s) {
                ForEach(ExploreSpot.allCases) { spot in
                    IconButton(symbol: spot.symbol, label: spot.title, active: ui.explore == spot.rawValue) {
                        engine.openExplore(spot)
                    }
                }
            }
            .padding(.horizontal, 3 * s)
            .background(Theme.panel(Theme.tileRadius * s).frame(height: 30 * s))
            IconButton(symbol: "clock.fill", label: ExploreHUD.clock(ui.timeOfDay), active: showTime, toggles: true) { showTime.toggle() }
            }
            IconButton(symbol: ui.uiHidden ? "eye" : "eye.slash", active: ui.uiHidden, toggles: true) { ui.uiHidden.toggle() }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 0) {
                SceneText(text: ui.inCabin ? "CREW CABIN" : (ExploreSpot(rawValue: ui.explore ?? "")?.title ?? "Explore").uppercased(), size: 12)
                SceneText(text: ui.exploreInfo, size: 8, soft: true, numeric: true)
            }
            .allowsHitTesting(false)
        }
    }

    private var timePanel: some View {
        Card(padding: 10) {
            VStack(alignment: .leading, spacing: 6 * s) {
                HStack {
                    SectionLabel(text: "Time of day")
                    Spacer()
                    SceneText(text: ExploreHUD.clock(ui.timeOfDay), size: 11, numeric: true)
                }
                let cols = [GridItem(.flexible(), spacing: 4 * s), GridItem(.flexible(), spacing: 4 * s),
                            GridItem(.flexible(), spacing: 4 * s), GridItem(.flexible(), spacing: 4 * s)]
                LazyVGrid(columns: cols, spacing: 4 * s) {
                    ForEach(SkyClock.presets.indices, id: \.self) { i in
                        let p = SkyClock.presets[i]
                        Button {
                            Haptics.tap()
                            engine.setTimeOfDay(p.0)
                        } label: {
                            Text(p.1.uppercased()).font(Theme.label(7 * s)).tracking(Theme.tracking)
                                .foregroundColor(abs(ui.timeOfDay - p.0) < 0.01 ? Theme.onAccent : Theme.ink)
                                .frame(maxWidth: .infinity, minHeight: 26 * s)
                                .background(RoundedRectangle(cornerRadius: 4 * s)
                                    .fill(abs(ui.timeOfDay - p.0) < 0.01 ? Theme.accent : Theme.card))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                Slider(value: Binding(get: { ui.timeOfDay }, set: { engine.setTimeOfDay($0) }), in: 0...23.99)
                    .tint(Theme.accent)
                HStack {
                    SectionLabel(text: "Clouds")
                    Spacer()
                    SceneText(text: ExploreHUD.cloudWord(clouds), size: 11)
                }
                .padding(.top, 2 * s)
                Slider(value: $clouds, in: 0...1)
                    .tint(Theme.accent)
            }
            .frame(width: 250 * s)
        }
    }

    static func cloudWord(_ v: Double) -> String {
        switch v {
        case ..<0.15: return "Clear"
        case ..<0.4: return "Few"
        case ..<0.6: return "Normal"
        case ..<0.85: return "Cloudy"
        default: return "Overcast"
        }
    }

    static func clock(_ hours: Double) -> String {
        let m = Int((hours * 60).rounded()) % (24 * 60)
        return String(format: "%02d:%02d", m / 60, m % 60)
    }
}

/// A round button that reports press / release (jetpack thrust while held).
struct HoldButton: View {
    @Environment(\.uiScale) private var s
    let symbol: String
    let title: String
    var big = false
    let onChange: (Bool) -> Void
    @State private var down = false

    var body: some View {
        let d: CGFloat = (big ? 66 : 52) * s
        VStack(spacing: 1 * s) {
            Image(systemName: symbol).font(.system(size: (big ? 20 : 15) * s, weight: .semibold))
            Text(title.uppercased()).font(Theme.label(6.5 * s)).tracking(Theme.tracking)
        }
        .foregroundColor(down ? Theme.onAccent : Theme.ink)
        .frame(width: d, height: d)
        .background(Circle().fill(down ? Theme.accent : Theme.card).overlay(Circle().strokeBorder(Theme.cardStroke, lineWidth: 1)))
        .contentShape(Circle())
        .gesture(DragGesture(minimumDistance: 0)
            .onChanged { _ in
                if !down { down = true; Haptics.tap(); onChange(true) }
            }
            .onEnded { _ in
                down = false
                onChange(false)
            })
    }
}
