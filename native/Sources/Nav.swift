import SwiftUI

enum Route: Hashable {
    case home, search, settings, discover, library
    case section(Kind)
    case list(Kind, Filter)
    case details(MediaItem)
    case grid(String, [MediaItem])
    case prefs(SettingsPage)

    var isTab: Bool {
        switch self {
        case .home, .search, .settings, .discover, .library, .section: return true
        case .list, .details, .grid, .prefs: return false
        }
    }

    var title: String {
        switch self {
        case .home: return L("الرئيسية", "Home")
        case .discover: return L("استكشف", "Discover")
        case .library: return L("مكتبتي", "Library")
        case .search: return L("بحث", "Search")
        case .settings: return L("الإعدادات", "Settings")
        case .section(let kind): return kind.title
        case .list(_, let filter): return filter.title
        case .details(let item): return item.name
        case .grid(let title, _): return title
        case .prefs(let page): return page.title
        }
    }

    var icon: String {
        switch self {
        case .home: return "house.fill"
        case .discover: return "safari.fill"
        case .library: return "books.vertical.fill"
        case .search: return "magnifyingglass"
        case .settings: return "gearshape.fill"
        case .section(let kind): return kind.icon
        case .list(let kind, _): return kind.icon
        case .details(let item): return item.kind.icon
        case .grid: return "square.grid.2x2"
        case .prefs(let page): return page.icon
        }
    }

    /// Outlined glyphs for the floating dock: thinner strokes than the filled tab icons.
    var dockIcon: String {
        switch self {
        case .home: return "house"
        case .discover: return "safari"
        case .library: return "books.vertical"
        case .settings: return "gearshape"
        default: return icon
        }
    }

    var colors: [Color] {
        switch self {
        case .home, .discover, .library: return Theme.home
        case .search: return Theme.search
        case .settings: return Theme.settings
        case .section(let kind), .list(let kind, _): return Theme.colors(kind)
        case .details(let item): return Theme.colors(item.kind)
        case .grid, .prefs: return Theme.home
        }
    }

    /// Pages reached from the tab bar. Search sits in the top bar instead.
    static let tabs: [Route] = [.home, .discover, .library, .settings]
}

/// Each tab has its own system navigation stack, so pushing and going back are the native ones.
@MainActor
final class Nav: ObservableObject {
    @Published var tab: Route = .home
    @Published var paths: [Route: [Route]] = [:]
    /// Discover's Live / Movies / Series pick, kept here so the top bar refreshes the right list.
    @Published var discoverKind: Kind = .movie
    /// Bumped by the refresh button so an open series reloads its episodes.
    @Published private(set) var tick = 0
    @Published private(set) var refreshing = false
    @Published var toast = ""

    var route: Route { paths[tab]?.last ?? tab }

    /// True when the page on screen was pushed from a tab root, so the bar shows a back chevron.
    var canGoBack: Bool { !(paths[tab] ?? []).isEmpty }

    func back() {
        guard var stack = paths[tab], !stack.isEmpty else { return }
        stack.removeLast()
        paths[tab] = stack
    }

    static let motion = Animation.spring(response: 0.45, dampingFraction: 0.88)

    func go(_ route: Route) {
        if Route.tabs.contains(route) {
            select(route)
        } else if route != self.route {
            paths[tab, default: []].append(route)
        }
    }

    /// Choosing the tab that is already open returns to its first page.
    func select(_ tab: Route) {
        if tab == self.tab { paths[tab] = [] } else { self.tab = tab }
    }

    func refresh(_ store: Store, kinds: [Kind]? = nil) {
        Task { await reload(store, kinds: kinds) }
    }

    /// Fetches what is new for the page on screen. Runs in its own task, so leaving the page
    /// or letting go of pull-to-refresh does not cancel the requests half way.
    func reload(_ store: Store, kinds: [Kind]? = nil) async {
        guard !refreshing else { return }
        refreshing = true
        let route = self.route
        let wanted: [Kind]
        if let kinds {
            wanted = kinds
        } else {
            switch route {
            case .home: wanted = [.movie, .series]
            case .section(let kind), .list(let kind, _): wanted = [kind]
            case .details(let item): wanted = [item.kind]
            case .library: wanted = []
            case .search, .settings, .discover, .grid, .prefs: wanted = Kind.allCases
            }
        }
        await Task {
            if case .details = route { tick += 1 }
            var failure = ""
            for kind in wanted {
                await store.load(kind, force: true)
                if let error = store.errors[kind] { failure = error }
            }
            if route == .home || route == .library {
                await store.syncNow(force: true)
            }
            if route == .home { await store.buildHome() }
            refreshing = false
            show(failure.isEmpty ? L("المحتوى اتحدث ✓", "Content updated ✓") : failure)
        }.value
    }

    private func show(_ message: String) {
        toast = message
        Task {
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if toast == message { toast = "" }
        }
    }
}
