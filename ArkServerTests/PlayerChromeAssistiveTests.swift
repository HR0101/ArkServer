import Foundation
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
}
