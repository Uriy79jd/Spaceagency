// BuilderUI+Preflight.swift — the bottom-centre stats strip (parts, mass, height, Δv, TWR) and the pre-launch
// check card (CraftFlightPlan.Preflight problems / warnings before launch).
// Depends on: BuilderUIState stats + preflight, Theme.
// Moved verbatim from BuilderUI.swift (organize pass); no behaviour change. Looks come from UI/Theme.

import SwiftUI
import UIKit

extension BuilderUI {

    // MARK: stats strip (bottom centre)

    var statStrip: some View {
        HStack(spacing: 0) {
            stat("Mass", GameSettings.mass(b.totalMassT * 1000), Theme.ink)
            divider
            stat("TWR", String(format: "%.2f", b.liftoffTWR), b.liftoffTWR < 1.1 ? Theme.warn : Theme.ink)
            divider
            stat("Δv", GameSettings.deltaV(b.deltaV), (b.preflight?.shortfall ?? 0) > 0 ? Theme.warn : Theme.ink)
            divider
            stat("Height", GameSettings.length(b.heightM), Theme.ink)
            divider
            stat("Parts", "\(b.partCount)", Theme.ink)
        }
        .padding(.horizontal, 4 * s)
        .frame(height: 28 * s)
        .background(Theme.panel(Theme.tileRadius * s))
        .overlay(alignment: .top) {
            if let p = b.launchProblem {
                Text(p).font(Theme.label(7.5 * s)).foregroundColor(Theme.warn).lineLimit(1).minimumScaleFactor(0.7)
                    .padding(.horizontal, 6 * s).frame(height: 16 * s)
                    .background(Theme.panel(3 * s))
                    .offset(y: -18 * s)
                    .allowsHitTesting(false)
            }
        }
        .padding(.bottom, 2 * s)
    }

    var divider: some View { Rectangle().fill(Theme.divider).frame(width: 1, height: 16 * s) }

    private func stat(_ k: String, _ v: String, _ tint: Color) -> some View {
        VStack(spacing: 0) {
            Text(k.uppercased()).font(Theme.label(5.8 * s)).tracking(0.8).foregroundColor(Theme.inkSoft)
            Text(v).font(Theme.number(9.5 * s)).monospacedDigit().foregroundColor(tint).lineLimit(1).minimumScaleFactor(0.6)
        }
        .padding(.horizontal, 7 * s)
    }

    // MARK: pre-launch check

    var preflightCard: some View {
        ModalCard(dismiss: { preflightShown = false }) {
            VStack(spacing: 7 * s) {
                Image(systemName: "exclamationmark.triangle").font(Theme.icon(18 * s, .light)).foregroundColor(Theme.warn)
                if let pf = b.preflight {
                    if pf.tooHeavy {
                        Text("Too heavy to lift off").font(Theme.display(12 * s)).foregroundColor(Theme.ink)
                        Text(String(format: "Liftoff thrust / weight is %.2f (needs above 1.1). Add engines or make it lighter.", pf.twr))
                            .font(Theme.body(9 * s)).foregroundColor(Theme.inkSoft).multilineTextAlignment(.center)
                    }
                    if pf.shortfall > 0 {
                        Text("Your rocket might not reach orbit").font(Theme.display(12 * s)).foregroundColor(Theme.ink)
                        Text("\(GameSettings.deltaV(pf.shortfall)) short: it has \(GameSettings.deltaV(pf.deltaV)), a 275 km orbit needs about \(GameSettings.deltaV(pf.needed)).")
                            .font(Theme.body(9 * s)).foregroundColor(Theme.inkSoft).multilineTextAlignment(.center)
                    }
                }
                HStack(spacing: 6 * s) {
                    SoftButton(title: "Back to builder", symbol: "wrench.and.screwdriver", tint: Theme.ink) { preflightShown = false }
                    SoftButton(title: "Launch anyway", symbol: "play.fill", tint: Theme.warn, filled: true) {
                        preflightShown = false
                        engine.builderLaunch()
                    }
                }
            }
            .frame(width: min(300 * s, size.width - 40))
        }
    }
}
