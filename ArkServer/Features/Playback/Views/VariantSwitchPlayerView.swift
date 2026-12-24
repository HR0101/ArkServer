import AVKit
import SwiftUI

// MARK: - 差分切り替え再生
//
// 同じ尺・同じ動きの差分動画を重ねて置き、完全同期で全部走らせたまま
// 見せる1枚だけを入れ替える。切り替えは「どれを不透明にするか」でしかないので継ぎ目が出ない。
//
// 重ねたビューを `if` で出し分けると、切り替えのたびに AVPlayerView が作り直されて
// 一瞬黒くなる。全部を常に置いたまま `opacity` だけ変えるのが要点。

struct VariantSwitchPlayerView: View {
    @State private var viewModel: VariantSwitchPlayerViewModel
    private let dataManager: LibraryViewModel
    @Environment(PlaybackCoordinator.self) private var coordinator
    /// iPhone のリモコンから差分を差し替えられるようにする．
    @Environment(RemoteVariantSession.self) private var remoteVariantSession
    /// 閉じ方。ウィンドウ全体を占有しているときは省略してコーディネータに任せ、
    /// 「差分動画を探す」の上に重ねているときは、その重なりだけを外すために渡してもらう。
    private let onClose: (() -> Void)?
    @FocusState private var isFocused: Bool
    @State private var showShortcutHelp = false
    @State private var showDeleteConfirmation = false
    /// 操作系の出し入れ（他のプレイヤーと共通）。
    @State private var chrome = PlayerChromeController()
    @AppStorage(MediaShortcutSettings.versionKey) private var shortcutSettingsVersion = 0

    private static let activeTitleWidth: CGFloat = 280

    /// 差分を直接選ぶキー。数字はシークバーの割合ジャンプ（他のプレイヤーと同じ）に使うので、
    /// キーボード上段を左から順に 1本目〜9本目へ割り当てる（本数の上限も 9 本）。
    /// 割り当てを変えて，ほかの操作に使われているキーは，直接選択から外れる（ヘルプも同じ判断で出す）。
    private static func directSelectKey(for index: Int) -> String? {
        let taken = VariantDirectSelect.takenKeys(keysFor: MediaShortcutSettings.keys(for:))
        return VariantDirectSelect.key(forIndex: index, taken: taken)?.uppercased()
    }

    init(
        videos: [VideoItem],
        dataManager: LibraryViewModel,
        alignmentMode: VariantPlaybackAlignmentMode = .sameTime,
        onClose: (() -> Void)? = nil
    ) {
        // 作るだけ（プレイヤーは作らない）。プレイヤーを作るのは画面が出たとき（start）。
        _viewModel = State(
            initialValue: VariantSwitchPlayerViewModel(
                videos: videos,
                dataManager: dataManager,
                alignmentMode: alignmentMode
            )
        )
        self.dataManager = dataManager
        self.onClose = onClose
    }

    private func close() {
        if let onClose { onClose() } else { coordinator.close() }
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            // 操作系は映像の上に重ねる。映像の下に積むと、出入りのたびに映像が伸び縮みしてしまう。
            stack
                .overlay(alignment: .topLeading) {
                    if viewModel.variantCount > 0 {
                        activeBadge
                    }
                }
                .overlay(alignment: .bottom) {
                    if chrome.isShown {
                        controlPanel
                            .playerChromeHoverGuard(chrome)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }

            if chrome.isShown {
                PlayerCornerControls(
                    showShortcutHelp: $showShortcutHelp,
                    volume: Bindable(viewModel).volume,
                    isMuted: Bindable(viewModel).isMuted
                ) {
                    close()
                }
                .playerChromeHoverGuard(chrome)
                .transition(.opacity)
            }

            if showShortcutHelp {
                ShortcutHelpPanel(title: "差分切り替え再生のショートカット", shortcuts: shortcutList) {
                    showShortcutHelp = false
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            HoldBoostIndicatorOverlay(controller: viewModel.holdBoost)
                .padding(.top, PlayerCornerControls.titlebarClearance + 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .allowsHitTesting(false)
            HoldBoostKeyMonitor(controller: viewModel.holdBoost)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .allowsHitTesting(false)

            alignmentOverlay
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        .ignoresSafeArea()
        .playerChromeActivity(chrome)
        .focusable()
        .focusEffectDisabled()
        .focused($isFocused)
        .onKeyPress(phases: .down, action: handleKeyPress)
        .onAppear {
            viewModel.start()
            isFocused = true
            chrome.reveal()
            remoteVariantSession.attach(viewModel)
        }
        // パネルのボタンやスライダーを押すとフォーカスがそちらへ移り、以降 .onKeyPress が
        // 効かなくなる。引っ込んだ時点でポインタは離れているので、そこで本体へ戻す。
        // 出るたびに戻すと、スライダーをドラッグしている最中に奪ってしまう。
        .onChange(of: chrome.isShown) { _, shown in
            if !shown { isFocused = true }
        }
        .onChange(of: showShortcutHelp) { _, shown in
            chrome.setHold(.overlayVisible, shown || viewModel.isDeleteMode)
        }
        // 削除モードの間は、選んだ結果が見えないと話にならないので出したままにする。
        .onChange(of: viewModel.isDeleteMode) { _, active in
            chrome.setHold(.overlayVisible, active || showShortcutHelp)
        }
        .onChange(of: isFocused) { _, focused in
            if !focused { viewModel.holdBoost.interrupt(.focusLost) }
        }
        .sheet(isPresented: $showDeleteConfirmation) {
            MediaDeletionConfirmationSheet(
                items: viewModel.markedItems,
                dataManager: dataManager,
                onMoveToAppTrash: {
                    applyDeletion { dataManager.moveToTrash(videoIDs: $0) }
                },
                onDeleteCompletely: {
                    applyDeletion { dataManager.deleteVideos(videoIDs: $0) }
                },
                onMoveToSystemTrash: {
                    applyDeletion {
                        dataManager.moveMediaFilesToSystemTrash(videoIDs: $0)
                    }
                }
            )
        }
        .onDisappear {
            chrome.cancel()
            remoteVariantSession.detach(viewModel)
            viewModel.cleanup()
        }
        // 一時停止したまま離席したときに画面が点きっぱなしにならないよう、実際の再生状態を
        // コーディネーター（スリープ抑止の持ち主）へ伝える（#110）。
        // 中身で揃える解析の間は，まだ再生していなくても画面を起こしておく（これまでと同じ）。
        // 解析のあとや削除のあとにプレイヤーの組が作り直されると，見張り直す。
        .reportsPlaybackActivity(
            of: viewModel.players,
            to: coordinator,
            isPreparing: viewModel.isAligningByContent
        )
    }

    // MARK: - 映像

    @ViewBuilder
    private var stack: some View {
        if viewModel.showsNothingToPlay {
            Text("再生する動画がありません")
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ZStack {
                ForEach(Array(viewModel.players.enumerated()), id: \.offset) { index, player in
                    PlayerContainerView(
                        player: player,
                        controlsStyle: .none,
                        showsFullScreenToggleButton: false,
                        allowsPictureInPicturePlayback: false
                    )
                    .opacity(index == viewModel.activeIndex ? 1 : 0)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // AVPlayerView 自体には用がない（コントロールは出しておらず、操作はパネルとキーボード）。
            // クリックを AVKit 側へ吸わせないためだけに切る。
            // なお `.onContinuousHover` はこれが無くても届く。AppKit のトラッキング領域は
            // 重なり順で遮られず、mouseMoved は NSHostingView にも配られるため。
            .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var alignmentOverlay: some View {
        if viewModel.isAligningByContent {
            VStack(spacing: 14) {
                ProgressView()
                    .controlSize(.large)
                    .tint(.white)
                Text("映像の共通場面を探しています…")
                    .font(.appHeadline)
                Text("動画全体から複数の類似ポイントを探し，時間の対応表を作成します")
                    .font(.appCaption)
                    .foregroundStyle(.white.opacity(0.7))
            }
            .foregroundStyle(.white)
            .padding(24)
            .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 14))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let message = viewModel.alignmentErrorMessage {
            VStack(spacing: 14) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.appLargeTitle)
                    .foregroundStyle(.yellow)
                Text("内容で位置合わせできませんでした")
                    .font(.appHeadline)
                Text(message)
                    .font(.appBody)
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                HStack {
                    Button("閉じる") { close() }
                        .buttonStyle(AppActionButtonStyle())
                    Button("再試行") { viewModel.retryContentAlignment() }
                        .buttonStyle(AppActionButtonStyle(isPrimary: true))
                }
            }
            .foregroundStyle(.white)
            .padding(24)
            .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 14))
            // 黒い面の上なので，明るい外観のときもピルを黒基調の色で描く（黒地に黒いピルにしない）。
            .environment(\.colorScheme, .dark)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// 操作系が隠れていても，いま見ている差分だけは固定位置で判別できるようにする。
    /// 幅を固定し，タイトル長によってバッジ全体が高速で伸び縮みしないようにする。
    private var activeBadge: some View {
        HStack(spacing: 8) {
            Image(systemName: "eye.fill")
                .font(.appMicro)
                .foregroundStyle(.white.opacity(0.72))
            Text("\(viewModel.activeIndex + 1) / \(viewModel.variantCount)")
                .font(.system(size: 13, weight: .bold).monospacedDigit())
            Text(activeTitle)
                .font(.appCaption)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(width: Self.activeTitleWidth, alignment: .leading)
            if let alignmentSummary = viewModel.alignmentSummary {
                Text(alignmentSummary)
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.7))
            }
            if let normalizationText = viewModel.activeBGMNormalizationText {
                Label(normalizationText, systemImage: "speaker.wave.2.fill")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.7))
            }
            if viewModel.synchronizesSwitchesToBeats {
                Label(
                    viewModel.isAnalyzingBeats
                        ? "拍解析中"
                        : viewModel.isNextSwitchBeatAligned ? "拍同期" : "通常間隔",
                    systemImage: "waveform.path.ecg"
                )
                .font(.appMicro)
                .foregroundStyle(.white.opacity(0.7))
            }
            if let pendingIndex = viewModel.pendingVariantIndex {
                Label(
                    "\(viewModel.manualSwitchGranularity.displayName)で \(pendingIndex + 1) へ",
                    systemImage: "metronome"
                )
                .font(.appMicro)
                .foregroundStyle(.white.opacity(0.85))
            }
            if let vocalTitle = viewModel.vocalLockReferenceTitle {
                Label("音: \(vocalTitle)", systemImage: "music.mic")
                    .font(.appMicro)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 160, alignment: .leading)
                    .foregroundStyle(.white.opacity(0.7))
            }
            if viewModel.isAutoSwitching,
               viewModel.variantCount > 1,
               (viewModel.synchronizesSwitchesToBeats
                || viewModel.minInterval > VariantSwitchSettings.fineIntervalThreshold) {
                Text(String(format: "次まで %.1fs", max(0, viewModel.secondsUntilSwitch)))
                    .font(.system(size: 12).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.7))
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Capsule().fill(.black.opacity(0.42)))
        .overlay(
            Capsule().strokeBorder(.white.opacity(0.12), lineWidth: 1)
        )
        .padding(.top, 14)
        .padding(.leading, 14)
        .allowsHitTesting(false)
    }

    private var activeTitle: String {
        viewModel.variants.indices.contains(viewModel.activeIndex)
            ? viewModel.variants[viewModel.activeIndex].title
            : ""
    }

    // MARK: - 操作パネル

    private var controlPanel: some View {
        VStack(spacing: 10) {
            if viewModel.isDeleteMode { deleteBar }
            variantChips
            HStack(spacing: 12) {
                transportControls
                Divider().frame(height: 22)
                intervalControls
            }
            beatSynchronizationControls
            beatQuantizeControls
            audioNormalizationControls
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .playerPanel(cornerRadius: 14)
        .environment(\.colorScheme, .dark)
        .padding(16)
        .frame(maxWidth: 1200)
    }

    /// 押せば即その差分へ。丸の中は番号ではなく、その差分に割り当たっているキーを出す
    /// （番号を出すと数字キーで飛べると読めてしまうが、数字は割合シークに使っている）。
    private var variantChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(viewModel.variants.enumerated()), id: \.element.id) { index, variant in
                    variantChip(index: index, variant: variant)
                }
            }
            .padding(.vertical, 1)
        }
    }

    @ViewBuilder
    private func variantChip(index: Int, variant: VariantSwitchPlayerViewModel.Variant) -> some View {
        let isActive = index == viewModel.activeIndex
        let isPending = index == viewModel.pendingVariantIndex
        let isMarked = viewModel.markedForDeletionIDs.contains(variant.id)
        HStack(spacing: 6) {
            // 削除モードでも、本体を押せば従来どおり切り替わる。
            // 見比べないと消していいか判断できないので、印付けと切り替えは別の当たり判定にする。
            if viewModel.isDeleteMode {
                Button {
                    viewModel.toggleMark(at: index)
                } label: {
                    Image(systemName: isMarked ? "checkmark.circle.fill" : "circle")
                        .font(.appBody)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, isMarked ? Color.red : Color.secondary)
                }
                .buttonStyle(.plain)
                .help(isMarked ? "削除対象から外す" : "削除対象にする")
            }
            Button {
                viewModel.showVariant(at: index)
            } label: {
                HStack(spacing: 6) {
                    Text(Self.directSelectKey(for: index) ?? "\(index + 1)")
                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                        .frame(width: 18, height: 18)
                        .background(Circle().fill(.white.opacity(0.18)))
                    Text(variant.title)
                        .font(.appCaption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .foregroundStyle(isMarked ? Color.white : Color.primary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(
            Capsule().fill(isMarked ? Color.red.opacity(0.75)
                           : Color.primary.opacity(0.08))
        )
        .overlay {
            // 拍を待っている行き先は点線で囲み，押したことが伝わるようにする。
            if isPending {
                Capsule()
                    .strokeBorder(Color.white.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .overlay(alignment: .bottom) {
            Capsule()
                .fill(isActive ? Color.white.opacity(0.85) : Color.clear)
                .frame(height: 3)
                .padding(.horizontal, 10)
                .offset(y: 3)
        }
        .help(Self.directSelectKey(for: index).map { "\(variant.title)（\($0)）" } ?? variant.title)
    }

    /// 削除モードの帯。何本選んでいるかと、その場での実行・取りやめ。
    private var deleteBar: some View {
        HStack(spacing: 10) {
            Label("削除モード", systemImage: "trash")
                .font(.appCaption.weight(.semibold))
                .foregroundStyle(.red)
            Text("消したい差分に印を付けてください（表示中のものは \(keyLabel(.variantMarkForDeletion))）")
                .font(.appCaption)
                .foregroundStyle(.secondary)
            Spacer()
            Text("\(viewModel.markedForDeletionIDs.count)本を選択中")
                .font(.appCaption.monospacedDigit())
            Button("やめる") { viewModel.isDeleteMode = false }
                .buttonStyle(AppActionButtonStyle())
            Button(role: .destructive) {
                showDeleteConfirmation = true
            } label: {
                Label("削除", systemImage: "trash")
            }
            .buttonStyle(AppActionButtonStyle(isPrimary: true))
            .controlSize(.small)
            .disabled(viewModel.markedForDeletionIDs.isEmpty)
        }
        .padding(.horizontal, 4)
    }

    /// 削除を実行する。見比べる相手がいなくなったらプレイヤーを閉じて一覧へ戻す。
    ///
    /// 先に再生から外してから消す。開いたままのファイルを消しても macOS では問題ないが、
    /// 消してから外すまでの間だけ「もう無いファイルを再生し続けている」状態になる。
    private func applyDeletion(_ delete: ([UUID]) -> Void) {
        let ids = viewModel.markedForDeletionIDs
        guard !ids.isEmpty else { return }
        viewModel.removeVariants(ids: ids)
        delete(Array(ids))
        viewModel.isDeleteMode = false
        if viewModel.variantCount < 2 { close() }
    }

    private var transportControls: some View {
        HStack(spacing: 10) {
            Button(action: viewModel.togglePlayPause) {
                Image(systemName: viewModel.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 15))
                    .frame(width: 18)
            }
            .buttonStyle(.plain)
            .help(viewModel.isPlaying ? "一時停止（Space）" : "再生（Space）")
            .accessibilityLabel(viewModel.isPlaying ? "一時停止" : "再生")

            Button(action: viewModel.showPreviousVariant) {
                Image(systemName: "chevron.left.square")
                    .font(.system(size: 15))
            }
            .buttonStyle(.plain)
            .disabled(viewModel.variantCount < 2)
            .help("前の差分へ（\(keyLabel(.variantPrevious))）")
            .accessibilityLabel("前の差分へ")

            Button(action: viewModel.showRandomVariant) {
                Image(systemName: "shuffle")
                    .font(.system(size: 14))
            }
            .buttonStyle(.plain)
            .disabled(viewModel.variantCount < 2)
            .help("ランダムな差分へ（\(keyLabel(.variantRandom))）")
            .accessibilityLabel("ランダムな差分へ")

            Button(action: viewModel.showNextVariant) {
                Image(systemName: "chevron.right.square")
                    .font(.system(size: 15))
            }
            .buttonStyle(.plain)
            .disabled(viewModel.variantCount < 2)
            .help("次の差分へ（\(keyLabel(.variantNext))）")
            .accessibilityLabel("次の差分へ")

            Button {
                viewModel.isDeleteMode.toggle()
            } label: {
                Image(systemName: viewModel.isDeleteMode ? "trash.fill" : "trash")
                    .font(.appBody)
            }
            .buttonStyle(.plain)
            .foregroundStyle(viewModel.isDeleteMode ? Color.red : Color.primary)
            .help("見比べて要らないと分かったものを選んで消す（\(keyLabel(.variantToggleDeleteMode))）")
            .accessibilityLabel("削除モード")

            Text(formatTime(viewModel.commonCurrentTime))
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(PlayerChrome.iconMuted)
                .frame(minWidth: 44, alignment: .trailing)
            Slider(value: Bindable(viewModel).commonCurrentTime, in: 0...max(viewModel.commonDuration, 0.1)) { isEditing in
                viewModel.sliderEditingChanged(isEditing: isEditing)
            }
            .tint(.white.opacity(0.92))
            .accessibilityLabel("再生位置")
            .accessibilityValue("\(formatTime(viewModel.commonCurrentTime))、全体 \(formatTime(viewModel.commonDuration))")
            .frame(minWidth: 160)
            Text(formatTime(viewModel.commonDuration))
                .font(.system(size: 12, weight: .medium).monospacedDigit())
                .foregroundStyle(PlayerChrome.iconMuted)
                .frame(minWidth: 44, alignment: .leading)
            rateMenu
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

    private var intervalControls: some View {
        HStack(spacing: 10) {
            Toggle(isOn: Bindable(viewModel).isAutoSwitching) {
                Text("自動切り替え").font(.appCaption)
            }
            .toggleStyle(AppToggleStyle())
            .controlSize(.mini)
            .help("一定間隔で差分を自動的に切り替える（\(keyLabel(.variantToggleAuto))）")

            HStack(spacing: 4) {
                Text(viewModel.synchronizesSwitchesToBeats ? "予備間隔" : "間隔")
                    .font(.appCaption)
                    .foregroundStyle(.secondary)
                intervalField(
                    value: viewModel.minInterval,
                    label: "下限の秒数",
                    set: viewModel.setMinInterval
                )
                Text("〜").font(.appCaption).foregroundStyle(.secondary)
                intervalField(
                    value: viewModel.maxInterval,
                    label: "上限の秒数",
                    set: viewModel.setMaxInterval
                )
                Text("秒").font(.appCaption).foregroundStyle(.secondary)
            }
            .opacity(viewModel.isAutoSwitching ? 1 : 0.4)
            .disabled(!viewModel.isAutoSwitching)
            .help(viewModel.synchronizesSwitchesToBeats
                ? "拍解析に失敗した場合だけ，この秒数の範囲で切り替えます．"
                : "この範囲からランダムに選んだ秒数ごとに切り替えます．上下を同じ値にすれば固定間隔です．")

            Toggle(isOn: Bindable(viewModel).avoidsImmediateRepeat) {
                Text("同じものを続けない").font(.appCaption)
            }
            .toggleStyle(AppToggleStyle(isCheckbox: true))
            .controlSize(.mini)
            .help("切り替えたのに同じ差分が選ばれて「何も変わらない」のを防ぎます")
        }
    }

    private var audioNormalizationControls: some View {
        HStack(spacing: 10) {
            Toggle(isOn: Bindable(viewModel).normalizesBGMVolume) {
                Text("BGM音量を揃える")
                    .font(.appCaption.weight(.semibold))
            }
            .toggleStyle(AppToggleStyle())
            .controlSize(.mini)
            .help("BGMだけを分離せず，動画内の音声全体をBGM音量の目安として比較します．大きい動画だけを減衰するため，音割れを防げます．")

            if viewModel.isAnalyzingBGMVolume {
                ProgressView()
                    .controlSize(.small)
                Text("共通場面の音量を解析中…")
                    .font(.appCaption)
                    .foregroundStyle(.secondary)
            } else if let status = viewModel.activeBGMNormalizationText {
                Label(status, systemImage: "waveform")
                    .font(.appCaption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Spacer()
            Text("切り替え時の急な音量差を抑えます")
                .font(.appCaption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 4)
    }

    private var beatSynchronizationControls: some View {
        HStack(spacing: 10) {
            Toggle(isOn: Bindable(viewModel).synchronizesSwitchesToBeats) {
                Text("BGMの拍に合わせる")
                    .font(.appCaption.weight(.semibold))
            }
            .toggleStyle(AppToggleStyle())
            .controlSize(.mini)
            .disabled(!viewModel.isAutoSwitching)
            .help("拍とは音楽の一定の脈，小節とは通常4拍をまとめた区切りです．BPMは1分間の拍数を表します．")

            if viewModel.synchronizesSwitchesToBeats {
                HStack(spacing: 4) {
                    AppChoicePicker(
                        "切り替え",
                        selection: Binding(
                            get: { viewModel.switchQuarterBeats },
                            set: viewModel.setSwitchQuarterBeats
                        )
                    ) {
                        ForEach(
                            VariantSwitchSettings.supportedSwitchQuarterBeats,
                            id: \.self
                        ) { quarterBeats in
                            Text(
                                VariantSwitchSettings.switchStepLabel(
                                    forQuarterBeats: quarterBeats
                                )
                            )
                            .tag(quarterBeats)
                        }
                    }
                    .labelsHidden()

                    .controlSize(.small)
                    .fixedSize()

                    Text("拍ごと")
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                }
                .help("何拍ごとに差分を切り替えるかを選びます．4拍で約1小節，8拍で約2小節，1/2拍・1/4拍は拍と拍のあいだでも切り替えます．")
            }

            if viewModel.isAnalyzingBeats {
                ProgressView()
                    .controlSize(.small)
            }
            if let status = viewModel.beatSynchronizationStatusText {
                Label(status, systemImage: "waveform.path.ecg")
                    .font(.appCaption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            Spacer()
            Text(viewModel.synchronizesSwitchesToBeats
                ? "4拍子の小節先頭を推定し，選んだ拍数ごとに切り替えます（1拍未満も可）"
                : "テンポと小節の区切りを解析してから切り替えます")
                .font(.appCaption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 4)
        .opacity(viewModel.isAutoSwitching ? 1 : 0.5)
    }

    /// 手動切り替えの拍そろえと，歌声の維持 (#140)。
    private var beatQuantizeControls: some View {
        HStack(spacing: 10) {
            Toggle(isOn: Bindable(viewModel).quantizesManualSwitches) {
                Text("手動切り替えを拍にそろえる")
                    .font(.appCaption.weight(.semibold))
            }
            .toggleStyle(AppToggleStyle())
            .controlSize(.mini)
            .help("キーやチップで選んだ差分へ，押した瞬間ではなく次の拍（または小節頭）で切り替えます．拍が分からないときはすぐ切り替えます．")

            if viewModel.quantizesManualSwitches {
                AppChoicePicker(
                    "待つ位置",
                    selection: Bindable(viewModel).manualSwitchGranularity
                ) {
                    ForEach(BeatQuantizeGranularity.allCases, id: \.self) { granularity in
                        Text(granularity.displayName).tag(granularity)
                    }
                }
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()

                if viewModel.isAnalyzingBeats {
                    ProgressView()
                        .controlSize(.small)
                    Text("拍を解析中（その間はすぐ切り替えます）")
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                } else if viewModel.beatAnalysisCompleted, viewModel.detectedBeatCount == 0 {
                    Text("拍を検出できないため，すぐ切り替えます")
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                }
            }

            Divider().frame(height: 18)

            Toggle(isOn: Bindable(viewModel).locksVocalToReference) {
                Text("歌声を維持")
                    .font(.appCaption.weight(.semibold))
            }
            .toggleStyle(AppToggleStyle())
            .controlSize(.mini)
            .help("入れた時点で表示している差分の音を鳴らし続け，切り替えるのは絵だけにします．歌声が途中で途切れたり別の版に入れ替わったりしません．")

            if let vocalTitle = viewModel.vocalLockReferenceTitle {
                Label(vocalTitle, systemImage: "music.mic")
                    .font(.appCaption)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .padding(.horizontal, 4)
    }

    /// 上下限は互いを押し合うので、`Binding` を直に持たせず必ずビューモデルの設定メソッドを通す。
    private func intervalField(
        value: Double,
        label: String,
        set: @escaping (Double) -> Void
    ) -> some View {
        AppNumberStepper(
            onIncrement: {
                set(
                    VariantSwitchSettings.adjustedInterval(
                        value,
                        increasing: true
                    )
                )
            },
            onDecrement: {
                set(
                    VariantSwitchSettings.adjustedInterval(
                        value,
                        increasing: false
                    )
                )
            }
        ) {
            Text(String(format: "%.1f", value))
                .font(.appCaption.monospacedDigit())
                .frame(width: 30, alignment: .trailing)
        }
        .controlSize(.mini)
        .accessibilityLabel(label)
    }

    // MARK: - キーボード

    private var shortcutList: [(key: String, action: String)] {
        _ = shortcutSettingsVersion
        return MediaShortcutSettings.shortcutList(
            for: [
                .videoClose,
                .videoPlayPause,
                .variantNext,
                .variantPrevious,
                .variantRandom,
                .variantToggleAuto,
                .variantToggleDeleteMode,
                .variantMarkForDeletion,
                .videoSeekBack10,
                .videoSeekBack5,
                .videoSeekForward5,
                .videoSeekForward10
            ],
            extraItems: VariantDirectSelect.helpItems(
                taken: VariantDirectSelect.takenKeys(keysFor: MediaShortcutSettings.keys(for:))
            ) + [
                ("0〜9", "0%〜90% の位置へジャンプ"),
                ("Space 長押し", "2倍速で一時再生"),
                ("− / +", "切り替え間隔を調整（0.5秒以下は0.1秒刻み）"),
                ("P", "操作パネルを出しっぱなしにする／自動で隠す"),
                ("マウスを動かす", "隠れている操作パネルを出す（2.5秒後に自動で隠れます）"),
                ("差分の切り替え", "映像に被らないよう，操作パネルは出しません"),
                ("?", "ショートカット一覧を表示"),
                ("Esc", "プレイヤーを閉じる")
            ]
        )
    }

    private func keyLabel(_ action: MediaShortcutAction) -> String {
        _ = shortcutSettingsVersion
        return MediaShortcutSettings.keys(for: action).map(\.displayName).joined(separator: " / ")
    }

    /// 差分切り替えが受け付けるショートカット（判定する順）。
    /// 設定で変えられるキーを先に見る。上段キーへ何かを割り当て直した人が、
    /// 固定割り当ての差分選択（`VariantDirectSelect`）に食われないようにするため。
    /// ランダムな位置と ±15 秒シーク，消音はない。
    private static let keyActions: [MediaShortcutAction] = [
        .variantNext,
        .variantPrevious,
        .variantRandom,
        .variantToggleAuto,
        .variantToggleDeleteMode,
        .variantMarkForDeletion,
        .videoPlayPause,
        .videoSeekBack10,
        .videoSeekBack5,
        .videoSeekForward5,
        .videoSeekForward10,
    ]

    /// キー入力の読み取りは共通の `PlayerKeyCommandMapper` で行い，ここでは命令の実行と，
    /// 差分切り替えだけの固定キー（差分の直接選択，P，−，＋）を見る（#110）。
    private func handleKeyPress(press: KeyPress) -> KeyPress.Result {
        // 差分の切り替え，キーボードによるスキップ，再生・一時停止では操作系を出さない。
        // 見比べながら何度も押す操作なので，そのたびに映像へ被らないようにする。
        var revealsChrome = true
        defer { if revealsChrome { chrome.reveal() } }

        guard let command = PlayerKeyCommandMapper.command(for: press, actions: Self.keyActions) else {
            return handleFixedKey(press, revealsChrome: &revealsChrome)
        }

        switch command {
        case .close:
            close()
        case .escape:
            if showShortcutHelp { showShortcutHelp = false } else { close() }
        case .toggleShortcutHelp:
            showShortcutHelp.toggle()
        case .jump(let fraction):
            // 数字は他のプレイヤーと揃えて割合ジャンプ。差分の直接指定は上段キーへ逃がしてある。
            revealsChrome = false
            viewModel.seek(toPercentage: fraction)
        case .playPause:
            revealsChrome = false
            viewModel.togglePlayPause()
        case .seek(let seconds):
            revealsChrome = false
            viewModel.seek(by: seconds)
        case .custom(.variantNext):
            revealsChrome = false
            viewModel.showNextVariant()
        case .custom(.variantPrevious):
            revealsChrome = false
            viewModel.showPreviousVariant()
        case .custom(.variantRandom):
            revealsChrome = false
            viewModel.showRandomVariant()
        case .custom(.variantToggleAuto):
            viewModel.isAutoSwitching.toggle()
        case .custom(.variantToggleDeleteMode):
            viewModel.isDeleteMode.toggle()
        case .custom(.variantMarkForDeletion):
            // 印を付けるだけなら削除モードに入っていなくても始められるようにする。
            if !viewModel.isDeleteMode { viewModel.isDeleteMode = true }
            viewModel.toggleMarkOnActiveVariant()
        case .randomSeek, .toggleMute, .toggleAudioConsole, .custom:
            // 差分切り替えは受け付けない（keyActions に無く，ミキサーのキーも渡していない）。
            revealsChrome = false
            return .ignored
        }
        return .handled
    }

    /// ショートカットに当たらなかったキー: 差分の直接選択（上段キー），P（操作系の固定），−／＋（間隔）。
    private func handleFixedKey(_ press: KeyPress, revealsChrome: inout Bool) -> KeyPress.Result {
        if let index = VariantDirectSelect.index(
            forKey: pressedLetter(press),
            taken: VariantDirectSelect.takenKeys(keysFor: MediaShortcutSettings.keys(for:))
        ) {
            revealsChrome = false
            viewModel.showVariant(at: index)
            return .handled
        }
        switch press.key {
        case "p", "P":
            chrome.togglePin()
        case "-", "_":
            viewModel.shiftIntervals(increasing: false)
        case "+", "=":
            viewModel.shiftIntervals(increasing: true)
        default:
            // 何にも当たらなかったキーで操作系を出す理由はない。
            revealsChrome = false
            return .ignored
        }
        return .handled
    }

    /// 固定割り当てのキーと突き合わせるための小文字1文字。修飾キー付きは対象外。
    private func pressedLetter(_ press: KeyPress) -> String {
        guard !press.modifiers.contains(.command),
              !press.modifiers.contains(.control),
              !press.modifiers.contains(.option) else { return "" }
        return String(press.key.character).lowercased()
    }

    private func formatTime(_ time: Double) -> String {
        let seconds = Int(time)
        guard seconds >= 0 else { return "0:00" }
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
