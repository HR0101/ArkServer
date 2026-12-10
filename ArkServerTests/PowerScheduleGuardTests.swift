import Testing
@testable import ArkServer

/// `pmset repeat cancel` が，利用者がほかに設定した電源スケジュールまで消さないための判定（#91）。
struct PowerScheduleGuardTests {
  private let ours = "wakepoweron at 8:58AM every day"

  @Test func readsOnlyTheRepeatingSection() {
    // 一度だけの起床予約（ほかのアプリが入れるもの）は，repeat cancel では消えないので含めない
    let output = """
      Repeating power events:
        wakepoweron at 8:58AM every day
        shutdown at 11:00PM weekdays only
      Scheduled power events:
       [0]  wake at 12/10/2026 17:44:09 by 'com.apple.alarm.user-invisible'
      """
    #expect(PowerScheduleGuard.repeatingEvents(fromSchedOutput: output)
      == ["wakepoweron at 8:58AM every day", "shutdown at 11:00PM weekdays only"])
  }

  @Test func noRepeatingSectionMeansNoEvents() {
    let output = """
      Scheduled power events:
       [0]  wake at 12/11/2026 01:00:00 by 'com.apple.alarm.user-visible'
      """
    #expect(PowerScheduleGuard.repeatingEvents(fromSchedOutput: output).isEmpty)
    #expect(PowerScheduleGuard.repeatingEvents(fromSchedOutput: "").isEmpty)
  }

  @Test func ownedEventsAreTheLinesAddedByTheApp() {
    let user = "shutdown at 11:00PM weekdays only"
    #expect(PowerScheduleGuard.ownedEvents(before: [user], after: [user, ours], previouslyOwned: []) == [ours])
    #expect(PowerScheduleGuard.ownedEvents(before: [], after: [ours], previouslyOwned: []) == [ours])
  }

  @Test func reapplyingTheSameScheduleKeepsOwnership() {
    // 同じ内容で設定し直すと，前後で差が出ない．以前の記録から引き継ぐ
    #expect(PowerScheduleGuard.ownedEvents(before: [ours], after: [ours], previouslyOwned: [ours]) == [ours])
    // 消えた行は引き継がない
    #expect(PowerScheduleGuard.ownedEvents(before: [ours], after: [], previouslyOwned: [ours]).isEmpty)
  }

  @Test func nothingToCancelWhenThereAreNoRepeatingEvents() {
    #expect(PowerScheduleGuard.decideCancel(current: [], owned: [ours], legacyTimeHints: []) == .nothingToCancel)
    #expect(PowerScheduleGuard.decideCancel(current: [], owned: [], legacyTimeHints: []) == .nothingToCancel)
  }

  @Test func cancelsWhenOnlyOurEventsRemain() {
    #expect(PowerScheduleGuard.decideCancel(current: [ours], owned: [ours], legacyTimeHints: []) == .cancelOurs)
  }

  @Test func keepsEventsTheUserSetThemselves() {
    let user = "sleep at 1:00AM every day"
    let decision = PowerScheduleGuard.decideCancel(current: [ours, user], owned: [ours], legacyTimeHints: [])
    #expect(decision == .keepForeign([user]))
    // 自分のものが無く，ほかのイベントだけがあるとき
    #expect(PowerScheduleGuard.decideCancel(current: [user], owned: [ours], legacyTimeHints: []) == .keepForeign([user]))
  }

  @Test func whenOurEntryWasChangedByTheUserItIsNotTouched() {
    let changed = "wakepoweron at 7:00AM weekdays only"
    #expect(PowerScheduleGuard.decideCancel(current: [changed], owned: [ours], legacyTimeHints: []) == .keepForeign([changed]))
  }

  @Test func withoutARecordOnlyAWakeLineAtOurTimeCountsAsOurs() {
    let hints = PowerScheduleGuard.timeHints(hour: 8, minute: 58)
    // 記録が無い（以前の版で設定した）ときは，起床の行で，設定した時刻を含むものだけ自分のものとみなす
    #expect(PowerScheduleGuard.decideCancel(current: [ours], owned: [], legacyTimeHints: hints) == .cancelOurs)
    #expect(PowerScheduleGuard.decideCancel(current: ["wakepoweron at 08:58 every day"], owned: [], legacyTimeHints: hints) == .cancelOurs)
    let other = "wakepoweron at 9:30AM every day"
    #expect(PowerScheduleGuard.decideCancel(current: [other], owned: [], legacyTimeHints: hints) == .keepForeign([other]))
    // 起床以外の行は，時刻が同じでも自分のものとはみなさない
    let sleep = "sleep at 8:58AM every day"
    #expect(PowerScheduleGuard.decideCancel(current: [ours, sleep], owned: [], legacyTimeHints: hints) == .keepForeign([sleep]))
  }

  @Test func timeHintsDoNotMatchInsideALargerTime() {
    // 「1:58PM」は「11:58PM」の一部に当たってはいけない
    let hints = PowerScheduleGuard.timeHints(hour: 13, minute: 58)
    let elevenFiftyEight = "wakepoweron at 11:58PM every day"
    #expect(PowerScheduleGuard.decideCancel(current: [elevenFiftyEight], owned: [], legacyTimeHints: hints) == .keepForeign([elevenFiftyEight]))
    #expect(PowerScheduleGuard.decideCancel(current: ["wakepoweron at 1:58PM every day"], owned: [], legacyTimeHints: hints) == .cancelOurs)
  }

  @Test func timeHintsCoverTwelveAndTwentyFourHourNotation() {
    #expect(PowerScheduleGuard.timeHints(hour: 0, minute: 5) == ["12:05AM", "12:05 AM", "00:05"])
    #expect(PowerScheduleGuard.timeHints(hour: 12, minute: 0) == ["12:00PM", "12:00 PM", "12:00"])
    #expect(PowerScheduleGuard.timeHints(hour: 23, minute: 59) == ["11:59PM", "11:59 PM", "23:59"])
  }
}
