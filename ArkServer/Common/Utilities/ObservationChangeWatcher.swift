import Combine
import Observation

/// `@Observable` の値を見張り，変わるたびに `onChange` を呼ぶ（#109）．
///
/// `ObservableObject` の `$値.sink { … }` を置き換えるためのもの．`withObservationTracking` は 1 回変わると
/// 見張りが外れるので，呼ぶたびに見張り直す．`@Published` の購読と同じく，**見張り始めた時点で 1 回**呼ぶ．
///
/// `onChange` は，値が書き換わったあと（次のメインのループ）で呼ぶ．`withObservationTracking` の通知は
/// 書き換えの直前に届くので，その場で読むと古い値になるため（`@Published` の sink を `Task` で包んでいたのと同じ）．
/// 返す `AnyCancellable` を捨てる（`removeAll()` など）と，見張りをやめる．
@MainActor
enum ObservationChangeWatcher {
  static func watch(
    _ read: @escaping @MainActor () -> Void,
    onChange: @escaping @MainActor () -> Void
  ) -> AnyCancellable {
    let active = LockedBox(true)
    let state = State(read: read, onChange: onChange, active: active)
    Task { @MainActor in
      guard active.value else { return }
      state.onChange()
    }
    state.register()
    // 見張りの中身（state）は，この AnyCancellable が持ち続ける（見張り直しの呼び出しは弱参照なので，
    // ほかに持ち主がいないと，最初の変更で止まってしまう）。
    // 捨てた時点ですぐ止める（どのスレッドから捨てられても，待っている呼び出しを走らせない）。
    return AnyCancellable {
      active.value = false
      withExtendedLifetime(state) {}
    }
  }

  @MainActor
  private final class State {
    let read: @MainActor () -> Void
    let onChange: @MainActor () -> Void
    let active: LockedBox<Bool>

    init(read: @escaping @MainActor () -> Void, onChange: @escaping @MainActor () -> Void, active: LockedBox<Bool>) {
      self.read = read
      self.onChange = onChange
      self.active = active
    }

    func register() {
      guard active.value else { return }
      withObservationTracking {
        read()
      } onChange: { [weak self] in
        Task { @MainActor [weak self] in
          guard let self, self.active.value else { return }
          self.onChange()
          self.register()
        }
      }
    }
  }
}
