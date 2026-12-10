import Testing
@testable import ArkServer

/// 再生画面の状態の札を，状態から正しく組み立てるかを確かめる。
struct PlaybackStatusBadgeTests {

  // MARK: - 通常再生

  @Test
  func nothingIsShownInTheDefaultState() {
    let badges = PlaybackStatusBadges.forSingle(
      rate: 1.0, repeatMode: .off, isShuffleEnabled: false, isMuted: false
    )
    #expect(badges.isEmpty)
  }

  @Test
  func rateBadgeAppearsOnlyWhenNotNormalSpeed() {
    let fast = PlaybackStatusBadges.forSingle(
      rate: 1.5, repeatMode: .off, isShuffleEnabled: false, isMuted: false
    )
    #expect(fast.map(\.kind) == [.rate])
    #expect(fast.first?.text == "1.5×")

    let slow = PlaybackStatusBadges.forSingle(
      rate: 0.5, repeatMode: .off, isShuffleEnabled: false, isMuted: false
    )
    #expect(slow.first?.text == "0.5×")
  }

  @Test
  func tinyRoundingErrorsAroundNormalSpeedAreNotShown() {
    for rate in [1.0004, 0.9996] {
      let badges = PlaybackStatusBadges.forSingle(
        rate: rate, repeatMode: .off, isShuffleEnabled: false, isMuted: false
      )
      #expect(badges.isEmpty)
    }
  }

  @Test
  func repeatModesAreShownWithTheirOwnSymbols() {
    let one = PlaybackStatusBadges.forSingle(
      rate: 1, repeatMode: .one, isShuffleEnabled: false, isMuted: false
    )
    #expect(one.map(\.symbolName) == ["repeat.1"])
    #expect(one.first?.text == "1本リピート")

    let all = PlaybackStatusBadges.forSingle(
      rate: 1, repeatMode: .all, isShuffleEnabled: false, isMuted: false
    )
    #expect(all.map(\.symbolName) == ["repeat"])
    #expect(all.first?.text == "全体リピート")
  }

  @Test
  func everythingOnShowsInAFixedOrder() {
    let badges = PlaybackStatusBadges.forSingle(
      rate: 2.0, repeatMode: .all, isShuffleEnabled: true, isMuted: true
    )
    #expect(badges.map(\.kind) == [.rate, .repeatMode, .shuffle, .muted])
    // 並び順は Kind の宣言順と一致している(状態が変わっても札が入れ替わらない)。
    #expect(badges.map(\.kind.rawValue) == badges.map(\.kind.rawValue).sorted())
  }

  @Test
  func everyBadgeHasASpokenDescription() {
    let badges = PlaybackStatusBadges.forSingle(
      rate: 0.75, repeatMode: .one, isShuffleEnabled: true, isMuted: true
    )
    #expect(badges.allSatisfy { !$0.accessibilityText.isEmpty })
    #expect(badges.first(where: { $0.kind == .rate })?.accessibilityText == "再生速度 0.75×")
  }

  @Test @MainActor
  func rateLabelMatchesTheSettingsScreenFormat() {
    // 設定画面の表記と食い違うと，同じ速度が別の書き方で出てしまう。
    for rate in PlaybackSettings.availableRates {
      #expect(PlaybackStatusBadges.rateLabel(rate) == PlaybackSettings.label(forRate: rate))
    }
  }

  // MARK: - 同期再生

  @Test
  func synchronizedBadgeShowsTheNumberOfVideos() {
    let badges = PlaybackStatusBadges.forSynchronized(videoCount: 4, rate: 1.0, isMuted: false)
    #expect(badges.map(\.kind) == [.synchronized])
    #expect(badges.first?.text == "同期再生 4本")
  }

  @Test
  func synchronizedBadgeIsHiddenForASingleVideo() {
    for count in [0, 1] {
      let badges = PlaybackStatusBadges.forSynchronized(videoCount: count, rate: 1.0, isMuted: false)
      #expect(badges.isEmpty)
    }
  }

  @Test
  func synchronizedBadgeComesBeforeTheRate() {
    let badges = PlaybackStatusBadges.forSynchronized(videoCount: 2, rate: 1.25, isMuted: false)
    #expect(badges.map(\.kind) == [.synchronized, .rate])
  }
}
