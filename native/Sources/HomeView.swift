import SwiftUI

struct HomeView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var nav: Nav

    private var loadedCount: Int {
        (store.libraries[.movie]?.items.count ?? 0) + (store.libraries[.series]?.items.count ?? 0)
    }

    var body: some View {
        VStack(spacing: 0) {
            TopBar()
            GeometryReader { geo in
                // Two and a half cards across the row, the way the reference sizes them.
                let card = max(120, (geo.size.width - 32 - 20) / 2.5)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 26) {
                        if !store.continueWatching.isEmpty { continueRow(card) }
                        rail(L("التريند: أفلام", "Trending – Movie"), store.home.trendingMovies, card)
                        rail(L("التريند: مسلسلات", "Trending – Series"), store.home.trendingSeries, card)
                        rail(L("أفلام جديدة", "New – Movie"), store.home.newMovies, card)
                        rail(L("مسلسلات جديدة", "New – Series"), store.home.newSeries, card)
                        rail(L("الأعلى تقييماً", "Top Rated"), store.home.topMovies, card)
                        ForEach(Kind.allCases) { kind in
                            rail(L("المفضلة • ", "Library • ") + kind.title,
                                 store.favorites.filter { $0.kind == kind }, card)
                        }
                        if !store.loading.isEmpty {
                            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 20)
                        }
                    }
                    .padding(.top, 6)
                    .padding(.bottom, 120)
                }
                .refreshable { await nav.reload(store) }
            }
        }
        .onAppear { Task { await store.syncNow() } }
        .task(id: store.account?.username) {
            await store.load(.movie)
            await store.load(.series)
            await store.buildHome()
        }
        .onChange(of: loadedCount) { _, _ in Task { await store.buildHome() } }
    }

    private func header(_ title: String, seeAll: @escaping () -> Void) -> some View {
        HStack(alignment: .center) {
            Text(title)
                .font(.system(size: 20, weight: .bold))
                .lineLimit(1)
            Spacer(minLength: 8)
            SeeAllButton(action: seeAll)
        }
        .padding(.horizontal, 16)
    }

    private func continueRow(_ card: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            header(L("كمّل المشاهدة", "Continue Watching")) { nav.go(.library) }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 10) {
                    ForEach(store.continueWatching) { saved in
                        Button { store.resume(saved) } label: { ContinueCard(saved: saved, width: card) }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(L("شيل من القايمة", "Remove from list"), role: .destructive) {
                                    store.removeProgress(itemID: saved.item.id)
                                }
                            }
                    }
                }
                .padding(.horizontal, 16)
            }
        }
    }

    @ViewBuilder
    private func rail(_ title: String, _ list: [MediaItem], _ card: CGFloat) -> some View {
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                header(title) { nav.go(.grid(title, list)) }
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 10) {
                        ForEach(list) { item in
                            ItemLink(item: item) { Poster(item: item, width: card) }
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
    }
}
