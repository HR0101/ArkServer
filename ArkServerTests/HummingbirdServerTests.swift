import Darwin
import Foundation
import MediaServerKit
import XCTest
@testable import ArkServer

/// Hummingbird 版サーバー（#119 段階 1）の確認．
/// 実際にサーバーを起動し，生のソケットで HTTP を送って見る．Host ヘッダーを自由に指定できるので，
/// Host/Origin 検証（DNS Rebinding・CSRF 対策）も本物の経路で確かめられる．
///
/// テスト専用の `HummingbirdTesting` を使わないのは，Xcode 27 でテストターゲットに足すと
/// swift-nio-transport-services のリンクが通らなくなるため．
final class HummingbirdServerTests: XCTestCase {
  private static let testPIN = "123456"

  /// ライブラリ・同期・再生の代わり．変更の呼び出しを `calls` に溜める．
  private final class FakeLibrary: @unchecked Sendable {
    let snapshot = LockedBox(LibrarySnapshotData(videos: [], albums: []))
    let calls = LockedBox<[String]>([])
    let remoteSnapshot = LockedBox(RemotePlaybackSnapshot.idle)
    let remoteHandlesCommands = LockedBox(true)
    let remoteVariantSnapshot = LockedBox(RemoteVariantSnapshot.idle)
    let systemTrashResult = LockedBox(SystemTrashResult(movedVideoIDs: [], failures: []))
    let syncStore = WebSyncStore(rootURL: URL(fileURLWithPath: NSTemporaryDirectory()), persistenceEnabled: false)

    func record(_ call: String) { calls.value.append(call) }

    var services: HBLibraryServices {
      HBLibraryServices(
        snapshot: { [snapshot] in snapshot.value },
        fileMetadata: { _ in VideoFileMetadata(size: 1_234, modificationDate: nil, accessDate: nil) },
        storageURLs: { (URL(fileURLWithPath: "/nonexistent/videos"), URL(fileURLWithPath: "/nonexistent/downloads")) },
        variantsResult: { [self] albumID, targets, _ in
          record("variants \(albumID.uuidString) targets=\(targets.count)")
          return RemoteVariantScanResult(state: RemoteVariantScanResult.readyState, scanned: 0, total: 0, groups: [])
        },
        createAlbum: { [self] create in record("create \(create.name) \(create.type.rawValue)") },
        renameAlbum: { [self] rename in record("rename \(rename.albumID.uuidString) \(rename.name)") },
        moveVideos: { [self] move in record("move \(move.videoIDs.count) \(move.sourceAlbumID.uuidString) \(move.targetAlbumID.uuidString)") },
        restoreFromTrash: { [self] ids in record("restore \(ids.count)") },
        deleteAlbum: { [self] id in record("deleteAlbum \(id.uuidString)") },
        deleteAlbums: { [self] ids, disposal in record("deleteAlbums \(ids.count) \(disposal)") },
        moveMediaFilesToSystemTrash: { [self] ids in
          record("systemTrash \(ids.count)")
          return systemTrashResult.value
        },
        removeVideosFromAlbum: { [self] ids, albumID in record("removeFromAlbum \(ids.count) \(albumID.uuidString)") },
        deleteVideos: { [self] ids in record("deleteVideos \(ids.count)") },
        emptyTrash: { [self] in record("emptyTrash") },
        syncStore: syncStore,
        remoteSnapshot: { [remoteSnapshot] in remoteSnapshot.value },
        remoteOpen: { [self] open in record("open \(open.current.id.uuidString) playlist=\(open.playlist.count)") },
        remoteCommand: { [self] command in
          record("command \(command.action.rawValue)")
          return remoteHandlesCommands.value
        },
        remoteVariant: HBRemoteVariantServices(
          snapshot: { [remoteVariantSnapshot] in remoteVariantSnapshot.value },
          open: { [self] videos in record("openVariant \(videos.count)") },
          command: { [self] command in
            record("variant \(command.action.rawValue) \(command.value.map { String($0) } ?? "-")")
            return remoteHandlesCommands.value
          }
        )
      )
    }
  }

  /// 動画・サムネイル・アップロードの代わり．保存先は一時ディレクトリ．
  private final class FakeMedia: @unchecked Sendable {
    let root: URL
    let storage: MediaStorageURLs
    let calls = LockedBox<[String]>([])
    let maxUploadBytes = LockedBox(1_000_000)
    let thumbnailLimiter = LockedBox(InFlightLimiter(limit: 16))
    let generatedThumbnail = LockedBox<Data?>(Data("JPEGDATA".utf8))
    let proxyStatus = LockedBox(ProxyPrepareStatus(state: "ready", progress: 0, message: nil))
    let importedContents = LockedBox<[String]>([])
    /// オンデマンド HLS（#131）．本物を使い，キャッシュは一時ディレクトリに置く．
    let hls: OnDemandHLSManager
    /// フィルムストリップのシート画像として返すもの（nil なら作れなかった扱い）．
    let generatedSprite = LockedBox<Data?>(Data("SPRITEDATA".utf8))

    init() {
      root = FileManager.default.temporaryDirectory.appendingPathComponent("hb-media-\(UUID().uuidString)")
      hls = OnDemandHLSManager(rootURL: root.appendingPathComponent("hls"))
      storage = MediaStorageURLs(
        video: root.appendingPathComponent("videos"),
        download: root.appendingPathComponent("downloads"),
        proxy: root.appendingPathComponent("proxies"),
        thumbnail: root.appendingPathComponent("thumbnails")
      )
      for url in [storage.video, storage.download, storage.proxy, storage.thumbnail] {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
      }
    }

    deinit {
      hls.cancelAll()
      try? FileManager.default.removeItem(at: root)
    }

    func record(_ call: String) { calls.value.append(call) }

    var services: HBMediaServices {
      var services = HBMediaServices(
        storage: { [storage] in storage },
        maxUploadBytes: { [maxUploadBytes] in maxUploadBytes.value },
        thumbnailLimiter: thumbnailLimiter.value,
        generateThumbnail: { [self] _, _, isOriginal, time, maxPixel in
          record("generate original=\(isOriginal) time=\(time.map { String($0) } ?? "-") max=\(maxPixel.map { String($0) } ?? "-")")
          return generatedThumbnail.value
        },
        noteTimedThumbnailWritten: { [self] _ in record("noteTimed") },
        placeholderThumbnail: { Data("PLACEHOLDER".utf8) },
        prepareProxy: { [self] id, quality, retry in
          record("prepare \(quality) retry=\(retry)")
          return proxyStatus.value
        },
        deleteProxies: { [self] videoID in record("deleteProxies \(videoID)") },
        importUpload: { [self] tempURL, albumID, filename in
          let text = (try? String(contentsOf: tempURL, encoding: .utf8)) ?? "<unreadable>"
          importedContents.value.append(text)
          record("import \(filename) \(albumID.uuidString)")
        },
        shutdown: { [self] in record("shutdown") },
        hls: hls
      )
      services.generateScrubberSprite = { [self] _, manifest, sheetIndex in
        record("sprite \(sheetIndex)/\(manifest.sheetCount)")
        return generatedSprite.value
      }
      return services
    }
  }

  /// テスト用の依存．アクセスログは `records` に溜める．
  private final class Fixture: @unchecked Sendable {
    let settings: LockedBox<ServerAuthSettings>
    let lockout = PINLockoutTracker()
    let records = LockedBox<[HBAccessRecord]>([])
    /// アクセスログ（ステータスと所要時間つき）．
    let accessLogs = LockedBox<[AccessLogRecord]>([])
    /// `/healthz` が読む，ライブラリの状態とディスクの空き．
    let healthInputs = LockedBox<HealthInputs>(.healthy)
    let library = FakeLibrary()
    let media = FakeMedia()
    let engine = HummingbirdServerEngine()
    /// 画面の QR に入れる使い捨ての合言葉．
    let pairing = PairingTokenStore()
    private(set) var port = 0

    init(authEnabled: Bool = true, requirePINForDeletion: Bool = true) {
      settings = LockedBox(ServerAuthSettings(
        authEnabled: authEnabled,
        pin: HummingbirdServerTests.testPIN,
        requirePINForDeletion: requirePINForDeletion
      ))
    }

    func start(extraAllowedHosts: Set<String> = []) async throws {
      let dependencies = HBServerDependencies(
        content: HBServerContent(page: "<html>ARK</html>", manifest: "{}", pwaIcon: Data([0x89, 0x50, 0x4E, 0x47])),
        authSettings: settings,
        lockout: lockout,
        extraAllowedHosts: extraAllowedHosts,
        status: { HBServerStatus(uptime: 42, maxUploadBytes: 1_000) },
        library: library.services,
        media: media.services,
        onAccess: { [records] record in records.value.append(record) },
        accessLog: { [accessLogs] record in accessLogs.value.append(record) },
        health: { [healthInputs] in healthInputs.value },
        pairing: pairing
      )
      port = try await engine.start(port: 0, dependencies: dependencies)
    }

    func stop() async {
      await engine.stop()
    }
  }

  /// 受け取った応答．ヘッダー名は小文字に揃えてある．
  private struct Reply {
    let status: Int
    let headers: [String: String]
    let body: String
  }

  /// 生のソケットで HTTP/1.1 のリクエストを 1 回送り，接続が閉じるまで読む．
  private func send(
    _ fixture: Fixture,
    method: String = "GET",
    path: String,
    host: String = "localhost",
    headers: [String: String] = [:],
    body: String = ""
  ) async throws -> Reply {
    let port = fixture.port
    var request = "\(method) \(path) HTTP/1.1\r\nHost: \(host)\r\nConnection: close\r\nContent-Length: \(body.utf8.count)\r\n"
    for (name, value) in headers { request += "\(name): \(value)\r\n" }
    request += "\r\n" + body
    let payload = request

    let raw: String = try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global().async {
        continuation.resume(with: Result { try Self.exchange(port: port, payload: payload) })
      }
    }
    return try Self.parse(raw)
  }

  private static func exchange(port: Int, payload: String) throws -> String {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else { throw POSIXError(.EIO) }
    defer { close(fd) }

    var timeout = timeval(tv_sec: 5, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = in_port_t(port).bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let connected = withUnsafePointer(to: &address) {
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

  private static func parse(_ raw: String) throws -> Reply {
    guard let separator = raw.range(of: "\r\n\r\n") else { throw POSIXError(.EBADMSG) }
    let headLines = raw[..<separator.lowerBound].components(separatedBy: "\r\n")
    let body = String(raw[separator.upperBound...])
    let statusParts = (headLines.first ?? "").split(separator: " ")
    guard statusParts.count >= 2, let status = Int(statusParts[1]) else { throw POSIXError(.EBADMSG) }
    var headers: [String: String] = [:]
    for line in headLines.dropFirst() {
      guard let colon = line.firstIndex(of: ":") else { continue }
      let name = line[..<colon].lowercased()
      let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
      headers[name] = value
    }
    return Reply(status: status, headers: headers, body: body)
  }

  /// 起動して，終わったら必ず止める．
  private func withServer(
    authEnabled: Bool = true,
    requirePINForDeletion: Bool = true,
    extraAllowedHosts: Set<String> = [],
    _ body: (Fixture) async throws -> Void
  ) async throws {
    let fixture = Fixture(authEnabled: authEnabled, requirePINForDeletion: requirePINForDeletion)
    try await fixture.start(extraAllowedHosts: extraAllowedHosts)
    do {
      try await body(fixture)
    } catch {
      await fixture.stop()
      throw error
    }
    await fixture.stop()
  }

  // MARK: - ブラウザ UI の入口（認証なし）

  func testRootIsPublicAndCarriesSecurityHeaders() async throws {
    try await withServer { server in
      let reply = try await send(server, path: "/")
      XCTAssertEqual(reply.status, 200)
      XCTAssertEqual(reply.body, "<html>ARK</html>")
      XCTAssertEqual(reply.headers["content-type"], "text/html; charset=utf-8")
      XCTAssertEqual(reply.headers["x-frame-options"], "DENY")
      XCTAssertEqual(reply.headers["x-content-type-options"], "nosniff")
      XCTAssertEqual(reply.headers["referrer-policy"], "no-referrer")
      XCTAssertTrue(reply.headers["content-security-policy"]?.contains("frame-ancestors 'none'") == true)
      // スクリプトは，ページのハッシュで指定したものだけ。'unsafe-inline' は許さない（Swifter 版と同じ CSP）。
      // このテストのページにはスクリプトが無いので，ハッシュは付かず，'self' だけになる。
      let scriptDirective = reply.headers["content-security-policy"]?
        .split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.first { $0.hasPrefix("script-src") }
      XCTAssertEqual(scriptDirective, "script-src 'self'")
    }
  }

  func testManifestAndIconArePublic() async throws {
    try await withServer { server in
      let manifest = try await send(server, path: "/manifest.webmanifest")
      XCTAssertEqual(manifest.status, 200)
      XCTAssertEqual(manifest.headers["content-type"], "application/manifest+json; charset=utf-8")

      let icon = try await send(server, path: "/pwa-icon.png")
      XCTAssertEqual(icon.status, 200)
      XCTAssertEqual(icon.headers["content-type"], "image/png")
    }
  }

  func testUnknownRouteIs404WithSecurityHeaders() async throws {
    try await withServer { server in
      let reply = try await send(server, path: "/nope")
      XCTAssertEqual(reply.status, 404)
      XCTAssertEqual(reply.headers["x-frame-options"], "DENY", "エラー応答にもヘッダーを付ける")
    }
  }

  // MARK: - Host / Origin 検証

  func testUnknownHostIsRejected() async throws {
    try await withServer { server in
      let reply = try await send(server, path: "/", host: "evil.example.com")
      XCTAssertEqual(reply.status, 403)
      XCTAssertEqual(reply.headers["x-frame-options"], "DENY", "拒否応答にもヘッダーを付ける")
    }
  }

  func testLocalNetworkHostsAreAccepted() async throws {
    try await withServer { server in
      for host in ["mymac.local:9090", "192.168.1.20:9090", "localhost:9090", "mymac:9090"] {
        let reply = try await send(server, path: "/", host: host)
        XCTAssertEqual(reply.status, 200, "Host=\(host)")
      }
    }
  }

  func testExtraAllowedHostIsAccepted() async throws {
    try await withServer(extraAllowedHosts: ["media.example.com"]) { server in
      let reply = try await send(server, path: "/", host: "media.example.com")
      XCTAssertEqual(reply.status, 200)
    }
  }

  func testCrossOriginRequestIsRejected() async throws {
    try await withServer { server in
      let foreign = try await send(server, path: "/", host: "mymac.local:9090", headers: ["Origin": "http://evil.example.com"])
      XCTAssertEqual(foreign.status, 403)

      let same = try await send(server, path: "/", host: "mymac.local:9090", headers: ["Origin": "http://mymac.local:9090"])
      XCTAssertEqual(same.status, 200, "同一オリジンは通す")
    }
  }

  // MARK: - PIN 認証

  func testProtectedRouteRequiresPIN() async throws {
    try await withServer { server in
      let reply = try await send(server, path: "/server/status")
      XCTAssertEqual(reply.status, 401)
      XCTAssertEqual(reply.headers["www-authenticate"], "PIN")
      XCTAssertEqual(reply.headers["x-frame-options"], "DENY")
    }
  }

  func testProtectedRouteAcceptsHeaderPIN() async throws {
    try await withServer { server in
      let reply = try await send(server, path: "/server/status", headers: ["X-Auth-PIN": Self.testPIN])
      XCTAssertEqual(reply.status, 200)
      let status = try? JSONDecoder().decode(HBServerStatus.self, from: Data(reply.body.utf8))
      XCTAssertEqual(status?.uptime, 42)
      XCTAssertEqual(status?.maxUploadBytes, 1_000)
    }
  }

  func testProtectedRouteAcceptsCookiePIN() async throws {
    try await withServer { server in
      let reply = try await send(server, path: "/server/status", headers: ["Cookie": "pin=\(Self.testPIN)"])
      XCTAssertEqual(reply.status, 200)
    }
  }

  func testQueryPINIsNeverAccepted() async throws {
    try await withServer { server in
      let reply = try await send(server, path: "/server/status?pin=\(Self.testPIN)")
      XCTAssertEqual(reply.status, 401, "?pin= ではどの API も通らない (#95)")
    }
  }

  func testWrongPINIsRejectedAndLocksOutAfterRepeatedFailures() async throws {
    try await withServer { server in
      for _ in 0..<5 {
        let reply = try await send(server, path: "/server/status", headers: ["X-Auth-PIN": "000000"])
        XCTAssertEqual(reply.status, 401)
      }
      let locked = try await send(server, path: "/server/status", headers: ["X-Auth-PIN": Self.testPIN])
      XCTAssertEqual(locked.status, 401, "ロック中は正しい PIN でも拒否")
    }
  }

  func testAuthDisabledAllowsProtectedRoutesWithoutPIN() async throws {
    try await withServer(authEnabled: false) { server in
      let reply = try await send(server, path: "/server/status")
      XCTAssertEqual(reply.status, 200)
    }
  }

  func testSettingsChangesTakeEffectWithoutRestart() async throws {
    try await withServer(authEnabled: false) { server in
      let before = try await send(server, path: "/server/status")
      XCTAssertEqual(before.status, 200)

      server.settings.value.authEnabled = true
      let after = try await send(server, path: "/server/status")
      XCTAssertEqual(after.status, 401, "設定画面で認証をオンにしたら，再起動なしで効く")
    }
  }

  // MARK: - ログイン

  func testLoginWithCorrectPINSetsHttpOnlyCookie() async throws {
    try await withServer { server in
      let reply = try await send(server, method: "POST", path: "/login", headers: ["X-Auth-PIN": Self.testPIN])
      XCTAssertEqual(reply.status, 200)
      let cookie = reply.headers["set-cookie"] ?? ""
      XCTAssertTrue(cookie.hasPrefix("pin=\(Self.testPIN);"))
      XCTAssertTrue(cookie.contains("HttpOnly"))
      XCTAssertTrue(cookie.contains("SameSite=Strict"))
      XCTAssertEqual(reply.headers["cache-control"], "no-store")
    }
  }

  func testLoginWithWrongOrMissingPINIsRejectedWithoutCookie() async throws {
    try await withServer { server in
      let wrong = try await send(server, method: "POST", path: "/login", headers: ["X-Auth-PIN": "000000"])
      XCTAssertEqual(wrong.status, 401)
      XCTAssertNil(wrong.headers["set-cookie"])

      let missing = try await send(server, method: "POST", path: "/login")
      XCTAssertEqual(missing.status, 401)
      XCTAssertNil(missing.headers["set-cookie"])
    }
  }

  func testCrossOriginLoginIsRejected() async throws {
    try await withServer { server in
      let reply = try await send(
        server, method: "POST", path: "/login", host: "mymac.local:9090",
        headers: ["X-Auth-PIN": Self.testPIN, "Origin": "http://evil.example.com"]
      )
      XCTAssertEqual(reply.status, 403)
      XCTAssertNil(reply.headers["set-cookie"])
    }
  }

  // MARK: - QR から iPhone アプリを接続（PIN を打たない）

  func testPairingTokenReturnsPINOnlyOnce() async throws {
    try await withServer { server in
      let token = server.pairing.current()

      let first = try await send(server, method: "POST", path: "/pair", headers: ["X-Pair-Token": token])
      XCTAssertEqual(first.status, 200)
      XCTAssertEqual(first.body, #"{"pin":"\#(Self.testPIN)"}"#, "アプリが打ったのと同じに保存する PIN")
      XCTAssertEqual(first.headers["cache-control"], "no-store")
      XCTAssertTrue((first.headers["set-cookie"] ?? "").hasPrefix("pin=\(Self.testPIN);"), "ログインと同じ Cookie も付く")

      let again = try await send(server, method: "POST", path: "/pair", headers: ["X-Pair-Token": token])
      XCTAssertEqual(again.status, 401, "同じ QR は 2 回使えない")
      XCTAssertFalse(again.body.contains(Self.testPIN))
      XCTAssertNil(again.headers["set-cookie"])
    }
  }

  func testWrongOrMissingPairingTokenIsRejected() async throws {
    try await withServer { server in
      _ = server.pairing.current()
      let wrong = try await send(server, method: "POST", path: "/pair", headers: ["X-Pair-Token": "not-the-token"])
      XCTAssertEqual(wrong.status, 401)
      XCTAssertFalse(wrong.body.contains(Self.testPIN))

      let missing = try await send(server, method: "POST", path: "/pair")
      XCTAssertEqual(missing.status, 401)
    }
  }

  func testPairingIsRejectedWhenAuthIsOff() async throws {
    try await withServer(authEnabled: false) { server in
      let token = server.pairing.current()
      let reply = try await send(server, method: "POST", path: "/pair", headers: ["X-Pair-Token": token])
      XCTAssertEqual(reply.status, 401, "認証がオフなら PIN を渡さない（QR に合言葉も入れない）")
      XCTAssertFalse(reply.body.contains(Self.testPIN))
    }
  }

  func testPairingTokenIsNotWrittenToAccessRecords() async throws {
    try await withServer { server in
      let token = server.pairing.current()
      _ = try await send(server, method: "POST", path: "/pair", headers: ["X-Pair-Token": token])
      let paths = server.records.value.map(\.path)
      XCTAssertTrue(paths.contains("/pair"))
      XCTAssertFalse(paths.contains { $0.contains(token) }, "合言葉はログに残さない")
    }
  }

  // MARK: - アクセスログ

  func testAccessRecordsCaptureAuthorizationResult() async throws {
    try await withServer { server in
      _ = try await send(server, path: "/server/status")
      _ = try await send(server, path: "/server/status", headers: ["X-Auth-PIN": Self.testPIN])
      let records = server.records.value.filter { $0.path == "/server/status" }
      XCTAssertEqual(records.map(\.authorized), [false, true])
      XCTAssertEqual(records.first?.ip, "127.0.0.1", "接続元の IP を記録する")
    }
  }

  // MARK: - 起動と停止

  func testStopReleasesThePort() async throws {
    let fixture = Fixture()
    try await fixture.start()
    let port = fixture.port
    XCTAssertGreaterThan(port, 0)
    XCTAssertTrue(fixture.engine.isRunning)

    await fixture.stop()
    XCTAssertFalse(fixture.engine.isRunning)

    // 同じポートで，もう一度起動できる（解放されている）
    let again = HummingbirdServerEngine()
    let dependencies = HBServerDependencies(
      content: HBServerContent(page: "", manifest: "", pwaIcon: Data()),
      authSettings: fixture.settings,
      lockout: fixture.lockout,
      extraAllowedHosts: [],
      status: { HBServerStatus(uptime: 0, maxUploadBytes: 0) },
      library: fixture.library.services,
      media: fixture.media.services,
      onAccess: { _ in }
    )
    let secondPort = try await again.start(port: port, dependencies: dependencies)
    XCTAssertEqual(secondPort, port)
    await again.stop()
  }

  func testStartFailsWhenPortIsAlreadyInUse() async throws {
    let first = Fixture()
    try await first.start()
    defer { Task { await first.stop() } }

    let second = Fixture()
    do {
      try await second.start() // port 0 なので別ポートになる．同じポートを明示して衝突させる．
      await second.stop()
    } catch {
      XCTFail("port 0 は常に起動できるはず: \(error)")
    }

    let clash = HummingbirdServerEngine()
    let dependencies = HBServerDependencies(
      content: HBServerContent(page: "", manifest: "", pwaIcon: Data()),
      authSettings: first.settings,
      lockout: first.lockout,
      extraAllowedHosts: [],
      status: { HBServerStatus(uptime: 0, maxUploadBytes: 0) },
      library: first.library.services,
      media: first.media.services,
      onAccess: { _ in }
    )
    do {
      _ = try await clash.start(port: first.port, dependencies: dependencies)
      XCTFail("使用中のポートでは起動に失敗するはず")
      await clash.stop()
    } catch {
      XCTAssertFalse(clash.isRunning, "失敗したら稼働中扱いにしない")
    }
  }

  // MARK: - 段階 2：軽い API

  private static let pinHeader = ["X-Auth-PIN": testPIN]

  /// 動画 2 本（うち 1 本はゴミ箱）と，システムアルバム 1 つ + カスタムアルバム 1 つを入れておく．
  private func seedLibrary(_ fixture: Fixture) -> (allAlbum: Album, customAlbum: Album, live: VideoItem, trashed: VideoItem) {
    func video(_ name: String, trashed: Bool) -> VideoItem {
      VideoItem(id: UUID(), originalFilename: name, internalFilename: name, duration: 12, importDate: Date(timeIntervalSince1970: 1_000), creationDate: nil, fileHash: "h", isInTrash: trashed)
    }
    let live = video("live.mp4", trashed: false)
    let trashed = video("trashed.mp4", trashed: true)
    let all = Album(id: UUID(), name: LibraryViewModel.allVideosAlbumName, videoIDs: [live.id, trashed.id], type: .video)
    let custom = Album(id: UUID(), name: "Trip", videoIDs: [live.id, trashed.id], type: .video)
    fixture.library.snapshot.value = LibrarySnapshotData(videos: [live, trashed], albums: [all, custom])
    return (all, custom, live, trashed)
  }

  func testLightRoutesRequirePIN() async throws {
    try await withServer { server in
      for (method, path) in [("GET", "/albums"), ("GET", "/trash"), ("GET", "/sync"), ("GET", "/remote/playback"),
                             ("POST", "/albums/create"), ("POST", "/move"), ("PUT", "/sync")] {
        let reply = try await send(server, method: method, path: path)
        XCTAssertEqual(reply.status, 401, "\(method) \(path)")
      }
    }
  }

  /// ローカル MCP（#137）．ほかの API と同じ PIN 認証と Host/Origin 検証を通り，JSON-RPC を JSON で返す．
  func testMCPRequiresPINAndAnswersJSONRPC() async throws {
    try await withServer { server in
      let initialize = #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}"#
      let anonymous = try await send(server, method: "POST", path: "/mcp", body: initialize)
      XCTAssertEqual(anonymous.status, 401)

      let crossOrigin = try await send(
        server, method: "POST", path: "/mcp",
        headers: Self.pinHeader.merging(["Origin": "http://evil.example"]) { $1 }, body: initialize
      )
      XCTAssertEqual(crossOrigin.status, 403)

      let reply = try await send(server, method: "POST", path: "/mcp", headers: Self.pinHeader, body: initialize)
      XCTAssertEqual(reply.status, 200)
      XCTAssertEqual(reply.headers["content-type"], "application/json")
      let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(reply.body.utf8)) as? [String: Any])
      XCTAssertEqual((object["result"] as? [String: Any])?["protocolVersion"] as? String, "2025-06-18")

      // Authorization: Bearer <PIN> でも通る（MCP クライアントの一般的な渡し方）．
      let bearer = try await send(
        server, method: "POST", path: "/mcp",
        headers: ["Authorization": "Bearer \(Self.testPIN)"],
        body: #"{"jsonrpc":"2.0","id":2,"method":"tools/list"}"#
      )
      XCTAssertEqual(bearer.status, 200)
      XCTAssertTrue(bearer.body.contains("search_library"))

      let notification = try await send(
        server, method: "POST", path: "/mcp", headers: Self.pinHeader,
        body: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#
      )
      XCTAssertEqual(notification.status, 202)
      XCTAssertEqual(notification.body, "")

      let stream = try await send(server, path: "/mcp", headers: Self.pinHeader)
      XCTAssertEqual(stream.status, 405)
      XCTAssertEqual(stream.headers["allow"], "POST")
    }
  }

  func testAlbumsListsCountsWithoutTrashedVideos() async throws {
    try await withServer { server in
      let seeded = seedLibrary(server)
      let reply = try await send(server, path: "/albums", headers: Self.pinHeader)
      XCTAssertEqual(reply.status, 200)
      XCTAssertEqual(reply.headers["content-type"], "application/json")
      let albums = try JSONDecoder().decode([RemoteAlbumInfo].self, from: Data(reply.body.utf8))
      XCTAssertEqual(albums.map(\.name), [LibraryViewModel.allVideosAlbumName, "Trip"])
      XCTAssertEqual(albums.map(\.videoCount), [1, 1], "ゴミ箱の動画は数えない")
      XCTAssertEqual(albums.first?.coverVideoID, seeded.live.id.uuidString)
    }
  }

  func testAlbumVideosValidatesIDAndReturnsMembers() async throws {
    try await withServer { server in
      let seeded = seedLibrary(server)
      let bad = try await send(server, path: "/albums/not-a-uuid/videos", headers: Self.pinHeader)
      XCTAssertEqual(bad.status, 400)
      let missing = try await send(server, path: "/albums/\(UUID().uuidString)/videos", headers: Self.pinHeader)
      XCTAssertEqual(missing.status, 404)

      let ok = try await send(server, path: "/albums/\(seeded.customAlbum.id.uuidString)/videos", headers: Self.pinHeader)
      XCTAssertEqual(ok.status, 200)
      let decoder = JSONDecoder()
      decoder.dateDecodingStrategy = .iso8601
      let videos = try decoder.decode([RemoteVideoInfo].self, from: Data(ok.body.utf8))
      XCTAssertEqual(videos.map(\.filename), ["live.mp4"], "ゴミ箱の動画は出さない")
      XCTAssertEqual(videos.first?.fileSize, 1_234, "実ファイルの属性を載せる")
      XCTAssertEqual(videos.first?.parentAlbumID, seeded.customAlbum.id.uuidString)
    }
  }

  func testVariantsReturnsNotFoundForUnknownAlbumAndPassesTargets() async throws {
    try await withServer { server in
      let seeded = seedLibrary(server)
      let missing = try await send(server, path: "/albums/\(UUID().uuidString)/variants", headers: Self.pinHeader)
      XCTAssertEqual(missing.status, 404)

      let ok = try await send(server, path: "/albums/\(seeded.customAlbum.id.uuidString)/variants?tolerance=0.5", headers: Self.pinHeader)
      XCTAssertEqual(ok.status, 200)
      let result = try JSONDecoder().decode(RemoteVariantScanResult.self, from: Data(ok.body.utf8))
      XCTAssertTrue(result.isReady)
      XCTAssertEqual(server.library.calls.value.filter { $0.hasPrefix("variants") }.count, 1)
    }
  }

  func testTrashListsOnlyTrashedVideos() async throws {
    try await withServer { server in
      _ = seedLibrary(server)
      let reply = try await send(server, path: "/trash", headers: Self.pinHeader)
      XCTAssertEqual(reply.status, 200)
      let decoder = JSONDecoder()
      decoder.dateDecodingStrategy = .iso8601
      let videos = try decoder.decode([RemoteVideoInfo].self, from: Data(reply.body.utf8))
      XCTAssertEqual(videos.map(\.filename), ["trashed.mp4"])
    }
  }

  func testCreateAlbumValidatesBodyAndCallsService() async throws {
    try await withServer { server in
      let bad = try await send(server, method: "POST", path: "/albums/create", headers: Self.pinHeader, body: "not json")
      XCTAssertEqual(bad.status, 400)

      let ok = try await send(server, method: "POST", path: "/albums/create", headers: Self.pinHeader, body: #"{"name":"Trip","type":"photo"}"#)
      XCTAssertEqual(ok.status, 200)
      XCTAssertEqual(ok.body, "Created")
      XCTAssertEqual(server.library.calls.value, ["create Trip photo"])
    }
  }

  func testRenameAlbumChecksNamesAndConflicts() async throws {
    try await withServer { server in
      let seeded = seedLibrary(server)
      let path = "/albums/\(seeded.customAlbum.id.uuidString)/rename"

      let empty = try await send(server, method: "POST", path: path, headers: Self.pinHeader, body: #"{"name":"   "}"#)
      XCTAssertEqual(empty.status, 400)
      let reserved = try await send(server, method: "POST", path: path, headers: Self.pinHeader, body: #"{"name":"ALL VIDEOS"}"#)
      XCTAssertEqual(reserved.status, 400)
      let system = try await send(server, method: "POST", path: "/albums/\(seeded.allAlbum.id.uuidString)/rename", headers: Self.pinHeader, body: #"{"name":"Mine"}"#)
      XCTAssertEqual(system.status, 400, "システムアルバムは名前を変えられない")
      let unknown = try await send(server, method: "POST", path: "/albums/\(UUID().uuidString)/rename", headers: Self.pinHeader, body: #"{"name":"Mine"}"#)
      XCTAssertEqual(unknown.status, 404)

      let ok = try await send(server, method: "POST", path: path, headers: Self.pinHeader, body: #"{"name":"  Holiday  "}"#)
      XCTAssertEqual(ok.status, 200)
      XCTAssertEqual(server.library.calls.value, ["rename \(seeded.customAlbum.id.uuidString) Holiday"], "前後の空白は取り除く")
    }
  }

  func testRenameAlbumRejectsDuplicateName() async throws {
    try await withServer { server in
      let seeded = seedLibrary(server)
      var snapshot = server.library.snapshot.value
      snapshot.albums.append(Album(id: UUID(), name: "Other", videoIDs: [], type: .video))
      server.library.snapshot.value = snapshot

      let reply = try await send(server, method: "POST", path: "/albums/\(seeded.customAlbum.id.uuidString)/rename", headers: Self.pinHeader, body: #"{"name":"Other"}"#)
      XCTAssertEqual(reply.status, 409)
      XCTAssertTrue(server.library.calls.value.isEmpty)
    }
  }

  func testMoveAndRestoreValidateBodies() async throws {
    try await withServer { server in
      let a = UUID().uuidString, b = UUID().uuidString, v = UUID().uuidString
      let badMove = try await send(server, method: "POST", path: "/move", headers: Self.pinHeader, body: #"{"videoIds":["\#(v)"],"sourceAlbumId":"x","targetAlbumId":"\#(b)"}"#)
      XCTAssertEqual(badMove.status, 400)
      let move = try await send(server, method: "POST", path: "/move", headers: Self.pinHeader, body: #"{"videoIds":["\#(v)"],"sourceAlbumId":"\#(a)","targetAlbumId":"\#(b)"}"#)
      XCTAssertEqual(move.status, 200)

      let noIDs = try await send(server, method: "POST", path: "/trash/restore", headers: Self.pinHeader, body: #"{"videoIds":["nope"]}"#)
      XCTAssertEqual(noIDs.status, 400)
      let restore = try await send(server, method: "POST", path: "/trash/restore", headers: Self.pinHeader, body: #"{"videoIds":["\#(v)"]}"#)
      XCTAssertEqual(restore.status, 200)

      XCTAssertEqual(server.library.calls.value, ["move 1 \(a) \(b)", "restore 1"])
    }
  }

  func testSyncRoundTripAndNoStore() async throws {
    try await withServer { server in
      let get = try await send(server, path: "/sync", headers: Self.pinHeader)
      XCTAssertEqual(get.status, 200)
      XCTAssertEqual(get.headers["cache-control"], "no-store")

      let bad = try await send(server, method: "PUT", path: "/sync", headers: Self.pinHeader, body: "not json")
      XCTAssertEqual(bad.status, 400)

      let body = #"{"favorites":{"vid1":{"on":true,"at":1700000000000}}}"#
      for method in ["PUT", "POST"] {
        let put = try await send(server, method: method, path: "/sync", headers: Self.pinHeader, body: body)
        XCTAssertEqual(put.status, 200, method)
        XCTAssertTrue(put.body.contains("vid1"), "マージ結果を返す（\(method)）")
      }
      let after = try await send(server, path: "/sync", headers: Self.pinHeader)
      XCTAssertTrue(after.body.contains("vid1"))
    }
  }

  func testRemotePlaybackStateOpenAndCommand() async throws {
    try await withServer { server in
      let seeded = seedLibrary(server)

      let state = try await send(server, path: "/remote/playback", headers: Self.pinHeader)
      XCTAssertEqual(state.status, 200)
      XCTAssertTrue(state.body.contains(#""isAvailable":false"#))

      let unknown = try await send(server, method: "POST", path: "/remote/playback/open", headers: Self.pinHeader, body: #"{"videoID":"\#(UUID().uuidString)"}"#)
      XCTAssertEqual(unknown.status, 404)
      let trashed = try await send(server, method: "POST", path: "/remote/playback/open", headers: Self.pinHeader, body: #"{"videoID":"\#(seeded.trashed.id.uuidString)"}"#)
      XCTAssertEqual(trashed.status, 404, "ゴミ箱の動画は開けない")

      let open = try await send(server, method: "POST", path: "/remote/playback/open", headers: Self.pinHeader, body: #"{"videoID":"\#(seeded.live.id.uuidString)","albumID":"\#(seeded.customAlbum.id.uuidString)"}"#)
      XCTAssertEqual(open.status, 200)
      XCTAssertEqual(open.body, "Opened")

      let badCommand = try await send(server, method: "POST", path: "/remote/playback/command", headers: Self.pinHeader, body: #"{"action":"explode"}"#)
      XCTAssertEqual(badCommand.status, 400)
      let command = try await send(server, method: "POST", path: "/remote/playback/command", headers: Self.pinHeader, body: #"{"action":"pause"}"#)
      XCTAssertEqual(command.status, 200)

      server.library.remoteHandlesCommands.value = false
      let unhandled = try await send(server, method: "POST", path: "/remote/playback/command", headers: Self.pinHeader, body: #"{"action":"pause"}"#)
      XCTAssertEqual(unhandled.status, 409, "再生中のプレイヤーが無いとき")

      XCTAssertEqual(server.library.calls.value, [
        "open \(seeded.live.id.uuidString) playlist=1",
        "command pause",
        "command pause",
      ])
    }
  }

  /// 差分切り替え再生のリモコン．この API が無いと，iPhone のリモコン全体がエラーになる．
  func testRemoteVariantStateOpenAndCommand() async throws {
    try await withServer { server in
      let seeded = seedLibrary(server)
      for (method, path) in [("GET", "/remote/variant"), ("POST", "/remote/variant/open"), ("POST", "/remote/variant/command")] {
        let denied = try await send(server, method: method, path: path)
        XCTAssertEqual(denied.status, 401, "PIN なしでは断る（\(path)）")
      }

      let state = try await send(server, path: "/remote/variant", headers: Self.pinHeader)
      XCTAssertEqual(state.status, 200)
      let decoded = try JSONDecoder().decode(RemoteVariantSnapshot.self, from: Data(state.body.utf8))
      XCTAssertEqual(decoded, .idle)

      let single = try await send(server, method: "POST", path: "/remote/variant/open", headers: Self.pinHeader, body: #"{"videoIDs":["\#(seeded.live.id.uuidString)"]}"#)
      XCTAssertEqual(single.status, 400, "1 本では始められない")

      let second = VideoItem(
        id: UUID(), originalFilename: "second.mp4", internalFilename: "", duration: 1,
        importDate: Date(), creationDate: nil, fileHash: "second", externalFilePath: "/nonexistent/second.mp4"
      )
      let current = server.library.snapshot.value
      server.library.snapshot.value = LibrarySnapshotData(videos: current.videos + [second], albums: current.albums)
      let open = try await send(server, method: "POST", path: "/remote/variant/open", headers: Self.pinHeader, body: #"{"videoIDs":["\#(seeded.live.id.uuidString)","\#(second.id.uuidString)"]}"#)
      XCTAssertEqual(open.status, 200)

      let bad = try await send(server, method: "POST", path: "/remote/variant/command", headers: Self.pinHeader, body: #"{"action":"explode"}"#)
      XCTAssertEqual(bad.status, 400)
      let command = try await send(server, method: "POST", path: "/remote/variant/command", headers: Self.pinHeader, body: #"{"action":"showVariant","value":1}"#)
      XCTAssertEqual(command.status, 200)
      server.library.remoteHandlesCommands.value = false
      let unhandled = try await send(server, method: "POST", path: "/remote/variant/command", headers: Self.pinHeader, body: #"{"action":"pause"}"#)
      XCTAssertEqual(unhandled.status, 409, "再生中のプレイヤーが無いとき")

      XCTAssertEqual(server.library.calls.value, ["openVariant 2", "variant showVariant 1.0", "variant pause -"])
    }
  }

  /// 手元の端末との連携（#147・#152・#153）のルートが PIN つきでつながり，Mac で何も再生していないときの応答を返すこと．
  /// 偽のライブラリは連携の入口を渡さない（`HBCompanionServices.unavailable`）ので，何も再生していない扱いになる．
  func testCompanionRoutesRequirePINAndAnswerWhenNothingIsPlaying() async throws {
    try await withServer { server in
      for (method, path) in [("GET", "/remote/companion/state"), ("GET", "/remote/companion/subtitles"),
                             ("GET", "/remote/companion/reactions"), ("POST", "/remote/companion/command"),
                             ("POST", "/remote/companion/listen"), ("POST", "/remote/companion/reactions")] {
        let reply = try await send(server, method: method, path: path)
        XCTAssertEqual(reply.status, 401, "\(method) \(path)")
      }

      let state = try await send(server, path: "/remote/companion/state?listener=web-abc", headers: Self.pinHeader)
      XCTAssertEqual(state.status, 200)
      XCTAssertEqual(state.headers["cache-control"], "no-store")
      XCTAssertTrue(state.body.contains(#""isAvailable":false"#))
      XCTAssertTrue(state.body.contains(#""serverTime":"#))

      let subtitles = try await send(server, path: "/remote/companion/subtitles", headers: Self.pinHeader)
      XCTAssertEqual(subtitles.status, 200)
      XCTAssertTrue(subtitles.body.contains(#""cues":[]"#))

      let reactions = try await send(server, path: "/remote/companion/reactions", headers: Self.pinHeader)
      XCTAssertEqual(reactions.status, 200)
      XCTAssertEqual(reactions.body, "[]")

      let badLoop = try await send(server, method: "POST", path: "/remote/companion/command", headers: Self.pinHeader, body: #"{"action":"setABLoop","start":5,"end":2}"#)
      XCTAssertEqual(badLoop.status, 400)
      let loop = try await send(server, method: "POST", path: "/remote/companion/command", headers: Self.pinHeader, body: #"{"action":"setABLoop","start":2,"end":5}"#)
      XCTAssertEqual(loop.status, 409, "再生中のプレイヤーが無いとき")

      let badListen = try await send(server, method: "POST", path: "/remote/companion/listen", headers: Self.pinHeader, body: #"{"deviceID":"../x","active":true}"#)
      XCTAssertEqual(badListen.status, 400)
      let listen = try await send(server, method: "POST", path: "/remote/companion/listen", headers: Self.pinHeader, body: #"{"deviceID":"web-abc","active":true}"#)
      XCTAssertEqual(listen.status, 409)

      let badReaction = try await send(server, method: "POST", path: "/remote/companion/reactions", headers: Self.pinHeader, body: #"{"emoji":"x"}"#)
      XCTAssertEqual(badReaction.status, 400)
      let reaction = try await send(server, method: "POST", path: "/remote/companion/reactions", headers: Self.pinHeader, body: #"{"emoji":"👍","message":"いいね"}"#)
      XCTAssertEqual(reaction.status, 409)
    }
  }

  // MARK: - 段階 3：削除系・動画配信・サムネイル・アップロード

  /// 1000 バイトの動画ファイル（内容は `0123456789` の繰り返し）を置き，ライブラリに登録する．
  private func seedVideoFile(_ fixture: Fixture, bytes: Int = 1_000) throws -> VideoItem {
    let content = String((0..<bytes).map { Character(String($0 % 10)) })
    let item = VideoItem(id: UUID(), originalFilename: "movie.mp4", internalFilename: "movie.mp4", duration: 60, importDate: Date(), creationDate: nil, fileHash: "h")
    try content.write(to: fixture.media.storage.video.appendingPathComponent("movie.mp4"), atomically: true, encoding: .utf8)
    let all = Album(id: UUID(), name: LibraryViewModel.allVideosAlbumName, videoIDs: [item.id], type: .video)
    fixture.library.snapshot.value = LibrarySnapshotData(videos: [item], albums: [all])
    return item
  }

  // MARK: 削除系の認可

  func testDestructiveRoutesRequirePINEvenWhenAuthIsOff() async throws {
    try await withServer(authEnabled: false, requirePINForDeletion: true) { server in
      let normal = try await send(server, path: "/albums")
      XCTAssertEqual(normal.status, 200, "認証オフなら通常の API は PIN なし")

      for (method, path) in [("POST", "/deleteVideos"), ("POST", "/deleteVideosCompletely"), ("POST", "/moveVideosToSystemTrash"),
                             ("POST", "/albums/delete"), ("DELETE", "/trash"), ("DELETE", "/video/\(UUID().uuidString)/proxy"),
                             ("DELETE", "/albums/\(UUID().uuidString)"), ("POST", "/server/shutdown")] {
        let reply = try await send(server, method: method, path: path)
        XCTAssertEqual(reply.status, 401, "\(method) \(path)")
      }
      XCTAssertTrue(server.library.calls.value.isEmpty)
      XCTAssertTrue(server.media.calls.value.isEmpty)
    }
  }

  func testDestructiveRoutesAreOpenWhenDeletionProtectionIsOff() async throws {
    try await withServer(authEnabled: false, requirePINForDeletion: false) { server in
      let reply = try await send(server, method: "DELETE", path: "/trash")
      XCTAssertEqual(reply.status, 200)
      XCTAssertEqual(server.library.calls.value, ["emptyTrash"])
    }
  }

  // MARK: 削除系

  func testDeleteAlbumRejectsSystemAndUnknownAlbums() async throws {
    try await withServer { server in
      let seeded = seedLibrary(server)
      let bad = try await send(server, method: "DELETE", path: "/albums/nope", headers: Self.pinHeader)
      XCTAssertEqual(bad.status, 400)
      let unknown = try await send(server, method: "DELETE", path: "/albums/\(UUID().uuidString)", headers: Self.pinHeader)
      XCTAssertEqual(unknown.status, 404)
      let system = try await send(server, method: "DELETE", path: "/albums/\(seeded.allAlbum.id.uuidString)", headers: Self.pinHeader)
      XCTAssertEqual(system.status, 400, "システムアルバムは消せない")
      XCTAssertTrue(server.library.calls.value.isEmpty)

      let ok = try await send(server, method: "DELETE", path: "/albums/\(seeded.customAlbum.id.uuidString)", headers: Self.pinHeader)
      XCTAssertEqual(ok.status, 200)
      XCTAssertEqual(server.library.calls.value, ["deleteAlbum \(seeded.customAlbum.id.uuidString)"])
    }
  }

  func testDeleteAlbumsValidatesDisposalAndHandlesSystemTrashFailure() async throws {
    try await withServer { server in
      let seeded = seedLibrary(server)
      let albumID = seeded.customAlbum.id.uuidString

      let badBody = try await send(server, method: "POST", path: "/albums/delete", headers: Self.pinHeader, body: "{")
      XCTAssertEqual(badBody.status, 400)
      let noIDs = try await send(server, method: "POST", path: "/albums/delete", headers: Self.pinHeader, body: #"{"albumIds":["x"],"contentDisposal":"keep"}"#)
      XCTAssertEqual(noIDs.status, 400)
      let badDisposal = try await send(server, method: "POST", path: "/albums/delete", headers: Self.pinHeader, body: #"{"albumIds":["\#(albumID)"],"contentDisposal":"burn"}"#)
      XCTAssertEqual(badDisposal.status, 400)
      XCTAssertTrue(server.library.calls.value.isEmpty)

      let keep = try await send(server, method: "POST", path: "/albums/delete", headers: Self.pinHeader, body: #"{"albumIds":["\#(albumID)"],"contentDisposal":"keep"}"#)
      XCTAssertEqual(keep.status, 200)
      XCTAssertTrue(keep.body.contains(albumID))
      XCTAssertEqual(server.library.calls.value, ["deleteAlbums 1 keep"])

      // macOS のゴミ箱へ送るのに失敗したら，アルバムは消さない
      server.library.calls.value = []
      server.library.systemTrashResult.value = SystemTrashResult(
        movedVideoIDs: [],
        failures: [SystemTrashFailure(videoID: seeded.live.id, filename: "live.mp4", reason: "busy")]
      )
      let failed = try await send(server, method: "POST", path: "/albums/delete", headers: Self.pinHeader, body: #"{"albumIds":["\#(albumID)"],"contentDisposal":"systemTrash"}"#)
      XCTAssertEqual(failed.status, 200)
      XCTAssertTrue(failed.body.contains(#""deletedAlbumIDs":[]"#), "失敗したら消したことにしない: \(failed.body)")
      XCTAssertEqual(server.library.calls.value, ["systemTrash 2"], "アルバムの動画（重複なし）を送り，アルバムは消さない")

      // 成功したらアルバムを消す（中身は実ファイルごと送ったので keep）
      server.library.calls.value = []
      server.library.systemTrashResult.value = SystemTrashResult(movedVideoIDs: [seeded.live.id], failures: [])
      let moved = try await send(server, method: "POST", path: "/albums/delete", headers: Self.pinHeader, body: #"{"albumIds":["\#(albumID)"],"contentDisposal":"systemTrash"}"#)
      XCTAssertEqual(moved.status, 200)
      XCTAssertEqual(server.library.calls.value, ["systemTrash 2", "deleteAlbums 1 keep"])
    }
  }

  func testVideoDeletionRoutes() async throws {
    try await withServer { server in
      let a = UUID().uuidString, v = UUID().uuidString

      let badAlbum = try await send(server, method: "POST", path: "/deleteVideos", headers: Self.pinHeader, body: #"{"videoIds":["\#(v)"],"albumId":"x"}"#)
      XCTAssertEqual(badAlbum.status, 400)
      let remove = try await send(server, method: "POST", path: "/deleteVideos", headers: Self.pinHeader, body: #"{"videoIds":["\#(v)"],"albumId":"\#(a)"}"#)
      XCTAssertEqual(remove.status, 200)

      let completely = try await send(server, method: "POST", path: "/deleteVideosCompletely", headers: Self.pinHeader, body: #"{"videoIds":["\#(v)","bad"]}"#)
      XCTAssertEqual(completely.status, 200)

      let noIDs = try await send(server, method: "POST", path: "/moveVideosToSystemTrash", headers: Self.pinHeader, body: #"{"videoIds":["bad"]}"#)
      XCTAssertEqual(noIDs.status, 400)
      let trash = try await send(server, method: "POST", path: "/moveVideosToSystemTrash", headers: Self.pinHeader, body: #"{"videoIds":["\#(v)"]}"#)
      XCTAssertEqual(trash.status, 200)
      XCTAssertTrue(trash.body.contains("movedVideoIDs"))

      let empty = try await send(server, method: "DELETE", path: "/trash", headers: Self.pinHeader)
      XCTAssertEqual(empty.status, 200)

      XCTAssertEqual(server.library.calls.value, [
        "removeFromAlbum 1 \(a)", "deleteVideos 1", "systemTrash 1", "emptyTrash",
      ])
    }
  }

  // MARK: 死活監視（/healthz）

  func testHealthzWithoutPINReturnsOnlyTheStatus() async throws {
    try await withServer { server in
      let reply = try await send(server, path: "/healthz")
      XCTAssertEqual(reply.status, 200)
      XCTAssertEqual(reply.body, #"{"status":"ok"}"#)
      XCTAssertEqual(reply.headers["cache-control"], "no-store")
      XCTAssertEqual(reply.headers["x-frame-options"], "DENY", "セキュリティヘッダーは付く")
    }
  }

  func testHealthzWithAValidPINReturnsDetails() async throws {
    try await withServer { server in
      server.healthInputs.value = HealthInputs(library: .readOnly, freeDiskBytes: 5 << 30)
      let reply = try await send(server, path: "/healthz", headers: Self.pinHeader)
      XCTAssertEqual(reply.status, 200, "読み取り専用は動いているので 200")
      let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(reply.body.utf8)) as? [String: Any])
      XCTAssertEqual(object["status"] as? String, "degraded")
      XCTAssertEqual(object["library"] as? String, "readOnly")
      XCTAssertEqual(object["uptime"] as? Int, 42)
      XCTAssertEqual(object["freeDiskBytes"] as? Int, 5 << 30)
    }
  }

  /// 間違った PIN でも 401 にせず，簡易な応答にする（監視ツールが止まらないように）．
  func testHealthzWithAWrongPINIsStillAnsweredWithoutDetails() async throws {
    try await withServer { server in
      let reply = try await send(server, path: "/healthz", headers: ["X-Auth-PIN": "000000"])
      XCTAssertEqual(reply.status, 200)
      XCTAssertEqual(reply.body, #"{"status":"ok"}"#)
    }
  }

  func testHealthzIsA503WhenTheLibraryCannotBeUsed() async throws {
    try await withServer { server in
      server.healthInputs.value = HealthInputs(library: .failed, freeDiskBytes: 5 << 30)
      let anonymous = try await send(server, path: "/healthz")
      XCTAssertEqual(anonymous.status, 503)
      XCTAssertEqual(anonymous.body, #"{"status":"error"}"#)
      let detailed = try await send(server, path: "/healthz", headers: Self.pinHeader)
      XCTAssertEqual(detailed.status, 503)
      XCTAssertTrue(detailed.body.contains(#""library":"failed""#))
    }
  }

  func testHealthzShowsDetailsWhenAuthenticationIsOff() async throws {
    try await withServer(authEnabled: false) { server in
      let reply = try await send(server, path: "/healthz")
      XCTAssertTrue(reply.body.contains(#""uptime":42"#))
    }
  }

  func testHealthzStillRejectsAForgedHost() async throws {
    try await withServer { server in
      let reply = try await send(server, path: "/healthz", host: "evil.example.com")
      XCTAssertEqual(reply.status, 403)
    }
  }

  // MARK: アクセスログ

  func testAccessLogRecordsStatusMethodAndPathWithoutQuery() async throws {
    try await withServer { server in
      // クエリ（?pin= を含む）は，パスに入れない。
      _ = try await send(server, path: "/server/status?pin=\(Self.testPIN)", headers: Self.pinHeader)
      let records = server.accessLogs.value
      XCTAssertEqual(records.count, 1)
      XCTAssertEqual(records.first?.status, 200)
      XCTAssertEqual(records.first?.method, "GET")
      XCTAssertEqual(records.first?.target, "/server/status")
      XCTAssertGreaterThanOrEqual(records.first?.durationMilliseconds ?? -1, 0)
      XCTAssertFalse(AccessLogFormatter.line(for: records[0]).contains(Self.testPIN))
    }
  }

  func testAccessLogRecordsRejectedAndMissingRequests() async throws {
    try await withServer { server in
      _ = try await send(server, path: "/albums")  // PIN なし → 401
      _ = try await send(server, path: "/albums", host: "evil.example.com", headers: Self.pinHeader)  // 偽の Host → 403
      _ = try await send(server, path: "/no-such-route", headers: Self.pinHeader)  // ルート無し → 404
      XCTAssertEqual(server.accessLogs.value.map(\.status), [401, 403, 404])
    }
  }

  func testAccessLogRecordsTheClientIP() async throws {
    try await withServer { server in
      _ = try await send(server, path: "/")
      XCTAssertTrue(["127.0.0.1", "::1"].contains(server.accessLogs.value.first?.clientIP ?? ""))
    }
  }

  func testProxyDeletionAndShutdown() async throws {
    try await withServer { server in
      let videoID = UUID()
      let proxy = try await send(server, method: "DELETE", path: "/video/\(videoID.uuidString.lowercased())/proxy", headers: Self.pinHeader)
      XCTAssertEqual(proxy.status, 200)
      // UUID として読めない ID（パスをたどる値を含む）は，何も消さずに 400
      let invalid = try await send(server, method: "DELETE", path: "/video/not-a-uuid/proxy", headers: Self.pinHeader)
      XCTAssertEqual(invalid.status, 400)
      let traversal = try await send(server, method: "DELETE", path: "/video/..%2F..%2Fx/proxy", headers: Self.pinHeader)
      XCTAssertEqual(traversal.status, 400)
      let shutdown = try await send(server, method: "POST", path: "/server/shutdown", headers: Self.pinHeader)
      XCTAssertEqual(shutdown.status, 200)
      XCTAssertEqual(shutdown.body, "Shutdown initiated")
      // 指定した動画の分だけを，大文字の正規形で消す。不正な ID では呼ばれない
      XCTAssertEqual(server.media.calls.value, ["deleteProxies \(videoID.uuidString)", "shutdown"])
    }
  }

  // MARK: 動画の配信

  func testVideoServesFullFileAndAdvertisesRanges() async throws {
    try await withServer { server in
      let item = try seedVideoFile(server)
      let reply = try await send(server, path: "/video/\(item.id.uuidString)", headers: Self.pinHeader)
      XCTAssertEqual(reply.status, 200)
      XCTAssertEqual(reply.headers["content-length"], "1000")
      XCTAssertEqual(reply.headers["accept-ranges"], "bytes")
      XCTAssertEqual(reply.headers["content-type"], "video/mp4")
      XCTAssertEqual(reply.body.count, 1000)
      XCTAssertTrue(reply.body.hasPrefix("0123456789"))
    }
  }

  /// オンデマンド HLS（#131）。プレイリストとセグメントを返す。認可はヘッダか Cookie で，`?pin=` は受け付けない。
  func testHLSRoutesServePlaylistsAndSegmentsWithHeaderOrCookieAuth() async throws {
    try await withServer { server in
      let name = "hls-source.mp4"
      try await OnDemandHLSManagerTests.writeSmallVideo(to: server.media.storage.video.appendingPathComponent(name), seconds: 6)
      let item = VideoItem(
        id: UUID(), originalFilename: name, internalFilename: name, duration: 6, importDate: Date(),
        creationDate: nil, fileHash: "h"
      )
      server.library.snapshot.value = LibrarySnapshotData(videos: [item], albums: [])
      let base = "/hls/\(item.id.uuidString)"

      let master = try await send(server, path: base + "/master.m3u8", headers: Self.pinHeader)
      XCTAssertEqual(master.status, 200)
      XCTAssertEqual(master.headers["content-type"], "application/vnd.apple.mpegurl")
      XCTAssertEqual(master.headers["cache-control"], "no-cache")
      XCTAssertTrue(master.body.contains("\n480p/playlist.m3u8\n"))

      // ブラウザは Cookie で取りに来る
      let media = try await send(server, path: base + "/480p/playlist.m3u8", headers: ["Cookie": "pin=\(Self.testPIN)"])
      XCTAssertEqual(media.status, 200)
      XCTAssertTrue(media.body.contains("#EXT-X-MAP:URI=\"init.mp4\""))
      XCTAssertTrue(media.body.contains("seg_1.m4s"))
      XCTAssertFalse(media.body.contains("seg_2.m4s"))

      let initSegment = try await send(server, path: base + "/480p/init.mp4", headers: ["Cookie": "pin=\(Self.testPIN)"])
      XCTAssertEqual(initSegment.status, 200)
      XCTAssertEqual(initSegment.headers["content-type"], "video/mp4")
      let segment = try await send(server, path: base + "/480p/seg_0.m4s", headers: ["Cookie": "pin=\(Self.testPIN)"])
      XCTAssertEqual(segment.status, 200)
      XCTAssertEqual(segment.headers["content-type"], "video/mp4")
      XCTAssertTrue(segment.body.contains("moof"))

      // PIN なし・`?pin=` は 401
      let anonymous = try await send(server, path: base + "/master.m3u8")
      XCTAssertEqual(anonymous.status, 401)
      let queryPIN = try await send(server, path: base + "/480p/seg_0.m4s?pin=\(Self.testPIN)")
      XCTAssertEqual(queryPIN.status, 401)

      // 範囲外の番号・元より大きい段・不正な名前・知らない動画は 404
      for path in [
        base + "/480p/seg_2.m4s",
        base + "/1080p/playlist.m3u8",
        base + "/480p/seg_01.m4s",
        base + "/480p/..%2Flibrary.json",
        "/hls/\(UUID().uuidString)/master.m3u8",
      ] {
        let reply = try await send(server, path: path, headers: Self.pinHeader)
        XCTAssertEqual(reply.status, 404, path)
      }
    }
  }

  /// 動画の隣の字幕（.srt）を WebVTT にして返す（#123）。参照で取り込んだ動画だけが対象。
  func testSubtitleServesSiblingFileAsWebVTT() async throws {
    try await withServer { server in
      let directory = FileManager.default.temporaryDirectory.appendingPathComponent("hb-sub-\(UUID().uuidString)")
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      defer { try? FileManager.default.removeItem(at: directory) }
      try "x".write(to: directory.appendingPathComponent("movie.mp4"), atomically: true, encoding: .utf8)
      try "1\n00:00:01,000 --> 00:00:03,000\n字幕です\n".write(
        to: directory.appendingPathComponent("movie.srt"), atomically: true, encoding: .utf8)
      let item = VideoItem(
        id: UUID(), originalFilename: "movie.mp4", internalFilename: "", duration: 60, importDate: Date(),
        creationDate: nil, fileHash: "h", externalFilePath: directory.appendingPathComponent("movie.mp4").path
      )
      server.library.snapshot.value = LibrarySnapshotData(videos: [item], albums: [])

      let reply = try await send(server, path: "/video/\(item.id.uuidString)/subtitle", headers: Self.pinHeader)
      XCTAssertEqual(reply.status, 200)
      XCTAssertEqual(reply.headers["content-type"], "text/vtt; charset=utf-8")
      XCTAssertTrue(reply.body.hasPrefix("WEBVTT"))
      XCTAssertTrue(reply.body.contains("00:00:01.000 --> 00:00:03.000"))
      XCTAssertTrue(reply.body.contains("字幕です"))

      // PIN なしでは見せない（動画本体と同じ扱い）。字幕の無い動画・不正な ID は 404
      let anonymous = try await send(server, path: "/video/\(item.id.uuidString)/subtitle")
      XCTAssertEqual(anonymous.status, 401)
      let unknown = try await send(server, path: "/video/\(UUID().uuidString)/subtitle", headers: Self.pinHeader)
      XCTAssertEqual(unknown.status, 404)
      let invalid = try await send(server, path: "/video/not-a-uuid/subtitle", headers: Self.pinHeader)
      XCTAssertEqual(invalid.status, 404)
      let traversal = try await send(server, path: "/video/..%2F..%2Fx/subtitle", headers: Self.pinHeader)
      XCTAssertEqual(traversal.status, 404)
    }
  }

  func testVideoServesPartialContent() async throws {
    try await withServer { server in
      let item = try seedVideoFile(server)
      let path = "/video/\(item.id.uuidString)"

      let middle = try await send(server, path: path, headers: Self.pinHeader.merging(["Range": "bytes=100-199"]) { $1 })
      XCTAssertEqual(middle.status, 206)
      XCTAssertEqual(middle.headers["content-range"], "bytes 100-199/1000")
      XCTAssertEqual(middle.headers["content-length"], "100")
      XCTAssertEqual(middle.body, String((100..<200).map { Character(String($0 % 10)) }))

      let tail = try await send(server, path: path, headers: Self.pinHeader.merging(["Range": "bytes=900-"]) { $1 })
      XCTAssertEqual(tail.status, 206)
      XCTAssertEqual(tail.headers["content-range"], "bytes 900-999/1000")
      XCTAssertEqual(tail.body.count, 100)

      let clamped = try await send(server, path: path, headers: Self.pinHeader.merging(["Range": "bytes=990-99999"]) { $1 })
      XCTAssertEqual(clamped.status, 206)
      XCTAssertEqual(clamped.headers["content-range"], "bytes 990-999/1000", "終端は末尾に収める")

      let broken = try await send(server, path: path, headers: Self.pinHeader.merging(["Range": "bytes=abc"]) { $1 })
      XCTAssertEqual(broken.status, 200, "読めない Range は無視して全体を返す（Swifter 版と同じ）")
      XCTAssertEqual(broken.body.count, 1000)
    }
  }

  func testVideoHeadReturnsHeadersWithoutBody() async throws {
    try await withServer { server in
      let item = try seedVideoFile(server)
      let reply = try await send(server, method: "HEAD", path: "/video/\(item.id.uuidString)", headers: Self.pinHeader)
      XCTAssertEqual(reply.status, 200)
      XCTAssertEqual(reply.headers["content-length"], "1000")
      XCTAssertTrue(reply.body.isEmpty)
    }
  }

  func testVideoNotFoundCases() async throws {
    try await withServer { server in
      _ = try seedVideoFile(server)
      let badID = try await send(server, path: "/video/nope", headers: Self.pinHeader)
      XCTAssertEqual(badID.status, 404)
      let unknown = try await send(server, path: "/video/\(UUID().uuidString)", headers: Self.pinHeader)
      XCTAssertEqual(unknown.status, 404)
    }
  }

  func testVideoPrefersProxyForRequestedQualityAndFallsBack() async throws {
    try await withServer { server in
      let item = try seedVideoFile(server)
      try "PROXY540".write(to: server.media.storage.proxy.appendingPathComponent("\(item.id.uuidString)_540p.mp4"), atomically: true, encoding: .utf8)
      let path = "/video/\(item.id.uuidString)"

      let proxy = try await send(server, path: path + "?q=540p", headers: Self.pinHeader)
      XCTAssertEqual(proxy.body, "PROXY540")
      let missing = try await send(server, path: path + "?q=1080p", headers: Self.pinHeader)
      XCTAssertEqual(missing.body.count, 1000, "プロキシが無ければ元ファイルへ戻る")
    }
  }

  func testVideoRequiresPIN() async throws {
    try await withServer { server in
      let item = try seedVideoFile(server)
      let reply = try await send(server, path: "/video/\(item.id.uuidString)")
      XCTAssertEqual(reply.status, 401)
      let viaQuery = try await send(server, path: "/video/\(item.id.uuidString)?pin=\(Self.testPIN)")
      XCTAssertEqual(viaQuery.status, 401, "画像・動画の取得でも ?pin= は受け付けない (#95)")
      let deleteViaQuery = try await send(server, method: "DELETE", path: "/video/\(item.id.uuidString)/proxy?pin=\(Self.testPIN)")
      XCTAssertEqual(deleteViaQuery.status, 401, "状態を変える操作では ?pin= を受け付けない (#95)")
      let viaBearer = try await send(server, path: "/video/\(item.id.uuidString)", headers: ["Authorization": "Bearer \(Self.testPIN)"])
      XCTAssertEqual(viaBearer.status, 200, "Authorization Bearer ヘッダでは取得できる")
    }
  }

  func testPrepareReportsProxyStatus() async throws {
    try await withServer { server in
      let id = UUID().uuidString
      server.media.proxyStatus.value = ProxyPrepareStatus(state: "generating", progress: 0.5, message: nil)
      let reply = try await send(server, path: "/video/\(id)/prepare?q=540p&retry=true", headers: Self.pinHeader)
      XCTAssertEqual(reply.status, 200)
      let status = try JSONDecoder().decode(ProxyPrepareStatus.self, from: Data(reply.body.utf8))
      XCTAssertEqual(status.state, "generating")
      XCTAssertEqual(status.progress, 0.5)
      XCTAssertEqual(server.media.calls.value, ["prepare 540p retry=true"])

      let bad = try await send(server, path: "/video/nope/prepare", headers: Self.pinHeader)
      XCTAssertEqual(bad.status, 404)
    }
  }

  // MARK: サムネイル

  func testThumbnailServesCachedFileWithCacheHeader() async throws {
    try await withServer { server in
      let item = try seedVideoFile(server)
      try "CACHED".write(to: server.media.storage.thumbnail.appendingPathComponent("\(item.id.uuidString).jpg"), atomically: true, encoding: .utf8)
      let reply = try await send(server, path: "/thumbnail/\(item.id.uuidString)", headers: Self.pinHeader)
      XCTAssertEqual(reply.status, 200)
      XCTAssertEqual(reply.body, "CACHED")
      XCTAssertEqual(reply.headers["content-type"], "image/jpeg")
      XCTAssertEqual(reply.headers["cache-control"], "max-age=3600")
      XCTAssertTrue(server.media.calls.value.isEmpty, "キャッシュがあれば生成しない")
    }
  }

  func testThumbnailGeneratesAndCaches() async throws {
    try await withServer { server in
      let item = try seedVideoFile(server)
      let path = "/thumbnail/\(item.id.uuidString)"
      let first = try await send(server, path: path, headers: Self.pinHeader)
      XCTAssertEqual(first.status, 200)
      XCTAssertEqual(first.body, "JPEGDATA")
      XCTAssertEqual(first.headers["cache-control"], "max-age=3600")
      XCTAssertEqual(server.media.calls.value, ["generate original=false time=- max=-"])

      let second = try await send(server, path: path, headers: Self.pinHeader)
      XCTAssertEqual(second.body, "JPEGDATA")
      XCTAssertEqual(server.media.calls.value.count, 1, "2 回目はキャッシュから返す")
    }
  }

  func testThumbnailTimeIsValidatedQuantizedAndCached() async throws {
    try await withServer { server in
      let item = try seedVideoFile(server)
      let path = "/thumbnail/\(item.id.uuidString)"
      for bad in ["nan", "inf", "-1", "abc"] {
        let reply = try await send(server, path: path + "?time=\(bad)", headers: Self.pinHeader)
        XCTAssertEqual(reply.status, 400, "time=\(bad)")
      }
      XCTAssertTrue(server.media.calls.value.isEmpty, "不正な time では生成しない")

      let ok = try await send(server, path: path + "?time=12.7", headers: Self.pinHeader)
      XCTAssertEqual(ok.status, 200)
      XCTAssertEqual(server.media.calls.value, ["generate original=false time=12.0 max=-", "noteTimed"], "1 秒単位に丸め，時刻指定のキャッシュを数える")
      XCTAssertTrue(FileManager.default.fileExists(atPath: server.media.storage.thumbnail.appendingPathComponent("\(item.id.uuidString)_t12000.jpg").path))
    }
  }

  func testThumbnailOriginalClampsMaxPixelSize() async throws {
    try await withServer { server in
      let item = try seedVideoFile(server)
      let reply = try await send(server, path: "/thumbnail/\(item.id.uuidString)?original=true&max=99999", headers: Self.pinHeader)
      XCTAssertEqual(reply.status, 200)
      XCTAssertEqual(server.media.calls.value, ["generate original=true time=- max=3000"])
      XCTAssertTrue(FileManager.default.fileExists(atPath: server.media.storage.thumbnail.appendingPathComponent("\(item.id.uuidString)_fit3000.jpg").path))
    }
  }

  func testThumbnailReturnsPlaceholderWhenBusyOrGenerationFails() async throws {
    try await withServer { server in
      let item = try seedVideoFile(server)
      let path = "/thumbnail/\(item.id.uuidString)"

      server.media.generatedThumbnail.value = nil
      let failed = try await send(server, path: path, headers: Self.pinHeader)
      XCTAssertEqual(failed.status, 202)
      XCTAssertEqual(failed.body, "PLACEHOLDER")
      XCTAssertEqual(failed.headers["cache-control"], "no-store", "仮画像はキャッシュさせない")
    }
  }

  func testThumbnailReturnsPlaceholderWithoutGeneratingWhenLimiterIsFull() async throws {
    // 枠が 1 つだけの制限器を，すでに満杯にした状態で差し込んだサーバーを別に立てる
    let fixture = Fixture()
    let busy = InFlightLimiter(limit: 1)
    XCTAssertTrue(busy.tryEnter())
    fixture.media.thumbnailLimiter.value = busy
    try await fixture.start()
    do {
      let item = try seedVideoFile(fixture)
      let reply = try await send(fixture, path: "/thumbnail/\(item.id.uuidString)", headers: Self.pinHeader)
      XCTAssertEqual(reply.status, 202)
      XCTAssertEqual(reply.body, "PLACEHOLDER")
      XCTAssertTrue(fixture.media.calls.value.isEmpty, "混んでいるときは生成を始めない")
    } catch {
      await fixture.stop()
      throw error
    }
    await fixture.stop()
  }

  func testThumbnailNotFoundForUnknownVideoAndMissingFile() async throws {
    try await withServer { server in
      let item = try seedVideoFile(server)
      let unknown = try await send(server, path: "/thumbnail/\(UUID().uuidString)", headers: Self.pinHeader)
      XCTAssertEqual(unknown.status, 404)

      try FileManager.default.removeItem(at: server.media.storage.video.appendingPathComponent("movie.mp4"))
      let missing = try await send(server, path: "/thumbnail/\(item.id.uuidString)", headers: Self.pinHeader)
      XCTAssertEqual(missing.status, 404, "実ファイルが無ければ作れない")
    }
  }

  // MARK: フィルムストリップ（#146）

  func testScrubberManifestListsSheetsForVideo() async throws {
    try await withServer { server in
      let item = try seedVideoFile(server)
      let reply = try await send(server, path: "/video/\(item.id.uuidString)/scrubber", headers: Self.pinHeader)
      XCTAssertEqual(reply.status, 200)
      XCTAssertEqual(reply.headers["cache-control"], "no-store")
      let manifest = try JSONDecoder().decode(ScrubberManifestResponse.self, from: Data(reply.body.utf8))
      // 60 秒・2 秒間隔なら 31 コマ（0 秒を含む）．8×4 = 32 コマのシート 1 枚に収まる．
      XCTAssertEqual(manifest.videoID, item.id.uuidString)
      XCTAssertEqual(manifest.intervalSeconds, 2)
      XCTAssertEqual(manifest.tileCount, 31)
      XCTAssertEqual(manifest.sheetCount, 1)
      XCTAssertEqual(manifest.sheets.first?.url, "/video/\(item.id.uuidString)/scrubber/0")
      XCTAssertEqual(manifest.sheets.first?.endSeconds, 60)
      XCTAssertTrue(server.media.calls.value.isEmpty, "目録だけなら画像は作らない")
    }
  }

  func testScrubberRequiresPIN() async throws {
    try await withServer { server in
      let item = try seedVideoFile(server)
      let manifest = try await send(server, path: "/video/\(item.id.uuidString)/scrubber")
      XCTAssertEqual(manifest.status, 401)
      let sheet = try await send(server, path: "/video/\(item.id.uuidString)/scrubber/0")
      XCTAssertEqual(sheet.status, 401)
      XCTAssertTrue(server.media.calls.value.isEmpty)
    }
  }

  func testScrubberSheetGeneratesCachesAndAnswersNotModified() async throws {
    try await withServer { server in
      let item = try seedVideoFile(server)
      let path = "/video/\(item.id.uuidString)/scrubber/0"
      let first = try await send(server, path: path, headers: Self.pinHeader)
      XCTAssertEqual(first.status, 200)
      XCTAssertEqual(first.body, "SPRITEDATA")
      XCTAssertEqual(first.headers["content-type"], "image/jpeg")
      XCTAssertEqual(first.headers["cache-control"], "max-age=86400")
      let eTag = try XCTUnwrap(first.headers["etag"])
      XCTAssertEqual(server.media.calls.value, ["sprite 0/1"])

      let second = try await send(server, path: path, headers: Self.pinHeader)
      XCTAssertEqual(second.body, "SPRITEDATA")
      XCTAssertEqual(server.media.calls.value.count, 1, "2 回目はキャッシュから返す")

      let notModified = try await send(server, path: path, headers: Self.pinHeader.merging(["If-None-Match": eTag]) { $1 })
      XCTAssertEqual(notModified.status, 304)
      XCTAssertEqual(notModified.body, "")
    }
  }

  func testScrubberSheetRejectsOutOfRangeAndUnknown() async throws {
    try await withServer { server in
      let item = try seedVideoFile(server)
      for bad in ["1", "-1", "abc"] {
        let reply = try await send(server, path: "/video/\(item.id.uuidString)/scrubber/\(bad)", headers: Self.pinHeader)
        XCTAssertEqual(reply.status, 404, "sheet=\(bad)")
      }
      let unknown = try await send(server, path: "/video/\(UUID().uuidString)/scrubber", headers: Self.pinHeader)
      XCTAssertEqual(unknown.status, 404)

      server.media.generatedSprite.value = nil
      let failed = try await send(server, path: "/video/\(item.id.uuidString)/scrubber/0", headers: Self.pinHeader)
      XCTAssertEqual(failed.status, 500)
      XCTAssertTrue(server.media.calls.value.allSatisfy { $0.hasPrefix("sprite") })
    }
  }

  // MARK: アップロード

  func testUploadStoresBodyAndImportsIntoAllVideosByDefault() async throws {
    try await withServer { server in
      let seeded = seedLibrary(server)
      let reply = try await send(server, method: "POST", path: "/upload", headers: Self.pinHeader.merging(["X-Filename": "clip.mp4"]) { $1 }, body: "hello upload")
      XCTAssertEqual(reply.status, 200)
      XCTAssertEqual(reply.body, "Upload successful")
      XCTAssertEqual(server.media.importedContents.value, ["hello upload"])
      XCTAssertEqual(server.media.calls.value, ["import clip.mp4 \(seeded.allAlbum.id.uuidString)"])
    }
  }

  func testUploadUsesRequestedAlbumAndDecodesFilename() async throws {
    try await withServer { server in
      let seeded = seedLibrary(server)
      let headers = Self.pinHeader.merging(["X-Filename": "%E6%97%A5%E6%9C%AC.mp4", "X-Album-ID": seeded.customAlbum.id.uuidString]) { $1 }
      let reply = try await send(server, method: "POST", path: "/upload", headers: headers, body: "x")
      XCTAssertEqual(reply.status, 200)
      XCTAssertEqual(server.media.calls.value, ["import 日本.mp4 \(seeded.customAlbum.id.uuidString)"])
    }
  }

  func testUploadRejectsUnsafeFilenames() async throws {
    try await withServer { server in
      _ = seedLibrary(server)
      for name in ["malware.exe", "..%2F..%2Fetc%2Fpasswd", ".hidden.mp4", ""] {
        let reply = try await send(server, method: "POST", path: "/upload", headers: Self.pinHeader.merging(["X-Filename": name]) { $1 }, body: "x")
        XCTAssertEqual(reply.status, 400, "X-Filename=\(name)")
      }
      XCTAssertTrue(server.media.calls.value.isEmpty)
    }
  }

  func testUploadRejectsBodiesOverTheLimit() async throws {
    try await withServer { server in
      _ = seedLibrary(server)
      server.media.maxUploadBytes.value = 10
      let reply = try await send(server, method: "POST", path: "/upload", headers: Self.pinHeader.merging(["X-Filename": "big.mp4"]) { $1 }, body: String(repeating: "x", count: 50))
      XCTAssertEqual(reply.status, 413)
      XCTAssertEqual(reply.body, "File too large")
      XCTAssertTrue(server.media.calls.value.isEmpty, "取り込まない")

      let ok = try await send(server, method: "POST", path: "/upload", headers: Self.pinHeader.merging(["X-Filename": "small.mp4"]) { $1 }, body: "0123456789")
      XCTAssertEqual(ok.status, 200, "ちょうど上限は受け付ける")
    }
  }

  func testUploadRequiresPIN() async throws {
    try await withServer { server in
      _ = seedLibrary(server)
      let reply = try await send(server, method: "POST", path: "/upload", headers: ["X-Filename": "clip.mp4"], body: "x")
      XCTAssertEqual(reply.status, 401)
      XCTAssertTrue(server.media.calls.value.isEmpty)
    }
  }
}
