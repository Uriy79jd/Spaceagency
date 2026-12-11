import SwiftUI

// Test stand / TV-1 telemetry strip: our own friendly game look (Theme.swift), the same widgets as the flight HUD
// (RingGauge, StepTimeline, StatRow) instead of the old webcast arc. Collapses to clock + gauges on small phones.

struct StandHUD: View {
    @ObservedObject var ui: GameUIModel
    let width: CGFloat
    @Environment(\.uiScale) private var s

    private var tight: Bool { width < 600 }

    var body: some View {
        let t = ui.telemetry
        Card(padding: 7) {
            HStack(alignment: .center, spacing: 8 * s) {
                engineBadge(ui.enginePlaced ? t.engineState : 0)
                altitudeGauge
                VStack(spacing: 4 * s) {
                    HStack(spacing: 6 * s) {
                        Text(t.clockText).font(Theme.number(14 * s)).monospacedDigit().foregroundColor(Theme.ink).lineLimit(1)
                        Text(title).font(Theme.label(8 * s)).foregroundColor(Theme.inkSoft).lineLimit(1).minimumScaleFactor(0.7)
                    }
                    if !tight {
                        if ui.site == "pad" {
                            StepTimeline(events: TV1Flight.timelineEvents, progress: ui.tv1.timelineProgress)
                        } else {
                            StepTimeline(events: ["CHILL", "SPIN UP", "IGNITION", "MAINSTAGE", "SHUTDOWN"], progress: t.timelineProgress)
                        }
                    }
                }
                .frame(maxWidth: 320 * s)
                RingGauge(title: "Thrust", value: GameSettings.imperial ? String(format: "%.0f", t.thrustLbf / 1000) : String(format: "%.0f", t.thrustKN),
                          unit: GameSettings.imperial ? "klbf" : "kN", fraction: t.thrustLbf / 680_000,
                          tint: Theme.warn, size: 54)
                if !tight {
                    VStack(alignment: .leading, spacing: 1) {
                        SectionLabel(text: "Gimbal")
                        Text(String(format: "P %+.1f°", t.gimbalPitchDeg)).font(Theme.number(9 * s)).monospacedDigit().foregroundColor(Theme.ink)
                        Text(String(format: "Y %+.1f°", t.gimbalYawDeg)).font(Theme.number(9 * s)).monospacedDigit().foregroundColor(Theme.ink)
                    }
                    .frame(width: 50 * s, alignment: .leading)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private var title: String {
        ui.site == "pad" ? "TV-1 · " + ui.tv1Profile.rawValue + " · " + ui.tv1Scenario.rawValue : ui.standEngine.name + " static fire"
    }

    @ViewBuilder private var altitudeGauge: some View {
        if ui.site == "pad" {
            RingGauge(title: "Altitude", value: String(format: "%.2f", ui.tv1.altitude / 1000), unit: "km",
                      fraction: ui.tv1.altitude / 10_000, tint: Theme.good, size: 54)
        } else {
            let av = GameUIModel.altitude(forSlider: ui.altitudeSlider)
            let alt: Double = av.0
            let vac: Bool = av.1
            RingGauge(title: "Altitude", value: vac ? "VAC" : String(format: alt < 10_000 ? "%.1f" : "%.0f", alt / 1000),
                      unit: vac ? "vacuum" : "km", fraction: vac ? 1 : alt / 120_000, tint: Theme.good, size: 54)
        }
    }

    /// Engine state: grey off, pulsing amber while starting / shutting down, glowing accent while running.
    private func engineBadge(_ state: Int) -> some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { ctx in
            let tt = ctx.date.timeIntervalSinceReferenceDate
            let pulse = 0.45 + 0.55 * (0.5 + 0.5 * sin(tt * 7))
            let col: Color = state == 2 ? Theme.accent : (state == 1 ? Theme.warn : Theme.inactive)
            VStack(spacing: 2 * s) {
                ZStack {
                    Circle().fill(Theme.cardStrong)
                    Circle().stroke(Theme.inkFaint, lineWidth: 3).padding(4 * s)
                    Circle().fill(col).frame(width: 16 * s, height: 16 * s)
                        .opacity(state == 1 ? pulse : 1)
                        .shadow(color: state == 2 ? Theme.glow : .clear, radius: 5)
                }
                .frame(width: 40 * s, height: 40 * s)
                .shadow(color: Theme.shadow, radius: 3 * s, x: 0, y: 1 * s)
                SectionLabel(text: ui.standEngine.name)
            }
        }
    }

    static func grouped(_ v: Double) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = 0
        return f.string(from: NSNumber(value: (v / 100).rounded() * 100)) ?? "0"
    }
}
