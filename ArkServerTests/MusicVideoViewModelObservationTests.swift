import AVFoundation
import Foundation
import Observation
import Testing
@testable import ArkServer

/// ミュージックビデオ作成の ViewModel（#109: @Observable）．
/// 画面が読む値の変更が通知されること，`didSet`（保存・プレイヤーへの反映）がそのまま働くこと，
/// 読んでいない値の変更では通知されないこと（以前は，再生位置の毎秒 20 回の更新で 11 の画面すべてが描き直されていた）を確かめる．
@MainActor
@Suite(.serialized)
struct MusicVideoViewModelObservationTests {
  private final class ChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var changed = false
    var isChanged: Bool { lock.withLock { changed } }
    func markChanged() { lock.withLock { changed = true } }
  }

  private func track(_ read: @escaping () -> Void) -> ChangeFlag {
    let flag = ChangeFlag()
    withObservationTracking(read) { flag.markChanged() }
    return flag
  }

  private func makeViewModel() throws -> (MusicVideoViewModel, UserDefaults, String) {
    let suite = "MusicVideoViewModelObservationTests-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: suite))
    return (MusicVideoViewModel(preferencesStore: MusicVideoPreferencesStore(defaults: defaults)), defaults, suite)
  }

  @Test("ミュートの切り替えが通知され，didSet でプレイヤーへ反映される")
  func muteNotifiesAndReachesThePlayer() throws {
    let (viewModel, _, suite) = try makeViewModel()
    defer { UserDefaults().removePersistentDomain(forName: suite) }

    let flag = track { _ = viewModel.isMuted }
    viewModel.isMuted = true
    #expect(flag.isChanged)
    #expect(viewModel.player.isMuted)
  }

  @Test("カットの雰囲気を変えると通知され，didSet で設定が保存される")
  func cutStyleNotifiesAndIsSaved() throws {
    let (viewModel, defaults, suite) = try makeViewModel()
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    let other = MusicVideoCutStyle.allCases.first { $0 != viewModel.cutStyle }
    let next = try #require(other)

    let flag = track { _ = viewModel.cutStyle }
    viewModel.cutStyle = next
    #expect(flag.isChanged)
    #expect(MusicVideoPreferencesStore(defaults: defaults).load().cutStyle == next, "変えた設定は保存される")
  }

  @Test("素材の選択を変えると，選択を読む画面へ通知される")
  func selectionNotifies() throws {
    let (viewModel, _, suite) = try makeViewModel()
    defer { UserDefaults().removePersistentDomain(forName: suite) }

    let flag = track { _ = viewModel.selectedVideoIDs }
    viewModel.selectedVideoIDs = [UUID()]
    #expect(flag.isChanged)
  }

  @Test("ミュートだけを読む画面は，カットの雰囲気の変更では描き直さない")
  func unrelatedChangesDoNotNotify() throws {
    let (viewModel, _, suite) = try makeViewModel()
    defer { UserDefaults().removePersistentDomain(forName: suite) }
    let next = try #require(MusicVideoCutStyle.allCases.first { $0 != viewModel.cutStyle })

    let flag = track { _ = viewModel.isMuted }
    viewModel.cutStyle = next
    #expect(!flag.isChanged)
  }
}
