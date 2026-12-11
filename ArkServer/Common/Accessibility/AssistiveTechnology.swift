import AppKit
import Combine

/// VoiceOver やスイッチコントロールが使われているか（#26）．
///
/// プレイヤーの操作バーは，ポインタを動かしている間だけ出して，しばらくすると隠します．
/// VoiceOver などでは，ポインタを動かさずに操作するので，隠れた操作は読み上げられず，操作もできません．
/// そのため，これらが使われている間は，操作バーを自動では隠しません．
enum AssistiveTechnology {
  /// いま，VoiceOver かスイッチコントロールが有効か．
  @MainActor static var isActive: Bool {
    NSWorkspace.shared.isVoiceOverEnabled || NSWorkspace.shared.isSwitchControlEnabled
  }

  /// 有効・無効が切り替わったときに通知する（現在の値は，`isActive` で読み直す）．
  @MainActor static var didChange: AnyPublisher<Void, Never> {
    Publishers.Merge(
      NSWorkspace.shared.publisher(for: \.isVoiceOverEnabled, options: []).map { _ in () },
      NSWorkspace.shared.publisher(for: \.isSwitchControlEnabled, options: []).map { _ in () }
    )
    .receive(on: DispatchQueue.main)
    .eraseToAnyPublisher()
  }
}
