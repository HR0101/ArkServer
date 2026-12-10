import Foundation

/// アクセスログ 1 件分の情報．
public struct AccessLogRecord: Sendable, Equatable {
  public var date: Date
  public var clientIP: String
  public var method: String
  /// リクエストのパス．クエリ付きのまま受け取ってよい（整形のときに取り除く）．
  public var target: String
  public var status: Int
  public var durationMilliseconds: Int

  public init(date: Date, clientIP: String, method: String, target: String, status: Int, durationMilliseconds: Int) {
    self.date = date
    self.clientIP = clientIP
    self.method = method
    self.target = target
    self.status = status
    self.durationMilliseconds = durationMilliseconds
  }
}

/// アクセスログ 1 行の整形．
///
/// 書式は `時刻(UTC) クライアントIP メソッド パス ステータス 所要時間ms`．
///
/// ファイルに残すので，次の 2 点を守る．
/// - **クエリは残さない**．`?pin=` で PIN が渡されることがあり，ログに PIN が残ると漏えいになる．
/// - **1 件を必ず 1 行にする**．リクエストに改行などの制御文字を混ぜて，偽のログ行を作られないようにする．
public enum AccessLogFormatter {
  /// パスの最大長．これより長い分は切り捨てる．
  public static let maxPathLength = 512
  /// IP とメソッドの最大長．
  public static let maxTokenLength = 64

  /// ログ 1 行（末尾の改行は含まない）．
  public static func line(for record: AccessLogRecord) -> String {
    let timestamp = record.date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
    return [
      timestamp,
      token(record.clientIP),
      token(record.method),
      path(from: record.target),
      String(record.status),
      "\(max(0, record.durationMilliseconds))ms",
    ].joined(separator: " ")
  }

  /// リクエストの対象から，クエリとフラグメントを取り除き，1 行で表せる ASCII だけにしたパス．
  public static func path(from target: String) -> String {
    let withoutQuery = target.prefix { $0 != "?" && $0 != "#" }
    var result = ""
    var truncated = false
    for byte in String(withoutQuery).utf8 {
      let piece: String
      if byte > 0x20 && byte < 0x7F {
        piece = String(UnicodeScalar(byte))
      } else {
        // 制御文字，空白，ASCII 以外は %XX にする．
        piece = String(format: "%%%02X", byte)
      }
      if result.count + piece.count > maxPathLength {
        truncated = true
        break
      }
      result += piece
    }
    if result.isEmpty { return "-" }
    return truncated ? result + "..." : result
  }

  /// IP やメソッドのように，空白を含まない短い値．使えない文字は `?` にする．
  static func token(_ value: String) -> String {
    let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789.:_-%[]")
    let cleaned = String(value.prefix(maxTokenLength).map { allowed.contains($0) ? $0 : "?" })
    return cleaned.isEmpty ? "-" : cleaned
  }
}
