import SwiftUI

struct MainView: View {
    @EnvironmentObject var store: Store
    @StateObject private var nav = Nav()
    @StateObject private var avatar = Avatar()

    var body: some View {
        ZStack(alignment: .bottom) {
            Theme.bg.ignoresSafeArea()

            TabView(selection: Binding(get: { nav.tab }, set: { nav.select($0) })) {
                ForEach(Route.tabs, id: \.self) { tab in
                    NavigationStack(path: path(tab)) {
                        page(tab)
                            .navigationDestination(for: Route.self) { page($0) }
                    }
                    .toolbar(.hidden, for: .tabBar)
                    .tag(tab)
                }
            }
            .tint(Theme.accent)

            // The dock floats over the page; content scrolls underneath it.
            if !nav.canGoBack {
                Dock()
                    .transition(.opacity)
            }

            if !nav.toast.isEmpty {
                Text(nav.toast)
                    .font(.system(size: 14, weight: .semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Theme.raised))
                    .overlay(Capsule().strokeBorder(Theme.line.opacity(0.7), lineWidth: 1))
                    .padding(.bottom, 92)
                    .transition(.opacity)
            }
        }
        .animation(Nav.motion, value: nav.toast)
        .animation(Nav.motion, value: nav.canGoBack)
        .sheet(item: Binding(get: { nav.sheet }, set: { nav.sheet = $0 })) { item in
            DetailSheet(item: item)
                .environmentObject(store)
                .environmentObject(nav)
        }
        .environmentObject(nav)
        .environmentObject(avatar)
        #if DEBUG
        .task { Shot.apply(nav: nav, store: store, avatar: avatar) }
        #endif
    }

    private func path(_ tab: Route) -> Binding<[Route]> {
        Binding(get: { nav.paths[tab] ?? [] }, set: { nav.paths[tab] = $0 })
    }

    @ViewBuilder
    private func page(_ route: Route) -> some View {
        Group {
            switch route {
            case .home: HomeView()
            case .discover: DiscoverView()
            case .library: LibraryView()
            case .search: SearchView()
            case .settings: SettingsView()
            case .grid(let title, let items): GridPage(title: title, items: items)
            case .prefs(let page): SettingsPageView(page: page)
            case .section(let kind): SectionView(kind: kind)
            case .list(let kind, let filter): ItemGrid(kind: kind, filter: filter)
            case .channel(let item): ChannelView(item: item)
            }
        }
        .background(Theme.bg)
        .toolbar(.hidden, for: .navigationBar)
    }
}

/// Destination for any card: a channel opens its own page, a film or series its sheet.
struct ItemLink<Content: View>: View {
    @EnvironmentObject var nav: Nav
    let item: MediaItem
    @ViewBuilder var content: () -> Content

    var body: some View {
        Button { nav.open(item) } label: { content() }
            .buttonStyle(.plain)
            .hoverLift()
            .contextMenu { FavoriteButton(item: item) }
    }
}

/// A landscape card with the progress bar Stremio puts along the bottom edge.
struct ContinueCard: View {
    let saved: WatchProgress
    var width: CGFloat

    var body: some View {
        RemoteImage(url: saved.item.image, fill: true, placeholder: saved.item.kind.icon,
                    size: Int(width * 3), title: saved.title)
            .frame(width: width, height: width * 9 / 16)
            .overlay(alignment: .bottom) {
                ZStack(alignment: .leading) {
                    Rectangle().fill(.white.opacity(0.22)).frame(height: 3)
                    Rectangle().fill(Theme.accent).frame(width: width * saved.fraction, height: 3)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Theme.line.opacity(0.55), lineWidth: 0.6)
            }
    }
}
