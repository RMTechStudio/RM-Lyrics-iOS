import WidgetKit
import SwiftUI

@main
struct RMLyricsWidgetsBundle: WidgetBundle {
    var body: some Widget {
        LyricsWidget()
        LyricsLiveActivityWidget()
    }
}

extension Color {
    /// "#RRGGBB" 解析（extension 內自備，不依賴主 App）
    init(hexString: String) {
        let raw = hexString.trimmingCharacters(in: .whitespaces)
        guard raw.count == 7, raw.hasPrefix("#"),
              let value = UInt(raw.dropFirst(), radix: 16) else {
            self = .gray
            return
        }
        self.init(red: Double((value >> 16) & 0xFF) / 255,
                  green: Double((value >> 8) & 0xFF) / 255,
                  blue: Double(value & 0xFF) / 255)
    }
}
