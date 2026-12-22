// ArkServer/Features/SceneSearch/Models/SceneQueryParser.swift

import Foundation
import NaturalLanguage

// MARK: - 検索文 → ラベルの重み (#130)
//
// 索引のシーンには Vision の英語ラベル（「dog」「blue_sky」など約1300種）しか付いていない．
// 検索文の語ごとに「どのラベルにどれだけ近いか」を求め，`SceneQueryTerm` にする．
//
// - 英語の語は，ラベルと同じ綴りなら重み 1．違う綴りは NaturalLanguage の単語埋め込み
//   （`NLEmbedding.wordEmbedding(for: .english)`）で近さを測り，近いものだけ弱めの重みで足す
//   （「puppy」→「dog」など）．
// - 日本語の単語埋め込みは OS に入っていないので，日本語は画面側で英語へ翻訳してから渡す
//   （Translation フレームワーク．`SceneSearchView`）．翻訳できないときのために，
//   よく使う語だけは `SceneQueryJapaneseLexicon` で直接ラベルへ写す．

/// 2語の近さ（0〜1）を返す．どちらかを知らなければ nil．
nonisolated protocol SceneWordSimilarity: Sendable {
    func similarity(_ lhs: String, _ rhs: String) -> Double?
}

/// OS の英語の単語埋め込みによる近さ．
nonisolated final class EnglishWordEmbeddingSimilarity: SceneWordSimilarity, @unchecked Sendable {
    // NLEmbedding はスレッドをまたいで同時に使わない（1回の検索の中でだけ使う）．
    private let embedding: NLEmbedding

    init?() {
        guard let embedding = NLEmbedding.wordEmbedding(for: .english) else { return nil }
        self.embedding = embedding
    }

    func similarity(_ lhs: String, _ rhs: String) -> Double? {
        guard embedding.contains(lhs), embedding.contains(rhs) else { return nil }
        // コサイン距離（0〜2）を 0〜1 の近さにする．
        let distance = embedding.distance(between: lhs, and: rhs, distanceType: .cosine)
        return min(1, max(0, 1 - distance))
    }
}

/// 検索文を語ごとのラベルの重みへ変換する．
nonisolated struct SceneQueryParser: Sendable {
    /// 語に対してラベルを並べた結果．
    nonisolated struct Result: Equatable, Sendable {
        var terms: [SceneQueryTerm]
        /// どのラベルにも結び付かなかった語（画面に「この語は探せません」として出す）．
        var unmatchedWords: [String]
    }

    /// 埋め込みの近さがこれ未満の語は結び付けない．
    static let minimumEmbeddingSimilarity = 0.15
    /// 綴りが違う語の重みは，同じ綴りより弱める（同じ綴りのラベルを必ず上に出す）．
    static let embeddingWeightScale = 0.8
    /// 1語あたりに残すラベルの数．
    static let labelsPerTerm = 20
    /// これ未満の重みは捨てる．
    static let minimumWeight = 0.1

    /// 探しても意味のない語（冠詞・前置詞や「動画」「シーン」など）．
    static let stopWords: Set<String> = [
        "a", "an", "the", "of", "in", "on", "at", "with", "and", "or", "to", "for", "from", "by",
        "over", "under", "near", "into", "onto", "about", "around", "through",
        "is", "are", "was", "were", "be", "it", "its", "this", "that", "these", "those", "there",
        "some", "my", "our", "your", "where", "which", "who", "what", "while",
        "scene", "scenes", "video", "videos", "clip", "clips", "movie", "image", "picture", "shot",
        "show", "shows", "showing", "find", "search",
    ]

    let vocabulary: [String]
    let similarity: (any SceneWordSimilarity)?

    init(vocabulary: [String], similarity: (any SceneWordSimilarity)?) {
        self.vocabulary = vocabulary
        self.similarity = similarity
    }

    /// 英語の検索文と，日本語の辞書から拾ったラベルを合わせて語の一覧にする．
    func parse(englishText: String, lexiconMatches: [SceneQueryJapaneseLexicon.Match] = []) -> Result {
        var terms: [SceneQueryTerm] = []
        var unmatched: [String] = []
        let known = Set(vocabulary)

        for match in lexiconMatches {
            let labels = match.labels.filter { known.contains($0) }
            if labels.isEmpty {
                unmatched.append(match.word)
            } else {
                terms.append(SceneQueryTerm(
                    word: match.word,
                    labelWeights: Dictionary(labels.map { ($0, 1.0) }, uniquingKeysWith: { current, _ in current })
                ))
            }
        }

        var seen = Set(terms.map(\.word))
        for word in Self.normalizedWords(in: englishText) where !seen.contains(word) {
            seen.insert(word)
            let weights = labelWeights(for: word)
            if weights.isEmpty {
                unmatched.append(word)
            } else {
                terms.append(SceneQueryTerm(word: word, labelWeights: weights))
            }
        }
        return Result(terms: terms, unmatchedWords: unmatched)
    }

    /// 1語をラベルの重みへ写す．ラベルが複数語（「blue_sky」）なら，各語の近さの平均にする
    /// （「sky」だけで探したときは「sky」のほうが「blue_sky」より上に来る）．
    func labelWeights(for word: String) -> [String: Double] {
        var partCache: [String: Double] = [:]
        func partScore(_ part: String) -> Double {
            if let cached = partCache[part] { return cached }
            let score: Double
            if part == word || Self.singular(part) == Self.singular(word) {
                score = 1
            } else if let similarity, let value = similarity.similarity(word, part),
                      value >= Self.minimumEmbeddingSimilarity {
                score = value * Self.embeddingWeightScale
            } else {
                score = 0
            }
            partCache[part] = score
            return score
        }

        var weights: [String: Double] = [:]
        for label in vocabulary {
            let parts = label.split(separator: "_").map(String.init)
            guard !parts.isEmpty else { continue }
            let average = parts.reduce(0.0) { $0 + partScore($1) } / Double(parts.count)
            if average >= Self.minimumWeight { weights[label] = average }
        }
        let kept = weights.sorted { $0.value > $1.value }.prefix(Self.labelsPerTerm)
        return Dictionary(uniqueKeysWithValues: kept.map { ($0.key, $0.value) })
    }

    /// 小文字にして語に分け，原形（「dogs」→「dog」）にそろえ，探す意味のない語を除く．
    static func normalizedWords(in text: String) -> [String] {
        let lowered = text.lowercased()
        guard !lowered.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        let tagger = NLTagger(tagSchemes: [.lemma])
        tagger.string = lowered
        tagger.setLanguage(.english, range: lowered.startIndex..<lowered.endIndex)
        var words: [String] = []
        tagger.enumerateTags(
            in: lowered.startIndex..<lowered.endIndex,
            unit: .word,
            scheme: .lemma,
            options: [.omitWhitespace, .omitPunctuation, .omitOther]
        ) { tag, range in
            let raw = String(lowered[range])
            let lemma = tag?.rawValue.lowercased() ?? raw
            let word = lemma.isEmpty ? raw : lemma
            if word.unicodeScalars.allSatisfy({ CharacterSet.letters.contains($0) }),
               word.count > 1,
               !stopWords.contains(word), !stopWords.contains(raw) {
                words.append(word)
            }
            return true
        }
        return words
    }

    /// 原形にそろわなかった複数形の取りこぼしを拾うための，ごく簡単な単数化．
    static func singular(_ word: String) -> String {
        if word.count > 3, word.hasSuffix("s"), !word.hasSuffix("ss") { return String(word.dropLast()) }
        return word
    }

    /// 文字列に日本語（ひらがな・カタカナ・漢字）が含まれるか．
    static func containsJapanese(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xFF66...0xFF9F: return true
            default: return false
            }
        }
    }
}

// MARK: - 日本語の語 → ラベル

/// 翻訳が使えないときでも，よく使う日本語の語で探せるようにする小さな辞書．
/// 行き先はすべて `VNClassifyImageRequest` のラベル（テストで実際のラベル一覧に含まれることを確かめている）．
nonisolated enum SceneQueryJapaneseLexicon {
    nonisolated struct Match: Equatable, Sendable {
        let word: String
        let labels: [String]
    }

    static let entries: [String: [String]] = [
        "犬": ["dog"], "いぬ": ["dog"], "イヌ": ["dog"], "子犬": ["dog"],
        "猫": ["cat"], "ねこ": ["cat"], "ネコ": ["cat"], "子猫": ["cat"],
        "鳥": ["bird"], "馬": ["horse"], "魚": ["fish"], "動物": ["animal"], "虫": ["insect"], "蝶": ["butterfly"],
        "車": ["car"], "自動車": ["car"], "自転車": ["bicycle"], "バイク": ["motorcycle"],
        "電車": ["train"], "列車": ["train"], "飛行機": ["airplane"], "船": ["boat"], "ボート": ["boat"],
        "バス": ["bus"], "トラック": ["truck"],
        "空": ["sky"], "青空": ["blue_sky"], "夜空": ["night_sky"], "曇り": ["cloudy"],
        "海": ["ocean"], "砂浜": ["beach"], "ビーチ": ["beach"], "浜辺": ["beach", "shore"],
        "山": ["mountain"], "川": ["river"], "湖": ["lake"], "森": ["forest"], "木": ["tree"], "花": ["flower"],
        "雪": ["snow"], "雪だるま": ["snowman"], "夕日": ["sunset_sunrise"], "夕焼け": ["sunset_sunrise"],
        "朝日": ["sunset_sunrise"], "日の出": ["sunset_sunrise"], "太陽": ["sun"], "虹": ["rainbow"],
        "雷": ["lightning"], "火": ["fire"], "炎": ["fire"], "花火": ["fireworks"], "月": ["moon"],
        "滝": ["waterfall"], "砂漠": ["desert"], "公園": ["park"], "庭": ["garden"], "草": ["grass"],
        "水": ["water"], "氷": ["ice"],
        "食べ物": ["food"], "料理": ["food"], "食事": ["food"], "ケーキ": ["cake"], "寿司": ["sushi"],
        "ラーメン": ["ramen"], "コーヒー": ["coffee"], "ビール": ["beer"], "ワイン": ["wine"],
        "ギター": ["guitar"], "ピアノ": ["piano"], "ドラム": ["drum"], "音楽": ["music"],
        "コンサート": ["concert"], "ライブ": ["concert", "performance"], "歌手": ["singer"],
        "ダンス": ["dancing"], "踊り": ["dancing"],
        "人": ["people"], "人々": ["people"], "群衆": ["crowd"], "観客": ["crowd"],
        "子供": ["child"], "子ども": ["child"], "赤ちゃん": ["baby"], "花嫁": ["bride"], "結婚式": ["wedding"],
        "街": ["cityscape", "street"], "都市": ["cityscape"], "ビル": ["skyscraper", "building"],
        "建物": ["building"], "道": ["road"], "道路": ["road"], "通り": ["street"], "橋": ["bridge"],
        "家": ["house_single"], "部屋": ["interior_room"], "台所": ["kitchen"], "キッチン": ["kitchen"],
        "寝室": ["bedroom"], "リビング": ["living_room"], "教室": ["classroom"],
        "プール": ["pool"], "水泳": ["swimming"], "サッカー": ["soccer"], "野球": ["baseball"],
        "バスケ": ["basketball"], "スポーツ": ["sport"], "ボール": ["ball"],
        "本": ["book"], "パソコン": ["computer"], "スマホ": ["phone"], "テレビ": ["television"],
        "ゲーム": ["videogame"], "おもちゃ": ["toy"],
    ]

    /// 文中の辞書の語を，長いものから順に拾う（「青空」を「空」より先に取り，二重に数えない）．
    static func matches(in text: String) -> [Match] {
        var remaining = text
        var found: [(position: Int, match: Match)] = []
        for key in entries.keys.sorted(by: { $0.count > $1.count }) {
            while let range = remaining.range(of: key) {
                let position = remaining.distance(from: remaining.startIndex, to: range.lowerBound)
                found.append((position, Match(word: key, labels: entries[key] ?? [])))
                // 同じ長さの空白で埋めて，位置を保ったまま短い語に再び当たらないようにする．
                remaining.replaceSubrange(range, with: String(repeating: " ", count: key.count))
            }
        }
        var seen = Set<String>()
        return found
            .sorted { $0.position < $1.position }
            .map(\.match)
            .filter { seen.insert($0.word).inserted }
    }
}
