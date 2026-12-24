import AVKit
import SwiftUI

/// 独立再生ウィンドウ内の動画プレイヤー画面（#124）。
struct DetachedVideoPlayerWindowView: View {
  @State private var viewModel: DetachedVideoPlayerViewModel
  @State private var isHovering = false
  @State private var isEditingSlider = false
  /// 操作の帯から開いた選択パネルが出ているか。パネルは別ウィンドウに出るので，カーソルをそちらへ
  /// 動かすと帯の外へ出たことになる。出ている間は帯を引っ込めない（引っ込めるとパネルも閉じる）。
  @State private var isChoicePanelOpen = false
  @FocusState private var isFocused: Bool

  init(request: DetachedPlaybackRequest) {
    // 作るだけ（プレイヤーを作るのは，画面が出たときの setupPlayer）。
    _viewModel = State(initialValue: DetachedVideoPlayerViewModel(request: request))
  }

  private var showsControls: Bool {
    isHovering || !viewModel.isPlaying || isEditingSlider || isChoicePanelOpen
  }

  var body: some View {
    ZStack(alignment: .bottom) {
      Color.black.ignoresSafeArea()

      if let player = viewModel.player {
        DetachedPlayerSurfaceView(
          player: player,
          videoGravity: viewModel.videoGravity
        )
        .ignoresSafeArea()
      }

      if showsControls {
        controlsBar
          .padding(16)
          .transition(.move(edge: .bottom).combined(with: .opacity))
      }
    }
    .navigationTitle(viewModel.request.title)
    .focusable()
    .focusEffectDisabled()
    .focused($isFocused)
    .onHover { hovering in
      withAnimation(.easeOut(duration: 0.16)) {
        isHovering = hovering
      }
    }
    .onAppChoicePanelChange { isChoicePanelOpen = $0 }
    .onKeyPress(phases: .down) { press in
      handleKeyPress(press)
    }
    .onAppear {
      viewModel.setupPlayer()
      isFocused = true
    }
    .onDisappear {
      viewModel.cleanup()
    }
  }

  private var controlsBar: some View {
    HStack(spacing: 10) {
      PlayerPlayButton(
        isPlaying: viewModel.isPlaying,
        help: "\(viewModel.isPlaying ? "一時停止" : "再生")（\(Self.keyLabel(.videoPlayPause))）"
      ) {
        viewModel.togglePlayPause()
      }

      Text(formatClock(viewModel.currentTime))
        .font(.system(size: 12, weight: .medium).monospacedDigit())
        .foregroundStyle(PlayerChrome.iconMuted)
        .frame(minWidth: 44, alignment: .trailing)

      Slider(
        value: Binding(
          get: { viewModel.currentTime },
          set: { viewModel.seek(toSeconds: $0) }
        ),
        in: 0...max(viewModel.duration, 0.1)
      ) { editing in
        isEditingSlider = editing
      }
      .tint(.white.opacity(0.92))
      .accessibilityLabel("再生位置")

      Text(formatClock(viewModel.duration))
        .font(.system(size: 12, weight: .medium).monospacedDigit())
        .foregroundStyle(PlayerChrome.iconMuted)
        .frame(minWidth: 44, alignment: .leading)

      Button {
        viewModel.toggleMute()
      } label: {
        Image(systemName: viewModel.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(PlayerChrome.icon)
          .frame(width: 24, height: 24)
      }
      .buttonStyle(.plain)
      .help("ミュート切替（\(Self.keyLabel(.videoToggleMute))）")
      .accessibilityLabel(viewModel.isMuted ? "ミュート解除" : "ミュート")

      Slider(value: Bindable(viewModel).volume, in: 0...1)
        .frame(width: 68)
        .controlSize(.mini)
        .disabled(viewModel.isMuted)
        .accessibilityLabel("音量")

      AppChoiceMenu {
        AppChoicePicker(
          "再生速度",
          selection: Binding(
            get: { viewModel.playbackRate },
            set: { viewModel.setPlaybackRate($0) }
          )
        ) {
          ForEach(PlaybackSettings.availableRates, id: \.self) { rate in
            Text(PlaybackSettings.label(forRate: rate)).tag(rate)
          }
        }
      } label: {
        Text(PlaybackSettings.label(forRate: viewModel.playbackRate))
          .font(.system(size: 12, weight: .medium).monospacedDigit())
          .foregroundStyle(PlayerChrome.icon)
          .padding(.horizontal, 6)
          .frame(height: 28)
      }
      .tint(PlayerChrome.icon)
      .fixedSize()
      .help("再生速度")

      Button {
        viewModel.toggleLoop()
      } label: {
        Image(systemName: "repeat")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(viewModel.isLoopEnabled ? Color.accentColor : PlayerChrome.iconMuted)
          .frame(width: 26, height: 26)
      }
      .buttonStyle(.plain)
      .help("ループ再生切替（\(Self.keyLabel(.videoCycleRepeat))）")
      .accessibilityLabel("ループ再生")

      Button {
        viewModel.toggleFillsScreen()
      } label: {
        Image(systemName: viewModel.fillsScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
          .font(.system(size: 12, weight: .semibold))
          .foregroundStyle(viewModel.fillsScreen ? Color.accentColor : PlayerChrome.iconMuted)
          .frame(width: 26, height: 26)
      }
      .buttonStyle(.plain)
      .help("画面に合わせる／拡大表示（\(Self.keyLabel(.videoToggleFillScreen))）")
      .accessibilityLabel("拡大表示切替")
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .playerPanel(cornerRadius: 14)
    .environment(\.colorScheme, .dark)
    .frame(maxWidth: 920)
  }

  /// この画面で受け付けるショートカット（判定する順）（#89）．
  /// キーは通常再生と同じ設定（`MediaShortcutSettings`）を使うので，同じキーが画面によって別の動作になることはない．
  /// 一覧が無いので「前／次の項目」は受け付けず，←→ は下の固定キーで ±5 秒にする．
  /// ループは，通常再生の「リピート切替」（既定 E）に当てる．
  static let keyActions: [MediaShortcutAction] = [
    .videoPlayPause,
    .videoSeekBack15,
    .videoSeekBack10,
    .videoSeekBack5,
    .videoSeekForward5,
    .videoSeekForward10,
    .videoSeekForward15,
    .videoVolumeUp,
    .videoVolumeDown,
    .videoToggleMute,
    .videoCycleRepeat,
    .videoToggleFillScreen,
  ]

  /// ボタンのヘルプに出すキー（設定で変えたキーを出す）．
  private static func keyLabel(_ action: MediaShortcutAction) -> String {
    MediaShortcutSettings.keys(for: action).map(\.displayName).joined(separator: " / ")
  }

  private func handleKeyPress(_ press: KeyPress) -> KeyPress.Result {
    guard let command = PlayerKeyCommandMapper.command(for: press, actions: Self.keyActions) else {
      return handleFixedKey(press)
    }
    switch command {
    case .playPause:
      viewModel.togglePlayPause()
    case .seek(let seconds):
      viewModel.seek(by: seconds)
    case .jump(let fraction):
      viewModel.seek(toSeconds: viewModel.duration * fraction)
    case .toggleMute:
      viewModel.toggleMute()
    case .custom(.videoVolumeUp):
      viewModel.adjustVolume(by: 0.1)
    case .custom(.videoVolumeDown):
      viewModel.adjustVolume(by: -0.1)
    case .custom(.videoCycleRepeat):
      viewModel.toggleLoop()
    case .custom(.videoToggleFillScreen):
      viewModel.toggleFillsScreen()
    case .close, .escape, .toggleShortcutHelp, .randomSeek, .toggleAudioConsole, .custom:
      // ウィンドウはタイトルバーで閉じる．ヘルプ・ランダム位置・ミキサーはこの画面に無い．
      return .ignored
    }
    return .handled
  }

  /// 設定に無い固定キー．←→ は ±5 秒（一覧が無いので，前／次の項目の代わり）．
  private func handleFixedKey(_ press: KeyPress) -> KeyPress.Result {
    guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
    switch press.key {
    case .leftArrow:
      viewModel.seek(by: -5)
    case .rightArrow:
      viewModel.seek(by: 5)
    default:
      return .ignored
    }
    return .handled
  }

  private func formatClock(_ seconds: Double) -> String {
    guard seconds.isFinite, seconds >= 0 else { return "0:00" }
    let total = Int(seconds)
    return String(format: "%d:%02d", total / 60, total % 60)
  }
}

private struct DetachedPlayerSurfaceView: NSViewRepresentable {
  let player: AVPlayer
  let videoGravity: AVLayerVideoGravity

  func makeNSView(context: Context) -> AVPlayerView {
    let view = AVPlayerView()
    view.controlsStyle = .none
    view.showsFullScreenToggleButton = false
    view.allowsPictureInPicturePlayback = true
    view.videoGravity = videoGravity
    view.player = player
    return view
  }

  func updateNSView(_ nsView: AVPlayerView, context: Context) {
    if nsView.player !== player {
      nsView.player = player
    }
    if nsView.videoGravity != videoGravity {
      nsView.videoGravity = videoGravity
    }
  }
}
