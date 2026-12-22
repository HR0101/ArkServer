// ArkServerTests/SceneSemanticSearchTests.swift

import Foundation
import Testing
@testable import ArkServer

/// シーン単位の言葉検索 (#130) の索引・検索文の変換・保存・画面の状態．
struct SceneSemanticSearchTests {
    // MARK: - 索引の検索

    private func scene(_ video: UUID, _ start: Double, _ labels: [String: Float]) -> SemanticSceneDocument {
        SemanticSceneDocument(id: UUID(), videoID: video, startSeconds: start, endSeconds: start + 5, labels: labels)
    }

    private let stamp = SceneIndexFileStamp(size: 100, modified: Date(timeIntervalSince1970: 1_000))

    @Test func scenesMatchingEveryTermRankAboveScenesMatchingOne() {
        let video = UUID()
        let both = scene(video, 10, ["dog": 0.8, "beach": 0.7])
        let dogOnly = scene(video, 40, ["dog": 0.9])
        let unrelated = scene(video, 70, ["piano": 0.9])
        var index = SceneSemanticSearchIndex()
        index.replaceScenes(for: video, stamp: stamp, scenes: [dogOnly, unrelated, both])

        let hits = index.search(terms: [
            SceneQueryTerm(word: "dog", labelWeights: ["dog": 1]),
            SceneQueryTerm(word: "beach", labelWeights: ["beach": 1]),
        ])

        #expect(hits.map(\.document.id) == [both.id, dogOnly.id])
        #expect(hits.first?.matchedLabels.sorted() == ["beach", "dog"])
        #expect(abs((hits.first?.similarityScore ?? 0) - 0.75) < 1e-6)
    }

    @Test func weakNeighbourMatchesAreDroppedWhenAStrongMatchExists() {
        let video = UUID()
        let dog = scene(video, 0, ["dog": 0.9])
        let cat = scene(video, 30, ["cat": 0.9])
        var index = SceneSemanticSearchIndex()
        index.replaceScenes(for: video, stamp: stamp, scenes: [dog, cat])

        // 「dog」で探すと，近い語として猫にも弱い重みが付く．犬が写っていれば猫は並べない．
        let terms = [SceneQueryTerm(word: "dog", labelWeights: ["dog": 1, "cat": 0.2])]
        #expect(index.search(terms: terms).map(\.document.id) == [dog.id])

        // 犬のシーンがなければ，猫のシーンを出す．
        index.replaceScenes(for: video, stamp: stamp, scenes: [cat])
        #expect(index.search(terms: terms).map(\.document.id) == [cat.id])
    }

    @Test func searchLimitsHitsPerVideoAndHonoursAllowedVideos() {
        let crowded = UUID()
        let other = UUID()
        let hidden = UUID()
        var index = SceneSemanticSearchIndex()
        index.replaceScenes(for: crowded, stamp: stamp, scenes: (0..<8).map { scene(crowded, Double($0) * 10, ["sky": 0.9]) })
        index.replaceScenes(for: other, stamp: stamp, scenes: [scene(other, 0, ["sky": 0.8])])
        index.replaceScenes(for: hidden, stamp: stamp, scenes: [scene(hidden, 0, ["sky": 1.0])])

        let hits = index.search(
            terms: [SceneQueryTerm(word: "sky", labelWeights: ["sky": 1])],
            allowedVideoIDs: [crowded, other],
            perVideoLimit: 3
        )

        #expect(hits.filter { $0.document.videoID == crowded }.count == 3)
        #expect(hits.contains { $0.document.videoID == other })
        #expect(!hits.contains { $0.document.videoID == hidden })
    }

    @Test func termsWithoutLabelsFindNothing() {
        var index = SceneSemanticSearchIndex()
        let video = UUID()
        index.replaceScenes(for: video, stamp: stamp, scenes: [scene(video, 0, ["sky": 0.9])])
        #expect(index.search(terms: [SceneQueryTerm(word: "xyzzy", labelWeights: [:])]).isEmpty)
    }

    @Test func indexForgetsChangedFilesAndRemovedVideos() {
        let kept = UUID()
        let removed = UUID()
        var index = SceneSemanticSearchIndex()
        index.replaceScenes(for: kept, stamp: stamp, scenes: [scene(kept, 0, ["sky": 0.5])])
        index.replaceScenes(for: removed, stamp: stamp, scenes: [scene(removed, 0, ["sky": 0.5])])

        let roundedClock = SceneIndexFileStamp(size: 100, modified: Date(timeIntervalSince1970: 1_000.4))
        #expect(index.isIndexed(kept, stamp: roundedClock))
        #expect(!index.isIndexed(kept, stamp: SceneIndexFileStamp(size: 101, modified: stamp.modified)))

        index.removeVideos(notIn: [kept])
        #expect(index.isIndexed(kept, stamp: stamp))
        #expect(!index.isIndexed(removed, stamp: stamp))
        #expect(index.sceneCount == 1)
    }

    // MARK: - フレーム → シーン

    @Test func segmenterMergesSimilarFramesAndSplitsOnChange() {
        let video = UUID()
        let frames = [
            SceneFrameLabels(timeSeconds: 1.5, labels: ["beach": 0.8, "sky": 0.4]),
            SceneFrameLabels(timeSeconds: 4.5, labels: ["beach": 0.6, "sky": 0.6, "people": 0.2]),
            SceneFrameLabels(timeSeconds: 7.5, labels: ["kitchen": 0.9]),
            SceneFrameLabels(timeSeconds: 10.5, labels: ["kitchen": 0.8, "food": 0.3]),
        ]

        let scenes = SceneSegmenter.segment(frames: frames, videoID: video, duration: 12)

        #expect(scenes.count == 2)
        #expect(scenes[0].startSeconds == 1.5)
        #expect(scenes[0].endSeconds == 7.5)
        #expect(scenes[0].labels == ["beach": 0.8, "sky": 0.6, "people": 0.2])
        #expect(scenes[1].startSeconds == 7.5)
        #expect(scenes[1].endSeconds == 12)
        #expect(scenes[1].labels["kitchen"] == 0.9)
        #expect(scenes.allSatisfy { $0.videoID == video })
    }

    @Test func segmenterCapsSceneLength() {
        let frames = stride(from: 0.0, through: 90.0, by: 3.0).map {
            SceneFrameLabels(timeSeconds: $0, labels: ["sky": 0.9])
        }
        let scenes = SceneSegmenter.segment(frames: frames, videoID: UUID(), duration: 93)
        #expect(scenes.count > 1)
        #expect(scenes.allSatisfy { $0.endSeconds - $0.startSeconds <= SceneSegmenter.maximumSceneLength })
    }

    @Test func sampleTimesStretchIntervalForLongVideos() {
        let short = SceneFrameClassifier.sampleTimes(duration: 30)
        #expect(short.first == SceneFrameClassifier.baseInterval / 2)
        #expect(short.count == 10)

        let long = SceneFrameClassifier.sampleTimes(duration: 4 * 3600)
        #expect(long.count == SceneFrameClassifier.maximumFramesPerVideo)
        #expect(long.last.map { $0 < 4 * 3600 } == true)
        #expect(SceneFrameClassifier.sampleTimes(duration: 0).isEmpty)
    }

    // MARK: - 検索文 → ラベル

    private struct FakeSimilarity: SceneWordSimilarity {
        let pairs: [String: Double]
        func similarity(_ lhs: String, _ rhs: String) -> Double? { pairs["\(lhs)|\(rhs)"] }
    }

    @Test func parserMapsWordsToLabels() {
        let parser = SceneQueryParser(
            vocabulary: ["dog", "cat", "sky", "blue_sky", "beach"],
            similarity: FakeSimilarity(pairs: ["puppy|dog": 0.5, "puppy|cat": 0.05])
        )

        let result = parser.parse(englishText: "Dogs running on the blue sky with a puppy")

        let byWord = Dictionary(uniqueKeysWithValues: result.terms.map { ($0.word, $0.labelWeights) })
        #expect(byWord["dog"] == ["dog": 1])
        #expect(byWord["sky"] == ["sky": 1, "blue_sky": 0.5])
        #expect(byWord["blue"] == ["blue_sky": 0.5])
        // 綴りの違う語は弱めの重みで，近さの足りない語は結び付けない．
        #expect(byWord["puppy"] == ["dog": 0.5 * SceneQueryParser.embeddingWeightScale])
        // 「the」「on」などは語にしない．どのラベルにも当たらない語は別に返す．
        #expect(byWord["the"] == nil)
        #expect(result.unmatchedWords == ["run"])
    }

    @Test func japaneseLexiconPrefersLongerWords() {
        let matches = SceneQueryJapaneseLexicon.matches(in: "青空の下で花火と犬")
        #expect(matches.map(\.word) == ["青空", "花火", "犬"])

        let parser = SceneQueryParser(vocabulary: ["blue_sky", "fireworks", "dog"], similarity: nil)
        let result = parser.parse(englishText: "", lexiconMatches: matches)
        #expect(result.terms.map(\.word) == ["青空", "花火", "犬"])
        #expect(result.terms.first?.labelWeights == ["blue_sky": 1])
        #expect(SceneQueryParser.containsJapanese("海 夕日"))
        #expect(!SceneQueryParser.containsJapanese("dog beach"))
    }

    /// 辞書の行き先が，実際に Vision の画像分類で付くラベルであることを確かめる．
    @Test func japaneseLexiconTargetsExistInVisionTaxonomy() {
        let vocabulary = Set(SceneFrameClassifier.vocabulary())
        #expect(!vocabulary.isEmpty)
        let missing = SceneQueryJapaneseLexicon.entries.values.flatMap { $0 }.filter { !vocabulary.contains($0) }
        #expect(missing.isEmpty, "Vision のラベルにない語: \(missing)")
    }

    // MARK: - 保存

    @Test func storeRoundTripsIndexAndDiscardsOtherSchemes() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SceneSearchIndexStore-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let video = UUID()
        var index = SceneSemanticSearchIndex()
        index.replaceScenes(for: video, stamp: stamp, scenes: [scene(video, 12, ["guitar": 0.7])])

        let store = SceneSearchIndexStore(directory: directory)
        #expect(await store.load() == SceneSemanticSearchIndex())
        await store.save(index)
        #expect(await SceneSearchIndexStore(directory: directory).load() == index)

        // 取り出し方の違う古い索引は使わない．
        let fileURL = directory.appendingPathComponent(SceneSearchIndexStore.fileName)
        var json = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: fileURL)) as? [String: Any])
        json["scheme"] = "0|old"
        try JSONSerialization.data(withJSONObject: json).write(to: fileURL)
        #expect(await SceneSearchIndexStore(directory: directory).load() == SceneSemanticSearchIndex())
    }

    @Test func timeFormatterShowsMinutesAndHours() {
        #expect(SceneSearchTimeFormatter.string(65) == "1:05")
        #expect(SceneSearchTimeFormatter.string(3723) == "1:02:03")
        #expect(SceneSearchTimeFormatter.string(-3) == "0:00")
    }
}

// MARK: - 画面の状態

@MainActor
struct SceneSearchViewModelTests {
    private func makeLibrary(root: URL) -> LibraryViewModel {
        LibraryViewModel(storageEnvironment: LibraryStorageEnvironment(
            moviesDirectory: { root.appendingPathComponent("Movies", isDirectory: true) },
            downloadsDirectory: { root.appendingPathComponent("Downloads", isDirectory: true) },
            createDirectory: { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) }
        ))
    }

    private func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<200 where !condition() {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test func appViewModelCreatesSceneSearchLazily() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SceneSearchLazy-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let vm = AppViewModel(
            dataManager: makeLibrary(root: root),
            playbackCoordinator: PlaybackCoordinator(),
            appSettings: AppSettings()
        )
        #expect(!vm.isSceneSearchLoaded)
        let first = vm.sceneSearch
        #expect(vm.isSceneSearchLoaded)
        #expect(vm.sceneSearch === first)
    }

    /// 保存してある索引を読み込み，言葉で探すと動画と時刻の行が出る．ゴミ箱の動画は出さない．
    @Test func searchesSavedIndexAndSkipsTrashedVideos() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SceneSearchVM-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let library = makeLibrary(root: root)
        let visible = VideoItem(id: UUID(), originalFilename: "beach.mp4", internalFilename: "", duration: 120,
                                importDate: Date(), creationDate: nil, fileHash: "")
        let trashed = VideoItem(id: UUID(), originalFilename: "old.mp4", internalFilename: "", duration: 120,
                                importDate: Date(), creationDate: nil, fileHash: "", isInTrash: true)
        library.videos = [visible, trashed]

        let stamp = SceneIndexFileStamp(size: 1, modified: nil)
        var index = SceneSemanticSearchIndex()
        index.replaceScenes(for: visible.id, stamp: stamp, scenes: [
            SemanticSceneDocument(id: UUID(), videoID: visible.id, startSeconds: 42, endSeconds: 50, labels: ["dog": 0.9, "beach": 0.6]),
        ])
        index.replaceScenes(for: trashed.id, stamp: stamp, scenes: [
            SemanticSceneDocument(id: UUID(), videoID: trashed.id, startSeconds: 3, endSeconds: 9, labels: ["dog": 1.0]),
        ])
        await SceneSearchIndexStore(directory: library.appRootURL).save(index)

        let model = SceneSearchViewModel()
        model.prepare(dataManager: library, playbackCoordinator: PlaybackCoordinator())
        await waitUntil { model.isLoaded }
        #expect(model.isLoaded)

        model.search(originalText: "dogs", englishText: "dogs", dataManager: library)
        await waitUntil { !model.isSearching }

        #expect(model.results.map(\.video.id) == [visible.id])
        #expect(model.results.first?.startSeconds == 42)
        #expect(model.results.first?.labels.first == "dog")
        #expect(model.lastSearchedText == "dogs")

        // 訳せなかった日本語は辞書の語で探す．
        model.search(originalText: "犬", englishText: nil, dataManager: library)
        await waitUntil { !model.isSearching }
        #expect(model.results.map(\.video.id) == [visible.id])
        #expect(model.translatedText == nil)
    }
}
