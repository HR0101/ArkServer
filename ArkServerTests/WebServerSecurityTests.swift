import Foundation
import Swifter
import XCTest
@testable import ArkServer

/// HTTP 応答に付けるセキュリティヘッダと，ログイン Cookie の属性の確認（Issue #76，#82）．
final class WebServerSecurityTests: XCTestCase {
  /// 応答の本文を溜めるだけの書き込み先．
  private final class BodyCollector: HttpResponseBodyWriter {
    var bytes: [UInt8] = []
    func write(_ file: String.File) throws {}
    func write(_ data: [UInt8]) throws { bytes.append(contentsOf: data) }
    func write(_ data: ArraySlice<UInt8>) throws { bytes.append(contentsOf: data) }
    func write(_ data: NSData) throws { bytes.append(contentsOf: [UInt8](data as Data)) }
    func write(_ data: Data) throws { bytes.append(contentsOf: data) }
  }

  private struct Unpacked {
    let status: Int
    let headers: [String: String]
    let body: [UInt8]
  }

  /// `.raw` に作り直された応答から，状態・ヘッダー・本文を取り出す．
  private func unpack(_ response: HttpResponse, file: StaticString = #filePath, line: UInt = #line) -> Unpacked? {
    guard case let .raw(code, _, headers, writer) = response else {
      XCTFail("`.raw` のはず: \(response)", file: file, line: line)
      return nil
    }
    let collector = BodyCollector()
    try? writer?(collector)
    return Unpacked(status: code, headers: headers ?? [:], body: collector.bytes)
  }

  private func assertSecurityHeaders(_ headers: [String: String], file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(headers["X-Content-Type-Options"], "nosniff", file: file, line: line)
    XCTAssertEqual(headers["X-Frame-Options"], "DENY", file: file, line: line)
    XCTAssertEqual(headers["Referrer-Policy"], "no-referrer", file: file, line: line)
    let csp = headers["Content-Security-Policy"] ?? ""
    XCTAssertTrue(csp.contains("default-src 'self'"), file: file, line: line)
    XCTAssertTrue(csp.contains("frame-ancestors 'none'"), file: file, line: line)
    XCTAssertTrue(csp.contains("object-src 'none'"), file: file, line: line)
  }

  func testRawResponseKeepsItsHeadersAndGainsSecurityHeaders() throws {
    let source = HttpResponse.raw(206, "Partial Content", ["Content-Type": "video/mp4", "Content-Length": "3"], { try $0.write([1, 2, 3]) })
    let result = try XCTUnwrap(unpack(ServerSecurityHeaders.secured(source)))
    XCTAssertEqual(result.status, 206)
    XCTAssertEqual(result.headers["Content-Type"], "video/mp4")
    XCTAssertEqual(result.headers["Content-Length"], "3")
    XCTAssertEqual(result.body, [1, 2, 3])
    assertSecurityHeaders(result.headers)
  }

  func testRouteSpecificHeaderWinsOverTheDefault() throws {
    let source = HttpResponse.raw(200, "OK", ["x-frame-options": "SAMEORIGIN"], nil)
    let result = try XCTUnwrap(unpack(ServerSecurityHeaders.secured(source)))
    XCTAssertEqual(result.headers["x-frame-options"], "SAMEORIGIN")
    XCTAssertNil(result.headers["X-Frame-Options"], "大文字小文字だけ違う同じヘッダーを二重に付けない")
  }

  func testHTMLResponseIsRebuiltWithLengthAndContentType() throws {
    let html = "<html>日本語</html>"
    let result = try XCTUnwrap(unpack(ServerSecurityHeaders.secured(.ok(.html(html)))))
    XCTAssertEqual(result.status, 200)
    XCTAssertEqual(result.headers["Content-Type"], "text/html; charset=utf-8")
    XCTAssertEqual(result.headers["Content-Length"], String(Array(html.utf8).count))
    XCTAssertEqual(String(decoding: result.body, as: UTF8.self), html)
    assertSecurityHeaders(result.headers)
  }

  func testDataResponseKeepsItsContentType() throws {
    let json = Data(#"{"a":1}"#.utf8)
    let result = try XCTUnwrap(unpack(ServerSecurityHeaders.secured(.ok(.data(json, contentType: "application/json")))))
    XCTAssertEqual(result.headers["Content-Type"], "application/json")
    XCTAssertEqual(result.body, [UInt8](json))
    assertSecurityHeaders(result.headers)
  }

  func testBadRequestKeepsStatusAndBody() throws {
    let result = try XCTUnwrap(unpack(ServerSecurityHeaders.secured(.badRequest(.text("Invalid time")))))
    XCTAssertEqual(result.status, 400)
    XCTAssertEqual(String(decoding: result.body, as: UTF8.self), "Invalid time")
    assertSecurityHeaders(result.headers)
  }

  func testBodylessResponsesGetZeroLengthAndHeaders() throws {
    for response in [HttpResponse.notFound, .internalServerError, .unauthorized, .forbidden] {
      let result = try XCTUnwrap(unpack(ServerSecurityHeaders.secured(response)))
      XCTAssertEqual(result.status, response.statusCode)
      XCTAssertEqual(result.headers["Content-Length"], "0")
      XCTAssertTrue(result.body.isEmpty)
      assertSecurityHeaders(result.headers)
    }
  }

  func testRedirectKeepsItsLocation() throws {
    let result = try XCTUnwrap(unpack(ServerSecurityHeaders.secured(.movedTemporarily("/next"))))
    XCTAssertEqual(result.status, 307)
    XCTAssertEqual(result.headers["Location"], "/next")
  }

  func testAuthCookieIsHttpOnlyAndSameSiteStrict() {
    let cookie = ServerViewModel.authCookie(pin: "123456")
    XCTAssertTrue(cookie.hasPrefix("pin=123456;"))
    XCTAssertTrue(cookie.contains("HttpOnly"))
    XCTAssertTrue(cookie.contains("SameSite=Strict"))
    XCTAssertTrue(cookie.contains("Path=/"))
  }

  func testAuthCookieEscapesUnsafeCharacters() {
    let cookie = ServerViewModel.authCookie(pin: "12;34 56")
    XCTAssertTrue(cookie.hasPrefix("pin=12%3B34%2056;"), cookie)
  }
}
