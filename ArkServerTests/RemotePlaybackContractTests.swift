import Foundation
import Testing
@testable import ArkServer

/// Mac のリモコン機能(iPhone アプリが使う HTTP API)の JSON の取り決めと，プレイヤーが無いときの動作(#17)。
/// iPhone 版と Mac 版は別の実装なので，どちらか一方だけの変更で食い違わないよう，キーの名前と形を固定する。
///
/// HTTP のステータス(401・400・409 など)まで通して確かめるテストは，
/// HTTP サーバーを Hummingbird へ移す作業(#119)のテストが担う。
/// 現行の Swifter 版は ServerViewModel を作る必要があり，作ると接続用の PIN などの設定を書き換えてしまうため，ここでは行わない。
struct RemotePlaybackContractTests {
  private func jsonObject<T: Encodable>(_ value: T) throws -> [String: Any] {
    let data = try JSONEncoder().encode(value)
    return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
  }

  private func decodeCommand(_ json: String) throws -> RemotePlaybackCommandRequest {
    try JSONDecoder().decode(RemotePlaybackCommandRequest.self, from: Data(json.utf8))
  }

  // MARK: - 状態(GET /remote/playback と，コマンドの応答)

  @Test func theSnapshotUsesExactlyTheKeysTheiPhoneAppReads() throws {
    let snapshot = RemotePlaybackSnapshot(
      isAvailable: true,
      videoID: "1B4E28BA-2FA1-11D2-883F-B9A761BDE3FB",
      title: "動画",
      currentTime: 12.5,
      duration: 90,
      isPlaying: true,
      volume: 0.5,
      isMuted: false,
      canPlayPrevious: true,
      canPlayNext: false
    )
    let object = try jsonObject(snapshot)
    #expect(Set(object.keys) == [
      "isAvailable", "videoID", "title", "currentTime", "duration",
      "isPlaying", "volume", "isMuted", "canPlayPrevious", "canPlayNext"
    ])
    #expect(object["videoID"] as? String == "1B4E28BA-2FA1-11D2-883F-B9A761BDE3FB")
    #expect(object["currentTime"] as? Double == 12.5)
    #expect(object["isPlaying"] as? Bool == true)
    #expect(object["canPlayNext"] as? Bool == false)
  }

  @Test func theIdleSnapshotMeansNothingIsPlaying() throws {
    let idle = RemotePlaybackSnapshot.idle
    #expect(!idle.isAvailable)
    #expect(idle.videoID == nil)
    #expect(idle.title == nil)
    #expect(idle.currentTime == 0)
    #expect(idle.duration == 0)
    #expect(!idle.isPlaying)
    #expect(idle.volume == 1)
    #expect(!idle.isMuted)
    #expect(!idle.canPlayPrevious)
    #expect(!idle.canPlayNext)

    // 何も再生していないときは，videoID と title のキー自体が出ない(null ではない)。受け取る側は省略を前提に読む
    let object = try jsonObject(idle)
    #expect(object["isAvailable"] as? Bool == false)
    #expect(object["videoID"] == nil)
    #expect(object["title"] == nil)
    #expect(Set(object.keys) == [
      "isAvailable", "currentTime", "duration", "isPlaying", "volume", "isMuted", "canPlayPrevious", "canPlayNext"
    ])
  }

  @Test func theSnapshotRoundTripsThroughJSON() throws {
    let original = RemotePlaybackSnapshot(
      isAvailable: true, videoID: "ID", title: "t", currentTime: 1, duration: 2,
      isPlaying: false, volume: 0.25, isMuted: true, canPlayPrevious: false, canPlayNext: true
    )
    let decoded = try JSONDecoder().decode(RemotePlaybackSnapshot.self, from: JSONEncoder().encode(original))
    #expect(decoded.videoID == "ID")
    #expect(decoded.volume == 0.25)
    #expect(decoded.isMuted)
    #expect(decoded.canPlayNext)
  }

  // MARK: - コマンド(POST /remote/playback/command)

  @Test func everyActionNameIsAcceptedAsWritten() throws {
    let names = [
      "play", "pause", "togglePlayback", "seekTo", "seekBy",
      "previous", "next", "setVolume", "toggleMute", "close"
    ]
    #expect(Set(RemotePlaybackAction.allCasesForTesting.map(\.rawValue)) == Set(names))
    for name in names {
      let request = try decodeCommand(#"{"action":"\#(name)"}"#)
      #expect(request.action.rawValue == name)
      #expect(request.value == nil)
    }
  }

  @Test func theValueIsReadAsANumber() throws {
    #expect(try decodeCommand(#"{"action":"seekTo","value":42.5}"#).value == 42.5)
    #expect(try decodeCommand(#"{"action":"setVolume","value":0}"#).value == 0)
    #expect(try decodeCommand(#"{"action":"seekBy","value":-10}"#).value == -10)
  }

  @Test func malformedCommandsAreRejectedAtDecoding() {
    // これらは HTTP では 400 になる(デコードに失敗する)
    let bad = [
      "",
      "not json",
      "{}",
      #"{"value":1}"#,
      #"{"action":"explode"}"#,
      #"{"action":"Play"}"#,
      #"{"action":7}"#,
      #"{"action":"seekTo","value":"ten"}"#,
      #"[{"action":"play"}]"#
    ]
    for json in bad {
      #expect(throws: (any Error).self, "\(json)") { try decodeCommand(json) }
    }
  }

  @Test func nonFiniteNumbersAreNotRepresentableInJSON() {
    // NaN や Infinity は JSON の数値として書けないので，デコードの時点で弾かれる(perform 側の isFinite 検査は二重の備え)
    #expect(throws: (any Error).self) { try decodeCommand(#"{"action":"seekTo","value":NaN}"#) }
    #expect(throws: (any Error).self) { try decodeCommand(#"{"action":"seekTo","value":Infinity}"#) }
  }

  // MARK: - 再生を開く(POST /remote/playback/open)

  @Test func theOpenRequestNeedsAVideoIDAndTheAlbumIsOptional() throws {
    let decoder = JSONDecoder()
    let withAlbum = try decoder.decode(
      RemotePlaybackOpenRequest.self, from: Data(#"{"videoID":"V","albumID":"A"}"#.utf8)
    )
    #expect(withAlbum.videoID == "V")
    #expect(withAlbum.albumID == "A")
    let withoutAlbum = try decoder.decode(RemotePlaybackOpenRequest.self, from: Data(#"{"videoID":"V"}"#.utf8))
    #expect(withoutAlbum.albumID == nil)
    #expect(throws: (any Error).self) {
      try decoder.decode(RemotePlaybackOpenRequest.self, from: Data(#"{"albumID":"A"}"#.utf8))
    }
    #expect(throws: (any Error).self) {
      try decoder.decode(RemotePlaybackOpenRequest.self, from: Data("{}".utf8))
    }
  }

  @Test func aVideoIDThatIsNotAUUIDIsRejectedByTheRouteCheck() {
    // ルートは UUID(uuidString:) で検査して 400 を返す。その検査が弾く値
    for bad in ["", "not-a-uuid", "1234", "../../library.json", "1B4E28BA-2FA1-11D2-883F-B9A761BDE3F"] {
      #expect(UUID(uuidString: bad) == nil, "\(bad)")
    }
    #expect(UUID(uuidString: "1B4E28BA-2FA1-11D2-883F-B9A761BDE3FB") != nil)
  }

  // MARK: - プレイヤーが無いとき(コマンドは 409 になる)

  @MainActor
  @Test func withoutAPlayerEveryCommandIsRefusedAndTheStateStaysIdle() throws {
    let session = RemotePlaybackSession(playbackCoordinator: PlaybackCoordinator())
    #expect(!session.snapshot.value.isAvailable)

    for action in RemotePlaybackAction.allCasesForTesting {
      let handled = session.perform(RemotePlaybackCommandRequest(action: action, value: 1))
      #expect(!handled, "\(action.rawValue) は，プレイヤーが無いときは受け付けない")
    }
    // 値の無い seek や，NaN でも，クラッシュせず拒否する
    #expect(!session.perform(RemotePlaybackCommandRequest(action: .seekTo, value: nil)))
    #expect(!session.perform(RemotePlaybackCommandRequest(action: .setVolume, value: .nan)))

    let snapshot = session.snapshot.value
    #expect(!snapshot.isAvailable)
    #expect(snapshot.videoID == nil)
    #expect(!snapshot.isPlaying)
  }
}

extension RemotePlaybackAction {
  /// テストでは，すべての操作を並べて調べる。足し忘れを防ぐため，switch の網羅性に頼る。
  static var allCasesForTesting: [RemotePlaybackAction] {
    let all: [RemotePlaybackAction] = [
      .play, .pause, .togglePlayback, .seekTo, .seekBy, .previous, .next, .setVolume, .toggleMute, .close
    ]
    // 新しい操作を足すと，ここが「網羅されていない」というコンパイルエラーになり，テストの追加を促す
    for action in all {
      switch action {
      case .play, .pause, .togglePlayback, .seekTo, .seekBy, .previous, .next, .setVolume, .toggleMute, .close:
        break
      }
    }
    return all
  }
}
