import SwiftUI

/// 分割比較のステム・クロススプリットの操作（#138）：分けた音を使うか、配合モード、2 本の分離の状態。
struct StemCrossSplitControlView: View {
  /// @Observable（#109）。トグルとピッカーの束縛を作るので @Bindable で受け取る。
  @Bindable var viewModel: MultiVideoPlayerViewModel

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 12) {
        Label("ステム・クロススプリット", systemImage: "rectangle.split.2x1")
          .font(.appCaptionStrong)
        Spacer()
        Toggle("ボーカルと伴奏に分ける", isOn: $viewModel.isCompareStemEnabled)
          .toggleStyle(AppToggleStyle())
          .controlSize(.mini)
          .help("オンにすると，2本の音をボーカルと伴奏に分け始めます．分けた結果は保存して，次からはすぐ使います")
      }

      Picker("配合モード", selection: $viewModel.crossSplitMode) {
        ForEach(StemCrossSplitMode.allCases, id: \.self) { mode in
          Text(mode.displayName).tag(mode)
        }
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .controlSize(.small)
      .disabled(!viewModel.isCompareStemEnabled)

      ForEach(Array(viewModel.stemMixers.enumerated()), id: \.offset) { index, mixer in
        StemSeparationStatusView(
          phase: mixer.phase,
          isPlayheadReady: mixer.isPlayheadReady,
          title: "\(index + 1)"
        )
      }

      Text(noteText)
        .font(.appMicro)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(12)
    .frame(maxWidth: 560)
    .playerPanel(cornerRadius: 12)
    .environment(\.colorScheme, .dark)
  }

  private var noteText: String {
    if !viewModel.isCompareStemEnabled {
      return "境界を動かすと，見えている割合に合わせて2本の音が入れ替わります．"
    }
    if viewModel.crossSplitMode != .blend && !viewModel.areBothStemsPlayable {
      // 片方が元の音のままだと，消したはずの歌が混ざって二重に聞こえるので，両方そろうまで効かせない。
      return "ボーカル固定は，2本ともこの位置の分離が済むと効きます．それまでは元の音を配合しています．"
    }
    return "境界を動かすと，ボーカルと伴奏の配合が連続して変わります．"
  }
}
