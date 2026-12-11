// ArkServerTests/AppViewModelLazyInitTests.swift

import Foundation
import Testing
@testable import ArkServer

@MainActor
struct AppViewModelLazyInitTests {
    @Test func appViewModelDoesNotInstantiateFeatureSubViewModelsOnInit() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("AppViewModelLazyInitTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let library = LibraryViewModel(storageEnvironment: LibraryStorageEnvironment(
            moviesDirectory: { root.appendingPathComponent("Movies", isDirectory: true) },
            downloadsDirectory: { root.appendingPathComponent("Downloads", isDirectory: true) },
            createDirectory: { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) }
        ))
        let vm = AppViewModel(
            dataManager: library,
            playbackCoordinator: PlaybackCoordinator(),
            appSettings: AppSettings()
        )
        #expect(!vm.isVariantFinderLoaded)
        #expect(!vm.isSceneExtractionLoaded)
        #expect(!vm.isMusicVideoLoaded)

        // closeSceneExtraction は未生成のままでは初期化を起こさない。
        vm.closeSceneExtraction()
        #expect(!vm.isSceneExtractionLoaded)

        // 初回アクセスで遅延生成される。
        _ = vm.variantFinder
        #expect(vm.isVariantFinderLoaded)
        _ = vm.sceneExtraction
        #expect(vm.isSceneExtractionLoaded)
        _ = vm.musicVideo
        #expect(vm.isMusicVideoLoaded)
    }

    @Test func observablePreferencesSyncsWithPlaybackSettings() {
        let legacy = PlaybackSettings()
        let prevAuto = legacy.autoPlayNext
        let prevRate = legacy.rate
        let prevShuffle = legacy.isShuffleEnabled
        defer {
            legacy.autoPlayNext = prevAuto
            legacy.rate = prevRate
            legacy.isShuffleEnabled = prevShuffle
        }
        legacy.autoPlayNext = false
        legacy.rate = 1.5
        legacy.isShuffleEnabled = true

        let obs = PlaybackObservablePreferences()
        obs.sync(from: legacy)
        #expect(!obs.autoplay)
        #expect(obs.playbackRate == 1.5)
        #expect(obs.isShuffled)
    }
}
