import Foundation
import JavaScriptCore
import MediaServerKit
import Testing
@testable import ArkServer

/// Web クライアントの「手元の端末との連携」（#147・#152・#153）。`client.js` の `companion-core` 区間は DOM に触れない
/// 純粋関数なので，JavaScriptCore に読み込んで，字幕の検証・いまの字幕の探し方・音声の合わせ方・送る本文を確かめる。
struct WebClientCompanionTests {
  /// `companion-core` の区間だけを評価した，DOM の無い JS 環境。
  private static func makeCore() throws -> JSContext {
    let js = try WebClientResources.loadText(named: "client", extension: "js")
    let begin = try #require(js.range(of: "// ===== companion-core:begin"))
    let end = try #require(js.range(of: "// ===== companion-core:end ====="))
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

  private func json(_ context: JSContext, _ expression: String) throws -> [String: Any] {
    let text = string(context, "JSON.stringify(\(expression))")
    return try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
  }

  // MARK: 字幕（#147）

  @Test func cuesFromTheServerAreValidatedAndBrokenRowsDropped() throws {
    let core = try Self.makeCore()
    // サーバーの応答（CompanionLensSubtitles）をそのまま JSON にして渡す
    let cues = CompanionLens.bilingualCues(
      primary: [.init(start: 1, end: 3, text: "Let's go"), .init(start: 4, end: 6, text: "Wait")],
      secondary: [.init(start: 1, end: 3, text: "行こう")],
      duration: 60
    )
    let wire = String(decoding: try JSONEncoder().encode(
      CompanionLensSubtitles(videoID: "V", primaryName: "a.en.srt", secondaryName: "a.ja.srt", cues: cues)
    ), as: UTF8.self)
    core.evaluateScript("var parsed = companionCues(\(wire));")
    #expect(double(core, "parsed.length") == 2)
    #expect(string(core, "parsed[0].secondary") == "行こう")
    #expect(string(core, "parsed[1].secondary") == "")
    #expect(double(core, "parsed[0].loopStart") == 0.75)
    #expect(double(core, "parsed[0].loopEnd") == 3.25)

    core.evaluateScript(#"var broken = companionCues({cues:[{start:'1',end:2,primary:'x'},{start:3,end:2,primary:'y'},{start:1,end:2},null,{start:5,end:6,primary:'ok'}]});"#)
    #expect(double(core, "broken.length") == 1)
    #expect(string(core, "broken[0].primary") == "ok")
    #expect(double(core, "broken[0].loopStart") == 5, "区間が無ければ字幕の区間を使う")
    for input in ["null", "undefined", "{}", "{cues:'x'}", "[]"] {
      #expect(double(core, "companionCues(\(input)).length") == 0, "入力 \(input)")
    }
  }

  @Test func theActiveCueIsFoundIncludingOverlaps() throws {
    let core = try Self.makeCore()
    core.evaluateScript(#"var cues = companionCues({cues:[{start:1,end:3,primary:'a'},{start:2.5,end:4,primary:'b'},{start:6,end:8,primary:'c'}]});"#)
    let expected: [(String, Double)] = [("0.5", -1), ("1", 0), ("2.7", 1), ("3.5", 1), ("4.5", -1), ("7", 2), ("9", -1), ("NaN", -1), ("'x'", -1)]
    for (time, index) in expected {
      #expect(double(core, "companionCueIndexAt(cues, \(time))") == index, "時刻 \(time)")
    }
    #expect(double(core, "companionCueIndexAt([], 1)") == -1)
  }

  @Test func commandBodiesMatchWhatTheServerDecodes() throws {
    let core = try Self.makeCore()
    // JS が作った本文を，サーバーの検査（CompanionAPI.prepareCommand）に通す
    func serverAccepts(_ expression: String) -> CompanionCommandRequest? {
      let body = string(core, expression)
      guard case .run(let command) = CompanionAPI.prepareCommand(body: Data(body.utf8)) else { return nil }
      return command
    }
    let loop = try #require(serverAccepts("companionCommandBody('setABLoop', 1.5, 4)"))
    #expect(loop.action == .setABLoop)
    #expect(loop.start == 1.5)
    #expect(loop.end == 4)
    #expect(serverAccepts("companionCommandBody('clearABLoop')")?.action == .clearABLoop)
    #expect(serverAccepts("companionCommandBody('setSubtitleOverlayHidden', true)")?.hidden == true)
    #expect(serverAccepts("companionCommandBody('setSubtitleOverlayHidden', false)")?.hidden == false)

    for bad in ["'setABLoop', 4, 1", "'setABLoop', -1, 2", "'setABLoop', 'a', 2", "'explode'"] {
      #expect(core.evaluateScript("companionCommandBody(\(bad))")?.isNull == true, "\(bad) は送らない")
    }
  }

  @Test func deviceIDKeepsAValidSavedOneOrMakesOneTheServerAccepts() throws {
    let core = try Self.makeCore()
    #expect(string(core, "companionDeviceID('web-abc', 'zzz')") == "web-abc")
    let made = string(core, "companionDeviceID('../bad id', 'a.b/c-9!')")
    #expect(made == "web-abc9")
    #expect(WhisperSyncListeners.isValidDeviceID(made))
    let long = string(core, "companionDeviceID(null, '\(String(repeating: "x", count: 100))')")
    #expect(WhisperSyncListeners.isValidDeviceID(long))
  }

  // MARK: 手元で聴く（#152）

  @Test func whisperTargetCompensatesForTheTripAndTheEarphoneDelay() throws {
    let core = try Self.makeCore()
    // 往復 0.1 秒の半分と，受け取ってからの 0.05 秒だけ進め，補正 +100ms を足す
    #expect(abs(double(core, "whisperTarget({mediaTime:10,isPlaying:true,rate:1,duration:100}, 0.1, 0.05, 100)") - 10.2) < 1e-9)
    // 速度 2 倍なら，経過の分も 2 倍
    #expect(abs(double(core, "whisperTarget({mediaTime:10,isPlaying:true,rate:2,duration:100}, 0.2, 0, 0)") - 10.2) < 1e-9)
    // 止まっていれば進めない（補正だけ足す）
    #expect(abs(double(core, "whisperTarget({mediaTime:10,isPlaying:false,rate:1}, 1, 1, -200)") - 9.8) < 1e-9)
    // 補正は ±500ms まで，位置は 0〜長さ
    #expect(abs(double(core, "whisperTarget({mediaTime:10,isPlaying:false}, 0, 0, 5000)") - 10.5) < 1e-9)
    #expect(double(core, "whisperTarget({mediaTime:0.1,isPlaying:false}, 0, 0, -500)") == 0)
    #expect(double(core, "whisperTarget({mediaTime:99.9,isPlaying:true,rate:1,duration:100}, 2, 0, 0)") == 100)
    for broken in ["null", "{}", "{mediaTime:'x'}"] {
      #expect(core.evaluateScript("whisperTarget(\(broken), 0, 0, 0)")?.isNull == true, "\(broken)")
    }
  }

  @Test func whisperPlanNudgesSmallDriftAndJumpsOverLargeDrift() throws {
    let core = try Self.makeCore()
    let inSync = try json(core, "whisperPlan(10, 10.01, 1, true)")
    #expect(inSync["rate"] as? Double == 1)
    #expect(inSync["seekTo"] is NSNull)

    let behind = try json(core, "whisperPlan(10, 9.9, 1, true)")
    #expect(behind["rate"] as? Double == 1.02, "遅れていれば少し速く（上限 1.02 倍）")
    let ahead = try json(core, "whisperPlan(10, 10.1, 1, true)")
    #expect(ahead["rate"] as? Double == 0.98, "進んでいれば少し遅く（下限 0.98 倍）")
    let slight = try json(core, "whisperPlan(10, 9.97, 1.5, true)")
    #expect(abs((slight["rate"] as? Double ?? 0) - 1.5 * 1.015) < 1e-9, "Mac の速度を基準に寄せる")

    let far = try json(core, "whisperPlan(10, 8, 1, true)")
    #expect(far["seekTo"] as? Double == 10)
    #expect(far["pause"] as? Bool == false)

    let paused = try json(core, "whisperPlan(10, 10.1, 1, false)")
    #expect(paused["pause"] as? Bool == true)
    #expect(paused["seekTo"] is NSNull, "止まっていて近ければ位置はそのまま")
  }

  // MARK: リアクション（#153）

  @Test func reactionEmojiMatchTheServerAndThePage() throws {
    let core = try Self.makeCore()
    let jsEmoji = string(core, "JSON.stringify(COMPANION_REACTION_EMOJI)")
    let decoded = try JSONDecoder().decode([String].self, from: Data(jsEmoji.utf8))
    #expect(decoded == LiveReactionDeck.allowedEmoji, "client.js とサーバーの選べる絵文字が食い違っている")

    // ページの絵文字ボタン（data-emoji）も同じものだけ
    let html = try WebClientResources.loadText(named: "index", extension: "html")
    let regex = try NSRegularExpression(pattern: #"data-emoji="([^"]+)""#)
    let buttons = regex.matches(in: html, range: NSRange(html.startIndex..., in: html)).compactMap {
      Range($0.range(at: 1), in: html).map { String(html[$0]) }
    }
    #expect(buttons == LiveReactionDeck.allowedEmoji)
  }

  @Test func reactionBodiesAreTidiedAndAcceptedByTheServer() throws {
    let core = try Self.makeCore()
    let body = string(core, "reactionBody('🔥', '  熱い\\nシーン ', '名前')")
    guard case .run(let request) = CompanionAPI.prepareReaction(body: Data(body.utf8)) else {
      Issue.record("サーバーが受け付けない本文: \(body)")
      return
    }
    #expect(request.emoji == "🔥")
    #expect(request.message == "熱い シーン")
    #expect(request.author == "名前")

    let long = string(core, "JSON.parse(reactionBody('👍', '\(String(repeating: "あ", count: 200))', '')).message.length")
    #expect(Int(long) == LiveReactionDeck.maxMessageLength)
    #expect(core.evaluateScript("reactionBody('💩', 'x', 'y')")?.isNull == true)
  }
}
