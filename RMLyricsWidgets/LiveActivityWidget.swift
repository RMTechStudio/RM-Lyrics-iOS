import WidgetKit
import SwiftUI
import ActivityKit

/// Live Activity 呈現：鎖定畫面卡片 + 動態島 compact / minimal / expanded。
/// iOS 26 會自動把同一張卡鏡像到 CarPlay 與 Apple Watch Smart Stack。
struct LyricsLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: LyricsActivityAttributes.self) { context in
            lockScreenView(context: context)
                .activityBackgroundTint(Color.black.opacity(0.88))
                .activitySystemActionForegroundColor(Color.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    artworkView(data: context.state.artworkData, size: 44)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(context.state.trackTitle)
                            .font(.subheadline.weight(.bold))
                            .lineLimit(1)
                        Text(context.state.artist)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 6) {
                        lyricStack(context: context, compact: true)
                        controlButtons(context: context)
                    }
                    .frame(maxWidth: .infinity)
                }
            } compactLeading: {
                artworkView(data: context.state.artworkData, size: 22)
            } compactTrailing: {
                Text(context.state.currentLine)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .frame(maxWidth: 110)
            } minimal: {
                artworkView(data: context.state.artworkData, size: 22)
            }
            .keylineTint(Color(hexString: context.attributes.accentHex))
        }
    }

    // MARK: 鎖定畫面

    private func lockScreenView(
        context: ActivityViewContext<LyricsActivityAttributes>) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                artworkView(data: context.state.artworkData, size: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(context.state.trackTitle)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(context.state.artist)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(1)
                }
                Spacer()
                if !context.state.statusText.isEmpty {
                    Text(context.state.statusText)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.7))
                }
            }

            lyricStack(context: context, compact: false)

            HStack(spacing: 12) {
                Text(formatClock(context.state.position))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.7))
                if context.state.isPlaying, context.state.duration > 0 {
                    // 系統 timer 自行推進，不需每秒 update activity
                    ProgressView(timerInterval: Date().addingTimeInterval(
                                    -context.state.position)
                                 ...Date().addingTimeInterval(
                                    max(0, context.state.duration
                                        - context.state.position)),
                                 countsDown: false)
                        .tint(Color(hexString: context.attributes.accentHex))
                } else {
                    ProgressView(value: min(context.state.position,
                                            context.state.duration),
                                 total: max(context.state.duration, 1))
                        .tint(Color(hexString: context.attributes.accentHex))
                }
                Text(formatClock(context.state.duration))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.7))
                controlButtons(context: context)
                    .foregroundStyle(.white)
            }
        }
        .padding(16)
    }

    private func lyricStack(
        context: ActivityViewContext<LyricsActivityAttributes>,
        compact: Bool) -> some View {
        VStack(alignment: compact ? .center : .leading, spacing: 3) {
            if !context.state.previousLine.isEmpty {
                Text(context.state.previousLine)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.45))
                    .lineLimit(1)
                    .multilineTextAlignment(compact ? .center : .leading)
            }
            Text(context.state.currentLine)
                .font(.system(size: compact ? 17 : 19, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(compact ? .center : .leading)
            if !context.state.currentTranslation.isEmpty {
                Text(context.state.currentTranslation)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(hexString: context.attributes.accentHex))
                    .lineLimit(1)
                    .multilineTextAlignment(compact ? .center : .leading)
            }
            if !context.state.nextLine.isEmpty {
                Text(context.state.nextLine)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.45))
                    .lineLimit(1)
                    .multilineTextAlignment(compact ? .center : .leading)
            }
        }
        .frame(maxWidth: .infinity,
               alignment: compact ? .center : .leading)
    }

    private func controlButtons(
        context: ActivityViewContext<LyricsActivityAttributes>) -> some View {
        HStack(spacing: 22) {
            Button(intent: PreviousTrackLiveIntent()) {
                Image(systemName: "backward.fill")
            }
            Button(intent: TogglePlaybackLiveIntent()) {
                Image(systemName: context.state.isPlaying
                      ? "pause.fill" : "play.fill")
            }
            Button(intent: NextTrackLiveIntent()) {
                Image(systemName: "forward.fill")
            }
        }
        .font(.body.weight(.bold))
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func artworkView(data: Data?, size: CGFloat) -> some View {
        if let data, let image = UIImage(data: data) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: size * 0.22,
                                            style: .continuous))
        } else {
            RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                .fill(Color.white.opacity(0.16))
                .frame(width: size, height: size)
                .overlay {
                    Image(systemName: "music.note")
                        .font(.system(size: size * 0.45))
                        .foregroundStyle(.white)
                }
        }
    }

    private func formatClock(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
