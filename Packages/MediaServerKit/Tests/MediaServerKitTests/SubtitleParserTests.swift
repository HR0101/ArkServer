import Foundation
import XCTest
@testable import MediaServerKit

final class SubtitleParserTests: XCTestCase {
  // MARK: - SRT

  func testParsesBasicSRT() {
    let text = """
    1
    00:00:01,000 --> 00:00:03,500
    こんにちは

    2
    00:01:02,250 --> 00:01:05,000
    二行目の
    字幕です
    """
    let cues = SubtitleParser.parse(text)
    XCTAssertEqual(cues.count, 2)
    XCTAssertEqual(cues[0], SubtitleCue(start: 1, end: 3.5, text: "こんにちは"))
    XCTAssertEqual(cues[1].start, 62.25, accuracy: 0.0001)
    XCTAssertEqual(cues[1].text, "二行目の\n字幕です")
  }

  func testParsesWindowsAndOldMacLineEndings() {
    let crlf = "1\r\n00:00:01,000 --> 00:00:02,000\r\nA\r\n\r\n2\r\n00:00:03,000 --> 00:00:04,000\r\nB\r\n"
    XCTAssertEqual(SubtitleParser.parse(crlf).map(\.text), ["A", "B"])
    let cr = "1\r00:00:01,000 --> 00:00:02,000\rA\r\r2\r00:00:03,000 --> 00:00:04,000\rB\r"
    XCTAssertEqual(SubtitleParser.parse(cr).map(\.text), ["A", "B"])
  }

  func testStripsMarkupAndAssTags() {
    let text = "1\n00:00:01,000 --> 00:00:02,000\n<i>斜体</i> と <font color=\"red\">赤</font> {\\an8}上\n"
    XCTAssertEqual(SubtitleParser.parse(text).first?.text, "斜体 と 赤 上")
  }

  func testKeepsHTMLEntitiesReadable() {
    let text = "1\n00:00:01,000 --> 00:00:02,000\nTom &amp; Jerry &lt;3\n"
    XCTAssertEqual(SubtitleParser.parse(text).first?.text, "Tom & Jerry <3")
  }

  // MARK: - WebVTT

  func testParsesWebVTTWithHeaderNotesAndSettings() {
    let text = """
    WEBVTT - 見出し

    NOTE これは注釈
    複数行でもよい

    STYLE
    ::cue { color: red }

    intro
    00:01.000 --> 00:02.500 align:start position:10%
    最初

    01:00:00.000 --> 01:00:01.000
    一時間後
    """
    let cues = SubtitleParser.parse(text)
    XCTAssertEqual(cues.map(\.text), ["最初", "一時間後"])
    XCTAssertEqual(cues[0].start, 1, accuracy: 0.0001)
    XCTAssertEqual(cues[0].end, 2.5, accuracy: 0.0001)
    XCTAssertEqual(cues[1].start, 3_600, accuracy: 0.0001)
  }

  func testIgnoresInlineTimestampsInsideWebVTTText() {
    let text = "WEBVTT\n\n00:00.000 --> 00:05.000\nはい<00:02.000>いいえ\n"
    XCTAssertEqual(SubtitleParser.parse(text).first?.text, "はいいいえ")
  }

  // MARK: - 壊れた入力

  func testSkipsBrokenBlocksButKeepsTheRest() {
    let text = """
    1
    00:00:01,000 --> 00:00:02,000
    良い

    2
    ここにタイムコードが無い

    3
    99:99:99,999 --> 00:00:05,000
    壊れた時刻

    4
    00:00:06,000 --> 00:00:05,000
    終了が開始より前

    5
    00:00:07,000 --> 00:00:08,000
    これも良い
    """
    XCTAssertEqual(SubtitleParser.parse(text).map(\.text), ["良い", "これも良い"])
  }

  func testEmptyAndGarbageInputsReturnNothing() {
    XCTAssertEqual(SubtitleParser.parse(""), [])
    XCTAssertEqual(SubtitleParser.parse("\n\n\n"), [])
    XCTAssertEqual(SubtitleParser.parse("hello world"), [])
    XCTAssertEqual(SubtitleParser.parse("1\n00:00:01,000 --> \n本文\n"), [])
    XCTAssertEqual(SubtitleParser.parse("1\n00:00:01,000 --> 00:00:02,000\n\n"), [])
  }

  func testRejectsOverflowingTimestamps() {
    XCTAssertNil(SubtitleParser.parseTimestamp("99999999999999999999:00:00.000"))
    XCTAssertNil(SubtitleParser.parseTimestamp("00:00:00.1234567890"))
    XCTAssertNil(SubtitleParser.parseTimestamp("00:00:-1.000"))
    XCTAssertNil(SubtitleParser.parseTimestamp("00"))
    // ミリ秒を省いた時刻も，読める範囲で受け入れる。
    XCTAssertEqual(SubtitleParser.parseTimestamp("00:00:07"), 7)
    XCTAssertNotNil(SubtitleParser.parseTimestamp("00:01.5"))
  }

  func testLimitsCueCountAndTextLength() {
    var text = ""
    for index in 0..<(SubtitleParser.maxCueCount + 50) {
      text += "\(index)\n00:00:00,\(String(format: "%03d", index % 1000)) --> 99:00:00,000\nx\n\n"
    }
    XCTAssertEqual(SubtitleParser.parse(text).count, SubtitleParser.maxCueCount)

    let long = String(repeating: "あ", count: SubtitleParser.maxTextLength + 500)
    let cue = SubtitleParser.parse("1\n00:00:01,000 --> 00:00:02,000\n\(long)\n").first
    XCTAssertEqual(cue?.text.count, SubtitleParser.maxTextLength)
  }

  func testUnclosedMarkupDoesNotDropTheWholeLine() {
    let text = "1\n00:00:01,000 --> 00:00:02,000\n前 <i 後\n"
    XCTAssertEqual(SubtitleParser.parse(text).first?.text, "前")
  }

  // MARK: - 並び

  func testSortsByStartTimeAndKeepsEqualStartsInOriginalOrder() {
    let text = """
    1
    00:00:05,000 --> 00:00:06,000
    後

    2
    00:00:01,000 --> 00:00:02,000
    先

    3
    00:00:01,000 --> 00:00:03,000
    同時
    """
    XCTAssertEqual(SubtitleParser.parse(text).map(\.text), ["先", "同時", "後"])
  }

  // MARK: - 表示中の字幕を探す

  func testActiveCuesAtATime() {
    let cues = [
      SubtitleCue(start: 1, end: 3, text: "A"),
      SubtitleCue(start: 2, end: 4, text: "B"),
      SubtitleCue(start: 10, end: 12, text: "C")
    ]
    XCTAssertEqual(SubtitleParser.activeCues(at: 0.5, in: cues), [])
    XCTAssertEqual(SubtitleParser.activeCues(at: 1, in: cues).map(\.text), ["A"])
    // 重なっているときは，開始が遅い順にすべて。
    XCTAssertEqual(SubtitleParser.activeCues(at: 2.5, in: cues).map(\.text), ["B", "A"])
    // 終了の瞬間は含めない。
    XCTAssertEqual(SubtitleParser.activeCues(at: 3, in: cues).map(\.text), ["B"])
    XCTAssertEqual(SubtitleParser.activeCues(at: 5, in: cues), [])
    XCTAssertEqual(SubtitleParser.activeCues(at: 11, in: cues).map(\.text), ["C"])
    XCTAssertEqual(SubtitleParser.activeCues(at: 100, in: cues), [])
    XCTAssertEqual(SubtitleParser.activeCues(at: -1, in: cues), [])
    XCTAssertEqual(SubtitleParser.activeCues(at: 1, in: []), [])
  }

  // MARK: - 文字コード

  func testDecodesBOMsAndFallbacks() throws {
    let utf8 = Data([0xEF, 0xBB, 0xBF]) + Data("字幕".utf8)
    XCTAssertEqual(SubtitleParser.decode(utf8), "字幕")
    XCTAssertEqual(SubtitleParser.decode(Data("字幕".utf8)), "字幕")
    let utf16 = try XCTUnwrap("字幕".data(using: .utf16))
    XCTAssertEqual(SubtitleParser.decode(utf16), "字幕")
    let sjis = try XCTUnwrap("字幕".data(using: .shiftJIS))
    XCTAssertEqual(SubtitleParser.decode(sjis), "字幕")
  }

  func testRefusesOversizedFiles() {
    XCTAssertNil(SubtitleParser.decode(Data(count: SubtitleParser.maxByteCount + 1)))
  }

  // MARK: - WebVTT への変換

  func testConvertsToWebVTTAndEscapesText() {
    let cues = [
      SubtitleCue(start: 1, end: 3.5, text: "A & B <i>"),
      SubtitleCue(start: 3_661.007, end: 3_662, text: "二行\n目")
    ]
    let vtt = SubtitleParser.webVTT(from: cues)
    XCTAssertTrue(vtt.hasPrefix("WEBVTT\n\n"))
    XCTAssertTrue(vtt.contains("00:00:01.000 --> 00:00:03.500\nA &amp; B &lt;i&gt;\n\n"))
    XCTAssertTrue(vtt.contains("01:01:01.007 --> 01:01:02.000\n二行\n目\n\n"))
  }

  func testWebVTTRoundTripsThroughTheParser() {
    let cues = [SubtitleCue(start: 1.25, end: 2.5, text: "往復"), SubtitleCue(start: 4, end: 5, text: "確認")]
    XCTAssertEqual(SubtitleParser.parse(SubtitleParser.webVTT(from: cues)), cues)
  }

  func testEmptyCuesGiveAValidEmptyWebVTT() {
    XCTAssertEqual(SubtitleParser.webVTT(from: []), "WEBVTT\n\n")
  }

  // MARK: - 隣の字幕ファイルの探し方

  func testLocatorFindsSiblingSubtitles() {
    let files = ["movie.mp4", "movie.srt", "movie.ja.srt", "movie.en.vtt", "movie.fr.srt", "other.srt", "movie.backup.old.srt", "movie.txt"]
    XCTAssertEqual(
      SubtitleLocator.candidates(forVideoFileName: "movie.mp4", in: files),
      ["movie.srt", "movie.ja.srt", "movie.en.vtt", "movie.fr.srt"]
    )
  }

  func testLocatorIsCaseInsensitiveAndIgnoresUnrelatedFiles() {
    XCTAssertEqual(
      SubtitleLocator.candidates(forVideoFileName: "Movie.MP4", in: ["MOVIE.SRT", "movie2.srt", "mov.srt"]),
      ["MOVIE.SRT"]
    )
    XCTAssertEqual(SubtitleLocator.candidates(forVideoFileName: "", in: ["a.srt"]), [])
    XCTAssertEqual(SubtitleLocator.candidates(forVideoFileName: "movie.mp4", in: []), [])
  }

  func testLocatorPrefersJapaneseOverEnglishOverOthers() {
    let files = ["m.zh-TW.srt", "m.en.srt", "m.jpn.srt"]
    XCTAssertEqual(SubtitleLocator.candidates(forVideoFileName: "m.mp4", in: files), ["m.jpn.srt", "m.en.srt", "m.zh-TW.srt"])
  }
}
