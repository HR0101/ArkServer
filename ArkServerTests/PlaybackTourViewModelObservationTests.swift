import AVFoundation
import Foundation
import Observation
import Testing
@testable import ArkServer

/// 巡回・シーン再生の ViewModel（#109: @Observable）．
/// 画面は `@State` で持つので，作っただけでは再生を始めないこと，音量・ミュートの `didSet` と通知が働くことを確かめる．
@MainActor
@Suite(.serialized)
struct PlaybackTourViewModelObservationTests {
  private final class ChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var changed = false
    var isChanged: Bool { lock.withLock { changed } }
    func markChanged() { lock.withLock { changed = true } }
  }

  private func makeModel() -> PlaybackTourViewModel {
    let video = VideoItem(
      id: UUID(), originalFilename: "a.mp4", internalFilename: "", duration: 10,
      importDate: Date(timeIntervalSince1970: 1_700_000_000), creationDate: nil, fileHash: "h"
    )
    let session = PlaybackTourSession(kind: .scenes, entries: [PlaybackTourEntry(id: UUID(), video: video, start: 0, end: 5)])
    let library = LibraryViewModel(storageEnvironment: LibraryStorageEnvironment(
      moviesDirectory: { nil }, downloadsDirectory: { nil }, createDirectory: { _ in }
    ))
    return PlaybackTourViewModel(session: session, dataManager: library)
  }

  /// 音量・ミュートは実際の設定（UserDefaults）から読むので，触ったキーを元に戻す。
  private func withRestoredDefaults(_ body: () -> Void) {
    let keys = [VideoPlayerViewModel.volumeDefaultsKey, VideoPlayerViewModel.mutedDefaultsKey]
    let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
    defer {
      for (key, value) in zip(keys, saved) {
        if let value { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
      }
    }
    body()
  }

  @Test("作っただけでは，再生を始めない（@State が作り直しても，再生は重ならない）")
  func creatingDoesNotStartPlayback() {
    withRestoredDefaults {
      let model = makeModel()
      #expect(model.player.currentItem == nil)
      #expect(model.player.rate == 0)
      #expect(!model.isPlaying)
      #expect(model.currentTime == 0)
    }
  }

  @Test("音量とミュートの変更が通知され，didSet でプレイヤーへ反映される")
  func volumeAndMuteNotifyAndReachThePlayer() {
    withRestoredDefaults {
      let model = makeModel()
      let flag = ChangeFlag()
      withObservationTracking {
        _ = model.volume
        _ = model.isMuted
      } onChange: {
        flag.markChanged()
      }
      model.volume = 0.4
      #expect(flag.isChanged)
      #expect(abs(model.player.volume - 0.4) < 0.001)
      model.isMuted = true
      #expect(model.player.isMuted)
    }
  }
}
