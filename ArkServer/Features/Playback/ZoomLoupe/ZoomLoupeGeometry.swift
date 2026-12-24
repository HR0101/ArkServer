// ArkServer/Features/Playback/ZoomLoupe/ZoomLoupeGeometry.swift

import CoreGraphics
import ImageIO

/// 範囲ズーム（`MarqueeZoomState`）・映像・Vision・ルーペ小窓の間で座標を行き来する計算 (#141, #142)。
///
/// 使う座標は 4 種類ある。
/// - 表示座標：再生画面の左上原点。ズーム後に見えている位置。
/// - コンテンツ座標：ズーム前（等倍）の再生画面の左上原点。`MarqueeZoomState` はこれを拡大・移動して見せている。
/// - 映像の正規化座標：映像の左上原点で 0...1。黒帯（レターボックス）は含まない。
/// - Vision の正規化座標：映像の左下原点で 0...1。`MagneticFocusTracker` はこれでやり取りする。
enum ZoomLoupeGeometry {

    /// 再生画面の中で映像が描かれている範囲（コンテンツ座標）。
    /// `fillsContainer` が true なら画面を埋める表示（はみ出した分は見えない）、false なら全体が収まる表示。
    static func videoRect(videoSize: CGSize, containerSize: CGSize, fillsContainer: Bool) -> CGRect {
        guard videoSize.width > 0, videoSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else {
            return CGRect(origin: .zero, size: containerSize)
        }
        let scaleX = containerSize.width / videoSize.width
        let scaleY = containerSize.height / videoSize.height
        let scale = fillsContainer ? max(scaleX, scaleY) : min(scaleX, scaleY)
        let width = videoSize.width * scale
        let height = videoSize.height * scale
        return CGRect(
            x: (containerSize.width - width) / 2,
            y: (containerSize.height - height) / 2,
            width: width,
            height: height
        )
    }

    /// いま画面に見えている範囲（コンテンツ座標）。
    static func visibleContentRect(zoom: MarqueeZoomState, containerSize: CGSize) -> CGRect {
        contentRect(fromDisplayRect: CGRect(origin: .zero, size: containerSize), zoom: zoom)
    }

    /// 表示座標の矩形（マウスで囲んだ範囲など）を、コンテンツ座標へ戻す。
    static func contentRect(fromDisplayRect rect: CGRect, zoom: MarqueeZoomState) -> CGRect {
        let scaleX = max(zoom.scaleX, 0.0001)
        let scaleY = max(zoom.scaleY, 0.0001)
        return CGRect(
            x: (rect.minX - zoom.offset.width) / scaleX,
            y: (rect.minY - zoom.offset.height) / scaleY,
            width: rect.width / scaleX,
            height: rect.height / scaleY
        )
    }

    /// コンテンツ座標の矩形を、映像の正規化座標へ変換する。映像からはみ出した分は切り詰める。
    /// 映像と重ならない（黒帯だけを囲んだ）ときは nil。
    static func normalizedVideoRect(contentRect: CGRect, videoRect: CGRect) -> CGRect? {
        guard videoRect.width > 0, videoRect.height > 0 else { return nil }
        let clipped = contentRect.intersection(videoRect)
        guard !clipped.isNull, clipped.width >= 1, clipped.height >= 1 else { return nil }
        return CGRect(
            x: (clipped.minX - videoRect.minX) / videoRect.width,
            y: (clipped.minY - videoRect.minY) / videoRect.height,
            width: clipped.width / videoRect.width,
            height: clipped.height / videoRect.height
        )
    }

    /// 映像の正規化座標の矩形を、コンテンツ座標へ戻す。
    static func contentRect(normalizedVideoRect rect: CGRect, videoRect: CGRect) -> CGRect {
        CGRect(
            x: videoRect.minX + rect.minX * videoRect.width,
            y: videoRect.minY + rect.minY * videoRect.height,
            width: rect.width * videoRect.width,
            height: rect.height * videoRect.height
        )
    }

    /// 左上原点と左下原点（Vision）の正規化座標を入れ替える。2 回かけると元に戻る。
    static func flippedVertically(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: 1 - rect.maxY, width: rect.width, height: rect.height)
    }

    /// 大きさを保ったまま、中心だけを `center` へ移した矩形。
    static func recentered(_ rect: CGRect, at center: CGPoint) -> CGRect {
        CGRect(
            x: center.x - rect.width / 2,
            y: center.y - rect.height / 2,
            width: rect.width,
            height: rect.height
        )
    }

    /// コンテンツ座標の範囲を画面いっぱいに映すズーム状態（等倍から計算し直す）。
    static func zoomState(showing contentRect: CGRect, containerSize: CGSize) -> MarqueeZoomState {
        var state = MarqueeZoomState()
        state.zoom(into: contentRect, containerSize: containerSize)
        return state
    }

    /// 動画トラックの `preferredTransform` から、Vision へ渡す画像の向きを決める。
    /// `AVPlayerItemVideoOutput` が返す画素は回転を直す前の並びなので、縦撮りの動画ではこれが要る。
    static func orientation(for transform: CGAffineTransform) -> CGImagePropertyOrientation {
        switch (transform.a, transform.b, transform.c, transform.d) {
        case (0, 1, -1, 0): return .right
        case (0, -1, 1, 0): return .left
        case (-1, 0, 0, -1): return .down
        default: return .up
        }
    }

    /// 「小窓」で切り出す範囲（映像の正規化座標、左上原点）。いま画面に見えている範囲のうち映像の部分。
    /// 映像の大きさがまだ分からない・映像と重ならない（黒帯だけを見ている）ときは nil。
    static func loupeCropRect(
        zoom: MarqueeZoomState,
        containerSize: CGSize,
        videoSize: CGSize,
        fillsContainer: Bool
    ) -> CGRect? {
        guard videoSize.width > 0, videoSize.height > 0,
              containerSize.width > 0, containerSize.height > 0 else { return nil }
        let visible = visibleContentRect(zoom: zoom, containerSize: containerSize)
        let videoRect = videoRect(videoSize: videoSize, containerSize: containerSize, fillsContainer: fillsContainer)
        return normalizedVideoRect(contentRect: visible, videoRect: videoRect)
    }

    /// 小窓を出す位置（スクリーン座標、左下原点のウィンドウの原点）。
    /// - `screenPoint` があればそこを中心に（ドラッグして離した場所）、
    /// - なければ `anchorWindowFrame`（再生画面のウィンドウ）の右上寄りに、開いている数だけずらして、
    /// - どちらもなければ `visibleFrame` の中央に置く。
    /// どの場合も `visibleFrame` の中へ収める。収まらない大きさなら、左端とタイトルバー側（上端）を優先して見せる。
    static func loupePanelOrigin(
        size: CGSize,
        screenPoint: CGPoint?,
        anchorWindowFrame: CGRect?,
        visibleFrame: CGRect,
        cascadeIndex: Int
    ) -> CGPoint {
        var origin: CGPoint
        if let screenPoint {
            origin = CGPoint(x: screenPoint.x - size.width / 2, y: screenPoint.y - size.height / 2)
        } else if let frame = anchorWindowFrame {
            // 開いている小窓の数だけずらして、重なって見失わないようにする。
            let cascade = CGFloat(max(cascadeIndex, 0)) * 24
            origin = CGPoint(
                x: frame.maxX - size.width - 24 - cascade,
                y: frame.maxY - size.height - 64 - cascade
            )
        } else {
            origin = CGPoint(x: visibleFrame.midX - size.width / 2, y: visibleFrame.midY - size.height / 2)
        }
        origin.x = max(min(origin.x, visibleFrame.maxX - size.width), visibleFrame.minX)
        origin.y = min(max(origin.y, visibleFrame.minY), visibleFrame.maxY - size.height)
        return origin
    }

    /// 切り出した範囲を、縦横比を保ったまま小窓に映すときの大きさ。長い辺を `longSide` にそろえる。
    static func loupeContentSize(normalizedCrop: CGRect, videoSize: CGSize, longSide: CGFloat = 360) -> CGSize {
        let width = max(normalizedCrop.width * videoSize.width, 1)
        let height = max(normalizedCrop.height * videoSize.height, 1)
        if width >= height {
            return CGSize(width: longSide, height: max(longSide * height / width, 80))
        }
        return CGSize(width: max(longSide * width / height, 80), height: longSide)
    }
}
