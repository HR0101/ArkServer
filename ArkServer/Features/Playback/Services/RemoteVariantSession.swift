import Combine
import Foundation
import Observation

// MARK: - 差分切り替え再生のリモコン（iPhone から Mac を操作する）
//
// 通常再生の `RemotePlaybackSession` と同じ形．違うのは「いま何本の差分を抱えていて，
// そのどれを見せているか」を返すところで，リモコン側はその一覧から 1 本を選ぶ．
// 映像は Mac が出し，iPhone は「どれを見せるか」を送るだけなので，本数の上限は Mac 側と同じ 9 本．

struct RemoteVariantSnapshot: Codable, Equatable, Sendable {
  struct Item: Codable, Equatable, Sendable {
    let id: String
    let title: String
  }

  let isAvailable: Bool
  let variants: [Item]
  /// いま Mac の画面に出ている差分の番号（0 始まり）．
  let activeIndex: Int
  let currentTime: Double
  let duration: Double
  let isPlaying: Bool
  let hasReachedEnd: Bool
  let isAutoSwitching: Bool
  /// 次の自動切り替えまでの残り秒．リモコン側のカウントダウンにそのまま使う．
  let secondsUntilSwitch: Double
  let minInterval: Double
  let maxInterval: Double
  let avoidsImmediateRepeat: Bool
  let volume: Double
  let isMuted: Bool

  nonisolated static let idle = RemoteVariantSnapshot(
    isAvailable: false,
    variants: [],
    activeIndex: 0,
    currentTime: 0,
    duration: 0,
    isPlaying: false,
    hasReachedEnd: false,
    isAutoSwitching: false,
    secondsUntilSwitch: 0,
    minInterval: 0,
    maxInterval: 0,
    avoidsImmediateRepeat: true,
    volume: 1,
    isMuted: false
  )
}

enum RemoteVariantAction: String, Codable, Sendable {
  case play
  case pause
  case togglePlayback
  case seekTo
  case seekBy
  /// `value` に差分の番号（0 始まり）．
  case showVariant
  case nextVariant
  case previousVariant
  case randomVariant
  /// `value` が 0 以外なら自動切り替えを入れる．
  case setAutoSwitching
  case setMinInterval
  case setMaxInterval
  case setAvoidsImmediateRepeat
  case setVolume
  case toggleMute
  case close
}

struct RemoteVariantCommandRequest: Codable, Sendable {
  let action: RemoteVariantAction
  let value: Double?
}

struct RemoteVariantOpenRequest: Codable, Sendable {
  /// 重ねて走らせる差分の並び．先頭が最初に見える 1 本になる．
  let videoIDs: [String]
}

/// `@Observable`（#109）．画面へは `.environment` で渡す．画面が読む値は無い（つなぐ・外すだけ）．
@MainActor
@Observable
final class RemoteVariantSession {
  nonisolated let snapshot = LockedBox(RemoteVariantSnapshot.idle)

  @ObservationIgnored private weak var activeViewModel: VariantSwitchPlayerViewModel?
  @ObservationIgnored private weak var playbackCoordinator: PlaybackCoordinator?
  @ObservationIgnored private var subscriptions = Set<AnyCancellable>()

  init(playbackCoordinator: PlaybackCoordinator) {
    self.playbackCoordinator = playbackCoordinator
  }

  func attach(_ viewModel: VariantSwitchPlayerViewModel) {
    activeViewModel = viewModel
    subscriptions.removeAll()

    // リモコンに出す値のどれかが変わるたびに，書き換わったあとの値で写しを作り直す．
    // 再生画面は弱参照で持つ（閉じた画面を，この見張りが持ち続けないように）．
    ObservationChangeWatcher.watch { [weak viewModel] in
      guard let viewModel else { return }
      _ = viewModel.variants.count
      _ = viewModel.activeIndex
      _ = viewModel.commonCurrentTime
      _ = viewModel.commonDuration
      _ = viewModel.isPlaying
      _ = viewModel.hasReachedEnd
      _ = viewModel.isAutoSwitching
      _ = viewModel.secondsUntilSwitch
      _ = viewModel.minInterval
      _ = viewModel.maxInterval
      _ = viewModel.avoidsImmediateRepeat
      _ = viewModel.volume
      _ = viewModel.isMuted
    } onChange: { [weak self] in
      self?.refreshSnapshot()
    }
    .store(in: &subscriptions)

    refreshSnapshot()
  }

  /// 別の再生画面へ替わったあとに，前の画面が閉じても，新しい画面とのつながりは切らない．
  func detach(_ viewModel: VariantSwitchPlayerViewModel) {
    guard activeViewModel === viewModel else { return }
    subscriptions.removeAll()
    activeViewModel = nil
    snapshot.value = .idle
  }

  /// iPhone から渡された差分を Mac の全画面で走らせる．
  func open(videos: [VideoItem]) {
    playbackCoordinator?.playVariantSwitch(videos)
  }

  /// 操作を実行する．再生していないとき・値が正しくないときは false．
  @discardableResult
  func perform(_ request: RemoteVariantCommandRequest) -> Bool {
    guard let viewModel = activeViewModel else { return false }
    // 壊れた値（無限大など）は，どの操作でも値が無いのと同じに扱う．
    let value = request.value.flatMap { $0.isFinite ? $0 : nil }

    switch request.action {
    case .play:
      if !viewModel.isPlaying { viewModel.togglePlayPause() }
    case .pause:
      if viewModel.isPlaying { viewModel.togglePlayPause() }
    case .togglePlayback:
      viewModel.togglePlayPause()
    case .seekTo:
      guard let value, viewModel.commonDuration > 0 else { return false }
      // Mac のスライダーと同じ経路を通す（全プレイヤーが同じ位置へそろう）．
      viewModel.commonCurrentTime = min(max(value, 0), viewModel.commonDuration)
      viewModel.sliderEditingChanged(isEditing: false)
    case .seekBy:
      guard let value else { return false }
      viewModel.seek(by: value)
    case .showVariant:
      // `Int(_:)` は範囲外の値で落ちるので，正確に整数へ直せる値だけを受け付ける．
      guard let value, let index = Int(exactly: value),
            viewModel.variants.indices.contains(index) else { return false }
      viewModel.showVariant(at: index)
    case .nextVariant:
      guard viewModel.variantCount > 1 else { return false }
      viewModel.showNextVariant()
    case .previousVariant:
      guard viewModel.variantCount > 1 else { return false }
      viewModel.showPreviousVariant()
    case .randomVariant:
      guard viewModel.variantCount > 1 else { return false }
      viewModel.showRandomVariant()
    case .setAutoSwitching:
      guard let value else { return false }
      viewModel.isAutoSwitching = value != 0
    case .setMinInterval:
      guard let value else { return false }
      viewModel.setMinInterval(value)
    case .setMaxInterval:
      guard let value else { return false }
      viewModel.setMaxInterval(value)
    case .setAvoidsImmediateRepeat:
      guard let value else { return false }
      viewModel.avoidsImmediateRepeat = value != 0
    case .setVolume:
      guard let value else { return false }
      viewModel.volume = Float(min(max(value, 0), 1))
    case .toggleMute:
      viewModel.isMuted.toggle()
    case .close:
      playbackCoordinator?.close()
    }

    refreshSnapshot()
    return true
  }

  private func refreshSnapshot() {
    guard let viewModel = activeViewModel else {
      snapshot.value = .idle
      return
    }

    snapshot.value = RemoteVariantSnapshot(
      isAvailable: !viewModel.variants.isEmpty,
      variants: viewModel.variants.map { variant in
        RemoteVariantSnapshot.Item(
          id: variant.id.uuidString,
          title: URL(fileURLWithPath: variant.title).deletingPathExtension().lastPathComponent
        )
      },
      activeIndex: viewModel.activeIndex,
      currentTime: Self.finite(viewModel.commonCurrentTime),
      duration: Self.finite(viewModel.commonDuration),
      isPlaying: viewModel.isPlaying,
      hasReachedEnd: viewModel.hasReachedEnd,
      isAutoSwitching: viewModel.isAutoSwitching,
      secondsUntilSwitch: Self.finite(viewModel.secondsUntilSwitch),
      minInterval: viewModel.minInterval,
      maxInterval: viewModel.maxInterval,
      avoidsImmediateRepeat: viewModel.avoidsImmediateRepeat,
      volume: Double(viewModel.volume),
      isMuted: viewModel.isMuted
    )
  }

  /// 読み込み中の長さは NaN になりうる．JSON にできないので 0 にする．
  private static func finite(_ value: Double) -> Double {
    value.isFinite ? value : 0
  }
}
