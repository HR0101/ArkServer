import AppKit
import Foundation

/// メディア一覧グリッドの選択・フォーカスの状態と，その操作（#110）．
///
/// ライブラリ（お気に入り・履歴・ゴミ箱など），アルバム詳細，フォルダ詳細の 3 つのグリッド画面が，
/// それぞれ同じ選択の規則（クリック・⌘クリック・⇧クリック・矢印キー・操作の対象）を書いていたのを，ここ 1 か所にまとめる．
/// 画面に依存しない値型なので，規則を単体テストで確かめられる．
struct MediaGridSelection: Equatable {
  /// 選択中の項目．
  var selectedIDs: Set<UUID> = []
  /// ⇧クリックで範囲選択するときの起点（最後に単独・⌘で選んだ項目）．
  var anchorID: UUID?
  /// キーボード操作の対象（グリッド全体で 1 つ）．
  var focusedID: UUID?

  var isEmpty: Bool { selectedIDs.isEmpty }
  var count: Int { selectedIDs.count }

  func contains(_ id: UUID) -> Bool { selectedIDs.contains(id) }

  /// 選択を外す（フォーカスは残す）．
  mutating func clear() {
    selectedIDs.removeAll()
  }

  /// 選択と範囲選択の起点を外す（空いている所のクリック）．
  mutating func clearSelectionAndAnchor() {
    selectedIDs.removeAll()
    anchorID = nil
  }

  /// その項目だけを選び，フォーカスと起点もそこに置く．
  mutating func selectOnly(_ id: UUID) {
    selectedIDs = [id]
    anchorID = id
    focusedID = id
  }

  /// セルのクリック．⇧で起点からの範囲を足し，⌘で 1 件を切り替え，修飾キーなしではその 1 件だけにする．
  /// フォーカスは，どの場合もクリックした項目に移す．
  /// ⇧クリックで起点が一覧に無い（絞り込みで消えたなど）ときは，修飾キーなしと同じにする．
  mutating func click(_ id: UUID, in orderedIDs: [UUID], modifiers: NSEvent.ModifierFlags) {
    defer { focusedID = id }
    if modifiers.contains(.shift), let anchorID,
       let anchorIndex = orderedIDs.firstIndex(of: anchorID),
       let currentIndex = orderedIDs.firstIndex(of: id) {
      let range = min(anchorIndex, currentIndex)...max(anchorIndex, currentIndex)
      selectedIDs.formUnion(orderedIDs[range])
    } else if modifiers.contains(.command) {
      if selectedIDs.contains(id) {
        selectedIDs.remove(id)
      } else {
        selectedIDs.insert(id)
        anchorID = id
      }
    } else {
      selectedIDs = [id]
      anchorID = id
    }
  }

  /// セルのメニューなどで操作する対象．複数選択の中の項目なら選択全体，そうでなければその 1 件．
  func targetIDs(for id: UUID) -> [UUID] {
    if selectedIDs.contains(id), selectedIDs.count > 1 { return Array(selectedIDs) }
    return [id]
  }

  /// `targetIDs` と同じ対象を，確認文に出すために表示順の項目で返す．
  func targetItems(for item: VideoItem, in items: [VideoItem]) -> [VideoItem] {
    guard selectedIDs.contains(item.id), selectedIDs.count > 1 else { return [item] }
    return items.filter { selectedIDs.contains($0.id) }
  }

  /// 選択中の項目を，表示順で返す．
  func selectedItems(in items: [VideoItem]) -> [VideoItem] {
    items.filter { selectedIDs.contains($0.id) }
  }

  /// キー操作の対象になる 1 件．フォーカス → 選択の 1 件 → 先頭の順．
  func primaryTarget(in items: [VideoItem]) -> VideoItem? {
    if let focusedID, let item = items.first(where: { $0.id == focusedID }) { return item }
    if let selectedID = selectedIDs.first, let item = items.first(where: { $0.id == selectedID }) { return item }
    return items.first
  }

  /// 何も選んでいないときに，キー操作の対象を選択にする（削除・書き出しなどを選択に対して行うため）．
  mutating func ensureSelectionForPrimaryTarget(in items: [VideoItem]) {
    guard selectedIDs.isEmpty, let item = primaryTarget(in: items) else { return }
    selectOnly(item.id)
  }

  /// フォーカスが一覧に無ければ，先頭を選ぶ．先頭を選んだら true．
  mutating func focusFirstIfNeeded(in items: [VideoItem]) -> Bool {
    if let focusedID, items.contains(where: { $0.id == focusedID }) { return false }
    guard let first = items.first else { return false }
    selectOnly(first.id)
    return true
  }

  /// フォーカスと選択を矢印 1 回ぶん動かし，移動後の項目を返す．端で動けなければ nil で，状態は変えない．
  mutating func moveFocus(
    _ direction: QuickLookPreviewController.NavigationDirection,
    in items: [VideoItem],
    columnCount: Int
  ) -> VideoItem? {
    guard let focusedID,
          let index = items.firstIndex(where: { $0.id == focusedID }),
          let next = MediaGridNavigation.nextIndex(
            from: index, direction: direction, columnCount: columnCount, itemCount: items.count
          ) else { return nil }
    let item = items[next]
    selectOnly(item.id)
    return item
  }
}
