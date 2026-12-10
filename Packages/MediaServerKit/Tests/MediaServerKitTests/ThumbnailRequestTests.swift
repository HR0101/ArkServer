import MediaServerKit
import XCTest

final class ThumbnailRequestTests: XCTestCase {

    func testMissingTimeMeansNoTimeSpecified() {
        XCTAssertEqual(ThumbnailRequest.parseTime(nil, duration: 120), .none)
    }

    func testInvalidValuesAreRejected() {
        // NaN・無限大・負数・数値でない文字列は，クラッシュさせずに「不正」として扱う．
        for raw in ["nan", "NaN", "inf", "-inf", "infinity", "-1", "-0.5", "abc", "", "1e999"] {
            XCTAssertEqual(ThumbnailRequest.parseTime(raw, duration: 120), .invalid, "\(raw) は不正のはず")
        }
    }

    func testTimeIsQuantizedToWholeSeconds() {
        XCTAssertEqual(ThumbnailRequest.parseTime("0", duration: 120), .seconds(0))
        XCTAssertEqual(ThumbnailRequest.parseTime("12.0", duration: 120), .seconds(12))
        XCTAssertEqual(ThumbnailRequest.parseTime("12.999", duration: 120), .seconds(12))
        XCTAssertEqual(ThumbnailRequest.parseTime("12.001", duration: 120), .seconds(12))
    }

    func testTimeIsClampedToDuration() {
        XCTAssertEqual(ThumbnailRequest.parseTime("500", duration: 120.7), .seconds(120))
        XCTAssertEqual(ThumbnailRequest.parseTime("1e12", duration: 120), .seconds(120))
    }

    func testUnknownDurationFallsBackToSafetyLimit() {
        XCTAssertEqual(ThumbnailRequest.parseTime("999999", duration: 0), .seconds(ThumbnailRequest.maxSeconds))
        XCTAssertEqual(ThumbnailRequest.parseTime("999999", duration: .nan), .seconds(ThumbnailRequest.maxSeconds))
    }

    func testMillisecondsConversionDoesNotOverflowForValidInput() {
        XCTAssertEqual(ThumbnailRequest.milliseconds(of: 12), 12_000)
        XCTAssertEqual(ThumbnailRequest.milliseconds(of: ThumbnailRequest.maxSeconds), 86_400_000)
    }

    func testOnlyBoundedNumberOfDistinctNamesPerVideo() {
        // 1 時間の動画で，どんな小数を送っても，作られるキャッシュ名は 3601 種類以内．
        var names = Set<Int>()
        for index in 0..<50_000 {
            let raw = String(Double(index) * 0.0731)
            if case let .seconds(value) = ThumbnailRequest.parseTime(raw, duration: 3_600) {
                names.insert(ThumbnailRequest.milliseconds(of: value))
            }
        }
        XCTAssertLessThanOrEqual(names.count, 3_601)
    }
}

final class ThumbnailCachePrunerTests: XCTestCase {

    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("ThumbnailCachePrunerTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeFile(_ name: String, age: TimeInterval) throws {
        let url = directory.appendingPathComponent(name)
        try Data([0xFF]).write(to: url)
        let date = Date(timeIntervalSinceNow: -age)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }

    private func names() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
    }

    func testRemovesOldestTimedThumbnailsOverTheLimit() throws {
        let id = UUID().uuidString
        try makeFile("\(id)_t1000.jpg", age: 400)
        try makeFile("\(id)_t2000.jpg", age: 300)
        try makeFile("\(id)_t3000.jpg", age: 200)
        try makeFile("\(id)_t4000.jpg", age: 100)

        let removed = ThumbnailCachePruner.pruneTimedThumbnails(in: directory, maxCount: 2)

        XCTAssertEqual(removed, 2)
        XCTAssertEqual(try names(), ["\(id)_t3000.jpg", "\(id)_t4000.jpg"])
    }

    func testDoesNothingUnderTheLimit() throws {
        try makeFile("\(UUID().uuidString)_t1000.jpg", age: 10)
        XCTAssertEqual(ThumbnailCachePruner.pruneTimedThumbnails(in: directory, maxCount: 5), 0)
        XCTAssertEqual(try names().count, 1)
    }

    func testNeverTouchesOtherThumbnailKinds() throws {
        let id = UUID().uuidString
        try makeFile("\(id).jpg", age: 900)
        try makeFile("\(id)_original.jpg", age: 900)
        try makeFile("\(id)_fit1200.jpg", age: 900)
        try makeFile("\(id)_t1000.jpg", age: 100)
        try makeFile("\(id)_t2000.jpg", age: 50)

        ThumbnailCachePruner.pruneTimedThumbnails(in: directory, maxCount: 0)

        XCTAssertEqual(try names(), ["\(id).jpg", "\(id)_original.jpg", "\(id)_fit1200.jpg"])
    }

    func testMissingDirectoryIsHarmless() {
        let missing = directory.appendingPathComponent("nope")
        XCTAssertEqual(ThumbnailCachePruner.pruneTimedThumbnails(in: missing, maxCount: 1), 0)
    }
}
