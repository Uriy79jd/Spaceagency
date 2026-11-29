import SwiftUI

struct BrowserWindow: View {
    @StateObject private var store = BrowserStore.shared
    @FocusState private var addressFocused: Bool
    @State private var hoveredTab: UUID?

    var body: some View {
        HStack(spacing: 0) {
            if store.sidebarExpanded {
                sidebar
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
            VStack(spacing: 0) {
                titlebar
                if let tab = store.selectedTab, !tab.urlText.isEmpty {
                    BrowserWebView(tabID: tab.id, initialURL: tab.urlText)
                        .id(tab.id)
                        .background(Color.white)
                } else {
                    newTabPage
                }
            }
            .background(Color.white)
        }
        .background(.ultraThinMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 15).stroke(.white.opacity(0.35), lineWidth: 1))
        .shadow(color: .black.opacity(0.22), radius: 30, y: 15)
        .padding(12)
        .background(
            LinearGradient(colors: [Color(red: 0.30, green: 0.62, blue: 0.88),
                                    Color(red: 0.55, green: 0.76, blue: 0.70)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        )
        .preferredColorScheme(.light)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                Button { withAnimation(.spring(response: 0.4, dampingFraction: 0.82)) {
                    store.sidebarExpanded = false
                }} label: {
                    Image(systemName: "sidebar.left").font(.system(size: 14, weight: .medium))
                }.buttonStyle(.plain)
                Spacer()
                Text("ARC STYLE").font(.system(size: 10, weight: .bold, design: .rounded))
                    .tracking(1.5).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 5)
            HStack(spacing: 7) {
                quickIcon("globe", tint: .blue)
                quickIcon("star", tint: .orange)
                quickIcon("clock", tint: .purple)
            }
            VStack(alignment: .leading, spacing: 7) {
                sectionLabel("SPACES")
                sidebarItem("Personal", icon: "folder", selected: true)
                sidebarItem("Work", icon: "folder")
            }
            VStack(alignment: .leading, spacing: 7) {
                sectionLabel("TABS")
                ForEach(store.tabs) { tab in
                    HStack(spacing: 8) {
                        Image(systemName: tab.isLoading ? "circle.dotted" : "globe")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                        Text(tab.title).lineLimit(1).font(.system(size: 12, weight: .medium))
                        Spacer(minLength: 2)
                        Button { store.closeTab(tab.id) } label: {
                            Image(systemName: "xmark").font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.secondary)
                        }.buttonStyle(.plain).opacity(hoveredTab == tab.id ? 1 : 0.45)
                    }
                    .padding(.horizontal, 9).padding(.vertical, 8)
                    .background(store.selectedTabID == tab.id ? Color.white.opacity(0.78) : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .contentShape(Rectangle())
                    .onTapGesture { store.select(tab) }
                    .onHover { inside in hoveredTab = inside ? tab.id : nil }
                }
                Button { store.addTab() } label: {
                    Label("New Tab", systemImage: "plus")
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .padding(.horizontal, 9).padding(.vertical, 8)
                }.buttonStyle(.plain)
            }
            Spacer()
            VStack(alignment: .leading, spacing: 8) {
                sidebarItem("Bookmarks", icon: "bookmark", action: { store.showBookmarks.toggle() })
                sidebarItem("History", icon: "clock.arrow.circlepath", action: { store.showHistory.toggle() })
                sidebarItem("Settings", icon: "gearshape")
            }
            HStack {
                Image(systemName: "slider.horizontal.3")
                Spacer()
                Image(systemName: "ellipsis")
                Spacer()
                Button { store.addTab() } label: { Image(systemName: "plus") }.buttonStyle(.plain)
            }
            .font(.system(size: 13)).foregroundStyle(.secondary).padding(.horizontal, 7)
        }
        .padding(14)
        .frame(width: 205)
        .background(
            LinearGradient(colors: [Color(red: 0.83, green: 0.94, blue: 0.96),
                                    Color(red: 0.84, green: 0.91, blue: 0.80)],
                           startPoint: .top, endPoint: .bottom)
        )
    }

    private var titlebar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if !store.sidebarExpanded {
                    Button { withAnimation(.spring(response: 0.4, dampingFraction: 0.82)) {
                        store.sidebarExpanded = true
                    }} label: { Image(systemName: "sidebar.left") }.buttonStyle(.plain)
                }
                HStack(spacing: 16) {
                    toolbarButton("chevron.left") { }
                    toolbarButton("chevron.right") { }
                    toolbarButton("arrow.clockwise") { }
                }
                Spacer(minLength: 8)
                HStack(spacing: 8) {
                    Image(systemName: "lock.fill").font(.system(size: 10)).foregroundStyle(.secondary)
                    TextField("Search or enter website", text: $store.addressText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 12))
                        .focused($addressFocused)
                        .onSubmit { store.navigate(store.addressText); addressFocused = false }
                    if !store.addressText.isEmpty {
                        Button { store.addressText = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary)
                        }.buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .frame(maxWidth: 430)
                .background(Color.black.opacity(0.045))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                Spacer(minLength: 8)
                toolbarButton("star") { store.isFavorite.toggle() }
                toolbarButton("plus") { store.addTab() }
                toolbarButton("ellipsis") { }
            }
            .padding(.horizontal, 17).padding(.vertical, 11)
            .background(.regularMaterial)
            Rectangle().fill(Color.black.opacity(0.07)).frame(height: 0.5)
        }
    }

    private var newTabPage: some View {
        VStack(spacing: 18) {
            Spacer()
            Image(systemName: "safari.fill").font(.system(size: 42)).foregroundStyle(.blue.gradient)
            Text("A calmer way to browse")
                .font(.system(size: 30, weight: .bold, design: .rounded))
            Text("Search the web or enter a website to get started.")
                .font(.system(size: 14)).foregroundStyle(.secondary)
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search or enter website", text: $store.addressText)
                    .textFieldStyle(.plain).onSubmit { store.navigate(store.addressText) }
            }
            .padding(14).frame(maxWidth: 440)
            .background(.white).clipShape(RoundedRectangle(cornerRadius: 13))
            .shadow(color: .black.opacity(0.08), radius: 12, y: 5)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.985, green: 0.988, blue: 0.995))
    }

    private func quickIcon(_ symbol: String, tint: Color) -> some View {
        Image(systemName: symbol).font(.system(size: 14, weight: .semibold))
            .foregroundStyle(tint).frame(maxWidth: .infinity).frame(height: 34)
            .background(.white.opacity(0.48)).clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func sectionLabel(_ title: String) -> some View {
        Text(title).font(.system(size: 9, weight: .bold)).tracking(1.2)
            .foregroundStyle(.secondary).padding(.horizontal, 7).padding(.top, 3)
    }

    private func sidebarItem(_ title: String, icon: String, selected: Bool = false,
                             action: @escaping () -> Void = {}) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon).font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary).padding(.horizontal, 9).padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(selected ? Color.white.opacity(0.75) : Color.clear)
                .clipShape(RoundedRectangle(cornerRadius: 8))
        }.buttonStyle(.plain)
    }

    private func toolbarButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium))
                .foregroundStyle(.secondary).frame(width: 22, height: 25)
                .contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
