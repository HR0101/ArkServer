import Foundation
import MediaServerKit
import XCTest
@testable import ArkServer

/// Swifter 版と Hummingbird 版が共有する API 層（検証と組み立て）の確認．
final class ServerAPITests: XCTestCase {
  private func video(_ name: String, trashed: Bool = false, mediaType: MediaType = .video) -> VideoItem {
    VideoItem(id: UUID(), originalFilename: name, internalFilename: name, duration: 5, importDate: Date(timeIntervalSince1970: 0), creationDate: nil, fileHash: "h", mediaType: mediaType, isInTrash: trashed)
  }

  private func jsonBody(_ response: APIResponse, file: StaticString = #filePath, line: UInt = #line) -> Data? {
    guard case .json(let data, _) = response else {
      XCTFail("JSON のはず: \(response)", file: file, line: line)
      return nil
    }
    return data
  }

  // MARK: - 同期

  func testSyncPutRejectsOversizedAndInvalidBodies() throws {
    let store = WebSyncStore(rootURL: URL(fileURLWithPath: NSTemporaryDirectory()), persistenceEnabled: false)
    let oversized = Data(repeating: 0x20, count: SyncAPI.maxBodyBytes + 1)
    guard case .payloadTooLarge = SyncAPI.put(store: store, body: oversized) else {
      return XCTFail("上限を超えたら 413")
    }
    guard case .badRequest = SyncAPI.put(store: store, body: Data("not json".utf8)) else {
      return XCTFail("JSON でなければ 400")
    }
    let atLimit = Data(repeating: 0x20, count: SyncAPI.maxBodyBytes)
    guard case .badRequest = SyncAPI.put(store: store, body: atLimit) else {
      return XCTFail("上限ちょうどは大きさでは断らない（中身が不正なので 400）")
    }
  }

  func testSyncGetIsNoStore() {
    let store = WebSyncStore(rootURL: URL(fileURLWithPath: NSTemporaryDirectory()), persistenceEnabled: false)
    guard case .json(_, let noStore) = SyncAPI.get(store: store) else { return XCTFail("JSON のはず") }
    XCTAssertTrue(noStore)
  }

  // MARK: - ライブラリ

  func testAlbumVideosOnlyListsMembersAndPrefersFirstCustomAlbum() throws {
    let a = video("a.mp4"), b = video("b.mp4"), c = video("c.mp4")
    let all = Album(id: UUID(), name: LibraryViewModel.allVideosAlbumName, videoIDs: [a.id, b.id, c.id], type: .video)
    let first = Album(id: UUID(), name: "First", videoIDs: [a.id], type: .video)
    let second = Album(id: UUID(), name: "Second", videoIDs: [a.id, b.id], type: .video)
    let snapshot = LibrarySnapshotData(videos: [a, b, c], albums: [all, first, second])

    let response = LibraryAPI.albumVideos(snapshot: snapshot, albumIDString: all.id.uuidString, fileMetadata: { _ in VideoFileMetadata() })
    let data = try XCTUnwrap(jsonBody(response))
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    let infos = try decoder.decode([RemoteVideoInfo].self, from: data)
    XCTAssertEqual(infos.map(\.filename), ["a.mp4", "b.mp4", "c.mp4"])
    let parents = Dictionary(uniqueKeysWithValues: infos.map { ($0.filename, $0.parentAlbumID) })
    XCTAssertEqual(parents["a.mp4"], first.id.uuidString, "アルバムの並び順で，最初のカスタムアルバムを優先")
    XCTAssertEqual(parents["b.mp4"], second.id.uuidString)
    XCTAssertEqual(parents["c.mp4"] ?? nil, nil)
  }

  func testAlbumVideosRejectsBadAndUnknownIDs() {
    let snapshot = LibrarySnapshotData(videos: [], albums: [])
    guard case .badRequest = LibraryAPI.albumVideos(snapshot: snapshot, albumIDString: nil, fileMetadata: { _ in VideoFileMetadata() }) else {
      return XCTFail("ID が無ければ 400")
    }
    guard case .notFound = LibraryAPI.albumVideos(snapshot: snapshot, albumIDString: UUID().uuidString, fileMetadata: { _ in VideoFileMetadata() }) else {
      return XCTFail("無いアルバムは 404")
    }
  }

  func testRenameValidationOrder() {
    let album = Album(id: UUID(), name: "Trip", videoIDs: [], type: .video)
    let snapshot = LibrarySnapshotData(videos: [], albums: [album])
    func rename(_ id: String?, _ body: String) -> APIStep<LibraryAPI.RenameAlbum> {
      LibraryAPI.prepareRenameAlbum(albumIDString: id, body: Data(body.utf8), snapshot: snapshot)
    }
    guard case .respond(.badRequest(let message)) = rename("nope", #"{"name":"x"}"#) else { return XCTFail() }
    XCTAssertEqual(message, "Invalid album ID")
    guard case .respond(.badRequest(let message2)) = rename(album.id.uuidString, "{") else { return XCTFail() }
    XCTAssertEqual(message2, "Invalid request body")
    guard case .respond(.badRequest(let message3)) = rename(album.id.uuidString, "{\"name\":\"\(String(repeating: "x", count: 81))\"}") else { return XCTFail() }
    XCTAssertEqual(message3, "Invalid album name", "81 文字以上は断る")
    guard case .run(let ok) = rename(album.id.uuidString, #"{"name":" New "}"#) else { return XCTFail() }
    XCTAssertEqual(ok.name, "New")
  }

  func testCreateAlbumFallsBackToVideoTypeForUnknownType() {
    guard case .run(let create) = LibraryAPI.prepareCreateAlbum(body: Data(#"{"name":"A","type":"weird"}"#.utf8)) else {
      return XCTFail("型が不明でも作れる")
    }
    XCTAssertEqual(create.type, .video)
  }

  func testMoveKeepsOnlyValidVideoIDs() {
    let source = UUID(), target = UUID(), good = UUID()
    let body = #"{"videoIds":["\#(good.uuidString)","bad"],"sourceAlbumId":"\#(source.uuidString)","targetAlbumId":"\#(target.uuidString)"}"#
    guard case .run(let move) = LibraryAPI.prepareMoveVideos(body: Data(body.utf8)) else { return XCTFail() }
    XCTAssertEqual(move.videoIDs, [good], "不正な ID は読み飛ばす")
  }

  // MARK: - リモート再生

  func testOpenBuildsPlaylistFromRequestedAlbumAndAppendsCurrentWhenMissing() throws {
    let a = video("a.mp4"), b = video("b.mp4"), photo = video("p.jpg", mediaType: .photo), gone = video("t.mp4", trashed: true)
    let album = Album(id: UUID(), name: "Trip", videoIDs: [a.id, photo.id, gone.id], type: .mixed)
    let snapshot = LibrarySnapshotData(videos: [a, b, photo, gone], albums: [album])

    let body = #"{"videoID":"\#(b.id.uuidString)","albumID":"\#(album.id.uuidString)"}"#
    guard case .run(let open) = RemotePlaybackAPI.prepareOpen(body: Data(body.utf8), snapshot: snapshot) else { return XCTFail() }
    XCTAssertEqual(open.playlist.map(\.originalFilename), ["a.mp4", "b.mp4"], "写真とゴミ箱は除き，開く動画がアルバムに無ければ末尾に足す")
    XCTAssertEqual(open.current.id, b.id)
  }

  func testOpenSurvivesDuplicateVideoIDsInSnapshot() {
    let a = video("a.mp4")
    let snapshot = LibrarySnapshotData(videos: [a, a], albums: [])
    let body = #"{"videoID":"\#(a.id.uuidString)"}"#
    guard case .run = RemotePlaybackAPI.prepareOpen(body: Data(body.utf8), snapshot: snapshot) else {
      return XCTFail("ID が重複していてもクラッシュしない")
    }
  }

  func testCommandResultIsConflictWhenNotHandled() {
    guard case .conflict = RemotePlaybackAPI.commandResult(handled: false, snapshot: .idle) else { return XCTFail() }
    guard case .json = RemotePlaybackAPI.commandResult(handled: true, snapshot: .idle) else { return XCTFail() }
  }

  // MARK: - 変種探索の調整値

  func testVariantTuningUsesDefaultsForMissingOrBrokenValues() {
    let defaults = VariantsAPI.Tuning(query: { _ in nil })
    XCTAssertEqual(defaults.tolerance, 0.2)
    XCTAssertEqual(defaults.distance, 10)
    XCTAssertEqual(defaults.title, 4)

    let custom = VariantsAPI.Tuning(query: { ["tolerance": "0.5", "distance": "abc"][$0] })
    XCTAssertEqual(custom.tolerance, 0.5)
    XCTAssertEqual(custom.distance, 10, "数値でなければ既定値")
  }

  // MARK: 死活監視（/healthz）

  private func healthBody(_ response: APIResponse) -> [String: Any]? {
    let data: Data
    switch response {
    case .json(let body, _), .serviceUnavailable(let body): data = body
    default: return nil
    }
    return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
  }

  func testHealthWithoutDetailIsOnlyTheStatus() throws {
    let inputs = HealthInputs(library: .ready, freeDiskBytes: 50 << 30)
    let body = try XCTUnwrap(healthBody(HealthAPI.response(inputs: inputs, uptime: 99, detailed: false)))
    XCTAssertEqual(Set(body.keys), ["status"])
    XCTAssertEqual(body["status"] as? String, "ok")
  }

  func testHealthWithDetailIncludesUptimeLibraryAndDisk() throws {
    let inputs = HealthInputs(library: .ready, freeDiskBytes: 50 << 30)
    let body = try XCTUnwrap(healthBody(HealthAPI.response(inputs: inputs, uptime: 99, detailed: true)))
    XCTAssertEqual(body["uptime"] as? Int, 99)
    XCTAssertEqual(body["library"] as? String, "ready")
    XCTAssertEqual(body["freeDiskBytes"] as? Int, 50 << 30)
    XCTAssertEqual(body["lowDisk"] as? Bool, false)
  }

  func testHealthIsA503OnlyWhenTheLibraryIsUnusable() {
    let failed = HealthAPI.response(inputs: HealthInputs(library: .failed, freeDiskBytes: nil), uptime: 0, detailed: false)
    guard case .serviceUnavailable = failed else { return XCTFail("読み込めないライブラリは 503: \(failed)") }
    let readOnly = HealthAPI.response(inputs: HealthInputs(library: .readOnly, freeDiskBytes: nil), uptime: 0, detailed: false)
    guard case .json = readOnly else { return XCTFail("読み取り専用は 200: \(readOnly)") }
  }

  func testHealthFreeDiskBytesIsReadableForARealFolder() {
    XCTAssertNotNil(HealthAPI.freeDiskBytes(at: FileManager.default.temporaryDirectory))
  }
}
