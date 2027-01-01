import SwiftUI

struct MainView: View {
    @EnvironmentObject var store: Store
    @StateObject private var nav = Nav()
    @AppStorage("lang") private var language = "ar"

    var body: some View {
        root
            .overlay(alignment: .bottom) { toast }
            .animation(Nav.motion, value: nav.toast)
            .environmentObject(nav)
    }

    @ViewBuilder
    private var toast: some View {
        if !nav.toast.isEmpty {
            Text(nav.toast).font(.callout.bold())
                .padding(.horizontal, 18).padding(.vertical, 10)
                .glass(Capsule())
                .padding(.bottom, 90)
                .transition(.opacity)
        }
    }

    /// The system tab bar on every platform: the real Liquid Glass, with the lens that slides between items.
    private var root: some View {
        TabView(selection: Binding(get: { nav.tab }, set: { nav.select($0) })) {
            ForEach(Route.tabs, id: \.self) { tab in stack(tab) }
        }
        .tint(Theme.accent)
        #if os(iOS)
        // It shrinks while scrolling down and comes back going up, with every item still showing.
        .onAppear { DockShrink.shared.install() }
        .onChange(of: nav.route) { _, _ in DockShrink.shared.set(small: false) }
        #endif
    }

    private func stack(_ tab: Route) -> some View {
        NavigationStack(path: Binding(get: { nav.paths[tab] ?? [] }, set: { nav.paths[tab] = $0 })) {
            page(tab)
                .navigationDestination(for: Route.self) { page($0) }
        }
        .tabItem { Label(tab.title, systemImage: tab.icon) }
        .tag(tab)
    }

    private func page(_ route: Route) -> some View {
        ZStack {
            Backdrop()
            content(route)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle(route.title)
        .navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(isPushed(route))
        .toolbar(route == .search ? .hidden : .automatic, for: .tabBar)
        .toolbar {
            if isPushed(route) {
                ToolbarItem(placement: .topBarLeading) { backButton }
            }
            if route == .home {
                ToolbarItem(placement: .topBarLeading) {
                    Image(systemName: "sparkle").font(.headline)
                }
            }
            // Always in this order, on every page: refresh, search, account.
            ToolbarItemGroup(placement: .topBarTrailing) {
                if showsRefresh(route) {
                    RefreshButton(kinds: route == .discover ? [nav.discoverKind] : nil)
                        .tint(Color.primary)
                }
                if showsShortcuts(route) {
                    Button { nav.go(.search) } label: { Image(systemName: "magnifyingglass") }
                        .tint(Color.primary)
                        .accessibilityLabel(L("بحث", "Search"))
                    Button { nav.go(.settings) } label: {
                        Text(String((store.account?.username ?? "M").prefix(1)).uppercased())
                            .font(.caption.bold())
                            .foregroundStyle(Color.primary)
                            .frame(width: 26, height: 26)
                            .background(Color.primary.opacity(0.16), in: Circle())
                    }
                    .accessibilityLabel(L("الإعدادات", "Settings"))
                }
            }
        }
    }

    private func isPushed(_ route: Route) -> Bool { !Route.tabs.contains(route) }

    /// Our own back button: the system one took its arrow from the bundle's language (Arabic),
    /// not from the one picked in the app. chevron.left and .right never mirror themselves.
    private var backButton: some View {
        Button { _ = nav.paths[nav.tab]?.popLast() } label: {
            Image(systemName: language == "en" ? "chevron.left" : "chevron.right")
                .font(.body.weight(.semibold))
        }
        .tint(Color.primary)
        .accessibilityLabel(L("رجوع", "Back"))
    }

    private func showsShortcuts(_ route: Route) -> Bool {
        route.isTab && route != .search && route != .settings
    }

    private func showsRefresh(_ route: Route) -> Bool {
        switch route {
        case .home, .discover, .library, .details, .section, .list: return true
        default: return false
        }
    }

    @ViewBuilder
    private func content(_ route: Route) -> some View {
        switch route {
        case .home: HomeView()
        case .discover: DiscoverView()
        case .library: LibraryView()
        case .search: SearchView()
        case .settings: SettingsView()
        case .grid(_, let items): Grid2(items: items)
        case .prefs(let page): SettingsPageView(page: page)
        case .section(let kind): SectionView(kind: kind)
        case .list(let kind, let filter): ItemGrid(kind: kind, filter: filter)
        case .details(let item): DetailsView(item: item)
        }
    }
}

struct RefreshButton: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var nav: Nav
    var kinds: [Kind]?

    var body: some View {
        Button { nav.refresh(store, kinds: kinds) } label: {
            if nav.refreshing { ProgressView().controlSize(.small) }
            else { Image(systemName: "arrow.clockwise") }
        }
        .foregroundStyle(.primary)
        .disabled(nav.refreshing)
        .accessibilityLabel(L("هات الجديد", "Check for new content"))
    }
}

/// Destination for any item: series and movies get a details page.
struct ItemLink<Content: View>: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var nav: Nav
    let item: MediaItem
    var queue: [MediaItem] = []
    @ViewBuilder var content: () -> Content

    var body: some View {
        Button(action: open, label: content)
            .buttonStyle(.plain)
            .hoverLift()
            .contextMenu { FavoriteButton(item: item) }
    }

    private func open() {
        if item.kind != .live { nav.go(.details(item)) }
        else if let video = store.playable(item) {
            store.play(video, queue: queue.compactMap { store.playable($0) })
        }
    }
}

struct ContinueCard: View {
    let saved: WatchProgress

    var body: some View {
        VStack(spacing: 8) {
            Color.primary.opacity(0.06)
                .frame(width: 124, height: 185)
                .overlay { RemoteImage(url: saved.item.image, placeholder: saved.item.kind.icon) }
                .overlay(alignment: .bottom) {
                    ProgressView(value: saved.fraction).tint(.white).padding(8)
                }
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            Text(saved.title).font(.caption).lineLimit(1)
        }
        .frame(width: 124)
    }
}
