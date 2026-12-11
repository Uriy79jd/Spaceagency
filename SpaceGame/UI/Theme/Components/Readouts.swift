// Readouts.swift — pills and gauges: StatPill, SegmentedPills, StatRow, RingGauge, FuelBar.
// Depends on: Theme tokens (Theme.swift).
// Compact clean look (Camren 2026-12-11): slim arcs and bars, rounded numbers. Looks come only from Theme tokens.

import SwiftUI
import UIKit

// MARK: pills

/// Stat readout: caps caption over a rounded number, in a slim glass cell.
struct StatPill: View {
    @Environment(\.uiScale) private var s
    let title: String
    let value: String
    var tint: Color = Theme.ink
    var body: some View {
        VStack(spacing: 0) {
            Text(title.uppercased()).font(Theme.label(6 * s)).tracking(0.8).foregroundColor(Theme.inkSoft).lineLimit(1)
            Text(value).font(Theme.number(11 * s)).monospacedDigit().foregroundColor(tint).lineLimit(1).minimumScaleFactor(0.6)
        }
        .padding(.horizontal, 8 * s)
        .frame(minWidth: 54 * s)
        .frame(height: 30 * s)
        .background(Theme.panel(Theme.tileRadius * s))
    }
}

/// Segmented choice: dark track, the selected segment a tinted face.
struct SegmentedPills: View {
    @Environment(\.uiScale) private var s
    let options: [String]
    let selected: Int
    var tints: [Color]? = nil
    let pick: (Int) -> Void
    var body: some View {
        HStack(spacing: 1 * s) {
            ForEach(Array(options.enumerated()), id: \.offset) { i, o in
                let on = i == selected
                let tint: Color = tints.map { $0[min(i, $0.count - 1)] } ?? Theme.accent
                Button {
                    Haptics.tap()
                    pick(i)
                } label: {
                    Text(o.uppercased()).font(Theme.label(7.5 * s)).tracking(0.5).lineLimit(1).minimumScaleFactor(0.6)
                        .foregroundColor(on ? Theme.onAccent : Theme.inkSoft)
                        .frame(maxWidth: .infinity).frame(height: 22 * s)
                        .background(Group {
                            if on { ChunkyFace(fill: tint, radius: (Theme.tileRadius - 2) * s) }
                        })
                        .frame(minHeight: 34)
                        .contentShape(Rectangle())
                }
                .buttonStyle(BouncyStyle())
            }
        }
        .padding(2 * s)
        .background(RoundedRectangle(cornerRadius: Theme.tileRadius * s, style: .continuous).fill(Theme.inkFaint)
            .overlay(RoundedRectangle(cornerRadius: Theme.tileRadius * s, style: .continuous).stroke(Theme.cardStroke, lineWidth: Theme.outline)))
    }
}

/// Key / value row.
struct StatRow: View {
    @Environment(\.uiScale) private var s
    let k: String
    let v: String
    var tint: Color = Theme.ink
    var body: some View {
        HStack(spacing: 4) {
            Text(k).font(Theme.body(10 * s)).foregroundColor(Theme.inkSoft).lineLimit(1)
            Spacer(minLength: 4)
            Text(v).font(Theme.number(10.5 * s)).monospacedDigit().foregroundColor(tint).lineLimit(1).minimumScaleFactor(0.7)
        }
    }
}

// MARK: gauges

/// Dial gauge: a slim arc + a rounded number.
struct RingGauge: View {
    @Environment(\.uiScale) private var s
    let title: String
    let value: String
    let unit: String
    let fraction: Double
    var tint: Color = Theme.accent
    var size: CGFloat = 54
    var body: some View {
        ZStack {
            Circle().trim(from: 0, to: 0.75).stroke(Theme.inkFaint, style: StrokeStyle(lineWidth: 3 * s, lineCap: .round))
                .rotationEffect(.degrees(135)).padding(4 * s)
            Circle().trim(from: 0, to: 0.75 * max(0, min(1, fraction)))
                .stroke(tint, style: StrokeStyle(lineWidth: 3 * s, lineCap: .round))
                .rotationEffect(.degrees(135)).padding(4 * s)
                .animation(.easeOut(duration: 0.3), value: fraction)
            VStack(spacing: 0) {
                Text(title.uppercased()).font(Theme.label(5.5 * s)).tracking(0.6).foregroundColor(Theme.inkSoft).lineLimit(1)
                Text(value).font(Theme.number(12 * s)).monospacedDigit().foregroundColor(Theme.ink).lineLimit(1).minimumScaleFactor(0.5)
                Text(unit).font(Theme.label(5.5 * s)).foregroundColor(Theme.inkSoft).lineLimit(1)
            }
            .padding(.horizontal, 9 * s)
        }
        .frame(width: min(size, 60) * s, height: min(size, 60) * s)
    }
}

/// Horizontal fuel bar.
struct FuelBar: View {
    @Environment(\.uiScale) private var s
    let title: String
    let fraction: Double
    let detail: String
    let tint: Color
    var body: some View {
        VStack(alignment: .leading, spacing: 2 * s) {
            HStack {
                Text(title).font(Theme.label(8.5 * s)).foregroundColor(Theme.ink)
                Spacer(minLength: 4)
                Text(detail).font(Theme.number(8.5 * s)).monospacedDigit().foregroundColor(Theme.inkSoft)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.inkFaint)
                    Capsule().fill(tint).frame(width: max(g.size.width * CGFloat(max(0, min(1, fraction))), 0))
                        .animation(.easeOut(duration: 0.3), value: fraction)
                }
            }
            .frame(height: 6 * s)
        }
    }
}
