import Foundation

/// 差分切り替え再生で，上段のキー（Q W E R T Y U I O）を「何本目の差分を出すか」に直接割り当てる仕組み．
///
/// このキーは，通常再生の E（リピート）・I（ミニプレイヤー）・O（お気に入り）などと重なる．
/// 画面ごとに別のキー処理を持っているので動作は競合しないが，ヘルプに実際の割り当てを正しく出すため，
/// 「どのキーが直接選択に使えるか」の判断をここにまとめる．
enum VariantDirectSelect {
    /// 直接選択のキー．左から 1 本目〜9 本目（本数の上限も 9 本）．
    static let keys = ["q", "w", "e", "r", "t", "y", "u", "i", "o"]

    /// この画面のキー処理で，直接選択より先に判定される操作．
    /// 設定で割り当てを変えられるので，これらが使っているキーは直接選択には回らない．
    static let precedingActions: [MediaShortcutAction] = [
        .videoClose,
        .variantNext,
        .variantPrevious,
        .variantRandom,
        .variantToggleAuto,
        .variantToggleDeleteMode,
        .variantMarkForDeletion,
        .videoPlayPause,
        .videoSeekBack10,
        .videoSeekBack5,
        .videoSeekForward5,
        .videoSeekForward10,
    ]

    /// 先に判定される操作が使っているキー（小文字）．
    static func takenKeys(keysFor: (MediaShortcutAction) -> [MediaShortcutKey]) -> Set<String> {
        Set(precedingActions.flatMap { keysFor($0) }.map { $0.rawValue.lowercased() })
    }

    /// n 本目（0 始まり）を直接選ぶキー．ほかの操作が使っているキーなら nil．
    static func key(forIndex index: Int, taken: Set<String>) -> String? {
        guard keys.indices.contains(index), !taken.contains(keys[index]) else { return nil }
        return keys[index]
    }

    /// 押されたキー（小文字 1 文字）が選ぶ差分の位置（0 始まり）．ほかの操作が使っているキーなら nil．
    static func index(forKey key: String, taken: Set<String>) -> Int? {
        guard !taken.contains(key) else { return nil }
        return keys.firstIndex(of: key)
    }

    /// ヘルプに出す項目．ほかの操作に使われているキーは含めず，それを別の行で知らせる．
    static func helpItems(taken: Set<String>) -> [(key: String, action: String)] {
        let available = keys.enumerated().filter { !taken.contains($0.element) }
        guard !available.isEmpty else {
            return [("（なし）", "Q〜O はすべて別の操作に割り当てられているため，差分を直接選べません")]
        }
        let blocked = keys.enumerated().filter { taken.contains($0.element) }
        if blocked.isEmpty {
            return [(
                keys.map { $0.uppercased() }.joined(separator: " "),
                "1本目〜9本目の差分へ直接切り替え（操作パネルは出しません）。通常再生の E・I・O などと重なりますが，この画面では直接切り替えが優先です"
            )]
        }
        let mapping = available.map { "\($0.element.uppercased())=\($0.offset + 1)本目" }.joined(separator: "，")
        let blockedKeys = blocked.map { $0.element.uppercased() }.joined(separator: " ")
        return [
            (available.map { $0.element.uppercased() }.joined(separator: " "),
             "差分へ直接切り替え（\(mapping)）。操作パネルは出しません"),
            (blockedKeys, "ほかの操作に割り当てているため，差分の直接切り替えには使えません"),
        ]
    }
}
