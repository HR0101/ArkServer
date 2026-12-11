import Foundation
import JavaScriptCore
import Testing
@testable import ArkServer

/// Web クライアントの「Mac リモコン」（#122）。`client.js` の `remote-core` 区間は DOM に触れない純粋関数なので，
/// JavaScriptCore に読み込んで，表示値・シークの換算・送るコマンドの検証を確かめる。
struct WebClientRemoteTests {
  /// `remote-core` の区間だけを評価した，DOM の無い JS 環境。
  private static func makeCore() throws -> JSContext {
    let js = try WebClientResources.loadText(named: "client", extension: "js")
    let begin = try #require(js.range(of: "// ===== remote-core:begin"))
    let end = try #require(js.range(of: "// ===== remote-core:end ====="))
    let context = try #require(JSContext())
    var failure: String?
    context.exceptionHandler = { _, exception in failure = exception?.toString() }
    context.evaluateScript(String(js[begin.lowerBound..<end.upperBound]))
    #expect(failure == nil, "区間の評価でエラー: \(failure ?? "")")
    return context
  }

  private func string(_ context: JSContext, _ expression: String) -> String {
    context.evaluateScript(expression)?.toString() ?? ""
  }

  private func double(_ context: JSContext, _ expression: String) -> Double {
    context.evaluateScript(expression)?.toDouble() ?? .nan
  }

  /// 状態の JSON（サーバーが返す形）を作る。
  private func snapshot(
    available: Bool = true, title: String = "映画", current: Double = 30, duration: Double = 120,
    playing: Bool = true, volume: Double = 0.5, muted: Bool = false, prev: Bool = true, next: Bool = true
  ) -> String {
    """
    {"isAvailable":\(available),"videoID":"V","title":"\(title)","currentTime":\(current),"duration":\(duration),\
    "isPlaying":\(playing),"volume":\(volume),"isMuted":\(muted),"canPlayPrevious":\(prev),"canPlayNext":\(next)}
    """
  }

  // MARK: 時間の表示

  @Test func clockShowsMinutesAndSecondsAndOnlyAddsHoursWhenNeeded() throws {
    let core = try Self.makeCore()
    #expect(string(core, "formatRemoteClock(0)") == "0:00")
    #expect(string(core, "formatRemoteClock(5)") == "0:05")
    #expect(string(core, "formatRemoteClock(65)") == "1:05")
    #expect(string(core, "formatRemoteClock(3599)") == "59:59")
    #expect(string(core, "formatRemoteClock(3600)") == "1:00:00")
    #expect(string(core, "formatRemoteClock(3725)") == "1:02:05")
  }

  @Test func clockTruncatesFractionsAndTreatsBrokenInputAsZero() throws {
    let core = try Self.makeCore()
    #expect(string(core, "formatRemoteClock(59.99)") == "0:59")
    for input in ["-5", "NaN", "Infinity", "undefined", "null", "'abc'", "{}"] {
      #expect(string(core, "formatRemoteClock(\(input))") == "0:00", "入力 \(input)")
    }
  }

  // MARK: 画面に出す値

  @Test func viewOfAnActiveSessionDescribesTheMac() throws {
    let core = try Self.makeCore()
    core.evaluateScript("var v = remoteView(\(snapshot(current: 30, duration: 120, volume: 0.5)));")
    #expect(string(core, "String(v.available)") == "true")
    #expect(string(core, "v.title") == "映画")
    #expect(string(core, "v.position") == "0:30")
    #expect(string(core, "v.duration") == "2:00")
    #expect(double(core, "v.seekValue") == 250, "30/120 を 0〜1000 の目盛りで 250")
    #expect(double(core, "v.volumePercent") == 50)
    #expect(string(core, "v.playLabel") == "一時停止", "再生中は，押すと止まることを示す")
    #expect(string(core, "String(v.canPrevious) + String(v.canNext)") == "truetrue")
  }

  @Test func pausedAndMutedStatesChangeTheLabels() throws {
    let core = try Self.makeCore()
    core.evaluateScript("var v = remoteView(\(snapshot(playing: false, muted: true)));")
    #expect(string(core, "v.playLabel") == "再生")
    #expect(string(core, "v.muteLabel") == "消音を解除")
    #expect(string(core, "String(v.muted)") == "true")
  }

  @Test func navigationButtonsFollowWhatTheMacCanDo() throws {
    let core = try Self.makeCore()
    core.evaluateScript("var v = remoteView(\(snapshot(prev: false, next: true)));")
    #expect(string(core, "String(v.canPrevious)") == "false")
    #expect(string(core, "String(v.canNext)") == "true")
  }

  @Test func anUnavailableOrBrokenSessionShowsTheIdleView() throws {
    let core = try Self.makeCore()
    for input in [snapshot(available: false), "null", "undefined", "42", "'text'", "{}", "{\"isAvailable\":\"true\"}"] {
      core.evaluateScript("var v = remoteView(\(input));")
      #expect(string(core, "String(v.available)") == "false", "入力 \(input)")
      #expect(string(core, "v.position") == "0:00")
      #expect(double(core, "v.seekValue") == 0)
      #expect(string(core, "String(v.canPrevious) + String(v.canNext)") == "falsefalse")
    }
  }

  @Test func positionAndVolumeAreClampedIntoRange() throws {
    let core = try Self.makeCore()
    core.evaluateScript("var over = remoteView(\(snapshot(current: 500, duration: 120, volume: 7)));")
    #expect(double(core, "over.seekValue") == 1000, "位置は長さを超えない")
    #expect(string(core, "over.position") == "2:00")
    #expect(double(core, "over.volumePercent") == 100)
    core.evaluateScript("var under = remoteView(\(snapshot(current: -9, duration: 120, volume: -1)));")
    #expect(double(core, "under.seekValue") == 0)
    #expect(double(core, "under.volumePercent") == 0)
  }

  @Test func aZeroLengthVideoKeepsTheSeekBarAtTheStart() throws {
    let core = try Self.makeCore()
    core.evaluateScript("var v = remoteView(\(snapshot(current: 10, duration: 0)));")
    #expect(double(core, "v.seekValue") == 0, "長さが分からないときに 0 で割らない")
  }

  // MARK: シークの換算

  @Test func seekBarScaleConvertsToSeconds() throws {
    let core = try Self.makeCore()
    #expect(double(core, "remoteSeekSeconds(0, 120)") == 0)
    #expect(double(core, "remoteSeekSeconds(500, 120)") == 60)
    #expect(double(core, "remoteSeekSeconds(1000, 120)") == 120)
    #expect(double(core, "remoteSeekSeconds('250', 120)") == 30, "range の value は文字列で届く")
  }

  @Test func seekBarOutOfRangeValuesAreClampedAndUnknownLengthIsNotSent() throws {
    let core = try Self.makeCore()
    #expect(double(core, "remoteSeekSeconds(5000, 120)") == 120)
    #expect(double(core, "remoteSeekSeconds(-5, 120)") == 0)
    for duration in ["0", "-1", "NaN", "undefined", "null"] {
      #expect(string(core, "String(remoteSeekSeconds(500, \(duration)))") == "null", "長さ \(duration)")
    }
  }

  // MARK: 送るコマンド

  @Test func commandsWithoutAValueCarryOnlyTheAction() throws {
    let core = try Self.makeCore()
    for action in ["play", "pause", "togglePlayback", "previous", "next", "toggleMute", "close"] {
      #expect(string(core, "remoteCommandBody('\(action)')") == "{\"action\":\"\(action)\"}", "操作 \(action)")
    }
  }

  @Test func commandsWithAValueCarryIt() throws {
    let core = try Self.makeCore()
    #expect(string(core, "remoteCommandBody('seekBy', -10)") == "{\"action\":\"seekBy\",\"value\":-10}", "戻るのは負の値")
    #expect(string(core, "remoteCommandBody('seekBy', 10)") == "{\"action\":\"seekBy\",\"value\":10}")
    #expect(string(core, "remoteCommandBody('seekTo', 42.5)") == "{\"action\":\"seekTo\",\"value\":42.5}")
    #expect(string(core, "remoteCommandBody('setVolume', 0.25)") == "{\"action\":\"setVolume\",\"value\":0.25}")
  }

  @Test func volumeAndAbsoluteSeekAreClampedBeforeSending() throws {
    let core = try Self.makeCore()
    #expect(string(core, "remoteCommandBody('setVolume', 3)") == "{\"action\":\"setVolume\",\"value\":1}")
    #expect(string(core, "remoteCommandBody('setVolume', -3)") == "{\"action\":\"setVolume\",\"value\":0}")
    #expect(string(core, "remoteCommandBody('seekTo', -5)") == "{\"action\":\"seekTo\",\"value\":0}")
  }

  @Test func unknownActionsAndBrokenValuesAreNeverSent() throws {
    let core = try Self.makeCore()
    for action in ["'format'", "'Play'", "''", "undefined", "null", "'seekto'", "'__proto__'", "{}"] {
      #expect(string(core, "String(remoteCommandBody(\(action)))") == "null", "操作 \(action)")
    }
    for value in ["undefined", "null", "NaN", "Infinity", "'abc'", "''", "true", "{}"] {
      #expect(string(core, "String(remoteCommandBody('seekBy', \(value)))") == "null", "値 \(value)")
      #expect(string(core, "String(remoteCommandBody('setVolume', \(value)))") == "null", "音量の値 \(value)")
    }
  }

  @Test func everyActionTheClientSendsIsOneTheServerUnderstands() throws {
    let core = try Self.makeCore()
    let actions = string(core, "REMOTE_ACTIONS.join(',')").split(separator: ",").map(String.init)
    // サーバー側の `RemotePlaybackAction`（rawValue がそのまま JSON の action）と同じ集合であること
    let server: Set<String> = Set(
      [RemotePlaybackAction.play, .pause, .togglePlayback, .seekTo, .seekBy, .previous, .next, .setVolume, .toggleMute, .close]
        .map(\.rawValue))
    #expect(Set(actions) == server)
    for action in actions {
      let body = string(core, "remoteCommandBody('\(action)', 1)")
      let request = try JSONDecoder().decode(RemotePlaybackCommandRequest.self, from: Data(body.utf8))
      #expect(request.action.rawValue == action, "サーバーが読める形で送る: \(action)")
    }
  }
}
