import SwiftUI

/// Where the three dropdown capsules sit, so a list can open right under the one that was tapped.
struct DropdownKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// Discover: three capsules over a grid of posters, the way the reference lays it out.
struct DiscoverView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var nav: Nav
    @State private var kind: Kind = .movie
    @State private var source = "NexoTV"
    @State private var genre: MediaCategory?
    @State private var open: String?
    @State private var anchors: [String: CGRect] = [:]

    private var library: Library { store.libraries[kind] ?? Library() }
    private var sources: [String] { ["NexoTV"] }
    private var allGenres: String { L("كل الأنواع", "All genres") }
    private var items: [MediaItem] {
        guard let genre else { return library.items }
        return library.items.filter { $0.categoryID == genre.id }
    }

    var body: some View {
        VStack(spacing: 0) {
            TopBar()
            dropdowns
            content
        }
        .coordinateSpace(name: "discover")
        .onPreferenceChange(DropdownKey.self) { anchors.merge($0) { _, new in new } }
        .overlay(alignment: .topLeading) { popover }
        .task(id: kind) { await store.load(kind) }
        .onChange(of: kind) { _, _ in genre = nil }
    }

    private var dropdowns: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                capsule("type", kind.title)
                capsule("source", source)
                capsule("genre", genre?.name ?? allGenres)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
        }
        .defaultScrollAnchor(.leading)
    }

    private func capsule(_ id: String, _ title: String) -> some View {
        DropdownCapsule(title: title, open: open == id) {
            withAnimation(Nav.motion) { open = open == id ? nil : id }
        }
        .background(GeometryReader { proxy in
            Color.clear.preference(key: DropdownKey.self,
                                   value: [id: proxy.frame(in: .named("discover"))])
        })
    }

    @ViewBuilder
    private var content: some View {
        if store.loading.contains(kind) && library.items.isEmpty {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if library.items.isEmpty {
            VStack(spacing: 14) {
                Image(systemName: kind.icon).font(.system(size: 34)).foregroundStyle(Theme.dimText)
                Text(L("مفيش محتوى", "Nothing here")).font(.system(size: 17, weight: .semibold))
                if let error = store.errors[kind] {
                    Text(error).font(.footnote).foregroundStyle(Theme.dimText).multilineTextAlignment(.center)
                }
                Button(L("حاول تاني", "Try again")) { Task { await store.load(kind, force: true) } }
                    .font(.system(size: 15, weight: .semibold))
                    .padding(.horizontal, 18).padding(.vertical, 10)
                    .background(Capsule().fill(Theme.raised))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(24)
        } else {
            PosterGrid(items: items)
                .id(kind.rawValue + (genre?.id ?? ""))
                .refreshable { await nav.reload(store, kinds: [kind]) }
        }
    }

    @ViewBuilder
    private var popover: some View {
        if let open, let rect = anchors[open] {
            GeometryReader { geo in
                ZStack(alignment: .topLeading) {
                    Color.black.opacity(0.001)
                        .ignoresSafeArea()
                        .onTapGesture { withAnimation(Nav.motion) { self.open = nil } }
                    ScrollView {
                        VStack(spacing: 0) { optionsList(open) }
                    }
                    .frame(width: 210)
                    .frame(maxHeight: 330)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.raised))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(Theme.line, lineWidth: 1))
                    .shadow(color: .black.opacity(0.45), radius: 24, x: 0, y: 10)
                    .offset(x: max(12, min(rect.minX, geo.size.width - 222)), y: rect.maxY + 6)
                    .transition(.opacity.combined(with: .scale(scale: 0.97, anchor: .top)))
                }
            }
        }
    }

    private func options(_ id: String) -> [String] {
        switch id {
        case "type": return Kind.allCases.map { $0.title }
        case "source": return sources
        default: return [allGenres] + library.categories.map { $0.name }
        }
    }

    private func current(_ id: String) -> String {
        switch id {
        case "type": return kind.title
        case "source": return source
        default: return genre?.name ?? allGenres
        }
    }

    private func choose(_ id: String, _ value: String) {
        switch id {
        case "type":
            if let match = Kind.allCases.first(where: { $0.title == value }) { kind = match }
        case "source":
            source = value
        default:
            genre = value == allGenres ? nil : library.categories.first { $0.name == value }
        }
        withAnimation(Nav.motion) { open = nil }
    }

    @ViewBuilder
    private func optionsList(_ id: String) -> some View {
        let list = options(id)
        ForEach(Array(list.enumerated()), id: \.offset) { index, option in
            Button { choose(id, option) } label: {
                HStack(spacing: 10) {
                    Text(option).font(.system(size: 15, weight: .medium)).lineLimit(1)
                    Spacer(minLength: 8)
                    if option == current(id) {
                        Image(systemName: "checkmark").font(.system(size: 13, weight: .bold))
                    }
                }
                .foregroundStyle(option == current(id) ? Theme.accent : Color.primary)
                .padding(.horizontal, 16)
                .padding(.vertical, 13)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if index < list.count - 1 {
                Rectangle().fill(Theme.line.opacity(0.8)).frame(height: 1).padding(.leading, 16)
            }
        }
    }
}

/// Library: what you are watching and what you saved.
struct LibraryView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var nav: Nav

    var body: some View {
        VStack(spacing: 0) {
            TopBar()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if !store.continueWatching.isEmpty {
                        Text(L("كمّل المشاهدة", "Continue Watching"))
                            .font(.system(size: 20, weight: .bold))
                            .padding(.horizontal, 16)
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 10) {
                                ForEach(store.continueWatching) { saved in
                                    Button { store.resume(saved) } label: { ContinueCard(saved: saved, width: 200) }
                                        .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }
                    Text(L("المكتبة", "Library"))
                        .font(.system(size: 20, weight: .bold))
                        .padding(.horizontal, 16)
                    if store.favorites.isEmpty {
                        Text(L("لسه ما ضفتش حاجة. دوس مطوّل على أي بوستر.",
                               "Nothing yet. Long-press any poster."))
                            .font(.system(size: 15))
                            .foregroundStyle(Theme.dimText)
                            .padding(.horizontal, 16)
                    } else {
                        PosterGrid(items: store.favorites.map { store.current($0) })
                    }
                }
                .padding(.top, 6)
                .padding(.bottom, 120)
            }
            .refreshable { await nav.reload(store) }
        }
        .task { await store.syncNow() }
    }
}

/// Three columns of posters, the grid both Discover and the pushed lists use.
struct PosterGrid: View {
    let items: [MediaItem]
    var columns = 3

    var body: some View {
        GeometryReader { geo in
            let spacing: CGFloat = 10
            let width = max(60, (geo.size.width - 32 - spacing * CGFloat(columns - 1)) / CGFloat(columns))
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(width), spacing: spacing), count: columns),
                          spacing: 14) {
                    ForEach(items) { item in
                        ItemLink(item: item) { Poster(item: item, width: width) }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 10)
                .padding(.bottom, 120)
            }
        }
    }
}

/// A pushed page that shows one row's worth of cards.
struct GridPage: View {
    let title: String
    let items: [MediaItem]

    var body: some View {
        VStack(spacing: 0) {
            TopBar()
            if items.isEmpty {
                Text(L("مفيش نتايج", "No results"))
                    .foregroundStyle(Theme.dimText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                PosterGrid(items: items)
            }
        }
    }
}
