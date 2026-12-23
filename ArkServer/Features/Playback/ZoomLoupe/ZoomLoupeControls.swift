// ArkServer/Features/Playback/ZoomLoupe/ZoomLoupeControls.swift

import AppKit
import AVFoundation
import SwiftUI

/// 範囲ズーム中に再生画面の右上へ出す操作 (#141, #142)。
///
/// - 「追尾」：囲んだ被写体を Vision で追い続け、ズームの中心を被写体に合わせて動かす（#141）。
///   見失ったら追尾だけをやめ、ズームはその場に止める。クリックでズームを戻すと追尾も終わる。
/// - 「小窓」：いま見えている範囲を、本体と同期して再生する浮遊小窓として切り出す（#142）。
///   クリックで本体の右上寄りに、ドラッグして離すとその場所に出る。小窓では A-B 区間のループもできる。
///
/// ズームしていない間も置いたままにする（状態を持っているので、出し入れすると追尾や小窓が切れる）。
/// 何も描かない部分はクリックを奪わないので、範囲ズームのドラッグの邪魔はしない。
struct ZoomLoupeControls: View {
    @Binding var zoom: MarqueeZoomState
    /// 最後にマウスで囲んだ範囲（コンテンツ座標）。追尾する被写体の枠に使う。
    let selection: CGRect?
    let containerSize: CGSize
    let player: AVPlayer?
    /// 映像を画面いっぱいに広げる表示か（`AVLayerVideoGravity.resizeAspectFill`）。
    let fillsContainer: Bool
    let videoID: UUID

    @State private var focus = MagneticFocusSession()
    @State private var loupes = TearOffLoupePanelController()
    /// 追尾を始めたときの倍率。追尾中はこの倍率のまま中心だけを動かす。
    @State private var trackingScale: CGFloat = 1
    /// 追尾を始めたときの映像の大きさ（向きを直した後）。
    @State private var trackingVideoSize: CGSize = .zero
    @State private var isDraggingLoupeHandle = false
    /// 「小窓」をドラッグして離した時刻。離したときのクリックで小窓が二重に出ないようにする。
    @State private var lastLoupeDragEnd = Date.distantPast

    private let toolbarTopPadding: CGFloat = PlayerCornerControls.titlebarClearance + 60

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            if zoom.isZoomed || focus.isTracking {
                toolbar
                    .transition(.opacity)
            }
            if focus.phase == .lost {
                notice("被写体を見失ったので、追尾をやめてこの位置で止めました")
                    .task {
                        try? await Task.sleep(for: .seconds(3))
                        focus.dismissLostNotice()
                    }
            } else if isDraggingLoupeHandle {
                notice("離した場所に小窓を出します")
            }
        }
        .padding(.top, toolbarTopPadding)
        .padding(.trailing, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        .onChange(of: focus.trackedVisionRect) { _, rect in
            followTrackedSubject(rect)
        }
        .onChange(of: zoom.isZoomed) { _, isZoomed in
            if !isZoomed { focus.stop() }
        }
        .onChange(of: selection) { _, _ in
            // 囲み直したら、新しい範囲の静止ズームから始め直す。
            focus.stop()
        }
        .onChange(of: videoID) { _, newID in
            focus.stop()
            loupes.closeMirrors(notShowing: newID)
        }
        .onDisappear {
            focus.stop()
            loupes.closeAll()
        }
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            Button {
                if focus.isTracking {
                    focus.stop()
                } else {
                    startTracking()
                }
            } label: {
                Label(focus.isTracking ? "追尾中" : "追尾", systemImage: "scope")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(
                        Capsule().fill(focus.isTracking ? Color.accentColor.opacity(0.85) : Color.black.opacity(0.6))
                    )
            }
            .buttonStyle(.plain)
            .help(focus.isTracking ? "追尾をやめる（ズームはこの位置に残る）" : "囲んだ被写体を自動で追いかけてズームし続ける")

            // 「追尾」と同じく本物の Button にする。以前は Label に onTapGesture と DragGesture を重ねていたが，
            // クリックでも読み上げ（アクセシビリティ）の「押す」でも小窓が出なかった（#142）。
            // Button ならクリックと AXPress を AppKit 側で確実に受け，ドラッグは simultaneousGesture で並べて拾う。
            Button {
                // ドラッグして離したときは，onEnded が離した場所に出すので，ここでは二重に出さない。
                guard !isDraggingLoupeHandle,
                      Date().timeIntervalSince(lastLoupeDragEnd) > 0.3 else { return }
                tearOffLoupe(at: nil)
            } label: {
                Label("小窓", systemImage: "macwindow.badge.plus")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .background(Capsule().fill(Color.black.opacity(0.6)))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .simultaneousGesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { _ in isDraggingLoupeHandle = true }
                    .onEnded { _ in
                        isDraggingLoupeHandle = false
                        lastLoupeDragEnd = Date()
                        tearOffLoupe(at: NSEvent.mouseLocation)
                    }
            )
            .help("見えている範囲を浮遊する小窓に切り出す（ドラッグして離した場所に出す）")
        }
        .foregroundStyle(.white)
    }

    private func notice(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(height: 28)
            .background(Capsule().fill(Color.black.opacity(0.6)))
            .allowsHitTesting(false)
    }

    private var currentVideoSize: CGSize {
        player?.currentItem?.presentationSize ?? .zero
    }

    private func startTracking() {
        guard let player, zoom.isZoomed else { return }
        let videoSize = currentVideoSize
        guard videoSize.width > 0, videoSize.height > 0 else { return }
        let visible = ZoomLoupeGeometry.visibleContentRect(zoom: zoom, containerSize: containerSize)
        // 囲んだ範囲が今も見えていればそれを被写体に、なければ見えている範囲全体を使う。
        let subject = selection.flatMap { rect -> CGRect? in
            rect.intersects(visible) ? rect.intersection(visible) : nil
        } ?? visible
        let videoRect = ZoomLoupeGeometry.videoRect(
            videoSize: videoSize,
            containerSize: containerSize,
            fillsContainer: fillsContainer
        )
        guard let normalized = ZoomLoupeGeometry.normalizedVideoRect(contentRect: subject, videoRect: videoRect) else {
            return
        }
        trackingScale = zoom.scaleX
        trackingVideoSize = videoSize
        focus.start(player: player, subjectVisionRect: ZoomLoupeGeometry.flippedVertically(normalized))
    }

    /// 追尾結果に合わせて、倍率はそのままにズームの中心を被写体へ寄せる。
    /// 推論は約 18fps なので、間はばねのアニメーションでつないで滑らかに見せる。
    private func followTrackedSubject(_ visionRect: CGRect?) {
        guard let visionRect, focus.isTracking,
              containerSize.width > 0, containerSize.height > 0, trackingScale > 1 else { return }
        let videoRect = ZoomLoupeGeometry.videoRect(
            videoSize: trackingVideoSize,
            containerSize: containerSize,
            fillsContainer: fillsContainer
        )
        let subject = ZoomLoupeGeometry.contentRect(
            normalizedVideoRect: ZoomLoupeGeometry.flippedVertically(visionRect),
            videoRect: videoRect
        )
        let viewport = CGRect(
            x: 0,
            y: 0,
            width: containerSize.width / trackingScale,
            height: containerSize.height / trackingScale
        )
        let target = ZoomLoupeGeometry.recentered(viewport, at: CGPoint(x: subject.midX, y: subject.midY))
        let next = ZoomLoupeGeometry.zoomState(showing: target, containerSize: containerSize)
        guard next.isZoomed else { return }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) {
            zoom = next
        }
    }

    private func tearOffLoupe(at screenPoint: CGPoint?) {
        guard let player,
              let crop = ZoomLoupeGeometry.loupeCropRect(
                zoom: zoom,
                containerSize: containerSize,
                videoSize: currentVideoSize,
                fillsContainer: fillsContainer
              ) else { return }
        loupes.tearOff(
            videoID: videoID,
            normalizedCropRect: crop,
            player: player,
            screenPoint: screenPoint,
            // キーウィンドウが無い（アプリが前面にない）ときも，再生画面の近くに出す。
            nearWindow: NSApp.keyWindow ?? NSApp.mainWindow
        )
    }
}
