import AVFoundation
import SwiftUI

/// プレイヤーが実際に再生しているかを見張り，変わったときに知らせる（#110 の再生モードの段階 3）．
///
/// 画面のスリープ抑止は，`PlaybackCoordinator.setPlaybackActive` で「再生していない間は解く」作りになっているが，
/// これまで再生状態を伝えていたのは通常再生（とツアー）だけだった．ほかのプレイヤーは，一時停止したまま離席しても
/// 画面が点きっぱなしになっていた．
///
/// プレイヤーごとに再生状態の持ち方が違う（`rate` から計算，押した側の意思，`@Published` など）ので，
/// どれにも頼らず，`AVPlayer.timeControlStatus` を KVO で見る．SwiftUI の再描画にも頼らない．
enum PlaybackActivityMonitor {
  /// 1 つでも一時停止していないプレイヤーがあれば，再生中とみなす．
  /// 読み込み待ち（`waitingToPlayAtSpecifiedRate`）も，再生しようとしている間なので再生中に含める．
  static func isActive(_ statuses: [AVPlayer.TimeControlStatus]) -> Bool {
    statuses.contains { $0 != .paused }
  }

  /// プレイヤーの再生状態（再生中か）の移り変わり．最初に今の状態を 1 回流し，その後は変わったときだけ流す．
  /// 受け取りを止める（`for await` を抜ける，Task が取り消される）と，見張りもやめる．
  @MainActor
  static func activity(of players: [AVPlayer]) -> AsyncStream<Bool> {
    AsyncStream { continuation in
      let state = State(players: players)
      continuation.yield(state.isActive)

      let observations = players.map { player in
        player.observe(\.timeControlStatus, options: [.new]) { _, _ in
          // KVO はどのスレッドからでも届きうるので，判定はメインで行う。
          Task { @MainActor in
            if let changed = state.refresh() { continuation.yield(changed) }
          }
        }
      }
      continuation.onTermination = { _ in
        observations.forEach { $0.invalidate() }
      }
    }
  }

  /// 直前に知らせた状態を持ち，変わったときだけ新しい状態を返す．
  @MainActor
  private final class State {
    private let players: [AVPlayer]
    private(set) var isActive: Bool

    init(players: [AVPlayer]) {
      self.players = players
      self.isActive = PlaybackActivityMonitor.isActive(players.map(\.timeControlStatus))
    }

    func refresh() -> Bool? {
      let now = PlaybackActivityMonitor.isActive(players.map(\.timeControlStatus))
      guard now != isActive else { return nil }
      isActive = now
      return now
    }
  }
}

extension View {
  /// このプレイヤーの再生状態を，スリープ抑止の持ち主（`PlaybackCoordinator`）へ伝える．
  /// プレイヤーの組が入れ替わったら，見張り直す．
  func reportsPlaybackActivity(of players: [AVPlayer], to coordinator: PlaybackCoordinator) -> some View {
    task(id: players.map(ObjectIdentifier.init)) {
      for await isActive in PlaybackActivityMonitor.activity(of: players) {
        coordinator.setPlaybackActive(isActive)
      }
    }
  }
}
