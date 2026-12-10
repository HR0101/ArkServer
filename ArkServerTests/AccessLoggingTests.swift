import Foundation
import MediaServerKit
import Swifter
import XCTest

@testable import ArkServer

/// アクセスログ（Swifter 版の配線）と，ログ出力の方針を守るテスト．
final class AccessLoggingTests: XCTestCase {
  private final class Collector: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [AccessLogRecord] = []
    var records: [AccessLogRecord] { lock.withLock { items } }
    func add(_ record: AccessLogRecord) { lock.withLock { items.append(record) } }
  }

  private func get(_ port: Int, _ path: String) async throws -> Int {
    let url = URL(string: "http://127.0.0.1:\(port)\(path)")!
    let (_, response) = try await URLSession.shared.data(from: url)
    return (response as? HTTPURLResponse)?.statusCode ?? -1
  }

  /// ミドルウェアが返す応答や，ルートが無いときの 404 も含めて，結果が記録される。
  func testSwifterServerRecordsEveryRequestIncludingMiddlewareAndNotFound() async throws {
    let collector = Collector()
    let server = AccessLoggingHttpServer(record: { collector.add($0) })
    server["/ok"] = { _ in .ok(.text("ok")) }
    server.middleware.append { request in
      request.path == "/blocked" ? .raw(403, "Forbidden", nil, nil) : nil
    }
    try server.start(0, forceIPv4: true)
    defer { server.stop() }
    let port = Int(try server.port())

    let ok = try await get(port, "/ok?pin=123456")
    let blocked = try await get(port, "/blocked")
    let missing = try await get(port, "/missing")
    XCTAssertEqual([ok, blocked, missing], [200, 403, 404])

    let records = collector.records
    XCTAssertEqual(records.map(\.status), [200, 403, 404])
    XCTAssertEqual(records.map(\.method), ["GET", "GET", "GET"])
    XCTAssertEqual(records.map(\.clientIP), ["127.0.0.1", "127.0.0.1", "127.0.0.1"])
    // クエリ（?pin=）は，記録された行に残らない。
    XCTAssertFalse(records.map { AccessLogFormatter.line(for: $0) }.joined().contains("123456"))
    XCTAssertTrue(records.allSatisfy { $0.durationMilliseconds >= 0 })
  }

  /// ログ出力は OSLog（`AppLog`）に統一する。`print` を戻すと，リリースビルドでの調査ができなくなる。
  func testNoPrintStatementsInAppSources() throws {
    let sourcesRoot = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appendingPathComponent("ArkServer", isDirectory: true)
    let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: sourcesRoot, includingPropertiesForKeys: nil))
    var offenders: [String] = []
    for case let url as URL in enumerator where url.pathExtension == "swift" {
      let text = try String(contentsOf: url, encoding: .utf8)
      for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("//") { continue }
        // `print(` を，別の識別子の一部（sprint( や .print( など）や，文字列の中と取り違えない。
        if trimmed.range(of: #"(^|[^A-Za-z0-9_."])print\("#, options: .regularExpression) != nil {
          offenders.append("\(url.lastPathComponent):\(index + 1)")
        }
      }
    }
    XCTAssertEqual(offenders, [], "print ではなく AppLog の Logger を使う")
  }
}
