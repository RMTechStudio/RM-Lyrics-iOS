import SwiftUI
import UIKit

/// 設定頁：每一項都真的生效。
struct SettingsView: View {
    @EnvironmentObject var engine: LyricsEngine
    @EnvironmentObject var settings: AppSettings
    @State private var clientIDText = ""
    @State private var showClearHistoryConfirm = false

    private var versionText: String {
        let version = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0.0"
        let build = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
        return "RM歌詞 v\(version) (\(build))"
    }

    var body: some View {
        NavigationStack {
            Form {
                spotifySection
                appearanceSection
                lyricsSection
                liveActivitySection
                dataSection
                aboutSection
            }
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { clientIDText = settings.clientID }
        }
    }

    // MARK: Spotify

    private var spotifySection: some View {
        Section {
            HStack {
                Text("登入狀態")
                Spacer()
                Text(engine.auth.isLoggedIn ? "已登入" : "未登入")
                    .foregroundStyle(engine.auth.isLoggedIn ? .green : .secondary)
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Client ID")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("貼上你的 Spotify Client ID", text: $clientIDText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(.body, design: .monospaced))
                    .onChange(of: clientIDText) { _, newValue in
                        settings.clientID = newValue.trimmingCharacters(
                            in: .whitespaces)
                    }
            }
            if engine.auth.isLoggedIn {
                Button("登出 Spotify", role: .destructive) {
                    Task { await engine.logout() }
                }
            } else {
                Button("登入 Spotify") {
                    Task { await engine.login() }
                }
                .disabled(settings.clientID.isEmpty)
            }
        } header: {
            Text("Spotify")
        } footer: {
            Text("""
            Client ID 是公開識別碼（PKCE 登入，不需要 secret），填你 RM SoundStats 網站用的那個 Spotify app 即可。\
            登入前請先到 Spotify 開發者後台（developer.spotify.com/dashboard）打開該 app 的 Settings，\
            在 Redirect URIs 加入 \(SpotifyAuth.redirectURI) 並儲存，否則授權會被拒。
            """)
        }
    }

    // MARK: 外觀

    private var appearanceSection: some View {
        Section("外觀") {
            Picker("外觀模式", selection: $settings.appearance) {
                ForEach(AppearanceMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            Picker("主題色", selection: $settings.accent) {
                ForEach(AccentTheme.allCases) { theme in
                    HStack {
                        Circle().fill(theme.color).frame(width: 14, height: 14)
                        Text(theme.label)
                    }
                    .tag(theme)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("歌詞字體大小")
                    Spacer()
                    Text("\(Int(settings.fontScale * 100))%")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Slider(value: $settings.fontScale, in: 0.8...1.4, step: 0.05)
                    .tint(settings.accent.color)
            }
        }
    }

    // MARK: 歌詞

    private var lyricsSection: some View {
        Section {
            Toggle("歌詞翻譯（繁體中文）", isOn: $settings.translationEnabled)
                .disabled(!TranslationManager.isSupported)
            Picker("播放狀態更新頻率", selection: $settings.pollMode) {
                ForEach(PollMode.allCases) { mode in
                    Text(mode.label).tag(mode)
                }
            }
            Stepper(value: $settings.defaultOffset, in: -3...3, step: 0.25) {
                HStack {
                    Text("預設歌詞偏移")
                    Spacer()
                    Text("\(settings.defaultOffset >= 0 ? "+" : "")\(String(format: "%.2f", settings.defaultOffset)) 秒")
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        } header: {
            Text("歌詞")
        } footer: {
            Text(TranslationManager.isSupported
                 ? "翻譯使用 Apple 本機翻譯，首次使用可能需下載語言包；已是中文的歌詞不會翻譯。偏移正值代表歌詞提早顯示，每首歌可在歌詞頁再微調並記住。"
                 : "歌詞翻譯需要 iOS 18 以上（Apple Translation），目前系統版本不支援，此開關停用。")
        }
    }

    // MARK: 即時活動與保活

    private var liveActivitySection: some View {
        Section {
            Toggle("自動啟動即時活動", isOn: $settings.autoLiveActivity)
            Toggle("背景保活（鎖屏持續更新歌詞）",
                   isOn: Binding(
                    get: { settings.keepAliveEnabled },
                    set: { newValue in
                        settings.keepAliveEnabled = newValue
                        if newValue {
                            if engine.track != nil { KeepAlive.shared.start() }
                        } else {
                            KeepAlive.shared.stop()
                        }
                    }))
            HStack {
                Text("即時活動權限")
                Spacer()
                Text(LiveActivityManager.shared.areActivitiesEnabled
                     ? "已允許" : "未允許")
                    .foregroundStyle(LiveActivityManager.shared.areActivitiesEnabled
                                     ? .green : .red)
            }
            HStack {
                Text("更頻繁更新")
                Spacer()
                Text(LiveActivityManager.shared.frequentUpdatesEnabled
                     ? "已開啟" : "未開啟")
                    .foregroundStyle(LiveActivityManager.shared.frequentUpdatesEnabled
                                     ? .green : .orange)
            }
            HStack {
                Text("App Group（小工具共享）")
                Spacer()
                Text(AppGroup.isAvailable ? "可用" : "不可用")
                    .foregroundStyle(AppGroup.isAvailable ? .green : .orange)
            }
            Button("開啟系統設定") {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            }
        } header: {
            Text("即時活動與背景")
        } footer: {
            Text("""
            背景保活會播放聽不到的無聲音訊（與 Spotify 混音），讓 App 鎖屏時不被系統暫停，\
            歌詞才能持續跳句；暫停播放 30 分鐘後自動停止。代價是多一點耗電。\
            若鎖屏歌詞更新變慢，請到 iPhone「設定 → RM歌詞 → 即時活動」開啟「更頻繁更新」。\
            App Group 不可用通常是簽名證書的描述檔沒給此權限：小工具會顯示佔位文字，\
            動態島與鎖屏歌詞不受影響。
            """)
        }
    }

    // MARK: 資料

    private var dataSection: some View {
        Section("資料") {
            Button("清除歌詞快取") {
                LyricsService.shared.clearCache()
                TranslationManager.shared.clearCache()
            }
            Button("清除本地聽歌歷史", role: .destructive) {
                showClearHistoryConfirm = true
            }
            .confirmationDialog("確定清除本地累積的聽歌歷史？",
                                isPresented: $showClearHistoryConfirm,
                                titleVisibility: .visible) {
                Button("清除", role: .destructive) {
                    StatsStore().clear()
                }
                Button("取消", role: .cancel) {}
            }
        }
    }

    // MARK: 關於

    private var aboutSection: some View {
        Section {
            HStack {
                Text("版本")
                Spacer()
                Text(versionText).foregroundStyle(.secondary)
            }
            Text("只支援 Spotify。歌詞來自 LRCLIB（社群同步歌詞庫），部分歌曲可能無歌詞或時間略有偏差，可用偏移微調。")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text("已知限制：小工具每天背景更新額度有限，頻繁切歌的長時間聆聽可能暫時停在舊歌；即時活動需先在 App 內啟動一次，之後鎖屏持續更新。")
                .font(.caption)
                .foregroundStyle(.secondary)
        } header: {
            Text("關於")
        }
    }
}
