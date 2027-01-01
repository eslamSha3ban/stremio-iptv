import Foundation

struct Account: Codable, Equatable {
    var server: String
    var username: String
    var password: String
}

struct AccountInfo {
    var status = ""
    var expires: Date?
    var active = ""
    var maxConnections = ""
}

enum XtreamError: LocalizedError {
    case badURL, auth, server(Int), badData
    var errorDescription: String? {
        switch self {
        case .badURL: return L("رابط السيرفر غير صحيح", "Invalid server URL")
        case .auth: return L("اسم المستخدم أو كلمة السر غلط، أو الاشتراك منتهي", "Wrong username or password, or the subscription expired")
        case .server(let code): return L("السيرفر رد بخطأ", "Server error") + " (\(code))"
        case .badData: return L("السيرفر رجّع بيانات غير مفهومة", "The server returned unreadable data")
        }
    }
}

/// JSON helpers: Xtream servers mix strings and numbers freely.
func str(_ value: Any?) -> String {
    if let s = value as? String { return s }
    if let n = value as? NSNumber { return n.stringValue }
    return ""
}
func num(_ value: Any?) -> Int { Int(str(value)) ?? Int(Double(str(value)) ?? 0) }

struct Xtream {
    let account: Account

    /// Accepts "host:port", a full URL, or a pasted get.php / player_api.php link.
    static func normalize(server: String, username: String, password: String) -> Account? {
        var text = server.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.lowercased().hasPrefix("http") { text = "http://" + text }
        guard var parts = URLComponents(string: text), parts.host?.isEmpty == false else { return nil }
        var user = username.trimmingCharacters(in: .whitespaces)
        var pass = password.trimmingCharacters(in: .whitespaces)
        if user.isEmpty { user = parts.queryItems?.first { $0.name == "username" }?.value ?? "" }
        if pass.isEmpty { pass = parts.queryItems?.first { $0.name == "password" }?.value ?? "" }
        parts.query = nil
        parts.fragment = nil
        var path = parts.path
        for file in ["player_api.php", "get.php", "xmltv.php"] {
            path = path.replacingOccurrences(of: file, with: "")
        }
        while path.hasSuffix("/") { path.removeLast() }
        parts.path = path
        guard let base = parts.string, !user.isEmpty, !pass.isEmpty else { return nil }
        return Account(server: base, username: user, password: pass)
    }

    func apiURL(_ action: String?, _ extra: [String: String] = [:]) throws -> URL {
        guard var parts = URLComponents(string: account.server + "/player_api.php") else { throw XtreamError.badURL }
        var query = [URLQueryItem(name: "username", value: account.username),
                     URLQueryItem(name: "password", value: account.password)]
        if let action { query.append(URLQueryItem(name: "action", value: action)) }
        query += extra.map { URLQueryItem(name: $0.key, value: $0.value) }
        parts.queryItems = query
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw XtreamError.badURL }
        return url
    }

    func fetch(_ action: String?, _ extra: [String: String] = [:]) async throws -> Data {
        var request = URLRequest(url: try apiURL(action, extra))
        request.timeoutInterval = 60
        request.cachePolicy = .reloadIgnoringLocalCacheData
        // Some panels refuse unknown clients; identify as the player library the app uses.
        request.setValue("VLC/3.0.20 LibVLC/3.0.20", forHTTPHeaderField: "User-Agent")
        // Panels often refuse bursts of requests for a moment, so try again before giving up.
        var code = 0
        for attempt in 0..<3 {
            if attempt > 0 { try await Task.sleep(nanoseconds: UInt64(attempt) * 2_000_000_000) }
            let (data, response) = try await URLSession.shared.data(for: request)
            code = (response as? HTTPURLResponse)?.statusCode ?? 200
            if code < 400 { return data }
        }
        throw XtreamError.server(code)
    }

    static func object(_ data: Data) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
    static func array(_ data: Data) throws -> [[String: Any]] {
        guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { throw XtreamError.badData }
        return list.compactMap { $0 as? [String: Any] }
    }

    func login() async throws -> AccountInfo {
        let root = Self.object(try await fetch(nil))
        guard let user = root["user_info"] as? [String: Any], num(user["auth"]) == 1 else { throw XtreamError.auth }
        let status = str(user["status"])
        if !status.isEmpty && status.lowercased() != "active" { throw XtreamError.auth }
        let exp = num(user["exp_date"])
        return AccountInfo(status: status,
                           expires: exp > 0 ? Date(timeIntervalSince1970: TimeInterval(exp)) : nil,
                           active: str(user["active_cons"]),
                           maxConnections: str(user["max_connections"]))
    }

    static func categories(_ data: Data) throws -> [MediaCategory] {
        try array(data).map { MediaCategory(id: str($0["category_id"]), name: str($0["category_name"])) }
    }

    static func items(_ data: Data, kind: Kind) throws -> [MediaItem] {
        var seen = Set<String>()
        return try array(data).compactMap { d -> MediaItem? in
            let id = str(kind == .series ? d["series_id"] : d["stream_id"])
            guard !id.isEmpty, seen.insert(id).inserted else { return nil }
            return MediaItem(kind: kind, streamID: id, name: str(d["name"]),
                             image: str(kind == .series ? d["cover"] : d["stream_icon"]),
                             categoryID: str(d["category_id"]),
                             ext: str(d["container_extension"]),
                             rating: str(d["rating"]),
                             added: num(kind == .series ? d["last_modified"] : d["added"]))
        }
    }

    private static func details(_ info: [String: Any]) -> Details {
        var out = Details()
        out.plot = str(info["plot"])
        out.genre = str(info["genre"])
        out.cast = str(info["cast"])
        out.year = String(str(info["releasedate"] ?? info["releaseDate"]).prefix(4))
        out.rating = str(info["rating"])
        out.duration = str(info["duration"])
        out.backdrop = (info["backdrop_path"] as? [Any])?.first.map { str($0) } ?? ""
        return out
    }

    func movieDetails(_ id: String) async throws -> Details {
        let root = Self.object(try await fetch("get_vod_info", ["vod_id": id]))
        return Self.details(root["info"] as? [String: Any] ?? [:])
    }

    func series(_ id: String) async throws -> (Details, [Episode]) {
        let root = Self.object(try await fetch("get_series_info", ["series_id": id]))
        var groups: [[Any]] = []
        if let dict = root["episodes"] as? [String: Any] {
            groups = dict.values.compactMap { $0 as? [Any] }
        } else if let list = root["episodes"] as? [Any] {
            groups = list.compactMap { $0 as? [Any] }
        }
        let episodes = groups.flatMap { $0 }.compactMap { raw -> Episode? in
            guard let d = raw as? [String: Any], !str(d["id"]).isEmpty else { return nil }
            let info = d["info"] as? [String: Any] ?? [:]
            return Episode(id: str(d["id"]), season: num(d["season"]), number: num(d["episode_num"]),
                           title: str(d["title"]), ext: str(d["container_extension"]),
                           image: str(info["movie_image"]), plot: str(info["plot"]))
        }.sorted { ($0.season, $0.number) < ($1.season, $1.number) }
        return (Self.details(root["info"] as? [String: Any] ?? [:]), episodes)
    }

    func epg(_ streamID: String) async throws -> [Program] {
        let root = Self.object(try await fetch("get_short_epg", ["stream_id": streamID, "limit": "4"]))
        let list = root["epg_listings"] as? [[String: Any]] ?? []
        return list.compactMap { d -> Program? in
            let raw = str(d["title"])
            let title = Data(base64Encoded: raw).flatMap { String(data: $0, encoding: .utf8) } ?? raw
            let start = num(d["start_timestamp"]), end = num(d["stop_timestamp"])
            guard start > 0, end > start else { return nil }
            return Program(title: title, start: Date(timeIntervalSince1970: TimeInterval(start)),
                           end: Date(timeIntervalSince1970: TimeInterval(end)))
        }
    }

    private func path(_ type: String, _ file: String) -> URL? {
        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
        let user = account.username.addingPercentEncoding(withAllowedCharacters: allowed) ?? account.username
        let pass = account.password.addingPercentEncoding(withAllowedCharacters: allowed) ?? account.password
        return URL(string: "\(account.server)/\(type)/\(user)/\(pass)/\(file)")
    }
    func liveURLs(_ id: String) -> [URL] { [path("live", id + ".ts"), path("live", id + ".m3u8")].compactMap { $0 } }
    func movieURL(_ id: String, ext: String) -> URL? { path("movie", id + "." + (ext.isEmpty ? "mp4" : ext)) }
    func episodeURL(_ id: String, ext: String) -> URL? { path("series", id + "." + (ext.isEmpty ? "mp4" : ext)) }
}
