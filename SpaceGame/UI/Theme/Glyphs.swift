// Glyphs.swift — PartGlyph: vector part thumbnails drawn in SwiftUI so they follow the theme colours.
// Depends on: Theme tokens (Theme.swift), PartDefinition kinds (Parts/).
// Moved verbatim from Theme.swift (organize pass); no behaviour change. Looks come only from Theme tokens (Theme.swift).

import SwiftUI
import UIKit

// MARK: part thumbnails (vector, so they follow the theme)

struct PartGlyph: View {
    let kind: CraftPartKind
    var engine: EngineModel? = nil
    var rcsStyle: RCSStyle? = nil
    /// The Heat tiles tray item (one-side heat shield): a patch of hex tiles on a hull.
    var heatTiles = false
    var tint: Color = Theme.accent
    var body: some View {
        GeometryReader { g in
            let w = g.size.width, h = g.size.height
            let steel = Theme.steel
            ZStack {
                if heatTiles {
                    // hull half in steel, the other half tiled
                    RoundedRectangle(cornerRadius: w * 0.14).fill(steel).frame(width: w * 0.5, height: h * 0.82)
                    Rectangle().fill(Theme.glyphDeep).frame(width: w * 0.25, height: h * 0.82).offset(x: w * 0.125)
                    ForEach(0..<5, id: \.self) { r in
                        ForEach(0..<2, id: \.self) { c in
                            Image(systemName: "hexagon.fill").font(.system(size: w * 0.11))
                                .foregroundColor(Theme.steelDark)
                                .offset(x: w * (0.06 + 0.11 * CGFloat(c) + (r % 2 == 1 ? 0.055 : 0)), y: h * (CGFloat(r) - 2) * 0.15)
                        }
                    }
                } else {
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
                    switch rcsStyle ?? .quad {
                    case .quad:
                        RoundedRectangle(cornerRadius: 3).fill(Theme.glyphLight).frame(width: w * 0.34, height: h * 0.4)
                        Circle().fill(Theme.glyphDeep).frame(width: w * 0.12).offset(x: w * 0.24)
                        Circle().fill(Theme.glyphDeep).frame(width: w * 0.12).offset(y: -h * 0.27)
                        Circle().fill(Theme.glyphDeep).frame(width: w * 0.12).offset(y: h * 0.27)
                    case .flush:
                        // a strip of hull with a plate set into it and five port holes
                        Rectangle().fill(steel).frame(width: w * 0.7, height: h * 0.78)
                        RoundedRectangle(cornerRadius: 2).fill(Theme.glyphMid).frame(width: w * 0.4, height: h * 0.4)
                        Circle().fill(Theme.glyphDeep).frame(width: w * 0.08)
                        Circle().fill(Theme.glyphDeep).frame(width: w * 0.08).offset(x: -w * 0.12)
                        Circle().fill(Theme.glyphDeep).frame(width: w * 0.08).offset(x: w * 0.12)
                        Circle().fill(Theme.glyphDeep).frame(width: w * 0.08).offset(y: -h * 0.12)
                        Circle().fill(Theme.glyphDeep).frame(width: w * 0.08).offset(y: h * 0.12)
                    case .linear:
                        // hull edge with one nozzle sticking out sideways
                        Rectangle().fill(steel).frame(width: w * 0.3, height: h * 0.78).offset(x: -w * 0.2)
                        Rectangle().fill(Theme.glyphMid).frame(width: w * 0.18, height: h * 0.12).offset(x: w * 0.03)
                        RoundedRectangle(cornerRadius: 2).fill(Theme.glyphDeep).frame(width: w * 0.16, height: h * 0.24).offset(x: w * 0.2)
                    case .biprop:
                        // cowled pod with four bell nozzles
                        Capsule().fill(Theme.glyphLight).frame(width: w * 0.36, height: h * 0.56)
                        Circle().fill(Theme.glyphDeep).frame(width: w * 0.14).offset(x: w * 0.26)
                        Circle().fill(Theme.glyphDeep).frame(width: w * 0.14).offset(x: -w * 0.26)
                        Circle().fill(Theme.glyphDeep).frame(width: w * 0.14).offset(y: -h * 0.34)
                        Circle().fill(Theme.glyphDeep).frame(width: w * 0.14).offset(y: h * 0.34)
                        RoundedRectangle(cornerRadius: 1).fill(Theme.warn).frame(width: w * 0.2, height: h * 0.05)
                    }
                case .gridFin:
                    // lattice panel on a hinge
                    RoundedRectangle(cornerRadius: 2).stroke(steel, lineWidth: 2).frame(width: w * 0.62, height: h * 0.46)
                    ForEach(0..<3, id: \.self) { i in
                        Rectangle().fill(steel).frame(width: 1, height: h * 0.46).offset(x: w * (CGFloat(i) - 1) * 0.15)
                        Rectangle().fill(steel).frame(width: w * 0.62, height: 1).offset(y: h * (CGFloat(i) - 1) * 0.11)
                    }
                    Rectangle().fill(Theme.glyphDeep).frame(width: w * 0.08, height: h * 0.5).offset(x: -w * 0.35)
                case .landingLeg:
                    Path { p in
                        p.move(to: CGPoint(x: w * 0.38, y: h * 0.12)); p.addLine(to: CGPoint(x: w * 0.78, y: h * 0.86))
                        p.move(to: CGPoint(x: w * 0.38, y: h * 0.55)); p.addLine(to: CGPoint(x: w * 0.62, y: h * 0.58))
                    }
                    .stroke(steel, style: StrokeStyle(lineWidth: w * 0.08, lineCap: .round))
                    Capsule().fill(Theme.glyphDeep).frame(width: w * 0.3, height: h * 0.07).offset(x: w * 0.28, y: h * 0.38)
                    Rectangle().fill(Theme.glyphMid).frame(width: w * 0.08, height: h * 0.8).offset(x: -w * 0.16)
                case .catchPin:
                    Rectangle().fill(Theme.glyphMid).frame(width: w * 0.08, height: h * 0.8).offset(x: -w * 0.2)
                    RoundedRectangle(cornerRadius: 2).fill(steel).frame(width: w * 0.42, height: h * 0.18).offset(x: w * 0.06)
                    Circle().fill(Theme.glyphDeep).frame(width: w * 0.16).offset(x: w * 0.26)
                case .solarArray:
                    HStack(spacing: 1) {
                        ForEach(0..<4, id: \.self) { _ in Rectangle().fill(Theme.payloadPanel).frame(width: w * 0.17, height: h * 0.42) }
                    }
                    Rectangle().fill(steel).frame(width: w * 0.86, height: 2)
                case .crewCabin:
                    RoundedRectangle(cornerRadius: w * 0.12).fill(Color.white.opacity(0.9)).frame(width: w * 0.56, height: h * 0.8)
                    HStack(spacing: w * 0.06) {
                        ForEach(0..<3, id: \.self) { _ in Circle().fill(Theme.glyphDeep).frame(width: w * 0.1) }
                    }
                    .offset(y: -h * 0.2)
                    Rectangle().fill(Theme.glyphMid).frame(width: w * 0.56, height: 1).offset(y: h * 0.05)
                case .window:
                    Circle().fill(steel).frame(width: w * 0.62)
                    Circle().fill(Theme.glyphDeep).frame(width: w * 0.44)
                    Circle().fill(Theme.glyphLight.opacity(0.5)).frame(width: w * 0.12).offset(x: -w * 0.08, y: -h * 0.08)
                case .satBus:
                    RoundedRectangle(cornerRadius: 2).fill(Theme.payloadGold).frame(width: w * 0.44, height: h * 0.44)
                    Rectangle().fill(Theme.payloadPanel).frame(width: w * 0.9, height: h * 0.1)
                    Circle().fill(steel).frame(width: w * 0.14).offset(y: -h * 0.3)
                case .antenna:
                    Path { p in
                        p.addArc(center: CGPoint(x: w * 0.36, y: h * 0.5), radius: w * 0.34, startAngle: .degrees(-60), endAngle: .degrees(60), clockwise: false)
                    }
                    .stroke(steel, lineWidth: w * 0.07)
                    Rectangle().fill(Theme.glyphMid).frame(width: w * 0.3, height: 2).offset(x: w * 0.05)
                    Circle().fill(Theme.glyphDeep).frame(width: w * 0.1).offset(x: w * 0.2)
                case .flap:
                    // hull edge with a trapezoid flap on its hinge, tiled face dark
                    Rectangle().fill(Theme.glyphMid).frame(width: w * 0.08, height: h * 0.84).offset(x: -w * 0.3)
                    Path { p in
                        p.move(to: CGPoint(x: w * 0.26, y: h * 0.1)); p.addLine(to: CGPoint(x: w * 0.84, y: h * 0.24))
                        p.addLine(to: CGPoint(x: w * 0.84, y: h * 0.74)); p.addLine(to: CGPoint(x: w * 0.26, y: h * 0.9))
                        p.closeSubpath()
                    }
                    .fill(steel)
                    Path { p in
                        p.move(to: CGPoint(x: w * 0.26, y: h * 0.1)); p.addLine(to: CGPoint(x: w * 0.84, y: h * 0.24))
                        p.addLine(to: CGPoint(x: w * 0.84, y: h * 0.36)); p.addLine(to: CGPoint(x: w * 0.26, y: h * 0.26))
                        p.closeSubpath()
                    }
                    .fill(Theme.glyphDeep)
                    Capsule().fill(Theme.steelDark).frame(width: w * 0.07, height: h * 0.8).offset(x: -w * 0.24)
                }
                }
            }
            .frame(width: w, height: h)
        }
    }
}
