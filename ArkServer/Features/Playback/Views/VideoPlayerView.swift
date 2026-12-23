import Foundation
import SwiftUI
import AVKit
import Combine
import AppKit

// MARK: - Single playback (3-A)
// 通常再生モード: 自動チャプターサイドバー / 充実したシーク操作 / 前後の動画へ移動。
// データモデルはサーバーアプリの VideoItem + LibraryViewModel.fileURL(for:) に合わせて移植している。

/// サイドバーの各チャプター行
private struct ChapterRow: View {
    let chapter: ChapterPoint
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 4) {
                (chapter.thumbnail ?? Image(systemName: "film"))
                    .resizable()
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .cornerRadius(4)
                Text(chapter.timeString)
                    .font(.appCaption.monospacedDigit())
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct PlaybackVideoStrip: View {
    let videos: [VideoItem]
    let dataManager: LibraryViewModel
    let onSelect: (VideoItem) -> Void
    let onClose: () -> Void

    private let thumbnailWidth: CGFloat = 220
    private let thumbnailHeight: CGFloat = 124

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("他の動画")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(PlayerChrome.icon)
                Spacer()
                PlayerRoundButton(systemImage: "xmark", help: "動画一覧を閉じる", action: onClose)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 14) {
                    ForEach(videos) { video in
                        PlaybackVideoThumbnailButton(
                            video: video,
                            thumbnailURL: thumbnailURL(for: video),
                            width: thumbnailWidth,
                            height: thumbnailHeight
                        ) {
                            onSelect(video)
                        }
                    }
                }
                .padding(.vertical, 3)
            }
        }
        .padding(16)
        .playerPanel()
        .padding(.horizontal, 30)
    }

    private func thumbnailURL(for video: VideoItem) -> URL {
        dataManager.thumbnailStorageURL
            .appendingPathComponent(video.id.uuidString)
            .appendingPathExtension("jpg")
    }
}

private struct PlaybackVideoThumbnailButton: View {
    let video: VideoItem
    let thumbnailURL: URL
    let width: CGFloat
    let height: CGFloat
    let action: () -> Void

    @State private var thumbnail: NSImage?

    var body: some View {
        Button(action: action) {
            ZStack(alignment: .bottomLeading) {
                thumbnailImage

                LinearGradient(
                    colors: [.clear, .black.opacity(0.68)],
                    startPoint: .center,
                    endPoint: .bottom
                )

                Text(displayName)
                    .font(.appCaption.weight(.semibold))
                    .lineLimit(1)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 9)
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(.white.opacity(0.22), lineWidth: 1)
            )
            .opacity(0.84)
        }
        .buttonStyle(.plain)
        .help(displayName)
        .task(id: video.id) {
            await loadThumbnail()
        }
    }

    private var thumbnailImage: some View {
        Group {
            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Rectangle().fill(.black.opacity(0.35))
                    Image(systemName: "film")
                        .font(.appTitle)
                        .foregroundStyle(.white.opacity(0.48))
                }
            }
        }
    }

    private var displayName: String {
        (video.originalFilename as NSString).deletingPathExtension
    }

    private func loadThumbnail() async {
        let url = thumbnailURL
        let loadedThumbnail: NSImage? = await Task.detached(priority: .utility) {
            NSImage(contentsOf: url)
        }.value
        guard let loadedThumbnail else { return }
        thumbnail = loadedThumbnail
    }
}

/// 関連動画パネルの1行（YouTubeの「次の動画」リストと同じ、サムネイル＋タイトルの横並び）。
private struct UpNextVideoRow: View {
    let video: VideoItem
    let thumbnailURL: URL
    let action: () -> Void

    @State private var thumbnail: NSImage?

    private let thumbnailWidth: CGFloat = 158
    private let thumbnailHeight: CGFloat = 89

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                ZStack(alignment: .bottomTrailing) {
                    thumbnailImage
                        .frame(width: thumbnailWidth, height: thumbnailHeight)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                    Text(durationString)
                        .font(.appMicro.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .padding(4)
                }

                Text(displayName)
                    .font(.appBody.weight(.medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .padding(.top, 2)

                Spacer(minLength: 0)
            }
            .padding(6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(displayName)
        .task(id: video.id) {
            await loadThumbnail()
        }
    }

    private var thumbnailImage: some View {
        Group {
            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Rectangle().fill(.white.opacity(0.08))
                    Image(systemName: "film")
                        .foregroundStyle(.white.opacity(0.4))
                }
            }
        }
    }

    private var displayName: String {
        (video.originalFilename as NSString).deletingPathExtension
    }

    private var durationString: String {
        let totalSeconds = Int(video.duration)
        guard totalSeconds >= 0 else { return "0:00" }
        let hours = totalSeconds / 3_600
        let minutes = (totalSeconds % 3_600) / 60
        let seconds = totalSeconds % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
            : String(format: "%d:%02d", minutes, seconds)
    }

    private func loadThumbnail() async {
        let url = thumbnailURL
        let loadedThumbnail: NSImage? = await Task.detached(priority: .utility) {
            NSImage(contentsOf: url)
        }.value
        guard let loadedThumbnail else { return }
        thumbnail = loadedThumbnail
    }
}

private struct ScrollWheelDetector: NSViewRepresentable {
    let onVerticalScroll: (CGFloat) -> Void

    func makeNSView(context: Context) -> ScrollWheelDetectorView {
        let view = ScrollWheelDetectorView()
        view.onVerticalScroll = onVerticalScroll
        return view
    }

    func updateNSView(_ nsView: ScrollWheelDetectorView, context: Context) {
        nsView.onVerticalScroll = onVerticalScroll
    }
}

private final class ScrollWheelDetectorView: NSView {
    var onVerticalScroll: ((CGFloat) -> Void)?
    private var eventMonitor: Any?

    deinit {
        removeEventMonitor()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            removeEventMonitor()
        } else {
            installEventMonitor()
        }
    }

    private func installEventMonitor() {
        guard eventMonitor == nil else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self,
                  let window = self.window,
                  event.window === window else { return event }

            let location = self.convert(event.locationInWindow, from: nil)
            guard self.bounds.contains(location) else { return event }

            self.onVerticalScroll?(event.scrollingDeltaY)
            return event
        }
    }

    private func removeEventMonitor() {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
    }
}

/// 数字キー(0〜9)による位置ジャンプ用の検出ビュー。
/// SwiftUIの.onKeyPressは再生ボタンなどをクリックした後にフォーカスがそちらへ移ると
/// 反応しなくなるため、ScrollWheelDetectorと同じくウィンドウレベルのイベント監視で拾う。
private struct DigitSeekDetector: NSViewRepresentable {
    let onDigit: (Int) -> Void

    func makeNSView(context: Context) -> DigitSeekDetectorView {
        let view = DigitSeekDetectorView()
        view.onDigit = onDigit
        return view
    }

    func updateNSView(_ nsView: DigitSeekDetectorView, context: Context) {
        nsView.onDigit = onDigit
    }
}

private final class DigitSeekDetectorView: NSView {
    var onDigit: ((Int) -> Void)?
    private var eventMonitor: Any?

    deinit {
        removeEventMonitor()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            removeEventMonitor()
        } else {
            installEventMonitor()
        }
    }

    private func installEventMonitor() {
        guard eventMonitor == nil else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  let window = self.window,
                  event.window === window else { return event }
            guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return event }
            guard let characters = event.charactersIgnoringModifiers,
                  characters.count == 1,
                  let digit = characters.first?.wholeNumberValue else { return event }

            self.onDigit?(digit)
            return nil
        }
    }

    private func removeEventMonitor() {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
    }
}

struct VideoPlayerView: View {
    /// 通常再生の状態（@Observable．#109）。init では何もしない（プレイヤーを作るのは画面が出たときの setupPlayer）。
    @State private var viewModel: VideoPlayerViewModel
    private let dataManager: LibraryViewModel
    @Environment(PlaybackCoordinator.self) private var coordinator
    @Environment(RemotePlaybackSession.self) private var remotePlaybackSession

    @FocusState private var isViewFocused: Bool
    @State private var isSidebarVisible = false
    @State private var isVideoStripVisible = false
    @State private var showShortcutHelp = false
    @State private var areCornerControlsVisible = false
    /// VoiceOver などが使われている間は、操作バーを隠さない（読み上げ対象から外れて操作できなくなるため。#26）。
    @State private var isAssistiveTechnologyActive = AssistiveTechnology.isActive
    private var showsCornerControls: Bool { areCornerControlsVisible || isAssistiveTechnologyActive }
    @State private var cornerControlsActivityID = UUID()
    /// 操作の帯から開いた選択パネル（再生速度など）が出ているか。出ている間は帯を引っ込めない。
    /// パネルは別ウィンドウに出るので，カーソルをそちらへ動かすと帯の外へ出たことになり，
    /// 帯ごとパネルが閉じてしまっていた。
    @State private var isChoicePanelOpen = false
    @State private var isUpNextPanelVisible = false
    @State private var isMiniControlsVisible = false
    /// 声 / BGM / 環境音のステムミキサーのパネル（#144）。
    @State private var isStemPanelVisible = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    // マウスドラッグで範囲選択してその領域へズームする状態。
    @State private var videoZoom = MarqueeZoomState()
    @State private var videoMarqueeStart: CGPoint?
    @State private var videoMarqueeCurrent: CGPoint?
    /// 最後に囲んだ範囲（ズーム前の座標）。範囲ズームの追尾で被写体の枠に使う（#141）。
    @State private var videoZoomSelection: CGRect?
    @AppStorage(MediaShortcutSettings.versionKey) private var shortcutSettingsVersion = 0
    /// 自動再生・リピート・シャッフル・再生速度。ViewModel が持つのと同じ実体。
    /// AppViewModel が持つ再生設定（@Observable．#109）。トグルの束縛を作るので @Bindable で持つ。
    @Bindable private var settings: PlaybackSettings
    /// 他アプリの上に浮かぶ小窓（ミニプレイヤーとは別物）。
    @State private var pictureInPicture = PictureInPictureCoordinator()
    /// シークバーをなぞっている位置のプレビュー。
    @State private var scrubPreview = ScrubPreviewGenerator()
    /// なぞっている位置（0...1）。なぞっていなければ nil。
    @State private var scrubHoverFraction: Double?
    /// ⌥ を押したまま左右になぞって先のフレームをのぞき見る（#139）。
    @State private var elasticPeek = ElasticPeekScrubController()
    @State private var seekBarWidth: CGFloat = 0
    private let sidebarWidth: CGFloat = 240
    private let triggerWidth: CGFloat = 10
    private let upNextPanelWidth: CGFloat = 360
    private let miniPlayerWidth: CGFloat = 300
    private let miniPlayerHeight: CGFloat = 169
    private let cornerControlsAutoHideNanoseconds: UInt64 = 2_500_000_000
    private let playbackControlsMaxWidth: CGFloat = 780
    private let playbackControlsHorizontalPadding: CGFloat = 28
    private let playbackControlsBottomPadding: CGFloat = 24
    private let playbackControlButtonWidth: CGFloat = 26
    /// キー1打ちで動かす音量の幅。20回で無音から最大まで届く。
    private let volumeStep: Float = 0.05
    private let minimumSliderDuration: Double = 0.1
    private let videoStripScrollThreshold: CGFloat = 2
    private let secondsPerMinute = 60
    private let secondsPerHour = 3_600
    private let scrubPreviewWidth: CGFloat = 168
    private let scrubPreviewHeight: CGFloat = 95
    /// 札の総高さ（画像＋時刻＋余白）＋シークバーとの間隔。
    private let scrubPreviewTotalHeight: CGFloat = 138

    init(
        videos: [VideoItem],
        currentVideo: VideoItem,
        dataManager: LibraryViewModel,
        watchState: WatchStateStore,
        settings: PlaybackSettings,
        heatmapStore: HoldBoostHeatmapStore,
        initialStartTime: Double? = nil
    ) {
        self.dataManager = dataManager
        _settings = Bindable(settings)
        _viewModel = State(
            initialValue: VideoPlayerViewModel(
                videos: videos,
                currentVideo: currentVideo,
                dataManager: dataManager,
                watchState: watchState,
                settings: settings,
                heatmapStore: heatmapStore,
                initialStartTime: initialStartTime
            )
        )
    }

    private var shortcutList: [(key: String, action: String)] {
        _ = shortcutSettingsVersion
        return MediaShortcutSettings.shortcutList(
            for: [
                .videoClose,
                .videoPlayPause,
                .videoPreviousItem,
                .videoNextItem,
                .videoSeekBack15,
                .videoSeekBack10,
                .videoSeekBack5,
                .videoSeekForward5,
                .videoSeekForward10,
                .videoSeekForward15,
                .videoRandomSeek,
                .videoToggleUpNextPanel,
                .videoToggleMiniPlayer,
                .videoToggleShuffle,
                .videoCycleRepeat,
                .videoRateDown,
                .videoRateUp,
                .videoTogglePictureInPicture,
                .videoVolumeUp,
                .videoVolumeDown,
                .videoToggleMute,
                .videoToggleFavorite,
                .videoStepBackward,
                .videoStepForward,
                .videoToggleFillScreen
            ],
            extraItems: [
                ("Space 長押し", "押している間だけ速く再生（設定で変更）"),
                ("⌥ ＋ 左右スワイプ", "先のフレームをのぞき見（⌥ を離すと元の位置へ，Space で移動）"),
                ("0〜9", "動画の 0%〜90% の位置へジャンプ"),
                ("?", "ショートカット一覧を表示"),
                ("画面左端にマウス", "10分割サムネイルを表示"),
                ("下スクロール", "他の動画を表示"),
                ("Esc", "プレイヤーを閉じる")
            ]
        )
    }

    var body: some View {
        Group {
            if coordinator.isMiniPlayerActive {
                miniPlayerView
            } else {
                fullPlayerView
            }
        }
        .onAppear {
            isViewFocused = true
            areCornerControlsVisible = false
            isVideoStripVisible = false
            isUpNextPanelVisible = false
            remotePlaybackSession.attach(viewModel)
            viewModel.setupPlayer()
        }
        // setupPlayer は次のループでプレイヤーを作るので、素材はそれを待ってから掴む。
        .onChange(of: viewModel.player == nil) { _, isMissing in
            guard !isMissing else { return }
            scrubPreview.prepare(asset: viewModel.currentAsset, videoID: viewModel.currentVideo.id)
        }
        .onChange(of: viewModel.currentVideo.id) { _, _ in
            videoZoom.reset()
            scrubHoverFraction = nil
            elasticPeek.cancel()
            scrubPreview.prepare(asset: viewModel.currentAsset, videoID: viewModel.currentVideo.id)
        }
        // 一時停止したまま離席したときに画面が点きっぱなしにならないよう、
        // 実際の再生状態をコーディネーター（スリープ抑止の持ち主）へ伝える。
        .onChange(of: viewModel.isPlaybackPlaying) { _, isPlaying in
            coordinator.setPlaybackActive(isPlaying)
            // 一時停止中の余韻（Living Pause）に入る・出る。
            viewModel.stemMix.playbackStateChanged(isPlaying: isPlaying, reduceMotion: reduceMotion)
        }
        // 小窓へ移る・戻るとウィンドウのフォーカスが動き、スペースキーを離したことが届かないことがある。
        .onChange(of: pictureInPicture.isActive) { _, _ in
            viewModel.holdBoost.interrupt(.focusLost)
        }
        .onDisappear {
            remotePlaybackSession.detach(viewModel)
            // 小窓だけ残すと、止める手立てのない再生が居座る。
            pictureInPicture.detach()
            viewModel.cleanup()
        }
    }

    /// 通常のフルサイズ再生画面。
    private var fullPlayerView: some View {
        ZStack(alignment: .topTrailing) {
            HStack(spacing: 0) {
                videoPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if isUpNextPanelVisible {
                    upNextPanel
                        .frame(width: upNextPanelWidth, alignment: .top)
                        .frame(maxHeight: .infinity)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }

            // 再生中の動画名。タイトルバーが出ない画面なので，ここに出さないと何を見ているか分からない。
            // 右上の操作と同じタイミングで出し入れし，右側は操作群と重ならないよう空けておく。
            Text(viewModel.currentVideo.originalFilename)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(PlayerChrome.icon)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 14)
                .frame(height: 32)
                .playerPanel(cornerRadius: 16)
                .padding()
                .padding(.top, PlayerCornerControls.titlebarClearance)
                .padding(.trailing, 300)
                .frame(maxWidth: .infinity, alignment: .leading)
                .opacity(showsCornerControls || showShortcutHelp ? 1 : 0)
                .allowsHitTesting(false)
                .accessibilityHidden(!(showsCornerControls || showShortcutHelp))

            // シークバーと同じく，カーソル操作中だけ右上の補助操作を表示する。
            // パネルの開閉に関わらず常にウィンドウ右上端に留める。
            // 条件付きで挿入すると，隠れている間に右上の × を押しても「表示するだけ」で閉じられない。
            // 常に置いたまま透明度だけ切り替え，見えていなくても押せるようにする。
            PlayerCornerControls(
                showShortcutHelp: $showShortcutHelp,
                volume: Bindable(viewModel).volume,
                isMuted: Bindable(viewModel).isMuted
            ) {
                coordinator.close()
            }
            .opacity(showsCornerControls || showShortcutHelp ? 1 : 0)

            if let notice = viewModel.resumeNotice
                ?? (viewModel.isAnalyzingLoopEdges ? viewModel.loopAnalysisNotice : nil) {
                resumeNoticeBadge(notice)
            }

            // 続きから観るときの「前回までのあらすじ」(#145)。Return かボタンで飛ばせる。
            if viewModel.autoRecap.isActive {
                AutoRecapBadge(
                    segmentNumber: viewModel.autoRecap.segmentNumber,
                    segmentCount: viewModel.autoRecap.segmentCount
                ) {
                    viewModel.skipAutoRecap()
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }

            // 速度・リピート・シャッフル・消音がオンのままなのを，操作の帯が隠れていても分かるようにする。
            // 左上の動画名の下に置く(動画名は操作の帯と同時に出入りするので，重ならないよう下へずらす)。
            SinglePlaybackStatusBadges(settings: viewModel.settings, isMuted: viewModel.isMuted)
                .padding(.horizontal, 16)
                .padding(.top, PlayerCornerControls.titlebarClearance + 16 + 32 + 8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            // 手元の端末で字幕をタップして始めた A-B ループ（#147）。押すとやめる。
            if let abLoop = viewModel.abLoop {
                ABLoopBadge(range: abLoop) { viewModel.clearABLoop() }
                    .padding(.horizontal, 16)
                    .padding(.top, PlayerCornerControls.titlebarClearance + 16 + 32 + 8 + 32 + 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }

            // スペースキー長押しで速く再生している間だけ「2x ▶▶」を出す。
            HoldBoostIndicatorOverlay(controller: viewModel.holdBoost)
                .padding(.top, PlayerCornerControls.titlebarClearance + 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)

            if showShortcutHelp {
                ShortcutHelpPanel(title: "通常再生のショートカット", shortcuts: shortcutList) {
                    showShortcutHelp = false
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        .ignoresSafeArea()
        .focusable()
        .focusEffectDisabled()
        .focused($isViewFocused)
        .onContinuousHover { phase in
            switch phase {
            case .active:
                revealCornerControls()
            case .ended:
                hideCornerControls()
            }
        }
        .onAppChoicePanelChange { isOpen in
            isChoicePanelOpen = isOpen
            // 閉じたら，すぐには引っ込めず，そこから時計を測り直す。
            if !isOpen { cornerControlsActivityID = UUID() }
        }
        .task(id: cornerControlsActivityID) {
            try? await Task.sleep(nanoseconds: cornerControlsAutoHideNanoseconds)
            guard !Task.isCancelled, !showShortcutHelp, !isChoicePanelOpen else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                areCornerControlsVisible = false
            }
        }
        .onKeyPress(phases: .down, action: handleKeyPress)
        .onReceive(AssistiveTechnology.didChange) {
            isAssistiveTechnologyActive = AssistiveTechnology.isActive
        }
    }

    /// Iキーで切り替える、右下に小さく表示するミニプレイヤー。
    /// アルバム一覧側を操作できるよう、キーボードフォーカスは奪わない。
    private var miniPlayerView: some View {
        ZStack(alignment: .bottom) {
            Color.black
            PlayerLayerContainerView(player: viewModel.player, videoGravity: viewModel.videoGravity)

            if isMiniControlsVisible {
                HStack(spacing: 8) {
                    Button {
                        viewModel.playPause()
                    } label: {
                        Image(systemName: viewModel.isPlaybackPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(.black.opacity(0.55)))
                    }
                    .buttonStyle(.plain)
                    .help(viewModel.isPlaybackPlaying ? "一時停止" : "再生")

                    Spacer()

                    Button {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            coordinator.isMiniPlayerActive = false
                        }
                    } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(.black.opacity(0.55)))
                    }
                    .buttonStyle(.plain)
                    .help("フルスクリーンに戻す")

                    Button {
                        coordinator.close()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(.black.opacity(0.55)))
                    }
                    .buttonStyle(.plain)
                    .help("閉じる")
                }
                .padding(8)
            }
        }
        .frame(width: miniPlayerWidth, height: miniPlayerHeight)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(.white.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.4), radius: 16, x: 0, y: 8)
        .onHover { hovering in
            withAnimation(.easeInOut(duration: 0.15)) {
                isMiniControlsVisible = hovering || isAssistiveTechnologyActive
            }
        }
        .onAppear { if isAssistiveTechnologyActive { isMiniControlsVisible = true } }
        .onReceive(AssistiveTechnology.didChange) {
            isMiniControlsVisible = AssistiveTechnology.isActive
        }
        .onTapGesture {
            withAnimation(.easeInOut(duration: 0.22)) {
                coordinator.isMiniPlayerActive = false
            }
        }
        .padding(20)
    }

    /// 動画本体・シークバー・チャプターサイドバーをまとめた左側のペイン。
    /// 関連動画パネルが開くとこのペインだけが幅を縮めて左に寄る。
    private var videoPane: some View {
        ZStack(alignment: .leading) {
            ZStack {
                Color.black
                // AVKit標準コントロールは表示時に動画全体を暗くするため使わず、
                // 下部に独自のシークバーを重ねる。
                PlayerLayerContainerView(
                    player: viewModel.player,
                    videoGravity: viewModel.videoGravity
                ) { layer in
                    pictureInPicture.attach(playerLayer: layer)
                }
                // Living Pause（#144）：一時停止中だけ，ゆっくり少し寄せる。再開したらすぐ戻す。
                .scaleEffect(viewModel.stemMix.livingPause.microZoomScale)
                .animation(
                    viewModel.stemMix.livingPause.isActive ? .easeInOut(duration: 8) : .easeOut(duration: 0.35),
                    value: viewModel.stemMix.livingPause.microZoomScale
                )
                .scaleEffect(x: videoZoom.scaleX, y: videoZoom.scaleY, anchor: .topLeading)
                .offset(videoZoom.offset)

                // マウスドラッグで範囲選択→その領域へズーム。ズーム中のクリックでフィット表示へ戻す。
                // 独自コントロール（シークバー等）はこの ZStack の外側にあるため、当たり判定は奪わない。
                GeometryReader { geo in
                    ZStack {
                        Color.clear
                            .contentShape(Rectangle())
                            .gesture(
                                marqueeZoomGesture(start: $videoMarqueeStart, current: $videoMarqueeCurrent, containerSize: geo.size) { rect in
                                    if rect.width > 8, rect.height > 8 {
                                        videoZoomSelection = ZoomLoupeGeometry.contentRect(fromDisplayRect: rect, zoom: videoZoom)
                                    }
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        videoZoom.zoom(into: rect, containerSize: geo.size)
                                    }
                                }
                            )
                            .onTapGesture {
                                if videoZoom.isZoomed {
                                    withAnimation(.easeInOut(duration: 0.2)) { videoZoom.reset() }
                                }
                            }
                        if let s = videoMarqueeStart, let c = videoMarqueeCurrent {
                            MarqueeRectangleShape(start: s, current: c)
                        }
                        // ズーム中の「追尾」（#141）と「小窓」への切り出し（#142）。
                        ZoomLoupeControls(
                            zoom: $videoZoom,
                            selection: videoZoomSelection,
                            containerSize: geo.size,
                            player: viewModel.player,
                            fillsContainer: viewModel.videoGravity == .resizeAspectFill,
                            videoID: viewModel.currentVideo.id
                        )
                    }
                }
            }
            // ここでは切り抜かない。動画本体（AVPlayerView）を直に囲むクリップは
            // 再生中フレームごとのオフスクリーン描画を招きやすく、ズーム範囲の切り抜きは
            // 外側の videoPane 側の .clipped() が同じ範囲で担ってくれる。
            sidebar

            ScrollWheelDetector { deltaY in
                handlePlaybackScroll(deltaY: deltaY)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)

            // 外部の字幕ファイル（.srt / .vtt）の字幕。下の操作帯が出ても隠れない高さに置く。
            // 手元の端末で字幕を読んでいる間は，Mac の画面には出さない（#147）。
            if !viewModel.isSubtitleOverlayHidden {
                ExternalSubtitleOverlay(subtitles: viewModel.externalSubtitles, time: viewModel.currentTime)
            }

            // 同じ部屋の人が手元から送ったリアクション（#153）。
            LiveReactionOverlay(companion: remotePlaybackSession.companion)

            // 再生・前後移動などのボタンをクリックするとSwiftUIのフォーカスがそちらへ移り、
            // .onKeyPress側の数字キー判定が届かなくなるため、ウィンドウレベルのイベント監視で拾う。
            DigitSeekDetector { digit in
                viewModel.seek(toPercentage: Double(digit) / 10.0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)

            // スペースキーのタップ（再生/一時停止）と長押し（押している間だけ速く再生）を見分ける。
            // 押し下げと離しの両方が要り、クリックでフォーカスが移っても届く必要があるので、これもウィンドウ単位で拾う。
            HoldBoostKeyMonitor(controller: viewModel.holdBoost)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)

            // ⌥ を押したまま左右になぞると，再生位置を動かさずに先のフレームを扇状に並べて見せる（#139）。
            ElasticPeekScrubEventMonitor(controller: elasticPeek) {
                guard viewModel.player != nil, viewModel.duration > 0 else { return nil }
                return ElasticPeekScrubContext(
                    anchorSeconds: viewModel.currentTime,
                    durationSeconds: viewModel.duration,
                    chapters: viewModel.chapterPoints,
                    asset: viewModel.currentAsset,
                    videoID: viewModel.currentVideo.id
                )
            } onCommit: { target in
                viewModel.seek(toSeconds: target)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)

            if elasticPeek.isPresented {
                ElasticPeekScrubOverlayView(
                    frames: elasticPeek.frames,
                    thumbnails: elasticPeek.thumbnails,
                    speedMultiplier: elasticPeek.speedMultiplier,
                    anchorSeconds: elasticPeek.anchorSeconds,
                    previewSeconds: elasticPeek.previewSeconds,
                    elasticOffset: elasticPeek.elasticOffset,
                    onCommit: {
                        if let target = elasticPeek.commit() {
                            viewModel.seek(toSeconds: target)
                        }
                    },
                    onSnapBack: { elasticPeek.snapBack() }
                )
                .padding(.bottom, 120)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .transition(.opacity)
            }

            if showsCornerControls || showShortcutHelp || isVideoStripVisible {
                VStack(spacing: 10) {
                    Spacer()
                    if isVideoStripVisible {
                        videoSelectionStrip
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    if showsCornerControls || showShortcutHelp {
                        playbackControls
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // ステムミキサーは，操作の帯が隠れても閉じるまで出しておく（フェーダーを動かしながら聴き比べるため）。
            if isStemPanelVisible {
                StemMixControlBarView(session: viewModel.stemMix) {
                    withAnimation(.easeOut(duration: 0.18)) { isStemPanelVisible = false }
                    isViewFocused = true
                }
                .frame(maxWidth: 520)
                .padding(.trailing, playbackControlsHorizontalPadding)
                .padding(.bottom, 96)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .clipped()
    }

    /// シークバーを動かしたときに，盛り上がり・章の近くで吸い付かせる (#145)。
    private var snappingTimeBinding: Binding<Double> {
        Binding(
            get: { viewModel.currentTime },
            set: { viewModel.setScrubPosition($0, trackWidth: Double(seekBarWidth)) }
        )
    }

    /// シークバーの上に，盛り上がり（採用したシーン・ストックした場面）の位置を小さく示す。
    private var climaxMarkers: some View {
        let duration = max(viewModel.duration, minimumSliderDuration)
        return ZStack(alignment: .topLeading) {
            ForEach(Array(viewModel.climaxMarkerSeconds.enumerated()), id: \.offset) { _, seconds in
                Circle()
                    .fill(Color.orange.opacity(0.9))
                    .frame(width: 4, height: 4)
                    .offset(x: seekBarWidth * min(max(seconds / duration, 0), 1) - 2, y: -5)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// 前回の続きから始まったことを数秒だけ知らせる札。
    /// 何も出さずに途中から再生すると、不具合と区別がつかない。
    private func resumeNoticeBadge(_ notice: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "clock.arrow.circlepath")
            Text(notice)
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundStyle(PlayerChrome.icon)
        .padding(.horizontal, 14)
        .frame(height: 34)
        .playerPanel(cornerRadius: 17)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .transition(.opacity)
        .allowsHitTesting(false)
    }

    /// Tキーで開閉する、YouTubeの「次の動画」風の同じアルバムの動画一覧パネル。
    private var upNextPanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("同じアルバムの動画")
                .font(.appBody.weight(.semibold))
                .foregroundStyle(.white.opacity(0.82))
                .padding(.horizontal, 16)
                .padding(.top, 22)
                .padding(.bottom, 12)

            if viewModel.otherVideos.isEmpty {
                Spacer()
                Text("他に動画がありません")
                    .font(.appCaption)
                    .foregroundStyle(.white.opacity(0.5))
                    .frame(maxWidth: .infinity)
                Spacer()
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        ForEach(viewModel.otherVideos) { video in
                            UpNextVideoRow(
                                video: video,
                                thumbnailURL: thumbnailURL(for: video)
                            ) {
                                viewModel.playVideo(video)
                            }
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 20)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Color(red: 0.07, green: 0.07, blue: 0.08))
        .overlay(alignment: .leading) {
            Rectangle().fill(Color.white.opacity(0.08)).frame(width: 1)
        }
    }

    private func thumbnailURL(for video: VideoItem) -> URL {
        dataManager.thumbnailStorageURL
            .appendingPathComponent(video.id.uuidString)
            .appendingPathExtension("jpg")
    }

    /// カーソル移動が続くたびに自動非表示タイマーを更新する。
    private func revealCornerControls() {
        if !areCornerControlsVisible {
            withAnimation(.easeOut(duration: 0.16)) {
                areCornerControlsVisible = true
            }
        }
        cornerControlsActivityID = UUID()
    }

    /// マウスカーソルがウィンドウ外（別スクリーンなど）へ出たら即座にシークバーを閉じる。
    private func hideCornerControls() {
        guard areCornerControlsVisible, !showShortcutHelp, !isChoicePanelOpen else { return }
        withAnimation(.easeOut(duration: 0.16)) {
            areCornerControlsVisible = false
        }
    }

    private func handlePlaybackScroll(deltaY: CGFloat) {
        guard abs(deltaY) >= videoStripScrollThreshold else { return }
        // ⌥ を押してのぞき見ている間のホイールは，のぞき見の操作に使う。
        guard !elasticPeek.isPresented else { return }
        revealCornerControls()
        guard !viewModel.otherVideos.isEmpty else { return }
        if !isVideoStripVisible {
            withAnimation(.easeOut(duration: 0.18)) {
                isVideoStripVisible = true
            }
        }
    }

    /// AVKit標準の暗転を避けるための通常再生用コントロール。
    private var playbackControls: some View {
        HStack(spacing: 10) {
            PlayerIconButton(
                systemImage: "backward.end",
                help: "前の動画",
                accessibilityLabel: "前の動画"
            ) {
                viewModel.playPreviousVideo()
            }
            .disabled(!viewModel.canPlayPreviousVideo)

            // 主役の再生/一時停止だけを白い丸にして目立たせる。
            PlayerPlayButton(
                isPlaying: viewModel.isPlaybackPlaying,
                help: viewModel.isPlaybackPlaying ? "一時停止（Space）" : "再生（Space）"
            ) {
                viewModel.playPause()
            }

            PlayerIconButton(
                systemImage: "forward.end",
                help: "次の動画",
                accessibilityLabel: "次の動画"
            ) {
                viewModel.playNextVideo()
            }
            .disabled(!viewModel.canPlayNextVideo)

            StockMomentButton(video: viewModel.currentVideo, time: viewModel.currentTime,
              duration: viewModel.duration, dataManager: dataManager, compact: true)

            Text(formatTime(viewModel.currentTime))
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(PlayerChrome.iconMuted)
                .frame(minWidth: 48, alignment: .trailing)

            Slider(
                value: snappingTimeBinding,
                in: 0...max(viewModel.duration, minimumSliderDuration)
            ) { isEditing in
                viewModel.playbackSliderEditingChanged(isEditing: isEditing)
            }
            .tint(.white.opacity(0.92))
            // 視聴の記録の帯（#143）。記録のある動画だけに出す。
            .overlay(alignment: .bottom) {
                if let profile = viewModel.currentHeatmapProfile {
                    HeatmapStripView(profile: profile)
                        .frame(height: 3)
                        .offset(y: 6)
                }
            }
            .accessibilityLabel("再生位置")
            .accessibilityValue("\(formatTime(viewModel.currentTime))、全体 \(formatTime(viewModel.duration))")
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { seekBarWidth = $0 }
            .overlay(alignment: .topLeading) { climaxMarkers }
            .onContinuousHover(coordinateSpace: .local) { phase in
                handleSeekBarHover(phase)
            }
            .overlay(alignment: .topLeading) {
                if let fraction = scrubHoverFraction, seekBarWidth > 0 {
                    scrubPreviewCard
                        .offset(x: scrubPreviewOffsetX(for: fraction), y: -scrubPreviewTotalHeight)
                }
            }

            Text(formatTime(viewModel.duration))
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(PlayerChrome.iconMuted)
                .frame(minWidth: 48, alignment: .leading)

            Rectangle()
                .fill(PlayerChrome.panelBorder)
                .frame(width: 1, height: 16)

            PlayerIconButton(
                systemImage: "shuffle",
                isActive: settings.isShuffleEnabled,
                help: settings.isShuffleEnabled ? "シャッフル: オン" : "シャッフル: オフ",
                accessibilityLabel: "シャッフル"
            ) {
                settings.isShuffleEnabled.toggle()
            }

            PlayerIconButton(
                systemImage: settings.repeatMode.symbolName,
                isActive: settings.repeatMode != .off,
                help: viewModel.loopAnalysisNotice ?? settings.repeatMode.title,
                accessibilityLabel: settings.repeatMode.title
            ) {
                settings.repeatMode = settings.repeatMode.next
            }

            PlayerIconButton(
                systemImage: viewModel.isCurrentVideoFavorite ? "heart.fill" : "heart",
                isActive: viewModel.isCurrentVideoFavorite,
                help: viewModel.isCurrentVideoFavorite ? "お気に入りから外す" : "お気に入りに追加",
                accessibilityLabel: "お気に入り"
            ) {
                viewModel.toggleCurrentVideoFavorite()
            }

            PlayerIconButton(
                systemImage: viewModel.fillsScreen
                    ? "arrow.down.right.and.arrow.up.left"
                    : "arrow.up.left.and.arrow.down.right",
                isActive: viewModel.fillsScreen,
                help: viewModel.fillsScreen ? "全体が収まる表示に戻す" : "画面いっぱいに広げる（黒帯を切り落とす）",
                accessibilityLabel: "画面いっぱい"
            ) {
                viewModel.toggleFillsScreen()
            }

            if PictureInPictureCoordinator.isSupported {
                PlayerIconButton(
                    systemImage: pictureInPicture.isActive ? "pip.exit" : "pip.enter",
                    isActive: pictureInPicture.isActive,
                    help: pictureInPicture.isActive ? "小窓をやめて戻す" : "ピクチャインピクチャ（P）",
                    accessibilityLabel: "ピクチャインピクチャ"
                ) {
                    pictureInPicture.toggle()
                }
                .disabled(!pictureInPicture.isPossible && !pictureInPicture.isActive)
            }

            PlayerIconButton(
                systemImage: "slider.vertical.3",
                isActive: isStemPanelVisible || viewModel.stemMix.isSeparationEnabled,
                help: isStemPanelVisible ? "ステムミキサーを閉じる" : "ステムミキサー（声・BGM・環境音）",
                accessibilityLabel: "ステムミキサー"
            ) {
                withAnimation(.easeOut(duration: 0.18)) { isStemPanelVisible.toggle() }
            }

            playbackOptionsMenu
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .frame(maxWidth: playbackControlsMaxWidth)
        .playerPanel()
        // 暗い面に白で組むので、スライダーやメニューも暗い外観で描かせる。
        .environment(\.colorScheme, .dark)
        .padding(.horizontal, playbackControlsHorizontalPadding)
        .padding(.bottom, playbackControlsBottomPadding)
    }

    /// 再生速度と自動再生。ボタンを並べるには数が多いのでメニューにまとめる。
    private var playbackOptionsMenu: some View {
        AppChoiceMenu {
            AppChoicePicker("再生速度", selection: rateBinding) {
                ForEach(PlaybackSettings.availableRates, id: \.self) { value in
                    Text(PlaybackSettings.label(forRate: value)).tag(value)
                }
            }

            // オートグライド（#143）と時間の予算（#149）。
            AppChoicePicker("自動テンポ", selection: adaptiveTempoBinding) {
                ForEach(AdaptiveTempoMode.menuChoices, id: \.self) { mode in
                    Text(mode.title(durationSeconds: viewModel.duration)).tag(mode)
                }
            }
            if let progress = viewModel.adaptiveTempo.analysisProgress {
                Text("解析中 \(Int((progress * 100).rounded()))%")
                    .font(.system(size: 11))
                    .foregroundStyle(NeomorphicTheme.muted)
            } else if viewModel.adaptiveTempo.isActive, let status = viewModel.adaptiveTempo.statusText {
                Text(status)
                    .font(.system(size: 11))
                    .foregroundStyle(NeomorphicTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 260, alignment: .leading)
            }


            // トラックが1つしかない動画にまで選択 UI を出しても選ぶものがない。
            if viewModel.audioTracks.count > 1 {
                Divider()
                AppChoicePicker("音声", selection: audioTrackBinding) {
                    ForEach(viewModel.audioTracks) { track in
                        Text(track.displayName).tag(track.index)
                    }
                }
            }

            if !viewModel.subtitleTracks.isEmpty {
                Divider()
                AppChoicePicker("字幕", selection: subtitleTrackBinding) {
                    ForEach(viewModel.subtitleTracks) { track in
                        Text(track.displayName).tag(track.index)
                    }
                }
            }

            Divider()
            externalSubtitleMenu

            Divider()

            Toggle("終わったら次の動画へ", isOn: $settings.autoPlayNext)
        } label: {
            HStack(spacing: 4) {
                if viewModel.selectedSubtitleIndex != VideoPlayerViewModel.MediaTrackChoice.offIndex
                    || viewModel.externalSubtitles.selected != nil {
                    Image(systemName: "captions.bubble")
                        .font(.system(size: 11, weight: .regular))
                }
                if viewModel.adaptiveTempo.isActive {
                    Text("自動")
                        .font(.system(size: 12, weight: .medium))
                } else {
                    Text(settings.rateLabel)
                        .font(.system(size: 12, weight: .medium).monospacedDigit())
                }
            }
            .foregroundStyle(PlayerChrome.icon)
            .padding(.horizontal, 6)
            .frame(height: 30)
        }

        // メニューの文字がアクセントの青になるのを避け、他のボタンと同じ白にそろえる。
        .tint(PlayerChrome.icon)
        .fixedSize()
        .help("再生速度・自動テンポ・音声・字幕・自動再生")
        .accessibilityLabel("再生の設定")
    }

    /// なぞっている位置のプレビュー札。画像が来るまでは時刻だけ出す
    /// （出す/出さないを画像の有無で切り替えると、なぞるたびに札が点滅する）。
    private var scrubPreviewCard: some View {
        VStack(spacing: 4) {
            Group {
                if let image = scrubPreview.image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .scaledToFill()
                } else {
                    Rectangle().fill(.black.opacity(0.55))
                }
            }
            .frame(width: scrubPreviewWidth, height: scrubPreviewHeight)
            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(.white.opacity(0.22), lineWidth: 1)
            )

            Text(formatTime(hoveredSeconds ?? 0))
                .font(.appMicro.monospacedDigit().weight(.semibold))
                .foregroundStyle(.white)
        }
        .padding(5)
        .playerPanel(cornerRadius: 8)
        .allowsHitTesting(false)
    }

    /// なぞっている位置の秒数（プレビュー画像の実際の位置ではなく、カーソルが指している位置）。
    private var hoveredSeconds: Double? {
        guard let fraction = scrubHoverFraction else { return nil }
        return fraction * max(viewModel.duration, 0)
    }

    /// 札の中心をカーソルに合わせつつ、シークバーの端からはみ出さないように寄せる。
    private func scrubPreviewOffsetX(for fraction: Double) -> CGFloat {
        let cardWidth = scrubPreviewWidth + 10
        let centered = seekBarWidth * fraction - cardWidth / 2
        return min(max(centered, 0), max(seekBarWidth - cardWidth, 0))
    }

    private func handleSeekBarHover(_ phase: HoverPhase) {
        switch phase {
        case .active(let location):
            // 操作系の表示維持は外側の onContinuousHover が既に担っている。
            guard seekBarWidth > 0, viewModel.duration > minimumSliderDuration else { return }
            let fraction = min(max(location.x / seekBarWidth, 0), 1)
            scrubHoverFraction = fraction
            scrubPreview.request(seconds: fraction * viewModel.duration)
        case .ended:
            scrubHoverFraction = nil
            scrubPreview.cancel()
        }
    }

    private var audioTrackBinding: Binding<Int> {
        Binding(
            get: { viewModel.selectedAudioIndex },
            set: { viewModel.selectAudioTrack(index: $0) }
        )
    }

    /// 外部の字幕ファイル。見つかった字幕の選択と，手で選ぶ入口，読めなかったときの案内。
    @ViewBuilder
    private var externalSubtitleMenu: some View {
        let subtitles = viewModel.externalSubtitles
        if !subtitles.files.isEmpty {
            AppChoicePicker("字幕ファイル", selection: externalSubtitleBinding) {
                Text("オフ").tag(-1)
                ForEach(Array(subtitles.files.enumerated()), id: \.element.id) { offset, file in
                    Text(file.displayName).tag(offset)
                }
            }
        }
        Button("字幕ファイルを選ぶ…") { subtitles.chooseFile() }
        if let message = subtitles.errorMessage {
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.orange)
        }
    }

    private var externalSubtitleBinding: Binding<Int> {
        Binding(
            get: {
                let subtitles = viewModel.externalSubtitles
                return subtitles.selected.flatMap { subtitles.files.firstIndex(of: $0) } ?? -1
            },
            set: { index in
                let subtitles = viewModel.externalSubtitles
                subtitles.select(subtitles.files.indices.contains(index) ? subtitles.files[index] : nil)
            }
        )
    }

    private var subtitleTrackBinding: Binding<Int> {
        Binding(
            get: { viewModel.selectedSubtitleIndex },
            set: { viewModel.selectSubtitleTrack(index: $0) }
        )
    }

    /// 速度の変更は ViewModel 経由。再生中のプレイヤーへ即座に効かせる必要がある。
    private var adaptiveTempoBinding: Binding<AdaptiveTempoMode> {
        Binding(
            get: { viewModel.adaptiveTempo.mode },
            set: { viewModel.setAdaptiveTempoMode($0) }
        )
    }

    private var rateBinding: Binding<Double> {
        Binding(
            get: { settings.rate },
            set: { viewModel.applyRate($0) }
        )
    }

    private var videoSelectionStrip: some View {
        PlaybackVideoStrip(
            videos: viewModel.otherVideos,
            dataManager: dataManager
        ) { video in
            viewModel.playVideo(video)
            withAnimation(.easeOut(duration: 0.16)) {
                isVideoStripVisible = false
            }
        } onClose: {
            withAnimation(.easeOut(duration: 0.16)) {
                isVideoStripVisible = false
            }
        }
        .padding(.bottom, showsCornerControls || showShortcutHelp ? 0 : playbackControlsBottomPadding)
    }

    /// 10分割サムネイルを表示するサイドバー（左端ホバーで展開）
    private var sidebar: some View {
        ZStack {
            ScrollView {
                LazyVStack(spacing: 12) {
                    ForEach(viewModel.chapterPoints) { chapter in
                        ChapterRow(chapter: chapter) {
                            viewModel.seek(toPercentage: chapter.percentage)
                        }
                    }
                }
                .padding(8)
            }
            .frame(width: sidebarWidth)
            .background(Color(white: 0.07))
            .offset(x: isSidebarVisible ? 0 : -sidebarWidth + triggerWidth)
        }
        .frame(width: isSidebarVisible ? sidebarWidth : triggerWidth)
        .contentShape(Rectangle())
        .onHover { hovering in
            if isSidebarVisible != hovering {
                withAnimation(.easeInOut(duration: 0.2)) { isSidebarVisible = hovering }
            }
        }
    }

    /// 通常再生が受け付けるショートカット（判定する順）。数字キーは `DigitSeekDetector` が先に受け取る。
    private static let keyActions: [MediaShortcutAction] = [
        .videoPlayPause,
        .videoPreviousItem,
        .videoNextItem,
        .videoRandomSeek,
        .videoSeekBack15,
        .videoSeekBack10,
        .videoSeekBack5,
        .videoSeekForward5,
        .videoSeekForward10,
        .videoSeekForward15,
        .videoToggleUpNextPanel,
        .videoToggleMiniPlayer,
        .videoToggleShuffle,
        .videoCycleRepeat,
        .videoRateDown,
        .videoRateUp,
        .videoTogglePictureInPicture,
        .videoVolumeUp,
        .videoVolumeDown,
        .videoToggleMute,
        .videoToggleFavorite,
        .videoStepBackward,
        .videoStepForward,
        .videoToggleFillScreen,
    ]

    /// キー入力の読み取りは共通の `PlayerKeyCommandMapper` で行い，ここでは命令の実行だけをする（#110）。
    private func handleKeyPress(press: KeyPress) -> KeyPress.Result {
        guard let command = PlayerKeyCommandMapper.command(
            for: press, actions: Self.keyActions, handlesDigitKeys: false
        ) else {
            return .ignored
        }
        switch command {
        case .close:
            coordinator.close()
        case .escape:
            if showShortcutHelp { showShortcutHelp = false } else { coordinator.close() }
        case .toggleShortcutHelp:
            showShortcutHelp.toggle()
        case .playPause:
            viewModel.playPause()
        case .randomSeek:
            viewModel.seekToRandomTime()
        case .seek(let seconds):
            viewModel.seek(by: seconds)
        case .toggleMute:
            viewModel.toggleMute()
            revealCornerControls()
        case .custom(.videoPreviousItem):
            viewModel.playPreviousVideo()
        case .custom(.videoNextItem):
            viewModel.playNextVideo()
        case .custom(.videoToggleUpNextPanel):
            withAnimation(.easeInOut(duration: 0.22)) {
                isUpNextPanelVisible.toggle()
            }
        case .custom(.videoToggleMiniPlayer):
            withAnimation(.easeInOut(duration: 0.22)) {
                coordinator.isMiniPlayerActive = true
            }
        case .custom(.videoToggleShuffle):
            settings.isShuffleEnabled.toggle()
        case .custom(.videoCycleRepeat):
            settings.repeatMode = settings.repeatMode.next
        case .custom(.videoRateDown):
            viewModel.stepRate(by: -1)
        case .custom(.videoRateUp):
            viewModel.stepRate(by: 1)
        case .custom(.videoTogglePictureInPicture):
            pictureInPicture.toggle()
        case .custom(.videoVolumeUp):
            viewModel.adjustVolume(by: volumeStep)
            revealCornerControls()
        case .custom(.videoVolumeDown):
            viewModel.adjustVolume(by: -volumeStep)
            revealCornerControls()
        case .custom(.videoToggleFavorite):
            viewModel.toggleCurrentVideoFavorite()
            revealCornerControls()
        case .custom(.videoStepBackward):
            viewModel.stepFrame(by: -1)
        case .custom(.videoStepForward):
            viewModel.stepFrame(by: 1)
        case .custom(.videoToggleFillScreen):
            viewModel.toggleFillsScreen()
        case .jump, .toggleAudioConsole, .custom:
            // 数字キーは DigitSeekDetector が受け取る（handlesDigitKeys: false）。ミキサーは同時再生だけ。
            return .ignored
        }
        return .handled
    }

    private func formatTime(_ time: Double) -> String {
        let totalSeconds = Int(time)
        guard totalSeconds >= 0 else { return "0:00" }
        if totalSeconds >= secondsPerHour {
            return String(
                format: "%d:%02d:%02d",
                totalSeconds / secondsPerHour,
                (totalSeconds % secondsPerHour) / secondsPerMinute,
                totalSeconds % secondsPerMinute
            )
        }
        return String(format: "%d:%02d", totalSeconds / secondsPerMinute, totalSeconds % secondsPerMinute)
    }
}
