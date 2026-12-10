import MediaServerKit
import XCTest

final class RangeHeaderTests: XCTestCase {
  func testFullRangeFromStart() {
    let range = RangeHeader.parse("bytes=0-", totalSize: 1000)
    XCTAssertEqual(range?.0, 0)
    XCTAssertEqual(range?.1, 999)
  }

  func testExplicitRange() {
    let range = RangeHeader.parse("bytes=100-199", totalSize: 1000)
    XCTAssertEqual(range?.0, 100)
    XCTAssertEqual(range?.1, 199)
  }

  func testEndClampedToTotalSize() {
    let range = RangeHeader.parse("bytes=900-5000", totalSize: 1000)
    XCTAssertEqual(range?.0, 900)
    XCTAssertEqual(range?.1, 999)
  }

  func testRejectsNonBytesUnit() {
    XCTAssertNil(RangeHeader.parse("items=0-1", totalSize: 1000))
  }

  func testRejectsZeroTotalSize() {
    XCTAssertNil(RangeHeader.parse("bytes=0-", totalSize: 0))
  }

  func testRejectsInvertedRange() {
    XCTAssertNil(RangeHeader.parse("bytes=500-100", totalSize: 1000))
  }

  // MARK: - 末尾から数える範囲（bytes=-N）

  func testSuffixRangeMeansTheLastBytes() {
    // bytes=-100 は「最後の 100 バイト」。以前は 100 バイト目以降として返していた
    let range = RangeHeader.parse("bytes=-100", totalSize: 1000)
    XCTAssertEqual(range?.0, 900)
    XCTAssertEqual(range?.1, 999)
  }

  func testSuffixRangeLongerThanTheFileMeansTheWholeFile() {
    let range = RangeHeader.parse("bytes=-5000", totalSize: 1000)
    XCTAssertEqual(range?.0, 0)
    XCTAssertEqual(range?.1, 999)
    let exact = RangeHeader.parse("bytes=-1000", totalSize: 1000)
    XCTAssertEqual(exact?.0, 0)
    XCTAssertEqual(exact?.1, 999)
  }

  func testSuffixRangeOfOneByteIsTheLastByte() {
    let range = RangeHeader.parse("bytes=-1", totalSize: 1000)
    XCTAssertEqual(range?.0, 999)
    XCTAssertEqual(range?.1, 999)
  }

  func testZeroLengthSuffixIsRejected() {
    XCTAssertNil(RangeHeader.parse("bytes=-0", totalSize: 1000))
  }

  // MARK: - 境界

  func testLastByteCanBeRequestedAlone() {
    let range = RangeHeader.parse("bytes=999-999", totalSize: 1000)
    XCTAssertEqual(range?.0, 999)
    XCTAssertEqual(range?.1, 999)
    let open = RangeHeader.parse("bytes=999-", totalSize: 1000)
    XCTAssertEqual(open?.0, 999)
    XCTAssertEqual(open?.1, 999)
  }

  func testStartAtOrBeyondTheEndIsRejected() {
    XCTAssertNil(RangeHeader.parse("bytes=1000-", totalSize: 1000))
    XCTAssertNil(RangeHeader.parse("bytes=1000-1500", totalSize: 1000))
    XCTAssertNil(RangeHeader.parse("bytes=5000-", totalSize: 1000))
  }

  func testSingleByteFile() {
    let range = RangeHeader.parse("bytes=0-0", totalSize: 1)
    XCTAssertEqual(range?.0, 0)
    XCTAssertEqual(range?.1, 0)
    XCTAssertNil(RangeHeader.parse("bytes=1-", totalSize: 1))
  }

  // MARK: - 解釈できないもの（Range を無視して全体を返す）

  func testMultipleRangesAreNotTreatedAsASingleRange() {
    // 以前は，0-1,5-9 の「1,5」を数として読めず，終端 0 の 1 バイトとして返していた
    XCTAssertNil(RangeHeader.parse("bytes=0-1,5-9", totalSize: 1000))
    XCTAssertNil(RangeHeader.parse("bytes=0-1, 5-9", totalSize: 1000))
    XCTAssertNil(RangeHeader.parse("bytes=-100,0-5", totalSize: 1000))
  }

  func testNonNumericValuesAreRejected() {
    // 以前は，0-abc の「abc」を 0 として，先頭の 1 バイトとして返していた
    XCTAssertNil(RangeHeader.parse("bytes=0-abc", totalSize: 1000))
    XCTAssertNil(RangeHeader.parse("bytes=abc-", totalSize: 1000))
    XCTAssertNil(RangeHeader.parse("bytes=-abc", totalSize: 1000))
    XCTAssertNil(RangeHeader.parse("bytes=1.5-3", totalSize: 1000))
    XCTAssertNil(RangeHeader.parse("bytes=+1-3", totalSize: 1000))
    XCTAssertNil(RangeHeader.parse("bytes=1-2-3", totalSize: 1000))
  }

  func testIncompleteHeadersAreRejected() {
    XCTAssertNil(RangeHeader.parse("", totalSize: 1000))
    XCTAssertNil(RangeHeader.parse("bytes", totalSize: 1000))
    XCTAssertNil(RangeHeader.parse("bytes=", totalSize: 1000))
    XCTAssertNil(RangeHeader.parse("bytes=-", totalSize: 1000))
    XCTAssertNil(RangeHeader.parse("bytes=5", totalSize: 1000))
    XCTAssertNil(RangeHeader.parse("0-5", totalSize: 1000))
  }

  func testNumbersTooLargeForTheTypeAreRejected() {
    XCTAssertNil(RangeHeader.parse("bytes=99999999999999999999-", totalSize: 1000))
    XCTAssertNil(RangeHeader.parse("bytes=0-99999999999999999999", totalSize: 1000))
  }

  func testUnitIsCaseInsensitiveAndSurroundingSpacesAreIgnored() {
    let range = RangeHeader.parse("  Bytes=10-19  ", totalSize: 1000)
    XCTAssertEqual(range?.0, 10)
    XCTAssertEqual(range?.1, 19)
    XCTAssertNil(RangeHeader.parse("BYTESX=10-19", totalSize: 1000))
  }

  func testVeryLargeFilesAreHandledWithoutOverflow() {
    // 数 TB のファイルでも，末尾の計算が桁あふれしない
    let total: UInt64 = 8 * 1024 * 1024 * 1024 * 1024
    let range = RangeHeader.parse("bytes=-1024", totalSize: total)
    XCTAssertEqual(range?.0, total - 1024)
    XCTAssertEqual(range?.1, total - 1)
  }
}
