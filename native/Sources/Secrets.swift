import Foundation
import Security

/// Small secret storage. iOS uses the Keychain. The Mac build is not signed with a fixed
/// identity, so the Keychain would ask for the password after every update; it uses a
/// file readable only by the current user instead.
enum Secrets {
    static func save(_ data: Data?, for name: String) {
        #if os(macOS)
        let url = file(name)
        guard let data else { try? FileManager.default.removeItem(at: url); deleteKeychain(name); return }
        FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600])
        #else
        deleteKeychain(name)
        guard let data else { return }
        var add = query(name)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
        #endif
    }

    static func load(_ name: String) -> Data? {
        #if os(macOS)
        if let data = try? Data(contentsOf: file(name)) { return data }
        // Move a login saved by the first version out of the Keychain.
        guard name == "xtream", let old = readKeychain(name) else { return nil }
        save(old, for: name)
        return old
        #else
        return readKeychain(name)
        #endif
    }

    static func string(_ name: String) -> String {
        load(name).flatMap { String(data: $0, encoding: .utf8) } ?? ""
    }
    static func setString(_ value: String, for name: String) {
        let clean = value.trimmingCharacters(in: .whitespacesAndNewlines)
        save(clean.isEmpty ? nil : Data(clean.utf8), for: name)
    }

    private static func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "com.islam.tv",
         kSecAttrAccount as String: name]
    }
    private static func deleteKeychain(_ name: String) { SecItemDelete(query(name) as CFDictionary) }
    private static func readKeychain(_ name: String) -> Data? {
        var q = query(name)
        q[kSecReturnData as String] = true
        var result: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &result) == errSecSuccess else { return nil }
        return result as? Data
    }
    #if os(macOS)
    private static func file(_ name: String) -> URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Madar", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        return dir.appendingPathComponent(name)
    }
    #endif
}
