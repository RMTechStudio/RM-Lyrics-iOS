import Foundation

struct TrackInfo: Equatable, Identifiable {
    var id: String
    var title: String
    var artist: String
    var album: String
    var durationMs: Int
    var artworkURL: URL?
    var uri: String

    var duration: Double { Double(durationMs) / 1000 }
}

struct LyricLine: Codable, Equatable, Identifiable {
    var time: Double   // 秒
    var text: String
    var id: Double { time }
}

enum LyricsState: Equatable {
    case idle                 // 尚未有歌曲
    case loading
    case synced([LyricLine])
    case plain(String)        // 只有純文字歌詞（無時間）
    case instrumental         // 純音樂
    case notFound             // 查無歌詞
    case failed(String)       // 網路等暫時失敗（會重試）

    var lines: [LyricLine] {
        if case .synced(let lines) = self { return lines }
        return []
    }

    var statusText: String {
        switch self {
        case .idle: return ""
        case .loading: return "歌詞載入中…"
        case .synced: return ""
        case .plain: return "只有純文字歌詞（無同步時間）"
        case .instrumental: return "純音樂"
        case .notFound: return "找不到這首歌的歌詞"
        case .failed: return "歌詞載入失敗，重試中…"
        }
    }
}

enum ConnectionState: Equatable {
    case notLoggedIn
    case loggingIn
    case loggedInNoPlayback   // 已登入，但 Spotify 目前沒在播
    case playing
    case paused
    case error(String)

    var label: String {
        switch self {
        case .notLoggedIn: return "未登入 Spotify"
        case .loggingIn: return "登入中…"
        case .loggedInNoPlayback: return "已登入 · 目前無播放"
        case .playing: return "播放中"
        case .paused: return "已暫停"
        case .error(let message): return message
        }
    }
}

/// 播放位置推估：以 Spotify progress_ms 樣本為錨，本地時鐘插值。
/// 小漂移（<0.4 秒）不修正避免歌詞抖動；seek／暫停／換歌等大跳動立即重新錨定。
struct PlaybackClock {
    private(set) var anchorPosition: Double = 0   // 秒
    private(set) var anchorDate: Date = Date()
    private(set) var isPlaying: Bool = false
    var duration: Double = 0

    func position(at date: Date = Date()) -> Double {
        guard isPlaying else { return anchorPosition }
        let estimated = anchorPosition + date.timeIntervalSince(anchorDate)
        return min(max(estimated, 0), max(duration, estimated))
    }

    /// 套用一個 Spotify 樣本。sampleDate 應為請求往返的中點時間。
    mutating func applySample(position sample: Double, isPlaying playing: Bool,
                              sampleDate: Date, force: Bool = false) {
        let estimated = position(at: sampleDate)
        let drift = abs(estimated - sample)
        if force || playing != isPlaying || drift > 0.4 {
            anchorPosition = sample
            anchorDate = sampleDate
            isPlaying = playing
        }
        // 小漂移：保留舊錨，歌詞不抖
    }

    mutating func seek(to position: Double) {
        anchorPosition = position
        anchorDate = Date()
    }

    mutating func setPlaying(_ playing: Bool) {
        anchorPosition = position()
        anchorDate = Date()
        isPlaying = playing
    }
}

/// 目前行 index（-1 = 第一句還沒到）；offset 正值 = 歌詞提早顯示
func currentLineIndex(lines: [LyricLine], position: Double, offset: Double) -> Int {
    let adjusted = position + offset
    var index = -1
    for (i, line) in lines.enumerated() {
        if line.time <= adjusted { index = i } else { break }
    }
    return index
}

func formatTime(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let total = Int(seconds.rounded())
    return String(format: "%d:%02d", total / 60, total % 60)
}
