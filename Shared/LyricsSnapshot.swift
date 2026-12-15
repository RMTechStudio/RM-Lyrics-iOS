import Foundation
import UIKit

/// 主 App → 小工具的資料共享（App Group）。
/// 證書 profile 若沒給 App Group，containerURL 會是 nil：
/// 小工具顯示佔位文字，主 App 與 Live Activity 不受影響（優雅降級）。
enum AppGroup {
    static let identifier = "group.com.cpmrm.RMLyrics"

    static var containerURL: URL? {
        FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: identifier)
    }

    static var isAvailable: Bool { containerURL != nil }

    static var defaults: UserDefaults? {
        UserDefaults(suiteName: identifier)
    }
}

struct SnapshotLine: Codable, Hashable {
    var time: Double          // 秒（歌曲內位置，未套偏移）
    var text: String
    var translation: String   // 可能為空字串
}

/// 小工具 timeline 預排所需的整首歌快照。
struct LyricsSnapshot: Codable {
    var trackID: String
    var trackTitle: String
    var artist: String
    var duration: Double
    var lines: [SnapshotLine]
    /// 歌曲位置 0 對應的牆鐘時間（已套用偏移修正）；暫停時為 nil
    var startDate: Date?
    /// 暫停時的位置（秒）
    var pausedPosition: Double
    var isPlaying: Bool
    /// 每首歌時間偏移（秒，正值 = 歌詞提早顯示）
    var offset: Double
    var accentHex: String
    var fontScale: Double
    var showTranslation: Bool
    var statusText: String    // 無歌詞等狀態；正常為空字串
    var updatedAt: Date

    private static var fileURL: URL? {
        AppGroup.containerURL?.appendingPathComponent("lyrics-snapshot.json")
    }

    private static var artworkURL: URL? {
        AppGroup.containerURL?.appendingPathComponent("artwork.jpg")
    }

    func save(artwork: UIImage?) {
        guard let url = Self.fileURL,
              let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: url, options: .atomic)
        if let artwork, let artURL = Self.artworkURL,
           let jpeg = artwork.jpegData(compressionQuality: 0.8) {
            try? jpeg.write(to: artURL, options: .atomic)
        }
    }

    static func load() -> LyricsSnapshot? {
        guard let url = fileURL,
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(LyricsSnapshot.self, from: data)
    }

    static func loadArtwork() -> UIImage? {
        guard let url = artworkURL,
              let data = try? Data(contentsOf: url) else { return nil }
        return UIImage(data: data)
    }

    /// 指定牆鐘時間對應的歌詞行 index（-1 = 第一句還沒到）
    func lineIndex(at date: Date) -> Int {
        let position: Double
        if isPlaying, let startDate {
            position = date.timeIntervalSince(startDate) + offset
        } else {
            position = pausedPosition + offset
        }
        var index = -1
        for (i, line) in lines.enumerated() {
            if line.time <= position { index = i } else { break }
        }
        return index
    }
}

extension UIImage {
    /// 等比例縮到指定最大邊長（封面傳 Live Activity／存 App Group 前先縮小）
    func resized(maxDimension: CGFloat) -> UIImage {
        let longest = max(size.width, size.height)
        guard longest > maxDimension, longest > 0 else { return self }
        let scale = maxDimension / longest
        let newSize = CGSize(width: size.width * scale,
                             height: size.height * scale)
        let renderer = UIGraphicsImageRenderer(size: newSize)
        return renderer.image { _ in
            draw(in: CGRect(origin: .zero, size: newSize))
        }
    }
}
