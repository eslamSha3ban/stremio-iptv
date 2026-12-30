import SwiftUI

struct MainView: View {
    @EnvironmentObject var store: Store
    @StateObject private var nav = Nav()
    @Namespace private var pill

    var body: some View {
        root
            .overlay(alignment: .bottom) {
                if !nav.toast.isEmpty {
                    Text(nav.toast).font(.callout.bold())
                        .padding(.horizontal, 18).padding(.vertical, 10)
                        .glass(Capsule())
                        .padding(.bottom, 90)
                        .transition(.opacity)
                }
            }
            .animation(Nav.motion, value: nav.toast)
            .environmentObject(nav)
    }

    #if os(macOS)
    private var root: some View {
        ZStack {
            Backdrop(colors: nav.route.colors)
            pages(nav.alive, current: { $0.position == 0 })
                .safeAreaInset(edge: .top, spacing: 0) { topBar }
        }
    }
    #else
    /// The system tab bar, which carries the real Liquid Glass.
    private var root: some View {
        TabView(selection: Binding(get: { nav.tab }, set: { nav.go($0) })) {
            ForEach(Route.tabs, id: \.self) { tab in
                let own = nav.alive.filter { $0.tab == tab }
                // A tab in the background keeps showing its last page.
                let shown = own.first { $0.position == 0 }?.id ?? own.min { abs($0.position) < abs($1.position) }?.id
                ZStack {
                    Backdrop(colors: tab == nav.tab ? nav.route.colors : tab.colors)
                    pages(own, current: { $0.id == shown })
                        .safeAreaInset(edge: .top, spacing: 0) { topBar }
                }
                .tabItem { Label(tab.title, systemImage: tab.icon) }
                .tag(tab)
            }
        }
        .tint(nav.tab.colors[0])
    }
    #endif

    private func pages(_ list: [Nav.Page], current: @escaping (Nav.Page) -> Bool) -> some View {
        ZStack {
            ForEach(list) { page in
                let shown = current(page)
                content(page.route)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .offset(x: shown ? 0 : page.position < 0 ? -24 : 32)
                    .opacity(shown ? 1 : 0)
                    .allowsHitTesting(shown)
                    .accessibilityHidden(!shown)
                    .zIndex(shown ? 1 : 0)
                    .transition(.offset(x: 32).combined(with: .opacity))
            }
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

    private var topBar: some View {
        ZStack {
            Text(nav.route.title).font(.headline).lineLimit(1).padding(.horizontal, 100)
            HStack(spacing: 10) {
                if nav.canGoBack && !nav.route.isTab {
                    barButton("chevron.backward", L("رجوع", "Back"), true) { nav.back() }
                } else {
                    Image(systemName: "sparkle").font(.title2.bold()).foregroundStyle(Theme.accent)
                        .frame(width: 40, height: 40).glass(Circle())
                }
                Spacer()
                Button { nav.go(.settings) } label: {
                    Text(String((store.account?.username ?? "M").prefix(1)).uppercased())
                        .font(.headline)
                        .frame(width: 32, height: 32)
                        .background(Theme.accent, in: Circle())
                        .padding(3)
                        .glass(Circle(), interactive: true)
                }
                .buttonStyle(.plain)
                barButton("magnifyingglass", L("بحث", "Search"), true) { nav.go(.search) }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func barButton(_ icon: String, _ label: String, _ enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .bold))
                .frame(width: 36, height: 36)
                .contentShape(Circle())
                .glass(Circle(), interactive: true)
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.35)
        .help(label)
        .accessibilityLabel(label)
    }

    private var refreshButton: some View {
        Button { nav.refresh(store) } label: {
            Group {
                if nav.refreshing { ProgressView().controlSize(.small) }
                else { Image(systemName: "arrow.clockwise").font(.system(size: 15, weight: .bold)) }
            }
            .frame(width: 36, height: 36)
            .contentShape(Circle())
            .glass(Circle(), interactive: true)
        }
        .buttonStyle(.plain)
        .help(L("هات الجديد", "Check for new content"))
    }

    #if os(macOS)
    private var tabBar: some View {
        HStack(spacing: 2) {
            ForEach(Route.tabs, id: \.self) { tab in tabButton(tab) }
        }
        .padding(5)
        .glass(Capsule())
    }

    private func tabButton(_ tab: Route) -> some View {
        let selected = nav.tab == tab
        return Button { nav.go(tab) } label: {
            HStack(spacing: 6) {
                Image(systemName: tab.icon)
                Text(tab.title)
            }
            .font(.system(size: 13, weight: .semibold))
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .foregroundStyle(selected ? Color.white : Color.white.opacity(0.65))
            .background {
                if selected {
                    Capsule()
                        .fill(LinearGradient(colors: tab.colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                        .matchedGeometryEffect(id: "pill", in: pill)
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
    #endif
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
            Color.white.opacity(0.06)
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
