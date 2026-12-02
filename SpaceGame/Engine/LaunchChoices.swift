import Foundation

// Launch sites and vehicles the menu offers (data only, no UI: the engine routes on them).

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

