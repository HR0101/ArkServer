import Foundation
import Observation
import OSLog
import AVFoundation
import AppKit
import Darwin
import Combine
import MediaServerKit


@Observable
class ServerViewModel: NSObject, NetServiceDelegate {
    /// HTTP サーバー(Hummingbird 2)。Swifter 版は #119 の段階 4 で削除した。
    let hummingbirdEngine = HummingbirdServerEngine()
    @ObservationIgnored private var netService: NetService?

    @ObservationIgnored weak var dataManager: LibraryViewModel?
    /// 差分動画の探索。HTTP のワーカースレッドから触るので isolation の外に置く。
    let variantScanner: VariantScanService
    let remotePlaybackSession: RemotePlaybackSession
    let remoteVariantSession: RemoteVariantSession

    var statusMessage: String = "停止中"
    var serverURL: String?
    var isRunning: Bool { serverStartTime != nil }
    /// 画面の QR から PIN を打たずに接続するための，使い捨ての合言葉．HTTP のスレッドからも使う．
    nonisolated let pairingTokens = PairingTokenStore()

    /// Bonjour で実際に公開している名前（重複すると自動で変わるので，公開できたときの名前を持つ）．
    var publishedServiceName: String?

    /// 画面の QR に入れる，iPhone アプリを開くリンク（PIN 認証がオンなら，使い捨ての合言葉つき）．
    func pairingURL(now: Date = Date()) -> String? {
        guard let serverURL else { return nil }
        return PairingTokenStore.appLink(
            serverURL: serverURL, serviceName: publishedServiceName, authEnabled: authEnabled, pin: authPIN
        ) {
            pairingTokens.current(now: now)
        }
    }

    var serverStartTime: Date? {
        didSet {
            snapshotServerStartTime.value = serverStartTime
            sleepGuard.setServerRunning(serverStartTime != nil)
        }
    }
    /// 稼働中，電源につながっている間だけ，Mac のアイドルスリープを止める（放置で配信が切れないように）。
    @ObservationIgnored let sleepGuard = ServerSleepGuard()
    /// /server/status ルート（ワーカースレッド）用のミラー。メインスレッドを経由せず読める。
    nonisolated let snapshotServerStartTime = LockedBox<Date?>(nil)
    var uptimeString: String = "00:00:00"
    @ObservationIgnored private var timerCancellable: AnyCancellable?

    var autoStopEnabled: Bool {
        didSet {
            UserDefaults.standard.set(autoStopEnabled, forKey: "autoStopEnabled")
        }
    }
    var autoStopIntervalMinutes: Int {
        didSet {
            UserDefaults.standard.set(autoStopIntervalMinutes, forKey: "autoStopIntervalMinutes")
        }
    }

    var scheduleEnabled: Bool = false {
        didSet {
            UserDefaults.standard.set(scheduleEnabled, forKey: "scheduleEnabled")
            if !scheduleEnabled { removeSchedule() }
        }
    }
    var scheduleStartTime: Date {
        didSet { UserDefaults.standard.set(scheduleStartTime, forKey: "scheduleStartTime") }
    }
    var scheduleStopTime: Date {
        didSet { UserDefaults.standard.set(scheduleStopTime, forKey: "scheduleStopTime") }
    }
    var scheduleStatusMessage: String = ""


    var targetPort: Int {
        didSet {
            UserDefaults.standard.set(targetPort, forKey: "serverPort")
        }
    }

    var authEnabled: Bool = true {
        didSet {
            authSettingsBox.value.authEnabled = authEnabled
            pairingTokens.revokeAll()
            UserDefaults.standard.set(authEnabled, forKey: "authEnabled")
        }
    }
    var authPIN: String = "" {
        didSet {
            authSettingsBox.value.pin = authPIN
            // PIN を替えたら，前の QR では入れないようにする．
            pairingTokens.revokeAll()
            UserDefaults.standard.set(authPIN, forKey: "authPIN")
        }
    }
    /// 認証をオフにしていても、削除系API（完全削除・アルバム削除・サーバー停止）には
    /// PINを要求するか。オンなら同一LAN上の第三者が閲覧はできても消すことはできない。
    var requirePINForDeletion: Bool = true {
        didSet {
            authSettingsBox.value.requirePINForDeletion = requirePINForDeletion
            UserDefaults.standard.set(requirePINForDeletion, forKey: "requirePINForDeletion")
        }
    }

    /// Bonjour で公開するサーバー表示名。空ならコンピュータ名（ユーザー名）を使う。
    /// 変更はサーバーの再起動後に反映される。
    var serverDisplayName: String = "" {
        didSet { UserDefaults.standard.set(serverDisplayName, forKey: "serverDisplayName") }
    }

    /// 設定画面で選べるアップロード上限（GB）。以前の Swifter 版はリクエスト本体をすべてメモリに読み込んでから
    /// ハンドラを呼んだため，搭載メモリを超える上限は意味がなかった。Hummingbird 版は一時ファイルへ流すが，
    /// 選択肢はその名残りのまま控えめにしてある（広げるのは別の変更）。
    /// 搭載メモリの半分を超える選択肢は出さない（最低でも 1 GB は残す）。
    static let uploadLimitOptionsGB: [Int] = {
        let halfMemoryGB = Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824) / 2
        let options = [1, 2, 4, 8, 16, 32].filter { $0 <= halfMemoryGB }
        return options.isEmpty ? [1] : options
    }()

    /// 保存値や旧既定値（20 GB）が選択肢にないときは，それ以下で最大の選択肢に丸める。
    static func clampedUploadLimitGB(_ value: Int) -> Int {
        uploadLimitOptionsGB.last(where: { $0 <= value }) ?? uploadLimitOptionsGB[0]
    }

    /// アップロード受け入れの上限（GB）。ディスク枯渇とメモリ枯渇の防止用。
    var maxUploadGB: Int = 20 {
        didSet {
            maxUploadBytesBox.value = maxUploadGB * 1_073_741_824
            UserDefaults.standard.set(maxUploadGB, forKey: "maxUploadGB")
        }
    }

    // バックグラウンドスレッドから安全に読むためのスナップショット
    /// 認証設定のスナップショット（HTTP のワーカースレッドから読む）．書き込みは設定の didSet（メインスレッド）だけ．
    let authSettingsBox = LockedBox(ServerAuthSettings(authEnabled: true, pin: "", requirePINForDeletion: true))
    /// アップロード上限（バイト）のスナップショット（HTTP のワーカースレッドから読む）．
    let maxUploadBytesBox = LockedBox(21_474_836_480)

    var accessLogs: [AccessLogEntry] = []
    private let maxAccessLogs = 200

    var maxUploadBytes: Int { maxUploadBytesBox.value }

    /// ブラウザクライアントの視聴位置・お気に入り・履歴の同期保管庫。
    /// lazy var にしないのは、複数の HTTP ワーカースレッドから同時に初回アクセスされうるため。
    let syncStore: WebSyncStore

    /// PWAのホーム画面アイコンとして配信するPNGです。
    /// AppKitの画像変換をHTTPワーカースレッドで行わないよう、初期化時に生成します。
    let pwaIconData: Data

    init(
        dataManager: LibraryViewModel,
        remotePlaybackSession: RemotePlaybackSession,
        remoteVariantSession: RemoteVariantSession
    ) {
        self.dataManager = dataManager
        self.variantScanner = VariantScanService(directory: dataManager.appRootURL)
        self.remotePlaybackSession = remotePlaybackSession
        self.remoteVariantSession = remoteVariantSession
        // init は main で走るので @MainActor な LibraryViewModel の appRootURL をここで読んでおく。
        // 以後 WebSyncStore は LibraryViewModel に一切依存せず、ワーカースレッドから直接叩ける。
        self.syncStore = WebSyncStore(
            rootURL: dataManager.appRootURL,
            persistenceEnabled: dataManager.isReadyForOperations
        )
        self.pwaIconData = NSApplication.shared.applicationIconImage.tiffRepresentation
            .flatMap(NSBitmapImageRep.init(data:))?
            .representation(using: .png, properties: [:]) ?? Data()

        let savedPort = UserDefaults.standard.integer(forKey: "serverPort")
        self.targetPort = savedPort == 0 ? 8080 : savedPort

        self.autoStopEnabled = UserDefaults.standard.bool(forKey: "autoStopEnabled")
        let savedInterval = UserDefaults.standard.integer(forKey: "autoStopIntervalMinutes")
        self.autoStopIntervalMinutes = savedInterval == 0 ? 60 : savedInterval

        self.scheduleEnabled = UserDefaults.standard.bool(forKey: "scheduleEnabled")
        let cal = Calendar.current
        self.scheduleStartTime = (UserDefaults.standard.object(forKey: "scheduleStartTime") as? Date)
            ?? cal.date(bySettingHour: 9, minute: 0, second: 0, of: Date()) ?? Date()
        self.scheduleStopTime = (UserDefaults.standard.object(forKey: "scheduleStopTime") as? Date)
            ?? cal.date(bySettingHour: 23, minute: 0, second: 0, of: Date()) ?? Date()

        let authEnabledValue = UserDefaults.standard.object(forKey: "authEnabled") as? Bool ?? true
        self.authEnabled = authEnabledValue
        let savedPIN = UserDefaults.standard.string(forKey: "authPIN") ?? ""
        let pin = savedPIN.isEmpty ? String(format: "%06d", Int.random(in: 0...999999)) : savedPIN
        self.authPIN = pin

        let requirePINForDeletionValue = UserDefaults.standard.object(forKey: "requirePINForDeletion") as? Bool ?? true
        self.requirePINForDeletion = requirePINForDeletionValue
        self.serverDisplayName = UserDefaults.standard.string(forKey: "serverDisplayName") ?? ""
        let savedMaxUploadGB = Self.clampedUploadLimitGB(
            UserDefaults.standard.object(forKey: "maxUploadGB") as? Int ?? 20
        )
        self.maxUploadGB = savedMaxUploadGB

        // didSet は init 中に発火しないため、キャッシュと永続化を手動で行う
        self.authSettingsBox.value = ServerAuthSettings(
            authEnabled: authEnabledValue,
            pin: pin,
            requirePINForDeletion: requirePINForDeletionValue
        )
        self.maxUploadBytesBox.value = savedMaxUploadGB * 1_073_741_824
        UserDefaults.standard.set(pin, forKey: "authPIN")

        super.init()

        // 保存を遅らせてまとめているので，終了時に残りを確実に書き込む．
        // 書き込みの成否は画面の警告へつなぐ．
        let syncStore = self.syncStore
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            syncStore.flushPendingSave()
        }
        NotificationCenter.default.addObserver(forName: WebSyncStore.saveStatusDidChangeNotification, object: syncStore, queue: .main) { [weak self] notification in
            let message = notification.userInfo?[WebSyncStore.saveStatusMessageKey] as? String
            MainActor.assumeIsolated { self?.syncSaveFailureMessage = message }
        }
        AppLog.server.info("ServerViewModel を初期化しました")

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleSessionOrAppTermination),
            name: NSApplication.willTerminateNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleSessionOrAppTermination),
            name: NSWorkspace.sessionDidResignActiveNotification,
            object: nil
        )

        if scheduleEnabled && isWithinScheduleWindow(Date()) {
            startServer()
        }
    }

    deinit {
        AppLog.server.info("ServerViewModel を解放しました")
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Auth & Access Log
    func regeneratePIN() {
        authPIN = String(format: "%06d", Int.random(in: 0...999999))
    }

    // MARK: - 総当たり攻撃対策
    // IP ごとに連続失敗回数を記録し、一定回数を超えたら指数バックオフでロックアウトする。
    // 状態と判定は MediaServerKit の PINLockoutTracker に集約。
    // 5回目以降は失敗のたびに 30s → 60s → 120s … 最大 1 時間ロックする。
    // 通常の認証と削除時のみPINの両方が、必ずこの tracker を通ること。
    let pinLockout = PINLockoutTracker()

    // MARK: - サムネイル配信の負荷対策
    /// サムネイル生成の完了を待つリクエストの同時数の上限（HTTP ワーカースレッドの枯渇対策）。
    let thumbnailRequestLimiter = InFlightLimiter(limit: 16)
    /// 時刻指定サムネイルのキャッシュ上限を守る掃除係。
    let thumbnailCacheTrimmer = ThumbnailCacheTrimmer()

    // MARK: - オンデマンド HLS（#131）
    /// サーバーを起動するたびに作り直す（作るときに前回のセグメントのキャッシュを消す）。
    @ObservationIgnored private var hlsManager: OnDemandHLSManager?

    /// アクセスログに残すパスから認証情報を取り除く。
    /// AsyncImage / AVPlayer はヘッダーを付けられないため、クライアントはメディア取得で PIN を
    /// URLクエリで送ってくる。request.path をそのまま記録すると PIN が平文で
    /// アクセスログ画面に並んでしまう（画面共有・スクリーンショットで漏れる）。
    nonisolated private static func sanitizedLogPath(_ path: String) -> String {
        guard let qIndex = path.firstIndex(of: "?") else { return path }
        let base = String(path[..<qIndex])
        let query = path[path.index(after: qIndex)...]
        let masked = query.split(separator: "&").map { pair -> String in
            pair.hasPrefix("pin=") ? "pin=****" : String(pair)
        }.joined(separator: "&")
        return base + "?" + masked
    }

    /// アクセスログへ 1 件追加する．HTTP のどのスレッドからでも呼べる．
    nonisolated func recordAccess(ip: String, method: String, path: String, authorized: Bool) {
        let sanitizedPath = Self.sanitizedLogPath(path)
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let self = self else { return }
                self.accessLogs.insert(AccessLogEntry(date: Date(), ip: ip, method: method, path: sanitizedPath, authorized: authorized), at: 0)
                if self.accessLogs.count > self.maxAccessLogs {
                    self.accessLogs.removeLast(self.accessLogs.count - self.maxAccessLogs)
                }
            }
        }
    }

    /// 閲覧状態（再生位置・履歴・お気に入り）の保存に失敗しているときの理由．画面の警告バナーに出す．
    var syncSaveFailureMessage: String?

    func retrySyncSave() {
        syncStore.retrySave()
    }

    // MARK: - Server Control
    func startServer() {
        guard !hummingbirdEngine.isRunning else { return }
        guard dataManager?.isReadyForOperations == true else {
            statusMessage = "❌ ライブラリ保存先を利用できないため，サーバーを開始できません．"
            return
        }

        startHummingbirdServer(port: Int(targetPort))
    }

    /// サーバーを起動する．
    private func startHummingbirdServer(port: Int) {
        guard let dataManager else { return }
        let dependencies = makeHummingbirdDependencies(dataManager: dataManager)
        Task { [weak self] in
            guard let self else { return }
            do {
                let actualPort = try await self.hummingbirdEngine.start(port: port, dependencies: dependencies)
                self.completeServerStart(actualPort: actualPort) {
                    let engine = self.hummingbirdEngine
                    Task { await engine.stop() }
                }
            } catch {
                self.statusMessage = "❌ 起動失敗: ポート \(port) は既に使用されている可能性があります．"
            }
        }
    }

    /// ルートに渡す依存．アプリの状態そのものではなく，スレッドセーフな値と関数だけを渡す．
    private func makeHummingbirdDependencies(dataManager: LibraryViewModel) -> HBServerDependencies {
        dataManager.refreshHealthSnapshot()
        let startTime = snapshotServerStartTime
        let uploadLimit = maxUploadBytesBox
        return HBServerDependencies(
            content: HBServerContent(page: WebClientHTML.page, manifest: WebClientHTML.manifest, pwaIcon: pwaIconData),
            authSettings: authSettingsBox,
            lockout: pinLockout,
            extraAllowedHosts: Self.extraAllowedHostNames(),
            status: {
                let uptime = startTime.value.map { Int(Date().timeIntervalSince($0)) } ?? 0
                return HBServerStatus(uptime: uptime, maxUploadBytes: uploadLimit.value)
            },
            library: makeHummingbirdLibraryServices(dataManager: dataManager),
            media: makeHummingbirdMediaServices(dataManager: dataManager),
            onAccess: { [weak self] record in
                self?.recordAccess(ip: record.ip, method: record.method, path: record.path, authorized: record.authorized)
            },
            accessLog: { AccessLogFile.record($0) },
            health: Self.healthProbe(dataManager: dataManager),
            pairing: pairingTokens
        )
    }

    /// `GET /healthz` が使う，ライブラリの状態とディスクの空き．HTTP のスレッドから呼ばれるので，スナップショットだけを読む．
    nonisolated static func healthProbe(dataManager: LibraryViewModel) -> @Sendable () -> HealthInputs {
        let health = dataManager.snapshotHealth
        let storage = dataManager.videoStorageURL
        return { HealthInputs(library: health.value, freeDiskBytes: HealthAPI.freeDiskBytes(at: storage)) }
    }

    /// Hummingbird 版のルートが使う，動画配信・サムネイル・アップロード・プロキシ・終了への入口．
    private func makeHummingbirdMediaServices(dataManager: LibraryViewModel) -> HBMediaServices {
        hlsManager?.cancelAll()
        let hls = OnDemandHLSManager(rootURL: dataManager.appRootURL.appendingPathComponent("HLS", isDirectory: true))
        hlsManager = hls
        return HBMediaServices(
            storage: {
                MediaStorageURLs(
                    video: dataManager.videoStorageURL,
                    download: dataManager.downloadStorageURL,
                    proxy: dataManager.proxyStorageURL,
                    thumbnail: dataManager.thumbnailStorageURL
                )
            },
            maxUploadBytes: { [maxUploadBytesBox] in maxUploadBytesBox.value },
            thumbnailLimiter: thumbnailRequestLimiter,
            generateThumbnail: { [weak self] url, type, isOriginal, time, maxPixelSize in
                await self?.generateThumbnailData(
                    for: url, type: type, quality: .high,
                    isOriginal: isOriginal, requestedTime: time, maxPixelSize: maxPixelSize
                )
            },
            noteTimedThumbnailWritten: { [thumbnailCacheTrimmer] directory in
                thumbnailCacheTrimmer.noteTimedThumbnailWritten(in: directory)
            },
            placeholderThumbnail: { [weak self] in self?.placeholderData ?? Data() },
            prepareProxy: { videoID, quality, retry in
                await MainActor.run {
                    let id = videoID.uuidString
                    if dataManager.isProxyReady(videoID: id, quality: quality) {
                        return ProxyPrepareStatus(state: "ready", progress: 0, message: nil)
                    }
                    if let progress = dataManager.proxyGenerationProgress(videoID: id, quality: quality) {
                        return ProxyPrepareStatus(state: "generating", progress: progress, message: nil)
                    }
                    if let failure = dataManager.proxyGenerationFailure(videoID: id, quality: quality), !retry {
                        return ProxyPrepareStatus(state: "failed", progress: 0, message: failure)
                    }
                    if retry {
                        dataManager.retryOnDemandProxy(videoID: id, quality: quality)
                    } else {
                        dataManager.startOnDemandProxy(videoID: id, quality: quality)
                    }
                    return ProxyPrepareStatus(state: "generating", progress: 0, message: nil)
                }
            },
            deleteProxies: { videoID in
                await MainActor.run { _ = dataManager.deleteProxies(videoID: videoID) }
            },
            importUpload: { tempURL, albumID, filename in
                Task { @MainActor in
                    await dataManager.importMedia(from: tempURL, to: albumID, customFilename: filename)
                    try? FileManager.default.removeItem(at: tempURL)
                }
            },
            shutdown: { [weak self] in
                Task { @MainActor in
                    // 応答を返し終えてから止める
                    try? await Task.sleep(for: .milliseconds(300))
                    self?.stopServerInternal()
                    NSApplication.shared.terminate(nil)
                }
            },
            hls: hls
        )
    }

    /// Hummingbird 版のルートが使うライブラリ・同期・再生への入口．
    /// 変更は，メインスレッドで反映してから応答する．
    private func makeHummingbirdLibraryServices(dataManager: LibraryViewModel) -> HBLibraryServices {
        let scanner = variantScanner
        let remote = remotePlaybackSession
        let remoteVariant = remoteVariantSession
        // 系譜はメインスレッドを経ずに読める写しを渡す（MCP の応答がアプリの画面に引きずられないように）。
        let lineageSnapshot = dataManager.lineageStore.snapshotRecords
        let companionListenerCount = remotePlaybackSession.companion.listenerCount
        return HBLibraryServices(
            snapshot: { dataManager.snapshotLibrary.value },
            fileMetadata: { dataManager.fileMetadata(for: $0) },
            storageURLs: { (dataManager.videoStorageURL, dataManager.downloadStorageURL) },
            variantsResult: { albumID, targets, tuning in
                scanner.result(
                    albumID: albumID,
                    targets: targets,
                    tolerance: tuning.tolerance,
                    maxAverageDistance: tuning.distance,
                    titleInfluence: tuning.title
                )
            },
            createAlbum: { create in
                await MainActor.run { _ = dataManager.createAlbum(name: create.name, type: create.type) }
            },
            renameAlbum: { rename in
                await MainActor.run { dataManager.renameAlbums([rename.albumID: rename.name]) }
            },
            moveVideos: { move in
                await MainActor.run {
                    dataManager.moveVideos(videoIDs: move.videoIDs, from: move.sourceAlbumID, to: move.targetAlbumID)
                }
            },
            restoreFromTrash: { videoIDs in
                await MainActor.run { dataManager.restoreFromTrash(videoIDs: videoIDs) }
            },
            deleteAlbum: { albumID in
                await MainActor.run { dataManager.deleteAlbum(albumID: albumID) }
            },
            deleteAlbums: { albumIDs, disposal in
                let mapped: LibraryViewModel.AlbumContentDisposal
                switch disposal {
                case .keep: mapped = .keep
                case .trash: mapped = .trash
                case .delete: mapped = .delete
                case .systemTrash: mapped = .systemTrash
                }
                await MainActor.run { dataManager.deleteAlbums(albumIDs: albumIDs, contentDisposal: mapped) }
            },
            moveMediaFilesToSystemTrash: { videoIDs in
                await MainActor.run { dataManager.moveMediaFilesToSystemTrash(videoIDs: videoIDs) }
            },
            removeVideosFromAlbum: { videoIDs, albumID in
                await MainActor.run { dataManager.removeVideosFromAlbum(videoIDs: videoIDs, albumID: albumID) }
            },
            deleteVideos: { videoIDs in
                await MainActor.run { dataManager.deleteVideos(videoIDs: videoIDs) }
            },
            emptyTrash: {
                await MainActor.run { dataManager.emptyTrash() }
            },
            syncStore: syncStore,
            remoteSnapshot: { remote.snapshot.value },
            remoteOpen: { open in
                await MainActor.run {
                    remote.open(playlist: open.playlist, current: open.current, startAt: open.startSeconds)
                }
            },
            remoteCommand: { command in
                await MainActor.run { remote.perform(command) }
            },
            remoteVariant: HBRemoteVariantServices(
                snapshot: { remoteVariant.snapshot.value },
                open: { videos in
                    await MainActor.run { remoteVariant.open(videos: videos) }
                },
                command: { command in
                    await MainActor.run { remoteVariant.perform(command) }
                }
            ),
            lineage: { lineageSnapshot.value },
            companion: HBCompanionServices(
                clock: { remote.companionClock.value },
                listenerCount: { companionListenerCount.value },
                command: { command in
                    await MainActor.run { remote.performCompanion(command) }
                },
                listen: { request in
                    await MainActor.run { remote.listen(request) }
                },
                touchListener: { deviceID in
                    await MainActor.run { remote.touchListener(deviceID: deviceID) }
                },
                subtitleSource: {
                    await MainActor.run { remote.companionSubtitleSource() }
                },
                readSubtitleCues: { url in
                    try? ExternalSubtitleController.readCues(at: url).get()
                },
                addReaction: { request in
                    await MainActor.run { remote.addReaction(request) }
                },
                reactions: {
                    await MainActor.run { remote.reactionTimeline() }
                }
            )
        )
    }

    /// 待ち受けが始まったあとの共通処理（ポートの反映，Bonjour の公開，稼働時間の開始）．
    /// コンピュータ名を取れなかったときは，`stopOnFailure` で止める．
    private func completeServerStart(actualPort: Int, stopOnFailure: () -> Void) {
        targetPort = actualPort
        guard let computerName = Host.current().localizedName else {
            statusMessage = "❌ [FATAL] Could not get computer name."; stopOnFailure(); return
        }
        let userName = NSUserName()
        let customName = serverDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let uniqueServiceName = customName.isEmpty ? "\(computerName) (\(userName))" : customName
        netService = NetService(domain: "local.", type: "_myvideoserver._tcp.", name: uniqueServiceName, port: Int32(actualPort))
        netService?.delegate = self
        netService?.publish()

        serverStartTime = Date()
        startUptimeTimer()
    }

    private func startUptimeTimer() {
        self.timerCancellable?.cancel()
        self.timerCancellable = Timer.publish(every: 1.0, on: .main, in: .common).autoconnect().sink { [weak self] _ in
            guard let self = self, let start = self.serverStartTime else { return }
            let diff = Int(Date().timeIntervalSince(start))

            if self.autoStopEnabled {
                let limitSeconds = self.autoStopIntervalMinutes * 60
                if diff >= limitSeconds {
                    self.stopServerInternal()
                    NSApplication.shared.terminate(nil)
                    return
                }
            }

            if self.scheduleEnabled {
                let now = Date()
                let cal = Calendar.current
                let stop = cal.dateComponents([.hour, .minute], from: self.scheduleStopTime)
                let cur = cal.dateComponents([.hour, .minute], from: now)
                if cur.hour == stop.hour && cur.minute == stop.minute {
                    self.stopServerInternal()
                    NSApplication.shared.terminate(nil)
                    return
                }
            }

            let h = diff / 3600
            let m = (diff % 3600) / 60
            let s = diff % 60
            self.uptimeString = String(format: "%02d:%02d:%02d", h, m, s)
        }
    }

    @objc func stopServer() { stopServerInternal() }

    func stopServerInternal() {
        netService?.stop(); netService = nil
        pairingTokens.revokeAll()
        hlsManager?.cancelAll()
        let engine = hummingbirdEngine
        Task { await engine.stop() }
        // 溜まっているアクセスログを書き終える（停止・終了の直前の分を失わない）
        AccessLogFile.flush()

        DispatchQueue.main.async {
            self.serverStartTime = nil
            self.timerCancellable?.cancel()
            self.uptimeString = "00:00:00"
            self.serverURL = nil
            self.publishedServiceName = nil
            self.statusMessage = "🛑 サーバー停止"
        }
    }

    @objc private func handleSessionOrAppTermination() { stopServerInternal() }

    // MARK: - スケジュール起動/停止
    /// 現在時刻が起動時刻〜停止時刻の時間帯に入っているか（日をまたぐ設定にも対応）
    func isWithinScheduleWindow(_ now: Date) -> Bool {
        let cal = Calendar.current
        let s = cal.dateComponents([.hour, .minute], from: scheduleStartTime)
        let e = cal.dateComponents([.hour, .minute], from: scheduleStopTime)
        let n = cal.dateComponents([.hour, .minute], from: now)
        let startMin = (s.hour ?? 0) * 60 + (s.minute ?? 0)
        let stopMin  = (e.hour ?? 0) * 60 + (e.minute ?? 0)
        let nowMin   = (n.hour ?? 0) * 60 + (n.minute ?? 0)
        if startMin == stopMin { return false }
        if startMin < stopMin { return nowMin >= startMin && nowMin < stopMin }
        return nowMin >= startMin || nowMin < stopMin // 日をまたぐ場合
    }

    private var launchAgentLabel: String {
        (Bundle.main.bundleIdentifier ?? "com.allserverformac.app") + ".autostart"
    }
    private var launchAgentURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(launchAgentLabel).plist")
    }

    /// 設定画面の「適用」ボタンから呼ぶ。LaunchAgent登録 + スリープ起床(pmset)を設定する
    func applySchedule() {
        installLaunchAgent()
        scheduleWake()
    }

    /// スケジュール解除（LaunchAgent削除 + pmset起床解除）
    func removeSchedule() {
        removeLaunchAgent()
        cancelWake { warning in
            DispatchQueue.main.async { self.scheduleStatusMessage = warning ?? "スケジュールを解除しました．" }
        }
    }

    private func installLaunchAgent() {
        let cal = Calendar.current
        let comp = cal.dateComponents([.hour, .minute], from: scheduleStartTime)
        let hour = comp.hour ?? 9
        let minute = comp.minute ?? 0
        let appPath = Bundle.main.bundlePath

        let plist: [String: Any] = [
            "Label": launchAgentLabel,
            "ProgramArguments": ["/usr/bin/open", appPath],
            "StartCalendarInterval": ["Hour": hour, "Minute": minute],
            "RunAtLoad": false
        ]

        do {
            let dir = launchAgentURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try data.write(to: launchAgentURL)
            reloadLaunchAgent()
            let timeStr = String(format: "%02d:%02d", hour, minute)
            DispatchQueue.main.async {
                self.scheduleStatusMessage = "✅ 毎日 \(timeStr) に自動起動するよう登録しました．"
            }
        } catch {
            DispatchQueue.main.async {
                self.scheduleStatusMessage = "❌ 自動起動の登録に失敗: \(error.localizedDescription)"
            }
        }
    }

    private func reloadLaunchAgent() {
        let path = launchAgentURL.path
        _ = runProcess("/bin/launchctl", ["unload", path])   // 既存があれば解除（失敗は無視）
        _ = runProcess("/bin/launchctl", ["load", "-w", path])
    }

    private func removeLaunchAgent() {
        let path = launchAgentURL.path
        _ = runProcess("/bin/launchctl", ["unload", path])
        try? FileManager.default.removeItem(at: launchAgentURL)
    }

    /// スリープ中でも起動時刻にMacを起こす（pmset / 管理者権限が必要）。起動2分前に起床させる
    private func scheduleWake() {
        let total = wakeMinuteOfDay()
        let timeStr = String(format: "%02d:%02d:00", total / 60, total % 60)
        // 設定の前後の差で，ArkServer が加えた行を記録する（解除のとき，利用者がほかに設定したものを消さないため）
        let before = currentRepeatingPowerEvents()
        runAdminShell("/usr/bin/pmset repeat wakeorpoweron MTWRFSU \(timeStr)") { ok in
            if ok, let before, let after = self.currentRepeatingPowerEvents() {
                self.ownedWakeEvents = PowerScheduleGuard.ownedEvents(
                    before: before, after: after, previouslyOwned: self.ownedWakeEvents)
            }
            DispatchQueue.main.async {
                if !ok {
                    self.scheduleStatusMessage = "⚠️ 自動起動は登録しましたが，スリープ起床(pmset)の設定がキャンセル/失敗しました．"
                }
            }
        }
    }

    /// 起床させる時刻（0 時からの分）．起動の 2 分前。
    private func wakeMinuteOfDay() -> Int {
        let comp = Calendar.current.dateComponents([.hour, .minute], from: scheduleStartTime)
        var total = (comp.hour ?? 9) * 60 + (comp.minute ?? 0) - 2
        if total < 0 { total += 24 * 60 }
        return total
    }

    /// 起床の設定を解除する．`pmset repeat cancel` は繰り返しのイベントをすべて消すので，
    /// ArkServer が設定したものだけが残っているときに限って実行する．
    /// - Parameter completion: 解除できたら nil．実行しなかった，または失敗したときは，利用者に見せる警告文．
    private func cancelWake(completion: @escaping (String?) -> Void) {
        let total = wakeMinuteOfDay()
        let hints = PowerScheduleGuard.timeHints(hour: total / 60, minute: total % 60)
        let owned = ownedWakeEvents
        DispatchQueue.global(qos: .userInitiated).async {
            guard let current = self.currentRepeatingPowerEvents() else {
                completion("⚠️ 電源スケジュールを確認できなかったため，スリープ起床の設定は変更していません．")
                return
            }
            switch PowerScheduleGuard.decideCancel(current: current, owned: owned, legacyTimeHints: hints) {
            case .nothingToCancel:
                self.ownedWakeEvents = []
                completion(nil)
            case .cancelOurs:
                self.runAdminShell("/usr/bin/pmset repeat cancel") { ok in
                    if ok { self.ownedWakeEvents = [] }
                    completion(ok ? nil : "⚠️ スリープ起床(pmset)の解除がキャンセル/失敗しました．")
                }
            case .keepForeign(let events):
                completion("⚠️ ほかの電源スケジュール（\(events.joined(separator: " / "))）が設定されているため，スリープ起床の設定は変更していません．不要な場合は，ターミナルで「sudo pmset repeat cancel」を実行してください．")
            }
        }
    }

    /// ArkServer が `pmset repeat` に加えたと記録している行．
    private var ownedWakeEvents: [String] {
        get { UserDefaults.standard.stringArray(forKey: "scheduleOwnedWakeEvents") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "scheduleOwnedWakeEvents") }
    }

    /// いまの繰り返しの電源イベント（`pmset -g sched`．管理者権限は要らない）．読み取れなければ nil。
    private func currentRepeatingPowerEvents() -> [String]? {
        guard let output = runProcessCapturingOutput("/usr/bin/pmset", ["-g", "sched"]) else { return nil }
        return PowerScheduleGuard.repeatingEvents(fromSchedOutput: output)
    }

    /// 管理者権限でシェルコマンドを実行（GUIでパスワード入力を求める）
    private func runAdminShell(_ command: String, completion: @escaping (Bool) -> Void) {
        DispatchQueue.global(qos: .userInitiated).async {
            let escaped = command.replacingOccurrences(of: "\"", with: "\\\"")
            let source = "do shell script \"\(escaped)\" with administrator privileges"
            var errorDict: NSDictionary?
            if let script = NSAppleScript(source: source) {
                script.executeAndReturnError(&errorDict)
                completion(errorDict == nil)
            } else {
                completion(false)
            }
        }
    }

    /// コマンドを実行して標準出力を返す．起動できない，または異常終了したときは nil。
    private func runProcessCapturingOutput(_ launchPath: String, _ args: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        // 出力を読み切ってから終了を待つ（パイプが満杯になって止まるのを避ける）
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    @discardableResult
    private func runProcess(_ launchPath: String, _ args: [String]) -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: launchPath)
        process.arguments = args
        do {
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        } catch {
            return -1
        }
    }

    func netServiceDidPublish(_ sender: NetService) {
        let ipAddress = getIPAddress() ?? "N/A"
        self.serverURL = "http://\(ipAddress):\(sender.port)"
        self.publishedServiceName = sender.name
        // 同名サービスが既にLAN上にあると Bonjour は自動リネームして公開する。
        // 黙ってリネームされると iOS 側で「設定した名前が見つからない」ように見えるため、
        // 実際に公開された名前をステータスに出して気づけるようにする。
        let requestedName = serverDisplayName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !requestedName.isEmpty && sender.name != requestedName {
            self.statusMessage = "✅ 実行中: http://\(ipAddress):\(sender.port)（名前重複のため「\(sender.name)」として公開中）"
        } else {
            self.statusMessage = "✅ 実行中: http://\(ipAddress):\(sender.port)"
        }
    }

    /// Bonjour の公開自体に失敗したとき（名前衝突で自動リネームも効かない場合など）。
    /// これを実装しないと、サーバーは動いているのに iOS から一切発見できない状態が
    /// 何のエラー表示もなく続いてしまう。
    func netService(_ sender: NetService, didNotPublish errorDict: [String: NSNumber]) {
        self.statusMessage = "⚠️ サーバーは起動していますが，ネットワーク公開（Bonjour）に失敗しました．iOSから自動発見できません．"
    }

    func netService(_ sender: NetService, didNotResolve errorDict: [String : NSNumber]) {
        self.statusMessage = "❌ Bonjour publish failed."
        let engine = hummingbirdEngine
        Task { await engine.stop() }
    }
}
