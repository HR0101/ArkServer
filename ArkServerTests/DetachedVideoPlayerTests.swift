import AVFoundation
import Foundation
import Testing
@testable import ArkServer

/// macOS マルチウィンドウ独立再生（`DetachedPlaybackRegistry`・`DetachedVideoPlayerViewModel`）（#124）。
struct DetachedVideoPlayerTests {
  private static func writeSilentWav(at url: URL, duration: TimeInterval) throws {
    let sampleRate = 8_000.0
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1))
    let frames = AVAudioFrameCount(sampleRate * duration)
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
    buffer.frameLength = frames
    let file = try AVAudioFile(forWriting: url, settings: format.settings)
    try file.write(from: buffer)
  }

  @Test func detachedPlaybackRequestCodableRoundTrip() throws {
    let request = DetachedPlaybackRequest(
      id: UUID(),
      videoID: UUID(),
      title: "Sample Clip",
      filePath: "/tmp/sample.mp4",
      duration: 42.5,
      initialStartTime: 12.0
    )
    let encoded = try JSONEncoder().encode(request)
    let decoded = try JSONDecoder().decode(DetachedPlaybackRequest.self, from: encoded)
    #expect(decoded == request)
  }

  @Test @MainActor
  func multipleWindowsKeepIndependentStateAndLifecycleInRegistry() throws {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("DetachedPlayerTests-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let wavA = root.appendingPathComponent("a.wav")
    let wavB = root.appendingPathComponent("b.wav")
    try Self.writeSilentWav(at: wavA, duration: 8.0)
    try Self.writeSilentWav(at: wavB, duration: 6.0)

    let videoAID = UUID()
    let videoBID = UUID()

    let req1 = DetachedPlaybackRequest(
      id: UUID(),
      videoID: videoAID,
      title: "Window A",
      filePath: wavA.path,
      duration: 8.0,
      initialStartTime: 2.0
    )
    let req2 = DetachedPlaybackRequest(
      id: UUID(),
      videoID: videoBID,
      title: "Window B",
      filePath: wavB.path,
      duration: 6.0,
      initialStartTime: nil
    )

    let registry = DetachedPlaybackRegistry()
    let vm1 = DetachedVideoPlayerViewModel(request: req1, registry: registry)
    let vm2 = DetachedVideoPlayerViewModel(request: req2, registry: registry)
    defer {
      vm1.cleanup()
      vm2.cleanup()
    }

    vm1.setupPlayer()
    vm2.setupPlayer()

    #expect(registry.activeCount == 2)
    #expect(registry.activeWindows(forVideoID: videoAID).map(\.id) == [req1.id])
    #expect(registry.activeWindows(forVideoID: videoBID).map(\.id) == [req2.id])

    // 各ウィンドウの音量・ミュート・速度・ループ・拡大表示が互いに干渉しない。
    vm1.volume = 0.25
    vm1.isMuted = true
    vm1.setPlaybackRate(1.5)
    vm1.toggleLoop()
    vm1.toggleFillsScreen()
    vm1.pause()

    #expect(vm2.volume == 1.0)
    #expect(!vm2.isMuted)
    #expect(vm2.playbackRate == 1.0)
    #expect(!vm2.isLoopEnabled)
    #expect(!vm2.fillsScreen)
    #expect(vm2.isPlaying)
    #expect(vm1.videoGravity == .resizeAspectFill)
    #expect(vm2.videoGravity == .resizeAspect)

    // シーククランプ・範囲外チェック
    vm1.seek(toSeconds: 999)
    #expect(vm1.currentTime == vm1.duration)
    vm1.seek(toSeconds: -10)
    #expect(vm1.currentTime == 0)

    // 片方のウィンドウを閉じても、もう片方は開いたまま維持される。
    vm1.cleanup()
    #expect(registry.activeCount == 1)
    #expect(registry.activeWindows(forVideoID: videoAID).isEmpty)
    #expect(registry.activeWindows(forVideoID: videoBID).count == 1)

    vm2.cleanup()
    #expect(registry.activeCount == 0)
  }
}
