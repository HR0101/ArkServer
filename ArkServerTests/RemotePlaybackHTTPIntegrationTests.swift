import AVFoundation
import Darwin
import Foundation
import MediaServerKit
import XCTest
@testable import ArkServer

/// Mac リモコンの HTTP API（Hummingbird）と実 `RemotePlaybackSession`・`PlaybackCoordinator`・`VideoPlayerViewModel`
/// を接続した結合テスト（#17）。
final class RemotePlaybackHTTPIntegrationTests: XCTestCase {
  private static let secretPIN = "654321"
  private static let pinHeader = ["X-Auth-PIN": secretPIN]

  private var tempRoot: URL!
  private var savedDefaults: [String: Any?] = [:]
  private var engine: HummingbirdServerEngine!
  private var port = 0
  private var activePlayerVM: VideoPlayerViewModel?
  private var accessLogs = LockedBox<[AccessLogRecord]>([])

  @MainActor
  private func makeHostAndSeed() throws -> (
    library: LibraryViewModel,
    coordinator: PlaybackCoordinator,
    remoteSession: RemotePlaybackSession,
    videos: [VideoItem],
    album: Album
  ) {
    let keys = [
      VideoPlayerViewModel.volumeDefaultsKey,
      VideoPlayerViewModel.mutedDefaultsKey,
      VideoPlayerViewModel.fillsScreenDefaultsKey,
      "playback.repeatMode",
      "playback.autoPlayNext",
      "playback.rate",
      "playback.isShuffleEnabled"
    ]
    let defaults = UserDefaults.standard
    for key in keys { savedDefaults[key] = defaults.object(forKey: key) }

    tempRoot = FileManager.default.temporaryDirectory
      .appendingPathComponent("RemotePlaybackHTTPTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)

    let library = LibraryViewModel(storageEnvironment: LibraryStorageEnvironment(
      moviesDirectory: { self.tempRoot.appendingPathComponent("Movies", isDirectory: true) },
      downloadsDirectory: { self.tempRoot.appendingPathComponent("Downloads", isDirectory: true) },
      createDirectory: { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) }
    ))

    var createdVideos: [VideoItem] = []
    for index in 1...2 {
      let wavURL = tempRoot.appendingPathComponent("remote-\(index).wav")
      try Self.writeSilentWav(at: wavURL, duration: 8.0)
      createdVideos.append(VideoItem(
        id: UUID(),
        originalFilename: "remote-\(index).mp4",
        internalFilename: "",
        duration: 8.0,
        importDate: Date(timeIntervalSince1970: Double(index * 50)),
        creationDate: nil,
        fileHash: "h\(index)",
        externalFilePath: wavURL.path
      ))
    }
    let trashedURL = tempRoot.appendingPathComponent("trashed.wav")
    try Self.writeSilentWav(at: trashedURL, duration: 4.0)
    let trashed = VideoItem(
      id: UUID(),
      originalFilename: "trashed.mp4",
      internalFilename: "",
      duration: 4.0,
      importDate: Date(),
      creationDate: nil,
      fileHash: "ht",
      externalFilePath: trashedURL.path,
      isInTrash: true
    )

    let allAlbum = Album(
      id: UUID(),
      name: LibraryViewModel.allVideosAlbumName,
      videoIDs: createdVideos.map(\.id) + [trashed.id],
      type: .video
    )
    let customAlbum = Album(
      id: UUID(),
      name: "RemoteTest",
      videoIDs: createdVideos.map(\.id),
      type: .video
    )
    library.videos = createdVideos + [trashed]
    library.albums = [allAlbum, customAlbum]

    let watchState = WatchStateStore(store: WebSyncStore(rootURL: tempRoot, persistenceEnabled: false))
    let settings = PlaybackSettings()
    settings.repeatMode = .off
    settings.autoPlayNext = false
    settings.isShuffleEnabled = false
    settings.rate = 1.0

    let coordinator = PlaybackCoordinator()
    let remote = RemotePlaybackSession(playbackCoordinator: coordinator)
    return (library, coordinator, remote, createdVideos, customAlbum)
  }

  override func tearDown() async throws {
    await MainActor.run {
      activePlayerVM?.cleanup()
      activePlayerVM = nil
    }
    if let engine {
      await engine.stop()
      self.engine = nil
    }
    await MainActor.run {
      let defaults = UserDefaults.standard
      for (key, value) in savedDefaults {
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
      }
      savedDefaults.removeAll()
    }
    if let root = self.tempRoot {
      try? FileManager.default.removeItem(at: root)
      self.tempRoot = nil
    }
    try await super.tearDown()
  }

  func testUnauthorizedRequestsReturn401WithoutLeakingPIN() async throws {
    let setup = try await MainActor.run { try makeHostAndSeed() }
    try await startServer(
      library: setup.library,
      coordinator: setup.coordinator,
      remote: setup.remoteSession
    )

    let getNoPIN = try await send(path: "/remote/playback")
    XCTAssertEqual(getNoPIN.status, 401)

    let openWrongPIN = try await send(
      method: "POST",
      path: "/remote/playback/open?pin=000000",
      headers: ["X-Auth-PIN": "000000"],
      body: #"{"videoID":"\#(setup.videos[0].id.uuidString)"}"#
    )
    XCTAssertEqual(openWrongPIN.status, 401)
    XCTAssertFalse(openWrongPIN.body.contains(Self.secretPIN))

    let cmdNoPIN = try await send(
      method: "POST",
      path: "/remote/playback/command",
      body: #"{"action":"play"}"#
    )
    XCTAssertEqual(cmdNoPIN.status, 401)
    XCTAssertFalse(cmdNoPIN.body.contains(Self.secretPIN))

    // ?pin= に PIN を載せて叩いてもアクセスログに PIN を残さない。
    let getQueryPIN = try await send(path: "/remote/playback?pin=\(Self.secretPIN)")
    XCTAssertEqual(getQueryPIN.status, 401)

    for record in accessLogs.value {
      let formatted = AccessLogFormatter.line(for: record)
      XCTAssertFalse(formatted.contains(Self.secretPIN))
      XCTAssertFalse(record.target.contains("pin="))
    }
  }

  func testRemotePlaybackValidationAndFullTransitionFlow() async throws {
    let setup = try await MainActor.run { try makeHostAndSeed() }
    try await startServer(
      library: setup.library,
      coordinator: setup.coordinator,
      remote: setup.remoteSession
    )

    // 1. 初期状態は idle (isAvailable == false)
    let initialReply = try await send(path: "/remote/playback", headers: Self.pinHeader)
    XCTAssertEqual(initialReply.status, 200)
    let initialState = try JSONDecoder().decode(RemotePlaybackSnapshot.self, from: Data(initialReply.body.utf8))
    XCTAssertFalse(initialState.isAvailable)

    // 2. プレイヤー起動前のコマンドは 409
    let idleCmd = try await send(
      method: "POST",
      path: "/remote/playback/command",
      headers: Self.pinHeader,
      body: #"{"action":"play"}"#
    )
    XCTAssertEqual(idleCmd.status, 409)

    // 3. 不正 JSON・不正 UUID・存在しない動画・ゴミ箱動画は 400 / 404
    let invalidJSONOpen = try await send(
      method: "POST",
      path: "/remote/playback/open",
      headers: Self.pinHeader,
      body: "{bad"
    )
    XCTAssertEqual(invalidJSONOpen.status, 400)

    let invalidUUIDOpen = try await send(
      method: "POST",
      path: "/remote/playback/open",
      headers: Self.pinHeader,
      body: #"{"videoID":"not-a-uuid"}"#
    )
    XCTAssertEqual(invalidUUIDOpen.status, 400)

    let missingVideoOpen = try await send(
      method: "POST",
      path: "/remote/playback/open",
      headers: Self.pinHeader,
      body: #"{"videoID":"\#(UUID().uuidString)"}"#
    )
    XCTAssertEqual(missingVideoOpen.status, 404)

    let invalidCmd = try await send(
      method: "POST",
      path: "/remote/playback/command",
      headers: Self.pinHeader,
      body: #"{"action":"unknown"}"#
    )
    XCTAssertEqual(invalidCmd.status, 400)

    // 4. open で PlaybackCoordinator へ渡り、attach 済みの実プレイヤーを通じて操作できる
    let openReply = try await send(
      method: "POST",
      path: "/remote/playback/open",
      headers: Self.pinHeader,
      body: #"{"videoID":"\#(setup.videos[0].id.uuidString)","albumID":"\#(setup.album.id.uuidString)"}"#
    )
    XCTAssertEqual(openReply.status, 200)

    let afterOpenState = try await send(path: "/remote/playback", headers: Self.pinHeader)
    let openedSnapshot = try JSONDecoder().decode(RemotePlaybackSnapshot.self, from: Data(afterOpenState.body.utf8))
    XCTAssertTrue(openedSnapshot.isAvailable)
    XCTAssertEqual(openedSnapshot.videoID, setup.videos[0].id.uuidString)
    XCTAssertFalse(openedSnapshot.canPlayPrevious)
    XCTAssertTrue(openedSnapshot.canPlayNext)

    // 5. 先頭で previous は 409
    let prevBoundary = try await send(
      method: "POST",
      path: "/remote/playback/command",
      headers: Self.pinHeader,
      body: #"{"action":"previous"}"#
    )
    XCTAssertEqual(prevBoundary.status, 409)

    // 6. pause / play / seekTo / setVolume / toggleMute / next / close が実機どおり遷移する
    for commandBody in [
      #"{"action":"pause"}"#,
      #"{"action":"play"}"#,
      #"{"action":"seekTo","value":2.5}"#,
      #"{"action":"setVolume","value":0.4}"#,
      #"{"action":"toggleMute"}"#
    ] {
      let reply = try await send(
        method: "POST",
        path: "/remote/playback/command",
        headers: Self.pinHeader,
        body: commandBody
      )
      XCTAssertEqual(reply.status, 200, commandBody)
    }

    let nextReply = try await send(
      method: "POST",
      path: "/remote/playback/command",
      headers: Self.pinHeader,
      body: #"{"action":"next"}"#
    )
    XCTAssertEqual(nextReply.status, 200)
    let nextSnapshot = try JSONDecoder().decode(RemotePlaybackSnapshot.self, from: Data(nextReply.body.utf8))
    XCTAssertEqual(nextSnapshot.videoID, setup.videos[1].id.uuidString)
    XCTAssertTrue(nextSnapshot.canPlayPrevious)
    XCTAssertFalse(nextSnapshot.canPlayNext)

    let nextBoundary = try await send(
      method: "POST",
      path: "/remote/playback/command",
      headers: Self.pinHeader,
      body: #"{"action":"next"}"#
    )
    XCTAssertEqual(nextBoundary.status, 409)

    let closeReply = try await send(
      method: "POST",
      path: "/remote/playback/command",
      headers: Self.pinHeader,
      body: #"{"action":"close"}"#
    )
    XCTAssertEqual(closeReply.status, 200)

    let afterClose = try await send(path: "/remote/playback", headers: Self.pinHeader)
    let closedSnapshot = try JSONDecoder().decode(RemotePlaybackSnapshot.self, from: Data(afterClose.body.utf8))
    XCTAssertFalse(closedSnapshot.isAvailable)
  }

  // MARK: - Helpers

  private func startServer(
    library: LibraryViewModel,
    coordinator: PlaybackCoordinator,
    remote: RemotePlaybackSession
  ) async throws {
    let settings = LockedBox(ServerAuthSettings(
      authEnabled: true,
      pin: Self.secretPIN,
      requirePINForDeletion: true
    ))
    let tempStorage = MediaStorageURLs(
      video: tempRoot.appendingPathComponent("videos"),
      download: tempRoot.appendingPathComponent("downloads"),
      proxy: tempRoot.appendingPathComponent("proxies"),
      thumbnail: tempRoot.appendingPathComponent("thumbnails")
    )
    let (syncStore, watchState, playbackSettings) = await MainActor.run {
      let store = WebSyncStore(rootURL: tempRoot, persistenceEnabled: false)
      let watch = WatchStateStore(store: store)
      let s = PlaybackSettings()
      s.repeatMode = .off
      s.autoPlayNext = false
      s.isShuffleEnabled = false
      s.rate = 1.0
      return (store, watch, s)
    }

    let libServices = HBLibraryServices(
      snapshot: { library.snapshotLibrary.value },
      fileMetadata: { _ in VideoFileMetadata(size: 128, modificationDate: nil, accessDate: nil) },
      storageURLs: { (tempStorage.video, tempStorage.download) },
      variantsResult: { _, _, _ in
        RemoteVariantScanResult(state: RemoteVariantScanResult.readyState, scanned: 0, total: 0, groups: [])
      },
      createAlbum: { _ in },
      renameAlbum: { _ in },
      moveVideos: { _ in },
      restoreFromTrash: { _ in },
      deleteAlbum: { _ in },
      deleteAlbums: { _, _ in },
      moveMediaFilesToSystemTrash: { _ in SystemTrashResult(movedVideoIDs: [], failures: []) },
      removeVideosFromAlbum: { _, _ in },
      deleteVideos: { _ in },
      emptyTrash: {},
      syncStore: syncStore,
      remoteSnapshot: { remote.snapshot.value },
      remoteOpen: { open in
        let vm = await MainActor.run { () -> VideoPlayerViewModel in
          remote.open(playlist: open.playlist, current: open.current)
          self.activePlayerVM?.cleanup()
          let vm = VideoPlayerViewModel(
            videos: open.playlist,
            currentVideo: open.current,
            dataManager: library,
            watchState: watchState,
            settings: playbackSettings, heatmapStore: HoldBoostHeatmapStore(rootURL: FileManager.default.temporaryDirectory, persistenceEnabled: false)
          )
          vm.setupPlayer()
          self.activePlayerVM = vm
          remote.attach(vm)
          return vm
        }
        let deadline = ContinuousClock.now + .seconds(2)
        while ContinuousClock.now < deadline {
          let ready = await MainActor.run { vm.player != nil && vm.duration > 1.5 }
          if ready { break }
          try? await Task.sleep(for: .milliseconds(10))
        }
      },
      remoteCommand: { command in
        await MainActor.run {
          let handled = remote.perform(command)
          if handled, command.action == .close, let vm = self.activePlayerVM {
            remote.detach(vm)
            vm.cleanup()
            self.activePlayerVM = nil
          }
          return handled
        }
      }
    )

    let mediaServices = HBMediaServices(
      storage: { tempStorage },
      maxUploadBytes: { 1_000_000 },
      thumbnailLimiter: InFlightLimiter(limit: 4),
      generateThumbnail: { _, _, _, _, _ in nil },
      noteTimedThumbnailWritten: { _ in },
      placeholderThumbnail: { Data() },
      prepareProxy: { _, _, _ in ProxyPrepareStatus(state: "ready", progress: 0, message: nil) },
      deleteProxies: { _ in },
      importUpload: { _, _, _ in },
      shutdown: {}
    )

    let engine = HummingbirdServerEngine()
    let deps = HBServerDependencies(
      content: HBServerContent(page: "<html></html>", manifest: "{}", pwaIcon: Data()),
      authSettings: settings,
      lockout: PINLockoutTracker(),
      extraAllowedHosts: [],
      status: { HBServerStatus(uptime: 1, maxUploadBytes: 1_000_000) },
      library: libServices,
      media: mediaServices,
      onAccess: { _ in },
      accessLog: { [accessLogs] record in accessLogs.value.append(record) },
      health: { .healthy }
    )
    self.port = try await engine.start(port: 0, dependencies: deps)
    self.engine = engine
  }

  private struct Reply {
    let status: Int
    let body: String
  }

  private func send(
    method: String = "GET",
    path: String,
    headers: [String: String] = [:],
    body: String = ""
  ) async throws -> Reply {
    let targetPort = port
    var request = "\(method) \(path) HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\nContent-Length: \(body.utf8.count)\r\n"
    for (name, value) in headers { request += "\(name): \(value)\r\n" }
    request += "\r\n" + body
    let payload = request

    let raw: String = try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global().async {
        continuation.resume(with: Result { try Self.exchange(port: targetPort, payload: payload) })
      }
    }
    guard let separator = raw.range(of: "\r\n\r\n") else { throw POSIXError(.EBADMSG) }
    let statusLine = raw[..<separator.lowerBound].components(separatedBy: "\r\n").first ?? ""
    let parts = statusLine.split(separator: " ")
    guard parts.count >= 2, let status = Int(parts[1]) else { throw POSIXError(.EBADMSG) }
    return Reply(status: status, body: String(raw[separator.upperBound...]))
  }

  private static func exchange(port: Int, payload: String) throws -> String {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    defer { close(fd) }

    var timeout = timeval(tv_sec: 5, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = in_port_t(port).bigEndian
    addr.sin_addr.s_addr = inet_addr("127.0.0.1")
    let connected = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard connected == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .ECONNREFUSED) }

    let bytes = Array(payload.utf8)
    guard Darwin.send(fd, bytes, bytes.count, 0) == bytes.count else { throw POSIXError(.EIO) }

    var received = Data()
    var buffer = [UInt8](repeating: 0, count: 16_384)
    while true {
      let count = recv(fd, &buffer, buffer.count, 0)
      if count > 0 {
        received.append(buffer, count: count)
      } else if count == 0 {
        break
      } else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
    }
    return String(decoding: received, as: UTF8.self)
  }

  private static func writeSilentWav(at url: URL, duration: TimeInterval) throws {
    let sampleRate = 8_000.0
    guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1) else {
      throw CocoaError(.fileWriteUnknown)
    }
    let frames = AVAudioFrameCount(sampleRate * duration)
    guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else {
      throw CocoaError(.fileWriteUnknown)
    }
    buffer.frameLength = frames
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    try file.write(from: buffer)
  }
}
