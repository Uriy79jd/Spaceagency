import SwiftUI
import UIKit
import AudioToolbox

/// Click + rigid haptic when a part welds onto the stack.
enum BuilderFX {
    static func weld() {
        UIImpactFeedbackGenerator(style: .rigid).impactOccurred(intensity: 1)
        AudioServicesPlaySystemSound(1104)
    }
}

private let builderAccent = Color(red: 0.24, green: 0.55, blue: 1.0)

private func propellantColor(_ f: Propellant) -> Color {
    switch f {
    case .methalox: return Color(red: 0.35, green: 0.9, blue: 0.62)
    case .kerolox: return Color(red: 1.0, green: 0.56, blue: 0.22)
    case .hydrolox: return Color(red: 0.62, green: 0.86, blue: 1.0)
    }
}

private func partIcon(_ k: BuilderKind) -> String {
    switch k {
    case .tank: return "cylinder.fill"
    case .engine: return "flame.fill"
    case .nose: return "triangle.fill"
    }
}

/// Glass panel used by every builder card.
struct BuilderGlass: ViewModifier {
    func body(content: Content) -> some View {
        content.background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.black.opacity(0.62))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Color.white.opacity(0.1), lineWidth: 1))
        )
    }
}

/// Maps real metres onto the editor's points. Fits the tallest vehicle, with zoom and pan on top.
struct BuilderEditorMap {
    let scale: CGFloat
    let groundY: CGFloat
    let originX: CGFloat

    init(size: CGSize, height: Float, zoom: CGFloat, pan: CGSize) {
        let room = CGFloat(max(height, 24)) + 6
        scale = max(4, (size.height - 70) / room) * zoom
        groundY = size.height - 40 + pan.height
        originX = size.width / 2 + pan.width
    }

    func rect(_ p: StackPart) -> CGRect {
        CGRect(x: originX + CGFloat(p.x - p.width / 2) * scale,
               y: groundY - CGFloat(p.top) * scale,
               width: CGFloat(p.width) * scale,
               height: CGFloat(p.height) * scale)
    }
}

struct BuilderView: View {
    @ObservedObject var ui: GameUIModel
    let engine: GameEngine
    @StateObject private var model = BuilderModel()

    @State private var showFuel = false
    @State private var toast: String?
    @State private var weldID: UUID?
    @State private var weldAt: Double = -10
    @State private var zoom: CGFloat = 1
    @State private var pan: CGSize = .zero

    // gesture state
    private enum Drag: Equatable { case none, move, resizeTop, resizeLeft, resizeRight, pan }
    @State private var drag: Drag = .none
    @State private var dragPart: StackPart?
    @State private var dragPan: CGSize = .zero
    @State private var wasSnapped = false

    var body: some View {
        ZStack {
            VStack(spacing: 10) {
                topBar
                HStack(alignment: .top, spacing: 12) {
                    editorPanel
                        .frame(width: 330)
                    Spacer(minLength: 0)
                    VStack(spacing: 10) {
                        inspector
                        Spacer(minLength: 0)
                        statsCard
                        tray
                    }
                    .frame(width: 340)
                }
                .frame(maxHeight: .infinity)
            }
            .padding(14)

            if showFuel { fuelSheet }
            if let t = toast { toastView(t) }
        }
        .foregroundStyle(.white)
        .animation(.spring(duration: 0.3), value: showFuel)
        .animation(.spring(duration: 0.3), value: toast)
        .onAppear { engine.setBuilderVehicle(model.parts, propellant: model.propellant) }
        .onChange(of: model.parts) { _, parts in engine.setBuilderVehicle(parts, propellant: model.propellant) }
        .onChange(of: model.propellant) { _, f in engine.setBuilderVehicle(model.parts, propellant: f) }
    }

    // MARK: top bar

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                ui.showBuilder = false
                ui.showMainMenu = true
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .bold))
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Color.white.opacity(0.12)))
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 0) {
                Text("GIGA BAY")
                    .font(.system(size: 15, weight: .heavy, design: .rounded)).tracking(2)
                Text("Vehicle builder · real scale")
                    .font(.system(size: 11, weight: .medium)).foregroundStyle(Color.white.opacity(0.6))
            }

            Spacer()

            modeToggle
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .modifier(BuilderGlass())
    }

    private var modeToggle: some View {
        HStack(spacing: 4) {
            modeButton("GRID", on: model.gridOn) { model.gridOn = true }
            modeButton("FREE", on: !model.gridOn) { model.gridOn = false }
        }
        .padding(4)
        .background(Capsule().fill(Color.white.opacity(0.08)))
    }

    private func modeButton(_ title: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .heavy, design: .rounded)).tracking(1)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(Capsule().fill(on ? builderAccent : Color.clear))
        }
        .buttonStyle(.plain)
    }

    // MARK: editor

    private var editorPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("STACK").font(.system(size: 11, weight: .heavy, design: .rounded)).tracking(1.5)
                Spacer()
                if let w = model.warning {
                    Text(w).font(.system(size: 10, weight: .semibold)).foregroundStyle(Color.orange).lineLimit(1)
                }
            }
            GeometryReader { geo in
                TimelineView(.animation) { tl in
                    Canvas { ctx, size in
                        var c = ctx
                        drawEditor(&c, size: size, now: tl.date.timeIntervalSinceReferenceDate,
                                   map: BuilderEditorMap(size: size, height: model.height, zoom: zoom, pan: pan))
                    }
                }
                .contentShape(Rectangle())
                .gesture(editorDrag(size: geo.size))
            }
            Text("Drag to move · drag the white handles to resize · parts weld on contact")
                .font(.system(size: 10)).foregroundStyle(Color.white.opacity(0.5))
        }
        .padding(12)
        .frame(maxHeight: .infinity)
        .modifier(BuilderGlass())
    }

    private func drawEditor(_ ctx: inout GraphicsContext, size: CGSize, now: Double, map: BuilderEditorMap) {
        // grid: one line per real metre (only when it is wide enough to read)
        if model.gridOn && map.scale >= 5 {
            var g = Path()
            for i in -12...12 {
                let x = map.originX + CGFloat(i) * map.scale
                g.move(to: CGPoint(x: x, y: 0))
                g.addLine(to: CGPoint(x: x, y: size.height))
            }
            var j = 0
            while true {
                let y = map.groundY - CGFloat(j) * map.scale
                if y < 0 { break }
                g.move(to: CGPoint(x: 0, y: y))
                g.addLine(to: CGPoint(x: size.width, y: y))
                j += 1
            }
            ctx.stroke(g, with: .color(Color.white.opacity(0.07)), lineWidth: 0.5)
        }

        // pad
        ctx.fill(Path(CGRect(x: 0, y: map.groundY, width: size.width, height: 3)), with: .color(Color.white.opacity(0.3)))

        let fuel = propellantColor(model.propellant)
        for p in model.parts {
            let r = map.rect(p)
            switch p.kind {
            case .tank, .nose:
                let shape = UnevenRoundedRectangle(topLeadingRadius: p.kind == .nose ? min(r.width / 2, 22) : 4,
                                                   bottomLeadingRadius: 2, bottomTrailingRadius: 2,
                                                   topTrailingRadius: p.kind == .nose ? min(r.width / 2, 22) : 4)
                let grad = GraphicsContext.Shading.linearGradient(
                    Gradient(colors: [Color.white.opacity(0.92), Color.gray.opacity(0.5)]),
                    startPoint: CGPoint(x: r.minX, y: r.midY), endPoint: CGPoint(x: r.maxX, y: r.midY))
                ctx.fill(shape.path(in: r), with: grad)
                if p.kind == .tank {
                    // fuel band shows the vehicle's propellant
                    ctx.fill(Path(CGRect(x: r.minX, y: r.maxY - 7, width: r.width, height: 7)), with: .color(fuel.opacity(0.9)))
                }
            case .engine:
                let body = Path(CGRect(x: r.minX, y: r.minY, width: r.width, height: r.height * 0.45))
                ctx.fill(body, with: .color(Color(white: 0.22)))
                var bell = Path()
                bell.move(to: CGPoint(x: r.minX + r.width * 0.2, y: r.minY + r.height * 0.45))
                bell.addLine(to: CGPoint(x: r.maxX - r.width * 0.2, y: r.minY + r.height * 0.45))
                bell.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
                bell.addLine(to: CGPoint(x: r.minX, y: r.maxY))
                bell.closeSubpath()
                ctx.fill(bell, with: .color(Color(white: 0.42)))
            }

            if p.id == model.selected {
                // blue pulse: the selection halo breathes once every 1.1 s
                let pulse = 0.5 + 0.5 * sin(now * 2 * .pi / 1.1)
                let halo = RoundedRectangle(cornerRadius: 8).path(in: r.insetBy(dx: -5, dy: -5))
                ctx.stroke(halo, with: .color(builderAccent.opacity(0.35 + 0.65 * pulse)), lineWidth: 3)
                ctx.stroke(RoundedRectangle(cornerRadius: 6).path(in: r.insetBy(dx: -1, dy: -1)),
                           with: .color(builderAccent.opacity(0.2 + 0.5 * pulse)), lineWidth: 8)
                if p.kind != .engine {
                    for pt in handlePoints(r) {
                        let dot = Path(ellipseIn: CGRect(x: pt.x - 7, y: pt.y - 7, width: 14, height: 14))
                        ctx.fill(dot, with: .color(.white))
                        ctx.stroke(dot, with: .color(builderAccent), lineWidth: 2)
                    }
                }
                let label = String(format: "Ø%.0f × %.0f m", p.width, p.height)
                ctx.draw(Text(label).font(.system(size: 11, weight: .bold, design: .rounded)).foregroundStyle(.white),
                         at: CGPoint(x: r.maxX + 10, y: r.midY), anchor: .leading)
            }

            if p.id == weldID {
                // weld flash on the joint for 0.9 s
                let age = now - weldAt
                if age < 0.9 {
                    let a = CGFloat(1 - age / 0.9)
                    var seam = Path()
                    seam.move(to: CGPoint(x: r.minX - 4, y: r.minY))
                    seam.addLine(to: CGPoint(x: r.maxX + 4, y: r.minY))
                    seam.move(to: CGPoint(x: r.minX - 4, y: r.maxY))
                    seam.addLine(to: CGPoint(x: r.maxX + 4, y: r.maxY))
                    ctx.stroke(seam, with: .color(Color.orange.opacity(Double(a) * 0.8)), lineWidth: 10)
                    ctx.stroke(seam, with: .color(Color.white.opacity(Double(a))), lineWidth: 3)
                }
            }
        }
    }

    private func handlePoints(_ r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.minX, y: r.midY), CGPoint(x: r.maxX, y: r.midY)]
    }

    private func hitPart(_ p: CGPoint, map: BuilderEditorMap) -> StackPart? {
        model.parts.reversed().first { map.rect($0).insetBy(dx: -4, dy: -4).contains(p) }
    }

    private func editorDrag(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { v in
                let map = BuilderEditorMap(size: size, height: model.height, zoom: zoom, pan: pan)
                if drag == .none { beginDrag(at: v.startLocation, map: map) }
                updateDrag(v.translation, map: map)
            }
            .onEnded { v in
                if hypot(v.translation.width, v.translation.height) < 6 {
                    let map = BuilderEditorMap(size: size, height: model.height, zoom: zoom, pan: pan)
                    model.selected = hitPart(v.startLocation, map: map)?.id
                }
                drag = .none
                dragPart = nil
                wasSnapped = false
            }
    }

    private func beginDrag(at p: CGPoint, map: BuilderEditorMap) {
        if let sel = model.part(model.selected), sel.kind != .engine {
            let r = map.rect(sel)
            let handles: [(Drag, CGPoint)] = [
                (.resizeTop, CGPoint(x: r.midX, y: r.minY)),
                (.resizeLeft, CGPoint(x: r.minX, y: r.midY)),
                (.resizeRight, CGPoint(x: r.maxX, y: r.midY))
            ]
            if let h = handles.first(where: { hypot($0.1.x - p.x, $0.1.y - p.y) < 24 }) {
                drag = h.0
                dragPart = sel
                return
            }
        }
        if let hit = hitPart(p, map: map) {
            model.selected = hit.id
            drag = .move
            dragPart = hit
            wasSnapped = false
        } else {
            drag = .pan
            dragPan = pan
        }
    }

    private func updateDrag(_ t: CGSize, map: BuilderEditorMap) {
        switch drag {
        case .none:
            break
        case .pan:
            pan = CGSize(width: dragPan.width + t.width, height: dragPan.height + t.height)
        case .move:
            guard let s = dragPart else { return }
            let dx = Float(t.width / map.scale)
            let dy = Float(t.height / map.scale)
            let snapped = model.move(s.id, toX: s.x + dx, bottom: s.bottom - dy)
            if snapped && !wasSnapped { weld(s.id) }
            wasSnapped = snapped
        case .resizeTop:
            guard let s = dragPart else { return }
            model.resizeHeight(s.id, to: s.height - Float(t.height / map.scale))
        case .resizeLeft:
            guard let s = dragPart else { return }
            model.resizeWidth(s.id, to: s.width - 2 * Float(t.width / map.scale))
        case .resizeRight:
            guard let s = dragPart else { return }
            model.resizeWidth(s.id, to: s.width + 2 * Float(t.width / map.scale))
        }
    }

    private func weld(_ id: UUID) {
        BuilderFX.weld()
        weldID = id
        weldAt = Date().timeIntervalSinceReferenceDate
        showToast("WELDED")
    }

    private func showToast(_ text: String) {
        toast = text
        Task {
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            await MainActor.run { toast = nil }
        }
    }

    // MARK: inspector

    private var inspector: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let p = model.part(model.selected) {
                HStack(spacing: 8) {
                    Image(systemName: partIcon(p.kind)).foregroundStyle(builderAccent)
                    Text(p.name).font(.system(size: 16, weight: .bold, design: .rounded))
                    Spacer()
                    Button {
                        model.remove(p.id)
                    } label: {
                        Text("DELETE")
                            .font(.system(size: 10, weight: .heavy, design: .rounded)).tracking(1)
                            .padding(.horizontal, 10).padding(.vertical, 6)
                            .background(Capsule().fill(Color.red.opacity(0.25)))
                    }
                    .buttonStyle(.plain)
                }
                if p.kind == .engine {
                    Text("Thrust \(String(format: "%.3f", p.engineThrustN / 1e6)) MN (sea level) · \(Int(p.engineMassKg)) kg")
                        .font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.7))
                } else {
                    stepperRow("Length", value: String(format: "%.0f m", p.height),
                               minus: { model.resizeHeight(p.id, to: p.height - 1) },
                               plus: { model.resizeHeight(p.id, to: p.height + 1) })
                    stepperRow("Diameter", value: String(format: "%.0f m", p.width),
                               minus: { model.resizeWidth(p.id, to: p.width - 1) },
                               plus: { model.resizeWidth(p.id, to: p.width + 1) })
                }
                fuelRow
            } else {
                Text("Nothing selected")
                    .font(.system(size: 15, weight: .bold, design: .rounded))
                Text("Tap a part to select it. Its blue halo pulses while selected. Add parts from the tray below.")
                    .font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.65))
                fuelRow
            }
        }
        .padding(14)
        .modifier(BuilderGlass())
    }

    private func stepperRow(_ title: String, value: String, minus: @escaping () -> Void, plus: @escaping () -> Void) -> some View {
        HStack {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.white.opacity(0.7))
            Spacer()
            roundButton("minus", minus)
            Text(value)
                .font(.system(size: 15, weight: .heavy, design: .rounded))
                .frame(width: 70)
            roundButton("plus", plus)
        }
    }

    private func roundButton(_ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .bold))
                .frame(width: 36, height: 36)
                .background(Circle().fill(Color.white.opacity(0.14)))
        }
        .buttonStyle(.plain)
    }

    private var fuelRow: some View {
        Button {
            showFuel = true
        } label: {
            HStack(spacing: 10) {
                Circle().fill(propellantColor(model.propellant)).frame(width: 12, height: 12)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Fuel · \(model.propellant.title)")
                        .font(.system(size: 13, weight: .bold, design: .rounded))
                    Text(model.hasEngine ? "Set by the engine · every tank follows" : "Add an engine to lock the fuel")
                        .font(.system(size: 10)).foregroundStyle(Color.white.opacity(0.55))
                }
                Spacer()
                Image(systemName: "chevron.right").font(.system(size: 12, weight: .bold)).foregroundStyle(Color.white.opacity(0.5))
            }
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }

    // MARK: stats (real units)

    private var statsCard: some View {
        let s = model.stats
        return VStack(alignment: .leading, spacing: 8) {
            Text("REAL SCALE").font(.system(size: 10, weight: .heavy, design: .rounded)).tracking(1.5)
                .foregroundStyle(Color.white.opacity(0.6))
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                statTile("HEIGHT", String(format: "%.1f m", s.heightM))
                statTile("DIAMETER", String(format: "%.1f m", s.diameterM))
                statTile("MASS", String(format: "%.0f t", (s.dryMassKg + s.propellantKg) / 1000))
                statTile("THRUST", String(format: "%.2f MN", s.thrustN / 1e6))
                statTile("T / W", String(format: "%.2f", s.thrustToWeight))
                statTile("Δv", String(format: "%.1f km/s", s.deltaVms / 1000))
            }
        }
        .padding(14)
        .modifier(BuilderGlass())
    }

    private func statTile(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label).font(.system(size: 9, weight: .heavy, design: .rounded)).tracking(1)
                .foregroundStyle(Color.white.opacity(0.5))
            Text(value).font(.system(size: 14, weight: .heavy, design: .rounded)).minimumScaleFactor(0.6).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color.white.opacity(0.06)))
    }

    // MARK: tray

    private var tray: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("ADD").font(.system(size: 10, weight: .heavy, design: .rounded)).tracking(1.5)
                .foregroundStyle(Color.white.opacity(0.6))
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    trayCard("Tank Ø9", "cylinder.fill", .tank(width: 9, height: 15))
                    trayCard("Tank Ø5", "cylinder", .tank(width: 5, height: 10))
                    trayCard("Nose", "triangle.fill", .nose())
                    trayCard("Raptor 3", "flame.fill", .engine(.raptor3))
                    trayCard("Raptor Vac", "flame", .engine(.raptor3vac))
                }
            }
        }
        .padding(14)
        .modifier(BuilderGlass())
    }

    private func trayCard(_ title: String, _ symbol: String, _ template: StackPart) -> some View {
        Button {
            let id = model.add(template)
            weld(id)
        } label: {
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.system(size: 20, weight: .semibold)).foregroundStyle(builderAccent)
                Text(title).font(.system(size: 11, weight: .bold, design: .rounded))
            }
            .frame(width: 88, height: 74)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.08)))
        }
        .buttonStyle(.plain)
    }

    // MARK: fuel sheet and toast

    private var fuelSheet: some View {
        ZStack(alignment: .bottom) {
            Color.black.opacity(0.45).ignoresSafeArea()
                .onTapGesture { showFuel = false }
            VStack(alignment: .leading, spacing: 10) {
                Text("PROPELLANT").font(.system(size: 11, weight: .heavy, design: .rounded)).tracking(1.5)
                ForEach(Propellant.allCases) { f in
                    Button {
                        model.propellant = f
                        showFuel = false
                    } label: {
                        HStack(spacing: 12) {
                            Circle().fill(propellantColor(f)).frame(width: 14, height: 14)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(f.title).font(.system(size: 15, weight: .bold, design: .rounded))
                                Text("\(f.formula) · Isp \(Int(f.vacuumIsp)) s vacuum")
                                    .font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.6))
                            }
                            Spacer()
                            if model.propellant == f {
                                Image(systemName: "checkmark.circle.fill").foregroundStyle(builderAccent)
                            }
                        }
                        .padding(12)
                        .background(RoundedRectangle(cornerRadius: 14)
                            .fill(model.propellant == f ? builderAccent.opacity(0.22) : Color.white.opacity(0.06)))
                    }
                    .buttonStyle(.plain)
                }
                Text(model.hasEngine
                     ? "Your engine burns this fuel, so every tank matches it."
                     : "Add an engine to lock the fuel for every tank.")
                    .font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.6))
            }
            .padding(16)
            .frame(maxWidth: 420)
            .modifier(BuilderGlass())
            .padding(14)
        }
        .transition(.opacity)
    }

    private func toastView(_ text: String) -> some View {
        VStack {
            Text(text)
                .font(.system(size: 12, weight: .heavy, design: .rounded)).tracking(2)
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(Capsule().fill(builderAccent))
                .padding(.top, 76)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .transition(.move(edge: .top).combined(with: .opacity))
        .allowsHitTesting(false)
    }
}
