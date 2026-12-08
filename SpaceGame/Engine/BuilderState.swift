// BuilderState.swift — value types the Builder reports out: render side (CraftDraw, BayState, WeldFX) and the UI
// snapshot (BuilderHandle, BuilderGizmo, BuilderNodeMarker, BuilderUIState, BuilderActionRow / ActionPart,
// BuilderStageRow) that GameEngine+Builder pushes into GameUIModel.
// Depends on: CraftPart / CraftFlightPlan (Physics/), MathUtil.
// Moved verbatim from Builder.swift (organize pass); no behaviour change. Foundation + simd only.

import Foundation
import simd

/// One builder part to draw this frame (camera-relative model matrix).
struct CraftDraw {
    var part: CraftPart
    var half: Int = 0                 // fairing halves in flight (CraftMesh.build half)
    var model: float4x4
    var pulse: Float = 0              // > 0: builder tap pulse (DrawUniforms.params.w = 2 + pulse)
    var ghost = false                 // being dragged and not attached (blue see-through)
    var snapped = false               // being dragged onto a valid attach point
    var glow = SIMD2<Float>(293, 0)   // engines: wall temperature, combustion
    var frost: Float = 0              // legacy (unused by the shader since the frost round): frost amount
    var frostDraw: FrostDraw? = nil   // cryo tanks in flight: per-tank liquid levels / frost lines (GameEngine+Frost)
    var xray: Float = 0               // builder tanks: x-ray fade 0…1 (> 0: drawn in the see-through pass, Renderer)
}

/// Mega Bay draw state (renderer).
struct BayState {
    var origin: DVec3                 // world, floor at the mount centre
    var height: Float                 // current (animated) wall height
    var cutaway: Bool                 // builder camera: hide the outer cladding / roof so the near walls see-through
}

/// Weld / snap flash where two parts were just joined.
struct WeldFX {
    var center: DVec3                 // world, on the axis at the seam
    var axis: DVec3
    var radius: Double
    var age: Double = 0
    static let life = 0.45
}

/// A drag handle drawn over the selected part (screen points).
struct BuilderHandle: Equatable, Identifiable {
    var id: String                    // "height", "diameter"
    var x: Double
    var y: Double
}

/// Where the selection gizmo cluster sits (screen points): the selected part's centre and on-screen half height.
struct BuilderGizmo: Equatable {
    var x: Double
    var y: Double
    var halfH: Double
}

/// An attach point shown while dragging a part (screen points); `on` = the dragged part snaps here.
struct BuilderNodeMarker: Equatable, Identifiable {
    var id: String
    var x: Double
    var y: Double
    var on: Bool
}

/// Builder state for the SwiftUI layer (pushed when something changes).
struct BuilderUIState: Equatable {
    var selected: CraftPart? = nil
    var selectedName = ""
    var selectedMass: Double = 0
    var selectedProp: Double = 0
    var selectedThrustSL: Double = 0
    var selectedThrustVac: Double = 0
    var selectedIspSL: Double = 0
    var selectedIspVac: Double = 0
    var selectedStage = 0
    var symmetryCount = 1
    var gridSnap = true
    var partCount = 0
    var totalMassT: Double = 0
    var heightM: Double = 0
    var deltaV: Double = 0
    var liftoffTWR: Double = 0
    var stages: [BuilderStageRow] = []
    var launchProblem: String? = nil
    var craftName = "Untitled"
    var unsaved = false
    var hasSaveFile = false
    var canUndo = false
    var canRedo = false
    var dragging = false
    var dragSnapped = false
    var actions: [BuilderActionRow] = []
    var selectedActions: [Int] = []        // action ids the selected part belongs to
    var selectedActionable = false
    var selectionCount = 0                 // inspector part + multi-selected parts
    var multiSelect = false
    var toast: String? = nil
    var attachCount = 0               // bumps on every attach (haptic + click in the UI)
    var preflight: CraftFlightPlan.Preflight? = nil
    /// Camera inside a tank (interior placement unlocked): its name, for the INSIDE TANK chip.
    var insideTank: String? = nil
    /// Selected interior-mountable part: where it sits ("LOX tank", "CH4 tank"; nil = on the outside) and how much
    /// propellant its envelope displaces (kg).
    var interiorSide: String? = nil
    var interiorOnAxis = false
    var interiorDisplacedKg: Double = 0
    /// Selected tank: parts mounted inside it and the propellant they displace (kg).
    var tankInteriorCount = 0
    var tankDisplacedKg: Double = 0
}

struct BuilderActionRow: Equatable, Identifiable {
    var id: Int
    var name: String
    var parts: [BuilderActionPart]
    var count: Int = 0                     // parts in the action (symmetry siblings counted)
}

struct BuilderActionPart: Equatable, Identifiable {
    var id: Int
    var name: String
}

struct BuilderStageRow: Equatable, Identifiable {
    var id: Int
    var engines: Int
    var engineName: String
    var propellant: String
    var massT: Double
    var deltaV: Double
    var twr: Double
    var burn: Double
}
