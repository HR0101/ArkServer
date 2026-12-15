import Foundation
import Observation
import Testing
@testable import ArkServer

/// VoiceOver などの支援技術が使われている間は，プレイヤーの操作バーを自動では隠さない（#26）．
@MainActor
struct PlayerChromeAssistiveTests {
  /// テストごとに「支援技術が有効か」を切り替える入れ物．
  private final class Flag {
    var isActive: Bool
    init(_ isActive: Bool) { self.isActive = isActive }
  }

  /// 条件が満たされるまで，少しずつ待つ（上限つき）．
  private func wait(timeout: TimeInterval = 5, until condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
  }

  @Test func withoutAssistiveTechnologyTheControlsHideWhenThePointerLeaves() async {
    let flag = Flag(false)
    let controller = PlayerChromeController(isAssistiveActive: { flag.isActive }, observesAssistiveChanges: false)
    #expect(controller.isShown)

    controller.pointerLeft()
    #expect(await wait { !controller.isShown }, "比較用: 支援技術が無ければ，ポインタが出たあとに隠れる")
  }

  @Test func withAssistiveTechnologyTheControlsNeverHide() async throws {
    let flag = Flag(true)
    let controller = PlayerChromeController(isAssistiveActive: { flag.isActive }, observesAssistiveChanges: false)

    controller.pointerLeft()
    // 隠す処理が走る時間を十分に与えても，出したままであること。
    try await Task.sleep(for: .milliseconds(300))
    #expect(controller.isShown)
    #expect(controller.isActive)
  }

  @Test func isShownFollowsTheAssistiveStateEvenWhileHidden() async {
    let flag = Flag(false)
    let controller = PlayerChromeController(isAssistiveActive: { flag.isActive }, observesAssistiveChanges: false)
    controller.pointerLeft()
    #expect(await wait { !controller.isShown })

    flag.isActive = true
    #expect(controller.isShown, "隠れたあとに支援技術が有効になったら，すぐ出す扱いになる")
  }

  @Test func turningAssistiveTechnologyOnRevealsHiddenControls() async {
    let flag = Flag(false)
    let controller = PlayerChromeController(isAssistiveActive: { flag.isActive }, observesAssistiveChanges: false)
    controller.pointerLeft()
    #expect(await wait { !controller.isActive })

    flag.isActive = true
    controller.assistiveStateChanged()
    #expect(controller.isActive, "有効になった通知で，隠れていた操作を出し直す")
  }

  // MARK: - 画面への通知（#109: @Observable）

  private final class ChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var changed = false
    var isChanged: Bool { lock.withLock { changed } }
    func markChanged() { lock.withLock { changed = true } }
  }

  /// 画面（body）が「出すかどうか」を読んだときと同じ形で，変更の通知を登録する．
  private func trackIsShown(_ controller: PlayerChromeController) -> ChangeFlag {
    let flag = ChangeFlag()
    withObservationTracking {
      _ = controller.isShown
    } onChange: {
      flag.markChanged()
    }
    return flag
  }

  @Test func autoHideNotifiesTheScreen() async {
    let flag = Flag(false)
    let controller = PlayerChromeController(isAssistiveActive: { flag.isActive }, observesAssistiveChanges: false)
    let shown = trackIsShown(controller)

    controller.pointerLeft()
    #expect(await wait { !controller.isShown })
    #expect(shown.isChanged, "引っ込めたら，操作系を出し分ける画面へ通知される")
  }

  /// 支援技術の状態は追跡できない関数で読むので，以前は objectWillChange.send() で描き直させていた。
  @Test func assistiveStateChangeNotifiesTheScreenEvenWhenAlreadyShown() {
    let flag = Flag(false)
    let controller = PlayerChromeController(isAssistiveActive: { flag.isActive }, observesAssistiveChanges: false)
    #expect(controller.isActive, "作った直後は出ている（isActive は変わらない）")
    let shown = trackIsShown(controller)

    flag.isActive = true
    controller.assistiveStateChanged()

    #expect(shown.isChanged, "出し分けの値が変わらなくても，支援技術の切り替えで描き直させる")
  }

  @Test func holdsNotifyTheScreen() {
    let flag = Flag(false)
    let controller = PlayerChromeController(isAssistiveActive: { flag.isActive }, observesAssistiveChanges: false)
    let shown = trackIsShown(controller)

    controller.setHold(.overlayVisible, true)

    #expect(shown.isChanged)
    #expect(controller.holds.contains(.overlayVisible))
  }

  /// @State は画面を作り直すたびに初期値を作り，すぐ捨てる。捨てた分の時計は何もしない。
  @Test func aDiscardedControllerDoesNothing() async throws {
    weak var discarded: PlayerChromeController?
    do {
      let flag = Flag(false)
      let controller = PlayerChromeController(isAssistiveActive: { flag.isActive }, observesAssistiveChanges: true)
      discarded = controller
      controller.pointerLeft()
    }
    try await Task.sleep(for: .milliseconds(100))
    #expect(discarded == nil, "時計や購読が持ち続けない（弱参照）")
  }
}
