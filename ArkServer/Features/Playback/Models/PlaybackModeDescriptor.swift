// ArkServer/Features/Playback/Models/PlaybackModeDescriptor.swift

import Foundation

/// 7 系統の再生モードの種類（#110）．`PlaybackCoordinator.Mode` から，持っている動画などを除いたもの．
nonisolated enum PlaybackModeKind: String, CaseIterable, Equatable, Hashable, Sendable {
    case single
    case tour
    case multi
    case variantSwitch
    case slideshow
    case splitPlay
    case photos
}

/// 再生モードごとの決まりを，モードの分岐（switch）に散らさず，ここ 1 か所に書く（#110）．
///
/// 項目は，**今のコードがそう動いている事実だけ**を置く．推測で項目を足さない
/// （使われない値が，事実と違う設定として残るのを防ぐ）．項目を足すときは，その値で分岐していた箇所を
/// 同じ PR で置き換え，テストで今の動作と一致することを確かめる．
nonisolated struct PlaybackModeDescriptor: Equatable, Sendable {
    let kind: PlaybackModeKind
    /// 開いている間，画面のスリープを抑止するか（再生中に限る）．
    /// 写真ビューアは自動で進まないので抑止しない．それ以外は，無操作でも映像が流れ続けるので抑止する．
    let blocksScreenSleep: Bool

    static func descriptor(for kind: PlaybackModeKind) -> PlaybackModeDescriptor {
        switch kind {
        case .photos:
            return PlaybackModeDescriptor(kind: kind, blocksScreenSleep: false)
        case .single, .tour, .multi, .variantSwitch, .slideshow, .splitPlay:
            return PlaybackModeDescriptor(kind: kind, blocksScreenSleep: true)
        }
    }
}
