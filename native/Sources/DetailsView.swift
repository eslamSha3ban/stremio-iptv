import SwiftUI

/// The bottom sheet a poster opens: backdrop, title, the facts, the plot, then the play row.
struct DetailSheet: View {
    let item: MediaItem
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var details = Details()
    @State private var episodes: [Episode] = []
    @State private var season = 0
    @State private var loading = true
    @State private var error = ""
    @State private var detent: PresentationDetent = .medium
    @State private var playFrame: CGRect = .zero

    private var seasons: [Int] { Array(Set(episodes.map { $0.season })).sorted() }
    private var backdrop: String {
        if !details.backdrop.isEmpty { return details.backdrop }
        return store.home.backdrops[item.id] ?? item.image
    }
    private var plot: String {
        details.plot.isEmpty ? (store.home.overviews[item.id] ?? "") : details.plot
    }
    private var saved: WatchProgress? { store.progress[item.id] }
    private var resumable: Bool { (saved?.finished == false) }

    private var genres: [String] {
        details.genre
            .split(whereSeparator: { $0 == "," || $0 == "/" || $0 == "|" })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header
                VStack(alignment: .leading, spacing: 14) {
                    Text(item.name)
                        .font(.system(size: 28, weight: .bold))
                        .fixedSize(horizontal: false, vertical: true)
                    meta
                    if !plot.isEmpty {
                        Text(plot)
                            .font(.system(size: 15))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !genres.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(genres.prefix(6), id: \.self) { Chip(text: $0) }
                            }
                        }
                    }
                    if !details.cast.isEmpty { cast }
                    playRow
                    if item.kind == .series { episodeList }
                    if loading { ProgressView().frame(maxWidth: .infinity) }
                    if !error.isEmpty && plot.isEmpty {
                        Text(error).font(.footnote).foregroundStyle(.red)
                    }
                }
                .padding(.horizontal, 20)
            }
            .padding(.top, 10)
            .padding(.bottom, 40)
        }
        .scrollIndicators(.hidden)
        .background(Theme.bg)
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(28)
        .presentationBackground(Theme.bg)
        .task(id: item.id) { await load() }
    }

    private var header: some View {
        Color.clear
            .frame(height: 210)
            .overlay {
                RemoteImage(url: backdrop, fill: true, placeholder: item.kind.icon,
                            size: 1200, title: item.name)
            }
            .overlay(alignment: .bottom) {
                LinearGradient(colors: [.clear, Theme.bg], startPoint: .top, endPoint: .bottom)
                    .frame(height: 90)
            }
            .clipped()
    }

    private var meta: some View {
        let duration = DetailSheet.minutes(details.duration)
        let rating = details.rating.isEmpty || details.rating == "0" ? "" : "★ " + details.rating
        let parts = [duration, details.year, rating].filter { !$0.isEmpty }
        return Text(parts.joined(separator: "  ·  "))
            .font(.system(size: 15, weight: .medium))
            .foregroundStyle(.secondary)
    }

    private var cast: some View {
        Text(L("بطولة: ", "Cast: ") + details.cast)
            .font(.system(size: 14))
            .foregroundStyle(.secondary)
            .lineLimit(3)
    }

    private var playRow: some View {
        HStack(spacing: 10) {
            GeometryReader { proxy in
                Button { play(from: proxy.frame(in: .global)) } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "play.fill").font(.system(size: 15, weight: .bold))
                        Text(resumable ? L("كمّل المشاهدة", "Resume") : L("شغّل", "Play"))
                            .font(.system(size: 16, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Capsule().fill(Theme.accent))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .onAppear { playFrame = proxy.frame(in: .global) }
            }
            .frame(height: 50)

            iconButton(store.isFavorite(item) ? "heart.fill" : "heart") { store.toggleFavorite(item) }
            ShareLink(item: item.name) { iconLabel("square.and.arrow.up") }
                .buttonStyle(.plain)
        }
        .padding(.top, 4)
    }

    private func iconButton(_ name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { iconLabel(name) }
            .buttonStyle(.plain)
    }

    private func iconLabel(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.primary)
            .frame(width: 48, height: 48)
            .background(Circle().fill(Theme.raised))
            .overlay(Circle().strokeBorder(Theme.line.opacity(0.6), lineWidth: 1))
            .contentShape(Circle())
    }

    @ViewBuilder
    private var episodeList: some View {
        if seasons.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(seasons, id: \.self) { number in
                        Button { season = number } label: {
                            Chip(text: L("الموسم", "Season") + " \(number)",
                                 tint: number == season ? Theme.accent : nil)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        VStack(spacing: 8) {
            ForEach(episodes.filter { $0.season == season }) { episode in
                Button { playEpisode(episode) } label: { row(episode) }
                    .buttonStyle(.plain)
            }
        }
    }

    private func row(_ episode: Episode) -> some View {
        let saved = store.progress["ep-" + episode.id]
        return HStack(spacing: 12) {
            Color.clear
                .frame(width: 104, height: 60)
                .overlay {
                    RemoteImage(url: episode.image, fill: true, placeholder: "play.fill", size: 320)
                }
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(L("الحلقة", "Episode") + " \(episode.number)")
                    .font(.system(size: 15, weight: .semibold))
                Text(episode.title)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.dimText)
                    .lineLimit(2)
                if let saved { ProgressView(value: saved.fraction).tint(Theme.accent) }
            }
            Spacer(minLength: 6)
            if saved?.finished == true {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.surface))
        .contentShape(Rectangle())
    }

    /// "01:52:00" or "112" from the panel, said the way a card says it.
    static func minutes(_ raw: String) -> String {
        let text = raw.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return "" }
        let parts = text.split(separator: ":").compactMap { Int($0) }
        if parts.count == 3 { return "\(parts[0] * 60 + parts[1]) " + L("دقيقة", "min") }
        if parts.count == 2 { return "\(parts[0] * 60 + parts[1]) " + L("دقيقة", "min") }
        if let value = Int(text), value > 0 { return "\(value) " + L("دقيقة", "min") }
        return text
    }

    private func play(from rect: CGRect) {
        guard let video = currentVideo() else { return }
        start(video, queue: currentQueue(), rect: rect)
    }

    private func playEpisode(_ episode: Episode) {
        guard let video = store.playable(episode, of: item) else { return }
        start(video, queue: episodes.compactMap { store.playable($0, of: item) }, rect: playFrame)
    }

    private func start(_ video: Playable, queue: [Playable], rect: CGRect) {
        dismiss()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 160_000_000)
            store.playFrom(video, queue: queue, rect: rect)
        }
    }

    private func currentVideo() -> Playable? {
        if item.kind == .movie { return store.playable(item) }
        let open = episodes.filter { $0.season == season }
        if let last = store.progress.values.filter({ $0.item.id == item.id }).max(by: { $0.date < $1.date }),
           let episode = episodes.first(where: { $0.id == last.episodeID }) {
            return store.playable(episode, of: item)
        }
        return open.first.flatMap { store.playable($0, of: item) }
    }

    private func currentQueue() -> [Playable] {
        item.kind == .series ? episodes.compactMap { store.playable($0, of: item) } : []
    }

    private func load() async {
        #if DEBUG
        if let injected = store.shotDetails[item.id] {
            details = injected
            loading = false
            return
        }
        #endif
        guard let api = store.api else { loading = false; return }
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
