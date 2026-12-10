import Foundation
import Testing
@testable import ArkServer

/// 1 本の動画のプロキシを消すとき，ほかの動画のプロキシまで消えないこと（#86）。
@MainActor
struct ProxyDeletionTests {
  private func makeLibrary() throws -> (LibraryViewModel, URL) {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("ProxyDeletionTests-\(UUID().uuidString)", isDirectory: true)
    let library = LibraryViewModel(storageEnvironment: LibraryStorageEnvironment(
      moviesDirectory: { root.appendingPathComponent("Movies", isDirectory: true) },
      downloadsDirectory: { root.appendingPathComponent("Downloads", isDirectory: true) },
      createDirectory: { try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true) }
    ))
    return (library, root)
  }

  private func touch(_ name: String, in library: LibraryViewModel) throws {
    try Data("x".utf8).write(to: library.proxyStorageURL.appendingPathComponent(name))
  }

  private func proxyNames(_ library: LibraryViewModel) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: library.proxyStorageURL.path).sorted()
  }

  @Test func deletesOnlyTheRequestedVideosProxies() throws {
    let (library, root) = try makeLibrary()
    defer { try? FileManager.default.removeItem(at: root) }
    let target = UUID().uuidString, other = UUID().uuidString
    try touch("\(target)_540p.mp4", in: library)
    try touch("\(target)_1080p.mp4", in: library)
    try touch("\(other)_540p.mp4", in: library)

    #expect(library.deleteProxies(videoID: target) == 2)
    #expect(try proxyNames(library) == ["\(other)_540p.mp4"])
  }

  @Test func leavesUnrelatedFilesAndNeverMatchesAPartialID() throws {
    let (library, root) = try makeLibrary()
    defer { try? FileManager.default.removeItem(at: root) }
    let target = UUID().uuidString
    try touch("\(target)_540p.mp4", in: library)
    try touch("\(target)_540p.mp4.tmp", in: library)
    try touch("notes.txt", in: library)
    try touch("\(target.dropLast())_540p.mp4", in: library)

    #expect(library.deleteProxies(videoID: target) == 1)
    #expect(try proxyNames(library).count == 3)
    #expect(library.deleteProxies(videoID: "") == 0)
  }

  @Test func matchesTheIDRegardlessOfCase() throws {
    let (library, root) = try makeLibrary()
    defer { try? FileManager.default.removeItem(at: root) }
    let id = UUID().uuidString
    try touch("\(id)_540p.mp4", in: library)

    #expect(library.deleteProxies(videoID: id.lowercased()) == 1)
    #expect(try proxyNames(library).isEmpty)
  }

  @Test func keepsAProxyThatIsStillBeingGenerated() throws {
    let (library, root) = try makeLibrary()
    defer { try? FileManager.default.removeItem(at: root) }
    let id = UUID().uuidString
    try touch("\(id)_540p.mp4", in: library)
    try touch("\(id)_1080p.mp4", in: library)
    // 540p は生成中（書き込み中のファイルを壊さない）
    library.proxyProgressMap["\(id)_540p"] = 0.4

    #expect(library.deleteProxies(videoID: id) == 1)
    #expect(try proxyNames(library) == ["\(id)_540p.mp4"])
  }

  @Test func doesNothingWhenThereIsNothingToDelete() throws {
    let (library, root) = try makeLibrary()
    defer { try? FileManager.default.removeItem(at: root) }
    #expect(library.deleteProxies(videoID: UUID().uuidString) == 0)
  }
}
