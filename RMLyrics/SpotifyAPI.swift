import Foundation

struct SpotifyAPIError: LocalizedError {
    var status: Int
    var message: String   // Spotify 原文（error.message），不自行猜測
    var retryAfter: Double?

    var errorDescription: String? {
        status > 0 ? "Spotify 錯誤（HTTP \(status)）：\(message)" : message
    }
}

/// 共用 HTTP 層：自動帶 token、401 時 refresh 後重試一次、429 帶 Retry-After。
final class SpotifyAPIClient {
    static let shared = SpotifyAPIClient()
    private init() {}

    func request(method: String, path: String,
                 query: [URLQueryItem] = [],
                 jsonBody: [String: Any]? = nil) async throws -> (Data, Int) {
        guard var tokens = TokenStore.load() else {
            throw SpotifyAPIError(status: 401, message: "尚未登入 Spotify", retryAfter: nil)
        }
        if tokens.expiresAt.timeIntervalSinceNow < 30,
           let refreshed = await refreshTokens(tokens) {
            tokens = refreshed
        }
        var (data, status, retryAfter) = try await rawRequest(
            method: method, path: path, query: query,
            jsonBody: jsonBody, token: tokens.accessToken)
        if status == 401, let refreshed = await refreshTokens(tokens) {
            (data, status, retryAfter) = try await rawRequest(
                method: method, path: path, query: query,
                jsonBody: jsonBody, token: refreshed.accessToken)
        }
        if status == 429 {
            throw SpotifyAPIError(status: 429, message: "請求太頻繁，稍後再試",
                                  retryAfter: retryAfter ?? 5)
        }
        if status >= 400 {
            throw SpotifyAPIError(status: status,
                                  message: Self.errorMessage(from: data),
                                  retryAfter: retryAfter)
        }
        return (data, status)
    }

    private func rawRequest(method: String, path: String,
                            query: [URLQueryItem],
                            jsonBody: [String: Any]?,
                            token: String) async throws -> (Data, Int, Double?) {
        var components = URLComponents(string: "https://api.spotify.com" + path)!
        if !query.isEmpty { components.queryItems = query }
        var req = URLRequest(url: components.url!)
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let jsonBody {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: jsonBody)
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        let http = response as? HTTPURLResponse
        let retryAfter = http?.value(forHTTPHeaderField: "Retry-After")
            .flatMap(Double.init)
        return (data, http?.statusCode ?? -1, retryAfter)
    }

    private func refreshTokens(_ tokens: SpotifyTokens) async -> SpotifyTokens? {
        let clientID = TokenStore.clientID
        guard !clientID.isEmpty, !tokens.refreshToken.isEmpty else { return nil }
        var req = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded",
                     forHTTPHeaderField: "Content-Type")
        let body = "grant_type=refresh_token"
            + "&refresh_token=\(SpotifyCommandExecutor.formEncode(tokens.refreshToken))"
            + "&client_id=\(SpotifyCommandExecutor.formEncode(clientID))"
        req.httpBody = body.data(using: .utf8)
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = json["access_token"] as? String else { return nil }
        let updated = SpotifyTokens(
            accessToken: access,
            refreshToken: json["refresh_token"] as? String ?? tokens.refreshToken,
            expiresAt: Date().addingTimeInterval(json["expires_in"] as? Double ?? 3600))
        TokenStore.save(updated)
        return updated
    }

    static func errorMessage(from data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let error = json["error"] as? [String: Any],
           let message = error["message"] as? String {
            return message
        }
        let text = String(data: data, encoding: .utf8) ?? ""
        return text.isEmpty ? "未知錯誤" : text
    }
}

// MARK: - 播放狀態

struct NowPlayingSample {
    var track: TrackInfo
    var progressMs: Int
    var isPlaying: Bool
    var requestStart: Date
    var requestEnd: Date
    var midpoint: Date {
        requestStart.addingTimeInterval(requestEnd.timeIntervalSince(requestStart) / 2)
    }
}

enum CurrentlyPlayingResult {
    case sample(NowPlayingSample)
    case noPlayback          // 204 或無 item
    case unsupportedItem     // podcast 等非歌曲
}

struct PlayerStateInfo {
    var shuffle: Bool
    var repeatMode: String   // off / context / track
    var volumePercent: Int?
    var deviceName: String?
    var deviceID: String?
}

struct SpotifyDevice: Identifiable {
    var id: String
    var name: String
    var type: String
    var isActive: Bool
    var volumePercent: Int?
}

struct QueueItem: Identifiable {
    var id: String
    var title: String
    var artist: String
    var artworkURL: URL?
}

enum SpotifyPlayerAPI {
    static func currentlyPlaying() async throws -> CurrentlyPlayingResult {
        let start = Date()
        let (data, status) = try await SpotifyAPIClient.shared.request(
            method: "GET", path: "/v1/me/player/currently-playing")
        let end = Date()
        if status == 204 || data.isEmpty { return .noPlayback }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let item = json["item"] as? [String: Any] else { return .noPlayback }
        guard (item["type"] as? String) == "track",
              let track = parseTrack(item) else { return .unsupportedItem }
        return .sample(NowPlayingSample(
            track: track,
            progressMs: json["progress_ms"] as? Int ?? 0,
            isPlaying: json["is_playing"] as? Bool ?? false,
            requestStart: start, requestEnd: end))
    }

    static func parseTrack(_ item: [String: Any]) -> TrackInfo? {
        guard let id = item["id"] as? String,
              let name = item["name"] as? String else { return nil }
        let artists = (item["artists"] as? [[String: Any]] ?? [])
            .compactMap { $0["name"] as? String }
        let album = item["album"] as? [String: Any]
        let images = album?["images"] as? [[String: Any]] ?? []
        // 取中等尺寸封面（約 300px），沒有就取第一張
        let image = images.first {
            let width = $0["width"] as? Int ?? 0
            return width >= 200 && width <= 400
        } ?? images.first
        return TrackInfo(
            id: id, title: name,
            artist: artists.joined(separator: ", "),
            album: album?["name"] as? String ?? "",
            durationMs: item["duration_ms"] as? Int ?? 0,
            artworkURL: (image?["url"] as? String).flatMap(URL.init(string:)),
            uri: item["uri"] as? String ?? "spotify:track:\(id)")
    }

    static func playerState() async throws -> PlayerStateInfo? {
        let (data, status) = try await SpotifyAPIClient.shared.request(
            method: "GET", path: "/v1/me/player")
        if status == 204 || data.isEmpty { return nil }
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        let device = json["device"] as? [String: Any]
        return PlayerStateInfo(
            shuffle: json["shuffle_state"] as? Bool ?? false,
            repeatMode: json["repeat_state"] as? String ?? "off",
            volumePercent: device?["volume_percent"] as? Int,
            deviceName: device?["name"] as? String,
            deviceID: device?["id"] as? String)
    }

    static func devices() async throws -> [SpotifyDevice] {
        let (data, _) = try await SpotifyAPIClient.shared.request(
            method: "GET", path: "/v1/me/player/devices")
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["devices"] as? [[String: Any]] else { return [] }
        return list.compactMap { device in
            guard let id = device["id"] as? String,
                  let name = device["name"] as? String else { return nil }
            return SpotifyDevice(
                id: id, name: name,
                type: device["type"] as? String ?? "",
                isActive: device["is_active"] as? Bool ?? false,
                volumePercent: device["volume_percent"] as? Int)
        }
    }

    static func queue() async throws -> [QueueItem] {
        let (data, _) = try await SpotifyAPIClient.shared.request(
            method: "GET", path: "/v1/me/player/queue")
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["queue"] as? [[String: Any]] else { return [] }
        return list.compactMap { item in
            guard let track = parseTrack(item) else { return nil }
            return QueueItem(id: track.id, title: track.title,
                             artist: track.artist, artworkURL: track.artworkURL)
        }
    }

    static func searchTracks(_ query: String) async throws -> [TrackInfo] {
        let (data, _) = try await SpotifyAPIClient.shared.request(
            method: "GET", path: "/v1/search",
            query: [URLQueryItem(name: "q", value: query),
                    URLQueryItem(name: "type", value: "track"),
                    URLQueryItem(name: "limit", value: "20")])
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tracks = json["tracks"] as? [String: Any],
              let items = tracks["items"] as? [[String: Any]] else { return [] }
        return items.compactMap(parseTrack)
    }

    // MARK: 指令（失敗丟 SpotifyAPIError，UI 顯示原文）

    static func play(uri: String? = nil) async throws {
        var body: [String: Any]? = nil
        if let uri { body = ["uris": [uri]] }
        _ = try await SpotifyAPIClient.shared.request(
            method: "PUT", path: "/v1/me/player/play", jsonBody: body)
    }

    static func pause() async throws {
        _ = try await SpotifyAPIClient.shared.request(
            method: "PUT", path: "/v1/me/player/pause")
    }

    static func next() async throws {
        _ = try await SpotifyAPIClient.shared.request(
            method: "POST", path: "/v1/me/player/next")
    }

    static func previous() async throws {
        _ = try await SpotifyAPIClient.shared.request(
            method: "POST", path: "/v1/me/player/previous")
    }

    static func seek(positionMs: Int) async throws {
        _ = try await SpotifyAPIClient.shared.request(
            method: "PUT", path: "/v1/me/player/seek",
            query: [URLQueryItem(name: "position_ms", value: String(max(0, positionMs)))])
    }

    static func setShuffle(_ on: Bool) async throws {
        _ = try await SpotifyAPIClient.shared.request(
            method: "PUT", path: "/v1/me/player/shuffle",
            query: [URLQueryItem(name: "state", value: on ? "true" : "false")])
    }

    static func setRepeat(_ mode: String) async throws {
        _ = try await SpotifyAPIClient.shared.request(
            method: "PUT", path: "/v1/me/player/repeat",
            query: [URLQueryItem(name: "state", value: mode)])
    }

    static func setVolume(_ percent: Int) async throws {
        _ = try await SpotifyAPIClient.shared.request(
            method: "PUT", path: "/v1/me/player/volume",
            query: [URLQueryItem(name: "volume_percent",
                                 value: String(min(max(percent, 0), 100)))])
    }

    static func transferPlayback(deviceID: String) async throws {
        _ = try await SpotifyAPIClient.shared.request(
            method: "PUT", path: "/v1/me/player",
            jsonBody: ["device_ids": [deviceID], "play": true])
    }

    static func addToQueue(uri: String) async throws {
        _ = try await SpotifyAPIClient.shared.request(
            method: "POST", path: "/v1/me/player/queue",
            query: [URLQueryItem(name: "uri", value: uri)])
    }
}
