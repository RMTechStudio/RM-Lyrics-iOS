import SwiftUI

/// 統計分頁（RM SoundStats 整合）：Top 歌曲／藝人三範圍＋對比、
/// 最近播放、本地歷史累積、熱力圖、循環王、一鍵歌單。
/// 與歌詞核心分離：這裡出錯不影響歌詞播放。
struct StatsView: View {
    @EnvironmentObject var engine: LyricsEngine
    @EnvironmentObject var settings: AppSettings
    @StateObject private var store = StatsStore()

    @State private var range: TopRange = .shortTerm
    @State private var showArtists = false
    @State private var topTracks: [TopRange: [TopTrackItem]] = [:]
    @State private var topArtists: [TopRange: [TopArtistItem]] = [:]
    @State private var recent: [RecentItem] = []
    @State private var savedStates: [String: Bool] = [:]
    @State private var isLoading = false
    @State private var localError: String?
    @State private var playlistResult: StatsService.CreatedPlaylist?
    @State private var isCreatingPlaylist = false

    var body: some View {
        NavigationStack {
            Group {
                if !engine.auth.isLoggedIn {
                    VStack(spacing: 14) {
                        Spacer()
                        Image(systemName: "chart.bar.fill")
                            .font(.system(size: 44))
                            .foregroundStyle(.secondary)
                        Text("登入 Spotify 後查看你的聽歌統計")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Button("登入 Spotify") {
                            Task { await engine.login() }
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(settings.accent.color)
                        Spacer()
                    }
                } else {
                    statsList
                }
            }
            .navigationTitle("統計")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await loadAll() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(isLoading || !engine.auth.isLoggedIn)
                }
            }
            .alert("提示", isPresented: Binding(
                get: { localError != nil },
                set: { if !$0 { localError = nil } })) {
                Button("好", role: .cancel) { localError = nil }
            } message: {
                Text(localError ?? "")
            }
            .alert("歌單已建立", isPresented: Binding(
                get: { playlistResult != nil },
                set: { if !$0 { playlistResult = nil } })) {
                if let url = playlistResult?.url {
                    Button("開啟歌單") { UIApplication.shared.open(url) }
                }
                Button("好", role: .cancel) { playlistResult = nil }
            } message: {
                Text(playlistResult.map { "「\($0.name)」已存到你的 Spotify（私人歌單）" } ?? "")
            }
            .onReceive(NotificationCenter.default.publisher(
                for: Notification.Name("rmlyrics.historyCleared"))) { _ in
                store.reload()
            }
            .task {
                if engine.auth.isLoggedIn, topTracks.isEmpty {
                    await loadAll()
                }
            }
        }
    }

    private var statsList: some View {
        List {
            Section {
                Picker("時間範圍", selection: $range) {
                    ForEach(TopRange.allCases) { item in
                        Text(item.label).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                Picker("類型", selection: $showArtists) {
                    Text("Top 歌曲").tag(false)
                    Text("Top 藝人").tag(true)
                }
                .pickerStyle(.segmented)

                if !showArtists {
                    Button {
                        Task { await createPlaylist() }
                    } label: {
                        Label(isCreatingPlaylist ? "建立中…"
                              : "把\(range.label) Top 50 存成私人歌單",
                              systemImage: "music.note.list")
                    }
                    .disabled(isCreatingPlaylist
                              || (topTracks[range] ?? []).isEmpty)
                }
            }

            if showArtists {
                Section("Top 藝人 · \(range.label)") {
                    if isLoading, (topArtists[range] ?? []).isEmpty {
                        ProgressView()
                    }
                    ForEach(topArtists[range] ?? []) { artist in
                        artistRow(artist)
                    }
                }
            } else {
                Section("Top 歌曲 · \(range.label)") {
                    if isLoading, (topTracks[range] ?? []).isEmpty {
                        ProgressView()
                    }
                    ForEach(topTracks[range] ?? []) { item in
                        trackRow(item)
                    }
                }
            }

            Section("最近播放") {
                if recent.isEmpty {
                    Text(isLoading ? "載入中…" : "尚無最近播放紀錄")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(recent) { item in
                    Button {
                        Task { await play(uri: item.track.uri) }
                    } label: {
                        HStack(spacing: 10) {
                            remoteArtwork(url: item.track.artworkURL, size: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.track.title)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(item.track.artist)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Text(relativeTime(item.playedAt))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            historySection
            heatmapSection
            repeatSection
        }
        .refreshable { await loadAll() }
    }

    // MARK: 列

    private func trackRow(_ item: TopTrackItem) -> some View {
        HStack(spacing: 10) {
            Text("\(item.rank)")
                .font(.headline.monospacedDigit())
                .foregroundStyle(item.rank <= 3 ? settings.accent.color
                                                : Color.secondary)
                .frame(width: 30, alignment: .trailing)
            remoteArtwork(url: item.track.artworkURL, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.track.title).lineLimit(1)
                Text(item.track.artist)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if range == .shortTerm, item.rank <= 10 {
                    compareBadge(trackID: item.track.id, shortRank: item.rank)
                }
            }
            Spacer()
            Button {
                Task { await toggleSaved(uri: item.track.uri) }
            } label: {
                Image(systemName: savedStates[item.track.uri] == true
                      ? "heart.fill" : "heart")
                    .foregroundStyle(savedStates[item.track.uri] == true
                                     ? Color.red : Color.secondary)
            }
            .buttonStyle(.plain)
            Button {
                Task { await play(uri: item.track.uri) }
            } label: {
                Image(systemName: "play.circle.fill")
                    .font(.title3)
                    .foregroundStyle(settings.accent.color)
            }
            .buttonStyle(.plain)
        }
    }

    /// 三範圍對比：短期前 10 標示與長期名次差＋中期名次
    @ViewBuilder
    private func compareBadge(trackID: String, shortRank: Int) -> some View {
        let longRank = topTracks[.longTerm]?.first { $0.track.id == trackID }?.rank
        let mediumRank = topTracks[.mediumTerm]?.first { $0.track.id == trackID }?.rank
        HStack(spacing: 6) {
            if let longRank {
                let diff = longRank - shortRank
                if diff > 0 {
                    Label("較長期 ↑\(diff)", systemImage: "arrow.up")
                        .foregroundStyle(.green)
                } else if diff < 0 {
                    Label("較長期 ↓\(-diff)", systemImage: "arrow.down")
                        .foregroundStyle(.red)
                } else {
                    Text("與長期同名次").foregroundStyle(.secondary)
                }
            } else {
                Text("NEW · 長期榜外")
                    .fontWeight(.bold)
                    .foregroundStyle(settings.accent.color)
            }
            if let mediumRank {
                Text("中期 #\(mediumRank)").foregroundStyle(.secondary)
            } else {
                Text("中期榜外").foregroundStyle(.secondary)
            }
        }
        .font(.caption2)
    }

    private func artistRow(_ artist: TopArtistItem) -> some View {
        HStack(spacing: 10) {
            Text("\(artist.rank)")
                .font(.headline.monospacedDigit())
                .foregroundStyle(artist.rank <= 3 ? settings.accent.color
                                                  : Color.secondary)
                .frame(width: 30, alignment: .trailing)
            if let url = artist.imageURL {
                AsyncImage(url: url) { image in
                    image.resizable().scaledToFill()
                } placeholder: {
                    Color.secondary.opacity(0.15)
                }
                .frame(width: 44, height: 44)
                .clipShape(Circle())
            } else {
                Circle()
                    .fill(Color.secondary.opacity(0.15))
                    .frame(width: 44, height: 44)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(artist.name).lineLimit(1)
                HStack(spacing: 8) {
                    if let popularity = artist.popularity {
                        Text("熱門度 \(popularity)")
                    }
                    if let followers = artist.followers {
                        Text("追蹤者 \(followers.formatted())")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    // MARK: 本地歷史

    private var historySection: some View {
        Section("本地歷史累積") {
            HStack(spacing: 12) {
                statBox(title: "累積首數", value: "\(store.totalCount)")
                statBox(title: "涵蓋天數", value: "\(store.coveredDays)")
                statBox(title: "連續天數", value: "\(store.streakDays)")
            }
            .listRowSeparator(.hidden)

            VStack(alignment: .leading, spacing: 6) {
                Text("近 14 天")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                let days = store.last14Days
                let maxCount = max(days.map { $0.count }.max() ?? 1, 1)
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(Array(days.enumerated()), id: \.offset) { _, day in
                        VStack(spacing: 3) {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(day.count > 0 ? settings.accent.color
                                                    : Color.secondary.opacity(0.2))
                                .frame(height: max(4, 56 * Double(day.count)
                                                   / Double(maxCount)))
                            Text("\(Calendar.current.component(.day, from: day.date))")
                                .font(.system(size: 8))
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: 76, alignment: .bottom)
            }
            Text("每次開啟統計頁抓最近播放時自動累積（去重），存在 App 本機。")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private func statBox(title: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(value)
                .font(.title3.weight(.bold).monospacedDigit())
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color.secondary.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var heatmapSection: some View {
        Section("聽歌時段熱力圖") {
            let useHistory = store.totalCount >= 50
            let source: [HistoryEntry] = useHistory
                ? store.entries
                : recent.map {
                    HistoryEntry(trackID: $0.track.id, title: $0.track.title,
                                 artist: $0.track.artist, playedAt: $0.playedAt)
                  }
            let grid = store.heatmap(source: source)
            let maxValue = max(grid.flatMap { $0 }.max() ?? 1, 1)
            let weekdayOrder = [1, 2, 3, 4, 5, 6, 0]   // 週一…週日（grid index 0=週日）
            let weekdayLabels = ["一", "二", "三", "四", "五", "六", "日"]
            VStack(alignment: .leading, spacing: 3) {
                ForEach(Array(weekdayOrder.enumerated()), id: \.offset) { row, weekday in
                    HStack(spacing: 2) {
                        Text(weekdayLabels[row])
                            .font(.system(size: 9))
                            .foregroundStyle(.secondary)
                            .frame(width: 14)
                        ForEach(0..<24, id: \.self) { hour in
                            let value = grid[weekday][hour]
                            RoundedRectangle(cornerRadius: 2)
                                .fill(value == 0
                                      ? Color.secondary.opacity(0.10)
                                      : settings.accent.color.opacity(
                                            0.25 + 0.75 * Double(value)
                                            / Double(maxValue)))
                                .frame(height: 12)
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
                HStack {
                    Text("0 時").font(.system(size: 9))
                    Spacer()
                    Text("6 時").font(.system(size: 9))
                    Spacer()
                    Text("12 時").font(.system(size: 9))
                    Spacer()
                    Text("18 時").font(.system(size: 9))
                    Spacer()
                    Text("23 時").font(.system(size: 9))
                }
                .foregroundStyle(.secondary)
                .padding(.leading, 16)
            }
            Text(useHistory
                 ? "資料來源：本地累積歷史（\(store.totalCount) 首）"
                 : "資料來源：最近播放（累積滿 50 首後改用本地歷史）")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
    }

    private var repeatSection: some View {
        Section("單曲循環王（本地歷史）") {
            if store.topRepeatedTracks.isEmpty {
                Text("累積歷史還不夠，多聽幾天再回來看")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(store.topRepeatedTracks.enumerated()),
                    id: \.offset) { index, item in
                HStack {
                    Text("\(index + 1)")
                        .font(.headline.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 24, alignment: .trailing)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).lineLimit(1)
                        Text(item.artist)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Text("\(item.count) 次")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(settings.accent.color)
                }
            }
            ForEach(Array(store.topRepeatedArtists.enumerated()),
                    id: \.offset) { index, item in
                HStack {
                    Image(systemName: "person.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 24)
                    Text(item.artist).lineLimit(1)
                    Spacer()
                    Text("\(item.count) 次")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .opacity(index == 0 ? 1 : 0.85)
            }
        }
    }

    // MARK: 載入與操作

    private func loadAll() async {
        guard engine.auth.isLoggedIn else { return }
        isLoading = true
        do {
            async let shortTracks = StatsService.topTracks(range: .shortTerm)
            async let mediumTracks = StatsService.topTracks(range: .mediumTerm)
            async let longTracks = StatsService.topTracks(range: .longTerm)
            async let shortArtists = StatsService.topArtists(range: .shortTerm)
            async let mediumArtists = StatsService.topArtists(range: .mediumTerm)
            async let longArtists = StatsService.topArtists(range: .longTerm)
            async let recentItems = StatsService.recentlyPlayed()
            topTracks = [.shortTerm: try await shortTracks,
                         .mediumTerm: try await mediumTracks,
                         .longTerm: try await longTracks]
            topArtists = [.shortTerm: try await shortArtists,
                          .mediumTerm: try await mediumArtists,
                          .longTerm: try await longArtists]
            recent = try await recentItems
            store.merge(recent: recent)
            let uris = Array(Set(topTracks.values.flatMap { $0.map { $0.track.uri } }))
            savedStates = try await StatsService.savedStates(uris: uris)
        } catch let error as SpotifyAPIError {
            localError = error.errorDescription
        } catch {
            localError = error.localizedDescription
        }
        isLoading = false
    }

    private func play(uri: String) async {
        do {
            try await SpotifyPlayerAPI.play(uri: uri)
        } catch let error as SpotifyAPIError {
            // Premium 限制等錯誤顯示 Spotify 原文
            localError = error.errorDescription
        } catch {
            localError = error.localizedDescription
        }
    }

    private func toggleSaved(uri: String) async {
        let current = savedStates[uri] ?? false
        do {
            try await StatsService.setSaved(uri: uri, saved: !current)
            savedStates[uri] = !current
        } catch let error as SpotifyAPIError {
            localError = error.errorDescription
        } catch {
            localError = error.localizedDescription
        }
    }

    private func createPlaylist() async {
        let items = topTracks[range] ?? []
        guard !items.isEmpty else { return }
        isCreatingPlaylist = true
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let name = "RM SoundStats Top 50 · \(range.label) · \(formatter.string(from: Date()))"
        do {
            playlistResult = try await StatsService.createPlaylist(
                name: name, trackURIs: items.map { $0.track.uri })
        } catch let error as SpotifyAPIError {
            localError = error.errorDescription
        } catch {
            localError = error.localizedDescription
        }
        isCreatingPlaylist = false
    }

    // MARK: 小工具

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

    private func relativeTime(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "zh_TW")
        formatter.unitsStyle = .abbreviated
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}
