import SwiftUI

struct HomeView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var nav: Nav
    @State private var heroIndex = 0

    private var loadedCount: Int {
        (store.libraries[.movie]?.items.count ?? 0) + (store.libraries[.series]?.items.count ?? 0)
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 26) {
                hero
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
            .padding(.bottom, 30)
        }
        .refreshable {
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

    // MARK: Hero

    @ViewBuilder
    private var hero: some View {
        let picks = store.home.hero
        if !picks.isEmpty {
            let item = picks[heroIndex % picks.count]
            let backdrop = store.home.backdrops[item.id] ?? ""
            Color.black.opacity(0.3)
                .frame(height: 440)
                .overlay {
                    RemoteImage(url: backdrop.isEmpty ? item.image : backdrop, placeholder: item.kind.icon, size: 1400)
                        .id(item.id)
                        .transition(.opacity)
                }
                .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                .overlay {
                    LinearGradient(colors: [.clear, .black.opacity(0.25), Color(red: 0.03, green: 0.03, blue: 0.07)],
                                   startPoint: .top, endPoint: .bottom)
                        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                }
                .overlay(alignment: .bottom) { heroInfo(item) }
                .padding(.horizontal)
                .task(id: picks.count) {
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 8_000_000_000)
                        if !Task.isCancelled && store.playing == nil && nav.route == .home {
                            withAnimation(.easeInOut(duration: 0.8)) { heroIndex += 1 }
                        }
                    }
                }
        } else {
            Color.clear.frame(height: 8)
        }
    }

    private func heroInfo(_ item: MediaItem) -> some View {
        VStack(spacing: 10) {
            Text(item.name).font(.largeTitle.bold()).multilineTextAlignment(.center).lineLimit(2)
            if let text = store.home.overviews[item.id], !text.isEmpty {
                Text(text).font(.subheadline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).lineLimit(2).frame(maxWidth: 560)
            }
            HStack(spacing: 12) {
                if item.kind == .movie {
                    Button {
                        if let video = store.playable(item) { store.play(video) }
                    } label: {
                        Label(L("شغّل", "Play"), systemImage: "play.fill").bold()
                            .foregroundStyle(.black)
                            .padding(.horizontal, 26).padding(.vertical, 11)
                            .background(.white, in: Capsule())
                    }
                }
                Button { nav.go(.details(item)) } label: {
                    Label(L("التفاصيل", "Details"), systemImage: "info.circle")
                        .padding(.horizontal, 20).padding(.vertical, 11)
                        .glass(Capsule(), interactive: true)
                }
                Button { store.toggleFavorite(item) } label: {
                    Image(systemName: store.isFavorite(item) ? "heart.fill" : "plus")
                        .frame(width: 42, height: 42)
                        .glass(Circle(), interactive: true)
                }
            }
            .buttonStyle(.plain)
        }
        .padding()
    }

    // MARK: Rows

    private var continueRow: some View {
        VStack(alignment: .leading) {
            Text(L("كمّل المشاهدة", "Continue watching")).font(.title3.bold()).padding(.horizontal)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 14) {
                    ForEach(store.continueWatching) { saved in
                        Button { store.resume(saved) } label: { ContinueCard(saved: saved) }
                            .buttonStyle(.plain)
                            .hoverLift()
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
            VStack(alignment: .leading) {
                Text(title).font(.title3.bold()).padding(.horizontal)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(list) { item in
                            ItemLink(item: item, queue: list) { Poster(item: item).frame(width: 130) }
                        }
                    }
                    .padding(.horizontal)
                }
            }
        }
    }
}
