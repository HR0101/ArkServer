import SwiftUI
import Testing
@testable import ArkServer

/// プレイヤーのキー入力を命令にする共通の読み取り（#110）．
/// 実際のショートカットの割り当てに頼らず，「どの動作に当たるか」を差し替えて確かめる．
struct PlayerKeyCommandTests {
  /// 分割再生と同じ受け付け方（±15 秒と消音はない）．
  private let splitActions: [MediaShortcutAction] = [
    .videoPlayPause, .videoRandomSeek, .videoSeekBack10, .videoSeekBack5, .videoSeekForward5, .videoSeekForward10,
  ]

  private func command(
    _ key: KeyEquivalent,
    modifiers: EventModifiers = [],
    actions: [MediaShortcutAction]? = nil,
    hits: Set<MediaShortcutAction> = []
  ) -> PlayerKeyCommand? {
    PlayerKeyCommandMapper.command(key: key, modifiers: modifiers, actions: actions ?? splitActions) { hits.contains($0) }
  }

  @Test("「閉じる」のショートカットは，ほかのどの判定よりも先")
  func closeShortcutWinsFirst() {
    #expect(command("5", hits: [.videoClose]) == .close, "数字キーに割り当てていても閉じる")
    #expect(command(.space, hits: [.videoClose, .videoPlayPause]) == .close)
  }

  @Test("数字キーは 0%〜90% の位置")
  func digitsJumpToFraction() {
    #expect(command("0") == .jump(toFraction: 0))
    #expect(command("3") == .jump(toFraction: 0.3))
    #expect(command("9") == .jump(toFraction: 0.9))
    #expect(command("7", hits: [.videoPlayPause]) == .jump(toFraction: 0.7), "数字はショートカットより先")
  }

  @Test("Esc，?，Option+Space")
  func fixedKeys() {
    #expect(command(.escape) == .escape)
    #expect(command("?") == .toggleShortcutHelp)
    #expect(command(.space, modifiers: .option) == .close)
    #expect(command(.space, modifiers: .option, hits: [.videoPlayPause]) == .close, "Option+Space は再生／一時停止より先")
  }

  @Test("修飾キーなしの Space は，割り当てどおり再生／一時停止")
  func plainSpaceFallsThroughToShortcuts() {
    #expect(command(.space, hits: [.videoPlayPause]) == .playPause)
    #expect(command(.space) == nil)
  }

  @Test("渡した動作だけを受け付け，対応する命令にする")
  func onlyListedActionsAreAccepted() {
    #expect(command("j", hits: [.videoSeekBack10]) == .seek(by: -10))
    #expect(command("l", hits: [.videoSeekForward10]) == .seek(by: 10))
    #expect(command("r", hits: [.videoRandomSeek]) == .randomSeek)
    #expect(command("x", hits: [.videoSeekForward15]) == nil, "分割再生は ±15 秒を受け付けない")
    #expect(command("m", hits: [.videoToggleMute]) == nil, "分割再生は消音を受け付けない")

    let withExtras: [MediaShortcutAction] = [.videoToggleMute, .videoSeekForward15]
    #expect(command("m", actions: withExtras, hits: [.videoToggleMute]) == .toggleMute)
    #expect(command("x", actions: withExtras, hits: [.videoSeekForward15]) == .seek(by: 15))
  }

  @Test("同じキーが複数の動作に当たるときは，渡した順で先のもの")
  func firstListedActionWins() {
    #expect(command("k", hits: [.videoSeekForward5, .videoPlayPause]) == .playPause)
  }

  @Test("どれにも当たらなければ nil（画面は .ignored を返す）")
  func unknownKeyIsIgnored() {
    #expect(command("q") == nil)
  }
}
