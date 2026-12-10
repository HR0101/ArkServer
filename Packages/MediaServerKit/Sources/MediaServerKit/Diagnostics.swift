import Foundation

/// 診断バンドルに入れる文章の匿名化．不具合の報告に添付されるので，個人や端末が分かる情報を伏せる．
///
/// 伏せるもの：ホームフォルダのパス（ユーザー名），接続元の IP アドレス，`pin=` の値．
/// 伏せないもの：動画やアルバムの名前を含む行は，そもそもバンドルに入れない（ログはアクセスログと更新ログだけ）．
public enum DiagnosticsAnonymizer {
  public static func anonymize(_ text: String, homeDirectory: String) -> String {
    var result = text
    // 1. ホームフォルダ（実際の値）を `~` に．続けて，ほかのユーザーのパスも伏せる．
    if !homeDirectory.isEmpty, homeDirectory != "/" {
      result = result.replacingOccurrences(of: homeDirectory, with: "~")
    }
    result = replace(#"/Users/[^/\s"']+"#, in: result, with: "/Users/<user>")
    // 2. IPv4 は最後の 1 つを伏せる（同じネットワークの機器であることは残す）．
    result = replace(
      #"\b((?:25[0-5]|2[0-4][0-9]|1?[0-9]{1,2})\.(?:25[0-5]|2[0-4][0-9]|1?[0-9]{1,2})\.(?:25[0-5]|2[0-4][0-9]|1?[0-9]{1,2}))\.(?:25[0-5]|2[0-4][0-9]|1?[0-9]{1,2})\b"#,
      in: result, with: "$1.x")
    // 3. IPv6 は丸ごと伏せる．`::` を含むものと，8 つの区切りがそろったものだけを対象にし，時刻（11:30:37）は壊さない．
    result = replace(
      #"(?<![0-9A-Za-z:])(?:(?:[0-9A-Fa-f]{1,4}:){1,7}:(?:[0-9A-Fa-f]{1,4}(?::[0-9A-Fa-f]{1,4}){0,6})?|::(?:[0-9A-Fa-f]{1,4}(?::[0-9A-Fa-f]{1,4}){0,6})|(?:[0-9A-Fa-f]{1,4}:){7}[0-9A-Fa-f]{1,4})(?:%[0-9A-Za-z]+)?(?![0-9A-Za-z:])"#,
      in: result, with: "<ipv6>")
    // 4. PIN は，クエリでもヘッダーでも伏せる（ログに残らない設計だが，念のため）．
    result = replace(#"(?i)(pin=)[^&\s]+"#, in: result, with: "$1<redacted>")
    result = replace(#"(?i)(X-Auth-PIN:\s*)\S+"#, in: result, with: "$1<redacted>")
    return result
  }

  /// 末尾の `maxLines` 行だけを残す．長いログを，直近の分だけにするため．
  public static func tail(_ text: String, maxLines: Int) -> String {
    guard maxLines > 0 else { return "" }
    let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    // 末尾の改行で生まれる空の要素は数えない．
    let content = lines.last == "" ? lines.dropLast() : lines[...]
    guard content.count > maxLines else { return content.joined(separator: "\n") + (text.hasSuffix("\n") ? "\n" : "") }
    return content.suffix(maxLines).joined(separator: "\n") + "\n"
  }

  private static func replace(_ pattern: String, in text: String, with template: String) -> String {
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
    let range = NSRange(text.startIndex..., in: text)
    return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
  }
}

/// 診断レポートに書く，アプリと環境の情報．
public struct DiagnosticsInfo: Sendable {
  public struct StorageEntry: Sendable, Equatable {
    public var name: String
    public var bytes: Int64
    public init(name: String, bytes: Int64) {
      self.name = name
      self.bytes = bytes
    }
  }

  public var generatedAt: Date
  public var appVersion: String
  public var appBuild: String
  public var bundleIdentifier: String
  public var osVersion: String
  public var architecture: String
  public var physicalMemoryBytes: UInt64
  public var serverEngine: String
  public var isServerRunning: Bool
  public var isAuthEnabled: Bool
  public var library: LibraryHealth
  public var videoCount: Int
  public var photoCount: Int
  public var albumCount: Int
  public var trashCount: Int
  public var storage: [StorageEntry]
  public var freeDiskBytes: Int64?

  public init(
    generatedAt: Date, appVersion: String, appBuild: String, bundleIdentifier: String,
    osVersion: String, architecture: String, physicalMemoryBytes: UInt64,
    serverEngine: String, isServerRunning: Bool, isAuthEnabled: Bool,
    library: LibraryHealth, videoCount: Int, photoCount: Int, albumCount: Int, trashCount: Int,
    storage: [StorageEntry], freeDiskBytes: Int64?
  ) {
    self.generatedAt = generatedAt
    self.appVersion = appVersion
    self.appBuild = appBuild
    self.bundleIdentifier = bundleIdentifier
    self.osVersion = osVersion
    self.architecture = architecture
    self.physicalMemoryBytes = physicalMemoryBytes
    self.serverEngine = serverEngine
    self.isServerRunning = isServerRunning
    self.isAuthEnabled = isAuthEnabled
    self.library = library
    self.videoCount = videoCount
    self.photoCount = photoCount
    self.albumCount = albumCount
    self.trashCount = trashCount
    self.storage = storage
    self.freeDiskBytes = freeDiskBytes
  }
}

/// 診断レポート（`report.txt`）の本文．
///
/// 入れるのは件数・サイズ・状態だけ．動画やアルバムの名前，PIN，接続先の URL は入れない．
public enum DiagnosticsReport {
  public static func text(_ info: DiagnosticsInfo) -> String {
    let timestamp = info.generatedAt.formatted(Date.ISO8601FormatStyle())
    var lines = [
      "ArkServer 診断情報",
      "生成日時: \(timestamp)",
      "",
      "[アプリ]",
      "バージョン: \(info.appVersion) (\(info.appBuild))",
      "Bundle ID: \(info.bundleIdentifier)",
      "",
      "[環境]",
      "macOS: \(info.osVersion)",
      "アーキテクチャ: \(info.architecture)",
      "メモリ: \(size(Int64(clamping: info.physicalMemoryBytes)))",
      "",
      "[サーバー]",
      "エンジン: \(info.serverEngine)",
      "稼働中: \(info.isServerRunning ? "はい" : "いいえ")",
      "PIN 認証: \(info.isAuthEnabled ? "有効" : "無効")",
      "",
      "[ライブラリ]",
      "状態: \(info.library.rawValue)",
      "動画: \(info.videoCount) 件",
      "画像: \(info.photoCount) 件",
      "アルバム: \(info.albumCount) 件",
      "ゴミ箱: \(info.trashCount) 件",
      "",
      "[ストレージ]",
    ]
    for entry in info.storage {
      lines.append("\(entry.name): \(size(entry.bytes))")
    }
    if let free = info.freeDiskBytes {
      let low = free < HealthEvaluator.minimumFreeDiskBytes ? "（空きが少ない）" : ""
      lines.append("空き容量: \(size(free))\(low)")
    } else {
      lines.append("空き容量: 不明")
    }
    return lines.joined(separator: "\n") + "\n"
  }

  /// 「1.50 GiB (1610612736 bytes)」の形．
  static func size(_ bytes: Int64) -> String {
    let gib = Double(bytes) / 1_073_741_824
    let mib = Double(bytes) / 1_048_576
    let human = gib >= 1 ? String(format: "%.2f GiB", gib) : String(format: "%.1f MiB", mib)
    return "\(human) (\(bytes) bytes)"
  }
}
