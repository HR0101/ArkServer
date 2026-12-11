// ArkServer/Features/Server/Companion/CompanionLensCoordinator.swift

import CoreGraphics
import Foundation

/// 日英対訳字幕キュー (#147)。
nonisolated struct BilingualSubtitleCue: Equatable, Identifiable, Sendable {
    let id: UUID
    let startSeconds: Double
    let endSeconds: Double
    let primaryText: String
    let secondaryText: String
}

/// 手元 Companion Lens 状態管理（セリフタップ A-B リピート＆ルーペ領域クランプ）(#147)。
nonisolated struct CompanionLensCoordinator: Equatable, Sendable {
    let cues: [BilingualSubtitleCue]
    private(set) var activeABLoop: ClosedRange<Double>?
    private(set) var isLoupeModeActive: Bool = false
    private(set) var loupeNormalizedViewport: CGRect = CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)

    init(cues: [BilingualSubtitleCue]) {
        self.cues = cues.sorted { $0.startSeconds < $1.startSeconds }
    }

    func activeCue(at seconds: Double) -> BilingualSubtitleCue? {
        cues.first { seconds >= $0.startSeconds && seconds <= $0.endSeconds }
    }

    /// セリフをタップすると Mac 側をその区間 + 余白で A-B ループ設定する。
    mutating func tapCueForABLoop(id: UUID, paddingSeconds: Double = 0.25) -> ClosedRange<Double>? {
        guard let cue = cues.first(where: { $0.id == id }) else { return nil }
        let start = max(0, cue.startSeconds - paddingSeconds)
        let end = max(start + 0.5, cue.endSeconds + paddingSeconds)
        activeABLoop = start...end
        return activeABLoop
    }

    mutating func clearABLoop() {
        activeABLoop = nil
    }

    mutating func setLoupeViewport(normalizedRect: CGRect, active: Bool) {
        isLoupeModeActive = active
        let w = min(max(normalizedRect.width, 0.1), 1.0)
        let h = min(max(normalizedRect.height, 0.1), 1.0)
        let x = min(max(normalizedRect.origin.x, 0), 1.0 - w)
        let y = min(max(normalizedRect.origin.y, 0), 1.0 - h)
        loupeNormalizedViewport = CGRect(x: x, y: y, width: w, height: h)
    }
}
