// ArkServer/Features/Playback/MultiView/SpatialFocusAudioMixer.swift

import CoreGraphics
import Foundation

/// グリッド上の 1 タイルの定位・音量・声の帯域の倍率（#150）。
nonisolated struct GridTileAudioMix: Equatable, Sendable {
    let tileIndex: Int
    /// -1（完全に左）〜 0（中央）〜 +1（完全に右）。カーソルから見たタイルの方向。
    let pan: Float
    /// カーソルからの距離で決まる音量の倍率（0.15〜1）。
    let masterGain: Float
    /// 声の帯域に掛ける倍率。フォーカス中のタイルは 1，ほかは距離に応じて下がる。
    let vocalGain: Float
    let isFocused: Bool
}

/// 同時再生のカーソル連動の定位＆フォーカス外の声の減衰（#150）。
///
/// カーソルを聞き手の位置とみなし，各タイルの中心がカーソルから見て左右どちらにあるかで定位を，
/// 距離で音量を決める。カーソルのあるタイル（どのタイルにも入っていなければ最も近いタイル）を
/// フォーカスとし，それ以外のタイルは声の帯域だけを下げて，フォーカスの声が聞き取りやすいようにする。
nonisolated struct SpatialFocusAudioMixer: Equatable, Sendable {
    /// フォーカス外タイルの声の帯域の倍率の下限。
    let offFocusVocalFloor: Float
    /// 距離による減衰の鋭さ。
    let focusSharpness: Float

    init(offFocusVocalFloor: Float = 0.15, focusSharpness: Float = 1.8) {
        self.offFocusVocalFloor = min(max(offFocusVocalFloor, 0), 1)
        self.focusSharpness = max(focusSharpness, 0.2)
    }

    /// 正規化したカーソル位置（`0...1` × `0...1`）と，正規化したタイルの枠（並びは `players` と同じ）から，
    /// 全タイルの定位・音量・声の倍率を求める。
    func computeMix(normalizedCursor: CGPoint, tileFrames: [CGRect]) -> [GridTileAudioMix] {
        guard !tileFrames.isEmpty else { return [] }

        let cx = Float(min(max(normalizedCursor.x, 0), 1))
        let cy = Float(min(max(normalizedCursor.y, 0), 1))
        let cursor = CGPoint(x: CGFloat(cx), y: CGFloat(cy))

        let distances: [Float] = tileFrames.map { frame in
            hypot(Float(frame.midX) - cx, Float(frame.midY) - cy)
        }
        let containing = tileFrames.firstIndex { $0.contains(cursor) }
        let nearest = distances.indices.min { distances[$0] < distances[$1] } ?? 0
        let focusedIndex = containing ?? nearest

        return tileFrames.indices.map { index in
            let dist = distances[index]
            let dx = Float(tileFrames[index].midX) - cx
            let falloff = exp(-dist * focusSharpness * 2.5)
            let isFocused = (index == focusedIndex)
            let masterGain: Float = isFocused ? 1.0 : min(max(0.25 + 0.75 * falloff, 0.15), 1.0)
            let vocalGain: Float = isFocused ? 1.0 : max(offFocusVocalFloor, falloff * 0.75)
            // 画面の半分ぶん右にあれば完全に右から鳴らす。フォーカス中のタイルは中央寄りに置く。
            let pan = min(max(dx * 2, -1), 1)
            return GridTileAudioMix(
                tileIndex: index,
                pan: isFocused ? pan * 0.5 : pan,
                masterGain: masterGain,
                vocalGain: vocalGain,
                isFocused: isFocused
            )
        }
    }
}
