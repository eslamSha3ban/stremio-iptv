import SwiftUI

struct HomeView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var nav: Nav

    private var loadedCount: Int {
        (store.libraries[.movie]?.items.count ?? 0) + (store.libraries[.series]?.items.count ?? 0)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                if !store.continueWatching.isEmpty { continueRow }
                row(L("التريند: أفلام", "Trending movies"), store.home.trendingMovies)
                row(L("التريند: مسلسلات", "Trending series"), store.home.trendingSeries)
                row(L("أحدث الأفلام", "New movies"), store.home.newMovies)
                row(L("أحدث المسلسلات", "New series"), store.home.newSeries)
                row(L("الأعلى تقييماً", "Top rated"), store.home.topMovies)
                ForEach(Kind.allCases) { kind in
                    row(L("المفضلة • ", "Favorites • ") + kind.title, store.favorites.filter { $0.kind == kind })
                }
                if !store.loading.isEmpty { ProgressView().frame(maxWidth: .infinity) }
            }
            .padding(.top, 8)
            .padding(.bottom, 30)
        }
        .refreshable {
            await store.stremioSync(force: true)
            await store.syncNow()
            await store.load(.movie, force: true)
            await store.load(.series, force: true)
            await store.buildHome()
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
        HStack {
            Text(title).font(.title2.bold()).lineLimit(1)
            Spacer()
            Button(action: seeAll) {
                Label(L("الكل", "See All"), systemImage: "chevron.forward")
                    .labelStyle(.titleAndIcon)
                    .font(.subheadline.bold())
                    .padding(.horizontal, 14).padding(.vertical, 8)
                    .glass(Capsule(), interactive: true, tint: Theme.accent.opacity(0.22))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal)
    }

    private var continueRow: some View {
        VStack(alignment: .leading, spacing: 12) {
            header(L("كمّل المشاهدة", "Continue Watching")) { nav.go(.library) }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(store.continueWatching) { saved in
                        Button { store.resume(saved) } label: { ContinueCard(saved: saved) }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(L("شيل من القايمة", "Remove from list"), role: .destructive) {
                                    store.removeProgress(itemID: saved.item.id)
                                }
                            }
                    }
                }
                .padding(.horizontal)
            }
        }
    }

    @ViewBuilder
    private func row(_ title: String, _ list: [MediaItem]) -> some View {
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                header(title) { nav.go(.grid(title, list)) }
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(list) { item in
                            ItemLink(item: item, queue: list) { Poster(item: item).frame(width: 124) }
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
    }
}
