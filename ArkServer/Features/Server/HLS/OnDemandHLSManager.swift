// ArkServer/Features/Server/HLS/OnDemandHLSManager.swift

import Foundation

/// セグメントを求められたとき，動いている変換を待つか，新しく変換を始めるかを決める（#131）．
nonisolated enum HLSSessionPlanner {
    nonisolated struct LiveSession: Equatable, Sendable {
        let id: UUID
        /// 次に出てくるセグメントの番号．
        let nextIndex: Int
    }

    nonisolated enum Decision: Equatable, Sendable {
        case wait(sessionID: UUID)
        case start(at: Int)
    }

    /// `index` が，動いている変換のすぐ先（`reuseWindow` 本以内）にあれば，その変換を待つ．
    /// 後ろへ戻った・遠くへ飛んだ（シーク）ときは，そのセグメントから新しく変換を始める．
    static func plan(index: Int, sessions: [LiveSession], reuseWindow: Int) -> Decision {
        let candidates = sessions.filter { index >= $0.nextIndex && index <= $0.nextIndex + reuseWindow }
        // いちばん近く（次の番号が大きい）変換を待つ．
        if let nearest = candidates.max(by: { $0.nextIndex < $1.nextIndex }) {
            return .wait(sessionID: nearest.id)
        }
        return .start(at: index)
    }
}

/// オンデマンドの HLS（fMP4）配信（#131）．
///
/// - プレイリストは元動画の長さから計算して返す（変換は待たない）．
/// - セグメントは求められたときに作る．作ったセグメントは `~/Movies/MacVideoServerData/HLS/<動画ID>/<段>/` に置き，
///   合計が `maxCacheBytes` を超えたら古いものから消す．サーバーを起動するたびに全部消す（ストレージを膨らませない）．
/// - 1080p プロキシ（`/video/:id/prepare`）と違い，動画ごと・段ごとに別々に作るので，ほかの端末の再生を壊さない．
///   同時に動かす変換は `maxSessions` 本まで．超えたら，最も長く求められていないものを止める．
nonisolated final class OnDemandHLSManager: @unchecked Sendable {
    nonisolated enum FileResult: Equatable, Sendable {
        case file(URL)
        /// 動画・段・セグメントが無い．
        case notFound
        /// 変換が間に合わない・失敗した（プレイヤーはやり直す）．
        case unavailable
    }

    let rootURL: URL
    let segmentDuration: Double
    let maxSessions: Int
    let waitTimeout: Duration

    private static let reuseWindow = 3
    private static let maxCachedSources = 64

    private nonisolated struct SessionKey: Hashable, Sendable {
        let mediaID: UUID
        let label: String
    }

    private nonisolated struct FileKey: Hashable, Sendable {
        let session: SessionKey
        let name: HLSFileName
    }

    private nonisolated final class Session {
        let id = UUID()
        let key: SessionKey
        let control: HLSTranscodeControl
        var nextIndex: Int

        init(key: SessionKey, control: HLSTranscodeControl, nextIndex: Int) {
            self.key = key
            self.control = control
            self.nextIndex = nextIndex
        }
    }

    private nonisolated struct SourceEntry {
        let url: URL
        let source: HLSPreparedSource
    }

    private nonisolated enum Plan {
        case ready
        case wait
        case start(Int)
        case pastEnd
    }

    private let lock = NSLock()
    private var ledger: HLSSegmentCacheLedger
    private var initFiles: Set<FileKey> = []
    private var sessions: [Session] = []
    /// 最後まで変換できた段の，最後のセグメント番号（長さの見積もりより実際の映像が短いとき用）．
    private var lastIndices: [SessionKey: Int] = [:]
    private var sources: [UUID: SourceEntry] = [:]
    private var waiters: [FileKey: [UUID: CheckedContinuation<Bool, Never>]] = [:]

    init(
        rootURL: URL,
        segmentDuration: Double = 4,
        maxCacheBytes: Int = 1024 * 1024 * 1024,
        maxSessions: Int = 3,
        waitTimeout: Duration = .seconds(45)
    ) {
        self.rootURL = rootURL
        self.segmentDuration = max(1, segmentDuration)
        self.maxSessions = max(1, maxSessions)
        self.waitTimeout = waitTimeout
        ledger = HLSSegmentCacheLedger(maxBytes: maxCacheBytes)
        // 前回の起動で残ったセグメントは，帳簿に無く上限の外になるので消す．
        try? FileManager.default.removeItem(at: rootURL)
    }

    /// 動いている変換をすべて止める（サーバーを作り直すとき）．
    func cancelAll() {
        let controls = lock.withLock { sessions.map(\.control) }
        controls.forEach { $0.cancel() }
    }

    var cachedBytes: Int { lock.withLock { ledger.totalBytes } }

    // MARK: プレイリスト

    func masterPlaylist(mediaID: UUID, sourceURL: URL) async -> String? {
        guard let source = await loadSource(mediaID: mediaID, sourceURL: sourceURL) else { return nil }
        let renditions = HLSRendition.ladder(for: source.info)
        guard !renditions.isEmpty, source.info.durationSeconds > 0 else { return nil }
        return HLSPlaylist.master(renditions: renditions, hasAudio: source.info.hasAudio)
    }

    func mediaPlaylist(mediaID: UUID, variant label: String, sourceURL: URL) async -> String? {
        guard let source = await loadSource(mediaID: mediaID, sourceURL: sourceURL),
              Self.rendition(label: label, source: source) != nil,
              source.info.durationSeconds > 0 else { return nil }
        return HLSPlaylist.media(durationSeconds: source.info.durationSeconds, segmentDuration: segmentDuration)
    }

    // MARK: 初期化セグメント・セグメント

    /// `init.mp4` か `seg_N.m4s` のファイルを返す．無ければ変換を始める（または動いている変換を待つ）．
    func file(mediaID: UUID, variant label: String, name: HLSFileName, sourceURL: URL) async -> FileResult {
        guard name != .mediaPlaylist,
              let source = await loadSource(mediaID: mediaID, sourceURL: sourceURL),
              let rendition = Self.rendition(label: label, source: source) else { return .notFound }
        let count = HLSPlaylist.segmentCount(durationSeconds: source.info.durationSeconds, segmentDuration: segmentDuration)
        if case .segment(let index) = name, index >= count { return .notFound }

        let key = FileKey(session: SessionKey(mediaID: mediaID, label: label), name: name)
        let url = cacheURL(for: key)

        let plan: Plan = lock.withLock { planLocked(for: key, path: url.path) }
        switch plan {
        case .ready:
            return .file(url)
        case .pastEnd:
            return .notFound
        case .wait:
            break
        case .start(let startIndex):
            startSession(key: key.session, source: source, rendition: rendition, startIndex: startIndex)
        }

        if await waitForFile(key) { return .file(url) }
        let pastEnd: Bool = lock.withLock {
            if case .segment(let index) = name, let last = lastIndices[key.session] { return index > last }
            return false
        }
        return pastEnd ? .notFound : .unavailable
    }

    /// ロックを取った状態で呼ぶ．
    private func planLocked(for key: FileKey, path: String) -> Plan {
        if isAvailableLocked(key) {
            if case .segment(let index) = key.name {
                ledger.touch(path)
                // 先読みを進める（この先を求められるまで，変換は止まって待っている）．
                for session in sessions where session.key == key.session {
                    session.control.demand(index)
                }
            }
            return .ready
        }
        let live = sessions.filter { $0.key == key.session }
        switch key.name {
        case .initialization:
            // どの変換も，最初に初期化セグメントを出す．
            return live.isEmpty ? .start(0) : .wait
        case .segment(let index):
            if let last = lastIndices[key.session], index > last { return .pastEnd }
            let decision = HLSSessionPlanner.plan(
                index: index,
                sessions: live.map { HLSSessionPlanner.LiveSession(id: $0.id, nextIndex: $0.nextIndex) },
                reuseWindow: Self.reuseWindow
            )
            switch decision {
            case .wait(let sessionID):
                live.first { $0.id == sessionID }?.control.demand(index)
                return .wait
            case .start(let startIndex):
                return .start(startIndex)
            }
        case .mediaPlaylist:
            return .pastEnd
        }
    }

    // MARK: 変換

    private func startSession(key: SessionKey, source: HLSPreparedSource, rendition: HLSRendition, startIndex: Int) {
        let control = HLSTranscodeControl(startIndex: startIndex)
        let session = Session(key: key, control: control, nextIndex: startIndex)
        let overflow: [HLSTranscodeControl] = lock.withLock {
            sessions.append(session)
            guard sessions.count > maxSessions else { return [] }
            // 最も長く求められていない変換から止める（いま始めたものは除く）．
            let victims = sessions
                .filter { $0.id != session.id }
                .sorted { $0.control.latestDemand.at < $1.control.latestDemand.at }
                .prefix(sessions.count - maxSessions)
            let ids = Set(victims.map(\.id))
            sessions.removeAll { ids.contains($0.id) }
            return victims.map(\.control)
        }
        overflow.forEach { $0.cancel() }

        let sessionID = session.id
        let events = HLSTranscodeEvents(
            initialization: { [weak self] data in
                self?.store(data, for: FileKey(session: key, name: .initialization), sessionID: sessionID)
            },
            segment: { [weak self] index, data in
                self?.store(data, for: FileKey(session: key, name: .segment(index)), sessionID: sessionID)
            },
            finished: { [weak self] lastIndex, _ in
                self?.sessionFinished(sessionID: sessionID, key: key, lastIndex: lastIndex)
            }
        )
        HLSTranscoder(
            source: source,
            rendition: rendition,
            startIndex: startIndex,
            segmentDuration: segmentDuration,
            control: control,
            events: events
        ).start()
    }

    /// 変換したファイルを置き，待っている要求に知らせる．
    private func store(_ data: Data, for key: FileKey, sessionID: UUID) {
        let url = cacheURL(for: key)
        if key.name == .initialization, lock.withLock({ initFiles.contains(key) }) {
            // 初期化セグメントは最初のものを使い続ける（再生中のプレイヤーが読んだものとそろえる）．
            return
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            return
        }
        let (evicted, continuations): ([String], [CheckedContinuation<Bool, Never>]) = lock.withLock {
            var evicted: [String] = []
            switch key.name {
            case .initialization:
                initFiles.insert(key)
            case .segment(let index):
                evicted = ledger.record(url.path, bytes: data.count)
                if let session = sessions.first(where: { $0.id == sessionID }) {
                    session.nextIndex = max(session.nextIndex, index + 1)
                }
            case .mediaPlaylist:
                break
            }
            let resumed = waiters.removeValue(forKey: key).map { Array($0.values) } ?? []
            return (evicted, resumed)
        }
        for path in evicted {
            try? FileManager.default.removeItem(atPath: path)
        }
        continuations.forEach { $0.resume(returning: true) }
    }

    private func sessionFinished(sessionID: UUID, key: SessionKey, lastIndex: Int?) {
        let continuations: [CheckedContinuation<Bool, Never>] = lock.withLock {
            sessions.removeAll { $0.id == sessionID }
            if let lastIndex { lastIndices[key] = max(lastIndices[key] ?? lastIndex, lastIndex) }
            // ほかの変換が作る見込みの無いものを待っている要求は，ここで返す（タイムアウトまで待たせない）．
            let live = sessions.filter { $0.key == key }
            var resumed: [CheckedContinuation<Bool, Never>] = []
            for fileKey in Array(waiters.keys) where fileKey.session == key {
                let covered: Bool
                switch fileKey.name {
                case .segment(let index):
                    covered = live.contains { index >= $0.nextIndex && index <= $0.nextIndex + Self.reuseWindow }
                case .initialization, .mediaPlaylist:
                    covered = !live.isEmpty
                }
                if !covered, let entries = waiters.removeValue(forKey: fileKey) {
                    resumed.append(contentsOf: entries.values)
                }
            }
            return resumed
        }
        continuations.forEach { $0.resume(returning: false) }
    }

    // MARK: 待ち合わせ

    private func waitForFile(_ key: FileKey) async -> Bool {
        let token = UUID()
        let timeout = waitTimeout
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let readyNow: Bool = lock.withLock {
                // 判断してからここまでのあいだに出来上がっていたら，すぐ返す．
                if isAvailableLocked(key) { return true }
                waiters[key, default: [:]][token] = continuation
                return false
            }
            if readyNow {
                continuation.resume(returning: true)
                return
            }
            Task { [weak self] in
                try? await Task.sleep(for: timeout)
                self?.resumeWaiter(key, token: token)
            }
        }
    }

    private func resumeWaiter(_ key: FileKey, token: UUID) {
        let continuation: CheckedContinuation<Bool, Never>? = lock.withLock {
            let found = waiters[key]?.removeValue(forKey: token)
            if waiters[key]?.isEmpty == true { waiters.removeValue(forKey: key) }
            return found
        }
        continuation?.resume(returning: false)
    }

    // MARK: 補助

    /// ロックを取った状態で呼ぶ．
    private func isAvailableLocked(_ key: FileKey) -> Bool {
        switch key.name {
        case .initialization: return initFiles.contains(key)
        case .segment: return ledger.contains(cacheURL(for: key).path)
        case .mediaPlaylist: return false
        }
    }

    private func cacheURL(for key: FileKey) -> URL {
        rootURL
            .appendingPathComponent(key.session.mediaID.uuidString, isDirectory: true)
            .appendingPathComponent(key.session.label, isDirectory: true)
            .appendingPathComponent(key.name.fileName)
    }

    private static func rendition(label: String, source: HLSPreparedSource) -> HLSRendition? {
        guard HLSVariantProfile.named(label) != nil else { return nil }
        return HLSRendition.ladder(for: source.info).first { $0.variant.label == label }
    }

    /// 元動画を開く．同じ動画を何度も開かないよう覚えておく（ファイルの場所が変わったら開き直す）．
    private func loadSource(mediaID: UUID, sourceURL: URL) async -> HLSPreparedSource? {
        if let cached = lock.withLock({ sources[mediaID] }), cached.url == sourceURL {
            return cached.source
        }
        guard let loaded = try? await HLSPreparedSource.load(url: sourceURL) else { return nil }
        lock.withLock {
            if sources.count >= Self.maxCachedSources { sources.removeAll() }
            sources[mediaID] = SourceEntry(url: sourceURL, source: loaded)
        }
        return loaded
    }
}
