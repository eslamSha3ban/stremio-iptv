import SwiftUI

enum Filter: Hashable {
    case all, favorites, recent
    case category(MediaCategory)
    var title: String {
        switch self {
        case .all: return L("الكل", "All")
        case .favorites: return L("المفضلة", "Favorites")
        case .recent: return L("أُضيف حديثاً", "Recently added")
        case .category(let c): return c.name
        }
    }
}

struct SectionView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var nav: Nav
    let kind: Kind
    @State private var search = ""

    private var library: Library { store.libraries[kind] ?? Library() }

    var body: some View {
        VStack(spacing: 10) {
            SearchField(prompt: L("دوّر في ", "Search ") + kind.title, text: $search)
            content.frame(maxHeight: .infinity)
        }
        .task(id: store.account?.username) { await store.load(kind) }
    }

    @ViewBuilder
    private var content: some View {
        if !search.isEmpty {
            SearchResults(items: library.items, query: search)
        } else if library.items.isEmpty {
            if store.loading.contains(kind) {
                ProgressView(L("بيحمّل…", "Loading…"))
            } else {
                ContentUnavailableView {
                    Label(L("مفيش محتوى", "Nothing here"), systemImage: kind.icon)
                } description: {
                    Text(store.errors[kind] ?? "")
                } actions: {
                    Button(L("حاول تاني", "Try again")) { Task { await store.load(kind, force: true) } }
                }
            }
        } else {
            categoryList
        }
    }

    private var categoryList: some View {
        let counts = Dictionary(grouping: library.items, by: { $0.categoryID }).mapValues { $0.count }
        return ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 12)], spacing: 12) {
                tile(.all, "square.grid.2x2.fill", library.items.count, 0)
                tile(.favorites, "heart.fill", store.favorites.filter { $0.kind == kind }.count, 1)
                if kind != .live { tile(.recent, "sparkles", nil, 2) }
                ForEach(Array(library.categories.enumerated()), id: \.element.id) { offset, category in
                    tile(.category(category), kind.icon, counts[category.id] ?? 0, offset + 3)
                }
            }
            .padding()
        }
        .refreshable { await nav.reload(store, kinds: [kind]) }
    }

    private func tile(_ filter: Filter, _ icon: String, _ count: Int?, _ number: Int) -> some View {
        let colors = Theme.palette[number % Theme.palette.count]
        return Button { nav.go(.list(kind, filter)) } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Image(systemName: icon).font(.title2.bold())
                    Spacer()
                    if let count { Text("\(count)").font(.caption.bold()).opacity(0.85) }
                }
                Text(filter.title)
                    .font(.subheadline.bold())
                    .multilineTextAlignment(.leading)
                    .lineLimit(2, reservesSpace: true)
            }
            .foregroundStyle(.white)
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(.white.opacity(0.28)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverLift()
    }
}

struct ItemGrid: View {
    @EnvironmentObject var store: Store
    let kind: Kind
    let filter: Filter
    @State private var search = ""

    private var items: [MediaItem] {
        let all = store.libraries[kind]?.items ?? []
        switch filter {
        case .all: return all
        case .favorites: return store.favorites.filter { $0.kind == kind }
        case .recent: return Array(all.sorted { $0.added > $1.added }.prefix(150))
        case .category(let c): return all.filter { $0.categoryID == c.id }
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            #if os(macOS)
            Text(filter.title).font(.title2.bold()).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal)
            #endif
            SearchField(prompt: L("دوّر هنا", "Search here"), text: $search)
            if search.isEmpty { Grid2(items: items) }
            else { SearchResults(items: items, query: search) }
        }
        .task { await store.load(kind) }
    }
}

struct Grid2: View {
    let items: [MediaItem]

    var body: some View {
        if items.isEmpty {
            ContentUnavailableView(L("مفيش نتايج", "No results"), systemImage: "magnifyingglass")
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 105, maximum: 170), spacing: 12)], spacing: 16) {
                    ForEach(items) { item in
                        ItemLink(item: item, queue: item.kind == .live ? items : []) { Poster(item: item) }
                    }
                }
                .padding()
            }
        }
    }
}
