import SwiftUI

struct MainView: View {
    @EnvironmentObject var store: Store
    @StateObject private var nav = Nav()
    @AppStorage("lang") private var language = "ar"
    /// A tab is built the first time it is opened.
    @State private var opened: Set<Route> = [.home]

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

    /// Our own dock over the tab stacks: thin, fixed in place, dark glass.
    private var root: some View {
        ZStack(alignment: .bottom) {
            ForEach(Route.tabs.filter { opened.contains($0) }, id: \.self) { tab in
                stack(tab)
                    .opacity(tab == nav.tab ? 1 : 0)
                    .allowsHitTesting(tab == nav.tab)
                    .accessibilityHidden(tab != nav.tab)
                    .zIndex(tab == nav.tab ? 1 : 0)
            }
            if nav.route != .search { dock }
        }
        .onChange(of: nav.tab) { _, tab in opened.insert(tab) }
    }

    private var dock: some View {
        HStack(spacing: 0) {
            ForEach(Route.tabs, id: \.self) { tab in
                let selected = nav.tab == tab
                Button { nav.select(tab) } label: {
                    VStack(spacing: 2) {
                        Image(systemName: selected ? tab.icon : tab.dockIcon)
                            .font(.system(size: 18))
                            .frame(height: 22)
                        Text(tab.title)
                            .font(.system(size: 10, weight: selected ? .semibold : .regular))
                            .lineLimit(1)
                    }
                    .foregroundStyle(selected ? Color.primary : Theme.idle)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? AccessibilityTraits.isSelected : [])
            }
        }
        .frame(height: 54)
        .liquidGlass(Capsule(style: .continuous))
        .padding(.horizontal, 36)
        .zIndex(2)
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
        .toolbar {
            if isPushed(route) {
                ToolbarItem(placement: .topBarLeading) {
                    backButton.frame(width: 44, height: 44).liquidGlass(Circle())
                }
                .ownBackground()
            }
            if route == .home {
                ToolbarItem(placement: .topBarLeading) {
                    Image(systemName: "sparkle").font(.headline)
                        .frame(width: 44, height: 44)
                        .liquidGlass(Circle())
                }
                .ownBackground()
            }
            if showsRefresh(route) || showsShortcuts(route) {
                ToolbarItem(placement: .topBarTrailing) { topButtons(route) }
                    .ownBackground()
            }
        }
    }

    /// Always in this order, on every page: refresh, search, account.
    private func topButtons(_ route: Route) -> some View {
        HStack(spacing: 0) {
            if showsRefresh(route) {
                RefreshButton(kinds: route == .discover ? [nav.discoverKind] : nil)
                    .frame(width: 44, height: 44)
            }
            if showsShortcuts(route) {
                Button { nav.go(.search) } label: {
                    Image(systemName: "magnifyingglass").frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(L("بحث", "Search"))
                Button { nav.go(.settings) } label: {
                    Text(String((store.account?.username ?? "M").prefix(1)).uppercased())
                        .font(.caption.bold())
                        .frame(width: 26, height: 26)
                        .background(Color.primary.opacity(0.14), in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(L("الإعدادات", "Settings"))
            }
        }
        .buttonStyle(.plain)
        .font(.body.weight(.semibold))
        .foregroundStyle(Color.primary)
        .padding(.horizontal, 4)
        .liquidGlass(Capsule(style: .continuous))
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
