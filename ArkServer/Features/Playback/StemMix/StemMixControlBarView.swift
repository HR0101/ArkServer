import SwiftUI

/// 通常再生のステムミキサーのパネル（#144）：声 / BGM / 環境音のフェーダー、声オートフォーカス、Living Pause。
///
/// 分けた音はまだ無いことが多いので、いまの状態（分離前・分離中・済み・失敗）を必ず添える。
struct StemMixControlBarView: View {
  /// @Observable（#109）。トグルとスライダーの束縛を作るので @Bindable で受け取る。
  @Bindable var session: PlaybackStemMixSession
  let onClose: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 12) {
        Label("ステムミキサー", systemImage: "slider.vertical.3")
          .font(.appCaptionStrong)
        Spacer()
        Button(action: onClose) {
          Image(systemName: "xmark.circle.fill")
            .font(.appTitle)
            .symbolRenderingMode(.hierarchical)
        }
        .buttonStyle(.plain)
        .help("ステムミキサーを閉じる")
        .accessibilityLabel("ステムミキサーを閉じる")
      }

      Toggle("声・BGM・環境音に分ける", isOn: $session.isSeparationEnabled)
        .toggleStyle(AppToggleStyle())
        .controlSize(.small)
        .help("オンにすると，この動画の音を声・BGM・環境音に分け始めます．分けた結果は保存して，次からはすぐ使います")

      StemSeparationStatusView(
        phase: session.mixer.phase,
        isPlayheadReady: session.mixer.isPlayheadReady
      )

      HStack(spacing: 14) {
        fader(title: "声", value: $session.levels.voice)
        fader(title: "BGM", value: $session.levels.bgm)
        fader(title: "環境音", value: $session.levels.ambience)
      }
      .disabled(!session.isSeparationEnabled)

      HStack(spacing: 16) {
        Toggle("声オートフォーカス", isOn: $session.isAutoFocusEnabled)
          .toggleStyle(AppToggleStyle())
          .controlSize(.mini)
          .disabled(!session.isSeparationEnabled)
          .help("話している所では声を少し上げて BGM を下げ，盛り上がる所では音の広がりを大きくします")
        Toggle("余韻ポーズ (Living Pause)", isOn: $session.isLivingPauseEnabled)
          .toggleStyle(AppToggleStyle())
          .controlSize(.mini)
          .help("一時停止中，映像をゆっくり寄せ，止めた所の BGM・環境音を小さくループさせます（音は分け終わった所だけ）")
      }
    }
    .padding(12)
    .playerPanel(cornerRadius: 12)
    .environment(\.colorScheme, .dark)
  }

  private func fader(title: String, value: Binding<Float>) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack {
        Text(title).font(.appMicro)
        Spacer()
        Text("\(Int((value.wrappedValue * 100).rounded()))%")
          .font(.appMicro.monospacedDigit())
          .foregroundStyle(.secondary)
      }
      Slider(value: value, in: 0...1.5)
        .controlSize(.mini)
        .accessibilityLabel("\(title) 音量")
        .accessibilityValue("\(Int((value.wrappedValue * 100).rounded()))パーセント")
    }
  }
}

/// 分離の状態の 1 行（通常再生・分割比較で共通）。
struct StemSeparationStatusView: View {
  let phase: StemPlaybackMixer.Phase
  let isPlayheadReady: Bool
  var title: String?

  var body: some View {
    HStack(spacing: 6) {
      if let title {
        Text(title).font(.appMicro.weight(.bold))
      }
      switch phase {
      case .off:
        Image(systemName: "waveform")
        Text("分けていません（元の音で再生）")
      case .preparing:
        ProgressView().controlSize(.mini)
        Text("分離の準備中…")
      case .separating(let progress):
        ProgressView(value: progress)
          .frame(width: 60)
          .controlSize(.mini)
        Text("分離中 \(Int((progress * 100).rounded()))%・" + (isPlayheadReady ? "この位置は分離済み" : "この位置はまだ元の音"))
      case .ready:
        Image(systemName: "checkmark.circle")
        Text("分離済み")
      case .failed(let message):
        Image(systemName: "exclamationmark.triangle")
        Text(message)
      }
    }
    .font(.appMicro)
    .foregroundStyle(.secondary)
    .lineLimit(1)
    .accessibilityElement(children: .combine)
  }
}
