// ArkServer/Features/SceneSearch/Services/SceneSearchIndexStore.swift

import Foundation

// MARK: - シーン検索の索引の置き場 (#130)
//
// 解析は1本あたり数秒〜数十秒かかるので，作った索引は library.json と同じ
// `~/Movies/MacVideoServerData/` に保存して，次に起動したときもそのまま使う．
// あくまで作り直せる副産物なので，読めなければ黙って空から始め，書けなければ黙って諦める．
actor SceneSearchIndexStore {
    private nonisolated struct Payload: Codable {
        var scheme: String
        var index: SceneSemanticSearchIndex
    }

    /// 取り出し方（間隔・ラベルの数・シーンのまとめ方）を変えたら，前の索引は捨てて作り直す．
    static var schemeID: String {
        [
            "1",
            String(SceneFrameClassifier.baseInterval),
            String(SceneFrameClassifier.maximumFramesPerVideo),
            String(SceneFrameClassifier.labelsPerFrame),
            String(SceneSegmenter.continuityThreshold),
            String(SceneSegmenter.maximumSceneLength),
        ].joined(separator: "|")
    }

    static let fileName = "SceneSearchIndex.json"

    private let fileURL: URL

    init(directory: URL) {
        self.fileURL = directory.appendingPathComponent(Self.fileName)
    }

    func load() -> SceneSemanticSearchIndex {
        guard let data = try? Data(contentsOf: fileURL),
              let payload = try? JSONDecoder().decode(Payload.self, from: data),
              payload.scheme == Self.schemeID else { return SceneSemanticSearchIndex() }
        return payload.index
    }

    func save(_ index: SceneSemanticSearchIndex) {
        let payload = Payload(scheme: Self.schemeID, index: index)
        guard let data = try? JSONEncoder().encode(payload) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
