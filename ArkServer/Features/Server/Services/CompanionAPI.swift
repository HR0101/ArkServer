import Foundation
import MediaServerKit

// MARK: - 手元の端末との連携（#147・#152・#153）

/// `/remote/companion/...` の要求の検査と応答の組み立て．HTTP サーバーの種類に依らない純粋な部分．
nonisolated enum CompanionAPI {
    /// `GET /remote/companion/state`．端末ごとに刻々と変わるので，キャッシュさせない．
    static func state(clock: CompanionPlaybackClock, listenerCount: Int, now: Double) -> APIResponse {
        let response = CompanionStateResponse(clock: clock, listenerCount: listenerCount, now: now)
        guard let data = try? JSONEncoder().encode(response) else { return .internalError }
        return .json(data, noStore: true)
    }

    /// `GET /remote/companion/state?listener=` の端末 ID．形が正しいときだけ返す．
    static func listenerID(fromQuery value: String?) -> String? {
        guard let value, WhisperSyncListeners.isValidDeviceID(value) else { return nil }
        return value
    }

    /// `POST /remote/companion/command` の本文．
    static func prepareCommand(body: Data) -> APIStep<CompanionCommandRequest> {
        guard let command = try? JSONDecoder().decode(CompanionCommandRequest.self, from: body) else {
            return .respond(.badRequest("Invalid request body"))
        }
        switch command.action {
        case .setABLoop:
            guard let start = command.start, let end = command.end,
                  start.isFinite, end.isFinite, start >= 0, end > start else {
                return .respond(.badRequest("Invalid loop range"))
            }
        case .setSubtitleOverlayHidden:
            guard command.hidden != nil else { return .respond(.badRequest("Missing hidden")) }
        case .clearABLoop:
            break
        }
        return .run(command)
    }

    /// コマンドを実行した結果．処理できなければ 409（再生画面が無い，区間が短すぎるなど）．
    static func commandResult(handled: Bool, clock: CompanionPlaybackClock, listenerCount: Int, now: Double) -> APIResponse {
        guard handled else { return .conflict("No active player or invalid command") }
        return state(clock: clock, listenerCount: listenerCount, now: now)
    }

    /// `POST /remote/companion/listen` の本文．
    static func prepareListen(body: Data) -> APIStep<CompanionListenRequest> {
        guard let request = try? JSONDecoder().decode(CompanionListenRequest.self, from: body),
              WhisperSyncListeners.isValidDeviceID(request.deviceID) else {
            return .respond(.badRequest("Invalid request body"))
        }
        return .run(request)
    }

    /// 聴き始め・やめた結果．再生画面が無い・上限を超えたなら 409．
    static func listenResult(_ response: CompanionListenResponse?) -> APIResponse {
        guard let response else { return .conflict("No active player or too many listeners") }
        return APIJSON.encode(response)
    }

    /// `GET /remote/companion/subtitles`．対訳の字幕ファイルは `readCues` で読む（ディスクに触れるので，メインスレッドの外で呼ぶ）．
    /// 外部字幕を表示していなければ，字幕の無い応答（`cues` が空）を返す．
    static func subtitles(
        source: CompanionSubtitleSource?,
        readCues: (URL) -> [SubtitleCue]?
    ) -> APIResponse {
        guard let source else { return encodeNoStore(CompanionLensSubtitles.empty) }
        let secondaryCues = source.secondaryURL.flatMap(readCues) ?? []
        let cues = CompanionLens.bilingualCues(
            primary: source.primaryCues,
            secondary: secondaryCues,
            duration: source.duration
        )
        return encodeNoStore(CompanionLensSubtitles(
            videoID: source.videoID,
            primaryName: source.primaryName,
            secondaryName: secondaryCues.isEmpty ? nil : source.secondaryURL?.lastPathComponent,
            cues: cues
        ))
    }

    /// `POST /remote/companion/reactions` の本文．
    static func prepareReaction(body: Data) -> APIStep<LiveReactionRequest> {
        guard let request = try? JSONDecoder().decode(LiveReactionRequest.self, from: body) else {
            return .respond(.badRequest("Invalid request body"))
        }
        guard LiveReactionDeck.allowedEmoji.contains(request.emoji) else {
            return .respond(.badRequest("Unsupported emoji"))
        }
        return .run(request)
    }

    /// リアクションを足した結果．Mac で何も再生していなければ 409．
    static func reactionResult(_ result: Result<LiveReactionNote, LiveReactionDeck.AddError>) -> APIResponse {
        switch result {
        case .success(let note):
            return APIJSON.encode(note)
        case .failure(.unsupportedEmoji):
            return .badRequest("Unsupported emoji")
        case .failure(.noActivePlayback):
            return .conflict("No active player")
        }
    }

    /// `GET /remote/companion/reactions`．
    static func reactions(_ notes: [LiveReactionNote]) -> APIResponse {
        encodeNoStore(notes)
    }

    private static func encodeNoStore<T: Encodable>(_ value: T) -> APIResponse {
        guard let data = try? JSONEncoder().encode(value) else { return .internalError }
        return .json(data, noStore: true)
    }
}
