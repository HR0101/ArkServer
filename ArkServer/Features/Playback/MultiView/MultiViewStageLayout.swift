// ArkServer/Features/Playback/MultiView/MultiViewStageLayout.swift

import CoreGraphics
import Foundation

/// 同時再生のタイルの枠を，画面全体を `0...1` × `0...1` とした座標で求める（#150 #151）。
///
/// 空間フォーカスはこの枠でカーソルとタイルの位置関係を測り，オートディレクターはこの枠どおりにタイルを並べる。
nonisolated enum MultiViewStageLayout {
    /// オートディレクターで大きく映すときの，下の小さなタイルの帯の高さ。
    static let filmstripHeight: CGFloat = 0.2
    /// 下の帯の 1 枚の幅の上限（枚数が少ないとき横に間延びしないように）。
    static let filmstripMaxTileWidth: CGFloat = 0.25

    /// いつものグリッド（`MultiPlayerLayout.rows` の並び）。行の高さは等分，行の中の幅も等分。
    static func gridFrames(rows: [[Int]], count: Int) -> [CGRect] {
        var frames = [CGRect](repeating: .zero, count: max(count, 0))
        guard !rows.isEmpty else { return frames }
        let rowHeight = 1 / CGFloat(rows.count)
        for (rowIndex, row) in rows.enumerated() where !row.isEmpty {
            let width = 1 / CGFloat(row.count)
            for (column, index) in row.enumerated() where frames.indices.contains(index) {
                frames[index] = CGRect(
                    x: CGFloat(column) * width,
                    y: CGFloat(rowIndex) * rowHeight,
                    width: width,
                    height: rowHeight
                )
            }
        }
        return frames
    }

    /// オートディレクターの並び。話している 1 人（同時に話していれば 2 人を左右に）を上に大きく，
    /// 残りを下の帯に小さく並べる。
    static func directedFrames(count: Int, layout: AutoDirectorLayout) -> [CGRect] {
        guard count > 0 else { return [] }
        let featured = layout.featuredIndices.filter { (0..<count).contains($0) }
        guard !featured.isEmpty else {
            // 範囲外の番号しか無いとき（ふつうは起きない）は横一列に並べる。
            return gridFrames(rows: [Array(0..<count)], count: count)
        }
        let others = (0..<count).filter { !featured.contains($0) }
        let mainHeight: CGFloat = others.isEmpty ? 1 : 1 - filmstripHeight

        var frames = [CGRect](repeating: .zero, count: count)
        let featuredWidth = 1 / CGFloat(featured.count)
        for (column, index) in featured.enumerated() {
            frames[index] = CGRect(x: CGFloat(column) * featuredWidth, y: 0, width: featuredWidth, height: mainHeight)
        }

        if !others.isEmpty {
            let width = min(1 / CGFloat(others.count), filmstripMaxTileWidth)
            let leading = (1 - width * CGFloat(others.count)) / 2
            for (column, index) in others.enumerated() {
                frames[index] = CGRect(
                    x: leading + CGFloat(column) * width,
                    y: mainHeight,
                    width: width,
                    height: 1 - mainHeight
                )
            }
        }
        return frames
    }
}
