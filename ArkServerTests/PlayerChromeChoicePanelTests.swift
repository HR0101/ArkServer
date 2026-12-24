import Foundation
import Testing
@testable import ArkServer

/// 操作の帯から開いた選択パネル（再生速度など）が出ている間は，帯を引っ込めない．
/// 引っ込めると帯ごとパネルが閉じ，カーソルをパネルへ動かしただけで消えてしまう．
@MainActor
struct PlayerChromeChoicePanelTests {
  /// 条件が満たされるまで，少しずつ待つ（上限つき）．
  private func wait(timeout: TimeInterval = 5, until condition: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() && Date() < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
  }

  private func makeController() -> PlayerChromeController {
    PlayerChromeController(isAssistiveActive: { false }, observesAssistiveChanges: false)
  }

  @Test func whilePanelIsOpenPointerLeavingDoesNotHide() async throws {
    let controller = makeController()
    controller.setHold(.choicePanelOpen, true)

    // カーソルがパネル（別ウィンドウ）へ移ると，プレイヤーからは出ていったように見える．
    controller.pointerLeft()
    try await Task.sleep(for: .milliseconds(300))
    #expect(controller.isShown)
    #expect(controller.isActive)
  }

  @Test func closingPanelRestartsTimerInsteadOfHidingImmediately() async throws {
    let controller = makeController()
    controller.setHold(.choicePanelOpen, true)
    controller.pointerLeft()

    controller.setHold(.choicePanelOpen, false)
    // 閉じた直後は出たまま（引っ込めるまでの時計を測り直す）．
    try await Task.sleep(for: .milliseconds(300))
    #expect(controller.isShown, "閉じた瞬間には引っ込めない")

    // 時計が尽きたら，いつもどおり引っ込む．
    #expect(await wait(timeout: PlayerChromeController.autoHideSeconds + 3) { !controller.isShown })
  }

  @Test func panelPreferenceIsOpenWhenAnyPanelIsOpen() {
    var value = AppChoicePanelOpenKey.defaultValue
    #expect(value == false)
    AppChoicePanelOpenKey.reduce(value: &value) { false }
    #expect(value == false)
    AppChoicePanelOpenKey.reduce(value: &value) { true }
    #expect(value == true)
    AppChoicePanelOpenKey.reduce(value: &value) { false }
    #expect(value == true, "ほかのパネルが閉じていても，1 つ開いていれば開いている扱い")
  }
}
