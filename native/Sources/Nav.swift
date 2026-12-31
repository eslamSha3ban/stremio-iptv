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

    /// Pages reached from the tab bar. On the iPhone search sits in the top bar instead.
    #if os(macOS)
    static let tabs: [Route] = [.home, .section(.live), .section(.movie), .section(.series), .search, .settings]
    #else
    static let tabs: [Route] = [.home, .discover, .library, .settings]
    #endif
}

/// Browser-like history: every page visited can be reached again with back and forward.
@MainActor
final class Nav: ObservableObject {
    struct Entry {
        let route: Route
        /// The tab this page was opened from.
        let tab: Route
        /// Tab pages keep one identity, so switching tabs keeps their scroll position.
        let key: AnyHashable
    }

    struct Page: Identifiable {
        let id: AnyHashable
        let route: Route
        let tab: Route
        let position: Int
    }

    private static func entry(_ route: Route, from tab: Route) -> Entry {
        if Route.tabs.contains(route) { return Entry(route: route, tab: route, key: AnyHashable(route)) }
        return Entry(route: route, tab: tab, key: AnyHashable(UUID()))
    }

    @Published private(set) var entries = [Nav.entry(.home, from: .home)]
    @Published private(set) var index = 0
    /// Bumped by the refresh button so an open series reloads its episodes.
    @Published private(set) var tick = 0
    @Published private(set) var refreshing = false
    @Published var toast = ""

    var route: Route { entries[index].route }
    var tab: Route { entries[index].tab }
    var canGoBack: Bool { index > 0 }
    var canGoForward: Bool { index < entries.count - 1 }

    static let motion = Animation.spring(response: 0.45, dampingFraction: 0.88)

    /// Tab pages stay alive; other pages only while they are one or two steps away.
    var alive: [Page] {
        var pages: [AnyHashable: Page] = [:]
        var order: [AnyHashable] = []
        for (offset, entry) in entries.enumerated() {
            let position = offset - index
            guard abs(position) <= 2 || Route.tabs.contains(entry.route) else { continue }
            if let known = pages[entry.key], abs(known.position) <= abs(position) { continue }
            if pages[entry.key] == nil { order.append(entry.key) }
            pages[entry.key] = Page(id: entry.key, route: entry.route, tab: entry.tab, position: position)
        }
        return order.compactMap { pages[$0] }
    }

    func go(_ route: Route) {
        guard route != self.route else { return }
        withAnimation(Self.motion) {
            entries.removeSubrange((index + 1)...)
            entries.append(Self.entry(route, from: tab))
            if entries.count > 40 { entries.removeFirst() }
            index = entries.count - 1
        }
    }

    func back() { if canGoBack { withAnimation(Self.motion) { index -= 1 } } }
    func forward() { if canGoForward { withAnimation(Self.motion) { index += 1 } } }

    /// Fetches what is new for the page on screen.
    func refresh(_ store: Store) {
        guard !refreshing else { return }
        refreshing = true
        let route = self.route
        let kinds: [Kind]
        switch route {
        case .home: kinds = [.movie, .series]
        case .section(let kind), .list(let kind, _): kinds = [kind]
        case .details(let item): kinds = [item.kind]
        case .search, .settings, .discover, .library, .grid, .prefs: kinds = Kind.allCases
        }
        Task {
            if case .details = route { tick += 1 }
            var failure = ""
            for kind in kinds {
                await store.load(kind, force: true)
                if let error = store.errors[kind] { failure = error }
            }
            if route == .home {
                await store.syncNow()
                await store.buildHome()
            }
            refreshing = false
            toast = failure.isEmpty ? L("المحتوى اتحدث ✓", "Content updated ✓") : failure
            let shown = toast
            try? await Task.sleep(nanoseconds: 2_500_000_000)
            if toast == shown { toast = "" }
        }
    }
}
