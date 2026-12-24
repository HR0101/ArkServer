// ArkServer/Features/Playback/ZoomLoupe/TearOffLoupeCoordinator.swift

import AppKit
import AVFoundation
import Foundation
import Observation
import SwiftUI

/// ティアオフ・ルーペ PiP の再生モード (#142)。
nonisolated enum TearOffLoupeMode: Equatable, Sendable {
    /// 同一 `AVPlayer` に `AVPlayerLayer` をもう 1 枚貼り、追加デコーダ消費ゼロでメイン画面と完全同期再生する。
    case synchronizedMirror
    /// 指定 A-B 区間をミュートで独立ループ再生する（同時起動上限あり）。
    case independentABLoop(startSeconds: Double, endSeconds: Double)

    var isIndependentLoop: Bool {
        if case .independentABLoop = self { return true }
        return false
    }
}

/// 引き剥がした浮遊ルーペウィンドウの仕様。
nonisolated struct TearOffLoupeSpec: Identifiable, Equatable, Sendable {
    let id: UUID
    let sourceVideoID: UUID
    /// 切り出す範囲（映像の正規化座標、左上原点）。
    let normalizedCropRect: CGRect
    var mode: TearOffLoupeMode
    let isMuted: Bool

    init(
        id: UUID = UUID(),
        sourceVideoID: UUID,
        normalizedCropRect: CGRect,
        mode: TearOffLoupeMode = .synchronizedMirror,
        isMuted: Bool = true
    ) {
        self.id = id
        self.sourceVideoID = sourceVideoID
        self.normalizedCropRect = MagneticFocusTracker.clampNormalizedRect(normalizedCropRect)
        self.mode = mode
        self.isMuted = isMuted
    }
}

/// 開いているルーペと、独立 A-B ループの同時起動数（1〜2 個）を管理する純粋ロジック (#142)。
///
/// 上限を超えて独立ループを始めると、いちばん古い独立ループを同期モードへ戻す
/// （小窓は閉じない。独立ループは自前のデコーダを使うので、数を抑えないと再生が重くなる）。
nonisolated struct TearOffLoupeRegistry: Equatable, Sendable {
    let maxIndependentLoops: Int
    private(set) var activeLoupes: [TearOffLoupeSpec] = []

    init(maxIndependentLoops: Int = 2) {
        self.maxIndependentLoops = max(1, maxIndependentLoops)
    }

    /// 新しいルーペを追加する。同期モードへ戻したルーペの ID を返す。
    @discardableResult
    mutating func openLoupe(_ spec: TearOffLoupeSpec) -> [UUID] {
        activeLoupes.append(spec)
        guard spec.mode.isIndependentLoop else { return [] }
        return demoteOldestLoops(keeping: spec.id)
    }

    /// ルーペのモードを切り替える。同期モードへ戻したほかのルーペの ID を返す。
    @discardableResult
    mutating func setMode(_ mode: TearOffLoupeMode, for id: UUID) -> [UUID] {
        guard let index = activeLoupes.firstIndex(where: { $0.id == id }) else { return [] }
        // 先頭（古い順）から戻すので、切り替えたルーペは末尾へ回して「いちばん新しい」扱いにする。
        var spec = activeLoupes.remove(at: index)
        spec.mode = mode
        activeLoupes.append(spec)
        guard mode.isIndependentLoop else { return [] }
        return demoteOldestLoops(keeping: id)
    }

    mutating func closeLoupe(id: UUID) {
        activeLoupes.removeAll { $0.id == id }
    }

    func spec(id: UUID) -> TearOffLoupeSpec? {
        activeLoupes.first { $0.id == id }
    }

    private mutating func demoteOldestLoops(keeping keptID: UUID) -> [UUID] {
        var demoted: [UUID] = []
        while activeLoupes.filter({ $0.mode.isIndependentLoop }).count > maxIndependentLoops,
              let index = activeLoupes.firstIndex(where: { $0.mode.isIndependentLoop && $0.id != keptID }) {
            activeLoupes[index].mode = .synchronizedMirror
            demoted.append(activeLoupes[index].id)
        }
        return demoted
    }
}

/// 1 枚のルーペ小窓の再生状態。同期モードはメインの `AVPlayer` をそのまま映し、
/// 独立 A-B ループは同じ素材から作った自前のプレイヤーで区間だけを繰り返す。
@MainActor
@Observable
final class TearOffLoupeWindowModel {
    let id: UUID
    let normalizedCropRect: CGRect
    private(set) var mode: TearOffLoupeMode = .synchronizedMirror
    /// これから A-B ループにする区間の端（メイン画面の再生位置から取る）。
    private(set) var pointA: Double?
    private(set) var pointB: Double?
    /// 独立ループの音。既定は消音（メイン画面の音と重ならないように）。
    var isMuted = true {
        didSet { loopPlayer?.isMuted = isMuted }
    }

    /// 小窓に映すプレイヤー。
    var displayedPlayer: AVPlayer? { loopPlayer ?? mainPlayer }

    @ObservationIgnored private weak var mainPlayer: AVPlayer?
    private var loopPlayer: AVQueuePlayer?
    @ObservationIgnored private var looper: AVPlayerLooper?

    /// 最短のループ区間（秒）。これより短いと細切れに繰り返して見づらい。
    static let minimumLoopSeconds: Double = 0.5

    init(id: UUID, normalizedCropRect: CGRect, mainPlayer: AVPlayer) {
        self.id = id
        self.normalizedCropRect = normalizedCropRect
        self.mainPlayer = mainPlayer
    }

    /// メイン画面のいまの再生位置を A 点にする。
    func markA() {
        pointA = mainPlayerSeconds()
        if let pointA, let pointB, pointB <= pointA { self.pointB = nil }
    }

    /// メイン画面のいまの再生位置を B 点にする。
    func markB() {
        pointB = mainPlayerSeconds()
        if let pointA, let pointB, pointB <= pointA { self.pointA = nil }
    }

    /// A・B 両方が決まっていて、区間が短すぎなければ、そのループ区間。
    var pendingLoopRange: (start: Double, end: Double)? {
        guard let pointA, let pointB, pointB - pointA >= Self.minimumLoopSeconds else { return nil }
        return (pointA, pointB)
    }

    /// コントローラから呼ぶ。モードに合わせてプレイヤーを作り直す。
    func apply(mode newMode: TearOffLoupeMode) {
        stopLoop()
        guard case let .independentABLoop(start, end) = newMode,
              let asset = mainPlayer?.currentItem?.asset else {
            mode = .synchronizedMirror
            return
        }
        mode = newMode
        let player = AVQueuePlayer()
        player.isMuted = isMuted
        let range = CMTimeRange(
            start: CMTime(seconds: start, preferredTimescale: 600),
            end: CMTime(seconds: end, preferredTimescale: 600)
        )
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(asset: asset), timeRange: range)
        loopPlayer = player
        player.play()
    }

    func tearDown() {
        stopLoop()
    }

    private func stopLoop() {
        looper?.disableLooping()
        looper = nil
        loopPlayer?.pause()
        loopPlayer = nil
    }

    private func mainPlayerSeconds() -> Double? {
        guard let seconds = mainPlayer?.currentTime().seconds, seconds.isFinite else { return nil }
        return max(seconds, 0)
    }
}

/// 枠なしの浮遊 `NSPanel` で切り抜き領域を表示するコントローラ (#142)。再生画面ごとに 1 つ持つ。
@MainActor
@Observable
final class TearOffLoupePanelController {
    private(set) var registry = TearOffLoupeRegistry(maxIndependentLoops: 2)
    @ObservationIgnored private var panels: [UUID: NSPanel] = [:]
    @ObservationIgnored private var models: [UUID: TearOffLoupeWindowModel] = [:]
    @ObservationIgnored private var closeObservers: [UUID: NSObjectProtocol] = [:]

    /// `normalizedCropRect`（映像の正規化座標、左上原点）を小窓として引き剥がす。
    /// `screenPoint` を渡すとその位置（スクリーン座標）を中心に、渡さなければ `nearWindow` の右上寄りに出す。
    /// 出した小窓の ID を返す。
    @discardableResult
    func tearOff(
        videoID: UUID,
        normalizedCropRect: CGRect,
        player: AVPlayer,
        screenPoint: CGPoint?,
        nearWindow: NSWindow?
    ) -> UUID {
        let spec = TearOffLoupeSpec(sourceVideoID: videoID, normalizedCropRect: normalizedCropRect)
        let model = TearOffLoupeWindowModel(
            id: spec.id,
            normalizedCropRect: spec.normalizedCropRect,
            mainPlayer: player
        )

        let videoSize = player.currentItem?.presentationSize ?? .zero
        let contentSize = ZoomLoupeGeometry.loupeContentSize(
            normalizedCrop: spec.normalizedCropRect,
            videoSize: videoSize.width > 0 && videoSize.height > 0 ? videoSize : CGSize(width: 16, height: 9)
        )
        let styleMask: NSWindow.StyleMask = [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel]
        // タイトルバー（透明にして隠している）の分だけウィンドウは中身より背が高いので，
        // 画面へ収めるときはウィンドウ全体の大きさで測る（中身の大きさで測ると上端が画面からはみ出す）。
        let frameSize = NSWindow.frameRect(
            forContentRect: CGRect(origin: .zero, size: contentSize),
            styleMask: styleMask
        ).size
        let origin = panelOrigin(for: frameSize, screenPoint: screenPoint, nearWindow: nearWindow)

        let panel = TearOffLoupePanel(
            contentRect: CGRect(origin: origin, size: contentSize),
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        // 枠なしに見せつつ、端をつまんでの大きさ変更は効くように、タイトルバーを透明にして隠す。
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(button)?.isHidden = true
        }
        panel.level = .floating
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = .black
        panel.hasShadow = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentAspectRatio = contentSize
        let id = spec.id
        panel.contentView = NSHostingView(rootView: TearOffLoupePanelView(
            model: model,
            onSetMode: { [weak self] mode in self?.setMode(mode, for: id) },
            onClose: { [weak self] in self?.close(id: id) }
        ))
        // ウィンドウ側から閉じられたとき（⌘W など）も後片付けする。
        closeObservers[id] = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.forget(id: id) }
        }

        registry.openLoupe(spec)
        models[id] = model
        panels[id] = panel
        panel.orderFrontRegardless()
        return id
    }

    func setMode(_ mode: TearOffLoupeMode, for id: UUID) {
        let demoted = registry.setMode(mode, for: id)
        models[id]?.apply(mode: mode)
        for demotedID in demoted {
            models[demotedID]?.apply(mode: .synchronizedMirror)
        }
    }

    func close(id: UUID) {
        let panel = panels[id]
        forget(id: id)
        panel?.close()
    }

    /// 動画が切り替わったとき。同期モードの小窓は新しい動画の同じ場所を映してしまうので閉じる。
    /// 独立ループは自前のプレイヤーで元の動画を流し続けているので残す。
    func closeMirrors(notShowing videoID: UUID) {
        for spec in registry.activeLoupes
        where spec.sourceVideoID != videoID && !spec.mode.isIndependentLoop {
            close(id: spec.id)
        }
    }

    func closeAll() {
        for spec in registry.activeLoupes {
            close(id: spec.id)
        }
    }

    private func forget(id: UUID) {
        if let observer = closeObservers.removeValue(forKey: id) {
            NotificationCenter.default.removeObserver(observer)
        }
        models.removeValue(forKey: id)?.tearDown()
        panels.removeValue(forKey: id)
        registry.closeLoupe(id: id)
    }

    /// いま開いている小窓（テストで、実際に画面へ出たかを確かめるのに使う）。
    var openPanels: [NSPanel] { Array(panels.values) }

    private func panelOrigin(for size: CGSize, screenPoint: CGPoint?, nearWindow: NSWindow?) -> CGPoint {
        // ドラッグして離した場所があれば、その場所の画面に出す（再生画面と別の画面で離しても引き戻さない）。
        let pointScreen = screenPoint.flatMap { point in
            NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }
        }
        let screen = pointScreen ?? nearWindow?.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        return ZoomLoupeGeometry.loupePanelOrigin(
            size: size,
            screenPoint: screenPoint,
            anchorWindowFrame: nearWindow?.frame,
            visibleFrame: visible,
            cascadeIndex: panels.count
        )
    }
}

/// ボタンを最初のクリックで押せるよう、キーウィンドウになれる浮遊パネル。
private final class TearOffLoupePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// ルーペ小窓の中身。映像の上にカーソルを載せている間だけ操作を出す。
private struct TearOffLoupePanelView: View {
    let model: TearOffLoupeWindowModel
    let onSetMode: (TearOffLoupeMode) -> Void
    let onClose: () -> Void
    @State private var isHovering = false

    var body: some View {
        ZStack(alignment: .bottom) {
            CroppedPlayerLayerRepresentable(
                player: model.displayedPlayer,
                normalizedCropRect: model.normalizedCropRect
            )

            if isHovering {
                controls
                    .padding(8)
                    .transition(.opacity)
            }
        }
        .background(Color.black)
        .ignoresSafeArea()
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) { isHovering = hovering }
        }
    }

    private var controls: some View {
        HStack(spacing: 6) {
            if case let .independentABLoop(start, end) = model.mode {
                Text("\(Self.timeText(start))–\(Self.timeText(end)) ループ")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(Capsule().fill(.black.opacity(0.6)))
                loupeButton("link", help: "メイン画面との同期に戻す") {
                    onSetMode(.synchronizedMirror)
                }
                loupeButton(model.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill",
                            help: model.isMuted ? "音を出す" : "消音") {
                    model.isMuted.toggle()
                }
            } else {
                loupeTextButton(model.pointA.map { "A \(Self.timeText($0))" } ?? "A",
                                help: "メイン画面のいまの位置をループの始まりにする") {
                    model.markA()
                }
                loupeTextButton(model.pointB.map { "B \(Self.timeText($0))" } ?? "B",
                                help: "メイン画面のいまの位置をループの終わりにする") {
                    model.markB()
                }
                if let range = model.pendingLoopRange {
                    loupeButton("repeat", help: "A-B の区間だけをこの小窓で繰り返す（消音）") {
                        onSetMode(.independentABLoop(startSeconds: range.start, endSeconds: range.end))
                    }
                }
            }
            Spacer(minLength: 0)
            loupeButton("xmark", help: "閉じる", action: onClose)
        }
        .foregroundStyle(.white)
    }

    private func loupeButton(_ systemName: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .bold))
                .frame(width: 24, height: 24)
                .background(Circle().fill(.black.opacity(0.6)))
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(help)
    }

    private func loupeTextButton(_ title: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: .semibold).monospacedDigit())
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(Capsule().fill(.black.opacity(0.6)))
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private static func timeText(_ seconds: Double) -> String {
        let total = Int(seconds.rounded(.down))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct CroppedPlayerLayerRepresentable: NSViewRepresentable {
    let player: AVPlayer?
    let normalizedCropRect: CGRect

    func makeNSView(context: Context) -> CroppedPlayerLayerView {
        CroppedPlayerLayerView(player: player, normalizedCropRect: normalizedCropRect)
    }

    func updateNSView(_ nsView: CroppedPlayerLayerView, context: Context) {
        nsView.setPlayer(player)
    }
}

/// 追加デコーダを使わず既存 `AVPlayer` を `AVPlayerLayer` で映し、切り出した範囲だけを見せる `NSView`。
/// 映像の上でドラッグすると小窓ごと動かせる。
private final class CroppedPlayerLayerView: NSView {
    private let playerLayer = AVPlayerLayer()
    /// 映像の正規化座標（左上原点）。
    private let normalizedCropRect: CGRect

    init(player: AVPlayer?, normalizedCropRect: CGRect) {
        self.normalizedCropRect = normalizedCropRect
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.masksToBounds = true
        playerLayer.player = player
        // 小窓の縦横比は切り出し範囲に合わせて固定しているので、引き伸ばしても歪まない。
        playerLayer.videoGravity = .resize
        layer?.addSublayer(playerLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func setPlayer(_ player: AVPlayer?) {
        if playerLayer.player !== player {
            playerLayer.player = player
        }
    }

    override var mouseDownCanMoveWindow: Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }

    override func layout() {
        super.layout()
        let crop = normalizedCropRect
        let fullW = bounds.width / max(crop.width, 0.05)
        let fullH = bounds.height / max(crop.height, 0.05)
        // レイヤーは左下原点なので、上からの位置（crop.minY）を下からの位置へ直す。
        let originX = -crop.minX * fullW
        let originY = -(1 - crop.maxY) * fullH
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = CGRect(x: originX, y: originY, width: fullW, height: fullH)
        CATransaction.commit()
    }
}
