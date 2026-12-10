import Foundation

/// 字幕 1 件分（表示する時間帯と本文）。
public struct SubtitleCue: Equatable, Sendable {
  /// 表示を始める時刻（秒）。
  public var start: TimeInterval
  /// 表示を終える時刻（秒）。
  public var end: TimeInterval
  /// 本文（改行を含みうる。装飾タグは取り除いてある）。
  public var text: String

  public init(start: TimeInterval, end: TimeInterval, text: String) {
    self.start = start
    self.end = end
    self.text = text
  }
}

/// SRT / WebVTT の字幕ファイルの読み取りと，ブラウザ向けの WebVTT への変換．
///
/// 外部のファイルを読むので，壊れた入力で落ちないこと・大きすぎる入力で止まらないことを優先する。
/// 読めない箇所は黙って飛ばし，読めた分だけを返す。
public enum SubtitleParser {
  /// これより大きい字幕ファイルは読まない（5 MiB。映画 1 本の字幕は，普通は 100 KiB 前後）。
  public static let maxByteCount = 5 * 1_024 * 1_024
  /// 読み取る字幕の上限数（これを超えた分は捨てる）。
  public static let maxCueCount = 20_000
  /// 1 件の本文の最大文字数（長すぎる行を切る）。
  public static let maxTextLength = 2_000

  // MARK: - 文字コード

  /// 字幕ファイルのバイト列を文字列にする。
  /// BOM つきの UTF-8 / UTF-16 を判別し，BOM が無ければ UTF-8，読めなければ Shift_JIS，最後に Latin-1 を試す。
  /// 大きすぎる入力は nil。
  public static func decode(_ data: Data) -> String? {
    guard data.count <= maxByteCount else { return nil }
    if data.starts(with: [0xEF, 0xBB, 0xBF]) {
      return String(data: data.dropFirst(3), encoding: .utf8)
    }
    if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
      return String(data: data, encoding: .utf16)
    }
    if let text = String(data: data, encoding: .utf8) { return text }
    if let text = String(data: data, encoding: .shiftJIS) { return text }
    return String(data: data, encoding: .isoLatin1)
  }

  // MARK: - 読み取り

  /// SRT / WebVTT のどちらでも読める（見出し `WEBVTT` の有無にかかわらず，タイムコード行から判断する）。
  /// 開始時刻の昇順に並べて返す。
  public static func parse(_ text: String) -> [SubtitleCue] {
    let normalized = text
      .replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
    let blocks = normalized.components(separatedBy: "\n\n")

    var cues: [SubtitleCue] = []
    for block in blocks {
      if cues.count >= maxCueCount { break }
      if let cue = parseBlock(block) { cues.append(cue) }
    }
    // 乱れた並びでも，探す処理が正しく動くように整える（安定ソート）。
    return cues.enumerated()
      .sorted { lhs, rhs in
        lhs.element.start == rhs.element.start ? lhs.offset < rhs.offset : lhs.element.start < rhs.element.start
      }
      .map(\.element)
  }

  /// 1 ブロック（空行で区切られた塊）を 1 件の字幕にする。字幕でなければ nil。
  private static func parseBlock(_ block: String) -> SubtitleCue? {
    var lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    // 先頭の空行や BOM を落とす。
    while let first = lines.first, first.trimmingCharacters(in: .whitespaces).isEmpty { lines.removeFirst() }
    guard let firstLine = lines.first else { return nil }
    let head = firstLine.trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}")).trimmingCharacters(in: .whitespaces)
    // WebVTT の見出し・注釈・スタイル・領域の定義は字幕ではない。
    if head.hasPrefix("WEBVTT") || head.hasPrefix("NOTE") || head.hasPrefix("STYLE") || head.hasPrefix("REGION") {
      return nil
    }

    // タイムコード行は 1 行目（識別子なし）か 2 行目（番号や識別子あり）にある。
    guard let timeIndex = lines.prefix(2).firstIndex(where: { $0.contains("-->") }),
          let (start, end) = parseTimeRange(lines[timeIndex]) else { return nil }
    guard end > start else { return nil }

    let body = lines[(timeIndex + 1)...]
      .map { stripMarkup($0).trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
      .joined(separator: "\n")
    guard !body.isEmpty else { return nil }
    return SubtitleCue(start: start, end: end, text: String(body.prefix(maxTextLength)))
  }

  /// `00:01:02,345 --> 00:01:05,000 align:start` のような行から，開始と終了を取り出す。
  static func parseTimeRange(_ line: String) -> (TimeInterval, TimeInterval)? {
    let parts = line.components(separatedBy: "-->")
    guard parts.count == 2 else { return nil }
    let startText = parts[0].trimmingCharacters(in: .whitespaces)
    // 終了の後ろには，WebVTT の位置指定（align:start など）が付くことがある。
    let endText = parts[1].trimmingCharacters(in: .whitespaces)
      .split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
      .first.map(String.init) ?? ""
    guard let start = parseTimestamp(startText), let end = parseTimestamp(endText) else { return nil }
    return (start, end)
  }

  /// `HH:MM:SS,mmm` / `HH:MM:SS.mmm` / `MM:SS.mmm` を秒にする。
  static func parseTimestamp(_ text: String) -> TimeInterval? {
    let separated = text.replacingOccurrences(of: ",", with: ".")
    let fields = separated.split(separator: ":", omittingEmptySubsequences: false)
    guard fields.count == 2 || fields.count == 3 else { return nil }

    let secondParts = fields[fields.count - 1].split(separator: ".", omittingEmptySubsequences: false)
    guard secondParts.count <= 2,
          let seconds = Int(secondParts[0]), (0..<60).contains(seconds) else { return nil }
    var fraction = 0.0
    if secondParts.count == 2 {
      let digits = String(secondParts[1])
      guard !digits.isEmpty, digits.count <= 9, digits.allSatisfy(\.isASCII), digits.allSatisfy(\.isNumber),
            let value = Double("0." + digits) else { return nil }
      fraction = value
    }
    guard let minutes = Int(fields[fields.count - 2]), (0..<60).contains(minutes) || fields.count == 2 else { return nil }
    var hours = 0
    if fields.count == 3 {
      guard let parsedHours = Int(fields[0]), parsedHours >= 0, parsedHours < 100_000 else { return nil }
      hours = parsedHours
    }
    guard minutes >= 0 else { return nil }
    return Double(hours * 3_600 + minutes * 60 + seconds) + fraction
  }

  /// `<i>` `<b>` `<font ...>` `<c.class>` `<00:01.000>`（WebVTT）と，`{\an8}`（SSA 由来）を取り除く。
  static func stripMarkup(_ line: String) -> String {
    var result = ""
    var depth = 0
    var braceDepth = 0
    for character in line {
      switch character {
      case "<": depth += 1
      case ">": if depth > 0 { depth -= 1 } else { result.append(character) }
      case "{": braceDepth += 1
      case "}": if braceDepth > 0 { braceDepth -= 1 } else { result.append(character) }
      default:
        if depth == 0, braceDepth == 0 { result.append(character) }
      }
    }
    // 閉じていない `<` や `{` が末尾まで続く行は，丸ごと捨てずに，開いた位置の手前までを残す（上のループが既に除外済み）。
    return result
      .replacingOccurrences(of: "&nbsp;", with: " ")
      .replacingOccurrences(of: "&lt;", with: "<")
      .replacingOccurrences(of: "&gt;", with: ">")
      .replacingOccurrences(of: "&amp;", with: "&")
  }

  // MARK: - 検索

  /// `time` に表示すべき字幕（同時に複数あれば，開始が遅い順にすべて）。`cues` は `parse` が返した並びを前提にする。
  public static func activeCues(at time: TimeInterval, in cues: [SubtitleCue]) -> [SubtitleCue] {
    guard time >= 0, !cues.isEmpty else { return [] }
    // 開始が time 以下の最後の位置（二分探索）。そこから手前へ，終了が過ぎていないものを拾う。
    var low = 0
    var high = cues.count
    while low < high {
      let middle = (low + high) / 2
      if cues[middle].start <= time { low = middle + 1 } else { high = middle }
    }
    var found: [SubtitleCue] = []
    var index = low - 1
    // 重なる字幕を拾うために，一定の本数だけ手前まで見る（時間に比例して見る範囲を広げない）。
    var remaining = 16
    while index >= 0, remaining > 0 {
      if cues[index].end > time { found.append(cues[index]) }
      index -= 1
      remaining -= 1
    }
    return found
  }

  // MARK: - WebVTT への変換

  /// ブラウザの `<track>` へ渡す WebVTT にする。本文の `&` `<` `>` はエスケープする。
  public static func webVTT(from cues: [SubtitleCue]) -> String {
    var output = "WEBVTT\n\n"
    for cue in cues {
      output += "\(timestamp(cue.start)) --> \(timestamp(cue.end))\n"
      output += escape(cue.text) + "\n\n"
    }
    return output
  }

  private static func timestamp(_ seconds: TimeInterval) -> String {
    let milliseconds = Int((max(0, seconds) * 1_000).rounded())
    let hours = milliseconds / 3_600_000
    let minutes = (milliseconds / 60_000) % 60
    let secs = (milliseconds / 1_000) % 60
    let millis = milliseconds % 1_000
    return String(format: "%02d:%02d:%02d.%03d", hours, minutes, secs, millis)
  }

  private static func escape(_ text: String) -> String {
    text
      .replacingOccurrences(of: "&", with: "&amp;")
      .replacingOccurrences(of: "<", with: "&lt;")
      .replacingOccurrences(of: ">", with: "&gt;")
      // WebVTT では，本文の中の空行（連続する改行）は次の字幕の始まりになるので，なくす。
      .replacingOccurrences(of: "\n\n", with: "\n")
  }
}

/// 動画の隣にある字幕ファイルの探し方（ファイル名だけで決まる，ディスクに触れない部分）。
public enum SubtitleLocator {
  /// 対応する字幕の拡張子。
  public static let extensions = ["srt", "vtt"]

  /// `fileNames`（動画と同じフォルダの中身）から，`videoFileName` に対応する字幕を，優先順に返す。
  /// 対象は `動画名.srt` `動画名.vtt` と，言語つきの `動画名.ja.srt` `動画名.en.vtt` など。
  /// 優先は，言語なし → 日本語（ja / jpn / japanese）→ 英語 → その他の言語（名前順）。
  public static func candidates(forVideoFileName videoFileName: String, in fileNames: [String]) -> [String] {
    let base = (videoFileName as NSString).deletingPathExtension.lowercased()
    guard !base.isEmpty else { return [] }

    var matches: [(name: String, rank: Int, language: String)] = []
    for name in fileNames {
      let lower = name.lowercased()
      guard let dot = lower.lastIndex(of: "."),
            extensions.contains(String(lower[lower.index(after: dot)...])) else { continue }
      let stem = String(lower[..<dot])
      if stem == base {
        matches.append((name, 0, ""))
      } else if stem.hasPrefix(base + ".") {
        let language = String(stem.dropFirst(base.count + 1))
        // 言語コードらしいもの（英数字とハイフンだけ。20 文字まで）だけを取る。`動画名.backup.srt` などは除く。
        guard !language.isEmpty, language.count <= 20,
              language.allSatisfy({ $0.isASCII && ($0.isLetter || $0 == "-" || $0 == "_") }) else { continue }
        matches.append((name, rank(forLanguage: language), language))
      }
    }
    return matches
      .sorted { lhs, rhs in
        lhs.rank == rhs.rank
          ? (lhs.language == rhs.language ? lhs.name < rhs.name : lhs.language < rhs.language)
          : lhs.rank < rhs.rank
      }
      .map(\.name)
  }

  private static func rank(forLanguage language: String) -> Int {
    let code = language.split(whereSeparator: { $0 == "-" || $0 == "_" }).first.map(String.init) ?? language
    if ["ja", "jpn", "japanese", "jp"].contains(code) { return 1 }
    if ["en", "eng", "english"].contains(code) { return 2 }
    return 3
  }
}
