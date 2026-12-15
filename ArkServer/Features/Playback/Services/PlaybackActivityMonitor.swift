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

  /// 一時停止として知らせるまでに待つ時間の既定値．
  ///
  /// 同時再生（`SynchronizedPlayerGroup.startInSync`）は，シークや，ずれの補正・復帰のときに，全プレイヤーを
  /// いったん止めてから揃えて走らせる．補正は操作なしでも起きるので，その一瞬で抑止を解くと，
  /// 無操作の時間がスリープの設定を超えていた場合に，見ている最中に画面が消えうる．
  /// そのため，再生中はすぐ知らせ，一時停止はしばらく続いてから知らせる（実際に止めたときの遅れは，この秒数だけ）．
  static let defaultInactiveGrace: Duration = .seconds(10)

  /// プレイヤーの再生状態（再生中か）の移り変わり．
  /// 最初は「再生中」を流す（モードを開いたときのコーディネーターの想定と同じ．開いた直後は，読み込みや
  /// 揃えて走らせる準備で止まっていることが多いため）．その後は変わったときだけ流し，
  /// 再生中になったらすぐ，一時停止は `inactiveGrace` のあいだ続いたときだけ流す．
  /// 受け取りを止める（`for await` を抜ける，Task が取り消される）と，見張りもやめる．
  @MainActor
  static func activity(
    of players: [AVPlayer],
    inactiveGrace: Duration = defaultInactiveGrace
  ) -> AsyncStream<Bool> {
    AsyncStream { continuation in
      let state = State(players: players, inactiveGrace: inactiveGrace) { continuation.yield($0) }
      continuation.yield(state.reported)
      // 最初から止まっていれば，猶予のあとで一時停止を知らせる。
      state.refresh()

      let observations = players.map { player in
        player.observe(\.timeControlStatus, options: [.new]) { _, _ in
          // KVO はどのスレッドからでも届きうるので，判定はメインで行う。
          Task { @MainActor in state.refresh() }
        }
      }
      continuation.onTermination = { _ in
        observations.forEach { $0.invalidate() }
        Task { @MainActor in state.cancel() }
      }
    }
  }

  /// 直前に知らせた状態を持ち，変わったときだけ知らせる．一時停止は，猶予のあいだ続いたときだけ知らせる．
  @MainActor
  private final class State {
    private let players: [AVPlayer]
    private let inactiveGrace: Duration
    private let report: (Bool) -> Void
    private(set) var reported: Bool
    private var pendingInactive: Task<Void, Never>?

    init(players: [AVPlayer], inactiveGrace: Duration, report: @escaping (Bool) -> Void) {
      self.players = players
      self.inactiveGrace = inactiveGrace
      self.report = report
      self.reported = true
    }

    private var isActiveNow: Bool {
      PlaybackActivityMonitor.isActive(players.map(\.timeControlStatus))
    }

    func refresh() {
      if isActiveNow {
        pendingInactive?.cancel()
        pendingInactive = nil
        if !reported {
          reported = true
          report(true)
        }
      } else if reported, pendingInactive == nil {
        pendingInactive = Task { @MainActor [weak self, inactiveGrace] in
          try? await Task.sleep(for: inactiveGrace)
          guard let self, !Task.isCancelled else { return }
          self.pendingInactive = nil
          // 猶予のあいだに再生へ戻っていれば，何も知らせない。
          guard !self.isActiveNow, self.reported else { return }
          self.reported = false
          self.report(false)
        }
      }
    }

    func cancel() {
      pendingInactive?.cancel()
      pendingInactive = nil
    }
  }
}

extension View {
  /// このプレイヤーの再生状態を，スリープ抑止の持ち主（`PlaybackCoordinator`）へ伝える．
  /// プレイヤーの組が入れ替わったら，見張り直す．
  /// - Parameter isPreparing: 再生の前の準備中（解析など）．その間は，止まっていても再生中として伝える
  ///   （準備を待っている間に画面が消えないように．開いたときの扱いと同じ）．
  func reportsPlaybackActivity(
    of players: [AVPlayer],
    to coordinator: PlaybackCoordinator,
    isPreparing: Bool = false
  ) -> some View {
    task(id: PlaybackActivityTaskID(players: players.map(ObjectIdentifier.init), isPreparing: isPreparing)) {
      if isPreparing {
        coordinator.setPlaybackActive(true)
        return
      }
      for await isActive in PlaybackActivityMonitor.activity(of: players) {
        coordinator.setPlaybackActive(isActive)
      }
    }
  }
}

/// 見張り直すきっかけ（プレイヤーの組と，準備中かどうか）．
private struct PlaybackActivityTaskID: Equatable {
  let players: [ObjectIdentifier]
  let isPreparing: Bool
}
