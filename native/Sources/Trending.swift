import Foundation

struct HomeRows {
    var trendingMovies: [MediaItem] = []
    var trendingSeries: [MediaItem] = []
    var newMovies: [MediaItem] = []
    var newSeries: [MediaItem] = []
    var topMovies: [MediaItem] = []
    var backdrops: [String: String] = [:]
    var overviews: [String: String] = [:]

    var hero: [MediaItem] {
        let picks = Array(trendingMovies.prefix(3)) + Array(trendingSeries.prefix(3))
        return picks.isEmpty ? Array(newMovies.prefix(5)) : picks
    }
}

struct TrendingTitle {
    let names: [String]
    let backdrop: String
    let overview: String
}

enum TMDB {
    static func trending(_ type: String, key: String) async -> [TrendingTitle] {
        var out: [TrendingTitle] = []
        for page in 1...3 {
            var parts = URLComponents(string: "https://api.themoviedb.org/3/trending/\(type)/week")!
            var query = [URLQueryItem(name: "page", value: "\(page)"),
                         URLQueryItem(name: "language", value: Lang.isEnglish ? "en-US" : "ar")]
            // Short keys go in the URL; the long "read access token" goes in a header.
            let isToken = key.hasPrefix("eyJ")
            if !isToken { query.append(URLQueryItem(name: "api_key", value: key)) }
            parts.queryItems = query
            var request = URLRequest(url: parts.url!)
            if isToken { request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization") }
            guard let (data, _) = try? await URLSession.shared.data(for: request) else { break }
            let results = Xtream.object(data)["results"] as? [[String: Any]] ?? []
            out += results.map { d in
                let names = ["title", "name", "original_title", "original_name"].map { str(d[$0]) }.filter { !$0.isEmpty }
                let path = str(d["backdrop_path"])
                return TrendingTitle(names: names,
                                     backdrop: path.isEmpty ? "" : "https://image.tmdb.org/t/p/w1280" + path,
                                     overview: str(d["overview"]))
            }
        }
        return out
    }

    /// Strips the language prefixes, years and quality tags that servers add to names.
    static func normalize(_ name: String) -> String {
        var text = name.lowercased()
        for pattern in ["\\[[^\\]]*\\]", "\\([^\\)]*\\)", "^\\s*[a-z0-9+]{2,5}\\s*[|:\\-]\\s+", "^\\s*[a-z]{2,3}\\s*\\|",
                        "\\b(19|20)\\d\\d\\s*$", "\\b(4k|uhd|fhd|hd|1080p|720p|multi|sub|dubbed)\\b"] {
            text = text.replacingOccurrences(of: pattern, with: " ", options: .regularExpression)
        }
        var kept = String.UnicodeScalarView()
        for scalar in text.unicodeScalars where CharacterSet.alphanumerics.contains(scalar) { kept.append(scalar) }
        return String(kept)
    }

    static func match(_ titles: [TrendingTitle], in items: [MediaItem]) -> [(MediaItem, TrendingTitle)] {
        var index: [String: MediaItem] = [:]
        for item in items {
            let key = normalize(item.name)
            if !key.isEmpty && index[key] == nil { index[key] = item }
        }
        var used = Set<String>()
        return titles.compactMap { title -> (MediaItem, TrendingTitle)? in
            for name in title.names {
                if let item = index[normalize(name)], used.insert(item.id).inserted { return (item, title) }
            }
            return nil
        }
    }

    static func rows(movies: [MediaItem], series: [MediaItem], key: String) async -> HomeRows {
        var rows = HomeRows()
        rows.newMovies = Array(movies.sorted { $0.added > $1.added }.prefix(30))
        rows.newSeries = Array(series.sorted { $0.added > $1.added }.prefix(30))
        rows.topMovies = Array(movies.sorted { $0.added > $1.added }.prefix(600)
            .sorted { (Double($0.rating) ?? 0) > (Double($1.rating) ?? 0) }.prefix(30))
        guard !key.isEmpty else { return rows }
        let films = match(await trending("movie", key: key), in: movies)
        let shows = match(await trending("tv", key: key), in: series)
        rows.trendingMovies = films.map { $0.0 }
        rows.trendingSeries = shows.map { $0.0 }
        for (item, title) in films + shows {
            rows.backdrops[item.id] = title.backdrop
            rows.overviews[item.id] = title.overview
        }
        return rows
    }
}
