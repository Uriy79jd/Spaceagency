import SwiftUI

// TSR (The Stainless Rocket) launch-to-orbit UI: mission panel (right), flight readout (left), webcast strip (bottom),
// and the action card for a tapped part (disable / enable an engine or RCS thruster, separate the fairing).

private func tsrButton(_ title: String, filled: Bool = false, action: @escaping () -> Void) -> some View {
    Button(action: action) {
        Text(title)
            .font(.system(size: 9, weight: .bold)).tracking(0.8)
            .foregroundColor(filled ? .black : .white)
            .frame(maxWidth: .infinity).frame(height: 28)
            .background(Capsule().fill(filled ? Color.white : Color.white.opacity(0.14)))
            .frame(minHeight: UIMetrics.minTap)
            .contentShape(Rectangle())
    }
}

private struct TSRRow: View {
    let k: String
    let v: String
    var body: some View {
        HStack(spacing: 4) {
            TinyLabel(text: k)
            Spacer(minLength: 4)
            Text(v).font(.system(size: 9, weight: .medium)).monospacedDigit().foregroundColor(.white).lineLimit(1)
        }
    }
}

/// Right side: mission controls, engine map (tap a dot to disable / enable), fairing, warp, the selected part.
struct TSRPanel: View {
    @ObservedObject var ui: GameUIModel
    let engine: GameEngine

    var body: some View {
        let t = ui.tsr
        GlassPanel {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 7) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("TSR — LAUNCH TO ORBIT").font(.system(size: 10, weight: .bold)).tracking(0.8).foregroundColor(.white)
                        TinyLabel(text: String(format: "The Stainless Rocket · %.0f km circular · autopilot", t.targetKm))
                    }
                    if t.idle {
                        tsrButton("LAUNCH", filled: true) { engine.tsrLaunch() }
                    } else {
                        HStack(spacing: 6) {
                            ForEach([1.0, 5.0, 20.0], id: \.self) { w in
                                Button {
                                    engine.tsrSetWarp(w)
                                } label: {
                                    Text(String(format: "%.0f×", w)).font(.system(size: 8.5, weight: .bold))
                                        .foregroundColor(ui.tsrWarp == w ? .black : .white)
                                        .frame(maxWidth: .infinity).frame(height: 24)
                                        .background(Capsule().fill(ui.tsrWarp == w ? Color.white : Color.white.opacity(0.14)))
                                        .frame(minHeight: UIMetrics.minTap)
                                        .contentShape(Rectangle())
                                }
                            }
                        }
                    }
                    TinyLabel(text: "Booster engines · tap to switch off / on")
                    EngineMap(on: t.engineOn, enabled: t.engineEnabled) { k in
                        let id = "booster.engine.\(k)"
                        let en = k < t.engineEnabled.count ? t.engineEnabled[k] : true
                        engine.tsrPerform(en ? .disable : .enable, on: id)
                    }
                    .frame(height: 64)
                    HStack(spacing: 6) {
                        let rvOn = t.engineEnabled.last ?? true
                        tsrButton(rvOn ? "RVAC OFF" : "RVAC ON") { engine.tsrPerform(rvOn ? .disable : .enable, on: "upper.engine.0") }
                        tsrButton(t.fairing == "attached" ? "SEPARATE FAIRING" : "FAIRING " + t.fairing.uppercased()) {
                            engine.tsrPerform(.separate, on: "fairing")
                        }
                        .disabled(t.fairing != "attached")
                        .opacity(t.fairing == "attached" ? 1 : 0.45)
                    }
                    if let sel = ui.tsrSelected, let p = t.parts.first(where: { $0.id == sel }) {
                        VStack(alignment: .leading, spacing: 4) {
                            TinyLabel(text: "Selected")
                            Text(p.name).font(.system(size: 9.5, weight: .semibold)).foregroundColor(.white)
                            Text(p.state.uppercased()).font(.system(size: 7.5, weight: .medium)).foregroundColor(.white.opacity(0.6))
                            HStack(spacing: 6) {
                                ForEach(p.actions, id: \.rawValue) { a in
                                    tsrButton(a == .separate ? "SEPARATE" : (a == .disable ? "TURN OFF" : "TURN ON"), filled: true) {
                                        engine.tsrPerform(a, on: p.id)
                                    }
                                }
                                tsrButton("CLOSE") { ui.tsrSelected = nil }
                            }
                        }
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.08)))
                    }
                    tsrButton("RESET ON PAD") { engine.resetTSR() }
                        .disabled(!t.idle && t.phase != "PAYLOAD DEPLOYED" && t.phase != "SECO · COAST")
                        .opacity(!t.idle && t.phase != "PAYLOAD DEPLOYED" && t.phase != "SECO · COAST" ? 0.45 : 1)
                    if !t.events.isEmpty {
                        TinyLabel(text: "Events")
                        ForEach(Array(t.events.enumerated()), id: \.offset) { _, e in
                            Text(e).font(.system(size: 7, weight: .regular)).monospacedDigit().foregroundColor(.white.opacity(0.75))
                                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }
}

/// Top-down map of the nine booster engines (centre + ring of eight); white = burning, grey = off, red = disabled.
struct EngineMap: View {
    let on: [Bool]
    let enabled: [Bool]
    let tap: (Int) -> Void
    var body: some View {
        GeometryReader { geo in
            let c = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            let R = min(geo.size.width, geo.size.height) * 0.36
            ZStack {
                Circle().stroke(Color.white.opacity(0.18), lineWidth: 1).frame(width: R * 2.6, height: R * 2.6).position(c)
                ForEach(0..<9, id: \.self) { k in
                    let ang = Double(k - 1) * Double.pi / 4
                    let p = k == 0 ? c : CGPoint(x: c.x + R * CGFloat(sin(ang)), y: c.y - R * CGFloat(cos(ang)))
                    let isOn = k < on.count ? on[k] : false
                    let isEn = k < enabled.count ? enabled[k] : true
                    Button { tap(k) } label: {
                        Circle()
                            .fill(!isEn ? Color.red.opacity(0.75) : (isOn ? Color.white : Color.white.opacity(0.25)))
                            .frame(width: 14, height: 14)
                            .frame(width: 22, height: 22)
                            .contentShape(Rectangle())
                    }
                    .position(p)
                }
            }
        }
    }
}

private func apoPeri(_ t: TSRUIState) -> String {
    let a: String = t.apoKm.map { String(format: "%.0f", $0) } ?? "—"
    let p: String = t.periKm.map { String(format: "%.0f", $0) } ?? "—"
    return a + " / " + p + " km"
}

/// Left side: flight readout.
struct TSRLeftPanel: View {
    @ObservedObject var ui: GameUIModel
    var body: some View {
        let t = ui.tsr
        GlassPanel {
            VStack(alignment: .leading, spacing: 3) {
                TinyLabel(text: "TSR · " + t.phase)
                TSRRow(k: "Stage", v: "\(t.stage)")
                TSRRow(k: "Altitude", v: String(format: "%.1f km", t.altitudeKm))
                TSRRow(k: "Speed", v: String(format: "%.0f m/s", t.speed))
                TSRRow(k: "Downrange", v: String(format: "%.0f km", t.downrangeKm))
                TSRRow(k: "Apo / Peri", v: apoPeri(t))
                TSRRow(k: "Mach · Q", v: String(format: "%.1f · %.1f kPa", t.mach, t.qKPa))
                TSRRow(k: "Max-Q", v: String(format: "%.1f kPa", t.maxQKPa))
                TSRRow(k: "Accel", v: String(format: "%.2f g", t.accelG))
                TSRRow(k: "Prop B / S2", v: String(format: "%.0f / %.0f t", t.boosterPropT, t.upperPropT))
                if t.orbit { Text("ORBIT ACHIEVED").font(.system(size: 8, weight: .bold)).foregroundColor(.green) }
                ForEach(t.payloadFlags, id: \.self) { f in
                    Text(f.replacingOccurrences(of: "_", with: " ")).font(.system(size: 7, weight: .bold)).foregroundColor(.orange)
                }
            }
            .frame(width: 150)
        }
    }
}

/// Bottom webcast strip for TSR.
struct TSRHUD: View {
    @ObservedObject var ui: GameUIModel
    var body: some View {
        let t = ui.tsr
        ZStack(alignment: .bottom) {
            LinearGradient(colors: [Color.black.opacity(0), Color.black.opacity(0.55), Color.black.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                .frame(height: 70)
                .allowsHitTesting(false)
            HStack(alignment: .bottom, spacing: 18) {
                VStack(alignment: .leading, spacing: 1) {
                    TinyLabel(text: "Stage \(t.stage) · speed")
                    Text(String(format: "%.0f", t.speed * 3.6)).font(.system(size: 15, weight: .semibold)).monospacedDigit().foregroundColor(.white)
                    TinyLabel(text: "km/h")
                }
                VStack(alignment: .leading, spacing: 1) {
                    TinyLabel(text: "Altitude")
                    Text(String(format: "%.1f", t.altitudeKm)).font(.system(size: 15, weight: .semibold)).monospacedDigit().foregroundColor(.white)
                    TinyLabel(text: "km")
                }
                Spacer(minLength: 8)
                VStack(spacing: 1) {
                    Text(t.clock).font(.system(size: 16, weight: .semibold)).monospacedDigit().foregroundColor(.white)
                    TinyLabel(text: "TSR — LAUNCH TO ORBIT · " + t.phase)
                }
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 22)
            .padding(.bottom, 10)
            .allowsHitTesting(false)
        }
    }
}
