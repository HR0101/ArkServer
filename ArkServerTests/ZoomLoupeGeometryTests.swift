// ArkServerTests/ZoomLoupeGeometryTests.swift

import CoreGraphics
import Foundation
import ImageIO
import Testing
@testable import ArkServer

@MainActor
struct ZoomLoupeGeometryTests {
    private func isClose(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 0.001) -> Bool {
        abs(a.minX - b.minX) < tolerance && abs(a.minY - b.minY) < tolerance
            && abs(a.width - b.width) < tolerance && abs(a.height - b.height) < tolerance
    }

    @Test func videoRectLetterboxesWhenFittingAndOverflowsWhenFilling() {
        let video = CGSize(width: 1920, height: 1080)
        let container = CGSize(width: 1000, height: 1000)

        let fit = ZoomLoupeGeometry.videoRect(videoSize: video, containerSize: container, fillsContainer: false)
        #expect(isClose(fit, CGRect(x: 0, y: 218.75, width: 1000, height: 562.5)))

        let fill = ZoomLoupeGeometry.videoRect(videoSize: video, containerSize: container, fillsContainer: true)
        #expect(abs(fill.height - 1000) < 0.001)
        #expect(fill.minX < 0)
        #expect(abs(fill.midX - 500) < 0.001)
    }

    @Test func visibleContentRectMatchesTheRangeTheUserZoomedInto() {
        let container = CGSize(width: 800, height: 400)
        var zoom = MarqueeZoomState()
        // 縦横比が画面と同じ範囲を囲むと、見える範囲はその範囲そのものになる。
        let selected = CGRect(x: 100, y: 50, width: 200, height: 100)
        zoom.zoom(into: selected, containerSize: container)

        let visible = ZoomLoupeGeometry.visibleContentRect(zoom: zoom, containerSize: container)
        #expect(isClose(visible, selected))

        // ズーム後の表示座標で囲んだ範囲は、ズーム前の座標へ戻せる。
        let displayRect = CGRect(x: 0, y: 0, width: 400, height: 200)
        let content = ZoomLoupeGeometry.contentRect(fromDisplayRect: displayRect, zoom: zoom)
        #expect(isClose(content, CGRect(x: 100, y: 50, width: 100, height: 50)))
    }

    @Test func zoomStateShowingRectRoundTripsThroughVisibleContentRect() {
        let container = CGSize(width: 1280, height: 720)
        let target = CGRect(x: 300, y: 200, width: 320, height: 180)
        let zoom = ZoomLoupeGeometry.zoomState(showing: target, containerSize: container)
        #expect(zoom.isZoomed)
        #expect(isClose(ZoomLoupeGeometry.visibleContentRect(zoom: zoom, containerSize: container), target))
    }

    @Test func normalizedVideoRectClipsToTheVideoAndRoundTrips() {
        let videoRect = CGRect(x: 0, y: 100, width: 1000, height: 500)

        let inside = CGRect(x: 250, y: 225, width: 500, height: 250)
        let normalized = ZoomLoupeGeometry.normalizedVideoRect(contentRect: inside, videoRect: videoRect)
        #expect(normalized.map { isClose($0, CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)) } == true)
        if let normalized {
            let back = ZoomLoupeGeometry.contentRect(normalizedVideoRect: normalized, videoRect: videoRect)
            #expect(isClose(back, inside))
        }

        // 上の黒帯にはみ出した分は切り詰める。
        let overlapping = CGRect(x: 0, y: 0, width: 500, height: 350)
        let clipped = ZoomLoupeGeometry.normalizedVideoRect(contentRect: overlapping, videoRect: videoRect)
        #expect(clipped.map { isClose($0, CGRect(x: 0, y: 0, width: 0.5, height: 0.5)) } == true)

        // 黒帯だけを囲んだときは変換できない。
        let letterboxOnly = CGRect(x: 0, y: 0, width: 300, height: 80)
        #expect(ZoomLoupeGeometry.normalizedVideoRect(contentRect: letterboxOnly, videoRect: videoRect) == nil)
    }

    @Test func verticalFlipBetweenTopLeftAndVisionCoordinatesIsItsOwnInverse() {
        let topLeft = CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.4)
        let vision = ZoomLoupeGeometry.flippedVertically(topLeft)
        #expect(isClose(vision, CGRect(x: 0.1, y: 0.4, width: 0.3, height: 0.4)))
        #expect(isClose(ZoomLoupeGeometry.flippedVertically(vision), topLeft))
    }

    @Test func recenteredKeepsSizeAndMovesCenter() {
        let rect = CGRect(x: 0, y: 0, width: 200, height: 100)
        let moved = ZoomLoupeGeometry.recentered(rect, at: CGPoint(x: 500, y: 300))
        #expect(isClose(moved, CGRect(x: 400, y: 250, width: 200, height: 100)))
    }

    @Test func orientationFollowsTheVideoTrackRotation() {
        #expect(ZoomLoupeGeometry.orientation(for: .identity) == .up)
        #expect(ZoomLoupeGeometry.orientation(for: CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 1080, ty: 0)) == .right)
        #expect(ZoomLoupeGeometry.orientation(for: CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: 0, ty: 1920)) == .left)
        #expect(ZoomLoupeGeometry.orientation(for: CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: 1920, ty: 1080)) == .down)
    }

    @Test func loupeContentSizeKeepsTheCropAspectRatio() {
        let video = CGSize(width: 1920, height: 1080)
        // 映像の左半分・上半分 = 960x540（16:9）。
        let wide = ZoomLoupeGeometry.loupeContentSize(
            normalizedCrop: CGRect(x: 0, y: 0, width: 0.5, height: 0.5),
            videoSize: video
        )
        #expect(abs(wide.width - 360) < 0.001)
        #expect(abs(wide.height - 202.5) < 0.001)

        // 縦長の切り出し（192x540）。
        let tall = ZoomLoupeGeometry.loupeContentSize(
            normalizedCrop: CGRect(x: 0, y: 0, width: 0.1, height: 0.5),
            videoSize: video
        )
        #expect(abs(tall.height - 360) < 0.001)
        #expect(abs(tall.width - 128) < 0.001)
    }
}
