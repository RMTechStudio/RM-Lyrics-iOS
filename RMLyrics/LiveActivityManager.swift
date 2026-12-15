import Foundation
import ActivityKit

/// Live Activity 管理：同時只保留一個；只在換句／換歌／播放狀態改變時 update，
/// 不每秒 update。換歌靠 ContentState 更新，不結束重開。
/// 注意：Activity.request 只能在 App 前台呼叫；背景偵測到新歌時先記 pending，
/// 回前景再啟動（引擎處理）。
@MainActor
final class LiveActivityManager {
    static let shared = LiveActivityManager()
    private init() {}

    private var lastState: LyricsActivityAttributes.ContentState?

    var hasActiveActivity: Bool {
        !Activity<LyricsActivityAttributes>.activities.isEmpty
    }

    var areActivitiesEnabled: Bool {
        ActivityAuthorizationInfo().areActivitiesEnabled
    }

    /// 系統「更頻繁更新」是否開啟（影響背景更新頻率上限）
    var frequentUpdatesEnabled: Bool {
        ActivityAuthorizationInfo().frequentPushesEnabled
    }

    /// 啟動或更新。回傳錯誤訊息（nil = 成功或無需更新）。
    @discardableResult
    func startOrUpdate(state: LyricsActivityAttributes.ContentState,
                       accentHex: String, force: Bool = false) async -> String? {
        guard areActivitiesEnabled else {
            return "系統未允許即時活動，請到 iPhone 設定開啟本 App 的即時活動。"
        }
        if let activity = Activity<LyricsActivityAttributes>.activities.first {
            // 內容沒實質變化就不 update（position 每秒變不算）
            if !force, let last = lastState,
               last.trackTitle == state.trackTitle,
               last.currentLine == state.currentLine,
               last.isPlaying == state.isPlaying,
               last.currentTranslation == state.currentTranslation,
               last.statusText == state.statusText {
                return nil
            }
            lastState = state
            let stale = Date().addingTimeInterval(
                max(60, state.duration - state.position + 60))
            await activity.update(ActivityContent(state: state, staleDate: stale))
            return nil
        }
        // 沒有進行中的 activity：啟動新的（需在前台，呼叫端保證）
        let attributes = LyricsActivityAttributes(accentHex: accentHex)
        let stale = Date().addingTimeInterval(
            max(60, state.duration - state.position + 60))
        do {
            _ = try Activity.request(
                attributes: attributes,
                content: ActivityContent(state: state, staleDate: stale),
                pushType: nil)
            lastState = state
            return nil
        } catch {
            // 封面 data 可能過大導致失敗：去掉封面重試一次
            if state.artworkData != nil {
                var retry = state
                retry.artworkData = nil
                do {
                    _ = try Activity.request(
                        attributes: attributes,
                        content: ActivityContent(state: retry, staleDate: stale),
                        pushType: nil)
                    lastState = retry
                    return nil
                } catch {
                    return "啟動即時活動失敗：\(error.localizedDescription)"
                }
            }
            return "啟動即時活動失敗：\(error.localizedDescription)"
        }
    }

    func endAll() async {
        for activity in Activity<LyricsActivityAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        lastState = nil
    }
}
