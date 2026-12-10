import XCTest

@testable import MediaServerKit

final class AccessLogFormatterTests: XCTestCase {
  private func record(
    ip: String = "192.168.0.5", method: String = "GET", target: String, status: Int = 200, ms: Int = 12
  ) -> AccessLogRecord {
    AccessLogRecord(
      date: Date(timeIntervalSince1970: 1_700_000_000.125), clientIP: ip, method: method,
      target: target, status: status, durationMilliseconds: ms)
  }

  func testLineHasTimestampIPMethodPathStatusAndDuration() {
    let line = AccessLogFormatter.line(for: record(target: "/albums"))
    XCTAssertEqual(line, "2023-11-14T22:13:20.125Z 192.168.0.5 GET /albums 200 12ms")
  }

  /// `?pin=` で渡された PIN が，ログファイルに残ってはいけない．
  func testQueryIsNeverLogged() {
    let line = AccessLogFormatter.line(for: record(target: "/thumbnail/ABC?pin=123456&time=3"))
    XCTAssertTrue(line.contains(" /thumbnail/ABC "))
    XCTAssertFalse(line.contains("123456"))
    XCTAssertFalse(line.contains("pin"))
  }

  func testFragmentIsDropped() {
    XCTAssertEqual(AccessLogFormatter.path(from: "/video/1#t=5"), "/video/1")
  }

  /// リクエストに改行を混ぜて，偽のログ行を作らせない．
  func testControlCharactersCannotForgeALogLine() {
    let hostile = "/x%0A\n2023-11-14T22:13:20.123Z 10.0.0.1 GET /admin 200 1ms\r"
    let line = AccessLogFormatter.line(for: record(method: "GET\nPOST", target: hostile))
    XCTAssertFalse(line.contains("\n"))
    XCTAssertFalse(line.contains("\r"))
    XCTAssertEqual(line.split(separator: " ").count, 6, "空白で区切った項目は 6 つのまま: \(line)")
  }

  func testSpacesAndNonASCIIAreEncoded() {
    XCTAssertEqual(AccessLogFormatter.path(from: "/a b/日本"), "/a%20b/%E6%97%A5%E6%9C%AC")
  }

  func testLongPathIsTruncated() {
    let path = AccessLogFormatter.path(from: "/" + String(repeating: "a", count: 5_000))
    XCTAssertLessThanOrEqual(path.count, AccessLogFormatter.maxPathLength + 3)
    XCTAssertTrue(path.hasSuffix("..."))
  }

  func testEmptyTargetBecomesDash() {
    XCTAssertEqual(AccessLogFormatter.path(from: ""), "-")
    XCTAssertEqual(AccessLogFormatter.path(from: "?pin=1"), "-")
  }

  func testOddIPAndMethodAreNeutralised() {
    let line = AccessLogFormatter.line(for: record(ip: "1.2.3.4 evil", method: "", target: "/"))
    XCTAssertTrue(line.contains(" 1.2.3.4?evil "))
    XCTAssertTrue(line.contains(" - / "))
  }

  func testIPv6AndNegativeDuration() {
    let line = AccessLogFormatter.line(for: record(ip: "fe80::1%en0", target: "/", ms: -5))
    XCTAssertTrue(line.contains(" fe80::1%en0 "))
    XCTAssertTrue(line.hasSuffix(" 0ms"))
  }
}

final class RotatingLogFileTests: XCTestCase {
  private var directory: URL!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("rotating-log-\(UUID().uuidString)", isDirectory: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: directory)
  }

  private func contents(_ url: URL) -> String {
    (try? String(contentsOf: url, encoding: .utf8)) ?? "<なし>"
  }

  func testAppendsLinesInOrder() {
    let log = RotatingLogFile(directory: directory, baseName: "access.log", maxBytes: 10_000, generations: 2)
    log.append("one")
    log.append("two")
    log.flush()
    XCTAssertEqual(contents(log.currentURL), "one\ntwo\n")
  }

  func testFileIsOwnerOnly() throws {
    let log = RotatingLogFile(directory: directory, baseName: "access.log", maxBytes: 10_000, generations: 2)
    log.append("x")
    log.flush()
    let file = try FileManager.default.attributesOfItem(atPath: log.currentURL.path)
    XCTAssertEqual(file[.posixPermissions] as? Int, 0o600)
    let folder = try FileManager.default.attributesOfItem(atPath: directory.path)
    XCTAssertEqual(folder[.posixPermissions] as? Int, 0o700)
  }

  func testRotatesWhenTheLimitWouldBeExceeded() {
    // 1 行 10 バイト（9 文字 + 改行）．3 行で 30 バイト．
    let log = RotatingLogFile(directory: directory, baseName: "access.log", maxBytes: 30, generations: 2)
    for index in 1...4 { log.append("line-000\(index)") }
    log.flush()
    XCTAssertEqual(contents(log.generationURL(1)), "line-0001\nline-0002\nline-0003\n")
    XCTAssertEqual(contents(log.currentURL), "line-0004\n")
  }

  func testKeepsOnlyTheConfiguredNumberOfGenerations() {
    let log = RotatingLogFile(directory: directory, baseName: "access.log", maxBytes: 10, generations: 2)
    // 1 行ごとに回る．最後の 3 行だけが残る（現在 + 2 世代）．
    for index in 1...6 { log.append("line-000\(index)") }
    log.flush()
    XCTAssertEqual(contents(log.currentURL), "line-0006\n")
    XCTAssertEqual(contents(log.generationURL(1)), "line-0005\n")
    XCTAssertEqual(contents(log.generationURL(2)), "line-0004\n")
    XCTAssertFalse(FileManager.default.fileExists(atPath: log.generationURL(3).path))
  }

  func testZeroGenerationsKeepsOnlyTheCurrentFile() {
    let log = RotatingLogFile(directory: directory, baseName: "access.log", maxBytes: 10, generations: 0)
    for index in 1...3 { log.append("line-000\(index)") }
    log.flush()
    XCTAssertEqual(contents(log.currentURL), "line-0003\n")
    XCTAssertFalse(FileManager.default.fileExists(atPath: log.generationURL(1).path))
  }

  func testOversizedSingleLineStillGetsWritten() {
    let log = RotatingLogFile(directory: directory, baseName: "access.log", maxBytes: 5, generations: 1)
    log.append("this line is longer than the limit")
    log.flush()
    XCTAssertEqual(contents(log.currentURL), "this line is longer than the limit\n")
  }

  func testReopeningContinuesAfterExistingContentAndCountsItsSize() {
    let first = RotatingLogFile(directory: directory, baseName: "access.log", maxBytes: 30, generations: 1)
    first.append("line-0001")
    first.append("line-0002")
    first.close()
    let second = RotatingLogFile(directory: directory, baseName: "access.log", maxBytes: 30, generations: 1)
    second.append("line-0003")  // ここまでで 30 バイトちょうど
    second.append("line-0004")  // 超えるので回る
    second.flush()
    XCTAssertEqual(contents(second.generationURL(1)), "line-0001\nline-0002\nline-0003\n")
    XCTAssertEqual(contents(second.currentURL), "line-0004\n")
  }

  func testWriteFailureIsReportedOnceAndRecovers() throws {
    // ログの置き場所に同名のファイルがあって，フォルダを作れない状態にする．
    try Data("not a folder".utf8).write(to: directory)
    let log = RotatingLogFile(directory: directory, baseName: "access.log", maxBytes: 100, generations: 1)
    let failures = FailureCounter()
    log.onFailure = { _ in failures.increment() }

    log.append("lost-1")
    log.append("lost-2")
    log.flush()
    XCTAssertEqual(failures.value, 1, "連続した失敗でも，通知は 1 回だけ")

    // 置き場所が直ったら，次の書き込みから続きが書ける．
    try FileManager.default.removeItem(at: directory)
    log.append("recovered")
    log.flush()
    XCTAssertEqual(contents(log.currentURL), "recovered\n")
    XCTAssertEqual(failures.value, 1)
  }

  func testConcurrentAppendsKeepEveryLineIntact() {
    let log = RotatingLogFile(directory: directory, baseName: "access.log", maxBytes: 1_000_000, generations: 1)
    DispatchQueue.concurrentPerform(iterations: 200) { index in
      log.append("line-\(index)")
    }
    log.flush()
    let lines = contents(log.currentURL).split(separator: "\n")
    XCTAssertEqual(lines.count, 200)
    XCTAssertEqual(Set(lines).count, 200)
  }
}

private final class FailureCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var count = 0
  var value: Int { lock.withLock { count } }
  func increment() { lock.withLock { count += 1 } }
}
