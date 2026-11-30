import SwiftUI

/// Editor-only part categories. These map directly to the procedural part families already
/// present in PartLibrary, while keeping the builder UI independent from the flight sim.
enum BuilderPartType: String, CaseIterable, Identifiable {
    case tank = "TANK"
    case rcs = "RCS"
    case engine = "ENGINE"
    case aft = "AFT"
    case interstage = "INTERSTAGE"
    case fairing = "FAIRING"
    case payload = "PAYLOAD"

    var id: String { rawValue }
    var subtitle: String {
        switch self {
        case .tank: return "LOX / CH4 barrel"
        case .rcs: return "Cold-gas quad"
        case .engine: return "Raptor mount"
        case .aft: return "Aft section"
        case .interstage: return "Stage coupler"
        case .fairing: return "Payload shell"
        case .payload: return "Payload adapter"
        }
    }
    var tint: Color {
        switch self {
        case .tank: return Color(red: 0.36, green: 0.64, blue: 0.78)
        case .rcs: return Color(red: 0.95, green: 0.68, blue: 0.30)
        case .engine: return Color(red: 0.88, green: 0.40, blue: 0.28)
        case .aft: return Color(red: 0.48, green: 0.52, blue: 0.58)
        case .interstage: return Color(red: 0.63, green: 0.67, blue: 0.72)
        case .fairing: return Color(red: 0.52, green: 0.76, blue: 0.68)
        case .payload: return Color(red: 0.76, green: 0.56, blue: 0.86)
        }
    }
    var height: Double {
        switch self {
        case .tank: return 7.0
        case .rcs: return 1.1
        case .engine: return 3.2
        case .aft: return 2.2
        case .interstage: return 2.0
        case .fairing: return 5.0
        case .payload: return 2.8
        }
    }
}

struct BuilderPart: Identifiable, Equatable {
    let id: UUID
    var type: BuilderPartType
    var x: Double
    var y: Double
    var rotation: Double = 0

    init(type: BuilderPartType, x: Double, y: Double) {
        self.id = UUID()
        self.type = type
        self.x = x
        self.y = y
    }
}

final class RocketBuilderModel: ObservableObject {
    @Published var parts: [BuilderPart] = [
        BuilderPart(type: .engine, x: 0, y: 0),
        BuilderPart(type: .aft, x: 0, y: 3.3),
        BuilderPart(type: .tank, x: 0, y: 5.7)
    ]
    @Published var selectedType: BuilderPartType = .tank
    @Published var snapEnabled = true
    @Published var gridSize = 0.5
    @Published var showGrid = true
    @Published var selectedPartID: UUID?
    @Published var weldPulse = false

    var rocketHeight: Double {
        max(10, parts.map { $0.y + $0.type.height }.max() ?? 10)
    }
    var hangarHeight: Double { max(rocketHeight + 8, 20) }
    var massEstimate: Double {
        parts.reduce(0) { total, part in
            total + [BuilderPartType.tank: 18_000, .rcs: 56, .engine: 1_600, .aft: 1_200,
                     .interstage: 1_100, .fairing: 800, .payload: 500][part.type, default: 500]
        }
    }

    func add(at point: CGPoint, in size: CGSize) {
        let centerX = size.width * 0.5
        let scale = max(4, min(12, size.height / CGFloat(hangarHeight)))
        let rawX = Double((point.x - centerX) / scale)
        let rawY = max(0, Double(size.height - point.y) / scale)
        let x = snap(rawX)
        let y = snap(max(0, rawY - selectedType.height * 0.5))
        parts.append(BuilderPart(type: selectedType, x: x, y: y))
        selectedPartID = parts.last?.id
        withAnimation(.easeOut(duration: 0.18)) { weldPulse.toggle() }
    }

    func removeSelected() {
        guard let selectedPartID else { return }
        parts.removeAll { $0.id == selectedPartID }
        self.selectedPartID = nil
    }

    func clear() {
        parts = []
        selectedPartID = nil
    }

    func snap(_ value: Double) -> Double {
        guard snapEnabled else { return value }
        return (value / gridSize).rounded() * gridSize
    }
}

struct RocketBuilderView: View {
    @ObservedObject var model: RocketBuilderModel
    @State private var showParts = true

    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 10) {
                if showParts { palette.frame(width: 154) }
                blueprint(size: CGSize(width: max(240, geo.size.width - (showParts ? 334 : 170)), height: geo.size.height - 112))
                controls.frame(width: 154)
            }
            .padding(.leading, showParts ? 10 : 52)
            .padding(.trailing, 10)
            .padding(.top, 92)
            .padding(.bottom, 76)
        }
        .animation(.easeInOut(duration: 0.18), value: showParts)
    }

    private var palette: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    TinyLabel(text: "PARTS PALETTE")
                    Spacer()
                    Button { showParts = false } label: {
                        Image(systemName: "chevron.left").font(.system(size: 9, weight: .bold)).foregroundColor(.white.opacity(0.65))
                            .frame(width: 28, height: 28)
                    }
                }
                Text("Select a part, then tap inside the bay to mount it.")
                    .font(.system(size: 8)).foregroundColor(.white.opacity(0.54)).fixedSize(horizontal: false, vertical: true)
                ForEach(BuilderPartType.allCases) { type in
                    Button { model.selectedType = type } label: {
                        HStack(spacing: 7) {
                            RoundedRectangle(cornerRadius: 3).fill(type.tint).frame(width: 7, height: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(type.rawValue).font(.system(size: 8.5, weight: .semibold)).tracking(0.6)
                                Text(type.subtitle).font(.system(size: 7)).foregroundColor(.white.opacity(0.5)).lineLimit(1)
                            }
                            Spacer()
                            if model.selectedType == type { Image(systemName: "circle.fill").font(.system(size: 6)).foregroundColor(.white) }
                        }
                        .foregroundColor(.white)
                        .padding(.horizontal, 7).frame(height: 34)
                        .background(RoundedRectangle(cornerRadius: 7).fill(type == model.selectedType ? type.tint.opacity(0.27) : Color.white.opacity(0.06)))
                        .overlay(RoundedRectangle(cornerRadius: 7).stroke(type == model.selectedType ? type.tint.opacity(0.85) : .clear, lineWidth: 1))
                    }
                }
            }
        }
    }

    private func blueprint(size: CGSize) -> some View {
        GlassPanel {
            VStack(spacing: 5) {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text("HANGAR BAY 01 · VEHICLE BUILDER").font(.system(size: 9, weight: .semibold)).tracking(1).foregroundColor(.white)
                        Text("STRUCTURAL EDITOR · LIVE ASSEMBLY PREVIEW").font(.system(size: 7)).tracking(0.7).foregroundColor(.white.opacity(0.45))
                    }
                    if !showParts {
                        Button { showParts = true } label: {
                            Image(systemName: "chevron.right").font(.system(size: 9, weight: .bold)).foregroundColor(.white.opacity(0.7))
                                .frame(width: 28, height: 28)
                        }
                    }
                    Spacer()
                    Text(String(format: "BAY HEIGHT %02.0f M", model.hangarHeight)).font(.system(size: 8, weight: .semibold)).monospacedDigit().foregroundColor(Color(red: 0.56, green: 0.84, blue: 1))
                }
                Canvas { ctx, canvas in
                    let s = canvas
                    let center = CGPoint(x: s.width * 0.5, y: s.height - 16)
                    let scale = max(4, min(12, s.height / CGFloat(model.hangarHeight)))
                    if model.showGrid {
                        let lineStep = CGFloat(model.gridSize) * scale
                        var grid = Path()
                        var x = center.x - 10 * scale
                        while x < center.x + 10 * scale { grid.move(to: CGPoint(x: x, y: 0)); grid.addLine(to: CGPoint(x: x, y: s.height)); x += lineStep }
                        var y: CGFloat = center.y
                        while y > 0 { grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: s.width, y: y)); y -= lineStep }
                        ctx.stroke(grid, with: .color(Color.white.opacity(0.07)), lineWidth: 0.5)
                    }
                    var frame = Path()
                    frame.move(to: CGPoint(x: center.x - 10 * scale, y: s.height)); frame.addLine(to: CGPoint(x: center.x - 10 * scale, y: 0))
                    frame.move(to: CGPoint(x: center.x + 10 * scale, y: s.height)); frame.addLine(to: CGPoint(x: center.x + 10 * scale, y: 0))
                    ctx.stroke(frame, with: .color(Color.white.opacity(0.22)), lineWidth: 1)
                    for part in model.parts {
                        let p = CGPoint(x: center.x + CGFloat(part.x) * scale, y: center.y - CGFloat(part.y + part.type.height) * scale)
                        let w = CGFloat(part.type == .rcs ? 1.9 : (part.type == .payload ? 2.6 : 6.4)) * scale
                        let h = CGFloat(part.type.height) * scale
                        draw(part: part, at: p, width: w, height: h, in: &ctx, scale: scale)
                    }
                    if model.parts.isEmpty {
                        ctx.draw(Text("TAP TO MOUNT A PART").font(.system(size: 10, weight: .semibold)).foregroundColor(.white.opacity(0.45)), at: CGPoint(x: s.width / 2, y: s.height / 2))
                    }
                }
                .background(Color.black.opacity(0.26))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { value in model.add(at: value.location, in: size) })
                HStack(spacing: 10) {
                    Circle().fill(model.selectedType.tint).frame(width: 7, height: 7)
                    Text("READY TO MOUNT · \(model.selectedType.rawValue)").font(.system(size: 8, weight: .semibold)).tracking(0.6).foregroundColor(.white.opacity(0.7))
                    Spacer()
                    Text(model.snapEnabled ? "GRID \(String(format: "%.1f", model.gridSize)) M" : "FREE PLACEMENT").font(.system(size: 8, weight: .semibold)).monospacedDigit().foregroundColor(.white.opacity(0.55))
                }
            }
        }
    }

    private func draw(part: BuilderPart, at p: CGPoint, width: CGFloat, height: CGFloat, in ctx: inout GraphicsContext, scale: CGFloat) {
        let rect = CGRect(x: p.x - width / 2, y: p.y, width: width, height: height)
        let fill = part.type.tint.opacity(model.selectedPartID == part.id ? 0.62 : 0.36)
        ctx.fill(Path(roundedRect: rect, cornerRadius: min(8, width * 0.18)), with: .color(fill))
        ctx.stroke(Path(roundedRect: rect, cornerRadius: min(8, width * 0.18)), with: .color(part.type.tint.opacity(0.9)), lineWidth: model.selectedPartID == part.id ? 1.7 : 0.9)
        // Weld bead / clamp rings make snapped joints read as welded rather than floating.
        if part.type != .payload {
            for ringY in stride(from: p.y + 3, to: p.y + height, by: max(10, 1.8 * scale)) {
                var ring = Path(); ring.move(to: CGPoint(x: rect.minX - 2, y: ringY)); ring.addLine(to: CGPoint(x: rect.maxX + 2, y: ringY))
                ctx.stroke(ring, with: .color(Color.white.opacity(0.38)), lineWidth: max(0.6, scale * 0.08))
            }
        }
        ctx.draw(Text(part.type.rawValue).font(.system(size: max(6, min(9, scale * 0.6)), weight: .bold)).foregroundColor(.white.opacity(0.9)), at: CGPoint(x: p.x, y: p.y + height / 2))
    }

    private var controls: some View {
        GlassPanel {
            VStack(alignment: .leading, spacing: 8) {
                TinyLabel(text: "PLACEMENT")
                Toggle(isOn: $model.snapEnabled) { Text("SNAP TO GRID").font(.system(size: 8.5, weight: .semibold)).tracking(0.5).foregroundColor(.white) }
                    .tint(Color(red: 0.35, green: 0.72, blue: 1)).controlSize(.mini)
                Toggle(isOn: $model.showGrid) { Text("SHOW GRID").font(.system(size: 8.5, weight: .semibold)).tracking(0.5).foregroundColor(.white) }
                    .tint(Color(red: 0.35, green: 0.72, blue: 1)).controlSize(.mini)
                if model.snapEnabled {
                    Text("GRID SPACING").font(.system(size: 7, weight: .bold)).tracking(0.7).foregroundColor(.white.opacity(0.45))
                    Picker("Grid", selection: $model.gridSize) {
                        Text("0.25 m").tag(0.25)
                        Text("0.50 m").tag(0.5)
                        Text("1.00 m").tag(1.0)
                    }
                    .pickerStyle(.segmented).controlSize(.mini)
                }
                Divider().overlay(Color.white.opacity(0.15))
                metric("ROCKET HEIGHT", String(format: "%.1f m", model.rocketHeight))
                metric("HANGAR CLEARANCE", String(format: "%.1f m", model.hangarHeight - model.rocketHeight))
                metric("DRY MASS EST.", String(format: "%.1f t", model.massEstimate / 1000))
                metric("PARTS", "\(model.parts.count)")
                Spacer(minLength: 2)
                Button("REMOVE SELECTED") { model.removeSelected() }.buttonStyle(HUDButtonStyle(destructive: true)).disabled(model.selectedPartID == nil)
                Button("CLEAR ASSEMBLY") { model.clear() }.buttonStyle(HUDButtonStyle())
                Text("Snap mode aligns parts to the bay grid. Free mode keeps the exact drop point, while the grid remains a visual alignment aid.")
                    .font(.system(size: 7.5)).foregroundColor(.white.opacity(0.48)).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func metric(_ title: String, _ value: String) -> some View {
        HStack { Text(title).font(.system(size: 7, weight: .semibold)).tracking(0.4).foregroundColor(.white.opacity(0.46)); Spacer(); Text(value).font(.system(size: 9, weight: .medium)).monospacedDigit().foregroundColor(.white) }
    }
}
