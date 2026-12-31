#if DEBUG
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Puts a page on screen with data behind it, so the build's simulator screenshots can be taken
/// without a server. Launch arguments drive it (`-shotTab library -shotSeed 1`); Debug builds only,
/// so nothing of this reaches the app the user installs.
@MainActor
enum Shot {
    private static var d: UserDefaults { .standard }

    static var wantsAvatarMenu: Bool { d.bool(forKey: "shotMenu") }

    static func apply(nav: Nav, store: Store, avatar: Avatar) {
        if let name = d.string(forKey: "shotTab"), let route = route(named: name) { nav.tab = route }
        if d.bool(forKey: "shotPhoto") { avatar.set(photo()) }
        guard d.bool(forKey: "shotSeed") else { return }
        // Data arrives a moment after the first layout, the way a real sync does.
        Task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            seed(store)
        }
    }

    private static func route(named name: String) -> Route? {
        switch name {
        case "home": return .home
        case "discover": return .discover
        case "library": return .library
        case "settings": return .settings
        default: return nil
        }
    }

    private static func item(_ id: String, _ name: String, _ kind: Kind, _ category: String) -> MediaItem {
        MediaItem(kind: kind, streamID: id, name: name, image: "", categoryID: category,
                  ext: "mp4", rating: "7.8", added: 0)
    }

    private static func seed(_ store: Store) {
        let drama = MediaCategory(id: "c1", name: "دراما")
        let action = MediaCategory(id: "c2", name: "أكشن")
        let movies = [
            item("1", "الطريق الطويل", .movie, drama.id),
            item("2", "مدينة الأصدقاء", .movie, drama.id),
            item("3", "ليلة في القاهرة", .movie, action.id),
            item("4", "آخر الرصيف", .movie, drama.id),
            item("5", "ظل النهار", .movie, action.id),
            item("6", "بحر بلا مرسى", .movie, drama.id),
        ]
        let series = [
            item("11", "الحارة", .series, drama.id),
            item("12", "خط النار", .series, action.id),
            item("13", "ساعة متأخرة", .series, drama.id),
            item("14", "الوعد", .series, drama.id),
        ]
        store.libraries[.movie] = Library(categories: [drama, action], items: movies)
        store.libraries[.series] = Library(categories: [drama, action], items: series)
        store.libraries[.live] = Library(categories: [drama], items: [
            item("21", "القناة الأولى", .live, drama.id),
            item("22", "أخبار الليل", .live, action.id),
        ])
        store.favorites = Array(movies.prefix(4)) + Array(series.prefix(2))
        store.home.trendingMovies = movies
        store.home.newMovies = Array(movies.reversed())
        store.home.trendingSeries = series
        store.home.newSeries = Array(series.reversed())
        store.home.topMovies = Array(movies.prefix(3))

        var watching: [String: WatchProgress] = [:]
        for (index, movie) in movies.prefix(5).enumerated() {
            watching["demo-\(index)"] = WatchProgress(
                id: "demo-\(index)", item: movie, episodeID: nil, episodeExt: nil,
                title: movie.name, position: 900 + index * 700, duration: 5_400,
                date: Date().addingTimeInterval(-Double(index) * 3_600))
        }
        store.progress = watching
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
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else {
            return Data()
        }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return Data() }
        return data as Data
    }
}
#endif
