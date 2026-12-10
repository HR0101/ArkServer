// ArkServer/Features/Playback/Models/PlaybackShortcutScope.swift

import Foundation

/// 再生画面ごとのキーバインドスコープ (#89)。
nonisolated enum PlaybackShortcutScope: String, CaseIterable, Equatable, Hashable, Sendable {
    case singleVideo
    case multiVideo
    case splitVideo
    case variantSwitch
    case photoViewer
}

/// ショートカットバインディングの1エントリ（重複監査用）。
nonisolated struct ScopedShortcutBinding: Equatable, Hashable, Sendable {
    let scope: PlaybackShortcutScope
    let normalizedKey: String
    let requiresShift: Bool
    let actionID: String
    let displayLabel: String

    init(
        scope: PlaybackShortcutScope,
        key: String,
        requiresShift: Bool = false,
        actionID: String,
        displayLabel: String
    ) {
        self.scope = scope
        self.normalizedKey = key.trimmingCharacters(in: .whitespaces).lowercased()
        self.requiresShift = requiresShift
        self.actionID = actionID
        self.displayLabel = displayLabel
    }

    var signature: String {
        "\(requiresShift ? "shift+" : "")\(normalizedKey)"
    }
}

/// 同一再生スコープ内のショートカットキー衝突 (M/I/E/O 等) を検出する監査ヘルパー (#89)。
nonisolated enum PlaybackShortcutConflictAudit {
    struct Conflict: Equatable, Sendable {
        let scope: PlaybackShortcutScope
        let keySignature: String
        let conflictingActionIDs: [String]
    }

    static func findConflicts(in bindings: [ScopedShortcutBinding]) -> [Conflict] {
        var grouped: [PlaybackShortcutScope: [String: [String]]] = [:]
        for binding in bindings {
            grouped[binding.scope, default: [:]][binding.signature, default: []].append(binding.actionID)
        }

        var conflicts: [Conflict] = []
        for scope in PlaybackShortcutScope.allCases {
            guard let bySig = grouped[scope] else { continue }
            for (sig, actions) in bySig where actions.count > 1 {
                conflicts.append(Conflict(scope: scope, keySignature: sig, conflictingActionIDs: actions))
            }
        }
        return conflicts.sorted {
            if $0.scope.rawValue != $1.scope.rawValue { return $0.scope.rawValue < $1.scope.rawValue }
            return $0.keySignature < $1.keySignature
        }
    }

    /// 各再生モードで推奨される M / I / E / O 系の衝突解消バインディング。
    static func canonicalScopedBindings() -> [ScopedShortcutBinding] {
        [
            // Single Video Player: M=ミュート, I=ミニプレイヤー, E=リピート切替, O=お気に入り
            ScopedShortcutBinding(scope: .singleVideo, key: "m", actionID: "videoToggleMute", displayLabel: "M"),
            ScopedShortcutBinding(scope: .singleVideo, key: "i", actionID: "videoToggleMiniPlayer", displayLabel: "I"),
            ScopedShortcutBinding(scope: .singleVideo, key: "e", actionID: "videoCycleRepeat", displayLabel: "E"),
            ScopedShortcutBinding(scope: .singleVideo, key: "o", actionID: "videoToggleFavorite", displayLabel: "O"),
            // Multi Video Player: M=全体ミュート統一, Shift+M=音声ミキサーコンソール表示切替 (#89)
            ScopedShortcutBinding(scope: .multiVideo, key: "m", actionID: "multiToggleMuteAll", displayLabel: "M"),
            ScopedShortcutBinding(scope: .multiVideo, key: "m", requiresShift: true, actionID: "multiToggleAudioConsole", displayLabel: "⇧M"),
            // Variant Switch: 専用画面スコープ（M=無効 / VariantDirectSelect が Q〜O を直接管理）
            ScopedShortcutBinding(scope: .variantSwitch, key: "n", actionID: "variantNext", displayLabel: "N"),
            ScopedShortcutBinding(scope: .variantSwitch, key: "b", actionID: "variantPrevious", displayLabel: "B"),
        ]
    }
}
