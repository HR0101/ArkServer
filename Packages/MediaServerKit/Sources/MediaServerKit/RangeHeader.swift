import Foundation

/// HTTP `Range` ヘッダの解析．動画シーク再生（206 Partial Content）で使う純粋関数．
public enum RangeHeader {
  /// 単一の範囲 `bytes=start-end` / `bytes=start-` / `bytes=-suffix` を解析し，両端を含む `(start, end)` バイト範囲を返す．
  /// - `start-end`: end がサイズ超過なら末尾にクランプ．
  /// - `start-`: 末尾まで．
  /// - `-suffix`: 末尾から suffix バイト（suffix がサイズ以上なら全体）．
  /// - 次の場合は nil（呼び出し側は Range を無視して全体を返す．RFC 9110 で許されている）:
  ///   単位が bytes でない，サイズ 0，数字でない値，反転した範囲，サイズ以降の開始位置，
  ///   suffix が 0，複数の範囲（`0-1,5-9`）．
  public static func parse(_ header: String, totalSize: UInt64) -> (UInt64, UInt64)? {
    guard totalSize > 0 else { return nil }
    let trimmed = header.trimmingCharacters(in: .whitespaces)
    guard let equalIndex = trimmed.firstIndex(of: "="),
          trimmed[..<equalIndex].lowercased() == "bytes" else { return nil }
    let specification = trimmed[trimmed.index(after: equalIndex)...].trimmingCharacters(in: .whitespaces)
    // 複数の範囲は，multipart で返す必要がある。扱わず，全体を返してもらう。
    guard !specification.contains(",") else { return nil }

    let parts = specification.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
    guard parts.count == 2 else { return nil }
    let first = parts[0].trimmingCharacters(in: .whitespaces)
    let last = parts[1].trimmingCharacters(in: .whitespaces)
    let lastByte = totalSize - 1

    if first.isEmpty {
      // 末尾から数える範囲（bytes=-500 は，最後の 500 バイト）
      guard let suffixLength = number(last), suffixLength > 0 else { return nil }
      return suffixLength >= totalSize ? (0, lastByte) : (totalSize - suffixLength, lastByte)
    }

    guard let start = number(first), start < totalSize else { return nil }
    if last.isEmpty { return (start, lastByte) }
    guard let end = number(last), end >= start else { return nil }
    return (start, min(end, lastByte))
  }

  /// 数字だけで書かれた非負の整数（符号・空白・小数は不可）．
  private static func number(_ text: String) -> UInt64? {
    guard !text.isEmpty, text.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }) else { return nil }
    return UInt64(text)
  }
}
