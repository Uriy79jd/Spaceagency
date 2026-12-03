import SwiftUI

// Orbit + maneuver panel (physics round, orbital mechanics): the Juno-style dark card with the osculating elements of
// the vehicle (Ap / Pe with times, inclination, e, a, period, node / periapsis / true anomaly, orbital / circular /
// escape speed), the next SOI change, stage Δv, and the maneuver planner (circularize at Ap / Pe, transfer to a
// target altitude, plane change, Moon transfer and course correction) with the planned node's Δv, burn time and
// countdown, Execute / Cancel. Composed only from UI/Theme components (Card, CardTitle, PropSection, PropRow,
// PropStepper, SoftButton, GlowButton); values from GameUIModel.tsr.orbitInfo (GameEngine+Orbit).

struct OrbitPanel: View {
    @ObservedObject var ui: GameUIModel
    let engine: GameEngine
    var close: (() -> Void)? = nil
    @Environment(\.uiScale) private var s
    @State private var transferKm: Double = 400
    @State private var inclinationDeg: Double = 30
    @State private var periseleneKm: Double = 300

    private var o: OrbitReadout { ui.tsr.orbitInfo }

    var body: some View {
        Card(padding: 8) {
            VStack(alignment: .leading, spacing: 5 * s) {
                HStack(spacing: 4 * s) {
                    CardTitle(text: "Orbit · " + o.body)
                    Spacer(minLength: 2)
                    if o.impacts {
                        Text("IMPACT").font(Theme.label(7 * s)).tracking(0.8).foregroundColor(Theme.onAccent)
                            .padding(.horizontal, 5 * s).frame(height: 14 * s)
                            .background(RoundedRectangle(cornerRadius: 3 * s).fill(Theme.danger))
                    } else if o.shape == "hyperbolic" || o.shape == "parabolic" {
                        Text("ESCAPE").font(Theme.label(7 * s)).tracking(0.8).foregroundColor(Theme.onAccent)
                            .padding(.horizontal, 5 * s).frame(height: 14 * s)
                            .background(RoundedRectangle(cornerRadius: 3 * s).fill(Theme.warn))
                    }
                    if let c = close { SmallIconButton(symbol: "xmark", action: c).frame(height: 22 * s) }
                }
                apsides
                PropSection("Elements", open: false) {
                    PropRow(k: "Inclination", v: String(format: "%.3f°", o.inclinationDeg))
                    PropRow(k: "Eccentricity", v: String(format: "%.5f", o.eccentricity))
                    PropRow(k: "Semi-major axis", v: o.semiMajorKm.map { OrbitPanel.km($0) } ?? "∞")
                    PropRow(k: "Period", v: o.period.map { FlightSim.duration($0) } ?? "—")
                    PropRow(k: "Asc. node", v: String(format: "%.2f°", o.lanDeg))
                    PropRow(k: "Arg. of periapsis", v: String(format: "%.2f°", o.argPeDeg))
                    PropRow(k: "True anomaly", v: String(format: "%.2f°", o.trueAnomalyDeg))
                }
                PropSection("Speed", open: false) {
                    PropRow(k: "Orbital", v: String(format: "%.1f m/s", o.speed), tint: Theme.accent)
                    PropRow(k: "Circular here", v: String(format: "%.1f m/s", o.circularSpeed))
                    PropRow(k: "Escape here", v: String(format: "%.1f m/s", o.escapeSpeed))
                    PropRow(k: "Stage Δv", v: String(format: "%.0f m/s", o.stageDeltaV), tint: Theme.good)
                }
                if let enc = o.encounter {
                    Text(enc).font(Theme.number(7.5 * s)).foregroundColor(enc.contains("IMPACT") ? Theme.danger : Theme.good)
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }
                Rectangle().fill(Theme.divider).frame(height: 1)
                if let n = o.node { nodeCard(n) } else { planner }
                if let m = o.lastMessage {
                    Text(m).font(Theme.body(6.8 * s)).foregroundColor(Theme.inkSoft).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(width: 176 * s, alignment: .leading)
        }
    }

    /// Ap / Pe with their countdowns: the two numbers a player watches.
    private var apsides: some View {
        HStack(spacing: 0) {
            apsis("Apoapsis", o.apKm, o.timeToAp, Theme.accent)
            Rectangle().fill(Theme.divider).frame(width: 1, height: 26 * s)
            apsis("Periapsis", o.peKm, o.timeToPe, (o.peKm ?? 0) < 0 ? Theme.danger : Theme.good)
        }
    }

    private func apsis(_ k: String, _ km: Double?, _ t: Double?, _ tint: Color) -> some View {
        VStack(spacing: 1 * s) {
            Text(k.uppercased()).font(Theme.label(5.8 * s)).tracking(0.9).foregroundColor(Theme.inkSoft)
            Text(km.map { OrbitPanel.km($0) } ?? "—").font(Theme.number(10 * s)).monospacedDigit().foregroundColor(tint)
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(t.map { "in " + FlightSim.duration($0) } ?? " ").font(Theme.number(6.5 * s)).foregroundColor(Theme.inkSoft)
        }
        .frame(maxWidth: .infinity)
    }

    /// The planner: one tap plans a node; nothing burns until Execute.
    private var planner: some View {
        VStack(alignment: .leading, spacing: 3 * s) {
            SectionLabel(text: o.canPlan ? "Plan a maneuver" : "Maneuvers: reach space first")
            HStack(spacing: 4 * s) {
                SoftButton(title: "Circ. Ap", symbol: "arrow.up.circle") { engine.tsrPlanManeuver(.circularize(.apoapsis)) }
                SoftButton(title: "Circ. Pe", symbol: "arrow.down.circle") { engine.tsrPlanManeuver(.circularize(.periapsis)) }
            }
            PropStepper(title: "Transfer to", value: String(format: "%.0f km", transferKm)) { d in
                transferKm = max(150, min(transferKm + Double(d) * (transferKm >= 1000 ? 250 : 25), 36_000))
            }
            SoftButton(title: "Hohmann transfer", symbol: "arrow.triangle.swap") {
                engine.tsrPlanManeuver(.orbitChange(apoapsisAlt: transferKm * 1000, periapsisAlt: transferKm * 1000))
            }
            PropStepper(title: "Inclination", value: String(format: "%.1f°", inclinationDeg)) { d in
                inclinationDeg = max(0, min(inclinationDeg + Double(d) * 0.5, 180))
            }
            HStack(spacing: 4 * s) {
                SoftButton(title: "Plane", symbol: "rotate.3d") { engine.tsrPlanManeuver(.planeChange(inclinationDeg: inclinationDeg, circularize: false)) }
                SoftButton(title: "+ Circ.", symbol: "circle.dashed") { engine.tsrPlanManeuver(.planeChange(inclinationDeg: inclinationDeg, circularize: true)) }
            }
            if o.body == "Earth" {
                PropStepper(title: "Periselene", value: String(format: "%.0f km", periseleneKm)) { d in
                    periseleneKm = max(50, min(periseleneKm + Double(d) * 50, 20_000))
                }
                HStack(spacing: 4 * s) {
                    SoftButton(title: "To the Moon", symbol: "moon") { engine.tsrPlanManeuver(.moonTransfer(periseleneAlt: periseleneKm * 1000)) }
                    SoftButton(title: "Correct", symbol: "scope") { engine.tsrPlanManeuver(.moonCorrection(periseleneAlt: periseleneKm * 1000)) }
                }
                SoftButton(title: "Match Moon plane", symbol: "circle.grid.cross") { engine.tsrPlanManeuver(.matchMoonPlane) }
            }
        }
        .opacity(o.canPlan ? 1 : Theme.dimmed)
        .disabled(!o.canPlan)
    }

    /// The planned node: Δv (split), burn time, countdown, Execute / Cancel; while burning, the Δv still to go.
    private func nodeCard(_ n: NodeReadout) -> some View {
        VStack(alignment: .leading, spacing: 3 * s) {
            HStack(spacing: 4 * s) {
                SectionLabel(text: n.title)
                Spacer(minLength: 2)
                Text(n.burning ? "BURNING" : (n.timeToIgnition > 0 ? "T− " + FlightSim.duration(n.timeToIgnition) : "NOW"))
                    .font(Theme.number(8 * s)).foregroundColor(n.burning ? Theme.warn : Theme.accent)
            }
            PropRow(k: n.burning ? "Δv left" : "Δv", v: String(format: "%.1f m/s", n.burning ? n.remaining : n.deltaV),
                    tint: n.short ? Theme.danger : Theme.ink)
            if n.totalDeltaV > n.deltaV + 0.5 { PropRow(k: "Δv total (2 burns)", v: String(format: "%.1f m/s", n.totalDeltaV)) }
            PropRow(k: "Pro / Nrm / Rad", v: String(format: "%.0f / %.0f / %.0f", n.prograde, n.normal, n.radial))
            PropRow(k: "Burn time", v: String(format: "%.1f s", n.burnTime))
            if n.short { PropRow(k: "Stage Δv", v: String(format: "%.0f m/s · short", o.stageDeltaV), tint: Theme.danger) }
            if !n.note.isEmpty {
                Text(n.note).font(Theme.body(6.8 * s)).foregroundColor(Theme.inkSoft).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 4 * s) {
                if !n.armed {
                    GlowButton(title: "Execute", symbol: "play.fill", height: 30) { engine.tsrExecuteManeuver() }
                }
                SoftButton(title: "Cancel", symbol: "xmark", tint: Theme.inkSoft) { engine.tsrCancelManeuver() }
            }
        }
    }

    /// "412.3 km", "12345 km", "384.4 Mm" (megametres) for the far ones.
    static func km(_ v: Double) -> String {
        if abs(v) >= 100_000 { return String(format: "%.1f Mm", v / 1000) }
        if abs(v) >= 10_000 { return String(format: "%.0f km", v) }
        return String(format: "%.1f km", v)
    }
}
