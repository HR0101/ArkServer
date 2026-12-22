import Foundation
import Hummingbird
import MediaServerKit
import NIOCore

// MARK: - 手元の端末との連携への入口

/// Hummingbird 版のルートが，手元の端末との連携（#147・#152・#153）で使う入口．
/// `HBLibraryServices` と同じく，スレッドセーフな値と関数だけを渡す．
nonisolated struct HBCompanionServices: Sendable {
    var clock: @Sendable () -> CompanionPlaybackClock
    var listenerCount: @Sendable () -> Int
    var command: @Sendable (CompanionCommandRequest) async -> Bool
    var listen: @Sendable (CompanionListenRequest) async -> CompanionListenResponse?
    var touchListener: @Sendable (String) async -> Void
    var subtitleSource: @Sendable () async -> CompanionSubtitleSource?
    /// 字幕ファイルを読む．ディスクに触れるので，メインスレッドの外で呼ばれる．
    var readSubtitleCues: @Sendable (URL) -> [SubtitleCue]?
    var addReaction: @Sendable (LiveReactionRequest) async -> Result<LiveReactionNote, LiveReactionDeck.AddError>
    var reactions: @Sendable () async -> [LiveReactionNote]

    /// 再生画面につながっていないときの入口（テストなどで使う）．何も再生していない扱いになる．
    static let unavailable = HBCompanionServices(
        clock: { .idle },
        listenerCount: { 0 },
        command: { _ in false },
        listen: { _ in nil },
        touchListener: { _ in },
        subtitleSource: { nil },
        readSubtitleCues: { _ in nil },
        addReaction: { _ in .failure(.noActivePlayback) },
        reactions: { [] }
    )
}

// MARK: - ルート

extension HBRouterFactory {
    /// 手元の端末との連携の本文の上限．どれも小さな JSON．
    private static let maxCompanionBodyBytes = 16_384

    /// `/remote/companion/...` を足す．`group` は PIN 認証つきのグループ（Mac リモコンと同じ扱い）．
    static func addCompanionRoutes(to group: RouterGroup<ArkRequestContext>, services: HBCompanionServices) {
        let readBody: @Sendable (Request) async throws -> Data = { request in
            let buffer = try await request.body.collect(upTo: maxCompanionBodyBytes)
            return Data(buffer.readableBytesView)
        }
        let now: @Sendable () -> Double = { Date().timeIntervalSince1970 }

        // --- 状態（再生位置は応答の直前まで進める） ---
        group.get("remote/companion/state") { request, _ in
            // 「手元で聴く」を使っている端末は，問い合わせのたびに便りとして数える（#152）．
            if let listener = CompanionAPI.listenerID(fromQuery: request.uri.queryParameters.get("listener")) {
                await services.touchListener(listener)
            }
            return CompanionAPI.state(
                clock: services.clock(),
                listenerCount: services.listenerCount(),
                now: now()
            ).hbResponse
        }

        // --- A-B ループと Mac 側の字幕の表示（#147） ---
        group.post("remote/companion/command") { request, _ in
            let body = try await readBody(request)
            switch CompanionAPI.prepareCommand(body: body) {
            case .respond(let response):
                return response.hbResponse
            case .run(let command):
                let handled = await services.command(command)
                return CompanionAPI.commandResult(
                    handled: handled,
                    clock: services.clock(),
                    listenerCount: services.listenerCount(),
                    now: now()
                ).hbResponse
            }
        }

        // --- 手元に出す字幕（#147） ---
        group.get("remote/companion/subtitles") { _, _ in
            let source = await services.subtitleSource()
            let read = services.readSubtitleCues
            // 対訳の字幕ファイルの読み込みと突き合わせは，HTTP のスレッドを塞がないよう別の場所で行う．
            return await Task.detached(priority: .userInitiated) {
                CompanionAPI.subtitles(source: source, readCues: read).hbResponse
            }.value
        }

        // --- 手元で聴く（#152） ---
        group.post("remote/companion/listen") { request, _ in
            let body = try await readBody(request)
            switch CompanionAPI.prepareListen(body: body) {
            case .respond(let response):
                return response.hbResponse
            case .run(let listen):
                return CompanionAPI.listenResult(await services.listen(listen)).hbResponse
            }
        }

        // --- リアクション（#153） ---
        group.get("remote/companion/reactions") { _, _ in
            CompanionAPI.reactions(await services.reactions()).hbResponse
        }

        group.post("remote/companion/reactions") { request, _ in
            let body = try await readBody(request)
            switch CompanionAPI.prepareReaction(body: body) {
            case .respond(let response):
                return response.hbResponse
            case .run(let reaction):
                return CompanionAPI.reactionResult(await services.addReaction(reaction)).hbResponse
            }
        }
    }
}
