import Foundation
import CoreGraphics

enum Kind: String, Codable, CaseIterable, Identifiable {
    case live, movie, series
    var id: String { rawValue }
    var title: String {
        switch self {
        case .live: return L("مباشر", "Live")
        case .movie: return L("أفلام", "Movies")
        case .series: return L("مسلسلات", "Series")
        }
    }
    var icon: String {
        switch self {
        case .live: return "antenna.radiowaves.left.and.right"
        case .movie: return "film"
        case .series: return "play.tv"
        }
    }
}

struct MediaCategory: Identifiable, Hashable {
    let id: String
    let name: String
}

struct MediaItem: Identifiable, Hashable, Codable {
    let kind: Kind
    let streamID: String
    let name: String
    let image: String
    let categoryID: String
    let ext: String
    let rating: String
    let added: Int
    var id: String { kind.rawValue + "-" + streamID }
    var withoutImage: MediaItem {
        MediaItem(kind: kind, streamID: streamID, name: name, image: "", categoryID: categoryID,
                  ext: ext, rating: rating, added: added)
    }
}

struct Episode: Identifiable, Hashable {
    let id: String
    let season: Int
    let number: Int
    let title: String
    let ext: String
    let image: String
    let plot: String
}

struct Details {
    var plot = ""
    var genre = ""
    var cast = ""
    var year = ""
    var rating = ""
    var duration = ""
    var backdrop = ""
}

/// A play that has been asked for but not started: the tile has to grow out of the button first.
struct PendingPlay: Identifiable {
    let id = UUID()
    let video: Playable
    let queue: [Playable]
    let rect: CGRect
    let logo: String
    let title: String
}

struct Program: Identifiable {
    let id = UUID()
    let title: String
    let start: Date
    let end: Date
}

/// Everything the player needs for one video.
struct Playable: Identifiable, Hashable {
    let id: String
    let title: String
    let urls: [URL]
    let isLive: Bool
    let item: MediaItem
    let episodeID: String?
    var season = 0
    var number = 0
}

struct WatchProgress: Codable, Identifiable {
    var id: String
    var item: MediaItem
    var episodeID: String?
    var episodeExt: String?
    var title: String
    var position: Int
    var duration: Int
    var date: Date
    var fraction: Double { duration > 0 ? min(1, Double(position) / Double(duration)) : 0 }
    var finished: Bool { fraction > 0.93 }
}
