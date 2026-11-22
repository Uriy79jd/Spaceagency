import SwiftUI

// Title screen shown on a fresh launch (Ren 2026-11-22 03:04): BUILDER opens the hangar, LAUNCH opens the world at a
// launch site. Sites and vehicles are data, so a site / vehicle picker only needs more entries in these lists: with a
// single choice LAUNCH goes straight in, with several it shows the picker step below.

/// A place the player can launch from.
struct LaunchSite: Identifiable, Equatable {
    let id: String
    let name: String
    let detail: String
    static let tsrPad = LaunchSite(id: "tsr", name: "Texas · TSR launch pad", detail: "Gulf coast, orbital pad")
    static let all: [LaunchSite] = [.tsrPad]
}

/// A vehicle the player can launch (preset now; player-built designs from the builder later).
struct VehicleChoice: Identifiable, Equatable {
    let id: String
    let name: String
    let detail: String
    let siteIDs: [String]                 // sites this vehicle can fly from
    static let tsr = VehicleChoice(id: "tsr", name: "TSR · The Stainless Rocket", detail: "Two stages, 9 + 1 Raptor 3", siteIDs: ["tsr"])
    static let all: [VehicleChoice] = [.tsr]
}

struct MainMenuView: View {
    @ObservedObject var ui: GameUIModel
    let engine: GameEngine
    @State private var picking = false
    @State private var site: LaunchSite = LaunchSite.all[0]
    @State private var vehicle: VehicleChoice = VehicleChoice.all[0]

    var body: some View {
        ZStack {
            LinearGradient(colors: [Color.black.opacity(0.35), Color.black.opacity(0.75)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            VStack(spacing: 18) {
                Spacer()
                VStack(spacing: 4) {
                    Text("SPACE AGENCY").font(.system(size: 30, weight: .heavy)).tracking(6).foregroundColor(.white)
                    Text("Build it. Light it. Fly it.").font(.system(size: 11, weight: .medium)).tracking(1.2)
                        .foregroundColor(.white.opacity(0.6))
                }
                if picking {
                    picker
                } else {
                    HStack(spacing: 14) {
                        menuButton("BUILDER", "Hangar · build and test vehicles") { engine.openBuilder() }
                        menuButton("LAUNCH", "Go to the pad", filled: true) {
                            if LaunchSite.all.count > 1 || VehicleChoice.all.count > 1 { picking = true }
                            else { engine.openLaunch(site: site, vehicle: vehicle) }
                        }
                    }
                }
                Spacer()
            }
            .padding(24)
        }
    }

    private func menuButton(_ title: String, _ sub: String, filled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Text(title).font(.system(size: 15, weight: .bold)).tracking(2.5)
                Text(sub).font(.system(size: 8.5, weight: .medium)).opacity(0.7)
            }
            .foregroundColor(filled ? .black : .white)
            .frame(width: 200, height: 64)
            .background(RoundedRectangle(cornerRadius: 14).fill(filled ? Color.white : Color.white.opacity(0.14)))
            .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.white.opacity(0.35), lineWidth: filled ? 0 : 1))
            .contentShape(Rectangle())
        }
    }

    /// Site + vehicle step (only shown once there is more than one of either).
    private var picker: some View {
        VStack(spacing: 10) {
            Text("LAUNCH SITE").font(.system(size: 9, weight: .bold)).tracking(1.5).foregroundColor(.white.opacity(0.6))
            ForEach(LaunchSite.all) { s in
                choiceRow(s.name, s.detail, selected: s == site) { site = s }
            }
            Text("VEHICLE").font(.system(size: 9, weight: .bold)).tracking(1.5).foregroundColor(.white.opacity(0.6))
            ForEach(VehicleChoice.all.filter { $0.siteIDs.contains(site.id) }) { v in
                choiceRow(v.name, v.detail, selected: v == vehicle) { vehicle = v }
            }
            HStack(spacing: 12) {
                menuButton("BACK", "Main menu") { picking = false }
                menuButton("GO", site.name, filled: true) { engine.openLaunch(site: site, vehicle: vehicle) }
            }
        }
    }

    private func choiceRow(_ title: String, _ sub: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 11, weight: .semibold))
                    Text(sub).font(.system(size: 8.5)).opacity(0.65)
                }
                Spacer()
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            }
            .foregroundColor(.white)
            .padding(.horizontal, 12).frame(width: 300, height: 44)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(selected ? 0.2 : 0.08)))
            .contentShape(Rectangle())
        }
    }
}
