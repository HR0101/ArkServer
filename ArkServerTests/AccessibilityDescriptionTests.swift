import Testing
@testable import ArkServer

/// VoiceOver 向けに読み上げる言葉の組み立て（#26）．
struct AccessibilityDescriptionTests {
  @Test func panAtCenterIsReadAsCenter() {
    #expect(MultiVideoPlayerView.panDescription(0) == "中央")
    #expect(MultiVideoPlayerView.panDescription(0.04) == "中央")
    #expect(MultiVideoPlayerView.panDescription(-0.04) == "中央")
  }

  @Test func panLeansAreReadWithSideAndPercent() {
    #expect(MultiVideoPlayerView.panDescription(-1) == "左 100パーセント")
    #expect(MultiVideoPlayerView.panDescription(-0.5) == "左 50パーセント")
    #expect(MultiVideoPlayerView.panDescription(1) == "右 100パーセント")
    #expect(MultiVideoPlayerView.panDescription(0.25) == "右 25パーセント")
  }

  @Test func panJustOutsideTheCenterBandIsNotCenter() {
    #expect(MultiVideoPlayerView.panDescription(0.06) == "右 6パーセント")
    #expect(MultiVideoPlayerView.panDescription(-0.06) == "左 6パーセント")
  }
}
