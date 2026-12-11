import XCTest

@testable import MediaServerKit

final class DiagnosticsAnonymizerTests: XCTestCase {
  private let home = "/Users/alice"

  private func anonymize(_ text: String) -> String {
    DiagnosticsAnonymizer.anonymize(text, homeDirectory: home)
  }

  func testHomeDirectoryBecomesTilde() {
    XCTAssertEqual(anonymize("/Users/alice/Movies/x"), "~/Movies/x")
  }

  func testOtherUsersPathsAreHiddenToo() {
    XCTAssertEqual(anonymize("/Users/bob/Library/Logs"), "/Users/<user>/Library/Logs")
  }

  func testLastIPv4OctetIsMaskedButTheNetworkStays() {
    XCTAssertEqual(anonymize("192.168.0.57 GET /albums"), "192.168.0.x GET /albums")
    XCTAssertEqual(anonymize("10.1.2.3, 172.16.254.1"), "10.1.2.x, 172.16.254.x")
  }

  /// 版数や時刻は，IP と取り違えて壊さない．
  func testVersionsAndTimesAreLeftAlone() {
    let text = "ArkServer 1.0.5 at 2026-12-10T11:30:37.782Z build 256"
    XCTAssertEqual(anonymize(text), text)
  }

  func testIPv6IsReplacedEntirely() {
    XCTAssertEqual(anonymize("from fe80::1%en0 GET"), "from <ipv6> GET")
    XCTAssertEqual(anonymize("from ::1 ok"), "from <ipv6> ok")
    XCTAssertEqual(anonymize("2001:db8::8a2e:370:7334 x"), "<ipv6> x")
    XCTAssertEqual(anonymize("2001:0db8:85a3:0000:0000:8a2e:0370:7334"), "<ipv6>")
  }

  func testPINIsRedactedInQueryAndHeader() {
    XCTAssertEqual(anonymize("GET /video/1?pin=123456&q=1080p"), "GET /video/1?pin=<redacted>&q=1080p")
    XCTAssertEqual(anonymize("X-Auth-PIN: 123456"), "X-Auth-PIN: <redacted>")
  }

  func testTailKeepsTheLastLines() {
    XCTAssertEqual(DiagnosticsAnonymizer.tail("a\nb\nc\nd\n", maxLines: 2), "c\nd\n")
    XCTAssertEqual(DiagnosticsAnonymizer.tail("a\nb\n", maxLines: 5), "a\nb\n")
    XCTAssertEqual(DiagnosticsAnonymizer.tail("a\nb", maxLines: 5), "a\nb")
    XCTAssertEqual(DiagnosticsAnonymizer.tail("a\nb\n", maxLines: 0), "")
    XCTAssertEqual(DiagnosticsAnonymizer.tail("", maxLines: 3), "")
  }
}

final class DiagnosticsReportTests: XCTestCase {
  private func info(free: Int64? = 50 << 30) -> DiagnosticsInfo {
    DiagnosticsInfo(
      generatedAt: Date(timeIntervalSince1970: 1_700_000_000), appVersion: "1.0.5", appBuild: "1",
      bundleIdentifier: "hr.AllServerForMac", osVersion: "macOS 26.1", architecture: "arm64",
      physicalMemoryBytes: 16 << 30, serverEngine: "hummingbird", isServerRunning: true, isAuthEnabled: true,
      library: .readOnly, videoCount: 12, photoCount: 3, albumCount: 4, trashCount: 1,
      storage: [.init(name: "動画", bytes: 3 << 30), .init(name: "サムネイル", bytes: 5 << 20)],
      freeDiskBytes: free)
  }

  func testReportListsTheAppEnvironmentServerLibraryAndStorage() {
    let text = DiagnosticsReport.text(info())
    for expected in [
      "バージョン: 1.0.5 (1)", "macOS: macOS 26.1", "アーキテクチャ: arm64", "メモリ: 16.00 GiB",
      "エンジン: hummingbird", "稼働中: はい", "PIN 認証: 有効", "状態: readOnly",
      "動画: 12 件", "画像: 3 件", "アルバム: 4 件", "ゴミ箱: 1 件",
      "動画: 3.00 GiB", "サムネイル: 5.0 MiB", "空き容量: 50.00 GiB",
    ] {
      XCTAssertTrue(text.contains(expected), "\(expected) が無い:\n\(text)")
    }
  }

  func testReportFlagsLowAndUnknownDisk() {
    XCTAssertTrue(DiagnosticsReport.text(info(free: 100 << 20)).contains("（空きが少ない）"))
    XCTAssertTrue(DiagnosticsReport.text(info(free: nil)).contains("空き容量: 不明"))
  }

  /// レポートには PIN や URL のような項目自体が無い．
  func testReportHasNoPINOrURLField() {
    let text = DiagnosticsReport.text(info()).lowercased()
    XCTAssertFalse(text.contains("http"))
    XCTAssertFalse(text.contains("pin:"))
  }
}
