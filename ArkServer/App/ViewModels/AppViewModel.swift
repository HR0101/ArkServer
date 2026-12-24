import Combine
import Foundation
import Observation

/// アプリ全体で共有する機能別ViewModelを生成し，画面遷移を管理します．
///
/// 各機能のViewModelはこの型が所有し，View側で直接生成しません．
/// 子ViewModelは必要なViewが個別に監視し，ルート画面への一括通知は行いません．
/// `@Observable`（#109）．起動時に `ArkServerApp` が 1 回だけ作り，`ContentView` へ渡す．
@MainActor
@Observable
final class AppViewModel {
  var selection: NavigationSelection? = .home
  var isShowingStorageManager = false
  var isShowingAccessLog = false
  var sceneExtractionNavigationError: String?
  private(set) var isServerRunning = false
  private(set) var currentServerURL: String?

  let dataManager: LibraryViewModel
  /// 遅延生成する子 ViewModel は，画面の描画中に初めて読まれることがあるので，追跡しない（#109）。
  /// 差分動画の探索結果。再生でライブラリ画面ごと差し替わっても、
  /// 見つけたグループと選んだ組み合わせを持ち越せるようここが持つ（初回アクセスまで遅延生成 #109）。
  @ObservationIgnored private var _variantFinder: VariantVideoViewModel?
  var variantFinder: VariantVideoViewModel {
    if let existing = _variantFinder { return existing }
    let created = VariantVideoViewModel()
    _variantFinder = created
    return created
  }
  var isVariantFinderLoaded: Bool { _variantFinder != nil }

  let webServerManager: ServerViewModel
  let playbackCoordinator: PlaybackCoordinator
  let remotePlaybackSession: RemotePlaybackSession
  /// 差分切り替え再生のリモコン．iPhone から「どの差分を見せるか」を差し替える．
  let remoteVariantSession: RemoteVariantSession
  let appSettings: AppSettings
  /// 視聴位置と再生履歴。実体はサーバーの WebSyncStore なので
  /// ブラウザ UI・iPhone・Android と同じ記録を共有する。
  let watchState: WatchStateStore
  /// 動画のタグ・星評価・スマートアルバム（#121）。実体は watchState と同じ WebSyncStore。
  let mediaMetadata: MediaMetadataStore
  /// 自動再生・リピート・シャッフル・再生速度（端末ごとの好みなので同期しない）。
  let playbackSettings = PlaybackSettings()
  /// 通常再生での視聴の記録（長押し早送り・見返し・お気に入りの区間，#143）。
  /// 実体は `<保存先>/holdboost_heatmaps.json`。オートグライドと時間の予算の再生がこれを読む。
  let heatmapStore: HoldBoostHeatmapStore
  /// シーン抽出画面の状態（画面を開くまで遅延生成 #109）。
  @ObservationIgnored private var _sceneExtraction: SceneExtractionViewModel?
  var sceneExtraction: SceneExtractionViewModel {
    if let existing = _sceneExtraction { return existing }
    let created = SceneExtractionViewModel()
    _sceneExtraction = created
    return created
  }
  var isSceneExtractionLoaded: Bool { _sceneExtraction != nil }

  /// ミュージックビデオ作成の状態（画面を開くまで遅延生成 #109）。
  @ObservationIgnored private var _musicVideo: MusicVideoViewModel?
  var musicVideo: MusicVideoViewModel {
    if let existing = _musicVideo { return existing }
    let created = MusicVideoViewModel()
    _musicVideo = created
    return created
  }
  var isMusicVideoLoaded: Bool { _musicVideo != nil }

  /// シーン検索の索引づくりと検索結果（画面を開くまで遅延生成 #109）。
  /// 画面を離れても裏の解析を続けられるよう，ここが持つ（#130）。
  @ObservationIgnored private var _sceneSearch: SceneSearchViewModel?
  var sceneSearch: SceneSearchViewModel {
    if let existing = _sceneSearch { return existing }
    let created = SceneSearchViewModel()
    _sceneSearch = created
    return created
  }
  var isSceneSearchLoaded: Bool { _sceneSearch != nil }

  @ObservationIgnored private var cancellables = Set<AnyCancellable>()
  @ObservationIgnored private var sceneExtractionReturnSelection: NavigationSelection = .home
  /// シーン抽出の画面へ渡したライブラリの動画。採用区間を MV へ送るとき (#129) の動画 ID の手がかりにする。
  @ObservationIgnored private var sceneExtractionItem: VideoItem?
  @ObservationIgnored private var settingsRouting = SettingsRouting()

  convenience init() {
    self.init(
      dataManager: LibraryViewModel(),
      playbackCoordinator: PlaybackCoordinator(),
      appSettings: AppSettings()
    )
  }

  init(
    dataManager: LibraryViewModel,
    playbackCoordinator: PlaybackCoordinator,
    appSettings: AppSettings
  ) {
    self.dataManager = dataManager
    self.playbackCoordinator = playbackCoordinator
    let remotePlaybackSession = RemotePlaybackSession(
      playbackCoordinator: playbackCoordinator
    )
    self.remotePlaybackSession = remotePlaybackSession
    let remoteVariantSession = RemoteVariantSession(
      playbackCoordinator: playbackCoordinator
    )
    self.remoteVariantSession = remoteVariantSession
    // watchState が同じ syncStore を握るため、先にローカル変数で受けてから self へ入れる。
    let webServerManager = ServerViewModel(
      dataManager: dataManager,
      remotePlaybackSession: remotePlaybackSession,
      remoteVariantSession: remoteVariantSession
    )
    self.webServerManager = webServerManager
    self.appSettings = appSettings
    self.watchState = WatchStateStore(store: webServerManager.syncStore)
    self.mediaMetadata = MediaMetadataStore(store: webServerManager.syncStore)
    self.heatmapStore = HoldBoostHeatmapStore(rootURL: dataManager.appRootURL)

    // ServerViewModel は @Observable（#109）。稼働中かと URL が変わるたびに，書き換わったあとの値を写す。
    ObservationChangeWatcher.watch { [weak webServerManager] in
      _ = webServerManager?.serverStartTime
      _ = webServerManager?.serverURL
    } onChange: { [weak self, weak webServerManager] in
      guard let self, let webServerManager else { return }
      let isRunning = webServerManager.serverStartTime != nil
      if self.isServerRunning != isRunning { self.isServerRunning = isRunning }
      if self.currentServerURL != webServerManager.serverURL { self.currentServerURL = webServerManager.serverURL }
    }
    .store(in: &cancellables)

    // お気に入りの置き場は websync.json(watchState)ひとつ。ライブラリ側は問い合わせるだけ。
    dataManager.attachFavoriteStore(watchState)

    // アップデートは，書き出しの実行中には始めない（未生成の遅延 ViewModel は初期化しない）。
    AppUpdater.shared.activeWorkProvider = { [weak self] in
      guard let sceneExtraction = self?._sceneExtraction,
            sceneExtraction.isExportingClip || sceneExtraction.isExportingDataset else { return nil }
      return "シーン抽出の書き出し"
    }
  }

  // MARK: - 詳細設定ページ

  /// 詳細設定のページを開きます．元の画面は覚えておき，`closeSettings()` で戻します．
  func openSettings(_ pane: SettingsPane = .connection) {
    selection = settingsRouting.opening(from: selection, pane: pane)
  }

  /// 詳細設定を閉じて，開く前の画面へ戻します．
  func closeSettings() {
    selection = settingsRouting.closing()
  }

  /// レールの歯車用．設定中なら戻り，そうでなければ開きます．
  func toggleSettings() {
    if SettingsRouting.isSettings(selection) { closeSettings() } else { openSettings() }
  }

  /// ライブラリ内の動画を解析画面へ渡します．
  func openSceneExtraction(for item: VideoItem) {
    guard item.mediaType == .video else {
      sceneExtractionNavigationError = "画像はシーン抽出できません．動画を1本選択してください．"
      return
    }
    guard !item.isInTrash else {
      sceneExtractionNavigationError = "ゴミ箱内の動画は解析できません．先に元へ戻してください．"
      return
    }
    guard let url = dataManager.fileURL(for: item) else {
      sceneExtractionNavigationError = "動画の実ファイルが見つかりません．リンク元や保存先を確認してください．"
      return
    }

    if selection != .sceneExtraction {
      sceneExtractionReturnSelection = selection ?? .home
    }
    selection = .sceneExtraction
    sceneExtractionItem = item
    Task {
      await sceneExtraction.loadVideo(from: url)
    }
  }

  /// シーン抽出で採用した区間を，ミュージックビデオの素材として送り，その画面を開きます (#129)．
  ///
  /// シーン抽出は動画をファイルの場所で扱うので，ここでライブラリの動画に対応づけます．
  /// MV 側は受け取った区間の中からだけカットを選びます．
  func sendAcceptedScenesToMusicVideo() {
    let sceneExtraction = self.sceneExtraction
    guard let document = sceneExtraction.videoDocument else {
      sceneExtraction.errorMessage = "動画が開かれていません．"
      return
    }
    let dataManager = self.dataManager
    let sourceKey = AcceptedSceneStore.sourceKey(document.url)
    guard let item = CreativePipeline.libraryVideo(
      matching: sourceKey,
      preferred: sceneExtractionItem,
      in: dataManager.videos,
      keyForVideo: { item in dataManager.fileURL(for: item).map { AcceptedSceneStore.sourceKey($0) } }
    ) else {
      sceneExtraction.errorMessage = "この動画がライブラリに見つかりません．MV の素材にできるのはライブラリの動画だけです．"
      return
    }
    let clips = CreativePipeline.drafts(
      fromAccepted: sceneExtraction.candidates,
      videoID: item.id,
      videoDuration: document.duration
    )
    guard !clips.isEmpty else {
      sceneExtraction.errorMessage = "採用した区間がありません．候補を「採用」にしてから送ってください（1秒未満の区間は送りません）．"
      return
    }
    sceneExtraction.pause()
    musicVideo.receiveSceneClips(clips)
    selection = .musicVideo
  }

  /// 解析結果を保持したまま，元のライブラリ画面へ戻します．
  func closeSceneExtraction() {
    _sceneExtraction?.pause()
    selection = sceneExtractionReturnSelection
  }
}
