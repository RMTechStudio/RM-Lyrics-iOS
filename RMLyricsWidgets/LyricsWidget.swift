import WidgetKit
import SwiftUI

/// 桌面小工具：timeline 預排每句歌詞一個 entry（最多 200 句），
/// 不需喚醒主 App；換歌／暫停／seek 時主 App reload timelines。
/// App Group 不可用（證書 profile 沒給）時顯示佔位，不影響主 App。
struct LyricsEntry: TimelineEntry {
    var date: Date
    var snapshot: LyricsSnapshot?
    var artwork: UIImage?
    var lineIndex: Int
    var appGroupAvailable: Bool
}

struct LyricsTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> LyricsEntry {
        LyricsEntry(date: Date(), snapshot: nil, artwork: nil,
                    lineIndex: -1, appGroupAvailable: AppGroup.isAvailable)
    }

    func getSnapshot(in context: Context,
                     completion: @escaping (LyricsEntry) -> Void) {
        completion(currentEntry())
    }

    func getTimeline(in context: Context,
                     completion: @escaping (Timeline<LyricsEntry>) -> Void) {
        guard AppGroup.isAvailable,
              let snapshot = LyricsSnapshot.load(),
              !snapshot.trackID.isEmpty else {
            let entry = LyricsEntry(date: Date(), snapshot: nil, artwork: nil,
                                    lineIndex: -1,
                                    appGroupAvailable: AppGroup.isAvailable)
            completion(Timeline(entries: [entry],
                                policy: .after(Date().addingTimeInterval(900))))
            return
        }
        let artwork = LyricsSnapshot.loadArtwork()
        let now = Date()
        var entries: [LyricsEntry] = [LyricsEntry(
            date: now, snapshot: snapshot, artwork: artwork,
            lineIndex: snapshot.lineIndex(at: now), appGroupAvailable: true)]

        if snapshot.isPlaying, let startDate = snapshot.startDate {
            // 每句一個 entry：顯示時間 = 歌曲起始牆鐘 + 句時間 - 偏移
            for (index, line) in snapshot.lines.enumerated() {
                let entryDate = startDate.addingTimeInterval(line.time - snapshot.offset)
                if entryDate > now {
                    entries.append(LyricsEntry(
                        date: entryDate, snapshot: snapshot, artwork: artwork,
                        lineIndex: index, appGroupAvailable: true))
                }
            }
            let trackEnd = startDate.addingTimeInterval(snapshot.duration + 2)
            completion(Timeline(entries: entries, policy: .after(trackEnd)))
        } else {
            completion(Timeline(entries: entries, policy: .never))
        }
    }

    private func currentEntry() -> LyricsEntry {
        let snapshot = LyricsSnapshot.load()
        return LyricsEntry(
            date: Date(), snapshot: snapshot,
            artwork: LyricsSnapshot.loadArtwork(),
            lineIndex: snapshot?.lineIndex(at: Date()) ?? -1,
            appGroupAvailable: AppGroup.isAvailable)
    }
}

struct LyricsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "RMLyricsWidget",
                            provider: LyricsTimelineProvider()) { entry in
            LyricsWidgetView(entry: entry)
                .containerBackground(for: .widget) {
                    Color(UIColor.systemBackground)
                }
        }
        .configurationDisplayName("RM歌詞")
        .description("顯示 Spotify 目前播放歌曲的同步歌詞")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge,
                            .accessoryRectangular])
    }
}

struct LyricsWidgetView: View {
    var entry: LyricsEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme

    private var snapshot: LyricsSnapshot? { entry.snapshot }
    private var accent: Color {
        Color(hexString: snapshot?.accentHex ?? "#3A3A3C")
    }
    private var fontScale: Double { snapshot?.fontScale ?? 1 }

    private func lineText(at index: Int) -> String {
        guard let snapshot, snapshot.lines.indices.contains(index) else { return "" }
        let text = snapshot.lines[index].text
        return text.isEmpty ? "♪" : text
    }

    private var currentTranslation: String {
        guard let snapshot, snapshot.showTranslation,
              snapshot.lines.indices.contains(entry.lineIndex) else { return "" }
        return snapshot.lines[entry.lineIndex].translation
    }

    var body: some View {
        Group {
            if !entry.appGroupAvailable {
                placeholderView(text: "開啟 RM歌詞 同步\n（App Group 不可用）")
            } else if snapshot == nil || snapshot?.trackID.isEmpty == true {
                placeholderView(text: "開啟 RM歌詞 同步")
            } else {
                switch family {
                case .systemSmall:
                    smallView
                case .accessoryRectangular:
                    accessoryView
                default:
                    vinylView(large: family == .systemLarge)
                }
            }
        }
    }

    private func placeholderView(text: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: "music.note.list")
                .foregroundStyle(.secondary)
            Text(text)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Small

    private var smallView: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                if let artwork = entry.artwork {
                    Image(uiImage: artwork)
                        .resizable().scaledToFill()
                        .frame(width: 22, height: 22)
                        .clipShape(RoundedRectangle(cornerRadius: 5))
                }
                Text(snapshot?.trackTitle ?? "")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Text(currentLineOrStatus)
                .font(.system(size: 16 * fontScale, weight: .bold))
                .lineLimit(4)
            if !currentTranslation.isEmpty {
                Text(currentTranslation)
                    .font(.system(size: 12 * fontScale))
                    .foregroundStyle(accent)
                    .lineLimit(2)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var accessoryView: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(snapshot?.trackTitle ?? "")
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
            Text(currentLineOrStatus)
                .font(.caption.weight(.bold))
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var currentLineOrStatus: String {
        if entry.lineIndex >= 0 { return lineText(at: entry.lineIndex) }
        if let snapshot, !snapshot.lines.isEmpty { return "♪" }
        return snapshot?.statusText.isEmpty == false
            ? snapshot!.statusText : "目前無播放"
    }

    // MARK: Medium / Large 黑膠唱片樣式

    private func vinylView(large: Bool) -> some View {
        let isDark = colorScheme == .dark
        return ZStack {
            LinearGradient(
                colors: isDark
                    ? [Color(red: 0.16, green: 0.16, blue: 0.18),
                       Color(red: 0.05, green: 0.05, blue: 0.06)]
                    : [Color(red: 0.96, green: 0.96, blue: 0.97),
                       Color(red: 0.88, green: 0.88, blue: 0.90)],
                startPoint: .topLeading, endPoint: .bottomTrailing)

            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("\(snapshot?.trackTitle ?? "") - \(snapshot?.artist ?? "")")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(currentLineOrStatus)
                        .font(.system(size: (large ? 21 : 18) * fontScale,
                                      weight: .bold))
                        .lineLimit(large ? 4 : 3)
                    if !currentTranslation.isEmpty {
                        Text(currentTranslation)
                            .font(.system(size: 13 * fontScale))
                            .foregroundStyle(accent)
                            .lineLimit(2)
                    }
                    let next = lineText(at: entry.lineIndex + 1)
                    if !next.isEmpty {
                        Text(next)
                            .font(.system(size: 13 * fontScale))
                            .foregroundStyle(.secondary.opacity(0.7))
                            .lineLimit(2)
                    }
                    if large {
                        let nextNext = lineText(at: entry.lineIndex + 2)
                        if !nextNext.isEmpty {
                            Text(nextNext)
                                .font(.system(size: 13 * fontScale))
                                .foregroundStyle(.secondary.opacity(0.45))
                                .lineLimit(2)
                        }
                    }
                    Spacer(minLength: 0)
                    controlButtons
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                vinylDisc(size: large ? 150 : 118)
            }
            .padding(14)
        }
    }

    private var controlButtons: some View {
        HStack(spacing: 18) {
            Button(intent: PreviousTrackWidgetIntent()) {
                Image(systemName: "backward.fill")
            }
            Button(intent: TogglePlaybackWidgetIntent()) {
                Image(systemName: snapshot?.isPlaying == true
                      ? "pause.fill" : "play.fill")
            }
            Button(intent: NextTrackWidgetIntent()) {
                Image(systemName: "forward.fill")
            }
        }
        .font(.body.weight(.bold))
        .foregroundStyle(.primary)
        .buttonStyle(.plain)
    }

    private func vinylDisc(size: CGFloat) -> some View {
        ZStack {
            Circle()
                .fill(Color.black.opacity(0.92))
            Circle()
                .stroke(Color.white.opacity(0.10), lineWidth: 1)
                .padding(size * 0.10)
            Circle()
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
                .padding(size * 0.20)
            if let artwork = entry.artwork {
                Image(uiImage: artwork)
                    .resizable().scaledToFill()
                    .frame(width: size * 0.52, height: size * 0.52)
                    .clipShape(Circle())
            } else {
                Circle()
                    .fill(accent)
                    .frame(width: size * 0.52, height: size * 0.52)
                    .overlay {
                        Image(systemName: "music.note")
                            .foregroundStyle(.white)
                    }
            }
            Circle()
                .fill(Color.white.opacity(0.9))
                .frame(width: 7, height: 7)
        }
        .frame(width: size, height: size)
        .shadow(color: .black.opacity(0.25), radius: 6, y: 3)
    }
}
