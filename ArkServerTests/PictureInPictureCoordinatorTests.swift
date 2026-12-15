import AVFoundation
import Foundation
import Observation
import Testing
@testable import ArkServer

/// ピクチャインピクチャ（#109: @Observable）．
/// 通常再生の画面は `@State` で持つので，作っただけでは何もしないこと，切り離しで状態が戻ることを確かめる．
/// 実際の小窓の開始は，画面のある Mac での手動確認になる．
@MainActor
struct PictureInPictureCoordinatorTests {
  @Test("作っただけでは，開始できず，小窓も出ていない")
  func startsIdle() {
    let coordinator = PictureInPictureCoordinator()
    #expect(!coordinator.isPossible)
    #expect(!coordinator.isActive)
  }

  @Test("映像レイヤーに繋いでから切り離すと，開始できない状態へ戻る（映像が無いまま切り替えても落ちない）")
  func detachResetsAndNotifies() async throws {
    try #require(PictureInPictureCoordinator.isSupported, "この Mac は PiP に対応していない")
    let coordinator = PictureInPictureCoordinator()
    coordinator.attach(playerLayer: AVPlayerLayer(player: AVPlayer()))
    try await Task.sleep(for: .milliseconds(50))

    coordinator.toggle()   // 映像が無いので開始はされない（落ちない）
    coordinator.detach()
    #expect(!coordinator.isPossible)
    #expect(!coordinator.isActive)
  }
}
