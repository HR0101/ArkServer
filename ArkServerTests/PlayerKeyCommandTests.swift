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

  /// 以前は `where` が "M" にしか掛からず，修飾キーなしの `m` でもミキサーが開き，消音に届かなかった．
  @Test("修飾キーなしの M は消音．ミキサーは ⇧ を押しているときだけ")
  func plainMTogglesMuteAndShiftMOpensAudioConsole() {
    #expect(multiCommand("m", hits: [.videoToggleMute]) == .toggleMute)
    #expect(multiCommand("M", hits: [.videoToggleMute]) == .toggleMute, "Caps Lock の大文字も消音")
    #expect(multiCommand("M", modifiers: .shift, hits: [.videoToggleMute]) == .toggleAudioConsole, "⇧M は消音より先にミキサー")
    #expect(multiCommand("m", modifiers: .shift) == .toggleAudioConsole)
  }

  @Test("同時再生の消音は，再生／一時停止の次，ランダムより前に判定する")
  func multiActionOrder() {
    #expect(multiCommand("x", hits: [.videoToggleMute, .videoRandomSeek]) == .toggleMute)
    #expect(multiCommand("x", hits: [.videoPlayPause, .videoToggleMute]) == .playPause)
    #expect(multiCommand(.escape) == .escape)
    #expect(multiCommand("3") == .jump(toFraction: 0.3))
  }

  // MARK: - 差分切り替え（独自の動作）

  /// 差分切り替えと同じ受け付け方．設定で変えられる差分の操作を，再生／一時停止より先に見る．
  private let variantActions: [MediaShortcutAction] = [
    .variantNext, .variantPrevious, .variantRandom, .variantToggleAuto, .variantToggleDeleteMode, .variantMarkForDeletion,
    .videoPlayPause, .videoSeekBack10, .videoSeekBack5, .videoSeekForward5, .videoSeekForward10,
  ]

  @Test("共通の意味が無い動作は .custom になり，渡した順で判定する")
  func playerSpecificActionsBecomeCustom() {
    #expect(command("n", actions: variantActions, hits: [.variantNext]) == .custom(.variantNext))
    #expect(command("x", actions: variantActions, hits: [.variantMarkForDeletion]) == .custom(.variantMarkForDeletion))
    #expect(
      command(.space, actions: variantActions, hits: [.variantToggleAuto, .videoPlayPause]) == .custom(.variantToggleAuto),
      "差分の操作は，再生／一時停止より先"
    )
    #expect(command("r", actions: variantActions, hits: [.videoRandomSeek]) == nil, "差分切り替えはランダムな位置を受け付けない")
  }

  @Test("ショートカットに当たらないキーは nil（差分の直接選択などはプレイヤーが見る）")
  func unmatchedLettersAreLeftToThePlayer() {
    #expect(command("q", actions: variantActions) == nil)
    #expect(command("p", actions: variantActions) == nil)
  }

  @Test("数字キーは 0〜9 だけ．10 以上の数を持つ文字は位置の移動にしない")
  func onlySingleDigitsJump() {
    #expect(command("Ⅻ") == nil, "「Ⅻ」の wholeNumberValue は 12")
    #expect(command("9") == .jump(toFraction: 0.9))
  }

  // MARK: - 通常再生（数字キーを扱わない）

  /// 通常再生と同じ受け付け方の一部．数字キーはウィンドウのキー監視（DigitSeekDetector）が先に受け取る．
  private let singleActions: [MediaShortcutAction] = [
    .videoPlayPause, .videoPreviousItem, .videoNextItem, .videoRandomSeek, .videoSeekBack15, .videoSeekForward15,
    .videoVolumeUp, .videoVolumeDown, .videoToggleMute, .videoToggleFavorite,
  ]

  private func singleCommand(
    _ key: KeyEquivalent, modifiers: EventModifiers = [], hits: Set<MediaShortcutAction> = []
  ) -> PlayerKeyCommand? {
    PlayerKeyCommandMapper.command(
      key: key, modifiers: modifiers, actions: singleActions, handlesDigitKeys: false
    ) { hits.contains($0) }
  }

  @Test("数字キーを扱わない指定では，数字は位置の移動にせず，ショートカットへ進む")
  func digitsCanBeLeftToAnotherHandler() {
    #expect(singleCommand("3") == nil, "通常再生の数字は DigitSeekDetector が受け取る")
    #expect(singleCommand("3", modifiers: .option) == nil)
    #expect(singleCommand("3", hits: [.videoToggleFavorite]) == .custom(.videoToggleFavorite), "数字に割り当てたショートカットは届く（これまでと同じ）")
    #expect(singleCommand("3", hits: [.videoClose]) == .close)
  }

  @Test("通常再生だけの動作は .custom．消音は共通の命令．並べた順で判定する")
  func singlePlayerActions() {
    #expect(singleCommand("n", hits: [.videoNextItem]) == .custom(.videoNextItem))
    #expect(singleCommand(".", hits: [.videoVolumeUp]) == .custom(.videoVolumeUp))
    #expect(singleCommand("m", hits: [.videoToggleMute]) == .toggleMute)
    #expect(singleCommand("m", modifiers: .shift, hits: [.videoToggleMute]) == .toggleMute, "ミキサーのキーは渡していない")
    #expect(singleCommand("x", hits: [.videoSeekForward15, .videoVolumeUp]) == .seek(by: 15), "シークは音量より先")
    #expect(singleCommand(.space, hits: [.videoPlayPause, .videoPreviousItem]) == .playPause)
  }

  @Test("どれにも当たらなければ nil（画面は .ignored を返す）")
  func unknownKeyIsIgnored() {
    #expect(command("q") == nil)
  }
}
