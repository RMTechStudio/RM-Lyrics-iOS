import SwiftUI

/// 播放控制補完整：音量、裝置清單與切換、佇列查看、搜尋加入佇列。
struct PlayerControlsSheet: View {
    @EnvironmentObject var engine: LyricsEngine
    @EnvironmentObject var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    @State private var volume: Double = 50
    @State private var devices: [SpotifyDevice] = []
    @State private var queueItems: [QueueItem] = []
    @State private var searchText = ""
    @State private var searchResults: [TrackInfo] = []
    @State private var isLoading = false
    @State private var localError: String?

    var body: some View {
        NavigationStack {
            List {
                Section("音量") {
                    HStack {
                        Image(systemName: "speaker.fill")
                            .foregroundStyle(.secondary)
                        Slider(value: $volume, in: 0...100, step: 1,
                               onEditingChanged: { editing in
                                   if !editing {
                                       engine.setVolume(Int(volume))
                                   }
                               })
                        .tint(settings.accent.color)
                        Text("\(Int(volume))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 40, alignment: .trailing)
                    }
                    if let deviceName = engine.playerState?.deviceName {
                        Text("目前裝置：\(deviceName)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("裝置") {
                    if devices.isEmpty {
                        Text(isLoading ? "載入中…" : "找不到可用裝置（先在 Spotify 開啟播放）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(devices) { device in
                        Button {
                            Task { await transfer(to: device) }
                        } label: {
                            HStack {
                                Image(systemName: deviceIcon(device.type))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(device.name).foregroundStyle(.primary)
                                    Text(device.type)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if device.isActive {
                                    Image(systemName: "checkmark")
                                        .foregroundStyle(settings.accent.color)
                                }
                            }
                        }
                    }
                }

                Section("接下來播放（佇列）") {
                    if queueItems.isEmpty {
                        Text(isLoading ? "載入中…" : "佇列是空的")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(Array(queueItems.prefix(20).enumerated()),
                            id: \.offset) { _, item in
                        HStack(spacing: 10) {
                            remoteArtwork(url: item.artworkURL, size: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title).lineLimit(1)
                                Text(item.artist)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }

                Section("搜尋歌曲加入佇列") {
                    HStack {
                        TextField("歌名或藝人", text: $searchText)
                            .textInputAutocapitalization(.never)
                            .onSubmit { Task { await search() } }
                        Button("搜尋") { Task { await search() } }
                            .disabled(searchText.trimmingCharacters(
                                in: .whitespaces).isEmpty)
                    }
                    ForEach(searchResults) { track in
                        HStack(spacing: 10) {
                            remoteArtwork(url: track.artworkURL, size: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(track.title).lineLimit(1)
                                Text(track.artist)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button {
                                Task { await addToQueue(track) }
                            } label: {
                                Image(systemName: "text.badge.plus")
                            }
                            Button {
                                engine.playTrack(uri: track.uri)
                                dismiss()
                            } label: {
                                Image(systemName: "play.circle")
                            }
                        }
                    }
                }
            }
            .navigationTitle("播放控制")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .alert("提示", isPresented: Binding(
                get: { localError != nil },
                set: { if !$0 { localError = nil } })) {
                Button("好", role: .cancel) { localError = nil }
            } message: {
                Text(localError ?? "")
            }
            .task { await loadAll() }
        }
    }

    private func deviceIcon(_ type: String) -> String {
        switch type.lowercased() {
        case "smartphone": return "iphone"
        case "computer": return "desktopcomputer"
        case "speaker": return "hifispeaker.fill"
        case "tv": return "tv"
        default: return "speaker.wave.2"
        }
    }

    @ViewBuilder
    private func remoteArtwork(url: URL?, size: CGFloat) -> some View {
        if let url {
            AsyncImage(url: url) { image in
                image.resizable().scaledToFill()
            } placeholder: {
                Color.secondary.opacity(0.15)
            }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.secondary.opacity(0.15))
                .frame(width: size, height: size)
        }
    }

    private func loadAll() async {
        isLoading = true
        await engine.refreshPlayerState()
        if let percent = engine.playerState?.volumePercent {
            volume = Double(percent)
        }
        do {
            devices = try await SpotifyPlayerAPI.devices()
            queueItems = try await SpotifyPlayerAPI.queue()
        } catch let error as SpotifyAPIError {
            localError = error.errorDescription
        } catch {
            localError = error.localizedDescription
        }
        isLoading = false
    }

    private func transfer(to device: SpotifyDevice) async {
        do {
            try await SpotifyPlayerAPI.transferPlayback(deviceID: device.id)
            await loadAll()
        } catch let error as SpotifyAPIError {
            localError = error.errorDescription
        } catch {
            localError = error.localizedDescription
        }
    }

    private func search() async {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return }
        do {
            searchResults = try await SpotifyPlayerAPI.searchTracks(query)
        } catch let error as SpotifyAPIError {
            localError = error.errorDescription
        } catch {
            localError = error.localizedDescription
        }
    }

    private func addToQueue(_ track: TrackInfo) async {
        do {
            try await SpotifyPlayerAPI.addToQueue(uri: track.uri)
            queueItems = try await SpotifyPlayerAPI.queue()
        } catch let error as SpotifyAPIError {
            localError = error.errorDescription
        } catch {
            localError = error.localizedDescription
        }
    }
}
