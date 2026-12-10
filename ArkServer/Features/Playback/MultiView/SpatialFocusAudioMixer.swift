// ArkServer/Features/Playback/MultiView/SpatialFocusAudioMixer.swift

import AVFoundation
import Foundation

/// 出力デバイス種別に応じた `AVAudio3DMixingRenderingAlgorithm` 選択 (#150)。
nonisolated enum AudioOutputRouteKind: Equatable, Sendable {
    case headphones
    case builtInSpeakers

    var preferredRenderingAlgorithm: AVAudio3DMixingRenderingAlgorithm {
        switch self {
        case .headphones:
            return .HRTFHQ
        case .builtInSpeakers:
            return .equalPowerPanning
        }
    }
}

/// グリッド上の 1 タイルの 3D 音響定位・音量・ボーカル成分比率。
nonisolated struct GridTileAudioMix: Equatable, Sendable {
    let tileIndex: Int
    let position: AVAudio3DPoint
    let masterGain: Float
    let vocalStemGain: Float
    let isFocused: Bool

    static func == (lhs: GridTileAudioMix, rhs: GridTileAudioMix) -> Bool {
        lhs.tileIndex == rhs.tileIndex
            && lhs.position.x == rhs.position.x
            && lhs.position.y == rhs.position.y
            && lhs.position.z == rhs.position.z
            && lhs.masterGain == rhs.masterGain
            && lhs.vocalStemGain == rhs.vocalStemGain
            && lhs.isFocused == rhs.isFocused
    }
}

/// `MultiVideoPlayerView` のカーソル連動 3D 音響定位＆フォーカス外ボーカル減衰ミキサ (#150)。
nonisolated struct SpatialFocusAudioMixer: Equatable, Sendable {
    let rows: Int
    let columns: Int
    let outputRoute: AudioOutputRouteKind
    /// フォーカス外タイルの声成分減衰下限。
    let offFocusVocalFloor: Float
    /// 距離減衰の鋭さ。
    let focusSharpness: Float

    init(
        rows: Int,
        columns: Int,
        outputRoute: AudioOutputRouteKind = .headphones,
        offFocusVocalFloor: Float = 0.15,
        focusSharpness: Float = 1.8
    ) {
        self.rows = max(1, rows)
        self.columns = max(1, columns)
        self.outputRoute = outputRoute
        self.offFocusVocalFloor = min(max(offFocusVocalFloor, 0), 1)
        self.focusSharpness = max(focusSharpness, 0.2)
    }

    var renderingAlgorithm: AVAudio3DMixingRenderingAlgorithm {
        outputRoute.preferredRenderingAlgorithm
    }

    /// 正規化カーソル座標 `normalizedCursor` (`0...1` x `0...1`) から全タイルの 3D 定位とボーカル減衰を算出する。
    func computeMix(normalizedCursor: CGPoint, tileCount: Int) -> [GridTileAudioMix] {
        let count = max(0, min(tileCount, rows * columns))
        guard count > 0 else { return [] }

        let cx = min(max(Float(normalizedCursor.x), 0), 1)
        let cy = min(max(Float(normalizedCursor.y), 0), 1)

        var distances: [(index: Int, dist: Float, dx: Float, dy: Float)] = []
        distances.reserveCapacity(count)

        for idx in 0..<count {
            let r = idx / columns
            let c = idx % columns
            let tileCenterX = (Float(c) + 0.5) / Float(columns)
            let tileCenterY = (Float(r) + 0.5) / Float(rows)
            let dx = tileCenterX - cx
            let dy = tileCenterY - cy
            let dist = hypot(dx, dy)
            distances.append((idx, dist, dx, dy))
        }

        let focusedIndex = distances.min(by: { $0.dist < $1.dist })?.index ?? 0

        return distances.map { entry in
            let falloff = exp(-entry.dist * focusSharpness * 2.5)
            let masterGain = min(max(0.25 + 0.75 * falloff, 0.15), 1.0)
            let isFocused = (entry.index == focusedIndex)
            let vocalStemGain = isFocused
                ? 1.0
                : max(offFocusVocalFloor, falloff * 0.75)

            // カーソルをリスナー原点 (0,0,0) とみなし、左右パン (X)・奥行き (Z) へ写像。
            let pos = AVAudio3DPoint(
                x: entry.dx * 3.0,
                y: -entry.dy * 1.5,
                z: -(1.0 + entry.dist * 2.5)
            )
            return GridTileAudioMix(
                tileIndex: entry.index,
                position: pos,
                masterGain: masterGain,
                vocalStemGain: vocalStemGain,
                isFocused: isFocused
            )
        }
    }
}
