import Foundation

/// サイズを制限して世代を回す，追記専用のログファイル．
///
/// 現在のファイル `name` が `maxBytes` を超えそうになると，`name.1` へ移し，古い世代を 1 つずつ後ろへずらす．
/// `generations` を超えた世代は削除する．ディスクを使い切らないための上限であり，保持するのは最大で
/// `maxBytes × (generations + 1)` 程度．
///
/// - 書き込みは内部の直列キューで行うので，呼び出し側（HTTP のスレッド）を待たせない．
/// - ファイルは所有者だけが読み書きできる（0600）．ログには接続元の IP とアクセスしたパスが残る．
/// - 書き込みに失敗してもアプリは止めない．失敗したときは `onFailure` を 1 回だけ呼び，次の書き込みで再び開こうとする．
public final class RotatingLogFile: @unchecked Sendable {
  public let directory: URL
  public let baseName: String
  public let maxBytes: Int
  public let generations: Int

  /// 書き込みの失敗を知らせる．正常から失敗に変わったときに 1 回だけ呼ぶ．
  public var onFailure: (@Sendable (Error) -> Void)?

  private let queue = DispatchQueue(label: "MediaServerKit.RotatingLogFile")
  private var handle: FileHandle?
  private var currentSize = 0
  private var isFailing = false

  public init(directory: URL, baseName: String, maxBytes: Int, generations: Int) {
    self.directory = directory
    self.baseName = baseName
    self.maxBytes = max(1, maxBytes)
    self.generations = max(0, generations)
  }

  deinit {
    try? handle?.close()
  }

  /// 現在のログファイル．
  public var currentURL: URL { directory.appendingPathComponent(baseName) }

  /// `index` 世代前のログファイル（1 が直前の世代）．
  public func generationURL(_ index: Int) -> URL {
    directory.appendingPathComponent("\(baseName).\(index)")
  }

  /// 1 行を追記する（末尾の改行は付ける）．書き込みは非同期．
  public func append(_ line: String) {
    queue.async { [self] in
      write(Data((line + "\n").utf8))
    }
  }

  /// これまでに `append` した分が書き終わるまで待つ．テストと終了処理用．
  public func flush() {
    queue.sync {}
  }

  /// ファイルを閉じる．以降に `append` すると，開き直して続きに書く．
  public func close() {
    queue.sync {
      try? handle?.close()
      handle = nil
    }
  }

  // MARK: - 以下は queue の上でだけ呼ぶ

  private func write(_ data: Data) {
    do {
      if handle == nil { try openCurrent() }
      if currentSize > 0, currentSize + data.count > maxBytes {
        try rotate()
        try openCurrent()
      }
      try handle?.write(contentsOf: data)
      currentSize += data.count
      isFailing = false
    } catch {
      try? handle?.close()
      handle = nil
      if !isFailing {
        isFailing = true
        onFailure?(error)
      }
    }
  }

  private func openCurrent() throws {
    let manager = FileManager.default
    try manager.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    if !manager.fileExists(atPath: currentURL.path) {
      guard manager.createFile(atPath: currentURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
        throw CocoaError(.fileWriteUnknown)
      }
    }
    let opened = try FileHandle(forWritingTo: currentURL)
    currentSize = Int(try opened.seekToEnd())
    handle = opened
  }

  private func rotate() throws {
    try handle?.close()
    handle = nil
    let manager = FileManager.default
    guard generations > 0 else {
      try manager.removeItem(at: currentURL)
      return
    }
    // 最も古い世代を消し，後ろから順に 1 つずつずらす．
    try? manager.removeItem(at: generationURL(generations))
    if generations > 1 {
      for index in stride(from: generations - 1, through: 1, by: -1) {
        let source = generationURL(index)
        if manager.fileExists(atPath: source.path) {
          try manager.moveItem(at: source, to: generationURL(index + 1))
        }
      }
    }
    try manager.moveItem(at: currentURL, to: generationURL(1))
  }
}
