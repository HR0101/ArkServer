// ArkServer/Features/SceneSearch/Models/SceneSemanticSearchIndex.swift

import Foundation

// MARK: - シーン単位の言葉検索の索引 (#130)
//
// 動画のフレームを Vision の画像分類（`VNClassifyImageRequest`）にかけると，
// 「dog」「beach」「guitar」のような英語のラベルと確からしさ（0〜1）が付く．
// 似たラベルが続く区間を1つのシーンにまとめ，シーンごとに「どのラベルがどれだけ写っていたか」を持つ．
//
// 検索文の側は `SceneQueryParser` が同じラベルの空間へ写す（語ごとに，どのラベルにどれだけ近いか）．
// 両者を掛け合わせた値でシーンを並べる．外部のモデルファイルは使わず，OS に入っている
// Vision と NaturalLanguage だけで完結する．

/// 1つのシーン（似た絵が続く区間）の索引．
nonisolated struct SemanticSceneDocument: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let videoID: UUID
    /// シーンの始まり（秒）．検索結果を選ぶと，ここから再生する．
    let startSeconds: Double
    /// シーンの終わり（秒）．
    let endSeconds: Double
    /// ラベル → シーン内で最も高かった確からしさ（0〜1）．
    let labels: [String: Float]
}

/// 索引に入っている動画1本ぶん．
nonisolated struct SceneIndexedVideo: Codable, Equatable, Sendable {
    /// 解析したときのファイルの大きさと更新日時．ファイルが差し替わったら解析し直す．
    var stamp: SceneIndexFileStamp
    var scenes: [SemanticSceneDocument]
}

/// ファイルが解析したときと同じものかを見分ける印．
nonisolated struct SceneIndexFileStamp: Codable, Equatable, Sendable {
    var size: Int64
    var modified: Date?

    /// 更新日時はファイルシステムによって丸め方が違うので，1秒までは同じとみなす．
    func matches(_ other: SceneIndexFileStamp) -> Bool {
        guard size == other.size else { return false }
        switch (modified, other.modified) {
        case (nil, nil): return true
        case let (lhs?, rhs?): return abs(lhs.timeIntervalSince(rhs)) < 1
        default: return false
        }
    }
}

/// 検索文の1語を，ラベルごとの重み（0〜1）に写したもの．
nonisolated struct SceneQueryTerm: Equatable, Sendable {
    /// 画面に出す元の語（翻訳後の英語のこともある）．
    let word: String
    /// ラベル → この語との近さ．
    let labelWeights: [String: Double]
}

/// 検索結果の1件．
nonisolated struct SemanticSceneHit: Equatable, Sendable {
    let document: SemanticSceneDocument
    let similarityScore: Double
    /// 点数に効いたラベル（効いた順）．結果の行に「なぜ当たったか」として出す．
    let matchedLabels: [String]
}

/// シーン単位の言葉検索の索引．`SceneSearchIndexStore` が保存・読み込みする．
nonisolated struct SceneSemanticSearchIndex: Codable, Equatable, Sendable {
    private(set) var videos: [UUID: SceneIndexedVideo] = [:]

    var sceneCount: Int { videos.values.reduce(0) { $0 + $1.scenes.count } }

    /// まだ解析し直さなくてよいか（同じファイルを解析済みか）．
    func isIndexed(_ videoID: UUID, stamp: SceneIndexFileStamp) -> Bool {
        guard let entry = videos[videoID] else { return false }
        return entry.stamp.matches(stamp)
    }

    mutating func replaceScenes(for videoID: UUID, stamp: SceneIndexFileStamp, scenes: [SemanticSceneDocument]) {
        videos[videoID] = SceneIndexedVideo(stamp: stamp, scenes: scenes)
    }

    /// ライブラリから消えた動画の索引を捨てる．
    mutating func removeVideos(notIn keep: Set<UUID>) {
        videos = videos.filter { keep.contains($0.key) }
    }

    /// 検索する．
    ///
    /// 語ごとに「そのシーンで最も当たったラベルの 重み×確からしさ」を取り，語の平均を点数にする．
    /// 「dog beach」なら犬と砂浜の両方が写ったシーンが上に来て，片方だけのシーンはその下に並ぶ．
    /// 1本の動画が結果を埋め尽くさないよう，動画ごとの件数は `perVideoLimit` までにする．
    /// 最上位の `relativeCutoff` 倍に届かないものは落とす（「dog」で探して犬が写っているのに，
    /// 近い語として拾った猫のシーンまで並ばないように）．
    func search(
        terms: [SceneQueryTerm],
        allowedVideoIDs: Set<UUID>? = nil,
        minimumScore: Double = 0.05,
        relativeCutoff: Double = 0.3,
        perVideoLimit: Int = 5,
        limit: Int = 100
    ) -> [SemanticSceneHit] {
        let activeTerms = terms.filter { !$0.labelWeights.isEmpty }
        guard !activeTerms.isEmpty else { return [] }

        var hits: [SemanticSceneHit] = []
        for (videoID, entry) in videos {
            if let allowedVideoIDs, !allowedVideoIDs.contains(videoID) { continue }
            var videoHits: [SemanticSceneHit] = []
            for scene in entry.scenes {
                var total = 0.0
                var contributions: [String: Double] = [:]
                for term in activeTerms {
                    var best = 0.0
                    var bestLabel: String?
                    for (label, weight) in term.labelWeights {
                        guard let confidence = scene.labels[label] else { continue }
                        let value = weight * Double(confidence)
                        if value > best {
                            best = value
                            bestLabel = label
                        }
                    }
                    total += best
                    if let bestLabel { contributions[bestLabel, default: 0] += best }
                }
                let score = total / Double(activeTerms.count)
                guard score >= minimumScore else { continue }
                let matched = contributions.sorted { $0.value > $1.value }.map(\.key)
                videoHits.append(SemanticSceneHit(document: scene, similarityScore: score, matchedLabels: matched))
            }
            videoHits.sort(by: Self.ranksBefore)
            hits.append(contentsOf: videoHits.prefix(max(1, perVideoLimit)))
        }
        hits.sort(by: Self.ranksBefore)
        if let best = hits.first?.similarityScore {
            hits.removeAll { $0.similarityScore < best * relativeCutoff }
        }
        return Array(hits.prefix(max(1, limit)))
    }

    /// 点数の高い順．同点なら動画ID・時刻順にして，結果の並びが毎回揺れないようにする．
    private static func ranksBefore(_ lhs: SemanticSceneHit, _ rhs: SemanticSceneHit) -> Bool {
        if lhs.similarityScore != rhs.similarityScore { return lhs.similarityScore > rhs.similarityScore }
        if lhs.document.videoID != rhs.document.videoID {
            return lhs.document.videoID.uuidString < rhs.document.videoID.uuidString
        }
        return lhs.document.startSeconds < rhs.document.startSeconds
    }
}

// MARK: - フレーム → シーン

/// 解析した1フレーム（時刻とラベル）．
nonisolated struct SceneFrameLabels: Equatable, Sendable {
    let timeSeconds: Double
    let labels: [String: Float]
}

/// 似たラベルが続くフレームを1つのシーンにまとめる．
nonisolated enum SceneSegmenter {
    /// これより似ていなければ別のシーンにする（ラベルの確からしさを並べたベクトルのコサイン類似度）．
    static let continuityThreshold = 0.5
    /// 1シーンの長さの上限（秒）．長すぎると，選んだ時刻から目当ての絵まで遠くなる．
    static let maximumSceneLength = 30.0
    /// 1シーンに残すラベルの数．索引の大きさを抑える．
    static let labelsPerScene = 12

    static func segment(
        frames: [SceneFrameLabels],
        videoID: UUID,
        duration: Double
    ) -> [SemanticSceneDocument] {
        let ordered = frames.sorted { $0.timeSeconds < $1.timeSeconds }
        var scenes: [SemanticSceneDocument] = []
        var start: Double?
        var merged: [String: Float] = [:]
        var lastFrame: [String: Float] = [:]

        func close(at end: Double) {
            guard let sceneStart = start else { return }
            let kept = merged.sorted { $0.value > $1.value }.prefix(labelsPerScene)
            if !kept.isEmpty {
                scenes.append(SemanticSceneDocument(
                    id: UUID(),
                    videoID: videoID,
                    startSeconds: sceneStart,
                    endSeconds: max(sceneStart, end),
                    labels: Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
                ))
            }
            start = nil
            merged = [:]
        }

        for frame in ordered {
            if let sceneStart = start {
                let similar = cosineSimilarity(lastFrame, frame.labels) >= continuityThreshold
                let tooLong = frame.timeSeconds - sceneStart >= maximumSceneLength
                if !similar || tooLong {
                    close(at: frame.timeSeconds)
                }
            }
            if start == nil { start = frame.timeSeconds }
            for (label, confidence) in frame.labels {
                merged[label] = max(merged[label] ?? 0, confidence)
            }
            lastFrame = frame.labels
        }
        close(at: max(duration, ordered.last?.timeSeconds ?? 0))
        return scenes
    }

    static func cosineSimilarity(_ a: [String: Float], _ b: [String: Float]) -> Double {
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var dot = 0.0
        for (label, value) in a {
            if let other = b[label] { dot += Double(value) * Double(other) }
        }
        let normA = sqrt(a.values.reduce(0.0) { $0 + Double($1) * Double($1) })
        let normB = sqrt(b.values.reduce(0.0) { $0 + Double($1) * Double($1) })
        let denominator = normA * normB
        guard denominator > 1e-9 else { return 0 }
        return dot / denominator
    }
}
