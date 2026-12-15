import SwiftUI

@main
struct RMLyricsApp: App {
    @StateObject private var settings: AppSettings
    @StateObject private var auth: SpotifyAuth
    @StateObject private var engine: LyricsEngine
    @Environment(\.scenePhase) private var scenePhase

    init() {
        let settings = AppSettings()
        let auth = SpotifyAuth()
        _settings = StateObject(wrappedValue: settings)
        _auth = StateObject(wrappedValue: auth)
        _engine = StateObject(wrappedValue: LyricsEngine(settings: settings,
                                                         auth: auth))
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(settings)
                .environmentObject(auth)
                .environmentObject(engine)
                .preferredColorScheme(settings.appearance.colorScheme)
                .tint(settings.accent.color)
                .onAppear { engine.start() }
                .onChange(of: scenePhase) { _, phase in
                    engine.setForeground(phase == .active)
                }
        }
    }
}

struct ContentView: View {
    var body: some View {
        TabView {
            NowPlayingView()
                .tabItem {
                    Label("歌詞", systemImage: "music.note.list")
                }
            StatsView()
                .tabItem {
                    Label("統計", systemImage: "chart.bar.fill")
                }
            SettingsView()
                .tabItem {
                    Label("設定", systemImage: "gearshape.fill")
                }
        }
    }
}
