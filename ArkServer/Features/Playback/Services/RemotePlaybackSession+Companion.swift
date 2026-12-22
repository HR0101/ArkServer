import Foundation
import MediaServerKit

// MARK: - 手元の端末との連携の要求と応答

/// `POST /remote/companion/command` の本文（#147）。
nonisolated struct CompanionCommandRequest: Codable, Sendable {
  enum Action: String, Codable, Sendable {
    /// `start`〜`end`（秒）で A-B ループする。
    case setABLoop
    case clearABLoop
    /// Mac 側の外部字幕の重ね表示を消す（`hidden` が true）か，戻す。
    case setSubtitleOverlayHidden
  }

  let action: Action
  var start: Double?
  var end: Double?
  var hidden: Bool?
}

/// `POST /remote/companion/listen` の本文（#152）。
nonisolated struct CompanionListenRequest: Codable, Sendable {
  let deviceID: String
  let active: Bool
}

/// `POST /remote/companion/listen` の応答。
nonisolated struct CompanionListenResponse: Codable, Equatable, Sendable {
  let listenerCount: Int
  let isMuted: Bool
}

/// 手元に出す字幕の材料。Mac で表示中の外部字幕と，対訳の候補。
nonisolated struct CompanionSubtitleSource: Sendable {
  let videoID: String
  let duration: Double
  let primaryName: String
  let primaryCues: [SubtitleCue]
  /// 対訳に使う字幕ファイル（無ければ nil）。読むのは HTTP の側で，メインスレッドの外で行う。
  let secondaryURL: URL?
}

// MARK: - 手元の端末との連携（#147・#152・#153）

extension RemotePlaybackSession {
  /// A-B ループと，Mac 側の字幕の表示を切り替える。再生画面が無い・値が壊れていれば false。
  @discardableResult
  func performCompanion(_ command: CompanionCommandRequest) -> Bool {
    guard let viewModel = activeViewModel else { return false }
    switch command.action {
    case .setABLoop:
      guard let start = command.start, let end = command.end else { return false }
      return viewModel.setABLoop(start: start, end: end)
    case .clearABLoop:
      viewModel.clearABLoop()
      return true
    case .setSubtitleOverlayHidden:
      guard let hidden = command.hidden else { return false }
      viewModel.isSubtitleOverlayHidden = hidden
      return true
    }
  }

  /// 「手元で聴く」を始める・やめる（#152）。1 台目で Mac を消音し，最後の 1 台がやめたら元に戻す。
  /// 再生画面が無い，または端末 ID が不正・上限を超えたときは nil。
  func listen(_ request: CompanionListenRequest) -> CompanionListenResponse? {
    guard let viewModel = activeViewModel else { return nil }
    guard let transition = companion.listen(
      deviceID: request.deviceID,
      active: request.active,
      hostIsMuted: viewModel.isMuted,
      now: Date().timeIntervalSince1970
    ) else { return nil }
    applyListenerTransition(transition)
    return CompanionListenResponse(listenerCount: companion.listenerCount.value, isMuted: viewModel.isMuted)
  }

  /// 聴いている端末からの便り（状態の問い合わせ）。
  func touchListener(deviceID: String) {
    companion.touch(deviceID: deviceID, now: Date().timeIntervalSince1970)
  }

  func applyListenerTransition(_ transition: WhisperSyncListeners.Transition) {
    guard let viewModel = activeViewModel else { return }
    switch transition {
    case .none:
      break
    case .muteHost:
      viewModel.isMuted = true
    case .restoreHost(let wasMuted):
      viewModel.isMuted = wasMuted
    }
  }

  /// リアクションを受け取る（#153）。再生位置は，受け取った時点の Mac の位置にする。
  func addReaction(_ request: LiveReactionRequest) -> Result<LiveReactionNote, LiveReactionDeck.AddError> {
    let now = Date().timeIntervalSince1970
    let clock = companionClock.value
    return companion.addReaction(
      request,
      videoID: clock.isAvailable ? clock.videoID : nil,
      timestampSeconds: clock.mediaTime(at: now),
      now: now
    )
  }

  /// いま再生中の動画のリアクション（再生位置の順）。
  func reactionTimeline() -> [LiveReactionNote] {
    let clock = companionClock.value
    return companion.reactionTimeline(videoID: clock.isAvailable ? clock.videoID : nil)
  }

  /// 手元に出す字幕の材料（#147）。再生画面が無い・外部字幕を表示していなければ nil。
  func companionSubtitleSource() -> CompanionSubtitleSource? {
    guard let viewModel = activeViewModel else { return nil }
    let subtitles = viewModel.externalSubtitles
    guard let selected = subtitles.selected, !subtitles.cues.isEmpty else { return nil }
    return CompanionSubtitleSource(
      videoID: viewModel.currentVideo.id.uuidString,
      duration: viewModel.duration,
      primaryName: selected.displayName,
      primaryCues: subtitles.cues,
      secondaryURL: CompanionLens.secondaryFile(among: subtitles.files.map(\.url), selected: selected.url)
    )
  }
}
