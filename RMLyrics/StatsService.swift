import Foundation

/// RM SoundStats 統計 API（與歌詞核心分離）。
/// 注意 endpoint 世代：收藏走 /me/library、建歌單 POST /me/playlists、
/// 加歌 POST /playlists/{id}/items；舊 /me/tracks、/users/{id}/playlists、
/// /playlists/{id}/tracks 已被 Spotify 移除，不要用。
enum TopRange: String, CaseIterable, Identifiable {
    case shortTerm = "short_term"
    case mediumTerm = "medium_term"
    case longTerm = "long_term"
    var id: String { rawValue }
    var label: String {
        switch self {
        case .shortTerm: return "4 週"
        case .mediumTerm: return "6 個月"
        case .longTerm: return "所有時間"
        }
    }
}

struct TopTrackItem: Identifiable {
    var rank: Int
    var track: TrackInfo
    var id: String { track.id }
}

struct TopArtistItem: Identifiable {
    var rank: Int
    var id: String
    var name: String
    var imageURL: URL?
    var popularity: Int?
    var followers: Int?
}

struct RecentItem: Identifiable {
    var track: TrackInfo
    var playedAt: Date
    var id: String { "\(playedAt.timeIntervalSince1970)-\(track.id)" }
}

enum StatsService {
    static func topTracks(range: TopRange, limit: Int = 50) async throws -> [TopTrackItem] {
        let (data, _) = try await SpotifyAPIClient.shared.request(
            method: "GET", path: "/v1/me/top/tracks",
            query: [URLQueryItem(name: "time_range", value: range.rawValue),
                    URLQueryItem(name: "limit", value: String(limit))])
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["items"] as? [[String: Any]] else { return [] }
        return items.enumerated().compactMap { index, item in
            SpotifyPlayerAPI.parseTrack(item).map {
                TopTrackItem(rank: index + 1, track: $0)
            }
        }
    }

    static func topArtists(range: TopRange, limit: Int = 50) async throws -> [TopArtistItem] {
        let (data, _) = try await SpotifyAPIClient.shared.request(
            method: "GET", path: "/v1/me/top/artists",
            query: [URLQueryItem(name: "time_range", value: range.rawValue),
                    URLQueryItem(name: "limit", value: String(limit))])
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["items"] as? [[String: Any]] else { return [] }
        return items.enumerated().compactMap { index, item in
            guard let id = item["id"] as? String,
                  let name = item["name"] as? String else { return nil }
            let images = item["images"] as? [[String: Any]] ?? []
            let image = images.first {
                let width = $0["width"] as? Int ?? 0
                return width >= 200 && width <= 400
            } ?? images.first
            let followers = (item["followers"] as? [String: Any])?["total"] as? Int
            return TopArtistItem(
                rank: index + 1, id: id, name: name,
                imageURL: (image?["url"] as? String).flatMap(URL.init(string:)),
                popularity: item["popularity"] as? Int,
                followers: followers)
        }
    }

    static func recentlyPlayed(limit: Int = 50) async throws -> [RecentItem] {
        let (data, _) = try await SpotifyAPIClient.shared.request(
            method: "GET", path: "/v1/me/player/recently-played",
            query: [URLQueryItem(name: "limit", value: String(limit))])
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = json["items"] as? [[String: Any]] else { return [] }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let fallback = ISO8601DateFormatter()
        return items.compactMap { item in
            guard let trackDict = item["track"] as? [String: Any],
                  let track = SpotifyPlayerAPI.parseTrack(trackDict),
                  let playedAtText = item["played_at"] as? String,
                  let playedAt = formatter.date(from: playedAtText)
                    ?? fallback.date(from: playedAtText) else { return nil }
            return RecentItem(track: track, playedAt: playedAt)
        }
    }

    // MARK: 收藏（/me/library，uris 放 query 並 encode）

    static func savedStates(uris: [String]) async throws -> [String: Bool] {
        guard !uris.isEmpty else { return [:] }
        var result: [String: Bool] = [:]
        // 分批 50，避免 URL 過長
        for chunk in stride(from: 0, to: uris.count, by: 50).map({
            Array(uris[$0..<min($0 + 50, uris.count)])
        }) {
            let (data, _) = try await SpotifyAPIClient.shared.request(
                method: "GET", path: "/v1/me/library",
                query: [URLQueryItem(name: "uris", value: chunk.joined(separator: ","))])
            if let flags = try? JSONSerialization.jsonObject(with: data) as? [Bool] {
                for (uri, flag) in zip(chunk, flags) { result[uri] = flag }
            }
        }
        return result
    }

    static func setSaved(uri: String, saved: Bool) async throws {
        _ = try await SpotifyAPIClient.shared.request(
            method: saved ? "PUT" : "DELETE", path: "/v1/me/library",
            query: [URLQueryItem(name: "uris", value: uri)])
    }

    // MARK: 一鍵歌單（新 endpoint）

    struct CreatedPlaylist {
        var id: String
        var name: String
        var url: URL?
    }

    static func createPlaylist(name: String, trackURIs: [String]) async throws
        -> CreatedPlaylist {
        let (data, _) = try await SpotifyAPIClient.shared.request(
            method: "POST", path: "/v1/me/playlists",
            jsonBody: ["name": name, "public": false,
                       "description": "由 RM歌詞（RM SoundStats）產生"])
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = json["id"] as? String else {
            throw SpotifyAPIError(status: -1, message: "建立歌單回應無法解析",
                                  retryAfter: nil)
        }
        let urlText = (json["external_urls"] as? [String: Any])?["spotify"] as? String
        // 分批加入（每批 100）
        for chunk in stride(from: 0, to: trackURIs.count, by: 100).map({
            Array(trackURIs[$0..<min($0 + 100, trackURIs.count)])
        }) {
            _ = try await SpotifyAPIClient.shared.request(
                method: "POST", path: "/v1/playlists/\(id)/items",
                jsonBody: ["uris": chunk])
        }
        return CreatedPlaylist(id: id, name: name,
                               url: urlText.flatMap(URL.init(string:)))
    }
}
