// BuilderHandlesLayer.swift — the 3-D overlay over the Metal view: selection gizmo (resize cones, roll cone, hand /
// roll / copy / delete handles), attach-point rings while dragging and the draggable selection cursor.
// Depends on: BuilderUIState gizmo / handles / node markers (Engine/BuilderState.swift), GizmoCone / GizmoIcon
// (Theme/Components/Rails.swift).
// Moved verbatim from BuilderUI.swift (organize pass); no behaviour change. Looks come from UI/Theme.

import SwiftUI
import UIKit

/// 3-D overlay layer (full screen, same coordinates as the Metal view): the selection gizmo (cyan cones resize,
/// orange cone rolls, hand = move, roll / copy / delete handles), attach-point rings while dragging, and the
/// draggable selection cursor (drop it over a part to select it).
struct BuilderHandlesLayer: View {
    @ObservedObject var ui: GameUIModel
    let engine: GameEngine
    @Environment(\.uiScale) private var s
    @State private var active: String? = nil
    @State private var rollStart: CGFloat? = nil
    @State private var movingPart = false
    @State private var cursor: CGPoint? = nil
    @State private var cursorDrag: CGSize = .zero
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                // attach points while dragging a part
                ForEach(ui.builderNodes) { n in
                    Circle().strokeBorder(n.on ? Theme.good : Theme.accent, lineWidth: n.on ? 2 : 1.2)
                        .background(Circle().fill((n.on ? Theme.good : Theme.accent).opacity(0.18)))
                        .frame(width: (n.on ? 18 : 13) * s, height: (n.on ? 18 : 13) * s)
                        .position(x: CGFloat(n.x), y: CGFloat(n.y))
                        .allowsHitTesting(false)
                }
                // resize cones (cyan): height at the top, diameter at the side
                ForEach(ui.builderHandles) { h in
                    GizmoCone(tint: Theme.accent, angle: h.id == "height" ? 0 : 90)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .gesture(
                            DragGesture(minimumDistance: 0, coordinateSpace: .global)
                                .onChanged { v in
                                    let began = active != h.id
                                    if began { active = h.id; Haptics.tap(); Tooltips.shared.show(h.id == "height" ? "Drag to change the length" : "Drag to change the diameter") }
                                    engine.builderHandleDrag(h.id, translation: v.translation, phase: began ? 0 : 1)
                                }
                                .onEnded { v in
                                    active = nil
                                    engine.builderHandleDrag(h.id, translation: v.translation, phase: 2)
                                }
                        )
                        .position(x: CGFloat(h.x), y: CGFloat(h.y) + (h.id == "height" ? -10 : 0))
                }
                if let g = ui.builderGizmo { gizmo(g) }
                selectionCursor(geo.size)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    @ViewBuilder private func gizmo(_ g: BuilderGizmo) -> some View {
        let cx = CGFloat(g.x), cy = CGFloat(g.y)
        let off: CGFloat = 26 * s
        // white move arrow + orange roll cone on the left of the part
        Image(systemName: "arrow.up").font(Theme.icon(14 * s, .light)).foregroundColor(Theme.onScene)
            .shadow(color: Theme.sceneShadow, radius: 2)
            .position(x: cx, y: cy - min(CGFloat(g.halfH) * 0.4, 40 * s))
            .allowsHitTesting(false)
        GizmoCone(tint: Theme.warn, angle: -90)
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 4)
                .onChanged { v in
                    // horizontal drag rolls the part in 15° detents
                    let start = rollStart ?? 0
                    if rollStart == nil { rollStart = 0; Tooltips.shared.show("Drag sideways to roll the part (15° steps)") }
                    let steps = Int(((v.translation.width - start) / 28).rounded(.towardZero))
                    if steps != 0 {
                        engine.builderEdit { $0.roll(by: Double(steps) * Double.pi / 12) }
                        Haptics.detent(0.6)
                        rollStart = start + CGFloat(steps) * 28
                    }
                }
                .onEnded { _ in rollStart = nil })
            .position(x: cx - off - 8 * s, y: cy)
        // handle cluster under-right of the part centre: move (drag), roll, copy, delete
        HStack(spacing: 3 * s) {
            GizmoIcon(symbol: "hand.raised", tint: Theme.accent)
                .frame(width: 36, height: 36).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                    .onChanged { v in
                        if !movingPart {
                            movingPart = engine.builderGizmoMoveBegan()
                            if movingPart { Tooltips.shared.show("Drag the part onto a node or a tank side, release to attach") }
                        }
                        if movingPart { engine.builderPanMoved(to: v.location, overTray: engine.builderTrayFrame.contains(v.location)) }
                    }
                    .onEnded { v in
                        if movingPart { engine.builderPanEnded(overTray: engine.builderTrayFrame.contains(v.location)) }
                        movingPart = false
                    })
            gizmoButton("rotate.right", "Roll +15°") { engine.builderEdit { $0.roll(by: Double.pi / 12) } }
            gizmoButton("plus.square.on.square", "Copy this part") { engine.builderEdit { $0.duplicateSelected() } }
            gizmoButton("trash", "Delete this part", tint: Theme.danger) { engine.builderEdit { $0.deleteSelected() } }
        }
        .position(x: cx + off + 58 * s, y: cy + off)
    }

    private func gizmoButton(_ sym: String, _ tip: String, tint: Color = Theme.ink, _ action: @escaping () -> Void) -> some View {
        Button {
            Haptics.tap()
            Tooltips.shared.show(tip)
            action()
        } label: {
            GizmoIcon(symbol: sym, tint: tint).frame(width: 36, height: 36).contentShape(Rectangle())
        }
        .buttonStyle(BouncyStyle())
    }

    /// Juno's selection cursor: drag it anywhere and drop it over a part to select it (tapping a part works too).
    private func selectionCursor(_ size: CGSize) -> some View {
        let base: CGPoint = cursor ?? CGPoint(x: size.width * 0.74, y: size.height * 0.56)
        let p = CGPoint(x: min(max(base.x + cursorDrag.width, 30), size.width - 30),
                        y: min(max(base.y + cursorDrag.height, 30), size.height - 30))
        return ZStack {
            Image(systemName: "hexagon.fill").font(Theme.icon(26 * s)).foregroundColor(Theme.card)
            Image(systemName: "hexagon").font(Theme.icon(26 * s, .light)).foregroundColor(Theme.cardStroke)
            Image(systemName: "cursorarrow").font(Theme.icon(12 * s, .regular)).foregroundColor(Theme.ink)
        }
        .frame(width: 44, height: 44)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 1)
            .onChanged { v in
                if cursorDrag == .zero { Haptics.tap(); Tooltips.shared.show("Drop the cursor over a part to select it") }
                cursorDrag = v.translation
            }
            .onEnded { v in
                let end = CGPoint(x: min(max(base.x + v.translation.width, 30), size.width - 30),
                                  y: min(max(base.y + v.translation.height, 30), size.height - 30))
                cursor = end
                cursorDrag = .zero
                // the arrow tip sits at the upper-left of the hexagon
                engine.tap(at: CGPoint(x: end.x - 4 * s, y: end.y - 6 * s))
            })
        .position(p)
    }
}
