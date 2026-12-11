// ArkServer/Features/Library/Models/MediaGridMetricsPolicy.swift

import CoreGraphics
import Foundation

/// ライブラリ 3 系統グリッド画面の列数・セル幅・サムネサイズ計算の共通ポリシー (#110)。
nonisolated struct MediaGridMetricsPolicy: Equatable, Sendable {
    let minColumns: Int
    let maxColumns: Int
    let horizontalPadding: CGFloat
    let spacing: CGFloat

    init(
        minColumns: Int = 2,
        maxColumns: Int = 12,
        horizontalPadding: CGFloat = 24,
        spacing: CGFloat = 12
    ) {
        self.minColumns = max(1, minColumns)
        self.maxColumns = max(self.minColumns, maxColumns)
        self.horizontalPadding = max(0, horizontalPadding)
        self.spacing = max(0, spacing)
    }

    func clampedColumnCount(_ requested: Double) -> Int {
        guard requested.isFinite else { return minColumns }
        return min(max(Int(requested.rounded()), minColumns), maxColumns)
    }

    func itemWidth(containerWidth: CGFloat, requestedColumns: Double) -> CGFloat {
        let cols = clampedColumnCount(requestedColumns)
        let available = max(0, containerWidth - horizontalPadding * 2 - spacing * CGFloat(cols - 1))
        return max(40, available / CGFloat(cols))
    }
}
