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

/// The sections of one kind: a list of rounded rows, the way Settings groups things.
struct SectionView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var nav: Nav
    let kind: Kind
    @State private var search = ""

    private var library: Library { store.libraries[kind] ?? Library() }

    var body: some View {
        VStack(spacing: 0) {
            TopBar()
            VStack(spacing: 12) {
                SearchField(prompt: L("دوّر في ", "Search ") + kind.title, text: $search)
                content.frame(maxHeight: .infinity)
            }
        }
        .task(id: store.account?.username) { await store.load(kind) }
    }

    @ViewBuilder
    private var content: some View {
        if !search.isEmpty {
            SearchResults(items: library.items, query: search)
        } else if library.items.isEmpty {
            if store.loading.contains(kind) {
                ProgressView(L("بيحمّل…", "Loading…")).frame(maxHeight: .infinity)
            } else {
                VStack(spacing: 12) {
                    Image(systemName: kind.icon).font(.system(size: 34)).foregroundStyle(Theme.dimText)
                    Text(L("مفيش محتوى", "Nothing here")).font(.system(size: 17, weight: .semibold))
                    if let error = store.errors[kind] {
                        Text(error).font(.footnote).foregroundStyle(Theme.dimText).multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        } else {
            categoryList
        }
    }

    private var categoryList: some View {
        let counts = Dictionary(grouping: library.items, by: { $0.categoryID }).mapValues { $0.count }
        return ScrollView {
            VStack(spacing: 0) {
                tile(.all, "square.grid.2x2.fill", library.items.count)
                separator
                tile(.favorites, "heart.fill", store.favorites.filter { $0.kind == kind }.count)
                if kind != .live {
                    separator
                    tile(.recent, "sparkles", nil)
                }
                ForEach(library.categories) { category in
                    separator
                    tile(.category(category), kind.icon, counts[category.id] ?? 0)
                }
            }
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.surface))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Theme.line.opacity(0.7), lineWidth: 1))
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 120)
        }
        .refreshable { await nav.reload(store, kinds: [kind]) }
    }

    private var separator: some View {
        Rectangle().fill(Theme.line.opacity(0.8)).frame(height: 1).padding(.leading, 56)
    }

    private func tile(_ filter: Filter, _ icon: String, _ count: Int?) -> some View {
        Button { nav.go(.list(kind, filter)) } label: {
            HStack(spacing: 13) {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Theme.accent)
                    .frame(width: 30, height: 30)
                    .overlay {
                        Image(systemName: icon).font(.system(size: 14, weight: .semibold)).foregroundStyle(.white)
                    }
                Text(filter.title).font(.system(size: 16, weight: .medium)).lineLimit(1)
                Spacer(minLength: 8)
                if let count {
                    Text("\(count)").font(.system(size: 14)).foregroundStyle(Theme.dimText)
                }
                Image(systemName: "chevron.forward")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.dimText)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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
        VStack(spacing: 10) {
            TopBar()
            SearchField(prompt: L("دوّر هنا", "Search here"), text: $search)
            if search.isEmpty { PosterGrid(items: items) }
            else { SearchResults(items: items, query: search) }
        }
        .task { await store.load(kind) }
    }
}
