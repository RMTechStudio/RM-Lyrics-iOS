import Foundation
import SwiftUI
#if canImport(Translation)
import Translation
#endif

/// 歌詞翻譯（Apple Translation 本機翻譯，目標繁體中文）。
/// TranslationSession / translationTask 為 iOS 18 API：
/// iOS 17 裝置設定頁會停用此開關並說明，不留假開關。
/// 翻譯在 App 前台進行並快取；鎖屏／小工具顯示已翻好的當前句。
@MainActor
final class TranslationManager: ObservableObject {
    static let shared = TranslationManager()
    private init() {}

    @Published private(set) var cache: [String: String] = [:]
    @Published private(set) var queueVersion = 0
    /// 新翻譯完成時通知引擎更新 Live Activity（引擎設定）
    var onTranslationReady: (() -> Void)?

    private var queue: [(key: String, text: String)] = []
    private var queuedKeys: Set<String> = []
    /// 翻譯失敗過的行不再重排，避免系統語言包畫面被反覆觸發造成閃爍
    private var failedKeys: Set<String> = []
    /// prepareTranslation 每個 App session 只嘗試一次：
    /// 它會跳系統下載語言包畫面，失敗或被取消後重複呼叫會一直閃畫面
    private var hasAttemptedPrepare = false
    private(set) var isUnavailable = false

    static var isSupported: Bool {
        if #available(iOS 18.0, *) { return true }
        return false
    }

    private func key(trackID: String, index: Int) -> String {
        "\(trackID)|\(index)"
    }

    func translation(trackID: String, index: Int) -> String? {
        cache[key(trackID: trackID, index: index)]
    }

    /// 排入待翻譯行（已快取、已排隊、或本身以中文為主的行跳過）
    func request(trackID: String, lines: [LyricLine], indices: [Int]) {
        guard Self.isSupported, !isUnavailable else { return }
        var added = false
        for index in indices where lines.indices.contains(index) {
            let text = lines[index].text.trimmingCharacters(in: .whitespaces)
            let k = key(trackID: trackID, index: index)
            guard !text.isEmpty, cache[k] == nil, !queuedKeys.contains(k),
                  !failedKeys.contains(k),
                  !Self.isMostlyChinese(text) else { continue }
            queue.append((key: k, text: text))
            queuedKeys.insert(k)
            added = true
        }
        if added { queueVersion += 1 }
    }

    var hasPendingWork: Bool { !queue.isEmpty }

    #if canImport(Translation)
    @available(iOS 18.0, *)
    func process(session: TranslationSession) async {
        // 首次使用可能需要下載語言包；prepareTranslation 會跳系統畫面，
        // 每個 session 只嘗試一次，失敗就停用翻譯直到使用者清快取重試，
        // 絕不反覆觸發造成畫面一直閃
        if !hasAttemptedPrepare {
            hasAttemptedPrepare = true
            do {
                try await session.prepareTranslation()
            } catch {
                isUnavailable = true
                for item in queue { failedKeys.insert(item.key) }
                queue.removeAll()
                queuedKeys.removeAll()
                return
            }
        }
        while !queue.isEmpty {
            let item = queue.removeFirst()
            queuedKeys.remove(item.key)
            do {
                let response = try await session.translate(item.text)
                let translated = response.targetText
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !translated.isEmpty, translated != item.text {
                    cache[item.key] = translated
                    onTranslationReady?()
                } else {
                    failedKeys.insert(item.key)
                }
            } catch {
                // 單句失敗就跳過並記住，不再重排同一句
                failedKeys.insert(item.key)
                continue
            }
        }
    }
    #endif

    func clearCache() {
        cache.removeAll()
        queue.removeAll()
        queuedKeys.removeAll()
        failedKeys.removeAll()
        hasAttemptedPrepare = false
        isUnavailable = false
    }

    /// 中文字元佔比高就視為已是中文，不翻譯
    private static func isMostlyChinese(_ text: String) -> Bool {
        var cjk = 0
        var letters = 0
        for scalar in text.unicodeScalars {
            if (0x4E00...0x9FFF).contains(scalar.value) { cjk += 1 }
            if CharacterSet.letters.contains(scalar) { letters += 1 }
        }
        guard letters > 0 else { return true }
        return Double(cjk) / Double(letters) > 0.5
    }
}

#if canImport(Translation)
/// 把 translationTask 掛到畫面上（iOS 18+）。放在歌詞分頁，
/// 有待翻譯佇列時啟動 session，翻完自動結束。
@available(iOS 18.0, *)
struct TranslationTaskHost: View {
    @ObservedObject var manager: TranslationManager
    @State private var configuration: TranslationSession.Configuration?

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onAppear {
                if manager.hasPendingWork, configuration == nil {
                    configuration = TranslationSession.Configuration(
                        source: nil,
                        target: Locale.Language(identifier: "zh-Hant"))
                }
            }
            .onChange(of: manager.queueVersion) { _, _ in
                if manager.hasPendingWork, configuration == nil {
                    configuration = TranslationSession.Configuration(
                        source: nil,
                        target: Locale.Language(identifier: "zh-Hant"))
                }
            }
            .translationTask(configuration) { session in
                await manager.process(session: session)
                await MainActor.run { configuration = nil }
            }
    }
}
#endif
