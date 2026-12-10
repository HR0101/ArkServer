import Foundation
import MediaServerKit
import Testing
@testable import ArkServer

/// `GET /video/:id/subtitle` の共通処理（#123 ブラウザ側）。ディスクへ触れる部分は差し替えて確かめる。
struct SubtitleAPITests {
  private let directory = URL(fileURLWithPath: "/library/movies")

  private func item(
    name: String = "movie.mp4",
    external: Bool = true,
    mediaType: MediaType = .video
  ) -> VideoItem {
    VideoItem(
      id: UUID(), originalFilename: name, internalFilename: external ? "" : "managed.mp4", duration: 60,
      importDate: Date(timeIntervalSince1970: 1_700_000_000), creationDate: nil, fileHash: "",
      mediaType: mediaType,
      externalFilePath: external ? "/library/movies/\(name)" : nil
    )
  }

  private let srt = "1\n00:00:01,000 --> 00:00:03,000\n字幕です\n"

  /// 一覧と中身を，辞書から答える偽のディスク。読んだファイルの名前を `reads` に残す。
  private func respond(
    to item: VideoItem?,
    files: [String: Data],
    listing: [String]? = nil
  ) -> (response: APIResponse, reads: [String]) {
    let reads = LockedBox<[String]>([])
    let response = MediaAPI.subtitleResponse(
      item: item,
      // URL の比較は，末尾のスラッシュの有無で食い違うので，パスで比べる。
      listDirectory: { [directory] url in url.path == directory.path ? (listing ?? Array(files.keys)) : nil },
      readFile: { url in
        reads.value.append(url.lastPathComponent)
        return files[url.lastPathComponent]
      }
    )
    return (response, reads.value)
  }

  private func vtt(_ response: APIResponse) -> String? {
    if case .webVTT(let text) = response { return text }
    return nil
  }

  private func isNotFound(_ response: APIResponse) -> Bool {
    if case .notFound = response { return true }
    return false
  }

  // MARK: - 返す

  @Test func servesTheSiblingSubtitleAsWebVTT() throws {
    let result = respond(to: item(), files: ["movie.srt": Data(srt.utf8), "movie.mp4": Data("x".utf8)])
    let text = try #require(vtt(result.response))
    #expect(text.hasPrefix("WEBVTT\n\n"))
    #expect(text.contains("00:00:01.000 --> 00:00:03.000\n字幕です\n"))
  }

  @Test func prefersNoLanguageThenJapaneseThenEnglish() throws {
    let files = [
      "movie.en.srt": Data("1\n00:00:01,000 --> 00:00:02,000\nEnglish\n".utf8),
      "movie.ja.srt": Data("1\n00:00:01,000 --> 00:00:02,000\n日本語\n".utf8)
    ]
    #expect(vtt(respond(to: item(), files: files).response)?.contains("日本語") == true)
    let withPlain = files.merging(["movie.srt": Data("1\n00:00:01,000 --> 00:00:02,000\n既定\n".utf8)]) { $1 }
    #expect(vtt(respond(to: item(), files: withPlain).response)?.contains("既定") == true)
  }

  @Test func readsWebVTTAndShiftJISFiles() throws {
    let sjis = try #require("1\n00:00:01,000 --> 00:00:02,000\nシフトJIS\n".data(using: .shiftJIS))
    #expect(vtt(respond(to: item(), files: ["movie.srt": sjis]).response)?.contains("シフトJIS") == true)
    let vttFile = Data("WEBVTT\n\n00:01.000 --> 00:02.000\nそのまま\n".utf8)
    #expect(vtt(respond(to: item(), files: ["movie.vtt": vttFile]).response)?.contains("そのまま") == true)
  }

  @Test func skipsABrokenCandidateAndUsesTheNextOne() throws {
    let files = ["movie.srt": Data("これは字幕ではない".utf8), "movie.ja.srt": Data(srt.utf8)]
    #expect(vtt(respond(to: item(), files: files).response)?.contains("字幕です") == true)
  }

  // MARK: - 返さない（404）

  @Test func answers404WhenThereIsNothingToServe() {
    #expect(isNotFound(respond(to: nil, files: [:]).response), "動画が無い")
    #expect(isNotFound(respond(to: item(), files: [:]).response), "隣に字幕が無い")
    #expect(isNotFound(respond(to: item(), files: ["other.srt": Data(srt.utf8)]).response), "別の動画の字幕")
    #expect(isNotFound(respond(to: item(external: false), files: ["movie.srt": Data(srt.utf8)]).response), "コピーした動画（元のフォルダ不明）")
    #expect(isNotFound(respond(to: item(mediaType: .photo), files: ["movie.srt": Data(srt.utf8)]).response), "写真")
    #expect(isNotFound(respond(to: item(), files: ["movie.srt": Data("".utf8)]).response), "空の字幕")
    #expect(isNotFound(respond(to: item(), files: ["movie.srt": Data("壊れ".utf8)]).response), "字幕が 1 件も読めない")
  }

  @Test func answers404WhenTheFolderCannotBeListedOrTheFileCannotBeRead() {
    let unlistable = MediaAPI.subtitleResponse(item: item(), listDirectory: { _ in nil }, readFile: { _ in Data(self.srt.utf8) })
    #expect(isNotFound(unlistable))
    let unreadable = MediaAPI.subtitleResponse(item: item(), listDirectory: { _ in ["movie.srt"] }, readFile: { _ in nil })
    #expect(isNotFound(unreadable))
  }

  @Test func oversizedFilesAreNotLoaded() {
    let huge = Data(count: SubtitleParser.maxByteCount + 1)
    #expect(isNotFound(respond(to: item(), files: ["movie.srt": huge]).response))
  }

  // MARK: - 読むファイルの範囲

  @Test func neverReadsAnythingOutsideTheVideosOwnSubtitleFiles() {
    // 一覧に，動画の字幕に見えない名前（パスをたどる文字を含むもの）が混ざっていても，読まない。
    let listing = ["movie.srt", "movie../../etc/passwd.srt", "movie.txt", "movie.backup.old.srt", "other.srt", "movie.mp4"]
    let result = respond(to: item(), files: ["movie.srt": Data(srt.utf8)], listing: listing)
    #expect(vtt(result.response) != nil)
    #expect(result.reads == ["movie.srt"])
  }

  @Test func theLocationComesFromTheLibraryNotFromTheRequest() {
    // 動画の場所は，ライブラリの記録から決まる。別のフォルダの同名ファイルは，対象外。
    let reads = LockedBox<[String]>([])
    let response = MediaAPI.subtitleResponse(
      item: item(),
      listDirectory: { url in url.path == "/library/movies" ? ["movie.srt"] : nil },
      readFile: { url in
        reads.value.append(url.path)
        return Data(self.srt.utf8)
      }
    )
    #expect(vtt(response) != nil)
    #expect(reads.value == ["/library/movies/movie.srt"])
  }
}
