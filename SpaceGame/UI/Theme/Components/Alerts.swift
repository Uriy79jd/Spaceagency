// Alerts.swift — in-flight alert banner: StructureBanner (structural flex warning / structural failure, from the flight
// sim's joint loads: FlightTelemetry.structuralWarning / structuralLoad / structuralJoint via TSRUIState).
// Depends on: Theme tokens (Theme.swift), Haptics. Looks come only from Theme tokens.

import SwiftUI
import UIKit

/// Level 1: amber "STRUCTURAL FLEX" with the joint and its load (and a load bar that fills toward 100 %);
/// level 2: red "STRUCTURAL FAILURE · VEHICLE BREAKUP", pulsing. A haptic marks each step up.
struct StructureBanner: View {
    @Environment(\.uiScale) private var s
    let level: Int
    let joint: String
    let load: Double
    @State private var pulse = false

    private var tint: Color { level >= 2 ? Theme.danger : Theme.warn }

    var body: some View {
        HStack(spacing: 8 * s) {
            Image(systemName: level >= 2 ? "burst.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 13 * s, weight: .semibold))
                .foregroundColor(tint)
            VStack(alignment: .leading, spacing: 2 * s) {
                Text(level >= 2 ? "STRUCTURAL FAILURE · VEHICLE BREAKUP" : "STRUCTURAL FLEX")
                    .font(Theme.label(8.5 * s)).tracking(1.0).foregroundColor(tint)
                if level < 2 {
                    HStack(spacing: 6 * s) {
                        Text(joint.uppercased()).font(Theme.label(7 * s)).tracking(0.6).foregroundColor(Theme.inkSoft).lineLimit(1)
                        Text(String(format: "%.0f%%", load * 100)).font(Theme.number(8 * s)).monospacedDigit().foregroundColor(Theme.ink)
                    }
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Theme.inkFaint)
                            Capsule().fill(tint).frame(width: g.size.width * CGFloat(min(max(load, 0), 1)))
                        }
                    }
                    .frame(width: 120 * s, height: 3 * s)
                }
            }
        }
        .padding(.horizontal, 12 * s).padding(.vertical, 6 * s)
        .background(Theme.panel(Theme.tileRadius * s))
        .overlay(RoundedRectangle(cornerRadius: Theme.tileRadius * s).stroke(tint.opacity(pulse ? 0.9 : 0.35), lineWidth: 1))
        .opacity(level >= 2 && pulse ? 0.8 : 1)
        .onAppear {
            Haptics.play(level >= 2 ? .snap : .detent)
            if level >= 2 { withAnimation(.easeInOut(duration: 0.45).repeatForever(autoreverses: true)) { pulse = true } }
        }
        .onChange(of: level) { _, l in
            Haptics.play(l >= 2 ? .snap : .detent)
            if l >= 2 { withAnimation(.easeInOut(duration: 0.45).repeatForever(autoreverses: true)) { pulse = true } }
        }
        .transition(.move(edge: .top).combined(with: .opacity))
        .allowsHitTesting(false)
    }
}
