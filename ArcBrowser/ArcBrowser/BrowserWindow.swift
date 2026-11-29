import SwiftUI

struct BrowserWindow: View {
    @StateObject private var model = BrowserModel.shared
    @EnvironmentObject private var appearance: AppearanceStore
    @State private var showSettings = false
    @State private var isSidebarVisible = true
    @FocusState private var addressFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                if isSidebarVisible { sidebar.frame(width: 270) }
                VStack(spacing: 0) {
                    toolbar
                    Divider().opacity(0.35)
                    if let tab = model.selectedTab {
                        WebPageView(url: tab.url, tabID: tab.id, model: model).id(tab.id)
                    } else { ContentUnavailableView("No Tab", systemImage: "safari") }
                }
                .background(Color(nsColor: .windowBackgroundColor))
            }
        }
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(.white.opacity(0.24), lineWidth: 1))
        .padding(10)
        .background(Color(nsColor: .underPageBackgroundColor))
        .onReceive(NotificationCenter.default.publisher(for: .showArcSettings)) { _ in showSettings = true }
        .sheet(isPresented: $showSettings) { SettingsView().environmentObject(appearance).frame(width: 760, height: 560) }
        .onChange(of: model.selectedTabID) { _, _ in if let tab = model.selectedTab { model.addressText = tab.url.absoluteString } }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Circle().fill(Color.red.opacity(0.85)).frame(width: 12, height: 12)
                Circle().fill(Color.orange.opacity(0.85)).frame(width: 12, height: 12)
                Circle().fill(Color.green.opacity(0.85)).frame(width: 12, height: 12)
                Spacer()
                Button { isSidebarVisible = false } label: { Image(systemName: "sidebar.left").foregroundStyle(.primary.opacity(0.65)) }.buttonStyle(.plain)
            }.padding(.top, 10).padding(.bottom, 8)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                Text("Search or enter URL").font(.system(size: 13)).foregroundStyle(.secondary)
            }.padding(10).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 11))
            HStack { Text("FAVORITES").font(.system(size: 10, weight: .bold)).tracking(1).foregroundStyle(.primary.opacity(0.55)); Spacer(); Button { model.addTab() } label: { Image(systemName: "plus") }.buttonStyle(.plain) }
            HStack(spacing: 12) {
                favorite("play.rectangle.fill", "YouTube", "red")
                favorite("bird.fill", "Social", "blue")
                favorite("calendar", "Calendar", "blue")
            }
            Divider().opacity(0.35)
            HStack { Text("TABS").font(.system(size: 10, weight: .bold)).tracking(1).foregroundStyle(.primary.opacity(0.55)); Spacer(); Button { model.addTab() } label: { Image(systemName: "plus") }.buttonStyle(.plain) }
            ScrollView {
                VStack(spacing: 5) {
                    ForEach(model.tabs) { tab in
                        HStack(spacing: 9) {
                            Image(systemName: "globe").font(.system(size: 13)).foregroundStyle(.primary.opacity(0.7))
                            Text(tab.title).lineLimit(1).font(.system(size: 13))
                            Spacer(minLength: 0)
                            Button { model.close(tab) } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.secondary) }.buttonStyle(.plain).opacity(model.selectedTabID == tab.id ? 1 : 0)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 9)
                        .background(model.selectedTabID == tab.id ? Color.white.opacity(0.72) : .clear, in: RoundedRectangle(cornerRadius: 10))
                        .foregroundStyle(model.selectedTabID == tab.id ? Color.black : Color.primary)
                        .contentShape(Rectangle()).onTapGesture { model.select(tab) }
                    }
                }
            }
            Spacer(minLength: 0)
            HStack {
                Button { showSettings = true } label: { Image(systemName: "gearshape") }
                Spacer()
                Text("ARC").font(.system(size: 10, weight: .bold, design: .rounded)).tracking(2).opacity(0.55)
                Spacer()
                Button { model.addTab() } label: { Image(systemName: "plus") }
            }.buttonStyle(.plain).padding(.bottom, 8)
        }
        .padding(.horizontal, 14)
        .background {
            ZStack {
                if appearance.useGradient { appearance.gradient }
                else { Color(nsColor: .windowBackgroundColor) }
                Rectangle().fill(.ultraThinMaterial).opacity(1 - appearance.sidebarOpacity)
            }
        }
    }
    private func favorite(_ symbol: String, _ title: String, _ color: String) -> some View {
        Button { model.navigate(title == "YouTube" ? "https://youtube.com" : title == "Calendar" ? "https://calendar.google.com" : "https://x.com") } label: {
            VStack(spacing: 5) { Image(systemName: symbol).font(.system(size: 17, weight: .semibold)).foregroundStyle(color == "red" ? .red : .blue); Text(title).font(.system(size: 10)).foregroundStyle(.primary.opacity(0.75)) }
            .frame(maxWidth: .infinity).padding(.vertical, 10).background(.ultraThinMaterial.opacity(0.55), in: RoundedRectangle(cornerRadius: 11))
        }.buttonStyle(.plain)
    }
    private var toolbar: some View {
        HStack(spacing: 12) {
            if !isSidebarVisible { Button { isSidebarVisible = true } label: { Image(systemName: "sidebar.left") }.buttonStyle(.plain) }
            Button { NotificationCenter.default.post(name: .arcGoBack, object: nil) } label: { Image(systemName: "chevron.left") }.buttonStyle(.plain)
            Button { NotificationCenter.default.post(name: .arcGoForward, object: nil) } label: { Image(systemName: "chevron.right") }.buttonStyle(.plain)
            Button { NotificationCenter.default.post(name: .arcReload, object: nil) } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.plain)
            HStack(spacing: 8) {
                Image(systemName: "lock.fill").font(.system(size: 10)).foregroundStyle(.secondary)
                TextField("Search or enter website", text: $model.addressText)
                    .textFieldStyle(.plain).font(.system(size: 13)).focused($addressFocused)
                    .onSubmit { model.navigate(model.addressText); addressFocused = false }
                if addressFocused { Button("Go") { model.navigate(model.addressText); addressFocused = false }.buttonStyle(.plain).font(.system(size: 12, weight: .semibold)) }
            }
            .padding(.horizontal, 12).padding(.vertical, 9).frame(maxWidth: 520)
            .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
            Spacer()
            Button { showSettings = true } label: { Image(systemName: "slider.horizontal.3") }.buttonStyle(.plain)
            Button { model.addTab() } label: { Image(systemName: "plus") }.buttonStyle(.plain)
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .background(.regularMaterial)
    }
}

extension Notification.Name {
    static let arcGoBack = Notification.Name("arcGoBack")
    static let arcGoForward = Notification.Name("arcGoForward")
    static let arcReload = Notification.Name("arcReload")
}
