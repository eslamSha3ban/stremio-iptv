#if DEBUG
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Puts a page on screen with data behind it, so the build's simulator screenshots can be taken
/// without a server. Launch arguments drive it (`-shotTab board -shotSeed 1`); Debug builds only,
/// so nothing of this reaches the app the user installs.
@MainActor
enum Shot {
    private static var d: UserDefaults { .standard }

    static var wantsAvatarMenu: Bool { d.bool(forKey: "shotMenu") }
    static var slowPlay: Bool { d.bool(forKey: "shotSlowPlay") }
    static var freezePlay: Bool { d.bool(forKey: "shotFreezePlay") }

    static func apply(nav: Nav, store: Store, avatar: Avatar) {
        if d.bool(forKey: "shotLight") { d.set("light", forKey: "theme") }
        if let name = d.string(forKey: "shotTab"), let route = route(named: name) { nav.tab = route }
        if d.bool(forKey: "shotPhoto") { avatar.set(photo()) }
        guard d.bool(forKey: "shotSeed") else { return }
        Task {
            try? await Task.sleep(nanoseconds: 700_000_000)
            seed(store)
            try? await Task.sleep(nanoseconds: 500_000_000)
            open(nav: nav, store: store)
        }
    }

    private static func route(named name: String) -> Route? {
        switch name {
        case "board": return .home
        case "discover": return .discover
        case "library": return .library
        case "settings": return .settings
        default: return nil
        }
    }

    private static func settingsPage(named name: String) -> SettingsPage? {
        switch name {
        case "account": return .account
        case "appearance": return .appearance
        case "content": return .content
        case "playback": return .playback
        case "sync": return .sync
        case "advanced": return .advanced
        default: return nil
        }
    }

    // MARK: Demo content

    private static func item(_ id: String, _ name: String, _ kind: Kind, _ category: String,
                             _ rating: String) -> MediaItem {
        MediaItem(kind: kind, streamID: id, name: name, image: "shot://" + id, categoryID: category,
                  ext: "mp4", rating: rating, added: 0)
    }

    private static let drama = MediaCategory(id: "c1", name: "Drama")
    private static let action = MediaCategory(id: "c2", name: "Action")
    private static let docs = MediaCategory(id: "c3", name: "Documentary")

    private static var movies: [MediaItem] {
        [item("1", "The Long Road", .movie, drama.id, "7.9"),
         item("2", "City of Friends", .movie, drama.id, "7.2"),
         item("3", "Night in Cairo", .movie, action.id, "6.8"),
         item("4", "End of the Pier", .movie, drama.id, "8.1"),
         item("5", "Daylight Shadow", .movie, action.id, "6.4"),
         item("6", "Sea Without a Harbour", .movie, drama.id, "7.5"),
         item("7", "Paper Moon", .movie, drama.id, "7.0"),
         item("8", "Salt and Sand", .movie, docs.id, "8.4"),
         item("9", "The Quiet Hour", .movie, action.id, "6.9")]
    }

    private static var series: [MediaItem] {
        [item("11", "The Neighbourhood", .series, drama.id, "8.2"),
         item("12", "Line of Fire", .series, action.id, "7.6"),
         item("13", "A Late Hour", .series, drama.id, "7.1"),
         item("14", "The Promise", .series, drama.id, "8.0"),
         item("15", "Desert Line", .series, action.id, "6.7"),
         item("16", "Harbour Lights", .series, drama.id, "7.4")]
    }

    private static var channels: [MediaItem] {
        [item("21", "Nile Drama", .live, drama.id, ""),
         item("22", "Al Oula", .live, drama.id, ""),
         item("23", "News Night", .live, action.id, ""),
         item("24", "Cinema One", .live, drama.id, ""),
         item("25", "Sports Live", .live, action.id, ""),
         item("26", "Docs World", .live, docs.id, "")]
    }

    private static func seed(_ store: Store) {
        store.libraries[.movie] = Library(categories: [drama, action, docs], items: movies)
        store.libraries[.series] = Library(categories: [drama, action], items: series)
        store.libraries[.live] = Library(categories: [drama, action, docs], items: channels)

        store.favorites = Array(movies.prefix(3)) + Array(series.prefix(2))
        store.home.trendingMovies = movies
        store.home.trendingSeries = series
        store.home.newMovies = Array(movies.reversed())
        store.home.newSeries = Array(series.reversed())
        store.home.topMovies = Array(movies.prefix(6))

        let plot = "A young woman from the south of the country takes a job at a marketing house in "
            + "the capital and finds the city has other plans for her. A story about ambition, the "
            + "people who help, and the ones who do not."
        for movie in movies + series {
            store.home.overviews[movie.id] = plot
            store.home.backdrops[movie.id] = "shot://back-" + movie.streamID
            store.shotDetails[movie.id] = Details(plot: plot, genre: "Drama, Family",
                                                  cast: "Mariam Fouad, Karim Adel, Hala Nabil",
                                                  year: "2024", rating: "7.8", duration: "01:52:00",
                                                  backdrop: "shot://back-" + movie.streamID)
        }

        var watching: [String: WatchProgress] = [:]
        for (index, movie) in movies.prefix(4).enumerated() {
            watching["demo-\(index)"] = WatchProgress(
                id: "demo-\(index)", item: movie, episodeID: nil, episodeExt: nil,
                title: movie.name, position: 900 + index * 700, duration: 5_400,
                date: Date().addingTimeInterval(-Double(index) * 3_600))
        }
        store.progress = watching
    }

    private static func open(nav: Nav, store: Store) {
        if let name = d.string(forKey: "shotPage"), let page = settingsPage(named: name) {
            nav.tab = .settings
            nav.go(.prefs(page))
            return
        }
        if let name = d.string(forKey: "shotSheet") {
            let list = name == "series" ? series : movies
            nav.tab = .discover
            nav.sheet = list.first
            return
        }
        if d.bool(forKey: "shotChannel") {
            nav.tab = .discover
            guard let channel = channels.first else { return }
            nav.go(.channel(channel))
            if d.bool(forKey: "shotPlay"), let video = store.playable(channel) {
                store.playFrom(video, queue: [], rect: .zero)
            }
            return
        }
        if d.bool(forKey: "shotPlay"), let movie = movies.first, let video = store.playable(movie) {
            store.playFrom(video, queue: [], rect: .zero)
        }
    }

    /// A stand-in picture for the avatar screenshot, made where the app can encode it.
    private static func photo() -> Data {
        let side = 512
        let space = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            return Data()
        }
        let colors = [CGColor(red: 0.98, green: 0.62, blue: 0.26, alpha: 1),
                      CGColor(red: 0.52, green: 0.18, blue: 0.62, alpha: 1)] as CFArray
        if let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) {
            context.drawLinearGradient(gradient, start: .zero,
                                       end: CGPoint(x: side, y: side), options: [])
        }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.92))
        context.fillEllipse(in: CGRect(x: 140, y: 210, width: 230, height: 230))
        context.setFillColor(CGColor(red: 0.1, green: 0.1, blue: 0.15, alpha: 1))
        context.fillEllipse(in: CGRect(x: 196, y: 290, width: 26, height: 26))
        context.fillEllipse(in: CGRect(x: 292, y: 290, width: 26, height: 26))
        guard let image = context.makeImage() else { return Data() }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData,
                                                                 UTType.jpeg.identifier as CFString, 1, nil) else {
            return Data()
        }
        CGImageDestinationAddImage(destination, image,
                                   [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return Data() }
        return data as Data
    }
}
#endif
