import SwiftUI

struct DetailsView: View {
    @EnvironmentObject var store: Store
    @EnvironmentObject var nav: Nav
    let item: MediaItem
    @State private var details = Details()
    @State private var episodes: [Episode] = []
    @State private var season = 0
    @State private var loading = true
    @State private var error = ""

    private var seasons: [Int] { Array(Set(episodes.map { $0.season })).sorted() }

    var body: some View {
        ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    Text(item.name).font(.title2.bold())
                    meta
                    if item.kind == .movie { movieButtons }
                    FavoriteButton(item: item).buttonStyle(.bordered)
                    if !details.plot.isEmpty { Text(details.plot).foregroundStyle(.secondary) }
                    if !details.cast.isEmpty { Text(L("بطولة: ", "Cast: ") + details.cast).font(.footnote).foregroundStyle(.secondary) }
                    if loading { ProgressView().frame(maxWidth: .infinity) }
                    if !error.isEmpty { Text(error).foregroundStyle(.red) }
                    if item.kind == .series { episodeList }
                }
                .frame(maxWidth: 800, alignment: .leading)
                .padding()
                .frame(maxWidth: .infinity)
        }
        // Runs again after the refresh button, which picks up new episodes.
        .task(id: nav.tick) { await load() }
    }

    private var header: some View {
        Color.white.opacity(0.05)
            .frame(height: 230)
            .overlay {
                RemoteImage(url: details.backdrop.isEmpty ? item.image : details.backdrop,
                            fill: !details.backdrop.isEmpty, placeholder: item.kind.icon, size: 1400)
            }
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var meta: some View {
        let rating = details.rating.isEmpty ? item.rating : details.rating
        let parts = [details.year, details.genre, rating.isEmpty || rating == "0" ? "" : "★ " + rating]
        return Text(parts.filter { !$0.isEmpty }.joined(separator: "  •  "))
            .font(.subheadline).foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var movieButtons: some View {
        let saved = store.progress[item.id]
        let resumable = saved != nil && !(saved?.finished ?? true)
        bigButton(resumable ? L("كمّل المشاهدة", "Resume") : L("شغّل", "Play")) {
            if let video = store.playable(item) { store.play(video) }
        }
        if resumable, let saved {
            ProgressView(value: saved.fraction)
            Button(L("ابدأ من الأول", "Start over")) {
                store.removeProgress(itemID: item.id)
                if let video = store.playable(item) { store.play(video) }
            }
        }
    }

    private func bigButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: "play.fill").bold()
                .frame(maxWidth: .infinity).padding(.vertical, 14).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(LinearGradient(colors: Theme.colors(item.kind), startPoint: .leading, endPoint: .trailing), in: Capsule())
    }

    @ViewBuilder
    private var episodeList: some View {
        if seasons.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(seasons, id: \.self) { number in
                        Button(L("الموسم", "Season") + " \(number)") { season = number }
                            .buttonStyle(.bordered)
                            .tint(number == season ? Theme.accent : .gray)
                    }
                }
            }
        }
        LazyVStack(spacing: 10) {
            ForEach(episodes.filter { $0.season == season }) { episode in
                Button { play(episode) } label: { row(episode) }
                    .buttonStyle(.plain)
            }
        }
    }

    private func row(_ episode: Episode) -> some View {
        let saved = store.progress["ep-" + episode.id]
        return HStack(spacing: 12) {
            Color.white.opacity(0.06)
                .frame(width: 110, height: 66)
                .overlay { RemoteImage(url: episode.image, placeholder: "play.fill") }
                .clipShape(RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 5) {
                Text(L("الحلقة", "Episode") + " \(episode.number)").bold()
                Text(episode.title).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                if let saved { ProgressView(value: saved.fraction) }
            }
            Spacer()
            if saved?.finished == true { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
        }
        .padding(10)
        .contentShape(Rectangle())
        .card(14)
    }

    private func play(_ episode: Episode) {
        guard let video = store.playable(episode, of: item) else { return }
        store.play(video, queue: episodes.compactMap { store.playable($0, of: item) })
    }

    private func load() async {
        guard let api = store.api else { return }
        loading = true
        error = ""
        do {
            if item.kind == .movie {
                details = try await api.movieDetails(item.streamID)
            } else {
                let result = try await api.series(item.streamID)
                details = result.0
                episodes = result.1
                if !seasons.contains(season) {
                    // Open on the season watched last.
                    let last = store.progress.values.filter { $0.item.id == item.id }.max { $0.date < $1.date }
                    season = episodes.first { $0.id == last?.episodeID }?.season ?? seasons.first ?? 0
                }
            }
        } catch {
            self.error = error.localizedDescription
        }
        loading = false
    }
}
