import SwiftUI

/// プレイヤーのキー操作を，プレイヤーに依存しない「命令」に直したもの（#110）．
///
/// 分割・スライドショー・同時再生・差分切り替えの各プレイヤーは，キー入力の読み取り方
/// （閉じる，数字キー，Esc，`?`，Option+Space，再生／一時停止，シーク）が同じだった．
/// 読み取りはここ 1 か所にまとめ，各プレイヤーには，命令の実行だけを残す．
enum PlayerKeyCommand: Equatable {
  /// プレイヤーを閉じる（「閉じる」のショートカット，または Option+Space）．
  case close
  /// Esc．ヘルプやパネルを先に閉じるかどうかは，プレイヤーごとに決める．
  case escape
  /// `?`: ショートカット一覧の表示を切り替える．
  case toggleShortcutHelp
  /// 数字キー: 0〜9 を 0%〜90% の位置にする．
  case jump(toFraction: Double)
  case playPause
  case randomSeek
  /// 秒数だけシークする（負なら戻す）．
  case seek(by: Double)
  case toggleMute
  /// 音声ミキサー（同時再生だけ）の表示を切り替える．
  case toggleAudioConsole
  /// そのプレイヤーだけのショートカット（差分切り替えの「次の差分」など）．実行はプレイヤーが決める．
  case custom(MediaShortcutAction)
}

enum PlayerKeyCommandMapper {
  /// プレイヤーが受け付けるショートカットの動作と，その命令．
  /// プレイヤーごとに受け付ける動作が違う（±15 秒はスライドショーだけ，消音は同時再生だけ，など）ので，
  /// 判定する動作は呼び出し側が順番どおりに渡す．
  /// 共通の意味が無い動作は `.custom` にして，プレイヤーに任せる．
  static func command(for action: MediaShortcutAction) -> PlayerKeyCommand {
    switch action {
    case .videoPlayPause: return .playPause
    case .videoRandomSeek: return .randomSeek
    case .videoToggleMute: return .toggleMute
    case .videoSeekBack15: return .seek(by: -15)
    case .videoSeekBack10: return .seek(by: -10)
    case .videoSeekBack5: return .seek(by: -5)
    case .videoSeekForward5: return .seek(by: 5)
    case .videoSeekForward10: return .seek(by: 10)
    case .videoSeekForward15: return .seek(by: 15)
    default: return .custom(action)
    }
  }

  /// キー入力を命令にする．どれにも当たらなければ nil．
  ///
  /// 判定の順番は，各プレイヤーが書いていた順のまま:
  /// 「閉じる」のショートカット → 数字キー → Esc / `?` / Option+Space → `actions` の順．
  /// （差分切り替えは Esc などを数字より先に見ていたが，当たるキーが重ならないので，結果は同じ．）
  /// どれにも当たらなければ nil．プレイヤー独自の固定キー（差分の直接選択など）は，nil のあとにプレイヤーが見る．
  /// - Parameters:
  ///   - actions: このプレイヤーが受け付けるショートカットの動作（判定する順）．
  ///   - matches: その動作のショートカットに，このキーが当たるか（`MediaShortcutSettings.matches`）．
  ///   - handlesAudioConsoleKey: 音声ミキサーのキーを受け付けるか（同時再生だけ）．
  static func command(
    key: KeyEquivalent,
    modifiers: EventModifiers,
    actions: [MediaShortcutAction],
    handlesAudioConsoleKey: Bool = false,
    matches: (MediaShortcutAction) -> Bool
  ) -> PlayerKeyCommand? {
    if matches(.videoClose) { return .close }

    // 0〜9 だけ（`wholeNumberValue` は「Ⅻ」などで 10 以上も返すため）．
    if let digit = key.character.wholeNumberValue, (0...9).contains(digit) {
      return .jump(toFraction: Double(digit) / 10.0)
    }
    switch key {
    case .escape:
      return .escape
    case "?":
      return .toggleShortcutHelp
    case _ where handlesAudioConsoleKey && isAudioConsoleKey(key, modifiers: modifiers):
      return .toggleAudioConsole
    case .space where modifiers.contains(.option):
      return .close
    default:
      break
    }

    for action in actions where matches(action) {
      return command(for: action)
    }
    return nil
  }

  /// 音声ミキサーのキーか．
  ///
  /// 同時再生が元々書いていた `case "m", "M" where press.modifiers.contains(.shift)` と同じ判定にしている．
  /// Swift では `where` が最後の `"M"` にしか掛からないため，**修飾キーなしの `m` もここに当たる**
  /// （ヘルプの表記は「⇧M でミキサー，M で消音」だが，実際は `m` でもミキサーが開き，消音の既定キー `M` は届かない）．
  /// この PR は整理だけなので動作を変えず，直すかどうかは別に決める．
  static func isAudioConsoleKey(_ key: KeyEquivalent, modifiers: EventModifiers) -> Bool {
    key == "m" || (key == "M" && modifiers.contains(.shift))
  }

  /// `KeyPress` から命令にする（画面で使う形）．
  static func command(
    for press: KeyPress,
    actions: [MediaShortcutAction],
    handlesAudioConsoleKey: Bool = false
  ) -> PlayerKeyCommand? {
    command(key: press.key, modifiers: press.modifiers, actions: actions, handlesAudioConsoleKey: handlesAudioConsoleKey) {
      MediaShortcutSettings.matches($0, press: press)
    }
  }
}
