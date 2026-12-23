// ArkServerTests/ZoomLoupeTearOffTests.swift

import AppKit
import AVFoundation
import CoreGraphics
import Testing
@testable import ArkServer

/// 範囲ズーム中の「小窓」への切り出し（#142）。
/// 実機で「小窓」を押しても小窓が出なかったので，押してから小窓が出るまでの道筋を，
/// 切り出す範囲の計算 → 小窓の位置 → 小窓のウィンドウ作成の順に確かめる。
@MainActor
struct ZoomLoupeTearOffTests {
    private let container = CGSize(width: 1280, height: 720)

    /// 再生画面の中央を 2 倍に拡大した状態（見えている範囲はコンテンツ座標で (320, 180, 640, 360)）。
    private func centerZoomedTwice() -> MarqueeZoomState {
        var zoom = MarqueeZoomState()
        zoom.zoom(into: CGRect(x: 320, y: 180, width: 640, height: 360), containerSize: container)
        return zoom
    }

    private func expectClose(_ rect: CGRect?, _ expected: CGRect, sourceLocation: SourceLocation = #_sourceLocation) {
        guard let rect else {
            Issue.record("切り出す範囲が nil になった", sourceLocation: sourceLocation)
            return
        }
        let tolerance: CGFloat = 0.0001
        #expect(abs(rect.minX - expected.minX) < tolerance, sourceLocation: sourceLocation)
        #expect(abs(rect.minY - expected.minY) < tolerance, sourceLocation: sourceLocation)
        #expect(abs(rect.width - expected.width) < tolerance, sourceLocation: sourceLocation)
        #expect(abs(rect.height - expected.height) < tolerance, sourceLocation: sourceLocation)
    }

    // MARK: 切り出す範囲

    @Test("16:9 の動画を 2 倍に拡大すると，表示の仕方によらず映像の中央 1/2 を切り出す")
    func cropOfWidescreenVideoIsTheCenterHalf() {
        let zoom = centerZoomedTwice()
        #expect(zoom.isZoomed)
        for fills in [false, true] {
            expectClose(
                ZoomLoupeGeometry.loupeCropRect(
                    zoom: zoom,
                    containerSize: container,
                    videoSize: CGSize(width: 1920, height: 1080),
                    fillsContainer: fills
                ),
                CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5)
            )
        }
    }

    @Test("4:3 の動画：全体が収まる表示（左右に黒帯）と，画面を埋める表示（上下がはみ出す）で範囲が変わる")
    func cropOfFourByThreeVideoFollowsTheFillMode() {
        let zoom = centerZoomedTwice()
        let video = CGSize(width: 1440, height: 1080)
        // 収まる表示：映像は (160, 0, 960, 720)。
        expectClose(
            ZoomLoupeGeometry.loupeCropRect(zoom: zoom, containerSize: container, videoSize: video, fillsContainer: false),
            CGRect(x: 160.0 / 960.0, y: 0.25, width: 640.0 / 960.0, height: 0.5)
        )
        // 埋める表示：映像は (0, -120, 1280, 960)。
        expectClose(
            ZoomLoupeGeometry.loupeCropRect(zoom: zoom, containerSize: container, videoSize: video, fillsContainer: true),
            CGRect(x: 0.25, y: 300.0 / 960.0, width: 0.5, height: 360.0 / 960.0)
        )
    }

    @Test("縦長の動画でも，見えている映像の部分だけを切り出す")
    func cropOfPortraitVideoIsClippedToTheVideo() {
        let zoom = centerZoomedTwice()
        // 収まる表示：映像は (437.5, 0, 405, 720)。見えている範囲の左右は黒帯なので，映像の幅いっぱいになる。
        expectClose(
            ZoomLoupeGeometry.loupeCropRect(
                zoom: zoom,
                containerSize: container,
                videoSize: CGSize(width: 1080, height: 1920),
                fillsContainer: false
            ),
            CGRect(x: 0, y: 0.25, width: 1, height: 0.5)
        )
    }

    @Test("映像の大きさがまだ分からない・黒帯だけを見ているときは，切り出さない")
    func cropIsNilWithoutVideoOrOutsideTheVideo() {
        #expect(ZoomLoupeGeometry.loupeCropRect(
            zoom: centerZoomedTwice(), containerSize: container, videoSize: .zero, fillsContainer: false
        ) == nil)

        // 4:3 を収まる表示にして，左の黒帯（x < 160）だけを拡大する。
        var zoom = MarqueeZoomState()
        zoom.zoom(into: CGRect(x: 10, y: 300, width: 80, height: 60), containerSize: container)
        #expect(ZoomLoupeGeometry.loupeCropRect(
            zoom: zoom, containerSize: container, videoSize: CGSize(width: 1440, height: 1080), fillsContainer: false
        ) == nil)
    }

    // MARK: 小窓の位置

    private let visibleFrame = CGRect(x: 0, y: 25, width: 1440, height: 850)
    private let loupeSize = CGSize(width: 360, height: 203)

    @Test("クリックで出すときは，再生画面の右上寄りに，開いている数だけずらして置く")
    func originNearTheWindowCascades() {
        let window = CGRect(x: 100, y: 100, width: 1280, height: 720)
        let first = ZoomLoupeGeometry.loupePanelOrigin(
            size: loupeSize, screenPoint: nil, anchorWindowFrame: window, visibleFrame: visibleFrame, cascadeIndex: 0
        )
        #expect(first == CGPoint(x: 1380 - 360 - 24, y: 820 - 203 - 64))
        let third = ZoomLoupeGeometry.loupePanelOrigin(
            size: loupeSize, screenPoint: nil, anchorWindowFrame: window, visibleFrame: visibleFrame, cascadeIndex: 2
        )
        #expect(third == CGPoint(x: first.x - 48, y: first.y - 48))
    }

    @Test("ドラッグして画面の端で離しても，小窓は画面の中に収める")
    func originFromADropIsClampedIntoTheScreen() {
        let origin = ZoomLoupeGeometry.loupePanelOrigin(
            size: loupeSize,
            screenPoint: CGPoint(x: 1430, y: 870),
            anchorWindowFrame: nil,
            visibleFrame: visibleFrame,
            cascadeIndex: 0
        )
        #expect(origin == CGPoint(x: 1440 - 360, y: 875 - 203))

        // 左の別の画面（原点が負）で離したとき。
        let left = CGRect(x: -1920, y: 0, width: 1920, height: 1080)
        let onLeft = ZoomLoupeGeometry.loupePanelOrigin(
            size: loupeSize, screenPoint: CGPoint(x: -100, y: 500), anchorWindowFrame: nil, visibleFrame: left, cascadeIndex: 0
        )
        #expect(left.contains(CGRect(origin: onLeft, size: loupeSize)))
    }

    @Test("再生画面が分からなければ画面の中央に．画面より大きくても左端と上端は見せる")
    func originFallsBackToTheCenterAndKeepsTheTitlebarVisible() {
        let centered = ZoomLoupeGeometry.loupePanelOrigin(
            size: loupeSize, screenPoint: nil, anchorWindowFrame: nil, visibleFrame: visibleFrame, cascadeIndex: 0
        )
        #expect(centered == CGPoint(x: 720 - 180, y: 450 - 101.5))

        let huge = ZoomLoupeGeometry.loupePanelOrigin(
            size: CGSize(width: 2000, height: 1000), screenPoint: nil, anchorWindowFrame: nil,
            visibleFrame: visibleFrame, cascadeIndex: 0
        )
        #expect(huge.x == visibleFrame.minX)
        #expect(huge.y + 1000 == visibleFrame.maxY)
    }

    // MARK: 小窓のウィンドウ

    @Test(
        "tearOff で浮遊する小窓が画面の中に出て，closeAll で閉じる",
        .disabled(if: isRunningOnCIOrInVirtualMachine(), "画面のない仮想環境(CI)では，ウィンドウを画面に出せないことがある")
    )
    func tearOffShowsAFloatingPanelOnScreen() throws {
        let controller = TearOffLoupePanelController()
        let player = AVPlayer()
        let id = controller.tearOff(
            videoID: UUID(),
            normalizedCropRect: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5),
            player: player,
            screenPoint: nil,
            nearWindow: nil
        )
        defer { controller.closeAll() }

        #expect(controller.registry.spec(id: id) != nil)
        let panel = try #require(controller.openPanels.first)
        #expect(controller.openPanels.count == 1)
        #expect(panel.isVisible, "orderFrontRegardless で画面に出ている")
        #expect(panel.level == .floating)
        if let screen = NSScreen.main {
            #expect(screen.visibleFrame.contains(panel.frame), "小窓は画面の見える範囲の中に出る")
        }

        controller.closeAll()
        #expect(controller.openPanels.isEmpty)
        #expect(controller.registry.activeLoupes.isEmpty)
        #expect(!panel.isVisible)
    }
}
