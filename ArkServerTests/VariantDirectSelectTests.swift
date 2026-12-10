import Testing
@testable import ArkServer

/// 差分切り替え再生の「上段キーで直接選ぶ」判断と，ヘルプの表示が食い違わないこと（#89）。
struct VariantDirectSelectTests {
  /// 設定の代わりに，操作ごとのキーを渡す。
  private func keys(_ table: [MediaShortcutAction: [MediaShortcutKey]]) -> (MediaShortcutAction) -> [MediaShortcutKey] {
    { table[$0] ?? [] }
  }

  private func key(_ name: String) -> MediaShortcutKey { MediaShortcutKey(rawValue: name) }

  @Test func withoutConflictsAllNineKeysSelectVariants() {
    let taken = VariantDirectSelect.takenKeys(keysFor: keys([:]))
    #expect(taken.isEmpty)
    #expect(VariantDirectSelect.index(forKey: "q", taken: taken) == 0)
    #expect(VariantDirectSelect.index(forKey: "o", taken: taken) == 8)
    #expect(VariantDirectSelect.index(forKey: "p", taken: taken) == nil)
    #expect(VariantDirectSelect.key(forIndex: 8, taken: taken) == "o")
    #expect(VariantDirectSelect.key(forIndex: 9, taken: taken) == nil)
    #expect(VariantDirectSelect.key(forIndex: -1, taken: taken) == nil)
  }

  @Test func theDefaultAssignmentsDoNotTakeAnyDirectSelectKey() {
    // 既定の割り当てでは，Q〜O を先に取る操作が無いので，ヘルプは 9 キー全部を 1 行で出す
    let taken = VariantDirectSelect.takenKeys(keysFor: { $0.defaultKeys })
    #expect(taken.isDisjoint(with: Set(VariantDirectSelect.keys)))
    let items = VariantDirectSelect.helpItems(taken: taken)
    #expect(items.count == 1)
    #expect(items[0].key == "Q W E R T Y U I O")
  }

  @Test func aKeyUsedByAnEarlierActionIsNotADirectSelectKey() {
    // E を「次のバージョン」に割り当て直すと，E は次の差分になり，3 本目の直接選択には使えない
    let taken = VariantDirectSelect.takenKeys(keysFor: keys([.variantNext: [key("e")]]))
    #expect(taken == ["e"])
    #expect(VariantDirectSelect.index(forKey: "e", taken: taken) == nil)
    #expect(VariantDirectSelect.key(forIndex: 2, taken: taken) == nil)
    // ほかのキーは今までどおり
    #expect(VariantDirectSelect.index(forKey: "r", taken: taken) == 3)
  }

  @Test func theHelpNamesWhichKeysStillSelectWhichVariant() {
    let taken = VariantDirectSelect.takenKeys(keysFor: keys([.variantNext: [key("e")], .videoSeekForward5: [key("i")]]))
    let items = VariantDirectSelect.helpItems(taken: taken)
    #expect(items.count == 2)
    #expect(items[0].key == "Q W R T Y U O")
    #expect(items[0].action.contains("Q=1本目"))
    #expect(items[0].action.contains("R=4本目"))
    #expect(items[0].action.contains("O=9本目"))
    #expect(!items[0].action.contains("E="))
    #expect(items[1].key == "E I")
  }

  @Test func theKeyShownOnEachVariantButtonMatchesTheHelp() {
    // ボタンに出すキーと，ヘルプに出すキー，実際に反応するキーは，同じ判断から出る
    let taken = VariantDirectSelect.takenKeys(keysFor: keys([.variantRandom: [key("w")]]))
    let shown = (0..<9).compactMap { VariantDirectSelect.key(forIndex: $0, taken: taken) }
    let helpKeys = VariantDirectSelect.helpItems(taken: taken)[0].key.split(separator: " ").map { $0.lowercased() }
    #expect(shown == helpKeys)
    for (index, letter) in zip((0..<9).filter { VariantDirectSelect.key(forIndex: $0, taken: taken) != nil }, shown) {
      #expect(VariantDirectSelect.index(forKey: letter, taken: taken) == index)
    }
  }

  @Test func whenEveryKeyIsTakenTheHelpSaysSo() {
    let all = VariantDirectSelect.keys.map { key($0) }
    let taken = VariantDirectSelect.takenKeys(keysFor: keys([.variantNext: all]))
    let items = VariantDirectSelect.helpItems(taken: taken)
    #expect(items.count == 1)
    #expect(items[0].key == "（なし）")
    #expect(VariantDirectSelect.index(forKey: "q", taken: taken) == nil)
  }

  @Test func keysAreComparedWithoutRegardToCase() {
    let taken = VariantDirectSelect.takenKeys(keysFor: keys([.variantNext: [key("E")]]))
    #expect(taken == ["e"])
  }
}
