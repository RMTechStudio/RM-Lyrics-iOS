import Foundation
import SwiftUI

enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String {
        switch self {
        case .system: return "跟隨系統"
        case .light: return "淺色"
        case .dark: return "深色"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

/// 單一主題色（低調色票，不要奇怪顏色）
enum AccentTheme: String, CaseIterable, Identifiable {
    case graphite, blue, green, purple, orange
    var id: String { rawValue }
    var label: String {
        switch self {
        case .graphite: return "石墨"
        case .blue: return "藍"
        case .green: return "綠"
        case .purple: return "紫"
        case .orange: return "橘"
        }
    }
    var hexString: String {
        switch self {
        case .graphite: return "#3A3A3C"
        case .blue: return "#0A84FF"
        case .green: return "#1DB954"
        case .purple: return "#7D5BA6"
        case .orange: return "#E08A3C"
        }
    }
    var color: Color { Color(hexString: hexString) }
}

enum PollMode: String, CaseIterable, Identifiable {
    case standard, eco
    var id: String { rawValue }
    var label: String {
        switch self {
        case .standard: return "標準（前台 1 秒／背景 3 秒）"
        case .eco: return "省電（前台 2 秒／背景 5 秒）"
        }
    }
    var foregroundInterval: Double { self == .standard ? 1 : 2 }
    var backgroundInterval: Double { self == .standard ? 3 : 5 }
}

/// 全部設定都真的生效，存 UserDefaults。
@MainActor
final class AppSettings: ObservableObject {
    private let defaults = UserDefaults.standard

    @Published var appearance: AppearanceMode {
        didSet { defaults.set(appearance.rawValue, forKey: "settings.appearance") }
    }
    @Published var accent: AccentTheme {
        didSet { defaults.set(accent.rawValue, forKey: "settings.accent") }
    }
    /// 歌詞字體縮放 0.8–1.4
    @Published var fontScale: Double {
        didSet { defaults.set(fontScale, forKey: "settings.fontScale") }
    }
    @Published var translationEnabled: Bool {
        didSet { defaults.set(translationEnabled, forKey: "settings.translation") }
    }
    @Published var autoLiveActivity: Bool {
        didSet { defaults.set(autoLiveActivity, forKey: "settings.autoLiveActivity") }
    }
    @Published var keepAliveEnabled: Bool {
        didSet { defaults.set(keepAliveEnabled, forKey: "settings.keepAlive") }
    }
    @Published var pollMode: PollMode {
        didSet { defaults.set(pollMode.rawValue, forKey: "settings.pollMode") }
    }
    /// 預設歌詞偏移（秒），每首歌可再微調
    @Published var defaultOffset: Double {
        didSet { defaults.set(defaultOffset, forKey: "settings.defaultOffset") }
    }
    /// Spotify Client ID（PKCE 公開識別碼，非 secret）。
    /// 預設值留空：填 Chang 現有 Spotify app 的 Client ID 即可，
    /// 並需在 Spotify 開發者後台加 redirect URI（見設定頁說明）。
    @Published var clientID: String {
        didSet {
            defaults.set(clientID, forKey: "settings.clientID")
            TokenStore.clientID = clientID
        }
    }

    init() {
        appearance = AppearanceMode(
            rawValue: defaults.string(forKey: "settings.appearance") ?? "") ?? .system
        accent = AccentTheme(
            rawValue: defaults.string(forKey: "settings.accent") ?? "") ?? .graphite
        let savedScale = defaults.double(forKey: "settings.fontScale")
        fontScale = savedScale == 0 ? 1.0 : min(max(savedScale, 0.8), 1.4)
        translationEnabled = defaults.object(forKey: "settings.translation") as? Bool ?? true
        autoLiveActivity = defaults.object(forKey: "settings.autoLiveActivity") as? Bool ?? true
        keepAliveEnabled = defaults.object(forKey: "settings.keepAlive") as? Bool ?? true
        pollMode = PollMode(
            rawValue: defaults.string(forKey: "settings.pollMode") ?? "") ?? .standard
        defaultOffset = defaults.double(forKey: "settings.defaultOffset")
        clientID = defaults.string(forKey: "settings.clientID") ?? ""
        if !clientID.isEmpty { TokenStore.clientID = clientID }
    }

    // MARK: 每首歌偏移

    func offset(forTrackID trackID: String) -> Double {
        let key = "offset.\(trackID)"
        if defaults.object(forKey: key) != nil {
            return defaults.double(forKey: key)
        }
        return defaultOffset
    }

    func setOffset(_ value: Double, forTrackID trackID: String) {
        defaults.set(value, forKey: "offset.\(trackID)")
    }
}

extension Color {
    init(hexString: String) {
        let raw = hexString.trimmingCharacters(in: .whitespaces)
        guard raw.count == 7, raw.hasPrefix("#"),
              let value = UInt(raw.dropFirst(), radix: 16) else {
            self = .gray
            return
        }
        self.init(red: Double((value >> 16) & 0xFF) / 255,
                  green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }
}
