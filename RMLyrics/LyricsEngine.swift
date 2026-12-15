import Foundation
import SwiftUI
import UIKit
import WidgetKit
import CoreImage

/// 歌詞核心引擎：poll Spotify 播放狀態 → 本地時鐘插值 → 逐句推 Live Activity／小工具。
/// 統計功能在 StatsService／StatsView，與這裡完全分離，統計出錯不影響歌詞。
@MainActor
final class LyricsEngine: ObservableObject {
    @Published private(set) var connection: ConnectionState = .notLoggedIn
    @Published private(set) var track: TrackInfo?
    @Published private(set) var isPlaying = false
    @Published private(set) var position: Double = 0
    @Published private(set) var lyricsState: LyricsState = .idle
    @Published private(set) var currentIndex = -1
    @Published private(set) var offset: Double = 0
    @Published private(set) var artwork: UIImage?
    @Published private(set) var artworkColor: Color?
    @Published private(set) var liveActivityActive = false
    @Published var errorMessage: String?
    @Published private(set) var playerState: PlayerStateInfo?

    let settings: AppSettings
    let auth: SpotifyAuth

    private var clock = PlaybackClock()
    private var loopTask: Task<Void, Never>?
    private var nextPollDate = Date.distantPast
    private var backoffUntil = Date.distantPast
    private var isForeground = true
    private var pausedSince: Date?
    private var lyricsRetryTask: Task<Void, Never>?
    private var artworkDataSmall: Data?
    private var lastWidgetReload = Date.distantPast
    private var pendingLiveActivityStart = false

    init(settings: AppSettings, auth: SpotifyAuth) {
        self.settings = settings
        self.auth = auth
        if auth.isLoggedIn {
            connection = .loggedInNoPlayback
        }
        TranslationManager.shared.onTranslationReady = { [weak self] in
            Task { @MainActor in self?.translationDidUpdate() }
        }
    }

    var duration: Double { track?.duration ?? 0 }
    var lines: [LyricLine] { lyricsState.lines }

    func lineText(at index: Int) -> String {
        guard lines.indices.contains(index) else { return "" }
        return lines[index].text
    }

    func currentTranslation() -> String {
        guard settings.translationEnabled, let track, currentIndex >= 0
        else { return "" }
        return TranslationManager.shared.translation(
            trackID: track.id, index: currentIndex) ?? ""
    }

    // MARK: 生命週期

    func start() {
        guard loopTask == nil else { return }
        loopTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.tick()
                let sleepSeconds = self.nextSleepInterval()
                try? await Task.sleep(
                    nanoseconds: UInt64(max(0.1, sleepSeconds) * 1_000_000_000))
            }
        }
    }

    func setForeground(_ foreground: Bool) {
        isForeground = foreground
        if foreground {
            nextPollDate = .distantPast   // 回前景立即 poll
            if track != nil, settings.keepAliveEnabled {
                KeepAlive.shared.start()
            }
            if pendingLiveActivityStart || settings.autoLiveActivity {
                pendingLiveActivityStart = false
                Task { await pushLiveActivity(force: true) }
            }
            Task { await refreshPlayerState() }
        }
    }

    func login() async {
        connection = .loggingIn
        let error = await auth.login(clientID: settings.clientID)
        if let error {
            connection = auth.isLoggedIn ? .loggedInNoPlayback : .notLoggedIn
            errorMessage = error
        } else {
            connection = .loggedInNoPlayback
            nextPollDate = .distantPast
            errorMessage = nil
        }
    }

    func logout() async {
        auth.logout()
        connection = .notLoggedIn
        track = nil
        lyricsState = .idle
        currentIndex = -1
        artwork = nil
        KeepAlive.shared.stop()
        await LiveActivityManager.shared.endAll()
        liveActivityActive = false
    }

    // MARK: 主迴圈

    private func tick() async {
        // 值沒變就不賦值，避免 @Published 每 0.25 秒觸發整頁重繪閃爍
        let active = LiveActivityManager.shared.hasActiveActivity
        if liveActivityActive != active { liveActivityActive = active }
        guard auth.isLoggedIn else {
            if connection != .loggingIn, connection != .notLoggedIn {
                connection = .notLoggedIn
            }
            return
        }
        let now = Date()
        if now >= nextPollDate, now >= backoffUntil {
            await poll()
        }
        updatePositionAndIndex()
        // 暫停超過 30 分鐘：停保活省電（Live Activity 保留暫停狀態）
        if let pausedSince, now.timeIntervalSince(pausedSince) > 30 * 60 {
            KeepAlive.shared.stop()
            self.pausedSince = nil
        }
    }

    private func nextSleepInterval() -> Double {
        if isForeground { return 0.25 }
        // 背景：睡到下一次 poll 或下一句， whichever sooner
        let now = Date()
        var interval = settings.pollMode.backgroundInterval
        let untilPoll = nextPollDate.timeIntervalSince(now)
        if untilPoll > 0 { interval = min(interval, untilPoll) }
        if isPlaying, lines.indices.contains(currentIndex + 1) {
            let nextLineAt = lines[currentIndex + 1].time - offset
            let untilLine = nextLineAt - clock.position()
            if untilLine > 0 { interval = min(interval, untilLine + 0.05) }
        }
        return min(max(interval, 0.3), settings.pollMode.backgroundInterval)
    }

    private func poll() async {
        let interval = isForeground ? settings.pollMode.foregroundInterval
                                    : settings.pollMode.backgroundInterval
        nextPollDate = Date().addingTimeInterval(interval)
        do {
            let result = try await SpotifyPlayerAPI.currentlyPlaying()
            switch result {
            case .sample(let sample):
                await handleSample(sample)
            case .noPlayback:
                await handleNoPlayback(message: nil)
            case .unsupportedItem:
                await handleNoPlayback(message: "目前播放的不是歌曲（可能是 Podcast）")
            }
        } catch let error as SpotifyAPIError {
            if error.status == 429 {
                backoffUntil = Date().addingTimeInterval(error.retryAfter ?? 5)
                nextPollDate = backoffUntil
            } else if error.status == 401 {
                connection = .error("Spotify 登入已失效，請重新登入")
                backoffUntil = Date().addingTimeInterval(15)
            } else {
                backoffUntil = Date().addingTimeInterval(5)
            }
        } catch {
            // 網路暫時失敗：保留目前畫面，退避再 poll
            backoffUntil = Date().addingTimeInterval(5)
        }
    }

    private func handleSample(_ sample: NowPlayingSample) async {
        let trackChanged = track?.id != sample.track.id
        if trackChanged {
            track = sample.track
            offset = settings.offset(forTrackID: sample.track.id)
            clock = PlaybackClock()
            clock.duration = sample.track.duration
            lyricsState = .loading
            currentIndex = -1
            artwork = nil
            artworkColor = nil
            artworkDataSmall = nil
            fetchLyrics(for: sample.track)
            fetchArtwork(for: sample.track)
            Task { await refreshPlayerState() }
        }
        clock.duration = sample.track.duration
        clock.applySample(position: Double(sample.progressMs) / 1000,
                          isPlaying: sample.isPlaying,
                          sampleDate: sample.midpoint,
                          force: trackChanged)
        let wasPlaying = isPlaying
        if isPlaying != sample.isPlaying { isPlaying = sample.isPlaying }
        let newConnection: ConnectionState = sample.isPlaying ? .playing : .paused
        if connection != newConnection { connection = newConnection }
        if sample.isPlaying {
            pausedSince = nil
            if settings.keepAliveEnabled,
               isForeground || KeepAlive.shared.shouldRun {
                KeepAlive.shared.start()
            }
        } else if wasPlaying || pausedSince == nil {
            if pausedSince == nil { pausedSince = Date() }
        }
        // 歌曲結尾附近加一次 poll，換歌不延遲
        let remaining = sample.track.duration - clock.position()
        if sample.isPlaying, remaining > 0, remaining < interval() + 1 {
            nextPollDate = min(nextPollDate,
                               Date().addingTimeInterval(remaining + 0.3))
        }
        updatePositionAndIndex()
        if trackChanged || wasPlaying != isPlaying {
            writeSnapshot(reloadWidget: true)
            await pushLiveActivity(force: true)
        }
    }

    private func interval() -> Double {
        isForeground ? settings.pollMode.foregroundInterval
                     : settings.pollMode.backgroundInterval
    }

    private func handleNoPlayback(message: String?) async {
        connection = .loggedInNoPlayback
        if let message { errorMessage = message }
        if track != nil {
            track = nil
            isPlaying = false
            lyricsState = .idle
            currentIndex = -1
            artwork = nil
            await LiveActivityManager.shared.endAll()
            liveActivityActive = false
            writeSnapshot(reloadWidget: true)
        }
        if pausedSince == nil { pausedSince = Date() }
    }

    private func updatePositionAndIndex() {
        position = clock.position()
        let newIndex = currentLineIndex(lines: lines, position: position,
                                        offset: offset)
        if newIndex != currentIndex {
            currentIndex = newIndex
            requestTranslations()
            Task { await pushLiveActivity() }
        }
    }

    // MARK: 歌詞與封面

    private func fetchLyrics(for track: TrackInfo) {
        lyricsRetryTask?.cancel()
        lyricsRetryTask = Task { [weak self] in
            let delays: [Double] = [0, 2, 5, 10]
            for delay in delays {
                if delay > 0 {
                    try? await Task.sleep(
                        nanoseconds: UInt64(delay * 1_000_000_000))
                }
                guard let self, !Task.isCancelled,
                      self.track?.id == track.id else { return }
                let state = await LyricsService.shared.lyrics(for: track)
                guard self.track?.id == track.id else { return }
                self.lyricsState = state
                self.currentIndex = -2   // 強制重算並推 Live Activity
                self.updatePositionAndIndex()
                self.requestTranslations()
                self.writeSnapshot(reloadWidget: true)
                await self.pushLiveActivity(force: true)
                if case .failed = state {
                    continue   // 退避重試
                }
                return
            }
        }
    }

    private func fetchArtwork(for track: TrackInfo) {
        guard let url = track.artworkURL else { return }
        Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = UIImage(data: data) else { return }
            guard let self, self.track?.id == track.id else { return }
            self.artwork = image.resized(maxDimension: 600)
            self.artworkDataSmall = image.resized(maxDimension: 60)
                .jpegData(compressionQuality: 0.55)
            self.artworkColor = Self.averageColor(of: image)
            self.writeSnapshot(reloadWidget: true)
            await self.pushLiveActivity(force: true)
        }
    }

    private static func averageColor(of image: UIImage) -> Color? {
        guard let ciImage = CIImage(image: image) else { return nil }
        let extent = ciImage.extent
        guard let filter = CIFilter(name: "CIAreaAverage",
                                    parameters: [kCIInputImageKey: ciImage,
                                                 kCIInputExtentKey: CIVector(cgRect: extent)]),
              let output = filter.outputImage else { return nil }
        var bitmap = [UInt8](repeating: 0, count: 4)
        let context = CIContext(options: [.workingColorSpace: NSNull()])
        context.render(output, toBitmap: &bitmap, rowBytes: 4,
                       bounds: CGRect(x: 0, y: 0, width: 1, height: 1),
                       format: .RGBA8, colorSpace: nil)
        return Color(red: Double(bitmap[0]) / 255,
                     green: Double(bitmap[1]) / 255,
                     blue: Double(bitmap[2]) / 255)
    }

    // MARK: 翻譯

    private func requestTranslations() {
        guard settings.translationEnabled, let track, !lines.isEmpty else { return }
        let start = max(0, currentIndex)
        let indices = Array(start..<min(lines.count, start + 6))
        TranslationManager.shared.request(trackID: track.id, lines: lines,
                                          indices: indices)
    }

    private func translationDidUpdate() {
        Task { await pushLiveActivity() }
        // 小工具翻譯更新節流 reload，避免吃光每日額度
        if Date().timeIntervalSince(lastWidgetReload) > 30 {
            writeSnapshot(reloadWidget: true)
        }
    }

    // MARK: Live Activity 與小工具 snapshot

    func pushLiveActivity(force: Bool = false) async {
        guard let track else { return }
        let manager = LiveActivityManager.shared
        if !manager.hasActiveActivity {
            guard settings.autoLiveActivity || force else { return }
            guard isForeground else {
                // 背景不能啟動 Live Activity，回前景再啟動
                pendingLiveActivityStart = true
                return
            }
        }
        let state = LyricsActivityAttributes.ContentState(
            trackTitle: track.title,
            artist: track.artist,
            previousLine: lineText(at: currentIndex - 1),
            currentLine: currentLineForDisplay(),
            nextLine: lineText(at: currentIndex + 1),
            currentTranslation: currentTranslation(),
            isPlaying: isPlaying,
            position: position,
            duration: duration,
            artworkData: artworkDataSmall,
            statusText: liveStatusText())
        let error = await manager.startOrUpdate(
            state: state, accentHex: settings.accent.hexString, force: force)
        if let error, force { errorMessage = error }
        liveActivityActive = manager.hasActiveActivity
    }

    private func currentLineForDisplay() -> String {
        if currentIndex >= 0 { return lineText(at: currentIndex) }
        if !lines.isEmpty { return "♪" }
        return lyricsState.statusText
    }

    private func liveStatusText() -> String {
        if !isPlaying { return "已暫停" }
        return lines.isEmpty ? lyricsState.statusText : ""
    }

    func startLiveActivityManually() async {
        await pushLiveActivity(force: true)
    }

    func stopLiveActivity() async {
        await LiveActivityManager.shared.endAll()
        liveActivityActive = false
    }

    func writeSnapshot(reloadWidget: Bool) {
        let snapshotLines = lines.prefix(200).enumerated().map { index, line in
            SnapshotLine(
                time: line.time, text: line.text,
                translation: settings.translationEnabled
                    ? (track.flatMap {
                        TranslationManager.shared.translation(
                            trackID: $0.id, index: index) } ?? "")
                    : "")
        }
        let startDate: Date? = isPlaying
            ? Date().addingTimeInterval(-position)
            : nil
        let snapshot = LyricsSnapshot(
            trackID: track?.id ?? "",
            trackTitle: track?.title ?? "",
            artist: track?.artist ?? "",
            duration: duration,
            lines: Array(snapshotLines),
            startDate: startDate,
            pausedPosition: position,
            isPlaying: isPlaying,
            offset: offset,
            accentHex: settings.accent.hexString,
            fontScale: settings.fontScale,
            showTranslation: settings.translationEnabled,
            statusText: track == nil ? "目前無播放" : lyricsState.statusText,
            updatedAt: Date())
        snapshot.save(artwork: artwork?.resized(maxDimension: 300))
        if reloadWidget {
            lastWidgetReload = Date()
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    // MARK: 偏移微調

    func adjustOffset(by delta: Double) {
        offset = (offset + delta * 4).rounded() / 4   // 以 0.25 為單位
        if let track {
            settings.setOffset(offset, forTrackID: track.id)
        }
        currentIndex = -2
        updatePositionAndIndex()
        writeSnapshot(reloadWidget: true)
        Task { await pushLiveActivity(force: true) }
    }

    // MARK: 播放指令

    private func runCommand(_ operation: @escaping () async throws -> Void,
                            optimistic: (() -> Void)? = nil) {
        optimistic?()
        Task {
            do {
                try await operation()
                errorMessage = nil
            } catch let error as SpotifyAPIError {
                errorMessage = error.errorDescription
            } catch {
                errorMessage = error.localizedDescription
            }
            nextPollDate = Date().addingTimeInterval(0.4)
            await refreshPlayerState()
        }
    }

    func togglePlayPause() {
        if isPlaying {
            runCommand({ try await SpotifyPlayerAPI.pause() }) { [weak self] in
                self?.clock.setPlaying(false)
                self?.isPlaying = false
                self?.connection = .paused
            }
        } else {
            runCommand({ try await SpotifyPlayerAPI.play() }) { [weak self] in
                self?.clock.setPlaying(true)
                self?.isPlaying = true
                self?.connection = .playing
            }
        }
        writeSnapshot(reloadWidget: true)
        Task { await pushLiveActivity(force: true) }
    }

    func nextTrack() { runCommand { try await SpotifyPlayerAPI.next() } }
    func previousTrack() { runCommand { try await SpotifyPlayerAPI.previous() } }

    func seek(to seconds: Double) {
        clock.seek(to: seconds)
        position = seconds
        currentIndex = -2
        updatePositionAndIndex()
        runCommand { try await SpotifyPlayerAPI.seek(
            positionMs: Int(seconds * 1000)) }
        writeSnapshot(reloadWidget: true)
        Task { await pushLiveActivity(force: true) }
    }

    func playTrack(uri: String) {
        runCommand { try await SpotifyPlayerAPI.play(uri: uri) }
    }

    func refreshPlayerState() async {
        guard auth.isLoggedIn else { return }
        playerState = try? await SpotifyPlayerAPI.playerState()
    }

    func toggleShuffle() {
        let target = !(playerState?.shuffle ?? false)
        runCommand { try await SpotifyPlayerAPI.setShuffle(target) }
    }

    func cycleRepeat() {
        let order = ["off", "context", "track"]
        let current = playerState?.repeatMode ?? "off"
        let next = order[((order.firstIndex(of: current) ?? 0) + 1) % order.count]
        runCommand { try await SpotifyPlayerAPI.setRepeat(next) }
    }

    func setVolume(_ percent: Int) {
        runCommand { try await SpotifyPlayerAPI.setVolume(percent) }
    }
}
