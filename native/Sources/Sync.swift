import Foundation
import CryptoKit

struct FavoriteChange: Codable {
    var item: MediaItem
    var on: Bool
    var date: Date
}

/// Watch history and favorites of one IPTV account.
struct UserData: Codable {
    var progress: [String: WatchProgress] = [:]
    var favorites: [String: FavoriteChange] = [:]
    /// When each title was removed from "continue watching".
    var removed: [String: Date] = [:]
    var cleared = Date.distantPast

    /// Newest change wins, so both devices end up with the same result.
    func merged(with other: UserData) -> UserData {
        var out = UserData()
        out.cleared = max(cleared, other.cleared)
        out.removed = removed.merging(other.removed) { max($0, $1) }
        out.favorites = favorites.merging(other.favorites) { $0.date >= $1.date ? $0 : $1 }
        let all = progress.merging(other.progress) { $0.date >= $1.date ? $0 : $1 }
        let kept = all.values
            .filter { $0.date > out.cleared && $0.date > (out.removed[$0.item.id] ?? .distantPast) }
            .sorted { $0.date > $1.date }
            .prefix(300)
        out.progress = Dictionary(uniqueKeysWithValues: kept.map { ($0.id, $0) })
        return out
    }
}

/// Stores a JSON file in a private GitHub repository owned by the user.
struct GitHubSync {
    let token: String
    let repo: String

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    static func fileName(for accountKey: String) -> String {
        SHA256.hash(data: Data(accountKey.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined() + ".json"
    }

    private func send(_ path: String, method: String = "GET", body: [String: Any]? = nil) async throws -> (Int, [String: Any]) {
        guard let url = URL(string: "https://api.github.com" + path) else { throw Failure(message: "URL") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        if let body { request.httpBody = try JSONSerialization.data(withJSONObject: body) }
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw Failure(message: L("المفتاح غلط أو منتهي", "The token is wrong or expired")) }
        return (code, Xtream.object(data))
    }

    /// Downloads, merges with the local copy, uploads, and returns the merged result.
    func sync(_ local: UserData, file: String) async throws -> UserData {
        let (_, user) = try await send("/user")
        let owner = str(user["login"])
        let (repoCode, info) = try await send("/repos/\(owner)/\(repo)")
        guard repoCode == 200 else {
            throw Failure(message: L("الـ repo مش موجود أو المفتاح مالوش صلاحية عليه", "Repository not found or not allowed for this token"))
        }
        guard info["private"] as? Bool == true else {
            throw Failure(message: L("لازم الـ repo يكون Private", "The repository must be private"))
        }
        let path = "/repos/\(owner)/\(repo)/contents/\(file)"
        for _ in 0..<3 {
            let (code, current) = try await send(path)
            guard code == 200 || code == 404 else { throw Failure(message: "GitHub \(code)") }
            var remote = UserData()
            if code == 200 {
                let raw = str(current["content"]).replacingOccurrences(of: "\n", with: "")
                guard let data = Data(base64Encoded: raw),
                      let decoded = try? JSONDecoder().decode(UserData.self, from: data) else {
                    throw Failure(message: L("ملف المزامنة تالف", "The sync file is damaged"))
                }
                remote = decoded
            }
            let merged = local.merged(with: remote)
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            let data = try encoder.encode(merged)
            if code == 200, let old = try? encoder.encode(remote), old == data { return merged }
            var body: [String: Any] = ["message": "Falak sync", "content": data.base64EncodedString()]
            if code == 200 { body["sha"] = str(current["sha"]) }
            let (put, _) = try await send(path, method: "PUT", body: body)
            if put == 200 || put == 201 { return merged }
            if put != 409 && put != 422 {
                throw Failure(message: L("المفتاح محتاج صلاحية Contents: Read and write", "The token needs Contents: Read and write") + " (\(put))")
            }
        }
        throw Failure(message: L("حاول تاني", "Try again"))
    }
}
