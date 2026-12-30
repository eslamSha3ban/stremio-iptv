import Foundation

/// Optional Stremio account, used only to share "Continue watching". Content still comes from the IPTV server.
/// Items use the same ids as the IPTV addon (iptv:m:ID:ext, iptv:s:ID, iptv:e:ID:ext),
/// so the official Stremio app with that addon recognises them.
enum Stremio {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    static var key: String { Secrets.string("stremioKey") }
    static var connected: Bool { !key.isEmpty }

    private static func call(_ method: String, _ body: [String: Any]) async throws -> Any {
        var request = URLRequest(url: URL(string: "https://api.strem.io/api/" + method)!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, _) = try await URLSession.shared.data(for: request)
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        if let error = json["error"] as? [String: Any] {
            throw Failure(errorDescription: error["message"] as? String ?? "Stremio error")
        }
        guard let result = json["result"] else { throw Failure(errorDescription: "Stremio error") }
        return result
    }

    static func login(email: String, password: String) async throws {
        let result = try await call("login", ["type": "Login", "email": email, "password": password, "facebook": false])
        guard let key = (result as? [String: Any])?["authKey"] as? String else {
            throw Failure(errorDescription: "Stremio error")
        }
        Secrets.setString(key, for: "stremioKey")
    }

    static func logout() { Secrets.setString("", for: "stremioKey") }

    static func library() async throws -> [[String: Any]] {
        let result = try await call("datastoreGet", ["authKey": key, "collection": "libraryItem", "ids": [String](), "all": true])
        return result as? [[String: Any]] ?? []
    }

    static func put(_ changes: [[String: Any]]) async throws {
        _ = try await call("datastorePut", ["authKey": key, "collection": "libraryItem", "changes": changes])
    }

    static func string(_ date: Date) -> String {
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return format.string(from: date)
    }

    static func date(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        let format = ISO8601DateFormatter()
        format.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = format.date(from: text) { return date }
        format.formatOptions = [.withInternetDateTime]
        return format.date(from: text)
    }
}
