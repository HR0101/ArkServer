import Foundation
import Testing
@testable import ArkServer

/// 動画の配信で使う，固定バッファの送り出し(#103)。中身が正しく，バッファが 1 つで済み，失敗時に止まることを確かめる。
struct FileStreamingTests {
  /// 位置から値が決まる，長さ n のデータ(どこを読んだかが，中身から分かる)。
  private func pattern(_ count: Int) -> Data {
    Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ ($0 >> 8)) })
  }

  private func makeFile(_ data: Data) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("FileStreamingTests-\(UUID().uuidString).bin")
    try data.write(to: url)
    return url
  }

  /// 送り出した中身と，渡された塊の大きさを集める。
  private func collect(
    _ url: URL, start: UInt64, length: UInt64, chunkBytes: Int
  ) -> (data: Data, chunkSizes: [Int], sent: UInt64) {
    var data = Data()
    var sizes: [Int] = []
    let sent = FileStreaming.stream(path: url.path, start: start, length: length, chunkBytes: chunkBytes) { chunk in
      data.append(contentsOf: chunk)
      sizes.append(chunk.count)
    }
    return (data, sizes, sent)
  }

  @Test func streamsTheWholeFileInOrder() throws {
    let content = pattern(1000)
    let url = try makeFile(content)
    defer { try? FileManager.default.removeItem(at: url) }

    let result = collect(url, start: 0, length: UInt64(content.count), chunkBytes: 256)
    #expect(result.data == content)
    #expect(result.sent == 1000)
    // 256 + 256 + 256 + 232 に分かれる。1 回に渡す大きさは，指定を超えない
    #expect(result.chunkSizes == [256, 256, 256, 232])
  }

  @Test func streamsOnlyTheRequestedRange() throws {
    let content = pattern(1000)
    let url = try makeFile(content)
    defer { try? FileManager.default.removeItem(at: url) }

    // Range: bytes=100-399 に当たる
    let result = collect(url, start: 100, length: 300, chunkBytes: 128)
    #expect(result.data == content.subdata(in: 100..<400))
    #expect(result.sent == 300)
    #expect(result.chunkSizes == [128, 128, 44])
  }

  @Test func theLastByteAndASingleByteCanBeRead() throws {
    let content = pattern(500)
    let url = try makeFile(content)
    defer { try? FileManager.default.removeItem(at: url) }

    #expect(collect(url, start: 499, length: 1, chunkBytes: 64).data == content.subdata(in: 499..<500))
    #expect(collect(url, start: 0, length: 1, chunkBytes: 64).data == content.subdata(in: 0..<1))
  }

  @Test func aChunkLargerThanTheFileStillSendsEverythingOnce() throws {
    let content = pattern(100)
    let url = try makeFile(content)
    defer { try? FileManager.default.removeItem(at: url) }

    let result = collect(url, start: 0, length: 100, chunkBytes: 1_000_000)
    #expect(result.data == content)
    #expect(result.chunkSizes == [100])
  }

  @Test func theBufferIsReusedSoOnlyTheChunkSizeIsHeldAtATime() throws {
    // 大きなファイルでも，1 回に渡るのは chunkBytes 以下。全体を一度に読み込まない
    let size = 5 * 1024 * 1024
    let url = try makeFile(Data(count: size))
    defer { try? FileManager.default.removeItem(at: url) }

    var largest = 0
    var total = 0
    FileStreaming.stream(path: url.path, start: 0, length: UInt64(size), chunkBytes: 64 * 1024) { chunk in
      largest = max(largest, chunk.count)
      total += chunk.count
    }
    #expect(largest == 64 * 1024)
    #expect(total == size)
  }

  @Test func theDefaultChunkIsSmall() {
    #expect(FileStreaming.defaultChunkBytes == 256 * 1024)
  }

  @Test func stopsWhenTheDestinationFailsToWrite() throws {
    let url = try makeFile(pattern(1000))
    defer { try? FileManager.default.removeItem(at: url) }

    struct Disconnected: Error {}
    var calls = 0
    let sent = FileStreaming.stream(path: url.path, start: 0, length: 1000, chunkBytes: 100) { _ in
      calls += 1
      if calls == 3 { throw Disconnected() }
    }
    // 切断されたら，それ以上は読まない。失敗した塊は送れた数に入れない
    #expect(calls == 3)
    #expect(sent == 200)
  }

  @Test func stopsAtTheEndWhenTheFileIsShorterThanAsked() throws {
    // 配信の途中でファイルが短くなった場合: 読めた分だけで止まり，待ち続けない
    let url = try makeFile(pattern(250))
    defer { try? FileManager.default.removeItem(at: url) }

    let result = collect(url, start: 0, length: 1000, chunkBytes: 100)
    #expect(result.sent == 250)
    #expect(result.data.count == 250)
  }

  @Test func aMissingFileOrAnEmptyRequestSendsNothing() throws {
    var called = false
    let missing = FileStreaming.stream(path: "/nonexistent/\(UUID().uuidString)", start: 0, length: 100) { _ in called = true }
    #expect(missing == 0)
    #expect(!called)

    let url = try makeFile(pattern(10))
    defer { try? FileManager.default.removeItem(at: url) }
    #expect(FileStreaming.stream(path: url.path, start: 0, length: 0) { _ in called = true } == 0)
    #expect(FileStreaming.stream(path: url.path, start: 0, length: 10, chunkBytes: 0) { _ in called = true } == 0)
    #expect(!called)
  }

  @Test func theFileIsClosedAfterStreaming() throws {
    // 何度配信しても，ファイルディスクリプタが増え続けない(閉じ忘れの検出)
    let url = try makeFile(pattern(100))
    defer { try? FileManager.default.removeItem(at: url) }

    func openDescriptorCount() -> Int {
      (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? 0
    }
    let before = openDescriptorCount()
    for _ in 0..<300 {
      FileStreaming.stream(path: url.path, start: 0, length: 100) { _ in }
    }
    #expect(openDescriptorCount() <= before + 2)
  }
}
