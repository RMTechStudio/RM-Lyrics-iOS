import Foundation
import AVFoundation

/// 背景保活：播放數位靜音（.mixWithOthers，與 Spotify 混音、聽不到聲音），
/// 讓 App 在鎖屏／背景不被 iOS 暫停，歌詞才能持續推到動態島與鎖屏。
/// 在前台就先啟動；音樂暫停後由引擎計時 30 分鐘自動停止，避免耗電。
/// 處理 route change（CarPlay／藍牙）、interruption（來電／Siri）、
/// media services reset 後自動重啟。
@MainActor
final class KeepAlive {
    static let shared = KeepAlive()
    private init() {
        observeSessionEvents()
    }

    private var player: AVAudioPlayer?
    private(set) var shouldRun = false
    private(set) var isRunning = false

    func start() {
        shouldRun = true
        startPlayerIfNeeded()
    }

    func stop() {
        shouldRun = false
        player?.stop()
        player = nil
        isRunning = false
        try? AVAudioSession.sharedInstance().setActive(
            false, options: .notifyOthersOnDeactivation)
    }

    private func startPlayerIfNeeded() {
        guard shouldRun else { return }
        if let player, player.isPlaying {
            isRunning = true
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default,
                                    options: [.mixWithOthers])
            try session.setActive(true)
            let player = try AVAudioPlayer(data: Self.silentWAVData())
            player.numberOfLoops = -1
            player.volume = 1.0   // 內容本身是數位靜音
            player.prepareToPlay()
            player.play()
            self.player = player
            isRunning = player.isPlaying
        } catch {
            isRunning = false
        }
    }

    private func restart() {
        guard shouldRun else { return }
        player?.stop()
        player = nil
        isRunning = false
        // 稍等系統音訊路由穩定再重啟
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            self?.startPlayerIfNeeded()
        }
    }

    private func observeSessionEvents() {
        let center = NotificationCenter.default
        center.addObserver(forName: AVAudioSession.interruptionNotification,
                           object: nil, queue: .main) { [weak self] note in
            guard let typeValue = note.userInfo?[AVAudioSessionInterruptionTypeKey]
                    as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeValue)
            else { return }
            if type == .ended {
                Task { @MainActor in self?.restart() }
            }
        }
        center.addObserver(forName: AVAudioSession.routeChangeNotification,
                           object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.shouldRun,
                      self.player?.isPlaying != true else { return }
                self.restart()
            }
        }
        center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification,
                           object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.restart() }
        }
    }

    /// 1 秒 44.1kHz 16-bit mono 數位靜音 WAV（程式產生，不帶檔案）
    private static func silentWAVData() -> Data {
        let sampleRate: UInt32 = 44100
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let dataSize = byteRate   // 1 秒
        var data = Data()
        func appendString(_ string: String) { data.append(string.data(using: .ascii)!) }
        func appendUInt32(_ value: UInt32) {
            var v = value.littleEndian
            data.append(Data(bytes: &v, count: 4))
        }
        func appendUInt16(_ value: UInt16) {
            var v = value.littleEndian
            data.append(Data(bytes: &v, count: 2))
        }
        appendString("RIFF")
        appendUInt32(36 + dataSize)
        appendString("WAVE")
        appendString("fmt ")
        appendUInt32(16)
        appendUInt16(1)               // PCM
        appendUInt16(channels)
        appendUInt32(sampleRate)
        appendUInt32(byteRate)
        appendUInt16(blockAlign)
        appendUInt16(bitsPerSample)
        appendString("data")
        appendUInt32(dataSize)
        data.append(Data(count: Int(dataSize)))   // 全零 = 靜音
        return data
    }
}
