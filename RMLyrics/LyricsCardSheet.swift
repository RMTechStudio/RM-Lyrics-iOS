import SwiftUI
import UIKit

/// 歌詞卡片：1080×1350 分享圖（當前句為主、前後句可選、
/// 深色／淺色／封面取色三樣式、含封面歌名藝人），走系統分享表單。
struct LyricsCardSheet: View {
    @EnvironmentObject var engine: LyricsEngine
    @EnvironmentObject var settings: AppSettings
    @Environment(\.dismiss) private var dismiss

    enum CardStyle: String, CaseIterable, Identifiable {
        case dark, light, artwork
        var id: String { rawValue }
        var label: String {
            switch self {
            case .dark: return "深色"
            case .light: return "淺色"
            case .artwork: return "封面取色"
            }
        }
    }

    @State private var style: CardStyle = .dark
    /// 相對當前句的偏移（-2…+2），選要當主句的那一行
    @State private var lineOffset = 0
    @State private var shareImage: UIImage?
    @State private var showShareSheet = false

    private var centerIndex: Int {
        let base = max(engine.currentIndex, 0)
        return min(max(base + lineOffset, 0), max(engine.lines.count - 1, 0))
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                if engine.lines.isEmpty {
                    Spacer()
                    Image(systemName: "rectangle.on.rectangle.angled")
                        .font(.title)
                        .foregroundStyle(.secondary)
                    Text("這首歌沒有同步歌詞，無法產生歌詞卡片")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                } else {
                    cardView
                        .frame(width: 300, height: 375)
                        .clipShape(RoundedRectangle(cornerRadius: 18,
                                                    style: .continuous))
                        .shadow(radius: 10, y: 4)
                        .padding(.top, 12)

                    Picker("樣式", selection: $style) {
                        ForEach(CardStyle.allCases) { item in
                            Text(item.label).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                    .padding(.horizontal, 24)

                    HStack(spacing: 20) {
                        Button {
                            lineOffset = max(lineOffset - 1, -2)
                        } label: {
                            Label("上一句", systemImage: "chevron.up")
                        }
                        Button {
                            lineOffset = 0
                        } label: {
                            Text("回到當前句")
                        }
                        Button {
                            lineOffset = min(lineOffset + 1, 2)
                        } label: {
                            Label("下一句", systemImage: "chevron.down")
                        }
                    }
                    .font(.subheadline.weight(.semibold))

                    Button {
                        renderAndShare()
                    } label: {
                        Label("分享歌詞卡片", systemImage: "square.and.arrow.up")
                            .font(.headline)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 12)
                            .background(settings.accent.color)
                            .foregroundStyle(.white)
                            .clipShape(Capsule())
                    }
                    Spacer()
                }
            }
            .navigationTitle("歌詞卡片")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showShareSheet) {
                if let shareImage {
                    ShareSheet(items: [shareImage])
                }
            }
        }
    }

    // MARK: 卡片本體（360×450 pt，渲染 scale 3 = 1080×1350）

    private var cardView: some View {
        let background: Color
        let primary: Color
        let secondary: Color
        switch style {
        case .dark:
            background = Color(red: 0.08, green: 0.08, blue: 0.09)
            primary = .white
            secondary = .white.opacity(0.55)
        case .light:
            background = Color(red: 0.97, green: 0.97, blue: 0.96)
            primary = .black
            secondary = .black.opacity(0.45)
        case .artwork:
            background = engine.artworkColor ?? Color.gray
            primary = .white
            secondary = .white.opacity(0.65)
        }
        return ZStack {
            background
            if style == .artwork {
                Color.black.opacity(0.35)
            }
            VStack(alignment: .leading, spacing: 14) {
                Spacer()
                if centerIndex > 0 {
                    Text(engine.lineText(at: centerIndex - 1))
                        .font(.system(size: 15))
                        .foregroundStyle(secondary)
                        .lineLimit(2)
                }
                Text(engine.lineText(at: centerIndex).isEmpty
                     ? "♪" : engine.lineText(at: centerIndex))
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(primary)
                    .lineLimit(4)
                if centerIndex + 1 < engine.lines.count {
                    Text(engine.lineText(at: centerIndex + 1))
                        .font(.system(size: 15))
                        .foregroundStyle(secondary)
                        .lineLimit(2)
                }
                Spacer()
                HStack(spacing: 10) {
                    if let artwork = engine.artwork {
                        Image(uiImage: artwork)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 44, height: 44)
                            .clipShape(RoundedRectangle(cornerRadius: 8,
                                                        style: .continuous))
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(engine.track?.title ?? "")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(primary)
                            .lineLimit(1)
                        Text(engine.track?.artist ?? "")
                            .font(.caption)
                            .foregroundStyle(secondary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Text("RM歌詞")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(secondary)
                }
            }
            .padding(26)
        }
        .frame(width: 360, height: 450)
    }

    @MainActor
    private func renderAndShare() {
        let renderer = ImageRenderer(content: cardView)
        renderer.scale = 3   // 360×450 pt × 3 = 1080×1350 px
        if let image = renderer.uiImage {
            shareImage = image
            showShareSheet = true
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    var items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController,
                                context: Context) {}
}
