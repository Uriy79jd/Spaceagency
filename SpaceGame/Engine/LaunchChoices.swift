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

/// A vehicle the player can launch: the TSR preset, or the craft on the builder floor (when it can fly).
struct VehicleChoice: Identifiable, Equatable {
    let id: String
    let name: String
    let detail: String
    let siteIDs: [String]                 // sites this vehicle can fly from
    static let builderCraftID = "builderCraft"
    static let tsr = VehicleChoice(id: "tsr", name: "TSR · The Stainless Rocket", detail: "Two stages, 9 + 1 Raptor 3", siteIDs: ["tsr"])
    static let all: [VehicleChoice] = [.tsr]

    /// Choices for the launch picker: the preset plus the builder craft (with why it can't fly, if it can't).
    static func available(craft: Craft) -> [VehicleChoice] {
        let st = craft.stats()
        let problem = CraftFlightPlan.problem(craft)
        let detail: String = problem ?? String(format: "%d parts · %.0f t · Δv %.1f km/s", craft.parts.count, st.totalMass / 1000, st.totalDeltaV / 1000)
        let mine = VehicleChoice(id: builderCraftID, name: craft.name + " · your design", detail: detail, siteIDs: problem == nil ? ["tsr"] : [])
        return [.tsr, mine]
    }
}

