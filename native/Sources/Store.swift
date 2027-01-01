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
    /// A play waiting on the zoom that grows the tile out of the button.
    @Published var pending: PendingPlay?
    #if DEBUG
    /// Facts handed to the detail sheet by the screenshot build, which has no server.
    var shotDetails: [String: Details] = [:]
    #endif

    var api: Xtream? { account.map { Xtream(account: $0) } }

    private var favoriteChanges: [String: FavoriteChange] = [:]
    private var removed: [String: Date] = [:]
    private var cleared = Date.distantPast
    private var syncing = false
    private var stremioBusy = false
    private var stremioLast = Date.distantPast
    @Published var stremioStatus = ""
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

    /// Runs in its own task: a view that disappears must not cancel the TMDB requests.
    func buildHome() async {
        #if DEBUG
        // The screenshot build has no server; it puts its own rows on screen.
        if !shotDetails.isEmpty { return }
        #endif
        await Task {
            let movies = libraries[.movie]?.items ?? [], series = libraries[.series]?.items ?? []
            let key = accountKey, tmdb = Secrets.string("tmdb")
            var rows = await TMDB.rows(movies: movies, series: series, key: tmdb)
            guard account != nil, key == accountKey else { return }
            // A failed request keeps what was already on screen.
            if !tmdb.isEmpty {
                if rows.trendingMovies.isEmpty { rows.trendingMovies = home.trendingMovies }
                if rows.trendingSeries.isEmpty { rows.trendingSeries = home.trendingSeries }
                if rows.newMovies.isEmpty { rows.newMovies = home.newMovies }
                if rows.newSeries.isEmpty { rows.newSeries = home.newSeries }
                rows.backdrops.merge(home.backdrops) { new, _ in new }
                rows.overviews.merge(home.overviews) { new, _ in new }
            }
            home = rows
        }.value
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
    /// Items that came from Stremio only carry a name and poster; prefer the server's entry.
    func current(_ item: MediaItem) -> MediaItem {
        guard item.categoryID.isEmpty else { return item }
        return libraries[item.kind]?.items.first { $0.streamID == item.streamID } ?? item
    }
    func toggleFavorite(_ item: MediaItem) {
        favoriteChanges[item.id] = FavoriteChange(item: item, on: !isFavorite(item), date: Date())
        apply(userData)
        saveLocal()
        scheduleSync()
    }

    // MARK: Sync between devices

    var syncConfigured: Bool { !Secrets.string("syncToken").isEmpty }

    func scheduleSync(after seconds: Double = 3) {
        guard syncConfigured || Stremio.connected else { return }
        syncTask?.cancel()
        syncTask = Task {
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if !Task.isCancelled { await syncNow(force: true) }
        }
    }

    private func scheduleGitHubSync() {
        guard syncConfigured else { return }
        syncTask?.cancel()
        syncTask = Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if !Task.isCancelled { await githubSync() }
        }
    }

    func syncNow(force: Bool = false) async {
        await stremioSync(force: force)
        await githubSync()
    }

    private func githubSync() async {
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

    /// The same, but through the zoom: the player opens while the tile is still dissolving.
    func playFrom(_ video: Playable, queue: [Playable] = [], rect: CGRect) {
        pending = PendingPlay(video: video, queue: queue, rect: rect,
                              logo: video.item.image, title: video.title)
    }

    func commitPending() {
        guard let request = pending else { return }
        queue = request.queue
        playing = request.video
    }

    func finishPending() {
        pending = nil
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

    // MARK: Stremio account (continue watching and library)

    func stremioSync(force: Bool = false) async {
        guard account != nil, Stremio.connected, !stremioBusy else { return }
        guard force || Date().timeIntervalSince(stremioLast) > 15 else { return }
        stremioBusy = true
        defer { stremioBusy = false; stremioLast = Date() }
        let key = accountKey
        do {
            var remote: [String: [String: Any]] = [:]
            for entry in try await Stremio.library() {
                if let id = entry["_id"] as? String, id.hasPrefix("iptv:") { remote[id] = entry }
            }
            guard account != nil, key == accountKey else { return }
            var changed = false
            for (id, entry) in remote {
                changed = take(id, entry) || changed
                changed = takeFavorite(id, entry) || changed
            }
            if changed {
                apply(userData)
                saveLocal()
                scheduleGitHubSync()
            }

            // Keyed by Stremio id, so progress and library flags of one title go in one change.
            var changes: [String: [String: Any]] = [:]

            // newest local entry for every movie or series
            var latest: [String: WatchProgress] = [:]
            for saved in progress.values where saved.date > (latest[saved.item.id]?.date ?? .distantPast) {
                latest[saved.item.id] = saved
            }
            for saved in latest.values where saved.item.kind != .live {
                let id = stremioID(current(saved.item))
                var videoID = id
                if let episode = saved.episodeID { videoID = "iptv:e:\(episode):\(saved.episodeExt ?? "")" }
                var entry = remote[id] ?? newEntry(current(saved.item), id: id, date: saved.date)
                var state = entry["state"] as? [String: Any] ?? emptyState
                let theirs = Stremio.date(state["lastWatched"]) ?? .distantPast
                guard saved.date.timeIntervalSince(theirs) > 1 else { continue }
                state["timeOffset"] = saved.finished ? 0 : saved.position
                state["duration"] = saved.duration
                state["video_id"] = videoID
                state["lastWatched"] = Stremio.string(saved.date)
                entry["state"] = state
                entry["_mtime"] = Stremio.string(Date())
                if entry["removed"] as? Bool == true { entry["temp"] = true }
                changes[id] = entry
            }

            // favorites added or removed here
            for saved in favoriteChanges.values {
                let item = current(saved.item)
                let id = stremioID(item)
                let theirs = remote[id]
                let inLibrary = theirs.map { !flag($0, "removed") && !flag($0, "temp") } ?? false
                let time = Stremio.date(theirs?["_mtime"]) ?? .distantPast
                if saved.on {
                    if inLibrary { continue }
                    if let theirs, flag(theirs, "removed"), !flag(theirs, "temp"), time >= saved.date { continue }
                } else {
                    if !inLibrary || saved.date <= time { continue }
                }
                var entry = changes[id] ?? theirs ?? newEntry(item, id: id, date: saved.date)
                entry["removed"] = !saved.on
                entry["temp"] = false
                entry["_mtime"] = Stremio.string(Date())
                changes[id] = entry
            }

            if !changes.isEmpty { try await Stremio.put(Array(changes.values)) }
            stremioStatus = L("اتزامن مع ستريمو ✓", "Synced with Stremio ✓")
        } catch {
            stremioStatus = error.localizedDescription
        }
    }

    private func stremioID(_ item: MediaItem) -> String {
        switch item.kind {
        case .live: return "iptv:l:\(item.streamID)"
        case .movie: return "iptv:m:\(item.streamID):\(item.ext)"
        case .series: return "iptv:s:\(item.streamID)"
        }
    }

    private var emptyState: [String: Any] {
        ["lastWatched": "", "timeWatched": 0, "timeOffset": 0, "overallTimeWatched": 0, "timesWatched": 0,
         "flaggedWatched": 0, "duration": 0, "video_id": "", "watched": "", "noNotif": false]
    }

    /// A Stremio library entry that is not in the library yet.
    private func newEntry(_ item: MediaItem, id: String, date: Date) -> [String: Any] {
        let password = account?.password ?? ""
        // Never upload a poster link that carries the IPTV password.
        let poster = item.image.isEmpty || (!password.isEmpty && item.image.contains(password)) ? "" : item.image
        let type = item.kind == .live ? "tv" : item.kind == .movie ? "movie" : "series"
        return ["_id": id, "name": item.name, "type": type, "poster": poster,
                "posterShape": item.kind == .live ? "square" : "poster", "removed": true, "temp": true,
                "_ctime": Stremio.string(date), "_mtime": Stremio.string(date),
                "state": emptyState, "behaviorHints": [String: Any]()]
    }

    private func flag(_ entry: [String: Any], _ name: String) -> Bool { entry[name] as? Bool ?? false }

    /// Copies "added to library" and "removed from library" from Stremio when they are newer.
    /// Watch-only entries (temp) never change the favorites.
    private func takeFavorite(_ id: String, _ entry: [String: Any]) -> Bool {
        let parts = id.split(separator: ":").map(String.init)
        let kinds: [String: Kind] = ["l": .live, "m": .movie, "s": .series]
        guard parts.count >= 3, let kind = kinds[parts[1]], !flag(entry, "temp"),
              let date = Stremio.date(entry["_mtime"]) else { return false }
        let itemID = kind.rawValue + "-" + parts[2]
        let mine = favoriteChanges[itemID]
        let on = !flag(entry, "removed")
        if let mine, mine.on == on || mine.date >= date { return false }
        if mine == nil && !on { return false }
        let item = libraries[kind]?.items.first { $0.streamID == parts[2] } ?? mine?.item ?? MediaItem(
            kind: kind, streamID: parts[2], name: entry["name"] as? String ?? "",
            image: entry["poster"] as? String ?? "", categoryID: "",
            ext: kind == .movie && parts.count > 3 ? parts[3] : "", rating: "", added: 0)
        favoriteChanges[itemID] = FavoriteChange(item: item, on: on, date: date)
        return true
    }

    /// Copies one Stremio entry into local progress when it is newer.
    private func take(_ id: String, _ entry: [String: Any]) -> Bool {
        let parts = id.split(separator: ":").map(String.init)
        guard parts.count >= 3, parts[1] == "m" || parts[1] == "s",
              let state = entry["state"] as? [String: Any],
              let position = (state["timeOffset"] as? NSNumber)?.intValue, position > 0,
              let duration = (state["duration"] as? NSNumber)?.intValue, duration > 0,
              let date = Stremio.date(state["lastWatched"]) else { return false }
        let movie = parts[1] == "m"
        let kind: Kind = movie ? .movie : .series
        var key = "movie-" + parts[2]
        var episodeID: String?
        var episodeExt: String?
        if !movie {
            let video = (state["video_id"] as? String ?? "").split(separator: ":").map(String.init)
            guard video.count >= 3, video[1] == "e" else { return false }
            episodeID = video[2]
            episodeExt = video.count > 3 ? video[3] : ""
            key = "ep-" + video[2]
        }
        let itemID = kind.rawValue + "-" + parts[2]
        if let mine = progress[key], mine.date >= date { return false }
        if let gone = removed[itemID], gone >= date { return false }
        if cleared >= date { return false }
        let name = entry["name"] as? String ?? ""
        let item = libraries[kind]?.items.first { $0.streamID == parts[2] } ?? MediaItem(
            kind: kind, streamID: parts[2], name: name, image: entry["poster"] as? String ?? "",
            categoryID: "", ext: movie && parts.count > 3 ? parts[3] : "", rating: "", added: 0)
        progress[key] = WatchProgress(id: key, item: item, episodeID: episodeID, episodeExt: episodeExt,
                                      title: item.name, position: position, duration: duration, date: date)
        return true
    }
}
