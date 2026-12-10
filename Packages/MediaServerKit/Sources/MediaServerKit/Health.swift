import Foundation

/// ライブラリの読み込み状態．
public enum LibraryHealth: String, Codable, Sendable {
  /// 読み書きできる．
  case ready
  /// このビルドより新しい形式のため，読み取り専用で開いている．
  case readOnly
  /// 保存先を準備できない，または読み込めない．
  case failed
}

/// サーバー全体の状態．
public enum HealthStatus: String, Codable, Sendable {
  /// 問題なし．
  case ok
  /// 動いているが，注意が要る（読み取り専用，ディスクの空きが少ない）．
  case degraded
  /// ライブラリを使えない．
  case error
}

/// `GET /healthz` が返す内容．
public struct HealthReport: Codable, Equatable, Sendable {
  public let status: HealthStatus
  /// サーバーの稼働秒数．
  public let uptime: Int
  public let library: LibraryHealth
  /// 保存先のボリュームの空き容量（バイト）．取得できなければ省く．
  public let freeDiskBytes: Int64?
  /// 空き容量が下限（`HealthEvaluator.minimumFreeDiskBytes`）を下回っているか．
  public let lowDisk: Bool

  public init(status: HealthStatus, uptime: Int, library: LibraryHealth, freeDiskBytes: Int64?, lowDisk: Bool) {
    self.status = status
    self.uptime = uptime
    self.library = library
    self.freeDiskBytes = freeDiskBytes
    self.lowDisk = lowDisk
  }
}

/// 死活監視用の判定．HTTP サーバーの実装（Swifter / Hummingbird）に依存しない．
public enum HealthEvaluator {
  /// これを下回ると，ディスクの空きが少ないとみなす（1 GiB）．
  public static let minimumFreeDiskBytes: Int64 = 1_073_741_824

  public static func evaluate(library: LibraryHealth, freeDiskBytes: Int64?, uptime: Int) -> HealthReport {
    let lowDisk = freeDiskBytes.map { $0 < minimumFreeDiskBytes } ?? false
    let status: HealthStatus
    switch library {
    case .failed:
      status = .error
    case .readOnly:
      status = .degraded
    case .ready:
      status = lowDisk ? .degraded : .ok
    }
    return HealthReport(
      status: status, uptime: max(0, uptime), library: library, freeDiskBytes: freeDiskBytes, lowDisk: lowDisk)
  }

  /// 監視ツール向けの HTTP ステータス．使えないとき（`error`）だけ 503 にする．
  /// `degraded` は動いているので 200 のままにする（再起動を誘発しないため）．
  public static func httpStatusCode(for report: HealthReport) -> Int {
    report.status == .error ? 503 : 200
  }

  /// 認証なしで返す本文．状態の 3 値だけ．ディスクの容量や稼働時間は含めない．
  public static func summaryJSON(_ report: HealthReport) -> Data {
    Data(#"{"status":"\#(report.status.rawValue)"}"#.utf8)
  }

  /// 認証済み（または認証オフ）のときに返す詳細．
  public static func detailJSON(_ report: HealthReport) -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return (try? encoder.encode(report)) ?? summaryJSON(report)
  }
}
