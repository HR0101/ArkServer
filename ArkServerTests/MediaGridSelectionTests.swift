import AppKit
import Foundation
import Testing
@testable import ArkServer

/// 3 つのグリッド画面で共通の，選択・フォーカスの規則（#110）．
struct MediaGridSelectionTests {
  private func makeItems(_ count: Int) -> [VideoItem] {
    (0..<count).map { index in
      VideoItem(
        id: UUID(), originalFilename: "\(index).mp4", internalFilename: "\(index).mp4", duration: 10,
        importDate: Date(timeIntervalSince1970: 1_700_000_000), creationDate: nil, fileHash: "hash-\(index)"
      )
    }
  }

  // MARK: - クリック

  @Test("修飾キーなしのクリックは，その 1 件だけを選び，起点とフォーカスもそこに置く")
  func plainClickSelectsOnlyThatItem() {
    let ids = makeItems(4).map(\.id)
    var selection = MediaGridSelection(selectedIDs: [ids[0], ids[1]], anchorID: ids[0], focusedID: ids[0])
    selection.click(ids[2], in: ids, modifiers: [])
    #expect(selection.selectedIDs == [ids[2]])
    #expect(selection.anchorID == ids[2])
    #expect(selection.focusedID == ids[2])
  }

  @Test("⌘クリックは 1 件を切り替え，足したときだけ起点を動かす")
  func commandClickToggles() {
    let ids = makeItems(4).map(\.id)
    var selection = MediaGridSelection()
    selection.click(ids[0], in: ids, modifiers: [])
    selection.click(ids[2], in: ids, modifiers: .command)
    #expect(selection.selectedIDs == [ids[0], ids[2]])
    #expect(selection.anchorID == ids[2])

    selection.click(ids[0], in: ids, modifiers: .command)
    #expect(selection.selectedIDs == [ids[2]])
    #expect(selection.anchorID == ids[2], "外したときは起点を動かさない")
    #expect(selection.focusedID == ids[0], "フォーカスはクリックした項目に移る")
  }

  @Test("⇧クリックは，起点からの範囲を今の選択に足す（起点は動かさない）")
  func shiftClickExtendsFromAnchor() {
    let ids = makeItems(6).map(\.id)
    var selection = MediaGridSelection()
    selection.click(ids[4], in: ids, modifiers: [])
    selection.click(ids[1], in: ids, modifiers: .shift)
    #expect(selection.selectedIDs == Set(ids[1...4]))
    #expect(selection.anchorID == ids[4])
  }

  @Test("⇧クリックで起点が一覧に無いときは，修飾キーなしと同じにする")
  func shiftClickWithoutVisibleAnchorFallsBackToPlainClick() {
    let ids = makeItems(3).map(\.id)
    var selection = MediaGridSelection(selectedIDs: [], anchorID: UUID(), focusedID: nil)
    selection.click(ids[1], in: ids, modifiers: .shift)
    #expect(selection.selectedIDs == [ids[1]])
    #expect(selection.anchorID == ids[1])
  }

  // MARK: - 操作の対象

  @Test("複数選択の中の項目なら選択全体，そうでなければその 1 件が対象")
  func targetsFollowMultiSelection() {
    let items = makeItems(4)
    let selection = MediaGridSelection(selectedIDs: [items[0].id, items[2].id])
    #expect(Set(selection.targetIDs(for: items[2].id)) == [items[0].id, items[2].id])
    #expect(selection.targetIDs(for: items[1].id) == [items[1].id])
    #expect(selection.targetItems(for: items[2], in: items).map(\.id) == [items[0].id, items[2].id], "表示順で返す")
    #expect(selection.targetItems(for: items[1], in: items).map(\.id) == [items[1].id])

    let single = MediaGridSelection(selectedIDs: [items[3].id])
    #expect(single.targetIDs(for: items[3].id) == [items[3].id])
  }

  @Test("キー操作の対象は，フォーカス → 選択 → 先頭の順")
  func primaryTargetOrder() {
    let items = makeItems(3)
    #expect(MediaGridSelection(selectedIDs: [items[2].id], focusedID: items[1].id).primaryTarget(in: items)?.id == items[1].id)
    #expect(MediaGridSelection(selectedIDs: [items[2].id], focusedID: UUID()).primaryTarget(in: items)?.id == items[2].id)
    #expect(MediaGridSelection().primaryTarget(in: items)?.id == items[0].id)
    #expect(MediaGridSelection().primaryTarget(in: []) == nil)
  }

  @Test("何も選んでいないときだけ，キー操作の対象を選択にする")
  func ensureSelection() {
    let items = makeItems(3)
    var empty = MediaGridSelection(focusedID: items[1].id)
    empty.ensureSelectionForPrimaryTarget(in: items)
    #expect(empty.selectedIDs == [items[1].id])
    #expect(empty.anchorID == items[1].id)

    var selected = MediaGridSelection(selectedIDs: [items[2].id], focusedID: items[1].id)
    selected.ensureSelectionForPrimaryTarget(in: items)
    #expect(selected.selectedIDs == [items[2].id], "選択があれば変えない")
  }

  // MARK: - 矢印キー

  @Test("フォーカスが一覧に無いときだけ，先頭を選ぶ")
  func focusFirstIfNeeded() {
    let items = makeItems(3)
    var lost = MediaGridSelection(focusedID: UUID())
    let lostChanged = lost.focusFirstIfNeeded(in: items)
    #expect(lostChanged)
    #expect(lost.selectedIDs == [items[0].id])
    #expect(lost.focusedID == items[0].id)

    var kept = MediaGridSelection(focusedID: items[2].id)
    let keptChanged = kept.focusFirstIfNeeded(in: items)
    #expect(!keptChanged)
    #expect(kept.focusedID == items[2].id)
  }

  @Test("矢印は列数ぶん上下に動き，選択と起点もそろえる．端では動かない")
  func moveFocusByColumns() {
    let items = makeItems(7)
    var selection = MediaGridSelection(selectedIDs: [items[1].id, items[5].id], focusedID: items[1].id)

    let down = selection.moveFocus(.down, in: items, columnCount: 3)
    #expect(down?.id == items[4].id)
    #expect(selection.selectedIDs == [items[4].id])
    #expect(selection.anchorID == items[4].id)
    let right = selection.moveFocus(.right, in: items, columnCount: 3)
    #expect(right?.id == items[5].id)

    let before = selection
    let blocked = selection.moveFocus(.down, in: items, columnCount: 3)
    #expect(blocked == nil, "下に行が無ければ動かない")
    #expect(selection == before, "動けないときは状態を変えない")
  }
}
