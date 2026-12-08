// Glyphs.swift — PartGlyph: vector part thumbnails drawn in SwiftUI so they follow the theme colours.
// Depends on: Theme tokens (Theme.swift), PartDefinition kinds (Parts/).
// Moved verbatim from Theme.swift (organize pass); no behaviour change. Looks come only from Theme tokens (Theme.swift).

import SwiftUI
import UIKit

// MARK: part thumbnails (vector, so they follow the theme)

struct PartGlyph: View {
    let kind: CraftPartKind
    var engine: EngineModel? = nil
    var tint: Color = Theme.accent
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let steel = Theme.steel
            ZStack {
                switch kind {
                case .tank:
                    RoundedRectangle(cornerRadius: w * 0.18).fill(steel).frame(width: w * 0.46, height: h * 0.82)
                    Rectangle().fill(Theme.steelLine).frame(width: w * 0.46, height: 1).offset(y: -h * 0.15)
                    Rectangle().fill(Theme.steelLine).frame(width: w * 0.46, height: 1).offset(y: h * 0.15)
                case .engine:
                    Path { p in
                        let vac = engine?.vacuumOptimised ?? false
                        let bw: CGFloat = vac ? 0.42 : 0.30
                        p.move(to: CGPoint(x: w * 0.44, y: h * 0.12)); p.addLine(to: CGPoint(x: w * 0.56, y: h * 0.12))
                        p.addLine(to: CGPoint(x: w * 0.58, y: h * 0.42))
                        p.addQuadCurve(to: CGPoint(x: w * (0.5 + bw), y: h * 0.9), control: CGPoint(x: w * 0.6, y: h * 0.7))
                        p.addLine(to: CGPoint(x: w * (0.5 - bw), y: h * 0.9))
                        p.addQuadCurve(to: CGPoint(x: w * 0.42, y: h * 0.42), control: CGPoint(x: w * 0.4, y: h * 0.7))
                        p.closeSubpath()
                    }
                    .fill(steel)
                    RoundedRectangle(cornerRadius: 3).fill(Theme.steelDark).frame(width: w * 0.26, height: h * 0.2).offset(y: -h * 0.25)
                case .noseCone:
                    Path { p in
                        p.move(to: CGPoint(x: w * 0.5, y: h * 0.08))
                        p.addQuadCurve(to: CGPoint(x: w * 0.75, y: h * 0.9), control: CGPoint(x: w * 0.76, y: h * 0.35))
                        p.addLine(to: CGPoint(x: w * 0.25, y: h * 0.9))
                        p.addQuadCurve(to: CGPoint(x: w * 0.5, y: h * 0.08), control: CGPoint(x: w * 0.24, y: h * 0.35))
                    }
                    .fill(steel)
                case .fairing:
                    Path { p in
                        p.move(to: CGPoint(x: w * 0.5, y: h * 0.06))
                        p.addQuadCurve(to: CGPoint(x: w * 0.74, y: h * 0.45), control: CGPoint(x: w * 0.74, y: h * 0.18))
                        p.addLine(to: CGPoint(x: w * 0.74, y: h * 0.92)); p.addLine(to: CGPoint(x: w * 0.26, y: h * 0.92))
                        p.addLine(to: CGPoint(x: w * 0.26, y: h * 0.45))
                        p.addQuadCurve(to: CGPoint(x: w * 0.5, y: h * 0.06), control: CGPoint(x: w * 0.26, y: h * 0.18))
                    }
                    .fill(steel)
                    Rectangle().fill(Theme.glyphMid).frame(width: 1, height: h * 0.84)
                case .payload:
                    RoundedRectangle(cornerRadius: 3).fill(Theme.payloadGold).frame(width: w * 0.36, height: h * 0.4)
                    Rectangle().fill(Theme.payloadPanel).frame(width: w * 0.8, height: h * 0.12)
                case .decoupler:
                    RoundedRectangle(cornerRadius: 3).fill(Theme.glyphMid).frame(width: w * 0.7, height: h * 0.18)
                    Rectangle().fill(Theme.glyphDeep).frame(width: w * 0.7, height: 2)
                case .interstage:
                    RoundedRectangle(cornerRadius: 3).fill(steel).frame(width: w * 0.62, height: h * 0.5)
                    HStack(spacing: w * 0.36) {
                        Rectangle().fill(Theme.glyphMid).frame(width: w * 0.08, height: h * 0.16)
                        Rectangle().fill(Theme.glyphMid).frame(width: w * 0.08, height: h * 0.16)
                    }
                    .offset(y: -h * 0.12)
                case .rcsTank:
                    Capsule().fill(Theme.glyphDeep).frame(width: w * 0.34, height: h * 0.66)
                    Capsule().fill(Theme.glyphMid).frame(width: w * 0.36, height: h * 0.3)
                    Rectangle().fill(steel).frame(width: w * 0.4, height: 2).offset(y: -h * 0.12)
                    Rectangle().fill(steel).frame(width: w * 0.4, height: 2).offset(y: h * 0.12)
                    RoundedRectangle(cornerRadius: 1).fill(Theme.glyphLight).frame(width: w * 0.1, height: h * 0.08).offset(y: -h * 0.37)
                case .rcs:
                    RoundedRectangle(cornerRadius: 3).fill(Theme.glyphLight).frame(width: w * 0.34, height: h * 0.4)
                    Circle().fill(Theme.glyphDeep).frame(width: w * 0.12).offset(x: w * 0.24)
                    Circle().fill(Theme.glyphDeep).frame(width: w * 0.12).offset(y: -h * 0.27)
                    Circle().fill(Theme.glyphDeep).frame(width: w * 0.12).offset(y: h * 0.27)
                }
            }
            .frame(width: w, height: h)
        }
    }
}
