// ArkServer/Features/Playback/ZoomLoupe/TearOffLoupeCoordinator.swift

import AppKit
import AVFoundation
import Combine
import Foundation
import Observation
import SwiftUI

/// ティアオフ・ルーペ PiP の再生モード (#142)。
nonisolated enum TearOffLoupeMode: Equatable, Sendable {
    /// 同一 `AVPlayer` の `AVPlayerLayer` クロップを共有し、追加デコーダ消費ゼロでメイン画面と完全同期再生する。
    case synchronizedMirror
    /// 指定 A-B 区間をミュートで独立ループ再生する（同時起動上限あり）。
    case independentABLoop(startSeconds: Double, endSeconds: Double)
}

/// 引き剥がした浮遊ルーペウィンドウの仕様。
nonisolated struct TearOffLoupeSpec: Identifiable, Equatable, Sendable {
    let id: UUID
    let sourceVideoID: UUID
    let normalizedCropRect: CGRect
    let mode: TearOffLoupeMode
    let isMuted: Bool

    init(
        id: UUID = UUID(),
        sourceVideoID: UUID,
        normalizedCropRect: CGRect,
        mode: TearOffLoupeMode,
        isMuted: Bool = true
    ) {
        self.id = id
        self.sourceVideoID = sourceVideoID
        self.normalizedCropRect = MagneticFocusTracker.clampNormalizedRect(normalizedCropRect)
        self.mode = mode
        self.isMuted = isMuted
    }
}

/// 独立 A-B ループ同時起動数制限 (1〜2 個) と同期共有モードを管理する純粋コーディネータロジック (#142)。
nonisolated struct TearOffLoupeRegistry: Equatable, Sendable {
    let maxIndependentLoops: Int
    private(set) var activeLoupes: [TearOffLoupeSpec] = []

    init(maxIndependentLoops: Int = 2) {
        self.maxIndependentLoops = max(1, maxIndependentLoops)
    }

    /// 新しいルーペを追加する。独立 A-B ループ上限に達している場合は最古の独立ループを閉じるか、同期モードへ抑える。
    @discardableResult
    mutating func openLoupe(_ spec: TearOffLoupeSpec) -> TearOffLoupeSpec {
        if case .independentABLoop = spec.mode {
            var independentIDs = activeLoupes.compactMap { loupe -> UUID? in
                if case .independentABLoop = loupe.mode { return loupe.id }
                return nil
            }
            while independentIDs.count >= maxIndependentLoops, let oldest = independentIDs.first {
                activeLoupes.removeAll { $0.id == oldest }
                independentIDs.removeFirst()
            }
        }
        activeLoupes.append(spec)
        return spec
    }

    mutating func closeLoupe(id: UUID) {
        activeLoupes.removeAll { $0.id == id }
    }
}

/// 枠なし浮遊 `NSPanel` で切り抜き領域を表示するコントローラ。
@MainActor
@Observable
final class TearOffLoupePanelController {
    private(set) var registry = TearOffLoupeRegistry(maxIndependentLoops: 2)
    @ObservationIgnored private var panels: [UUID: NSPanel] = [:]

    func tearOff(
        spec: TearOffLoupeSpec,
        player: AVPlayer,
        panelFrame: CGRect = CGRect(x: 160, y: 160, width: 320, height: 220)
    ) {
        let accepted = registry.openLoupe(spec)
        // 不要になったウィンドウを掃除する。
        let activeIDs = Set(registry.activeLoupes.map(\.id))
        for (id, panel) in panels where !activeIDs.contains(id) {
            panel.close()
            panels.removeValue(forKey: id)
        }

        let panel = NSPanel(
            contentRect: panelFrame,
            styleMask: [.borderless, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = .black
        panel.hasShadow = true

        let container = CroppedPlayerLayerView(
            player: player,
            normalizedCropRect: accepted.normalizedCropRect
        )
        panel.contentView = container
        panel.orderFront(nil)
        panels[accepted.id] = panel
    }

    func close(id: UUID) {
        panels[id]?.close()
        panels.removeValue(forKey: id)
        registry.closeLoupe(id: id)
    }

    func closeAll() {
        for panel in panels.values {
            panel.close()
        }
        panels.removeAll()
        for spec in registry.activeLoupes {
            registry.closeLoupe(id: spec.id)
        }
    }
}

/// 追加デコーダを使わず既存 `AVPlayer` を `AVPlayerLayer` クロップ描画する `NSView`。
@MainActor
private final class CroppedPlayerLayerView: NSView {
    private let playerLayer = AVPlayerLayer()
    private let normalizedCropRect: CGRect

    init(player: AVPlayer, normalizedCropRect: CGRect) {
        self.normalizedCropRect = normalizedCropRect
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        playerLayer.player = player
        playerLayer.videoGravity = .resizeAspectFill
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        let scaleX = 1.0 / max(normalizedCropRect.width, 0.05)
        let scaleY = 1.0 / max(normalizedCropRect.height, 0.05)
        let fullW = bounds.width * scaleX
        let fullH = bounds.height * scaleY
        let originX = -normalizedCropRect.origin.x * fullW
        let originY = -normalizedCropRect.origin.y * fullH
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = CGRect(x: originX, y: originY, width: fullW, height: fullH)
        CATransaction.commit()
    }
}
