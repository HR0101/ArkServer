// ArkServerTests/CompanionLogicTests.swift

import Foundation
import MediaServerKit
import Testing
@testable import ArkServer

/// 手元の端末との連携（#147 字幕と A-B ループ・#152 手元で聴く・#153 リアクション）の純粋な計算と，HTTP の要求の検査。
struct CompanionLensTests {
    @Test func loopRangeAddsPaddingAndKeepsAMinimumLength() {
        #expect(CompanionLens.loopRange(start: 12, end: 15, duration: 100) == 11.75...15.25)
        // 先頭より前へは出ない
        #expect(CompanionLens.loopRange(start: 0.1, end: 2, duration: 100) == 0...2.25)
        // ごく短い字幕でも，最短の長さは確保する
        let short = CompanionLens.loopRange(start: 10, end: 10, duration: 100)
        #expect(short.upperBound - short.lowerBound >= CompanionLens.minimumLoopSeconds)
    }

    @Test func loopRangeStaysInsideTheVideo() {
        let range = CompanionLens.loopRange(start: 98, end: 99.9, duration: 100)
        #expect(range.upperBound == 100)
        #expect(range.lowerBound == 97.75)
        // 長さが分からない（0）ときは，上限で切らない
        #expect(abs(CompanionLens.loopRange(start: 98, end: 99.9, duration: 0).upperBound - 100.15) < 1e-9)
    }

    @Test func bilingualCuesPairOverlappingSecondaryLines() {
        let primary = [
            SubtitleCue(start: 1, end: 3, text: "Let's go"),
            SubtitleCue(start: 4, end: 6, text: "Wait"),
            SubtitleCue(start: 10, end: 12, text: "Alone"),
        ]
        let secondary = [
            SubtitleCue(start: 0.9, end: 3.1, text: "行こう"),
            SubtitleCue(start: 4.2, end: 5, text: "待って"),
            SubtitleCue(start: 5, end: 5.8, text: "ねえ"),
            SubtitleCue(start: 7, end: 8, text: "（どこにも重ならない）"),
        ]
        let cues = CompanionLens.bilingualCues(primary: primary, secondary: secondary, duration: 60)
        #expect(cues.map(\.primary) == ["Let's go", "Wait", "Alone"])
        #expect(cues.map(\.secondary) == ["行こう", "待って\nねえ", nil])
        #expect(cues.map(\.index) == [0, 1, 2])
        #expect(cues[0].loopStart == 0.75)
        #expect(cues[0].loopEnd == 3.25)
    }

    @Test func aLongSecondaryLineIsAttachedToEveryPrimaryLineItSpans() {
        let primary = [
            SubtitleCue(start: 1, end: 2, text: "A"),
            SubtitleCue(start: 2, end: 3, text: "B"),
            SubtitleCue(start: 5, end: 6, text: "C"),
        ]
        // 先に始まり，長く続く対訳（あとの主の字幕とも重なる）と，そのあいだの短い対訳
        let secondary = [
            SubtitleCue(start: 0, end: 5.5, text: "長い"),
            SubtitleCue(start: 1, end: 1.5, text: "短い"),
        ]
        let cues = CompanionLens.bilingualCues(primary: primary, secondary: secondary, duration: 0)
        #expect(cues.map(\.secondary) == ["長い\n短い", "長い", "長い"])
    }

    @Test func withoutSecondaryEveryLineHasOnlyThePrimaryText() {
        let cues = CompanionLens.bilingualCues(primary: [SubtitleCue(start: 1, end: 2, text: "x")], secondary: [], duration: 10)
        #expect(cues.count == 1)
        #expect(cues[0].secondary == nil)
        // 対訳が無いときは，JSON に secondary のキー自体を出さない
        let json = String(decoding: try! JSONEncoder().encode(cues[0]), as: UTF8.self)
        #expect(!json.contains("secondary"))
    }

    @Test func secondaryFileIsTheFirstCandidateInAnotherLanguage() {
        let dir = URL(fileURLWithPath: "/movies")
        let plain = dir.appendingPathComponent("movie.srt")
        let ja = dir.appendingPathComponent("movie.ja.srt")
        let jaVTT = dir.appendingPathComponent("movie.ja.vtt")
        let en = dir.appendingPathComponent("movie.en.srt")
        #expect(CompanionLens.secondaryFile(among: [ja, jaVTT, en], selected: ja) == en)
        #expect(CompanionLens.secondaryFile(among: [ja, jaVTT, en], selected: en) == ja)
        #expect(CompanionLens.secondaryFile(among: [plain, ja], selected: plain) == ja)
        #expect(CompanionLens.secondaryFile(among: [ja, jaVTT], selected: ja) == nil, "同じ言語しか無ければ対訳なし")
        #expect(CompanionLens.secondaryFile(among: [ja], selected: ja) == nil)
    }

    @Test func languageTagReadsOnlyLanguageLikeParts() {
        #expect(CompanionLens.languageTag(ofSubtitleFileName: "movie.ja.srt") == "ja")
        #expect(CompanionLens.languageTag(ofSubtitleFileName: "movie.EN-us.vtt") == "en-us")
        #expect(CompanionLens.languageTag(ofSubtitleFileName: "movie.srt") == "")
        #expect(CompanionLens.languageTag(ofSubtitleFileName: "movie.2.srt") == "")
    }
}

struct WhisperSyncTests {
    private func clock(time: Double = 10, playing: Bool = true, rate: Double = 1, capturedAt: Double = 1_000,
                       duration: Double = 100, loop: ClosedRange<Double>? = nil) -> CompanionPlaybackClock {
        CompanionPlaybackClock(
            isAvailable: true, videoID: "V", currentTime: time, duration: duration, isPlaying: playing, rate: rate,
            capturedAt: capturedAt, isMuted: false, abLoop: loop, isSubtitleOverlayHidden: false
        )
    }

    @Test func mediaTimeAdvancesWhilePlayingAtTheCurrentRate() {
        #expect(clock().mediaTime(at: 1_000.5) == 10.5)
        #expect(clock(rate: 2).mediaTime(at: 1_000.5) == 11)
        #expect(clock(playing: false).mediaTime(at: 1_005) == 10, "止まっていれば進めない")
    }

    @Test func mediaTimeDoesNotRunAwayOrPassTheEnd() {
        // 更新が途絶えても，進めるのは上限まで
        #expect(clock().mediaTime(at: 1_060) == 10 + WhisperSync.maxExtrapolationSeconds)
        #expect(clock(time: 99.5, duration: 100).mediaTime(at: 1_001.5) == 100)
        #expect(clock(time: 14.8, loop: 10...15).mediaTime(at: 1_001) == 15, "A-B ループの終わりで止める")
        #expect(clock().mediaTime(at: 990) == 10, "時計が戻っても巻き戻さない")
    }

    @Test func stateResponseCarriesTheAdvancedTimeAndLoop() throws {
        let response = CompanionStateResponse(clock: clock(loop: 10...15), listenerCount: 2, now: 1_000.25)
        #expect(response.mediaTime == 10.25)
        #expect(response.abLoopStart == 10)
        #expect(response.abLoopEnd == 15)
        #expect(response.listenerCount == 2)
        #expect(response.serverTime == 1_000.25)
        let idle = CompanionStateResponse(clock: .idle, listenerCount: 0, now: 5)
        #expect(!idle.isAvailable)
        #expect(idle.abLoopStart == nil)
    }

    @Test func firstListenerMutesTheHostAndLastOneRestoresIt() {
        var listeners = WhisperSyncListeners()
        let first = listeners.join(id: "phone-1", now: 0, hostIsMuted: false)
        #expect(first == .muteHost)
        let second = listeners.join(id: "phone-2", now: 1, hostIsMuted: true)
        #expect(second == WhisperSyncListeners.Transition.none, "2 台目では何もしない（消音前の状態も 1 台目のときのまま）")
        #expect(listeners.count == 2)
        let leaveFirst = listeners.leave(id: "phone-1")
        #expect(leaveFirst == .none)
        let leaveUnknown = listeners.leave(id: "unknown")
        #expect(leaveUnknown == .none)
        let leaveLast = listeners.leave(id: "phone-2")
        #expect(leaveLast == .restoreHost(wasMuted: false))
        #expect(listeners.isEmpty)
    }

    @Test func aHostThatWasAlreadyMutedStaysMutedAfterListening() {
        var listeners = WhisperSyncListeners()
        _ = listeners.join(id: "phone", now: 0, hostIsMuted: true)
        let transition = listeners.leave(id: "phone")
        #expect(transition == .restoreHost(wasMuted: true))
    }

    @Test func silentListenersExpire() {
        var listeners = WhisperSyncListeners()
        _ = listeners.join(id: "a", now: 0, hostIsMuted: false)
        _ = listeners.join(id: "b", now: 0, hostIsMuted: false)
        listeners.touch(id: "b", now: 10)
        listeners.touch(id: "ghost", now: 10)
        #expect(listeners.count == 2, "聴いていない端末の便りでは増えない")
        let partial = listeners.expire(now: 16)
        #expect(partial == .none)
        #expect(listeners.lastSeen.keys.sorted() == ["b"])
        let all = listeners.expire(now: 26)
        #expect(all == .restoreHost(wasMuted: false))
    }

    @Test func invalidOrTooManyListenersAreRefused() {
        var listeners = WhisperSyncListeners()
        for bad in ["", "../etc", String(repeating: "a", count: 65)] {
            let refused = listeners.join(id: bad, now: 0, hostIsMuted: false)
            #expect(refused == nil, "\(bad)")
        }
        for index in 0..<WhisperSync.maxListeners {
            let joined = listeners.join(id: "p\(index)", now: 0, hostIsMuted: false)
            #expect(joined != nil)
        }
        let overLimit = listeners.join(id: "one-more", now: 0, hostIsMuted: false)
        #expect(overLimit == nil)
        let known = listeners.join(id: "p0", now: 1, hostIsMuted: false)
        #expect(known == WhisperSyncListeners.Transition.none, "上限でも，すでに聴いている端末の便りは受け付ける")
    }
}

struct LiveReactionDeckTests {
    @Test func reactionsAreStampedWithTheMacPositionAndSanitized() throws {
        var deck = LiveReactionDeck()
        let request = LiveReactionRequest(emoji: "👍", message: "  いい\nシーン  ", author: String(repeating: "名", count: 40))
        let note = try deck.add(request, videoID: "V", timestampSeconds: 12.5, now: 100).get()
        #expect(note.timestampSeconds == 12.5)
        #expect(note.message == "いい シーン")
        #expect(note.author.count == LiveReactionDeck.maxAuthorLength)
        #expect(deck.notes.count == 1)
    }

    @Test func unsupportedEmojiOrNoPlaybackIsRefused() {
        var deck = LiveReactionDeck()
        let badEmoji = deck.add(LiveReactionRequest(emoji: "<script>"), videoID: "V", timestampSeconds: 1, now: 0)
        #expect(badEmoji == .failure(.unsupportedEmoji))
        let noPlayback = deck.add(LiveReactionRequest(emoji: "👍"), videoID: nil, timestampSeconds: 1, now: 0)
        #expect(noPlayback == .failure(.noActivePlayback))
        #expect(deck.notes.isEmpty)
    }

    @Test func changingTheVideoDropsTheOldReactions() {
        var deck = LiveReactionDeck()
        _ = deck.add(LiveReactionRequest(emoji: "👍"), videoID: "A", timestampSeconds: 1, now: 0)
        _ = deck.add(LiveReactionRequest(emoji: "🔥"), videoID: "B", timestampSeconds: 2, now: 1)
        #expect(deck.notes.map(\.emoji) == ["🔥"])
        #expect(deck.videoID == "B")
    }

    @Test func recentShowsOnlyFreshReactionsAndTimelineSortsByPosition() {
        var deck = LiveReactionDeck()
        _ = deck.add(LiveReactionRequest(emoji: "👍"), videoID: "V", timestampSeconds: 30, now: 0)
        _ = deck.add(LiveReactionRequest(emoji: "😂"), videoID: "V", timestampSeconds: 10, now: 5)
        #expect(deck.recent(now: 5.5).map(\.emoji) == ["👍", "😂"])
        #expect(deck.recent(now: 7).map(\.emoji) == ["😂"], "受け取ってから表示の秒数を過ぎたら消す")
        #expect(deck.timeline.map(\.timestampSeconds) == [10, 30])
    }

    @Test func theDeckKeepsOnlyTheNewestNotes() {
        var deck = LiveReactionDeck()
        for index in 0..<(LiveReactionDeck.maxNotes + 5) {
            _ = deck.add(LiveReactionRequest(emoji: "👍"), videoID: "V", timestampSeconds: Double(index), now: Double(index))
        }
        #expect(deck.notes.count == LiveReactionDeck.maxNotes)
        #expect(deck.notes.first?.timestampSeconds == 5)
    }
}

struct CompanionAPITests {
    private func status(_ response: APIResponse) -> String {
        switch response {
        case .json: return "json"
        case .badRequest: return "400"
        case .conflict: return "409"
        case .notFound: return "404"
        default: return "other"
        }
    }

    private func json(_ response: APIResponse) throws -> [String: Any] {
        guard case .json(let data, _) = response else { throw CocoaError(.coderInvalidValue) }
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    @Test func commandsAreCheckedBeforeReachingThePlayer() {
        func step(_ body: String) -> String {
            switch CompanionAPI.prepareCommand(body: Data(body.utf8)) {
            case .run(let command): return command.action.rawValue
            case .respond(let response): return status(response)
            }
        }
        #expect(step(#"{"action":"setABLoop","start":1,"end":2.5}"#) == "setABLoop")
        #expect(step(#"{"action":"setABLoop","start":3,"end":2}"#) == "400")
        #expect(step(#"{"action":"setABLoop","start":-1,"end":2}"#) == "400")
        #expect(step(#"{"action":"setABLoop","start":1}"#) == "400")
        #expect(step(#"{"action":"clearABLoop"}"#) == "clearABLoop")
        #expect(step(#"{"action":"setSubtitleOverlayHidden","hidden":true}"#) == "setSubtitleOverlayHidden")
        #expect(step(#"{"action":"setSubtitleOverlayHidden"}"#) == "400")
        #expect(step(#"{"action":"explode"}"#) == "400")
        #expect(step("not json") == "400")
    }

    @Test func listenRequestsNeedAValidDeviceID() {
        func step(_ body: String) -> String {
            switch CompanionAPI.prepareListen(body: Data(body.utf8)) {
            case .run(let request): return "\(request.deviceID) \(request.active)"
            case .respond(let response): return status(response)
            }
        }
        #expect(step(#"{"deviceID":"web-abc","active":true}"#) == "web-abc true")
        #expect(step(#"{"deviceID":"web abc","active":true}"#) == "400")
        #expect(step(#"{"deviceID":"web-abc"}"#) == "400")
        #expect(status(CompanionAPI.listenResult(nil)) == "409")
        #expect(status(CompanionAPI.listenResult(CompanionListenResponse(listenerCount: 1, isMuted: true))) == "json")
        #expect(CompanionAPI.listenerID(fromQuery: "web-1") == "web-1")
        #expect(CompanionAPI.listenerID(fromQuery: "a/b") == nil)
        #expect(CompanionAPI.listenerID(fromQuery: nil) == nil)
    }

    @Test func reactionsAcceptOnlyTheOfferedEmoji() {
        func step(_ body: String) -> String {
            switch CompanionAPI.prepareReaction(body: Data(body.utf8)) {
            case .run(let request): return request.emoji
            case .respond(let response): return status(response)
            }
        }
        #expect(step(#"{"emoji":"🔥","message":"x"}"#) == "🔥")
        #expect(step(#"{"emoji":"💩"}"#) == "400")
        #expect(step(#"{"message":"x"}"#) == "400")
        #expect(status(CompanionAPI.reactionResult(.failure(.noActivePlayback))) == "409")
        #expect(status(CompanionAPI.reactionResult(.failure(.unsupportedEmoji))) == "400")
    }

    @Test func subtitlesJoinTheSecondaryFileReadThroughTheReader() throws {
        let secondaryURL = URL(fileURLWithPath: "/movies/movie.en.srt")
        let source = CompanionSubtitleSource(
            videoID: "V",
            duration: 30,
            primaryName: "movie.ja.srt",
            primaryCues: [SubtitleCue(start: 1, end: 2, text: "行こう")],
            secondaryURL: secondaryURL
        )
        var readURLs: [URL] = []
        let response = CompanionAPI.subtitles(source: source) { url in
            readURLs.append(url)
            return [SubtitleCue(start: 1, end: 2, text: "Let's go")]
        }
        #expect(readURLs == [secondaryURL])
        let object = try json(response)
        #expect(object["videoID"] as? String == "V")
        #expect(object["secondaryName"] as? String == "movie.en.srt")
        let cues = try #require(object["cues"] as? [[String: Any]])
        #expect(cues.first?["primary"] as? String == "行こう")
        #expect(cues.first?["secondary"] as? String == "Let's go")

        // 対訳が読めなければ，主の字幕だけを返す
        let unreadable = try json(CompanionAPI.subtitles(source: source) { _ in nil })
        #expect(unreadable["secondaryName"] == nil)
        // 字幕を表示していなければ，空の一覧
        let none = try json(CompanionAPI.subtitles(source: nil) { _ in nil })
        #expect((none["cues"] as? [Any])?.isEmpty == true)
    }

    @Test func openRequestsCarryAValidStartPosition() {
        let video = VideoItem(id: UUID(), originalFilename: "a.mp4", internalFilename: "a.mp4", duration: 60, importDate: Date(), creationDate: nil, fileHash: "h")
        let snapshot = LibrarySnapshotData(videos: [video], albums: [])
        func start(_ extra: String) -> Double?? {
            let body = #"{"videoID":"\#(video.id.uuidString)"\#(extra)}"#
            guard case .run(let open) = RemotePlaybackAPI.prepareOpen(body: Data(body.utf8), snapshot: snapshot) else { return nil }
            return .some(open.startSeconds)
        }
        #expect(start(#","startSeconds":42.5"#) == .some(42.5))
        #expect(start("") == .some(nil))
        #expect(start(#","startSeconds":-3"#) == .some(nil), "負の位置は無視して前回の続きから")
    }
}
