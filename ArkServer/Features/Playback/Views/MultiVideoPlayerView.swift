import Foundation
import SwiftUI
import AVKit

// MARK: - Multi-video synchronized playback (3-B)
// 選択した2〜9個の動画をグリッドに並べ、共通スライダー/キーボードで完全同期して再生する。

/// グリッド内の個々のプレイヤーセル（操作は共通スライダー/キーボードに集約）
private struct PlayerCellView: View {
    let player: AVPlayer
    /// ミキサーを開いている間だけ、コンソールの行と見比べられるよう番号とミュート状態を出す。
    var badgeNumber: Int?
    var isMuted: Bool = false
    /// 空間フォーカスでいま聴いているタイル（#150）。
    var isHighlighted: Bool = false

    var body: some View {
        PlayerContainerView(
            player: player,
            controlsStyle: .none,
            showsFullScreenToggleButton: false,
            allowsPictureInPicturePlayback: false
        )
        .cornerRadius(8)
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke(Color.white.opacity(0.2), lineWidth: 1)
        )
        .overlay {
            if isHighlighted {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.accentColor, lineWidth: 3)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topLeading) {
            if let badgeNumber {
                HStack(spacing: 5) {
                    Text("\(badgeNumber)")
                        .font(.system(size: 13, weight: .bold).monospacedDigit())
                    if isMuted {
                        Image(systemName: "speaker.slash.fill")
                            .font(.system(size: 11, weight: .semibold))
                    }
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Capsule().fill(.black.opacity(0.55)))
                .padding(8)
            }
        }
    }
}

struct MultiVideoPlayerView: View {
    @State private var viewModel: MultiVideoPlayerViewModel
    @Environment(PlaybackCoordinator.self) private var coordinator
    @FocusState private var isFocused: Bool
    @State private var showShortcutHelp = false
    @State private var isAudioConsoleVisible = false
    /// タイルを並べた領域の大きさ。空間フォーカスでカーソル位置を `0...1` に直すのに使う（#150）。
    @State private var stageSize: CGSize = .zero
    /// 操作系の出し入れ（他のプレイヤーと共通）。
    @State private var chrome = PlayerChromeController()
    /// 一時停止中は操作系を出したままにしたいが、`viewModel.isPlaying` は
    /// 実際に走り出すまで真にならない。押した側の意思をこちらで持っておく。
    @State private var isPlayIntended = true
    @AppStorage(MediaShortcutSettings.versionKey) private var shortcutSettingsVersion = 0
    private let videoCount: Int

    init(videos: [VideoItem], dataManager: LibraryViewModel) {
        // 作るだけ（プレイヤーは作らない）。プレイヤーを画面へ出すのは画面が出たとき（start）。
        _viewModel = State(initialValue: MultiVideoPlayerViewModel(videos: videos, dataManager: dataManager))
        self.videoCount = videos.count
    }

    private var shortcutList: [(key: String, action: String)] {
        _ = shortcutSettingsVersion
        return MediaShortcutSettings.shortcutList(
            for: [
                .videoClose,
                .videoPlayPause,
                .videoSeekBack10,
                .videoSeekBack5,
                .videoSeekForward5,
                .videoSeekForward10,
                .videoRandomSeek,
                .videoToggleMute
            ],
            extraItems: [
                ("0〜9", "0%〜90% の位置へ同時ジャンプ"),
                ("Space 長押し", "2倍速で一時再生"),
                ("⇧M", "音声ミキサーの表示/非表示"),
                ("?", "ショートカット一覧を表示"),
                ("Esc", "プレイヤーを閉じる")
            ]
        )
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            // 操作系は映像に重ねる。下に積むと、出入りのたびにタイルが伸び縮みしてしまう。
            stage
                .overlay(alignment: .bottom) {
                    if chrome.isShown {
                        controlsWithRadar
                            .playerChromeHoverGuard(chrome)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
            if chrome.isShown {
                PlayerCornerControls(showShortcutHelp: $showShortcutHelp) {
                    coordinator.close()
                }
                .playerChromeHoverGuard(chrome)
                .transition(.opacity)
            }
            if isAudioConsoleVisible {
                audioConsole
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            HoldBoostIndicatorOverlay(controller: viewModel.holdBoost)
                .padding(.top, PlayerCornerControls.titlebarClearance + 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)
            // 「同期再生」と速度を，操作の帯が隠れていても分かるようにする。
            // 右上は操作群，左上は各タイルの番号札があるので，操作群の下へ置く。
            VStack(alignment: .trailing, spacing: 6) {
                PlaybackStatusBadgesView(
                    badges: PlaybackStatusBadges.forSynchronized(
                        videoCount: viewModel.players.count,
                        rate: viewModel.playbackRate,
                        isMuted: false
                    )
                )
                if let notice = viewModel.audioAlignmentNotice {
                    Text(notice)
                        .font(.appCaption)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(.black.opacity(0.65)))
                }
                // 分割比較と自動切替は同時に使えないので，片方を切ったときは数秒だけ知らせる（#138 #151）。
                if let notice = viewModel.stageModeNotice {
                    Text(notice)
                        .font(.appCaption)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(.black.opacity(0.65)))
                        .transition(.opacity)
                        .task(id: notice) {
                            try? await Task.sleep(for: .seconds(3))
                            guard !Task.isCancelled else { return }
                            withAnimation(.easeOut(duration: 0.2)) { viewModel.dismissStageModeNotice() }
                        }
                }
            }
            .padding(.trailing, 16)
            .padding(.top, PlayerCornerControls.titlebarClearance + 16 + 44)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            HoldBoostKeyMonitor(controller: viewModel.holdBoost)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)
            if showShortcutHelp {
                ShortcutHelpPanel(title: "同時再生のショートカット", shortcuts: shortcutList) {
                    showShortcutHelp = false
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
        .ignoresSafeArea()
        .playerChromeActivity(chrome)
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onKeyPress(phases: .down) { press in
            // 拾ったキーのときだけ操作系を出す（無関係なキーで出てくると邪魔になる）。
            let result = handleKeyPress(press: press)
            if result == .handled { chrome.reveal() }
            return result
        }
        .onAppear {
            viewModel.start()
            viewModel.playAll()
            isFocused = true
            chrome.reveal()
        }
        // 一時停止したまま離席したときに画面が点きっぱなしにならないよう、実際の再生状態を
        // コーディネーター（スリープ抑止の持ち主）へ伝える。揃え直しの一瞬の停止は，見張り側の猶予で知らせない（#110）。
        .reportsPlaybackActivity(of: viewModel.players, to: coordinator)
        // コンソールのボタンやスライダーを押すとフォーカスがそちらへ移り、
        // 以降 .onKeyPress が効かなくなる。開閉のたびに本体へ戻しておく。
        .onChange(of: isAudioConsoleVisible) { _, visible in
            isFocused = true
            chrome.setHold(.overlayVisible, visible)
        }
        .onChange(of: showShortcutHelp) { _, shown in
            chrome.setHold(.overlayVisible, shown || isAudioConsoleVisible)
        }
        // 操作系が引っ込んだ時点でポインタは離れているので、そこでキー入力を本体へ戻す。
        .onChange(of: chrome.isShown) { _, shown in
            if !shown { isFocused = true }
        }
        .onChange(of: viewModel.isPlaying) { _, playing in
            isPlayIntended = playing
            chrome.setHold(.paused, !playing)
        }
        .onChange(of: isFocused) { _, focused in
            if !focused { viewModel.holdBoost.interrupt(.focusLost) }
        }
        .onDisappear {
            chrome.cancel()
            viewModel.cleanup()
        }
    }

    @ViewBuilder
    private var grid: some View {
        let players = viewModel.players
        if players.isEmpty {
            Text("再生する動画がありません").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if viewModel.isCompareMode, players.count == 2 {
            CompareWipePlayerView(
                leftPlayer: players[0],
                rightPlayer: players[1],
                leftTitle: viewModel.tileAudio.first?.title ?? "",
                rightTitle: viewModel.tileAudio.dropFirst().first?.title ?? "",
                leftFraction: Bindable(viewModel).compareLeftFraction
            )
        } else {
            VStack(spacing: 2) {
                ForEach(Array(MultiPlayerLayout.rows(for: players.count).enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 2) {
                        ForEach(row, id: \.self) { index in
                            PlayerCellView(
                                player: players[index],
                                badgeNumber: isAudioConsoleVisible || viewModel.isVoiceRadarVisible ? index + 1 : nil,
                                isMuted: viewModel.tileAudio.indices.contains(index)
                                    ? viewModel.tileAudio[index].isMuted
                                    : false,
                                isHighlighted: viewModel.spatialFocusedIndex == index
                            )
                        }
                    }
                }
            }
        }
    }

    /// タイルを並べる領域。オートディレクターが選んだ並びがあればそれで，無ければいつものグリッドで並べる。
    /// 空間フォーカス用に，領域の上のカーソル位置を ViewModel へ渡す（#150 #151）。
    private var stage: some View {
        Group {
            if viewModel.directorLayout != nil {
                directedStage
            } else {
                grid
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .onGeometryChange(for: CGSize.self) { $0.size } action: { stageSize = $0 }
        .onContinuousHover { phase in
            guard case .active(let location) = phase, stageSize.width > 0, stageSize.height > 0 else { return }
            viewModel.updateSpatialFocus(normalizedCursor: CGPoint(
                x: location.x / stageSize.width,
                y: location.y / stageSize.height
            ))
        }
    }

    /// オートディレクターの並び（#151）。話している動画を上に大きく，残りを下の帯に小さく並べる。
    /// 並びが変わるときは，タイルが動いて入れ替わるように見せる。
    private var directedStage: some View {
        let players = viewModel.players
        let frames = viewModel.tileFrames
        return GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                ForEach(players.indices, id: \.self) { index in
                    if frames.indices.contains(index) {
                        let rect = frames[index]
                        PlayerCellView(
                            player: players[index],
                            badgeNumber: isAudioConsoleVisible || viewModel.isVoiceRadarVisible ? index + 1 : nil,
                            isMuted: viewModel.tileAudio.indices.contains(index)
                                ? viewModel.tileAudio[index].isMuted
                                : false,
                            isHighlighted: viewModel.spatialFocusedIndex == index
                        )
                        .frame(
                            width: max(rect.width * proxy.size.width - 2, 1),
                            height: max(rect.height * proxy.size.height - 2, 1)
                        )
                        .position(
                            x: rect.midX * proxy.size.width,
                            y: rect.midY * proxy.size.height
                        )
                    }
                }
            }
        }
        .animation(.easeInOut(duration: 0.35), value: viewModel.directorLayout)
    }

    /// 操作の帯。声紋レーダーを出しているときは，その上にレーンを重ねる（#151）。
    private var controlsWithRadar: some View {
        VStack(spacing: 0) {
            if viewModel.isVoiceRadarVisible {
                MultiViewVoiceRadarPanel(viewModel: viewModel)
                    .padding(.horizontal, 16)
                    .padding(.top, 16)
                    .frame(maxWidth: 1200)
            }
            // 分割比較の間は，配合の操作を操作の帯の上に出す（#138）。
            if viewModel.isCompareMode {
                StemCrossSplitControlView(viewModel: viewModel)
                    .padding(.horizontal, 16)
            }
            controls
        }
    }

    /// M キーで開閉する音声ミキサー。タイルと同じ並びで出すので、
    /// 画面のどの位置の音を触っているのかが見たままで分かる。
    private var audioConsole: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                Label("音声ミキサー", systemImage: "slider.horizontal.3")
                    .font(.appHeadline)
                Spacer()
                Button("全部鳴らす") { viewModel.unmuteAllTiles() }
                    .help("すべてのミュートを解除")
                Button("定位を配置どおりに") { viewModel.resetPansToLayout() }
                    .help("左右の振り分けを，いまのタイル配置から決まる既定値へ戻す")
                Button {
                    withAnimation(.easeOut(duration: 0.18)) { isAudioConsoleVisible = false }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.appTitle)
                        .symbolRenderingMode(.hierarchical)
                }
                .buttonStyle(.plain)
                .help("ミキサーを閉じる（M / Esc）")
            }

            ForEach(Array(MultiPlayerLayout.rows(for: viewModel.players.count).enumerated()), id: \.offset) { _, row in
                HStack(alignment: .top, spacing: 10) {
                    ForEach(row, id: \.self) { index in
                        tileStrip(index)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: 920)
        .playerPanel(cornerRadius: 14)
        .environment(\.colorScheme, .dark)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    @ViewBuilder
    private func tileStrip(_ index: Int) -> some View {
        if viewModel.tileAudio.indices.contains(index) {
            let tile = viewModel.tileAudio[index]
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Text("\(index + 1)")
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(.white.opacity(0.18)))
                    Text(tile.title)
                        .font(.appCaption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                    Button {
                        viewModel.tileAudio[index].isMuted.toggle()
                        viewModel.applyTileAudio(at: index)
                    } label: {
                        Image(systemName: tile.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(width: 18)
                    }
                    .buttonStyle(.plain)
                    .help(tile.isMuted ? "ミュート解除" : "ミュート")
                    .accessibilityLabel("\(index + 1)番を" + (tile.isMuted ? "ミュート解除" : "ミュート"))
                    Button {
                        viewModel.soloTile(at: index)
                    } label: {
                        Text("SOLO").font(.appMicro.weight(.bold))
                    }
                    .buttonStyle(.plain)
                    .help("これだけ鳴らす（他を全部ミュート）")
                    .accessibilityLabel("\(index + 1)番だけ鳴らす")
                }

                HStack(spacing: 6) {
                    Image(systemName: "speaker.wave.1")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Slider(
                        value: Binding(
                            get: { viewModel.tileAudio[index].volume },
                            set: {
                                viewModel.tileAudio[index].volume = $0
                                viewModel.applyTileAudio(at: index)
                            }
                        ),
                        in: 0...1
                    )
                    .controlSize(.mini)
                    .disabled(tile.isMuted)
                    .accessibilityLabel("\(index + 1)番の音量")
                    .accessibilityValue("\(Int((tile.volume * 100).rounded()))パーセント")
                }

                HStack(spacing: 6) {
                    Text("L")
                        .font(.appMicro.weight(.bold))
                        .foregroundStyle(.secondary)
                    Slider(
                        value: Binding(
                            get: { viewModel.tileAudio[index].pan },
                            set: {
                                viewModel.tileAudio[index].pan = $0
                                viewModel.applyTileAudio(at: index)
                            }
                        ),
                        in: -1...1
                    )
                    .controlSize(.mini)
                    // 空間フォーカス中は，定位をカーソルの位置で決める。
                    .disabled(tile.isMuted || viewModel.isSpatialFocusEnabled)
                    .accessibilityLabel("\(index + 1)番の左右バランス")
                    .accessibilityValue(Self.panDescription(tile.pan))
                    Text("R")
                        .font(.appMicro.weight(.bold))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(10)
            .frame(minWidth: 210)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.black.opacity(0.25)))
            .opacity(tile.isMuted ? 0.55 : 1)
        }
    }

    /// 再生・一時停止はここを通す。止めている間は操作系を出したままにしたいので、
    /// 押した意思をここで一元的に反映する（ボタンとキーの両方から呼ぶ）。
    private func togglePlayPause() {
        viewModel.togglePlayPauseAll()
        isPlayIntended.toggle()
        chrome.setHold(.paused, !isPlayIntended)
    }

    private var controls: some View {
        HStack {
            // 通常再生と同じ、白い丸の再生/一時停止ボタン。
            PlayerPlayButton(
                isPlaying: viewModel.isPlaying,
                help: viewModel.isPlaying ? "一時停止（Space）" : "再生（Space）"
            ) {
                togglePlayPause()
            }

            Text(formatTime(viewModel.commonCurrentTime))
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(PlayerChrome.iconMuted)
                .frame(minWidth: 44, alignment: .trailing)
            Slider(value: Bindable(viewModel).commonCurrentTime, in: 0...max(viewModel.commonDuration, 0.1)) { isEditing in
                viewModel.commonSliderEditingChanged(isEditing: isEditing)
            }
            .tint(.white.opacity(0.92))
            .accessibilityLabel("再生位置")
            .accessibilityValue("\(formatTime(viewModel.commonCurrentTime))、全体 \(formatTime(viewModel.commonDuration))")
            Text(formatTime(viewModel.commonDuration))
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(PlayerChrome.iconMuted)
                .frame(minWidth: 44, alignment: .leading)
            stageToggleButtons
            audioAlignmentButton
            compareButton
            rateMenu
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .playerPanel(cornerRadius: 14)
        .environment(\.colorScheme, .dark)
        .padding(16)
        .frame(maxWidth: 1200)
    }

    /// 空間フォーカス（#150）・声紋レーダー・オートディレクター（#151）の入／切。
    @ViewBuilder
    private var stageToggleButtons: some View {
        if viewModel.players.count >= 2 {
            stageToggle(
                title: "空間",
                systemImage: "dot.radiowaves.left.and.right",
                isOn: viewModel.isSpatialFocusEnabled,
                help: viewModel.isSpatialFocusEnabled
                    ? "空間フォーカスを切る"
                    : "空間フォーカス：カーソルのあるタイルへ音を寄せ，ほかのタイルの声を下げる",
                accessibilityLabel: "空間フォーカス"
            ) {
                viewModel.setSpatialFocusEnabled(!viewModel.isSpatialFocusEnabled)
            }
            stageToggle(
                title: "声紋",
                systemImage: "waveform.and.person.filled",
                isOn: viewModel.isVoiceRadarVisible,
                help: viewModel.isVoiceRadarVisible
                    ? "声紋レーダーを隠す"
                    : "声紋レーダー：動画ごとの人の声の大きさをレーンで表示する",
                accessibilityLabel: "声紋レーダー"
            ) {
                viewModel.setVoiceRadarVisible(!viewModel.isVoiceRadarVisible)
            }
            stageToggle(
                title: "自動切替",
                systemImage: "person.2.wave.2",
                isOn: viewModel.isAutoDirectorEnabled,
                help: viewModel.isAutoDirectorEnabled
                    ? "オートディレクターを切る（いつものグリッドに戻す）"
                    : "オートディレクター：話している動画を大きく映し，2 人が同時に話したら 2 分割にする",
                accessibilityLabel: "オートディレクター"
            ) {
                viewModel.setAutoDirectorEnabled(!viewModel.isAutoDirectorEnabled)
            }
        }
    }

    private func stageToggle(
        title: String,
        systemImage: String,
        isOn: Bool,
        help: String,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .semibold))
                Text(title)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(isOn ? Color.accentColor : PlayerChrome.icon)
            .padding(.horizontal, 8)
            .frame(height: 30)
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(isOn ? "入" : "切")
    }

    @ViewBuilder
    private var audioAlignmentButton: some View {
        if viewModel.players.count >= 2 {
            Button {
                if viewModel.audioAlignmentOffsets != nil {
                    viewModel.resetAudioAlignment()
                } else {
                    viewModel.autoAlignByAudio()
                }
            } label: {
                HStack(spacing: 4) {
                    if viewModel.isAligningAudio {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: viewModel.audioAlignmentOffsets != nil ? "waveform.badge.checkmark" : "waveform")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    Text(viewModel.audioAlignmentOffsets != nil ? "同期解除" : "音声同期")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(viewModel.audioAlignmentOffsets != nil ? Color.accentColor : PlayerChrome.icon)
                .padding(.horizontal, 8)
                .frame(height: 30)
            }
            .buttonStyle(.plain)
            .disabled(viewModel.isAligningAudio)
            .help(viewModel.audioAlignmentOffsets != nil ? "音声相関による同期オフセットをリセット" : "音声波形（GCC-PHAT）から開始位置を自動同期")
            .accessibilityLabel(viewModel.audioAlignmentOffsets != nil ? "音声同期を解除" : "音声で自動同期")
        }
    }

    /// 2 本のときだけ出す，分割比較（ステム・クロススプリット，#138）の切り替え。
    @ViewBuilder
    private var compareButton: some View {
        if viewModel.canCompare {
            Button {
                viewModel.setCompareMode(!viewModel.isCompareMode)
                isFocused = true
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "rectangle.split.2x1")
                        .font(.system(size: 12, weight: .semibold))
                    Text(viewModel.isCompareMode ? "比較をやめる" : "分割比較")
                        .font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(viewModel.isCompareMode ? Color.accentColor : PlayerChrome.icon)
                .padding(.horizontal, 8)
                .frame(height: 30)
            }
            .buttonStyle(.plain)
            .help(viewModel.isCompareMode
                ? "並べた表示に戻す"
                : "2本を重ねて境界で見比べる．境界を動かすとボーカルと伴奏の配合も変わる")
            .accessibilityLabel(viewModel.isCompareMode ? "分割比較をやめる" : "分割比較")
        }
    }

    private var rateMenu: some View {
        AppChoiceMenu {
            AppChoicePicker(
                "再生速度",
                selection: Binding(
                    get: { viewModel.playbackRate },
                    set: { viewModel.setPlaybackRate($0) }
                )
            ) {
                ForEach(PlaybackSettings.availableRates, id: \.self) { value in
                    Text(PlaybackSettings.label(forRate: value)).tag(value)
                }
            }
        } label: {
            Text(PlaybackSettings.label(forRate: viewModel.playbackRate))
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(PlayerChrome.icon)
                .padding(.horizontal, 6)
                .frame(height: 30)
        }
        .tint(PlayerChrome.icon)
        .fixedSize()
        .help("再生速度")
        .accessibilityLabel("再生速度")
    }

    /// 同時再生が受け付けるショートカット（判定する順）。消音があり，±15 秒シークはない。
    private static let keyActions: [MediaShortcutAction] = [
        .videoPlayPause,
        .videoToggleMute,
        .videoRandomSeek,
        .videoSeekBack10,
        .videoSeekBack5,
        .videoSeekForward5,
        .videoSeekForward10,
    ]

    /// キー入力の読み取りは共通の `PlayerKeyCommandMapper` で行い，ここでは命令の実行だけをする（#110）。
    private func handleKeyPress(press: KeyPress) -> KeyPress.Result {
        guard let command = PlayerKeyCommandMapper.command(
            for: press, actions: Self.keyActions, handlesAudioConsoleKey: true
        ) else {
            return .ignored
        }
        switch command {
        case .close:
            coordinator.close()
        case .escape:
            // ヘルプ → 音声ミキサー → プレイヤー の順に閉じる。
            if showShortcutHelp {
                showShortcutHelp = false
            } else if isAudioConsoleVisible {
                withAnimation(.easeOut(duration: 0.18)) { isAudioConsoleVisible = false }
            } else {
                coordinator.close()
            }
        case .toggleShortcutHelp:
            showShortcutHelp.toggle()
        case .toggleAudioConsole:
            withAnimation(.easeOut(duration: 0.18)) { isAudioConsoleVisible.toggle() }
        case .jump(let fraction):
            viewModel.seekAll(toPercentage: fraction)
        case .playPause:
            togglePlayPause()
        case .toggleMute:
            viewModel.toggleMuteAllTiles()
        case .randomSeek:
            viewModel.seekAllToRandomTime()
        case .seek(let seconds):
            viewModel.seekAll(by: seconds)
        case .custom:
            // 同時再生に独自の動作は無い（keyActions に無い）。
            return .ignored
        }
        return .handled
    }

    private func formatTime(_ time: Double) -> String {
        let seconds = Int(time)
        guard seconds >= 0 else { return "0:00" }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    /// パン（-1〜1）を，読み上げ用の言葉にする（0 付近は「中央」）。
    nonisolated static func panDescription(_ pan: Float) -> String {
        let centerThreshold: Float = 0.05
        let percent = Int((abs(pan) * 100).rounded())
        if abs(pan) < centerThreshold { return "中央" }
        return pan < 0 ? "左 \(percent)パーセント" : "右 \(percent)パーセント"
    }
}
