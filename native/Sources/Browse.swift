import SwiftUI

/// Discover: pick a type and a category, then browse posters.
struct DiscoverView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var nav: Nav
    @State private var category: MediaCategory?

    private var kind: Kind { nav.discoverKind }
    private var library: Library { store.libraries[kind] ?? Library() }
    private var items: [MediaItem] {
        guard let category else { return library.items }
        return library.items.filter { $0.categoryID == category.id }
    }

    var body: some View {
        VStack(spacing: 10) {
            kindPicker
            Menu {
                Button(L("كل الأقسام", "All categories")) { category = nil }
                ForEach(library.categories) { item in Button(item.name) { category = item } }
            } label: {
                Label(category?.name ?? L("كل الأقسام", "All categories"), systemImage: "line.3.horizontal.decrease")
                    .lineLimit(1)
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.primary)
                    .bar(Capsule())
            }
            .tint(Color.primary)
            if store.loading.contains(kind) && library.items.isEmpty {
                ProgressView().frame(maxHeight: .infinity)
            } else if library.items.isEmpty {
                ContentUnavailableView {
                    Label(L("مفيش محتوى", "Nothing here"), systemImage: kind.icon)
                } description: {
                    Text(store.errors[kind] ?? "")
                } actions: {
                    Button(L("حاول تاني", "Try again")) { Task { await store.load(kind, force: true) } }
                }
            } else {
                Grid2(items: items).id(kind.rawValue + (category?.id ?? ""))
                    .refreshable { await nav.reload(store, kinds: [kind]) }
            }
        }
        .task(id: kind) { await store.load(kind) }
        .onChange(of: kind) { _, _ in category = nil }
    }

    /// Live, movies, series: drawn like the dock.
    private var kindPicker: some View {
        HStack(spacing: 0) {
            ForEach(Kind.allCases) { item in
                let selected = item == kind
                Button { nav.discoverKind = item } label: {
                    Text(item.title)
                        .font(.subheadline.weight(selected ? .semibold : .regular))
                        .foregroundStyle(Color.primary.opacity(selected ? 1 : 0.55))
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .background {
                            if selected { Capsule().fill(Color.primary.opacity(0.16)) }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? AccessibilityTraits.isSelected : [])
            }
        }
        .padding(4)
        .bar(Capsule())
        .padding(.horizontal)
    }
}

/// Library: what you are watching and what you saved.
struct LibraryView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var nav: Nav

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if !store.continueWatching.isEmpty {
                    Text(L("كمّل المشاهدة", "Continue watching")).font(.title3.bold()).padding(.horizontal)
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 14) {
                            ForEach(store.continueWatching) { saved in
                                Button { store.resume(saved) } label: { ContinueCard(saved: saved) }
                                    .buttonStyle(.plain)
                            }
                        }
                        .padding(.horizontal)
                    }
                }
                Text(L("المفضلة", "Favorites")).font(.title3.bold()).padding(.horizontal)
                if store.favorites.isEmpty {
                    Text(L("لسه ما ضفتش حاجة. دوس مطوّل على أي بوستر.", "Nothing yet. Long-press any poster."))
                        .foregroundStyle(.secondary).padding(.horizontal)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 105, maximum: 170), spacing: 12)], spacing: 16) {
                    ForEach(store.favorites.map { store.current($0) }) { item in ItemLink(item: item) { Poster(item: item) } }
                }
                .padding(.horizontal)
            }
            .padding(.vertical)
        }
        .refreshable { await nav.reload(store) }
        .task { await store.syncNow() }
    }
}
