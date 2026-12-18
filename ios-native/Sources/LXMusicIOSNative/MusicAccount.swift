import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Security)
import Security
#endif

enum MusicAccountError: LocalizedError {
    case invalidCredential, expired, incomplete, storage
    var errorDescription: String? {
        switch self {
        case .invalidCredential: "未取得有效登录信息，请完成网页登录。"
        case .expired: "登录已失效或无法读取歌单，请重新登录。"
        case .incomplete: "歌单未完整读取，请重试。"
        case .storage: "无法读写账号凭据，请重试。"
        }
    }
}

struct MusicAccount: Codable, Sendable {
    static let sites: [MusicSite] = [.tx, .wy, .kg, .kw]
    let site: MusicSite
    var userID: String
    let cookie: String
    let deviceID: String

    static func loginURL(_ site: MusicSite) -> URL {
        let host: String = switch site {
        case .tx: "y.qq.com"
        case .wy: "music.163.com"
        case .kg: "www.kugou.com"
        default: "www.kuwo.cn"
        }
        return URL(string: "https://" + host + "/")!
    }

    static func accepts(host: String, site: MusicSite) -> Bool {
        switch site {
        case .tx: ["y.qq.com", "u.y.qq.com", "c.y.qq.com"].contains(host)
        case .wy: host == "music.163.com"
        case .kg: ["www.kugou.com", "gateway.kugou.com"].contains(host)
        case .kw: ["www.kuwo.cn", "nplserver.kuwo.cn"].contains(host)
        default: false
        }
    }

    static func cookies(_ text: String) throws -> [String: String] {
        guard text.utf8.count <= 32_768, !text.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
            throw MusicAccountError.invalidCredential
        }
        var result: [String: String] = [:]
        for pair in text.split(separator: ";") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2 else { throw MusicAccountError.invalidCredential }
            let name = parts[0].trimmingCharacters(in: .whitespaces)
            let value = parts[1].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, name.utf8.allSatisfy({ (33...126).contains($0) && ![34, 44, 59, 61, 92].contains($0) }) else {
                throw MusicAccountError.invalidCredential
            }
            if !value.isEmpty { result[name] = value }
        }
        return result
    }

    init(site: MusicSite, cookie: String) throws {
        let values = try Self.cookies(cookie)
        let user: String, token: String
        switch site {
        case .wy: user = ""; token = values["MUSIC_U"] ?? ""
        case .tx:
            let raw = values["uin"] ?? ""
            user = raw.hasPrefix("o") ? String(raw.dropFirst()) : raw
            token = values["qm_keyst"] ?? values["qqmusic_key"] ?? ""
        case .kg: user = values["KugooID"] ?? values["userid"] ?? ""; token = values["t"] ?? values["token"] ?? ""
        case .kw: user = values["userid"] ?? ""; token = values["websid"] ?? ""
        default: throw MusicAccountError.invalidCredential
        }
        guard !token.isEmpty, site == .wy || (Int64(user) ?? 0) > 0 else { throw MusicAccountError.invalidCredential }
        self.site = site; userID = user
        self.cookie = values.keys.sorted().map { "\($0)=\(values[$0]!)" }.joined(separator: "; ")
        deviceID = values["mid"] ?? String(UInt64.random(in: 1...UInt64.max))
    }
}

// An isolated session never puts account cookies in the catalog/script session or follows a credential redirect.
private final class MusicAccountRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum MusicAccountHTTP {
    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil; config.urlCredentialStorage = nil; config.urlCache = nil
        config.timeoutIntervalForResource = 30
        return URLSession(configuration: config, delegate: MusicAccountRedirects(), delegateQueue: nil)
    }()
    static let transport: NativeCatalog.Transport = { try await session.data(for: $0) }
}

#if canImport(Security)
enum MusicAccountKeychain {
    // New namespace is deliberately separate from LegacyAccountCleanup.
    static let service = "LXMusic.playlist-account.v2"
    private static func query(_ site: MusicSite) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: site.rawValue]
    }
    static func read(_ site: MusicSite) throws -> MusicAccount? {
        var query = query(site)
        query[kSecReturnData as String] = true; query[kSecMatchLimit as String] = kSecMatchLimitOne
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data,
              let account = try? JSONDecoder().decode(MusicAccount.self, from: data), account.site == site else {
            throw MusicAccountError.storage
        }
        return account
    }
    static func save(_ account: MusicAccount) throws {
        let data = try JSONEncoder().encode(account)
        let attributes: [String: Any] = [kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
        var status = SecItemUpdate(query(account.site) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(account.site).merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw MusicAccountError.storage }
    }
    static func delete(_ site: MusicSite) throws {
        let status = SecItemDelete(query(site) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw MusicAccountError.storage }
    }
}
#endif
