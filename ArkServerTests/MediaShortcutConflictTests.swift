import SwiftUI
import Testing
@testable import ArkServer

/// 同じ画面で受け付けるショートカットのキーが重ならないこと（#89）．
/// 手書きの一覧ではなく，実際の既定の割り当て（`defaultKeys`）と，各画面が受け付ける動作を確かめる．
struct MediaShortcutConflictTests {
  @Test("既定の割り当てでは，どのまとまりの中でもキーが重ならない")
  func defaultKeysHaveNoConflicts() {
    for group in MediaShortcutAction.conflictGroups {
      let duplicates = MediaShortcutAction.duplicateKeys(in: group) { $0.defaultKeys }
      #expect(duplicates.isEmpty, "重なっているキー: \(duplicates.sorted())")
    }
  }

  @Test("2 つの動作に同じキーを割り当てると，そのキーを重なりとして返す")
  func reportsDuplicateKey() {
    let keys: [MediaShortcutAction: [MediaShortcutKey]] = [
      .videoToggleMute: [.m],
      .videoToggleMiniPlayer: [.m, MediaShortcutKey(rawValue: "i")],
      .videoCycleRepeat: [MediaShortcutKey(rawValue: "e")],
    ]
    let duplicates = MediaShortcutAction.duplicateKeys(
      in: [.videoToggleMute, .videoToggleMiniPlayer, .videoCycleRepeat]
    ) { keys[$0] ?? [] }
    #expect(duplicates == ["m"])
  }

  @Test("1 つの動作に同じキーが 2 回入っていても，重なりにしない")
  func sameActionTwiceIsNotAConflict() {
    let duplicates = MediaShortcutAction.duplicateKeys(in: [.videoToggleMute]) { _ in [.m, .m] }
    #expect(duplicates.isEmpty)
  }

  @Test("動画と差分切り替えは 1 つのまとまりで見る")
  func videoAndVariantShareAGroup() {
    let group = MediaShortcutAction.conflictGroups.first { $0.contains(.variantNext) }
    #expect(group?.contains(.videoToggleMute) == true)
  }

  @Test("独立ウィンドウが受け付ける動作は，通常再生の動作の中にある（同じキーで同じ動作になる）")
  func detachedWindowUsesVideoActions() {
    for action in DetachedVideoPlayerWindowView.keyActions {
      #expect(MediaShortcutAction.videoActions.contains(action), "\(action) は通常再生に無い")
    }
  }

  @Test("独立ウィンドウでは，ループは「リピート切替」のキー（既定 E）で，L は 5 秒進む")
  func detachedWindowLoopKey() {
    let actions = DetachedVideoPlayerWindowView.keyActions
    func command(_ key: MediaShortcutKey) -> PlayerKeyCommand? {
      PlayerKeyCommandMapper.command(key: KeyEquivalent(Character(key.rawValue)), modifiers: [], actions: actions) {
        $0.defaultKeys.contains(key)
      }
    }
    #expect(command(MediaShortcutKey(rawValue: "e")) == .custom(.videoCycleRepeat))
    #expect(command(.l) == .seek(by: 5))
    #expect(command(.m) == .toggleMute)
  }
}
