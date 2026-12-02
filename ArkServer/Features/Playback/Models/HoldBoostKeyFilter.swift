import Foundation

/// スペースキーのイベントを長押し判定に回すかどうかを決める．
///
/// AppKit の `NSEvent` から必要な値だけを取り出して渡すことで，判定そのものを単体テストできるようにする．
nonisolated enum HoldBoostKeyFilter {
    /// 物理的なスペースキーのキーコード（kVK_Space）．
    static let spaceKeyCode: UInt16 = 49

    enum Phase: Equatable {
        case keyDown
        case keyUp
    }

    struct Input: Equatable {
        var phase: Phase
        var keyCode: UInt16
        /// Command・Control・Option のどれかが押されているか（Shift は既存のショートカットと同じく対象にする）．
        var hasCommandControlOrOption: Bool
        var isRepeat: Bool
        /// ファーストレスポンダがテキスト入力欄（フィールドエディタを含む）か．
        var isTextInputActive: Bool
        /// 日本語入力などで変換中の文字があるか．
        var hasMarkedText: Bool
        /// 設定で長押し機能がオンで，かつスペースキーが再生/一時停止に割り当てられているか．
        var isFeatureAvailable: Bool
        /// 状態機械が押されたキーを追跡中か．
        var isTrackingPress: Bool
    }

    enum Decision: Equatable {
        /// 長押し判定へ渡し，イベントは消費する．
        case handle
        /// 状態機械には渡さずに消費する（追跡中のキーリピート）．
        case swallow
        /// 何もせず，イベントを通常どおり流す．
        case passThrough
    }

    static func decide(_ input: Input) -> Decision {
        guard input.keyCode == spaceKeyCode else { return .passThrough }

        // 追跡中のキーの keyUp は，途中で修飾キーが押されたりフォーカスが移ったりしても必ず受け取る．
        // 受け取り損ねると速度が上がったまま戻らない．
        if input.isTrackingPress {
            switch input.phase {
            case .keyUp:
                return .handle
            case .keyDown:
                if input.isRepeat { return .swallow }
            }
        }

        guard input.phase == .keyDown else { return .passThrough }
        // 追跡していないリピートは，テキスト入力欄での連続入力などなので流す．
        guard !input.isRepeat else { return .passThrough }
        // ⌥Space（閉じる）などの修飾キー付きは既存のショートカットに任せる．
        guard !input.hasCommandControlOrOption else { return .passThrough }
        guard input.isFeatureAvailable else { return .passThrough }
        // 文字入力や変換の確定を邪魔しない．
        guard !input.isTextInputActive, !input.hasMarkedText else { return .passThrough }
        return .handle
    }
}
