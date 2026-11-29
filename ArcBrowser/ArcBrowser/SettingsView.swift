import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var appearance: AppearanceStore
    @State private var selectedSection = "Appearance"
    private let sections: [(String, String, String)] = [
        ("General", "gearshape", "Startup, default browser and updates"),
        ("Appearance", "paintpalette", "Themes, gradients and visual effects"),
        ("Tabs", "rectangle.on.rectangle", "Tab behavior and organization"),
        ("Spaces", "square.grid.2x2", "Manage your workspaces"),
        ("Search", "magnifyingglass", "Search engine and suggestions"),
        ("Privacy & Security", "hand.raised", "Tracking, permissions and private browsing"),
        ("Profiles", "person.crop.circle", "Separate browsing profiles"),
        ("Websites", "globe", "Website permissions"),
        ("Downloads", "arrow.down.circle", "Download location and behavior"),
        ("Extensions", "puzzlepiece.extension", "Manage browser extensions"),
        ("Advanced", "slider.horizontal.3", "Developer tools and advanced options")
    ]

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 7) {
                    Circle().fill(.red).frame(width: 11, height: 11)
                    Circle().fill(.orange).frame(width: 11, height: 11)
                    Circle().fill(.green).frame(width: 11, height: 11)
                }.padding(.bottom, 8)
                HStack { Image(systemName: "magnifyingglass").foregroundStyle(.secondary); Text("Search Settings").foregroundStyle(.secondary).font(.system(size: 12)) }
                    .padding(9).background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
                ScrollView {
                    VStack(spacing: 3) {
                        ForEach(sections, id: \.0) { section in
                            Button { selectedSection = section.0 } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: section.1).font(.system(size: 15, weight: .medium)).foregroundStyle(iconColor(section.0)).frame(width: 23)
                                    Text(section.0).font(.system(size: 12.5, weight: selectedSection == section.0 ? .semibold : .regular))
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 9).padding(.vertical, 8)
                                .background(selectedSection == section.0 ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 8))
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }
                Spacer(minLength: 0)
                Text("ARC BROWSER  •  1.0").font(.system(size: 9, weight: .medium)).foregroundStyle(.tertiary)
            }
            .padding(15).frame(width: 220).background(.regularMaterial)
            Divider()
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    Image(systemName: "chevron.left.chevron.right").foregroundStyle(.secondary)
                    Text(selectedSection).font(.system(size: 19, weight: .bold))
                    Spacer()
                }
                Divider()
                ScrollView {
                    if selectedSection == "Appearance" { appearanceSettings }
                    else { placeholderSettings }
                }
            }
            .padding(22).frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .windowBackgroundColor).opacity(0.96))
        }
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15).stroke(.white.opacity(0.14), lineWidth: 1))
    }

    private var appearanceSettings: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Sidebar Gradient").font(.system(size: 15, weight: .semibold))
                Text("Personalize the color and feel of your Arc sidebar.").font(.system(size: 12)).foregroundStyle(.secondary)
                RoundedRectangle(cornerRadius: 13).fill(appearance.gradient).frame(height: 105)
                    .overlay(alignment: .bottomLeading) { Text("YOUR SIDEBAR").font(.system(size: 10, weight: .bold)).tracking(1.5).foregroundStyle(.white.opacity(0.85)).padding(12) }
                    .padding(.top, 8)
            }
            settingCard {
                Toggle("Use gradient sidebar", isOn: $appearance.useGradient)
                Divider()
                ForEach(appearance.colors.indices, id: \.self) { index in
                    HStack {
                        ColorPicker("Color Stop \(index + 1)", selection: Binding(get: { appearance.colors[index] }, set: { appearance.colors[index] = $0 }))
                        Spacer()
                        if appearance.colors.count > 2 {
                            Button(role: .destructive) { appearance.removeColor(at: index) } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain)
                        }
                    }
                    if index != appearance.colors.indices.last { Divider() }
                }
                Button { appearance.addColor() } label: { Label("Add Gradient Color", systemImage: "plus.circle.fill") }
                    .disabled(appearance.colors.count >= 5)
            }
            settingCard {
                sliderRow("Gradient Angle", value: $appearance.angle, range: 0...360, suffix: "°")
                Divider()
                sliderRow("Color Intensity", value: $appearance.intensity, range: 0.2...1.5, suffix: "")
                Divider()
                sliderRow("Sidebar Transparency", value: $appearance.sidebarOpacity, range: 0.2...1, suffix: "")
                Divider()
                sliderRow("Glass Blur", value: $appearance.blur, range: 0...40, suffix: " pt")
            }
            settingCard {
                Text("Presets").font(.system(size: 13, weight: .semibold))
                HStack(spacing: 9) {
                    preset("Sunset", [Color(red: 1, green: 0.67, blue: 0.35), Color(red: 1, green: 0.39, blue: 0.57)])
                    preset("Ocean", [Color(red: 0.15, green: 0.55, blue: 0.83), Color(red: 0.35, green: 0.35, blue: 0.8)])
                    preset("Lavender", [Color(red: 0.55, green: 0.38, blue: 0.8), Color(red: 0.9, green: 0.55, blue: 0.75)])
                    preset("Forest", [Color(red: 0.12, green: 0.52, blue: 0.4), Color(red: 0.5, green: 0.7, blue: 0.38)])
                }
                Button("Reset to Default") { appearance.reset() }.font(.system(size: 12))
            }
        }
    }
    private var placeholderSettings: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(selectedSection).font(.system(size: 15, weight: .semibold))
            Text("This settings section is reserved for the next development stage.").font(.system(size: 12)).foregroundStyle(.secondary)
            Text("The settings layout is in place; this section's controls will be implemented as the browser grows.").font(.system(size: 12)).foregroundStyle(.secondary)
                .padding(14).frame(maxWidth: .infinity, alignment: .leading).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
        }
    }
    private func settingCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .padding(14).background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 12))
    }
    private func sliderRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, suffix: String) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack { Text(title).font(.system(size: 12)); Spacer(); Text("\(Int(value.wrappedValue))\(suffix)").font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary) }
            Slider(value: value, in: range)
        }
    }
    private func preset(_ title: String, _ colors: [Color]) -> some View {
        Button { appearance.colors = colors } label: {
            VStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 7).fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)).frame(height: 38)
                Text(title).font(.system(size: 10)).foregroundStyle(.primary)
            }
        }.buttonStyle(.plain).frame(maxWidth: .infinity)
    }
    private func iconColor(_ section: String) -> Color {
        switch section {
        case "General": .gray; case "Appearance": .purple; case "Tabs": .blue; case "Spaces": .indigo
        case "Search": .orange; case "Privacy & Security": .cyan; case "Profiles": .green
        case "Websites": .blue; case "Downloads": .teal; case "Extensions": .pink; default: .gray
        }
    }
}
