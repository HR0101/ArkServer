import XCTest

@testable import MediaServerKit

final class HealthTests: XCTestCase {
  private let gib: Int64 = 1_073_741_824

  func testHealthyLibraryWithEnoughDiskIsOK() {
    let report = HealthEvaluator.evaluate(library: .ready, freeDiskBytes: 50 * gib, uptime: 120)
    XCTAssertEqual(report.status, .ok)
    XCTAssertFalse(report.lowDisk)
    XCTAssertEqual(HealthEvaluator.httpStatusCode(for: report), 200)
  }

  func testLowDiskIsDegradedButStillAnswers200() {
    let report = HealthEvaluator.evaluate(library: .ready, freeDiskBytes: gib - 1, uptime: 1)
    XCTAssertEqual(report.status, .degraded)
    XCTAssertTrue(report.lowDisk)
    XCTAssertEqual(HealthEvaluator.httpStatusCode(for: report), 200)
  }

  func testDiskExactlyAtTheLimitIsNotLow() {
    XCTAssertFalse(HealthEvaluator.evaluate(library: .ready, freeDiskBytes: gib, uptime: 0).lowDisk)
  }

  func testUnknownDiskSpaceIsNotTreatedAsLow() {
    let report = HealthEvaluator.evaluate(library: .ready, freeDiskBytes: nil, uptime: 0)
    XCTAssertEqual(report.status, .ok)
    XCTAssertFalse(report.lowDisk)
    XCTAssertNil(report.freeDiskBytes)
  }

  func testReadOnlyLibraryIsDegraded() {
    let report = HealthEvaluator.evaluate(library: .readOnly, freeDiskBytes: 50 * gib, uptime: 0)
    XCTAssertEqual(report.status, .degraded)
    XCTAssertEqual(HealthEvaluator.httpStatusCode(for: report), 200)
  }

  /// ライブラリを使えないときだけ 503．ディスクが十分でも変わらない．
  func testFailedLibraryIsAnErrorWith503() {
    let report = HealthEvaluator.evaluate(library: .failed, freeDiskBytes: 50 * gib, uptime: 0)
    XCTAssertEqual(report.status, .error)
    XCTAssertEqual(HealthEvaluator.httpStatusCode(for: report), 503)
  }

  func testNegativeUptimeIsClampedToZero() {
    XCTAssertEqual(HealthEvaluator.evaluate(library: .ready, freeDiskBytes: nil, uptime: -3).uptime, 0)
  }

  /// 認証なしの本文は状態の 1 値だけで，ディスク容量・稼働時間・ライブラリの内訳を漏らさない．
  func testSummaryRevealsOnlyTheStatus() throws {
    let report = HealthEvaluator.evaluate(library: .failed, freeDiskBytes: 123, uptime: 99)
    let summary = String(decoding: HealthEvaluator.summaryJSON(report), as: UTF8.self)
    XCTAssertEqual(summary, #"{"status":"error"}"#)
    XCTAssertFalse(summary.contains("123"))
    XCTAssertFalse(summary.contains("99"))
  }

  func testDetailIncludesEveryField() throws {
    let report = HealthEvaluator.evaluate(library: .readOnly, freeDiskBytes: 5 * gib, uptime: 42)
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: HealthEvaluator.detailJSON(report)) as? [String: Any])
    XCTAssertEqual(object["status"] as? String, "degraded")
    XCTAssertEqual(object["uptime"] as? Int, 42)
    XCTAssertEqual(object["library"] as? String, "readOnly")
    XCTAssertEqual(object["freeDiskBytes"] as? Int64, 5 * gib)
    XCTAssertEqual(object["lowDisk"] as? Bool, false)
  }

  func testDetailOmitsFreeDiskWhenUnknown() throws {
    let report = HealthEvaluator.evaluate(library: .ready, freeDiskBytes: nil, uptime: 1)
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: HealthEvaluator.detailJSON(report)) as? [String: Any])
    XCTAssertNil(object["freeDiskBytes"])
  }
}
