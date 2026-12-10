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

  /// テスト用の依存．アクセスログは `records` に溜める．
  private final class Fixture: @unchecked Sendable {
    let settings: LockedBox<ServerAuthSettings>
    let lockout = PINLockoutTracker()
    let records = LockedBox<[HBAccessRecord]>([])
    let engine = HummingbirdServerEngine()
    private(set) var port = 0

    init(authEnabled: Bool = true) {
      settings = LockedBox(ServerAuthSettings(
        authEnabled: authEnabled,
        pin: HummingbirdServerTests.testPIN,
        requirePINForDeletion: true
      ))
    }

    func start(extraAllowedHosts: Set<String> = []) async throws {
      let dependencies = HBServerDependencies(
        content: HBServerContent(page: "<html>ARK</html>", manifest: "{}", pwaIcon: Data([0x89, 0x50, 0x4E, 0x47])),
        authSettings: settings,
        lockout: lockout,
        extraAllowedHosts: extraAllowedHosts,
        status: { HBServerStatus(uptime: 42, maxUploadBytes: 1_000) },
        onAccess: { [records] record in records.value.append(record) }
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
    headers: [String: String] = [:]
  ) async throws -> Reply {
    let port = fixture.port
    var request = "\(method) \(path) HTTP/1.1\r\nHost: \(host)\r\nConnection: close\r\nContent-Length: 0\r\n"
    for (name, value) in headers { request += "\(name): \(value)\r\n" }
    request += "\r\n"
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
    extraAllowedHosts: Set<String> = [],
    _ body: (Fixture) async throws -> Void
  ) async throws {
    let fixture = Fixture(authEnabled: authEnabled)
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

  func testQueryPINIsIgnoredOnNonMediaRoutes() async throws {
    try await withServer { server in
      let reply = try await send(server, path: "/server/status?pin=\(Self.testPIN)")
      XCTAssertEqual(reply.status, 401, "?pin= はメディア取得（/thumbnail，/video）だけで有効")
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
}
