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

  // MARK: - 音声ミキサー（同時再生だけ）

  /// 同時再生と同じ受け付け方（消音があり，±15 秒はない）．
  private let multiActions: [MediaShortcutAction] = [
    .videoPlayPause, .videoToggleMute, .videoRandomSeek, .videoSeekBack10, .videoSeekBack5, .videoSeekForward5, .videoSeekForward10,
  ]

  private func multiCommand(
    _ key: KeyEquivalent, modifiers: EventModifiers = [], hits: Set<MediaShortcutAction> = []
  ) -> PlayerKeyCommand? {
    PlayerKeyCommandMapper.command(
      key: key, modifiers: modifiers, actions: multiActions, handlesAudioConsoleKey: true
    ) { hits.contains($0) }
  }

  @Test("⇧M で音声ミキサー．ミキサーを受け付けないプレイヤーでは当たらない")
  func shiftMTogglesAudioConsoleOnlyWhenHandled() {
    #expect(multiCommand("M", modifiers: .shift) == .toggleAudioConsole)
    #expect(command("M", modifiers: .shift) == nil, "分割再生などは，ミキサーのキーを渡さない")
  }

  /// 元の `case "m", "M" where shift` は，`where` が "M" にしか掛からないので，
  /// 修飾キーなしの `m` もミキサーになり，消音（既定キー M）より先に当たる．整理では，この動作をそのまま保つ（#110）．
  @Test("今の動作: 修飾キーなしの m も音声ミキサーで，消音より先に当たる")
  func plainMCurrentlyOpensAudioConsoleBeforeMute() {
    #expect(multiCommand("m", hits: [.videoToggleMute]) == .toggleAudioConsole)
    #expect(multiCommand("M", hits: [.videoToggleMute]) == .toggleMute, "⇧ なしの大文字 M は消音に届く")
  }

  @Test("同時再生の消音は，再生／一時停止の次，ランダムより前に判定する")
  func multiActionOrder() {
    #expect(multiCommand("x", hits: [.videoToggleMute, .videoRandomSeek]) == .toggleMute)
    #expect(multiCommand("x", hits: [.videoPlayPause, .videoToggleMute]) == .playPause)
    #expect(multiCommand(.escape) == .escape)
    #expect(multiCommand("3") == .jump(toFraction: 0.3))
  }

  @Test("どれにも当たらなければ nil（画面は .ignored を返す）")
  func unknownKeyIsIgnored() {
    #expect(command("q") == nil)
  }
}
