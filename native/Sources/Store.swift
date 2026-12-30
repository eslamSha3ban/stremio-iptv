import SwiftUI

struct Library {
    var categories: [MediaCategory] = []
    var items: [MediaItem] = []
}

@MainActor
final class Store: ObservableObject {
    @Published var account: Account?
    @Published var info = AccountInfo()
    @Published var libraries: [Kind: Library] = [:]
    @Published var loading: Set<Kind> = []
    @Published var errors: [Kind: String] = [:]
    @Published var favorites: [MediaItem] = []
    @Published var progress: [String: WatchProgress] = [:]
    @Published var home = HomeRows()
    @Published var syncStatus = ""
    @Published var playing: Playable?
    /// Channels around the current one, for next / previous.
    @Published var queue: [Playable] = []

    var api: Xtream? { account.map { Xtream(account: $0) } }

    private var favoriteChanges: [String: FavoriteChange] = [:]
    private var removed: [String: Date] = [:]
    private var cleared = Date.distantPast
    private var syncing = false
    private var syncAgain = false
    private var syncTask: Task<Void, Never>?

    init() {
        account = Secrets.load("xtream").flatMap { try? JSONDecoder().decode(Account.self, from: $0) }
        loadUserData()
    }

    func login(server: String, username: String, password: String) async throws {
        guard let new = Xtream.normalize(server: server, username: username, password: password) else {
            throw XtreamError.badURL
        }
        info = try await Xtream(account: new).login()
        Secrets.save(try? JSONEncoder().encode(new), for: "xtream")
        account = new
        loadUserData()
    }

    func refreshInfo() async {
        if let api, let fresh = try? await api.login() { info = fresh }
    }

    func logout() {
        Secrets.save(nil, for: "xtream")
        syncTask?.cancel()
        account = nil
        home = HomeRows()
        libraries = [:]
        errors = [:]
        favorites = []
        progress = [:]
        playing = nil
    }

    // MARK: Catalog (cached on disk, refreshed from the server once per launch)

    private var fresh: Set<Kind> = []
    private var loadQueue: Task<Void, Never>?
    /// Days between automatic refreshes; 0 turns them off.
    var refreshDays: Int { UserDefaults.standard.object(forKey: "refreshDays") as? Int ?? 1 }

    private func refreshKey(_ kind: Kind) -> String { "refreshed-" + accountKey + kind.rawValue }
    private func isStale(_ kind: Kind) -> Bool {
        guard refreshDays > 0 else { return false }
        let last = UserDefaults.standard.double(forKey: refreshKey(kind))
        return Date().timeIntervalSince1970 - last > Double(refreshDays) * 86_400
    }
    func refreshIfStale() async {
        for kind in Array(libraries.keys) where isStale(kind) { await load(kind, force: true) }
    }

    private var accountKey: String {
        let raw = (account?.server ?? "") + "|" + (account?.username ?? "")
        return Data(raw.utf8).base64EncodedString().replacingOccurrences(of: "/", with: "_")
    }
    private func cacheFile(_ name: String) -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(String(accountKey.suffix(80)) + "-" + name + ".json")
    }

    func load(_ kind: Kind, force: Bool = false) async {
        guard let api, !loading.contains(kind), force || !fresh.contains(kind) || isStale(kind) else { return }
        loading.insert(kind)
        errors[kind] = nil
        // One catalog at a time: many panels reject parallel requests.
        let previous = loadQueue
        let task = Task {
            await previous?.value
            await fetchCatalog(kind, api: api, force: force)
            loading.remove(kind)
        }
        loadQueue = task
        await task.value
    }

    private func fetchCatalog(_ kind: Kind, api: Xtream, force: Bool) async {
        guard account == api.account else { return }
        let actions: (String, String)
        switch kind {
        case .live: actions = ("get_live_categories", "get_live_streams")
        case .movie: actions = ("get_vod_categories", "get_vod_streams")
        case .series: actions = ("get_series_categories", "get_series")
        }
        let catFile = cacheFile(kind.rawValue + "-cat"), itemFile = cacheFile(kind.rawValue + "-items")
        if libraries[kind] == nil,
           let c = try? Data(contentsOf: catFile), let i = try? Data(contentsOf: itemFile),
           let lib = try? await Self.parse(c, i, kind) {
            libraries[kind] = lib
            if !force && !isStale(kind) {
                fresh.insert(kind)
                return
            }
        }
        do {
            let c = try await api.fetch(actions.0)
            let i = try await api.fetch(actions.1)
            let lib = try await Self.parse(c, i, kind)
            guard account == api.account else { return }
            libraries[kind] = lib
            fresh.insert(kind)
            try? c.write(to: catFile)
            try? i.write(to: itemFile)
            UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: refreshKey(kind))
        } catch {
            errors[kind] = error.localizedDescription
        }
    }

    private nonisolated static func parse(_ c: Data, _ i: Data, _ kind: Kind) async throws -> Library {
        Library(categories: try Xtream.categories(c), items: try Xtream.items(i, kind: kind))
    }

    func buildHome() async {
        let movies = libraries[.movie]?.items ?? [], series = libraries[.series]?.items ?? []
        home = await TMDB.rows(movies: movies, series: series, key: Secrets.string("tmdb"))
    }

    // MARK: Favorites and watch progress

    private var userData: UserData {
        UserData(progress: progress, favorites: favoriteChanges, removed: removed, cleared: cleared)
    }

    private func loadUserData() {
        fresh = []
        progress = [:]
        favoriteChanges = [:]
        removed = [:]
        cleared = .distantPast
        favorites = []
        let d = UserDefaults.standard
        if let data = d.data(forKey: "data-" + accountKey), let saved = try? JSONDecoder().decode(UserData.self, from: data) {
            apply(saved)
        } else {
            // Data saved by the first version.
            let old = d.data(forKey: "fav-" + accountKey).flatMap { try? JSONDecoder().decode([MediaItem].self, from: $0) } ?? []
            var data = UserData()
            data.progress = d.data(forKey: "prog-" + accountKey).flatMap { try? JSONDecoder().decode([String: WatchProgress].self, from: $0) } ?? [:]
            for (offset, item) in old.enumerated() {
                data.favorites[item.id] = FavoriteChange(item: item, on: true, date: Date(timeIntervalSince1970: Double(old.count - offset)))
            }
            apply(data)
        }
    }

    private func apply(_ data: UserData) {
        progress = data.progress
        favoriteChanges = data.favorites
        removed = data.removed
        cleared = data.cleared
        favorites = data.favorites.values.filter { $0.on }.sorted { $0.date > $1.date }.map { $0.item }
    }

    private func saveLocal() {
        UserDefaults.standard.set(try? JSONEncoder().encode(userData), forKey: "data-" + accountKey)
    }

    func isFavorite(_ item: MediaItem) -> Bool { favoriteChanges[item.id]?.on == true }
    func toggleFavorite(_ item: MediaItem) {
        favoriteChanges[item.id] = FavoriteChange(item: item, on: !isFavorite(item), date: Date())
        apply(userData)
        saveLocal()
        scheduleSync()
    }

    // MARK: Sync between devices

    var syncConfigured: Bool { !Secrets.string("syncToken").isEmpty }

    func scheduleSync(after seconds: Double = 3) {
        guard syncConfigured else { return }
        syncTask?.cancel()
        syncTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if !Task.isCancelled { await syncNow() }
        }
    }

    func syncNow() async {
        let token = Secrets.string("syncToken")
        guard account != nil, !token.isEmpty else { return }
        if syncing {
            syncAgain = true
            return
        }
        syncing = true
        defer { syncing = false }
        let repo = UserDefaults.standard.string(forKey: "syncRepo") ?? "falak-sync"
        let key = accountKey
        repeat {
            syncAgain = false
            // Never upload a poster link that carries the IPTV password.
            var outgoing = userData
            let password = account?.password ?? ""
            for (id, value) in outgoing.progress where !password.isEmpty && value.item.image.contains(password) {
                outgoing.progress[id]?.item = value.item.withoutImage
            }
            for (id, value) in outgoing.favorites where !password.isEmpty && value.item.image.contains(password) {
                outgoing.favorites[id]?.item = value.item.withoutImage
            }
            do {
                let merged = try await GitHubSync(token: token, repo: repo).sync(outgoing, file: GitHubSync.fileName(for: key))
                guard key == accountKey else { return }
                // Merge again: something may have changed while the request was running.
                let result = userData.merged(with: merged)
                let encoder = JSONEncoder()
                encoder.outputFormatting = .sortedKeys
                // Only redraw the screens when the other device actually changed something.
                if (try? encoder.encode(result)) != (try? encoder.encode(userData)) {
                    apply(result)
                    saveLocal()
                }
                syncStatus = L("آخر مزامنة ", "Last sync ") + Date().formatted(date: .omitted, time: .shortened)
            } catch {
                syncStatus = error.localizedDescription
                return
            }
        } while syncAgain
    }

    var continueWatching: [WatchProgress] {
        var seen = Set<String>()
        // One card per movie or series: the most recent one.
        return progress.values.sorted { $0.date > $1.date }
            .filter { seen.insert($0.item.id).inserted }
            .filter { !$0.finished }
    }

    func record(_ video: Playable, position: Int, duration: Int) {
        guard !video.isLive, duration > 0, position > 5_000 else { return }
        progress[video.id] = WatchProgress(id: video.id, item: video.item, episodeID: video.episodeID,
                                      episodeExt: video.urls.first?.pathExtension, title: video.title,
                                      position: position, duration: duration, date: Date())
        saveLocal()
    }
    func removeProgress(itemID: String) {
        removed[itemID] = Date()
        progress = progress.filter { $0.value.item.id != itemID }
        saveLocal()
        scheduleSync()
    }
    func clearHistory() {
        cleared = Date()
        progress = [:]
        saveLocal()
        scheduleSync()
    }

    // MARK: Playback

    func playable(_ item: MediaItem) -> Playable? {
        guard let api else { return nil }
        let urls: [URL]
        switch item.kind {
        case .live: urls = api.liveURLs(item.streamID)
        case .movie: urls = [api.movieURL(item.streamID, ext: item.ext)].compactMap { $0 }
        case .series: return nil
        }
        return Playable(id: item.id, title: item.name, urls: urls, isLive: item.kind == .live, item: item, episodeID: nil)
    }

    func playable(_ episode: Episode, of series: MediaItem) -> Playable? {
        guard let url = api?.episodeURL(episode.id, ext: episode.ext) else { return nil }
        let title = "\(series.name) • " + L("م", "S") + "\(episode.season) " + L("ح", "E") + "\(episode.number)"
        return Playable(id: "ep-" + episode.id, title: title, urls: [url], isLive: false, item: series,
                        episodeID: episode.id, season: episode.season, number: episode.number)
    }

    func resume(_ saved: WatchProgress) {
        if let episodeID = saved.episodeID {
            guard let url = api?.episodeURL(episodeID, ext: saved.episodeExt ?? "") else { return }
            queue = []
            playing = Playable(id: saved.id, title: saved.title, urls: [url], isLive: false, item: saved.item, episodeID: episodeID)
        } else if let video = playable(saved.item) {
            play(video)
        }
    }

    func play(_ video: Playable, queue: [Playable] = []) {
        self.queue = queue
        playing = video
    }

    /// An episode resumed from the home screen has no list yet; fetch it.
    func fillQueue(for video: Playable) async {
        guard video.episodeID != nil, !queue.contains(where: { $0.id == video.id }), let api else { return }
        guard let result = try? await api.series(video.item.streamID), playing?.id == video.id else { return }
        queue = result.1.compactMap { playable($0, of: video.item) }
    }

    func step(_ delta: Int) {
        guard let current = playing, let index = queue.firstIndex(where: { $0.id == current.id }) else { return }
        let next = index + delta
        if queue.indices.contains(next) { playing = queue[next] }
    }
}
