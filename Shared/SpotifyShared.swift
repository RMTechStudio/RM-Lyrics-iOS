import Foundation
import Security
import AppIntents

/// Spotify token 共用儲存（主 App 與 Widget Extension 都編譯這支）。
/// 優先存 shared keychain access group，讓動態島／小工具按鈕也能下播放指令；
/// 證書 profile 沒給該 entitlement 時退回 App 自己的 keychain（登入照常，
/// 只是 extension 按鈕可能拿不到 token，主 App 內控制不受影響）。
struct SpotifyTokens: Codable {
    var accessToken: String
    var refreshToken: String
    var expiresAt: Date
}

enum TokenStore {
    private static let service = "com.cpmrm.RMLyrics.spotify"
    private static let account = "tokens"
    // 不指定 kSecAttrAccessGroup：entitlements 只列 shared group 時，
    // 它就是預設 group，主 App 與 extension 都讀得到；
    // profile 沒給該 entitlement 時退回各自的預設 group（extension 讀不到，優雅降級）。
    private static func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    static func save(_ tokens: SpotifyTokens) {
        guard let data = try? JSONEncoder().encode(tokens) else { return }
        var query = baseQuery()
        SecItemDelete(query as CFDictionary)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] =
            kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(query as CFDictionary, nil)
    }

    static func load() -> SpotifyTokens? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(SpotifyTokens.self, from: data)
    }

    static func clear() {
        SecItemDelete(baseQuery() as CFDictionary)
    }

    /// Client ID 不是 secret（PKCE 公開識別碼），存 App Group defaults 供 extension refresh 用；
    /// App Group 不可用時 extension 指令在 token 過期後會失敗，主 App 回前景會修復。
    static var clientID: String {
        get { AppGroup.defaults?.string(forKey: "spotify.clientID") ?? "" }
        set { AppGroup.defaults?.set(newValue, forKey: "spotify.clientID") }
    }
}

enum PlaybackCommand {
    case toggle, next, previous
}

/// 播放指令執行器：動態島／小工具按鈕與主 App 共用同一條路。
/// 401 時用 refresh token 換新 access token 再重試一次。
enum SpotifyCommandExecutor {
    static func perform(_ command: PlaybackCommand) async {
        guard var tokens = TokenStore.load() else { return }
        if tokens.expiresAt.timeIntervalSinceNow < 30,
           let refreshed = await refresh(tokens) {
            tokens = refreshed
        }
        let endpoint: (method: String, path: String)
        switch command {
        case .toggle:
            // 先查目前狀態再決定 play / pause
            let playing = await isPlaying(tokens.accessToken)
            endpoint = playing ? ("PUT", "/v1/me/player/pause")
                               : ("PUT", "/v1/me/player/play")
        case .next:
            endpoint = ("POST", "/v1/me/player/next")
        case .previous:
            endpoint = ("POST", "/v1/me/player/previous")
        }
        var status = await request(method: endpoint.method, path: endpoint.path,
                                   token: tokens.accessToken)
        if status == 401, let refreshed = await refresh(tokens) {
            status = await request(method: endpoint.method, path: endpoint.path,
                                   token: refreshed.accessToken)
        }
        _ = status
    }

    private static func isPlaying(_ token: String) async -> Bool {
        var req = URLRequest(url: URL(string:
            "https://api.spotify.com/v1/me/player/currently-playing")!)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        return json["is_playing"] as? Bool ?? false
    }

    private static func request(method: String, path: String, token: String) async -> Int {
        var req = URLRequest(url: URL(string: "https://api.spotify.com" + path)!)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (_, response) = try? await URLSession.shared.data(for: req)
        else { return -1 }
        return (response as? HTTPURLResponse)?.statusCode ?? -1
    }

    private static func refresh(_ tokens: SpotifyTokens) async -> SpotifyTokens? {
        let clientID = TokenStore.clientID
        guard !clientID.isEmpty, !tokens.refreshToken.isEmpty else { return nil }
        var req = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded",
                     forHTTPHeaderField: "Content-Type")
        let body = "grant_type=refresh_token"
            + "&refresh_token=\(formEncode(tokens.refreshToken))"
            + "&client_id=\(formEncode(clientID))"
        req.httpBody = body.data(using: .utf8)
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = json["access_token"] as? String
        else { return nil }
        let expiresIn = json["expires_in"] as? Double ?? 3600
        let updated = SpotifyTokens(
            accessToken: access,
            refreshToken: json["refresh_token"] as? String ?? tokens.refreshToken,
            expiresAt: Date().addingTimeInterval(expiresIn))
        TokenStore.save(updated)
        return updated
    }

    static func formEncode(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }
}

// MARK: - 動態島按鈕（LiveActivityIntent，iOS 17 interactive Live Activity）

struct TogglePlaybackLiveIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "播放／暫停"
    func perform() async throws -> some IntentResult {
        await SpotifyCommandExecutor.perform(.toggle)
        return .result()
    }
}

struct NextTrackLiveIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "下一首"
    func perform() async throws -> some IntentResult {
        await SpotifyCommandExecutor.perform(.next)
        return .result()
    }
}

struct PreviousTrackLiveIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "上一首"
    func perform() async throws -> some IntentResult {
        await SpotifyCommandExecutor.perform(.previous)
        return .result()
    }
}

// MARK: - 小工具按鈕（AudioPlaybackIntent，系統在主 App 程序執行）

struct TogglePlaybackWidgetIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "播放／暫停"
    func perform() async throws -> some IntentResult {
        await SpotifyCommandExecutor.perform(.toggle)
        return .result()
    }
}

struct NextTrackWidgetIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "下一首"
    func perform() async throws -> some IntentResult {
        await SpotifyCommandExecutor.perform(.next)
        return .result()
    }
}

struct PreviousTrackWidgetIntent: AudioPlaybackIntent {
    static var title: LocalizedStringResource = "上一首"
    func perform() async throws -> some IntentResult {
        await SpotifyCommandExecutor.perform(.previous)
        return .result()
    }
}
