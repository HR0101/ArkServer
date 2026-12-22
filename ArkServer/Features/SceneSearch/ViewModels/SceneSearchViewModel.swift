// ArkServer/Features/SceneSearch/ViewModels/SceneSearchViewModel.swift

import Foundation
import Observation

/// シーン検索の画面の状態 (#130)．
///
/// ライブラリの動画を裏で解析して索引を作り（`SceneFrameClassifier`），保存する（`SceneSearchIndexStore`）．
/// 言葉で探すと，当たったシーンの動画と時刻を並べる．画面を離れても解析は続けたいので，
/// `AppViewModel` が持ち（初めて画面を開くまで遅延生成），再生中は解析を止めて待つ．
@MainActor
@Observable
final class SceneSearchViewModel {
    /// 結果の1行．
    struct ResultRow: Identifiable, Equatable {
        let id: UUID
        let video: VideoItem
        let startSeconds: Double
        let endSeconds: Double
        let score: Double
        let labels: [String]
    }

    private(set) var isLoaded = false
    private(set) var isIndexing = false
    /// 再生中なので解析を待っている．
    private(set) var isPausedForPlayback = false
    /// 解析の対象（ゴミ箱にない，実ファイルのある動画）の本数．
    private(set) var targetVideoCount = 0
    /// そのうち索引のある本数．
    private(set) var indexedVideoCount = 0
    private(set) var sceneCount = 0
    /// 今回の解析で残っている本数と，終えた本数．
    private(set) var pendingVideoCount = 0
    private(set) var processedInRun = 0
    private(set) var currentVideoTitle: String?
    /// 解析中の動画1本の中での進み具合（0〜1）．
    private(set) var currentVideoProgress = 0.0
    private(set) var unreadableCount = 0

    var query = ""
    private(set) var isSearching = false
    private(set) var results: [ResultRow] = []
    /// 直前に探した文（結果の見出しに出す）．nil ならまだ探していない．
    private(set) var lastSearchedText: String?
    /// 日本語を英語へ訳して探したときの訳文．
    private(set) var translatedText: String?
    /// どのラベルにも結び付かなかった語．
    private(set) var unmatchedWords: [String] = []

    /// 全体の進み具合（0〜1）．今回の解析ぶんだけで数える．
    var runProgress: Double {
        let total = processedInRun + pendingVideoCount
        guard total > 0 else { return 0 }
        return min(1, (Double(processedInRun) + currentVideoProgress) / Double(total))
    }

    var hasIndex: Bool { indexedVideoCount > 0 }

    // ここから下は画面が読まないので追跡しない（#109）．
    @ObservationIgnored private var index = SceneSemanticSearchIndex()
    @ObservationIgnored private var store: SceneSearchIndexStore?
    @ObservationIgnored private var indexingTask: Task<Void, Never>?
    @ObservationIgnored private var searchTask: Task<Void, Never>?
    @ObservationIgnored private var vocabulary: [String]?
    @ObservationIgnored private var isLoading = false
    /// いま走っている解析の印．止めてすぐ始め直したとき，前の解析の後片付けが新しい解析の状態を消さないようにする．
    @ObservationIgnored private var currentRunID: UUID?
    /// 何本解析するごとに保存するか（途中でアプリを閉じても，そこまでは無駄にしない）．
    private static let saveEvery = 5

    /// 画面を開いたときに呼ぶ．保存してある索引を読み，まだのものがあれば解析を続ける．
    func prepare(dataManager: LibraryViewModel, playbackCoordinator: PlaybackCoordinator) {
        if store == nil {
            store = SceneSearchIndexStore(directory: dataManager.appRootURL)
        }
        guard !isLoaded else {
            refreshCounts(dataManager: dataManager)
            return
        }
        guard !isLoading else { return }
        isLoading = true
        Task { [weak self] in
            guard let self, let store = self.store else { return }
            let loaded = await store.load()
            self.index = loaded
            self.isLoaded = true
            self.isLoading = false
            self.refreshCounts(dataManager: dataManager)
            // 前に解析を始めていたなら（索引があるなら），増えた動画の解析を続ける．
            if self.hasIndex, self.indexedVideoCount < self.targetVideoCount {
                self.startIndexing(dataManager: dataManager, playbackCoordinator: playbackCoordinator)
            }
        }
    }

    /// 解析を始める．解析済みでファイルが変わっていない動画は飛ばす．
    /// 再生中（`playbackCoordinator.isPresenting`）は解析を止めて待つ（再生のカクつきを避ける）．
    func startIndexing(dataManager: LibraryViewModel, playbackCoordinator: PlaybackCoordinator) {
        guard isLoaded, !isIndexing, let store else { return }
        let isPlaybackActive: @MainActor @Sendable () -> Bool = { [weak playbackCoordinator] in
            playbackCoordinator?.isPresenting ?? false
        }

        let targets = Self.indexTargets(dataManager: dataManager)
        index.removeVideos(notIn: Set(dataManager.videos.map(\.id)))
        let pending = targets.filter { !index.isIndexed($0.videoID, stamp: $0.stamp) }
        targetVideoCount = targets.count
        indexedVideoCount = targets.count - pending.count
        sceneCount = index.sceneCount
        pendingVideoCount = pending.count
        processedInRun = 0
        unreadableCount = 0
        currentVideoProgress = 0
        guard !pending.isEmpty else { return }

        isIndexing = true
        let runID = UUID()
        currentRunID = runID
        indexingTask = Task { [weak self] in
            var sinceSave = 0
            for target in pending {
                guard let self, !Task.isCancelled else { break }
                self.currentVideoTitle = target.title
                self.currentVideoProgress = 0

                let outcome = await Self.analyze(target: target, isPlaybackActive: isPlaybackActive) { [weak self] value, paused in
                    guard let self else { return }
                    if let value { self.currentVideoProgress = value }
                    if self.isPausedForPlayback != paused { self.isPausedForPlayback = paused }
                }
                if Task.isCancelled { break }

                switch outcome {
                case .scenes(let documents):
                    self.index.replaceScenes(for: target.videoID, stamp: target.stamp, scenes: documents)
                    self.indexedVideoCount += 1
                    self.sceneCount = self.index.sceneCount
                case .unreadable:
                    // 索引には入れない（次に解析するときにもう一度試す）．
                    self.unreadableCount += 1
                case .cancelled:
                    break
                }
                self.processedInRun += 1
                self.pendingVideoCount -= 1
                sinceSave += 1
                if sinceSave >= Self.saveEvery {
                    sinceSave = 0
                    await store.save(self.index)
                }
            }
            guard let self else { return }
            await store.save(self.index)
            guard self.currentRunID == runID else { return }
            self.currentRunID = nil
            self.isIndexing = false
            self.isPausedForPlayback = false
            self.currentVideoTitle = nil
            self.currentVideoProgress = 0
            self.indexingTask = nil
        }
    }

    /// 解析を止める．そこまでの索引は保存して，次は続きから進む．
    func stopIndexing() {
        indexingTask?.cancel()
        indexingTask = nil
        currentRunID = nil
        isIndexing = false
        isPausedForPlayback = false
        currentVideoTitle = nil
        currentVideoProgress = 0
        pendingVideoCount = 0
        if let store {
            let snapshot = index
            Task { await store.save(snapshot) }
        }
    }

    /// 言葉で探す．`englishText` は英語の検索文（日本語を訳せなかったときは nil）．
    /// 訳せなかった日本語は，`SceneQueryJapaneseLexicon` のよく使う語だけで探す．
    func search(originalText: String, englishText: String?, dataManager: LibraryViewModel) {
        let trimmed = originalText.trimmingCharacters(in: .whitespacesAndNewlines)
        searchTask?.cancel()
        guard !trimmed.isEmpty else {
            results = []
            lastSearchedText = nil
            translatedText = nil
            unmatchedWords = []
            isSearching = false
            return
        }

        let isJapanese = SceneQueryParser.containsJapanese(trimmed)
        let english = englishText ?? (isJapanese ? "" : trimmed)
        // 訳せたなら訳文だけで探す（辞書と両方使うと同じ語を二重に数える）．
        let lexiconMatches = (isJapanese && englishText == nil) ? SceneQueryJapaneseLexicon.matches(in: trimmed) : []
        let snapshot = index
        let allowed = Set(dataManager.videos.lazy.filter { !$0.isInTrash && $0.mediaType == .video }.map(\.id))
        let videosByID = Dictionary(dataManager.videos.map { ($0.id, $0) }, uniquingKeysWith: { current, _ in current })
        let cachedVocabulary = vocabulary

        isSearching = true
        searchTask = Task { [weak self] in
            // 語彙の用意と照合は少し重いので，メインスレッドの外で行う．
            let work = Task.detached(priority: .userInitiated) { () -> (SceneQueryParser.Result, [SemanticSceneHit], [String]) in
                let words = cachedVocabulary ?? SceneFrameClassifier.vocabulary()
                let parser = SceneQueryParser(vocabulary: words, similarity: EnglishWordEmbeddingSimilarity())
                let parsed = parser.parse(englishText: english, lexiconMatches: lexiconMatches)
                let hits = snapshot.search(terms: parsed.terms, allowedVideoIDs: allowed)
                return (parsed, hits, words)
            }
            let (parsed, hits, words) = await withTaskCancellationHandler {
                await work.value
            } onCancel: {
                work.cancel()
            }
            guard let self, !Task.isCancelled else { return }
            if self.vocabulary == nil, !words.isEmpty { self.vocabulary = words }
            self.results = Self.rows(from: hits, videosByID: videosByID)
            self.lastSearchedText = trimmed
            self.translatedText = (isJapanese && englishText != nil) ? english : nil
            self.unmatchedWords = parsed.unmatchedWords
            self.isSearching = false
        }
    }

    // MARK: - 内部

    nonisolated enum AnalysisOutcome: Sendable {
        case scenes([SemanticSceneDocument])
        case unreadable
        case cancelled
    }

    nonisolated struct IndexTarget: Sendable {
        let videoID: UUID
        let title: String
        let duration: Double
        let url: URL
        let stamp: SceneIndexFileStamp
    }

    /// 解析の対象．ゴミ箱の中と実ファイルのないものは除く．
    private static func indexTargets(dataManager: LibraryViewModel) -> [IndexTarget] {
        dataManager.videos.compactMap { item in
            guard item.mediaType == .video, !item.isInTrash, item.duration > 0,
                  let url = dataManager.fileURL(for: item) else { return nil }
            // すでにキャッシュ済みの属性なので，ここで stat が増えることはほとんどない．
            let metadata = dataManager.fileMetadata(for: item)
            return IndexTarget(
                videoID: item.id,
                title: item.originalFilename,
                duration: item.duration,
                url: url,
                stamp: SceneIndexFileStamp(size: metadata.size, modified: metadata.modificationDate)
            )
        }
    }

    private func refreshCounts(dataManager: LibraryViewModel) {
        guard !isIndexing else { return }
        let targets = Self.indexTargets(dataManager: dataManager)
        targetVideoCount = targets.count
        indexedVideoCount = targets.filter { index.isIndexed($0.videoID, stamp: $0.stamp) }.count
        sceneCount = index.sceneCount
    }

    /// 1本を解析してシーンにまとめる．重い処理は優先度の低い切り離したタスクで行い，
    /// メインスレッドと再生・サーバーの処理を邪魔しない．
    ///
    /// - Parameter onProgress: 1本の中での進み具合（nil なら前の値のまま）と，再生中で待っているか．
    private static func analyze(
        target: IndexTarget,
        isPlaybackActive: @escaping @MainActor @Sendable () -> Bool,
        onProgress: @escaping @MainActor @Sendable (Double?, Bool) -> Void
    ) async -> AnalysisOutcome {
        let url = target.url
        let duration = target.duration
        let videoID = target.videoID
        let work = Task.detached(priority: .background) { () -> AnalysisOutcome in
            let output = await SceneFrameClassifier.classifyFrames(
                url: url,
                duration: duration,
                shouldPause: {
                    let paused = await isPlaybackActive()
                    await onProgress(nil, paused)
                    return paused
                },
                onProgress: { value in await onProgress(value, false) }
            )
            guard let output else { return .cancelled }
            guard output.decodedFrameCount > 0 else { return .unreadable }
            return .scenes(SceneSegmenter.segment(frames: output.frames, videoID: videoID, duration: duration))
        }
        return await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
    }

    private static func rows(from hits: [SemanticSceneHit], videosByID: [UUID: VideoItem]) -> [ResultRow] {
        hits.compactMap { hit in
            guard let video = videosByID[hit.document.videoID] else { return nil }
            return ResultRow(
                id: hit.document.id,
                video: video,
                startSeconds: hit.document.startSeconds,
                endSeconds: hit.document.endSeconds,
                score: hit.similarityScore,
                labels: hit.matchedLabels
            )
        }
    }
}

/// 検索結果に出す時刻（「1:05」「1:02:03」）．
nonisolated enum SceneSearchTimeFormatter {
    static func string(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.isFinite ? seconds : 0))
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let secs = total % 60
        if hours > 0 { return String(format: "%d:%02d:%02d", hours, minutes, secs) }
        return String(format: "%d:%02d", minutes, secs)
    }
}
