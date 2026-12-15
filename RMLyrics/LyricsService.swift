import Foundation

/// LRCLIB 歌詞（https://lrclib.net，無需 key）。
/// 查詢順序：/api/get 含 album+duration → 不含 album → /api/search 模糊搜尋
/// （duration ±3 秒過濾、優先 syncedLyrics）。
/// 網路失敗回 .failed（不快取，引擎退避重試）；確定查無才回 .notFound 並快取。
final class LyricsService {
    static let shared = LyricsService()
    private init() {}

    private var memoryCache: [String: LyricsState] = [:]
    private let cacheQueue = DispatchQueue(label: "rmlyrics.lyricsCache")

    private var diskCacheDirectory: URL? {
        let base = FileManager.default.urls(for: .cachesDirectory,
                                            in: .userDomainMask).first
        let dir = base?.appendingPathComponent("lyrics", isDirectory: true)
        if let dir {
            try? FileManager.default.createDirectory(
                at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private struct CachedLyrics: Codable {
        var kind: String        // synced / plain / instrumental / notFound
        var lines: [LyricLine]
        var plainText: String
    }

    func lyrics(for track: TrackInfo) async -> LyricsState {
        if let cached = cachedState(trackID: track.id) { return cached }

        // 1) 精確查詢（含 album + duration）
        var result = await getExact(track: track, includeAlbum: true)
        // 2) 精確查詢（不含 album；LRCLIB 對未快取 album 查詢偶爾回 503）
        if case .failed = result {
            result = await getExact(track: track, includeAlbum: false)
        }
        // 3) 模糊搜尋
        if case .failed = result {
            // 網路真的不通時搜尋也會失敗；仍試一次，失敗就回 failed 讓引擎重試
            result = await search(track: track)
        } else if case .notFound = result {
            result = await search(track: track)
        }

        if case .failed = result {
            return result   // 不快取失敗
        }
        store(result, trackID: track.id)
        return result
    }

    // MARK: LRCLIB requests

    private func request(path: String, query: [URLQueryItem]) async
        -> (status: Int, data: Data?) {
        var components = URLComponents(string: "https://lrclib.net" + path)!
        components.queryItems = query
        var req = URLRequest(url: components.url!)
        req.setValue("RM Lyrics/1.0.0 (iOS; personal use)",
                     forHTTPHeaderField: "Lrclib-Client")
        req.timeoutInterval = 12
        do {
            let (data, response) = try await URLSession.shared.data(for: req)
            return ((response as? HTTPURLResponse)?.statusCode ?? -1, data)
        } catch {
            return (-1, nil)
        }
    }

    private func getExact(track: TrackInfo, includeAlbum: Bool) async -> LyricsState {
        var query = [
            URLQueryItem(name: "track_name", value: track.title),
            URLQueryItem(name: "artist_name", value: track.artist),
            URLQueryItem(name: "duration",
                         value: String(Int(track.duration.rounded()))),
        ]
        if includeAlbum, !track.album.isEmpty {
            query.append(URLQueryItem(name: "album_name", value: track.album))
        }
        let (status, data) = await request(path: "/api/get", query: query)
        if status == 404 { return .notFound }
        guard status == 200, let data,
              let record = try? JSONSerialization.jsonObject(with: data)
                as? [String: Any] else {
            return .failed("LRCLIB HTTP \(status)")
        }
        return state(fromRecord: record)
    }

    private func search(track: TrackInfo) async -> LyricsState {
        let query = [
            URLQueryItem(name: "track_name", value: track.title),
            URLQueryItem(name: "artist_name", value: track.artist),
        ]
        let (status, data) = await request(path: "/api/search", query: query)
        if status == 404 { return .notFound }
        guard status == 200, let data,
              let records = try? JSONSerialization.jsonObject(with: data)
                as? [[String: Any]] else {
            return .failed("LRCLIB search HTTP \(status)")
        }
        // duration ±3 秒過濾，優先有 syncedLyrics
        let candidates = records.filter { record in
            guard let duration = record["duration"] as? Double else { return false }
            return abs(duration - track.duration) <= 3
        }
        let sorted = candidates.sorted { a, b in
            let aSynced = (a["syncedLyrics"] as? String)?.isEmpty == false
            let bSynced = (b["syncedLyrics"] as? String)?.isEmpty == false
            if aSynced != bSynced { return aSynced }
            let aDiff = abs((a["duration"] as? Double ?? 0) - track.duration)
            let bDiff = abs((b["duration"] as? Double ?? 0) - track.duration)
            return aDiff < bDiff
        }
        guard let best = sorted.first else { return .notFound }
        return state(fromRecord: best)
    }

    private func state(fromRecord record: [String: Any]) -> LyricsState {
        if record["instrumental"] as? Bool == true { return .instrumental }
        if let synced = record["syncedLyrics"] as? String, !synced.isEmpty {
            let lines = LRCParser.parse(synced)
            if !lines.isEmpty { return .synced(lines) }
        }
        if let plain = record["plainLyrics"] as? String, !plain.isEmpty {
            return .plain(plain)
        }
        return .notFound
    }

    // MARK: Cache

    private func cachedState(trackID: String) -> LyricsState? {
        if let memory = cacheQueue.sync(execute: { memoryCache[trackID] }) {
            return memory
        }
        guard let dir = diskCacheDirectory else { return nil }
        let file = dir.appendingPathComponent("\(trackID).json")
        guard let data = try? Data(contentsOf: file),
              let cached = try? JSONDecoder().decode(CachedLyrics.self, from: data)
        else { return nil }
        let state: LyricsState
        switch cached.kind {
        case "synced": state = .synced(cached.lines)
        case "plain": state = .plain(cached.plainText)
        case "instrumental": state = .instrumental
        default: state = .notFound
        }
        cacheQueue.sync { memoryCache[trackID] = state }
        return state
    }

    private func store(_ state: LyricsState, trackID: String) {
        cacheQueue.sync { memoryCache[trackID] = state }
        let cached: CachedLyrics
        switch state {
        case .synced(let lines):
            cached = CachedLyrics(kind: "synced", lines: lines, plainText: "")
        case .plain(let text):
            cached = CachedLyrics(kind: "plain", lines: [], plainText: text)
        case .instrumental:
            cached = CachedLyrics(kind: "instrumental", lines: [], plainText: "")
        case .notFound:
            cached = CachedLyrics(kind: "notFound", lines: [], plainText: "")
        default:
            return
        }
        guard let dir = diskCacheDirectory,
              let data = try? JSONEncoder().encode(cached) else { return }
        try? data.write(to: dir.appendingPathComponent("\(trackID).json"),
                        options: .atomic)
    }

    func clearCache() {
        cacheQueue.sync { memoryCache.removeAll() }
        if let dir = diskCacheDirectory {
            try? FileManager.default.removeItem(at: dir)
        }
    }
}

/// LRC 解析：支援一行多時間戳、[offset:±ms] 標籤、[mm:ss.xx] / [mm:ss.xxx]
enum LRCParser {
    static func parse(_ text: String) -> [LyricLine] {
        var offsetMs: Double = 0
        var lines: [LyricLine] = []
        for rawLine in text.components(separatedBy: .newlines) {
            var rest = Substring(rawLine)
            var timestamps: [Double] = []
            while rest.hasPrefix("["),
                  let close = rest.firstIndex(of: "]") {
                let tag = String(rest[rest.index(after: rest.startIndex)..<close])
                if tag.lowercased().hasPrefix("offset:"),
                   let value = Double(tag.dropFirst("offset:".count)) {
                    offsetMs = value
                } else if let time = parseTimestamp(tag) {
                    timestamps.append(time)
                }
                rest = rest[rest.index(after: close)...]
            }
            let lyric = rest.trimmingCharacters(in: .whitespaces)
            for time in timestamps {
                lines.append(LyricLine(time: time, text: lyric))
            }
        }
        // offset 標籤：正值表示歌詞應提早（LRC 慣例為時間軸平移）
        let shift = offsetMs / 1000
        return lines
            .map { LyricLine(time: max(0, $0.time - shift), text: $0.text) }
            .sorted { $0.time < $1.time }
    }

    private static func parseTimestamp(_ tag: String) -> Double? {
        let parts = tag.split(separator: ":")
        guard parts.count == 2,
              let minutes = Double(parts[0]),
              let seconds = Double(parts[1]) else { return nil }
        return minutes * 60 + seconds
    }
}
