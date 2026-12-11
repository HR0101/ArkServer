// ArkServer/Features/Playback/Models/PlaybackModeDescriptor.swift

import Foundation

/// 7 系統の再生モードを宣言的に記述し、分岐の重複を統合する記述子 (#110)。
nonisolated enum PlaybackModeKind: String, CaseIterable, Equatable, Hashable, Sendable {
    case single
    case tour
    case multi
    case variantSwitch
    case slideshow
    case splitPlay
    case photos
}

/// 各再生モードの共通機能・制御ポリシー定義 (#110)。
nonisolated struct PlaybackModeDescriptor: Equatable, Sendable {
    let kind: PlaybackModeKind
    let title: String
    let supportsAudioRateControl: Bool
    let supportsSynchronizedSeek: Bool
    let supportsMiniPlayer: Bool
    let defaultChromeAutoHideSeconds: Double

    static let allDescriptors: [PlaybackModeKind: PlaybackModeDescriptor] = [
        .single: PlaybackModeDescriptor(
            kind: .single,
            title: "通常再生",
            supportsAudioRateControl: true,
            supportsSynchronizedSeek: false,
            supportsMiniPlayer: true,
            defaultChromeAutoHideSeconds: 2.5
        ),
        .tour: PlaybackModeDescriptor(
            kind: .tour,
            title: "ハイライトツアー",
            supportsAudioRateControl: true,
            supportsSynchronizedSeek: false,
            supportsMiniPlayer: false,
            defaultChromeAutoHideSeconds: 2.5
        ),
        .multi: PlaybackModeDescriptor(
            kind: .multi,
            title: "同時マルチ再生",
            supportsAudioRateControl: true,
            supportsSynchronizedSeek: true,
            supportsMiniPlayer: false,
            defaultChromeAutoHideSeconds: 2.5
        ),
        .variantSwitch: PlaybackModeDescriptor(
            kind: .variantSwitch,
            title: "差分切り替え再生",
            supportsAudioRateControl: true,
            supportsSynchronizedSeek: true,
            supportsMiniPlayer: false,
            defaultChromeAutoHideSeconds: 2.5
        ),
        .slideshow: PlaybackModeDescriptor(
            kind: .slideshow,
            title: "スライドショー",
            supportsAudioRateControl: true,
            supportsSynchronizedSeek: false,
            supportsMiniPlayer: false,
            defaultChromeAutoHideSeconds: 2.5
        ),
        .splitPlay: PlaybackModeDescriptor(
            kind: .splitPlay,
            title: "分割再生",
            supportsAudioRateControl: true,
            supportsSynchronizedSeek: true,
            supportsMiniPlayer: false,
            defaultChromeAutoHideSeconds: 2.5
        ),
        .photos: PlaybackModeDescriptor(
            kind: .photos,
            title: "写真ビューア",
            supportsAudioRateControl: false,
            supportsSynchronizedSeek: false,
            supportsMiniPlayer: false,
            defaultChromeAutoHideSeconds: 2.5
        ),
    ]

    static func descriptor(for kind: PlaybackModeKind) -> PlaybackModeDescriptor {
        allDescriptors[kind] ?? PlaybackModeDescriptor(
            kind: kind,
            title: kind.rawValue,
            supportsAudioRateControl: false,
            supportsSynchronizedSeek: false,
            supportsMiniPlayer: false,
            defaultChromeAutoHideSeconds: 2.5
        )
    }
}
