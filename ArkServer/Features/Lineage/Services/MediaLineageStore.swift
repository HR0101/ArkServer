import Foundation
import Observation

/// 派生メディアの系譜（Lineage）と非破壊レシピを管理・永続化するストア（#136）。
@MainActor
@Observable
final class MediaLineageStore {
  /// HTTP / MCP ワーカーなどの非分離スレッドから同期なしで読める最新スナップショット。
  nonisolated let snapshotRecords = LockedBox<[MediaLineageRecord]>([])

  private(set) var records: [MediaLineageRecord] = []

  @ObservationIgnored private let fileURL: URL
  @ObservationIgnored private let persistenceEnabled: Bool

  init(rootURL: URL, persistenceEnabled: Bool = true) {
    self.fileURL = rootURL.appendingPathComponent("lineage.json")
    self.persistenceEnabled = persistenceEnabled
    if persistenceEnabled {
      loadFromDisk()
    }
  }

  /// 出力メディア ID ごとに 1 件の系譜レコードを登録・更新する。
  func upsert(_ record: MediaLineageRecord) {
    if let existingIndex = records.firstIndex(where: { $0.outputVideoID == record.outputVideoID }) {
      records[existingIndex] = record
    } else {
      records.append(record)
    }
    syncAndPersist()
  }

  func remove(outputVideoID: UUID) {
    remove(outputVideoIDs: [outputVideoID])
  }

  /// 完全に削除したメディアの系譜をまとめて消す。該当がなければ書き込まない。
  /// 元動画を消しても、そこから作った派生メディアの記録（元のファイル名と区間）は残す。
  func remove(outputVideoIDs: some Collection<UUID>) {
    let targets = Set(outputVideoIDs)
    guard records.contains(where: { targets.contains($0.outputVideoID) }) else { return }
    records.removeAll { targets.contains($0.outputVideoID) }
    syncAndPersist()
  }

  func record(forOutputVideoID videoID: UUID) -> MediaLineageRecord? {
    records.first { $0.outputVideoID == videoID }
  }

  /// 指定された元動画を直接の親として生成された派生レコード一覧を返す。
  func derivedRecords(fromSourceVideoID videoID: UUID) -> [MediaLineageRecord] {
    records.filter { $0.parentVideoIDs.contains(videoID) }
  }

  /// 多段派生を含むすべての祖先動画 ID を循環安全（BFS）に辿って返す。
  func ancestorVideoIDs(of videoID: UUID) -> [UUID] {
    Self.ancestorVideoIDs(of: videoID, in: records)
  }

  nonisolated static func ancestorVideoIDs(
    of videoID: UUID,
    in records: [MediaLineageRecord]
  ) -> [UUID] {
    let byOutputID = Dictionary(
      records.map { ($0.outputVideoID, $0) },
      uniquingKeysWith: { _, latest in latest }
    )
    var visited: Set<UUID> = [videoID]
    var queue: [UUID] = [videoID]
    var ancestors: [UUID] = []

    while !queue.isEmpty {
      let current = queue.removeFirst()
      guard let record = byOutputID[current] else { continue }
      for parentID in record.parentVideoIDs where visited.insert(parentID).inserted {
        ancestors.append(parentID)
        queue.append(parentID)
      }
    }
    return ancestors
  }

  // MARK: - Persistence

  private func syncAndPersist() {
    snapshotRecords.value = records
    guard persistenceEnabled else { return }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    guard let data = try? encoder.encode(records) else { return }
    try? FileManager.default.createDirectory(
      at: fileURL.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try? data.write(to: fileURL, options: .atomic)
  }

  private func loadFromDisk() {
    guard let data = try? Data(contentsOf: fileURL) else { return }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    if let loaded = try? decoder.decode([MediaLineageRecord].self, from: data) {
      records = loaded
      snapshotRecords.value = loaded
    }
  }
}
