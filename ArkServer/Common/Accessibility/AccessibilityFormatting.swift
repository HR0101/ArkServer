// ArkServer/Common/Accessibility/AccessibilityFormatting.swift

import Foundation

/// VoiceOver 向けセル要約テキストと視覚支援ポリシー (#26)。
nonisolated enum AccessibilityFormatting {
    static func mediaItemLabel(
        isVideo: Bool,
        filename: String,
        durationSeconds: TimeInterval,
        isFavorite: Bool,
        isInTrash: Bool
    ) -> String {
        var parts = [isVideo ? "動画" : "画像", filename]
        if isVideo && durationSeconds > 0 {
            let total = Int(durationSeconds)
            parts.append(String(format: "%02d:%02d", total / 60, total % 60))
        }
        if isFavorite { parts.append("お気に入り") }
        if isInTrash { parts.append("ゴミ箱") }
        return parts.joined(separator: "、")
    }

    static func shouldRunRepeatingPulse(isActive: Bool, reduceMotion: Bool) -> Bool {
        isActive && !reduceMotion
    }
}
