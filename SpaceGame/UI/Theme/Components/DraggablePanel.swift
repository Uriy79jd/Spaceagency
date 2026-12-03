// DraggablePanel.swift — DraggablePanel: a HUD panel the player can drag, clamped / snapped to the screen and
// persisted per id in GameSettings (+ its private PanelSizeKey preference).
// Depends on: Theme tokens (Theme.swift), GameSettings.Key.panelPrefix.
// Moved verbatim from Theme.swift (organize pass); no behaviour change. Looks come only from Theme tokens (Theme.swift).

import SwiftUI
import UIKit

// MARK: draggable panels

/// A panel the player can move (grab the handle), snapped to the screen edges and kept inside `bounds` (the safe
/// area). The position is saved per `id` in UserDefaults and cleared by Settings → Reset panel layout.
struct DraggablePanel<Content: View>: View {
    let id: String
    let alignment: Alignment
    let bounds: CGSize
    let content: Content
    @State private var offset: CGSize = .zero
    @State private var drag: CGSize = .zero
    @State private var size: CGSize = .zero
    @Environment(\.uiScale) private var s

    init(id: String, alignment: Alignment, bounds: CGSize, @ViewBuilder _ content: () -> Content) {
        self.id = id
        self.alignment = alignment
        self.bounds = bounds
        self.content = content()
    }

    private var key: String { GameSettings.Key.panelPrefix + id }

    var body: some View {
        VStack(spacing: 0) {
            // grab handle
            Capsule().fill(Theme.onSceneSoft).frame(width: 30 * s, height: 4 * s)
                .shadow(color: Theme.sceneShadow, radius: 1.5)
                .frame(width: 60 * s, height: 16 * s)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 2, coordinateSpace: .global)
                        .onChanged { v in drag = v.translation }
                        .onEnded { v in
                            let total = CGSize(width: offset.width + v.translation.width, height: offset.height + v.translation.height)
                            drag = .zero
                            withAnimation(Theme.spring) { offset = clamp(total, snap: true) }
                            UserDefaults.standard.set("\(offset.width),\(offset.height)", forKey: key)
                            Haptics.detent()
                        }
                )
            content
        }
        .background(GeometryReader { g in Color.clear.preference(key: PanelSizeKey.self, value: g.size) })
        .onPreferenceChange(PanelSizeKey.self) { size = $0 }
        .offset(clamp(CGSize(width: offset.width + drag.width, height: offset.height + drag.height), snap: false))
        .frame(width: bounds.width, height: bounds.height, alignment: alignment)
        .onAppear { offset = load() }
        .onReceive(NotificationCenter.default.publisher(for: GameSettings.panelsReset)) { _ in
            withAnimation(Theme.spring) { offset = .zero }
        }
    }

    private func load() -> CGSize {
        guard let s = UserDefaults.standard.string(forKey: key) else { return .zero }
        let p = s.split(separator: ",").compactMap { Double($0) }
        return p.count == 2 ? CGSize(width: p[0], height: p[1]) : .zero
    }

    /// Keep the panel fully inside the bounds; with `snap`, pull it onto an edge within 24 pt.
    private func clamp(_ o: CGSize, snap: Bool) -> CGSize {
        guard size.width > 0, bounds.width > 0 else { return o }
        let freeW: CGFloat = max(bounds.width - size.width, 0)
        let freeH: CGFloat = max(bounds.height - size.height, 0)
        let baseX: CGFloat = alignment.horizontal == .leading ? 0 : (alignment.horizontal == .trailing ? freeW : freeW / 2)
        let baseY: CGFloat = alignment.vertical == .top ? 0 : (alignment.vertical == .bottom ? freeH : freeH / 2)
        var x: CGFloat = min(max(baseX + o.width, 0), freeW)
        var y: CGFloat = min(max(baseY + o.height, 0), freeH)
        if snap {
            let edge: CGFloat = 24
            if x < edge { x = 0 } else if freeW - x < edge { x = freeW }
            if y < edge { y = 0 } else if freeH - y < edge { y = freeH }
        }
        return CGSize(width: x - baseX, height: y - baseY)
    }
}

private struct PanelSizeKey: PreferenceKey {
    static let defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}
