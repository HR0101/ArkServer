import Foundation
import XCTest

@testable import ArkServer

/// ログ出力の方針を守るテスト．アクセスログの配線は HummingbirdServerTests が確かめる．
final class AccessLoggingTests: XCTestCase {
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
