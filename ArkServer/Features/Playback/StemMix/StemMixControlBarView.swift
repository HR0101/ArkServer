import SwiftUI

/// Voice / BGM / Ambience 3 ステムフェーダー・Auto-Focus・Living Pause・クロススプリット操作パネル（#138 / #144）。
struct StemMixControlBarView: View {
  @Binding var levels: StemFaderLevels
  @Binding var autoFocusEnabled: Bool
  @Binding var crossSplitMode: StemCrossSplitMode
  /// @Observable（#109）。トグルの束縛を作るので @Bindable で受け取る。
  @Bindable var livingPause: LivingPauseController

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 12) {
        Label("ステムミキサー", systemImage: "slider.vertical.3")
          .font(.appCaptionStrong)
        Spacer()
        Toggle("声オートフォーカス", isOn: $autoFocusEnabled)
          .toggleStyle(AppToggleStyle())
          .controlSize(.mini)
        Toggle("余韻ポーズ (Living Pause)", isOn: $livingPause.isEnabled)
          .toggleStyle(AppToggleStyle())
          .controlSize(.mini)
      }

      HStack(spacing: 14) {
        fader(title: "声", value: $levels.voice)
        fader(title: "BGM", value: $levels.bgm)
        fader(title: "環境音", value: $levels.ambience)
      }

      Picker("比較ミックスモード", selection: $crossSplitMode) {
        ForEach(StemCrossSplitMode.allCases, id: \.self) { mode in
          Text(mode.displayName).tag(mode)
        }
      }
      .pickerStyle(.segmented)
      .controlSize(.small)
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
    }
  }
}
