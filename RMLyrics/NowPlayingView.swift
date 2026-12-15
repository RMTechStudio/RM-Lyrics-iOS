import SwiftUI

/// 歌詞分頁：Now Playing + 同步歌詞 + 完整播放控制。
struct NowPlayingView: View {
    @EnvironmentObject var engine: LyricsEngine
    @EnvironmentObject var settings: AppSettings
    @State private var showControlsSheet = false
    @State private var showCardSheet = false
    @State private var followLyrics = true
    @State private var isSaved: Bool? = nil
    @State private var seekValue: Double? = nil

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                connectionBanner
                if engine.track != nil {
                    nowPlayingHeader
                    progressBar
                    mainControls
                    secondaryControls
                    Divider().padding(.top, 8)
                    lyricsSection
                    bottomBar
                } else {
                    emptyState
                }
            }
            .navigationTitle("RM歌詞")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showControlsSheet) {
                PlayerControlsSheet()
                    .environmentObject(engine)
                    .environmentObject(settings)
            }
            .sheet(isPresented: $showCardSheet) {
                LyricsCardSheet()
                    .environmentObject(engine)
                    .environmentObject(settings)
            }
            .alert("提示", isPresented: Binding(
                get: { engine.errorMessage != nil },
                set: { if !$0 { engine.errorMessage = nil } })) {
                Button("好", role: .cancel) { engine.errorMessage = nil }
            } message: {
                Text(engine.errorMessage ?? "")
            }
            .onChange(of: engine.track?.id) { _, _ in
                isSaved = nil
                Task { await refreshSavedState() }
            }
            .task { await refreshSavedState() }
        }
        .overlay(alignment: .topLeading) {
            if settings.translationEnabled {
                translationHost
            }
        }
    }

    @ViewBuilder
    private var translationHost: some View {
        #if canImport(Translation)
        if #available(iOS 18.0, *) {
            TranslationTaskHost(manager: TranslationManager.shared)
        }
        #endif
    }

    // MARK: 連線狀態（未登入／已登入無播放／播放中分開顯示）

    private var connectionBanner: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(engine.connection == .playing ? Color.green
                      : engine.connection == .notLoggedIn ? Color.gray
                      : Color.orange)
                .frame(width: 8, height: 8)
            Text(engine.connection.label)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
            if engine.liveActivityActive {
                Label("動態島顯示中", systemImage: "capsule.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var emptyState: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "music.note.list")
                .font(.system(size: 52))
                .foregroundStyle(.secondary)
            if engine.connection == .notLoggedIn {
                Text("登入 Spotify 後，歌詞會即時顯示在動態島與鎖定畫面")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 32)
                if settings.clientID.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text("尚未填 Client ID：請到「設定」頁依步驟填寫")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                Button {
                    Task { await engine.login() }
                } label: {
                    Text("登入 Spotify")
                        .font(.headline)
                        .padding(.horizontal, 28)
                        .padding(.vertical, 12)
                        .background(settings.accent.color)
                        .foregroundStyle(.white)
                        .clipShape(Capsule())
                }
            } else {
                Text("已登入，但 Spotify 目前沒有播放歌曲")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text("在 Spotify 播一首歌，這裡會自動跟上")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Now Playing

    private var nowPlayingHeader: some View {
        HStack(spacing: 14) {
            artworkView(size: 72)
            VStack(alignment: .leading, spacing: 3) {
                Text(engine.track?.title ?? "")
                    .font(.headline)
                    .lineLimit(2)
                Text(engine.track?.artist ?? "")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if !engine.currentTranslation().isEmpty {
                    Text(engine.currentTranslation())
                        .font(.caption)
                        .foregroundStyle(settings.accent.color)
                        .lineLimit(1)
                }
            }
            Spacer()
            heartButton
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    @ViewBuilder
    private func artworkView(size: CGFloat) -> some View {
        if let artwork = engine.artwork {
            Image(uiImage: artwork)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.secondary.opacity(0.15))
                .frame(width: size, height: size)
                .overlay {
                    Image(systemName: "music.note")
                        .foregroundStyle(.secondary)
                }
        }
    }

    private var heartButton: some View {
        Button {
            Task { await toggleSaved() }
        } label: {
            Image(systemName: isSaved == true ? "heart.fill" : "heart")
                .font(.title3)
                .foregroundStyle(isSaved == true ? Color.red : Color.secondary)
        }
        .disabled(isSaved == nil)
    }

    private func refreshSavedState() async {
        guard let uri = engine.track?.uri else { return }
        if let states = try? await StatsService.savedStates(uris: [uri]) {
            isSaved = states[uri] ?? false
        }
    }

    private func toggleSaved() async {
        guard let uri = engine.track?.uri, let current = isSaved else { return }
        do {
            try await StatsService.setSaved(uri: uri, saved: !current)
            isSaved = !current
        } catch let error as SpotifyAPIError {
            engine.errorMessage = error.errorDescription
        } catch {
            engine.errorMessage = error.localizedDescription
        }
    }

    private var progressBar: some View {
        VStack(spacing: 2) {
            Slider(value: Binding(
                get: { seekValue ?? engine.position },
                set: { seekValue = $0 }),
                   in: 0...max(engine.duration, 1),
                   onEditingChanged: { editing in
                       if !editing, let value = seekValue {
                           engine.seek(to: value)
                           seekValue = nil
                       }
                   })
            .tint(settings.accent.color)
            HStack {
                Text(formatTime(seekValue ?? engine.position))
                Spacer()
                Text(formatTime(engine.duration))
            }
            .font(.caption2.monospacedDigit())
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    private var mainControls: some View {
        HStack(spacing: 36) {
            Button { engine.previousTrack() } label: {
                Image(systemName: "backward.fill").font(.title2)
            }
            Button { engine.togglePlayPause() } label: {
                Image(systemName: engine.isPlaying ? "pause.circle.fill"
                                                   : "play.circle.fill")
                    .font(.system(size: 56))
                    .foregroundStyle(settings.accent.color)
            }
            Button { engine.nextTrack() } label: {
                Image(systemName: "forward.fill").font(.title2)
            }
        }
        .foregroundStyle(.primary)
        .padding(.top, 4)
    }

    private var secondaryControls: some View {
        HStack(spacing: 28) {
            Button { engine.toggleShuffle() } label: {
                Image(systemName: "shuffle")
                    .foregroundStyle(engine.playerState?.shuffle == true
                                     ? settings.accent.color : Color.secondary)
            }
            Button { engine.cycleRepeat() } label: {
                Image(systemName: engine.playerState?.repeatMode == "track"
                      ? "repeat.1" : "repeat")
                    .foregroundStyle((engine.playerState?.repeatMode ?? "off") != "off"
                                     ? settings.accent.color : Color.secondary)
            }
            Button { showControlsSheet = true } label: {
                Image(systemName: "slider.horizontal.3")
                    .foregroundStyle(.secondary)
            }
            Button { showCardSheet = true } label: {
                Image(systemName: "rectangle.on.rectangle.angled")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.body.weight(.semibold))
        .padding(.top, 10)
    }

    // MARK: 歌詞

    @ViewBuilder
    private var lyricsSection: some View {
        switch engine.lyricsState {
        case .synced(let lines):
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) {
                        ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                            lyricRow(index: index, line: line)
                                .id(index)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 24)
                }
                .onChange(of: engine.currentIndex) { _, newIndex in
                    guard followLyrics, newIndex >= 0 else { return }
                    withAnimation(.easeInOut(duration: 0.35)) {
                        proxy.scrollTo(newIndex, anchor: .center)
                    }
                }
            }
        case .plain(let text):
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(engine.lyricsState.statusText)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.orange)
                    Text(text)
                        .font(.body)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
            }
        case .loading:
            lyricsPlaceholder(icon: "hourglass", text: "歌詞載入中…")
        case .instrumental:
            lyricsPlaceholder(icon: "music.note", text: "純音樂，沒有歌詞")
        case .notFound:
            lyricsPlaceholder(icon: "text.magnifyingglass",
                              text: "LRCLIB 找不到這首歌的歌詞")
        case .failed:
            lyricsPlaceholder(icon: "wifi.exclamationmark",
                              text: "歌詞載入失敗，自動重試中…")
        case .idle:
            lyricsPlaceholder(icon: "music.note.list", text: "")
        }
    }

    private func lyricRow(index: Int, line: LyricLine) -> some View {
        let isCurrent = index == engine.currentIndex
        let translation = settings.translationEnabled
            ? engine.track.flatMap {
                TranslationManager.shared.translation(trackID: $0.id, index: index)
              }
            : nil
        return Button {
            engine.seek(to: max(0, line.time - engine.offset))
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(line.text.isEmpty ? "♪" : line.text)
                    .font(.system(size: (isCurrent ? 22 : 17) * settings.fontScale,
                                  weight: isCurrent ? .bold : .regular))
                    .foregroundStyle(isCurrent ? Color.primary
                                               : Color.secondary.opacity(0.55))
                    .multilineTextAlignment(.leading)
                if let translation, !translation.isEmpty {
                    Text(translation)
                        .font(.system(size: 14 * settings.fontScale))
                        .foregroundStyle(isCurrent ? settings.accent.color
                                                   : Color.secondary.opacity(0.5))
                        .multilineTextAlignment(.leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func lyricsPlaceholder(icon: String, text: String) -> some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: icon)
                .font(.title)
                .foregroundStyle(.secondary)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: 底欄：偏移／跟隨／即時活動

    private var bottomBar: some View {
        HStack(spacing: 14) {
            HStack(spacing: 6) {
                Button { engine.adjustOffset(by: -0.25) } label: {
                    Image(systemName: "minus.circle")
                }
                Text("偏移 \(engine.offset >= 0 ? "+" : "")\(String(format: "%.2f", engine.offset))s")
                    .font(.caption.monospacedDigit())
                Button { engine.adjustOffset(by: 0.25) } label: {
                    Image(systemName: "plus.circle")
                }
            }
            Spacer()
            Button {
                followLyrics.toggle()
            } label: {
                Label("跟隨", systemImage: followLyrics ? "location.fill" : "location")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(followLyrics ? settings.accent.color
                                                  : Color.secondary)
            }
            Button {
                Task {
                    if engine.liveActivityActive {
                        await engine.stopLiveActivity()
                    } else {
                        await engine.startLiveActivityManually()
                    }
                }
            } label: {
                Label(engine.liveActivityActive ? "結束動態島" : "啟動動態島",
                      systemImage: "capsule")
                    .font(.caption.weight(.semibold))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(Color.secondary.opacity(0.06))
    }
}
