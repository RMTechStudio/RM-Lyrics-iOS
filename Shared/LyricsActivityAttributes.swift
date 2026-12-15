import Foundation
import ActivityKit

/// Live Activity（動態島／鎖定畫面）共用定義：主 App 與 Widget Extension 都編譯 Shared/。
///
/// 設計：歌曲資訊全部放 ContentState（換歌只要 update，不必結束重開）；
/// attributes 只放不變的主題色。封面只傳 60px 小圖 JPEG data，
/// 符合 ActivityKit 圖片尺寸限制；拿不到封面時顯示音符圖示。
struct LyricsActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var trackTitle: String
        var artist: String
        var previousLine: String
        var currentLine: String
        var nextLine: String
        /// 當前句翻譯（關閉翻譯或尚未翻好時為空字串）
        var currentTranslation: String
        var isPlaying: Bool
        /// 進度（秒）：position 為目前位置，duration 為總長
        var position: Double
        var duration: Double
        /// 60px 封面 JPEG（可為 nil）
        var artworkData: Data?
        /// 狀態文字：例如「無同步歌詞」「已暫停」，正常播放時為空字串
        var statusText: String
    }

    /// 主題色 hex（只用小面積點綴）
    var accentHex: String
}
