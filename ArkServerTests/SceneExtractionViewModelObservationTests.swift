import Foundation
import Observation
import Testing
@testable import ArkServer

/// シーン抽出画面の ViewModel（#109）。
/// `@Observable` に移したあとも，画面が読む項目（候補，選択，設定，GT モード）の変更が通知され，
/// 読んでいない項目の変更では通知されないことを確かめる。
@MainActor
struct SceneExtractionViewModelObservationTests {
  /// onChange が呼ばれたかどうかを，Sendable な形で持つ箱。
  private final class ChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var changed = false

    var isChanged: Bool {
      lock.lock()
      defer { lock.unlock() }
      return changed
    }

    func markChanged() {
      lock.lock()
      changed = true
      lock.unlock()
    }
  }

  /// 読んだ項目のどれかが変わったら，flag に印を付ける（画面の body と同じ形の登録）。
  private func track(_ read: @escaping () -> Void) -> ChangeFlag {
    let flag = ChangeFlag()
    withObservationTracking(read) { flag.markChanged() }
    return flag
  }

  private func makeCandidate(start: Double, score: Double) -> CandidateSegment {
    CandidateSegment(
      startTime: start,
      endTime: start + 10,
      peakTime: start + 4,
      score: score,
      audioScore: score,
      visualScore: score,
      transitionScore: score,
      reason: ["テスト"]
    )
  }

  @Test("候補にラベルを付けると，候補を読んでいる画面へ通知される")
  func labelingNotifiesCandidateObservers() {
    let viewModel = SceneExtractionViewModel()
    let candidate = makeCandidate(start: 0, score: 0.9)
    viewModel.candidates = [candidate]

    let flag = track { _ = viewModel.candidates }
    viewModel.setLabel(.accepted, for: candidate.id)

    #expect(flag.isChanged)
    #expect(viewModel.candidates.first?.userLabel == .accepted)
  }

  @Test("選んだ候補（selectedCandidate）を読んでいる画面には，選択の変更が通知される")
  func selectionChangesNotifySelectedCandidateObservers() {
    let viewModel = SceneExtractionViewModel()
    let first = makeCandidate(start: 0, score: 0.9)
    let second = makeCandidate(start: 10, score: 0.8)
    viewModel.candidates = [first, second]
    viewModel.selectedCandidateID = first.id

    let flag = track { _ = viewModel.selectedCandidate }
    viewModel.selectedCandidateID = second.id

    #expect(flag.isChanged)
    #expect(viewModel.selectedCandidate?.id == second.id)
  }

  @Test("設定の一部（束縛で書き換える項目）を変えると，設定を読んでいる画面へ通知される")
  func settingsChangesNotify() {
    let viewModel = SceneExtractionViewModel()

    let flag = track { _ = viewModel.settings }
    viewModel.settings.clipDuration = 6

    #expect(flag.isChanged)
    #expect(viewModel.settings.clipDuration == 6)
  }

  @Test("GT ラベル付与モードの切り替えが通知される")
  func groundTruthModeNotifies() {
    let viewModel = SceneExtractionViewModel()

    let flag = track { _ = viewModel.isGroundTruthModeEnabled }
    viewModel.isGroundTruthModeEnabled = true

    #expect(flag.isChanged)
  }

  @Test("読んでいない項目の変更では，通知されない（再生位置などで画面全体を描き直さない）")
  func unrelatedChangesDoNotNotify() {
    let viewModel = SceneExtractionViewModel()

    let flag = track { _ = viewModel.candidates }
    viewModel.isGroundTruthModeEnabled = true
    viewModel.lastOperationMessage = "保存しました"

    #expect(!flag.isChanged)
  }
}
