import AVFoundation
import Foundation
import Testing
@testable import ArkServer

/// 差分切り替え再生のリモコン（`RemoteVariantSession`）と，`/remote/variant` 系の検査．
@MainActor
@Suite(.serialized)
struct RemoteVariantSessionTests {
  private struct Fixture {
    let root: URL
    let library: LibraryViewModel
    let videos: [VideoItem]
    let coordinator: PlaybackCoordinator
    let session: RemoteVariantSession
    let viewModel: VariantSwitchPlayerViewModel
  }

  private static let settingKeys = [
    VariantSwitchSettings.minIntervalKey,
    VariantSwitchSettings.maxIntervalKey,
    VariantSwitchSettings.autoSwitchKey,
    VariantSwitchSettings.avoidRepeatKey,
    VariantSwitchSettings.quantizeManualSwitchesKey,
  ]

  /// 利用者の設定を書き換えないよう，終わったら元へ戻す．プレイヤーは作らない（`start()` を呼ばない）．
  private func withFixture(count: Int = 3, _ body: (Fixture) async throws -> Void) async throws {
    let defaults = UserDefaults.standard
    let saved = Self.settingKeys.map { ($0, defaults.object(forKey: $0)) }
    defer {
      for (key, value) in saved {
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
      }
    }
    defaults.set(false, forKey: VariantSwitchSettings.autoSwitchKey)
    defaults.set(false, forKey: VariantSwitchSettings.quantizeManualSwitchesKey)

    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("RemoteVariantSessionTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let library = LibraryViewModel(storageEnvironment: LibraryStorageEnvironment(
      moviesDirectory: { root.appendingPathComponent("Movies", isDirectory: true) },
      downloadsDirectory: { root.appendingPathComponent("Downloads", isDirectory: true) },
      createDirectory: { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) }
    ))
    var videos: [VideoItem] = []
    for index in 0..<count {
      let url = root.appendingPathComponent("v-\(index).wav")
      let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1))
      let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8_000))
      buffer.frameLength = 8_000
      try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
      videos.append(Self.video(name: "v-\(index).mp4", path: url.path))
    }
    let coordinator = PlaybackCoordinator()
    let fixture = Fixture(
      root: root,
      library: library,
      videos: videos,
      coordinator: coordinator,
      session: RemoteVariantSession(playbackCoordinator: coordinator),
      viewModel: VariantSwitchPlayerViewModel(videos: videos, dataManager: library)
    )
    defer { fixture.viewModel.cleanup() }
    try await body(fixture)
  }

  private static func video(name: String, path: String = "/nonexistent", isInTrash: Bool = false) -> VideoItem {
    VideoItem(
      id: UUID(), originalFilename: name, internalFilename: "", duration: 1,
      importDate: Date(timeIntervalSince1970: 1_700_000_000), creationDate: nil, fileHash: name,
      externalFilePath: path, isInTrash: isInTrash
    )
  }

  private func command(_ action: RemoteVariantAction, _ value: Double? = nil) -> RemoteVariantCommandRequest {
    RemoteVariantCommandRequest(action: action, value: value)
  }

  @Test("つなぐ前と外したあとは，再生していない状態を返し，操作を受け付けない")
  func idleWhenDetached() async throws {
    try await withFixture { fixture in
      #expect(fixture.session.snapshot.value == .idle)
      #expect(!fixture.session.perform(command(.nextVariant)))

      fixture.session.attach(fixture.viewModel)
      #expect(fixture.session.snapshot.value.isAvailable)
      #expect(fixture.session.snapshot.value.variants.map(\.title) == ["v-0", "v-1", "v-2"])

      fixture.session.detach(fixture.viewModel)
      #expect(fixture.session.snapshot.value == .idle)
    }
  }

  @Test("差分の切り替え・設定・音量の操作が，プレイヤーと状態に反映される")
  func commandsAreApplied() async throws {
    try await withFixture { fixture in
      let session = fixture.session
      session.attach(fixture.viewModel)

      #expect(session.perform(command(.showVariant, 2)))
      #expect(session.snapshot.value.activeIndex == 2)
      #expect(session.perform(command(.nextVariant)))
      #expect(session.snapshot.value.activeIndex == 0, "最後の次は先頭へ戻る")
      #expect(session.perform(command(.previousVariant)))
      #expect(session.snapshot.value.activeIndex == 2)

      #expect(session.perform(command(.setAutoSwitching, 1)))
      #expect(session.snapshot.value.isAutoSwitching)
      #expect(session.perform(command(.setMinInterval, 5)))
      #expect(session.perform(command(.setMaxInterval, 8)))
      #expect(session.snapshot.value.minInterval == 5 && session.snapshot.value.maxInterval == 8)
      #expect(session.perform(command(.setAvoidsImmediateRepeat, 0)))
      #expect(!session.snapshot.value.avoidsImmediateRepeat)
      #expect(session.perform(command(.setVolume, 9)))
      #expect(session.snapshot.value.volume == 1, "音量は 0〜1 に収める")
      #expect(session.perform(command(.toggleMute)))
      #expect(session.snapshot.value.isMuted)
    }
  }

  @Test("値が無い・範囲外・大きすぎる操作は，落ちずに断る")
  func invalidValuesAreRejected() async throws {
    try await withFixture { fixture in
      fixture.session.attach(fixture.viewModel)
      for value in [nil, -1, 3, 0.5, 1e300, .infinity, .nan] as [Double?] {
        #expect(!fixture.session.perform(command(.showVariant, value)), "\(String(describing: value))")
      }
      #expect(!fixture.session.perform(command(.seekTo)))
      #expect(!fixture.session.perform(command(.setVolume, .infinity)))
      #expect(fixture.session.snapshot.value.activeIndex == 0)
    }
  }

  @Test("Mac 側で切り替えても，リモコンの状態が追従する")
  func followsChangesOnTheMac() async throws {
    try await withFixture { fixture in
      fixture.session.attach(fixture.viewModel)
      fixture.viewModel.showVariant(at: 1)
      let deadline = ContinuousClock.now + .seconds(5)
      while fixture.session.snapshot.value.activeIndex != 1, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(10))
      }
      #expect(fixture.session.snapshot.value.activeIndex == 1)
    }
  }

  @Test("別の組へ替わったあとに前の画面が閉じても，新しい画面とのつながりは切れない")
  func lateDetachKeepsTheNewPlayer() async throws {
    try await withFixture { fixture in
      let next = VariantSwitchPlayerViewModel(videos: Array(fixture.videos.prefix(2)), dataManager: fixture.library)
      defer { next.cleanup() }
      fixture.session.attach(fixture.viewModel)
      fixture.session.attach(next)
      fixture.session.detach(fixture.viewModel)
      #expect(fixture.session.snapshot.value.variants.count == 2)
    }
  }

  @Test("開く・閉じるが，Mac の再生画面に伝わる")
  func openAndCloseReachTheCoordinator() async throws {
    try await withFixture { fixture in
      let session = fixture.session
      session.open(videos: fixture.videos)
      guard case .variantSwitch(let videos, _) = fixture.coordinator.mode else {
        Issue.record("差分切り替え再生になっていない")
        return
      }
      #expect(videos.map(\.id) == fixture.videos.map(\.id))
      session.attach(fixture.viewModel)
      #expect(session.perform(command(.close)))
      #expect(fixture.coordinator.mode == nil)
    }
  }

  // MARK: - 要求の検査

  @Test("開く要求は順番を保ち，重複・ゴミ箱・知らない ID を除き，2 本未満は断る")
  func openRequestIsValidated() throws {
    let first = Self.video(name: "a")
    let second = Self.video(name: "b")
    let trashed = Self.video(name: "t", isInTrash: true)
    let library = LibrarySnapshotData(videos: [first, second, trashed], albums: [])
    func prepare(_ ids: [String]) throws -> APIStep<[VideoItem]> {
      RemoteVariantAPI.prepareOpen(
        body: try JSONEncoder().encode(RemoteVariantOpenRequest(videoIDs: ids)), snapshot: library
      )
    }

    let ids = [second, trashed, first, second].map(\.id.uuidString) + [UUID().uuidString, "broken"]
    guard case .run(let videos) = try prepare(ids) else {
      Issue.record("開けるはずの要求が断られた")
      return
    }
    #expect(videos.map(\.id) == [second.id, first.id])

    if case .run = try prepare([first, first, trashed].map(\.id.uuidString)) {
      Issue.record("実質 1 本しかない要求は断る")
    }
    if case .run = RemoteVariantAPI.prepareOpen(body: Data("x".utf8), snapshot: library) {
      Issue.record("壊れた本文は断る")
    }
  }
}
