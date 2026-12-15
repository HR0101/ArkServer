import Foundation
import MediaServerKit
import Observation
import Testing
@testable import ArkServer

/// 外部字幕ファイルの検出・読み込み・選択の記憶（#123）。
@Suite(.serialized)
struct ExternalSubtitleControllerTests {
  // MARK: - 補助

  private func makeDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ExternalSubtitleTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private func makeDefaults() throws -> UserDefaults {
    let suite = "external-subtitle-tests-\(UUID().uuidString)"
    return try #require(UserDefaults(suiteName: suite))
  }

  @MainActor
  private func makeVideo() -> VideoItem {
    VideoItem(
      id: UUID(), originalFilename: "movie.mp4", internalFilename: "", duration: 60,
      importDate: Date(timeIntervalSince1970: 1_700_000_000), creationDate: nil, fileHash: ""
    )
  }

  private let sampleSRT = """
  1
  00:00:01,000 --> 00:00:03,000
  こんにちは

  2
  00:00:05,000 --> 00:00:06,000
  さようなら
  """

  private func write(_ text: String, to url: URL) throws {
    try Data(text.utf8).write(to: url)
  }

  /// 準備（隣のファイル探しと読み込み）の完了を待つ。
  @MainActor
  private func settle(_ controller: ExternalSubtitleController, until condition: @MainActor () -> Bool) async {
    let deadline = Date().addingTimeInterval(3)
    while !condition() && Date() < deadline {
      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  // MARK: - 読み込み

  @Test func readsAValidFile() throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let url = directory.appendingPathComponent("a.srt")
    try write(sampleSRT, to: url)

    let cues = try ExternalSubtitleController.readCues(at: url).get()
    #expect(cues.map(\.text) == ["こんにちは", "さようなら"])
  }

  @Test func refusesMissingEmptyAndOversizedFiles() throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }

    let missing = ExternalSubtitleController.readCues(at: directory.appendingPathComponent("nope.srt"))
    #expect(failureMessage(missing)?.contains("開けませんでした") == true)

    let empty = directory.appendingPathComponent("empty.srt")
    try write("", to: empty)
    #expect(failureMessage(ExternalSubtitleController.readCues(at: empty))?.contains("見つかりませんでした") == true)

    let huge = directory.appendingPathComponent("huge.srt")
    try Data(count: SubtitleParser.maxByteCount + 1).write(to: huge)
    #expect(failureMessage(ExternalSubtitleController.readCues(at: huge))?.contains("大きすぎます") == true)
  }

  private func failureMessage(_ result: Result<[SubtitleCue], ExternalSubtitleController.ReadFailure>) -> String? {
    if case .failure(let failure) = result { return failure.message }
    return nil
  }

  // MARK: - 隣のファイルの検出

  @Test func discoversSiblingSubtitlesNextToTheOriginalVideo() throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    for name in ["movie.mp4", "movie.srt", "movie.ja.srt", "movie.en.vtt", "other.srt", "movie.txt"] {
      try write("x", to: directory.appendingPathComponent(name))
    }

    let found = ExternalSubtitleController.discoverSiblings(of: directory.appendingPathComponent("movie.mp4"))
    #expect(found.map(\.lastPathComponent) == ["movie.srt", "movie.ja.srt", "movie.en.vtt"])
    #expect(ExternalSubtitleController.discoverSiblings(of: nil).isEmpty)
    #expect(ExternalSubtitleController.discoverSiblings(of: directory.appendingPathComponent("gone/x.mp4")).isEmpty)
  }

  // MARK: - 準備（自動選択・記憶）

  @Test @MainActor
  func autoSelectsTheFirstSiblingAndShowsTheRightLineAtEachTime() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    try write("x", to: directory.appendingPathComponent("movie.mp4"))
    try write(sampleSRT, to: directory.appendingPathComponent("movie.srt"))
    let controller = ExternalSubtitleController(defaults: try makeDefaults())

    controller.prepare(for: makeVideo(), siblingVideoURL: directory.appendingPathComponent("movie.mp4"))
    await settle(controller) { controller.selected != nil }

    #expect(controller.selected?.displayName == "movie.srt")
    #expect(controller.errorMessage == nil)
    #expect(controller.text(at: 0.5) == nil)
    #expect(controller.text(at: 2) == "こんにちは")
    #expect(controller.text(at: 4) == nil)
    #expect(controller.text(at: 5.5) == "さようなら")
  }

  @Test @MainActor
  func withoutASiblingNothingIsShown() async throws {
    let controller = ExternalSubtitleController(defaults: try makeDefaults())
    controller.prepare(for: makeVideo(), siblingVideoURL: nil)
    try? await Task.sleep(for: .milliseconds(150))   // 短く待って，何も選ばれないことを確かめる
    #expect(controller.files.isEmpty)
    #expect(controller.selected == nil)
    #expect(controller.text(at: 2) == nil)
  }

  @Test @MainActor
  func turningSubtitlesOffIsRememberedPerVideo() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    try write("x", to: directory.appendingPathComponent("movie.mp4"))
    try write(sampleSRT, to: directory.appendingPathComponent("movie.srt"))
    let defaults = try makeDefaults()
    let video = makeVideo()
    let videoURL = directory.appendingPathComponent("movie.mp4")

    let first = ExternalSubtitleController(defaults: defaults)
    first.prepare(for: video, siblingVideoURL: videoURL)
    await settle(first) { first.selected != nil }
    first.select(nil)
    #expect(first.selected == nil)

    // 同じ動画を開き直すと，オフのまま（隣に字幕があっても勝手に出さない）。
    let second = ExternalSubtitleController(defaults: defaults)
    second.prepare(for: video, siblingVideoURL: videoURL)
    await settle(second) { !second.files.isEmpty }
    #expect(second.files.count == 1)
    try await Task.sleep(for: .milliseconds(150))
    #expect(second.selected == nil)

    // 別の動画は，まだ覚えが無いので自動で出す。
    let other = ExternalSubtitleController(defaults: defaults)
    other.prepare(for: makeVideo(), siblingVideoURL: videoURL)
    await settle(other) { other.selected != nil }
    #expect(other.selected != nil)
  }

  @Test @MainActor
  func aSubtitleChosenByHandIsRememberedEvenFromAnotherFolder() async throws {
    let videoDirectory = try makeDirectory()
    let subtitleDirectory = try makeDirectory()
    defer {
      try? FileManager.default.removeItem(at: videoDirectory)
      try? FileManager.default.removeItem(at: subtitleDirectory)
    }
    let remembered = subtitleDirectory.appendingPathComponent("elsewhere.srt")
    try write(sampleSRT, to: remembered)
    let defaults = try makeDefaults()
    let video = makeVideo()

    let first = ExternalSubtitleController(defaults: defaults)
    first.prepare(for: video, siblingVideoURL: nil)
    try? await Task.sleep(for: .milliseconds(150))
    first.select(ExternalSubtitleFile(url: remembered))
    await settle(first) { first.selected != nil }
    #expect(first.selected?.displayName == "elsewhere.srt")

    // 取り込み時にコピーした動画（隣を探せない）でも，覚えた字幕が出る。
    let second = ExternalSubtitleController(defaults: defaults)
    second.prepare(for: video, siblingVideoURL: nil)
    await settle(second) { second.selected != nil }
    #expect(second.selected?.url == remembered)
    #expect(second.text(at: 2) == "こんにちは")
  }

  @Test @MainActor
  func aBrokenFileShowsAMessageAndKeepsPlayingWithoutSubtitles() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    try write("x", to: directory.appendingPathComponent("movie.mp4"))
    try write("これは字幕ではない", to: directory.appendingPathComponent("movie.srt"))
    let controller = ExternalSubtitleController(defaults: try makeDefaults())

    controller.prepare(for: makeVideo(), siblingVideoURL: directory.appendingPathComponent("movie.mp4"))
    await settle(controller) { controller.errorMessage != nil }

    #expect(controller.errorMessage != nil)
    #expect(controller.selected == nil)
    #expect(controller.text(at: 1) == nil)
  }

  @Test @MainActor
  func resetClearsEverything() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    try write("x", to: directory.appendingPathComponent("movie.mp4"))
    try write(sampleSRT, to: directory.appendingPathComponent("movie.srt"))
    let controller = ExternalSubtitleController(defaults: try makeDefaults())
    controller.prepare(for: makeVideo(), siblingVideoURL: directory.appendingPathComponent("movie.mp4"))
    await settle(controller) { controller.selected != nil }

    controller.reset()

    #expect(controller.files.isEmpty)
    #expect(controller.selected == nil)
    #expect(controller.text(at: 2) == nil)
  }

  @Test @MainActor
  func rememberedChoicesAreCappedSoTheDefaultsCannotGrowForever() async throws {
    let defaults = try makeDefaults()
    var stuffed: [String: String] = [:]
    for _ in 0..<ExternalSubtitleController.maxRememberedChoices {
      stuffed[UUID().uuidString] = ""
    }
    defaults.set(stuffed, forKey: ExternalSubtitleController.choicesKey)

    let controller = ExternalSubtitleController(defaults: defaults)
    controller.prepare(for: makeVideo(), siblingVideoURL: nil)
    try? await Task.sleep(for: .milliseconds(150))
    controller.select(nil)

    let stored = defaults.dictionary(forKey: ExternalSubtitleController.choicesKey) as? [String: String]
    #expect((stored?.count ?? 0) <= 1)
  }

  // MARK: - 画面への通知（#109: @Observable）

  /// onChange が呼ばれたかどうかを，Sendable な形で持つ箱。
  private final class ChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var changed = false

    var isChanged: Bool {
      lock.lock()
      defer { lock.unlock() }
      return changed
    }

    func markChanged() {
      lock.lock()
      changed = true
      lock.unlock()
    }
  }

  /// 以前は再生のモデルが字幕の変更を送り直していた。@Observable では，画面が読んだ項目が直接追跡される。
  @Test @MainActor
  func loadingSiblingSubtitlesNotifiesTheMenuAndTheOverlay() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    try write(sampleSRT, to: directory.appendingPathComponent("movie.srt"))
    let controller = ExternalSubtitleController(defaults: try makeDefaults())

    // 再生設定メニューと同じ読み方（候補の一覧と，選んでいるもの）。
    let menu = ChangeFlag()
    withObservationTracking {
      _ = controller.files
      _ = controller.selected
    } onChange: {
      menu.markChanged()
    }
    // 字幕の重ね表示と同じ読み方（その時刻の 1 行）。
    let overlay = ChangeFlag()
    withObservationTracking {
      _ = controller.text(at: 2)
    } onChange: {
      overlay.markChanged()
    }

    controller.prepare(for: makeVideo(), siblingVideoURL: directory.appendingPathComponent("movie.mp4"))
    await settle(controller) { controller.text(at: 2) != nil }

    #expect(controller.text(at: 2) == "こんにちは")
    #expect(menu.isChanged)
    #expect(overlay.isChanged)
  }

  @Test @MainActor
  func turningSubtitlesOffNotifiesTheOverlay() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    try write(sampleSRT, to: directory.appendingPathComponent("movie.srt"))
    let controller = ExternalSubtitleController(defaults: try makeDefaults())
    controller.prepare(for: makeVideo(), siblingVideoURL: directory.appendingPathComponent("movie.mp4"))
    await settle(controller) { controller.text(at: 2) != nil }

    let overlay = ChangeFlag()
    withObservationTracking {
      _ = controller.text(at: 2)
    } onChange: {
      overlay.markChanged()
    }
    controller.select(nil)

    #expect(overlay.isChanged)
    #expect(controller.text(at: 2) == nil)
  }

  @Test @MainActor
  func aReadErrorNotifiesTheMenu() async throws {
    let directory = try makeDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    try write("これは字幕ではありません", to: directory.appendingPathComponent("movie.srt"))
    let controller = ExternalSubtitleController(defaults: try makeDefaults())

    let menu = ChangeFlag()
    withObservationTracking {
      _ = controller.errorMessage
    } onChange: {
      menu.markChanged()
    }
    controller.prepare(for: makeVideo(), siblingVideoURL: directory.appendingPathComponent("movie.mp4"))
    await settle(controller) { controller.errorMessage != nil }

    #expect(controller.errorMessage != nil)
    #expect(menu.isChanged)
  }
}
