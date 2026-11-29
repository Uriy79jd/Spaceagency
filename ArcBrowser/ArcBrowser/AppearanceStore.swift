import SwiftUI

@MainActor final class AppearanceStore: ObservableObject {
    static let shared = AppearanceStore()
    @Published var colors: [Color] = [.init(red: 1.0, green: 0.61, blue: 0.36), .init(red: 1.0, green: 0.43, blue: 0.59)] { didSet { save() } }
    @Published var angle = 35.0 { didSet { save() } }
    @Published var intensity = 1.0 { didSet { save() } }
    @Published var sidebarOpacity = 0.94 { didSet { save() } }
    @Published var blur = 18.0 { didSet { save() } }
    @Published var useGradient = true { didSet { save() } }

    private init() {
        let d = UserDefaults.standard
        if let values = d.array(forKey: "gradientColors") as? [String], values.count >= 2 { colors = values.map(Color.init(hex:)) }
        angle = d.object(forKey: "gradientAngle") as? Double ?? 35
        intensity = d.object(forKey: "gradientIntensity") as? Double ?? 1
        sidebarOpacity = d.object(forKey: "sidebarOpacity") as? Double ?? 0.94
        blur = d.object(forKey: "sidebarBlur") as? Double ?? 18
        useGradient = d.object(forKey: "useGradient") as? Bool ?? true
    }
    var gradient: LinearGradient {
        LinearGradient(colors: colors.map { $0.opacity(intensity) }, startPoint: .topLeading, endPoint: UnitPoint(x: 0.5 + cos(angle * .pi / 180) * 0.5, y: 0.5 + sin(angle * .pi / 180) * 0.5))
    }
    func addColor() { guard colors.count < 5 else { return }; colors.append(.purple) }
    func removeColor(at index: Int) { guard colors.count > 2 else { return }; colors.remove(at: index) }
    func reset() {
        colors = [Color(red: 1, green: 0.61, blue: 0.36), Color(red: 1, green: 0.43, blue: 0.59)]
        angle = 35; intensity = 1; sidebarOpacity = 0.94; blur = 18; useGradient = true
    }
    private func save() {
        let d = UserDefaults.standard
        d.set(colors.map(\.hexString), forKey: "gradientColors")
        d.set(angle, forKey: "gradientAngle"); d.set(intensity, forKey: "gradientIntensity")
        d.set(sidebarOpacity, forKey: "sidebarOpacity"); d.set(blur, forKey: "sidebarBlur"); d.set(useGradient, forKey: "useGradient")
    }
}

extension Color {
    init(hex: String) {
        let value = UInt64(hex, radix: 16) ?? 0xFF9966
        self.init(.sRGB, red: Double((value >> 16) & 255) / 255, green: Double((value >> 8) & 255) / 255, blue: Double(value & 255) / 255, opacity: 1)
    }
    var hexString: String {
        let c = NSColor(self).usingColorSpace(.deviceRGB) ?? .white
        return String(format: "%02X%02X%02X", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    }
}
