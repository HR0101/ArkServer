// ArkServer/Features/CreativeAI/SceneSemanticSearchIndex.swift

import Foundation

/// シーン単位の埋め込みベクトル＋キーワード索引エントリ (#130)。
nonisolated struct SemanticSceneDocument: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let videoID: UUID
    let timestampSeconds: Double
    let embedding: [Double]
    let tags: [String]
}

/// 自然言語検索ヒット結果。
nonisolated struct SemanticSceneHit: Equatable, Sendable {
    let document: SemanticSceneDocument
    let similarityScore: Double
}

/// オンデバイス AI 埋め込みのコサイン類似度＋タグ重み付き検索インデックス (#130)。
nonisolated struct SceneSemanticSearchIndex: Codable, Equatable, Sendable {
    private(set) var documents: [SemanticSceneDocument] = []

    mutating func upsert(_ document: SemanticSceneDocument) {
        if let idx = documents.firstIndex(where: { $0.id == document.id }) {
            documents[idx] = document
        } else {
            documents.append(document)
        }
    }

    func search(queryEmbedding: [Double], keywords: [String] = [], limit: Int = 10) -> [SemanticSceneHit] {
        let loweredKeywords = Set(keywords.map { $0.lowercased() }.filter { !$0.isEmpty })
        let scored = documents.map { doc -> SemanticSceneHit in
            let cosine = Self.cosineSimilarity(queryEmbedding, doc.embedding)
            let docTags = Set(doc.tags.map { $0.lowercased() })
            let keywordOverlap = loweredKeywords.isEmpty ? 0.0 : Double(loweredKeywords.intersection(docTags).count) * 0.15
            return SemanticSceneHit(document: doc, similarityScore: cosine + keywordOverlap)
        }
        return scored
            .sorted { $0.similarityScore > $1.similarityScore }
            .prefix(max(1, limit))
            .map { $0 }
    }

    private static func cosineSimilarity(_ a: [Double], _ b: [Double]) -> Double {
        let count = min(a.count, b.count)
        guard count > 0 else { return 0 }
        var dot = 0.0
        var normA = 0.0
        var normB = 0.0
        for i in 0..<count {
            dot += a[i] * b[i]
            normA += a[i] * a[i]
            normB += b[i] * b[i]
        }
        let denom = sqrt(normA) * sqrt(normB)
        guard denom > 1e-9 else { return 0 }
        return dot / denom
    }
}
