import Foundation

/// 本地歷史累積：每次抓 recently-played 就以 playedAt+trackId 去重存進 Documents。
/// 純 Codable JSON，不引入第三方 DB。
struct HistoryEntry: Codable, Identifiable {
    var trackID: String
    var title: String
    var artist: String
    var playedAt: Date
    var id: String { "\(playedAt.timeIntervalSince1970)-\(trackID)" }
}

@MainActor
final class StatsStore: ObservableObject {
    @Published private(set) var entries: [HistoryEntry] = []

    private var fileURL: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("listening-history.json")
    }

    init() { load() }

    func reload() { load() }

    private func load() {
        guard let fileURL, let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([HistoryEntry].self, from: data)
        else { return }
        entries = decoded.sorted { $0.playedAt > $1.playedAt }
    }

    private func save() {
        guard let fileURL,
              let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    /// 合併最近播放，回傳新增筆數
    @discardableResult
    func merge(recent: [RecentItem]) -> Int {
        var known = Set(entries.map { $0.id })
        var added = 0
        for item in recent {
            let entry = HistoryEntry(trackID: item.track.id,
                                     title: item.track.title,
                                     artist: item.track.artist,
                                     playedAt: item.playedAt)
            if !known.contains(entry.id) {
                known.insert(entry.id)
                entries.append(entry)
                added += 1
            }
        }
        if added > 0 {
            entries.sort { $0.playedAt > $1.playedAt }
            save()
        }
        return added
    }

    func clear() {
        entries = []
        save()
        NotificationCenter.default.post(
            name: Notification.Name("rmlyrics.historyCleared"), object: nil)
    }

    // MARK: 統計彙總

    var totalCount: Int { entries.count }

    var coveredDays: Int {
        Set(entries.map { Calendar.current.startOfDay(for: $0.playedAt) }).count
    }

    /// 連續聽歌天數（到今天或昨天為止）
    var streakDays: Int {
        let calendar = Calendar.current
        let days = Set(entries.map { calendar.startOfDay(for: $0.playedAt) })
        var cursor = calendar.startOfDay(for: Date())
        if !days.contains(cursor) {
            cursor = calendar.date(byAdding: .day, value: -1, to: cursor) ?? cursor
            if !days.contains(cursor) { return 0 }
        }
        var streak = 0
        while days.contains(cursor) {
            streak += 1
            guard let previous = calendar.date(byAdding: .day, value: -1, to: cursor)
            else { break }
            cursor = previous
        }
        return streak
    }

    /// 近 14 天每日首數（舊→新）
    var last14Days: [(date: Date, count: Int)] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        return (0..<14).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today)
            else { return nil }
            let count = entries.filter {
                calendar.isDate($0.playedAt, inSameDayAs: day)
            }.count
            return (date: day, count: count)
        }
    }

    /// 聽歌時段熱力圖 7×24（weekday 1=週日 … 7=週六，hour 0–23）
    func heatmap(source: [HistoryEntry]) -> [[Int]] {
        var grid = Array(repeating: Array(repeating: 0, count: 24), count: 7)
        let calendar = Calendar.current
        for entry in source {
            let weekday = calendar.component(.weekday, from: entry.playedAt) - 1
            let hour = calendar.component(.hour, from: entry.playedAt)
            if grid.indices.contains(weekday), grid[weekday].indices.contains(hour) {
                grid[weekday][hour] += 1
            }
        }
        return grid
    }

    var topRepeatedTracks: [(title: String, artist: String, count: Int)] {
        var counts: [String: (title: String, artist: String, count: Int)] = [:]
        for entry in entries {
            if var existing = counts[entry.trackID] {
                existing.count += 1
                counts[entry.trackID] = existing
            } else {
                counts[entry.trackID] = (entry.title, entry.artist, 1)
            }
        }
        return counts.values.sorted { $0.count > $1.count }.prefix(5).map { $0 }
    }

    var topRepeatedArtists: [(artist: String, count: Int)] {
        var counts: [String: Int] = [:]
        for entry in entries {
            counts[entry.artist, default: 0] += 1
        }
        return counts.map { (artist: $0.key, count: $0.value) }
            .sorted { $0.count > $1.count }
            .prefix(5).map { $0 }
    }
}
