import AppKit
import SwiftUI

// MARK: - メインビュー
struct ContentView: View {
    /// アプリ全体の状態（@Observable．#109）。ArkServerApp が 1 回だけ作って渡す。画面の選択などの束縛を作るので @Bindable。
    @Bindable private var viewModel: AppViewModel
    private let dataManager: LibraryViewModel
    private let playbackCoordinator: PlaybackCoordinator
    /// アプリ全体の設定（@Observable．#109）。body で読んだ項目だけが追跡される。
    private let appSettings: AppSettings
    /// サイドバーの幅。UserDefaults に保存し、ドラッグまたはキーボード操作で可変にできる。
    @AppStorage(SidebarLayoutMetrics.widthDefaultsKey) private var storedSidebarWidth: Double = Double(SidebarLayoutMetrics.defaultWidth)
    @State private var sidebarDragStartWidth: CGFloat?
    @State private var isSidebarVisible = true

    private var sidebarWidth: CGFloat {
        SidebarLayoutMetrics.clampedWidth(CGFloat(storedSidebarWidth))
    }

    init(viewModel: AppViewModel) {
        _viewModel = Bindable(viewModel)
        self.dataManager = viewModel.dataManager
        self.playbackCoordinator = viewModel.playbackCoordinator
        self.appSettings = viewModel.appSettings
    }

    var body: some View {
        // 再生中はライブラリ画面（サイドバー/ツールバー含む）ごとプレイヤーに差し替え、
        // 他のUIが前面に残らない完全な全画面にする（元アプリと同じ方式）。
        // ただし通常再生をIキーでミニプレイヤー化した間はアルバム一覧を操作できるよう裏に残す。
        ZStack(alignment: .bottomTrailing) {
            // ライブラリ画面を外した瞬間に素の（＝黒い）ウィンドウ背景が覗かないよう、
            // 常駐する下地を1枚敷いておく。上端の黒帯対策の要はこの下地とウィンドウ設定であって、
            // ライブラリ画面を出しっぱなしにすることではない。
            if shouldShowLibraryView {
              // デスクトップが透けるガラス地はやめ、単色の下地にする（色の濁りと環境による見た目の差をなくす）。
              NeomorphicTheme.rail
                .ignoresSafeArea()
            } else {
              Color.black.ignoresSafeArea()
            }

            if let error = dataManager.storageInitializationError {
                LibraryStorageInitializationErrorView(
                    error: error,
                    onRetry: { dataManager.retryStorageInitialization() }
                )
            } else if let failure = dataManager.libraryLoadFailure {
                LibraryLoadFailureView(
                    failure: failure,
                    onRetry: { dataManager.retryLoadingLibrary() }
                )
            } else {
                // 再生中はライブラリ画面を本当に破棄する。opacity 0 で残すと、
                // ホームの1秒ごとのシステム監視・アルバム一覧のサムネイル・影付きカードが
                // 再生中もずっと描画され続け、動画がカクつく。差分探索画面はライブラリとは
                // 独立した兄弟Viewなので、こちらを外しても探索位置は保持される。
                if shouldShowLibraryView {
                    libraryView
                    StorageStatusBanners(library: dataManager, server: viewModel.webServerManager)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }

                if let albumID = playbackCoordinator.variantFinderAlbumID {
                    variantFinderOverlay(albumID: albumID)
                        .zIndex(1)
                }

                if let mode = playbackCoordinator.mode {
                    playerOverlay(for: mode)
                        .zIndex(2)
                }
            }
        }
        // ウィンドウのクロム設定はライブラリ画面の有無に関わらず効かせる必要があるため、
        // ライブラリ画面ではなくこの常駐の階層に付ける。
        .toolbar(isToolbarHidden ? .hidden : .automatic, for: .windowToolbar)
        // タイトルバーの帯は、左のレールと同じ「窓の枠」の色にして内側のパネルをくぼませて見せる。
        // 帯の色は、ツールバーの背景として描かず、窓の背景色（WindowChromeConfigurator で枠の色にしてある）に任せる。
        // ツールバーの背景を出すと、検索欄などのあるライブラリ画面で、帯がパネルの中（見出しの背後）まで広がってしまう。
        .toolbarBackground(.hidden, for: .windowToolbar)
        .background(
            WindowChromeConfigurator(isToolbarHidden: isToolbarHidden)
        )
        .tint(NeomorphicTheme.accent)
        .toggleStyle(AppToggleStyle())
        .preferredColorScheme(appSettings.neomorphicDarkBase ? .dark : .light)
        .environment(playbackCoordinator)
        .environment(viewModel.remotePlaybackSession)
        .environment(viewModel.remoteVariantSession)
        .environment(appSettings)
        .environment(viewModel.watchState)
        .environment(viewModel.mediaMetadata)
        .focusedSceneValue(
            \.appMenuContext,
            dataManager.isStorageReady ? appMenuContext : nil
        )
        .sheet(isPresented: $viewModel.isShowingStorageManager) {
            StorageManagerView(dataManager: dataManager)
        }
        .sheet(isPresented: $viewModel.isShowingAccessLog) {
            AccessLogView(webServerManager: viewModel.webServerManager)
        }
        .appAlert(
            "ファイル操作の結果",
            isPresented: Binding(
                get: { dataManager.mediaDeletionNotice != nil },
                set: { if !$0 { dataManager.mediaDeletionNotice = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                dataManager.mediaDeletionNotice = nil
            }
        } message: {
            Text(dataManager.mediaDeletionNotice ?? "")
        }
        .appAlert(
            "シーン抽出を開始できません",
            isPresented: Binding(
                get: { viewModel.sceneExtractionNavigationError != nil },
                set: { if !$0 { viewModel.sceneExtractionNavigationError = nil } }
            )
        ) {
            Button("OK", role: .cancel) {
                viewModel.sceneExtractionNavigationError = nil
            }
        } message: {
            Text(viewModel.sceneExtractionNavigationError ?? "")
        }
    }

    /// 管理の画面（接続・ファイル・使用状況）。サイドバーで選ぶ。
    private func dashboard(_ page: DashboardPage) -> some View {
        HomeView(page: page, dataManager: dataManager, webServerManager: viewModel.webServerManager)
            .id(page)
            .navigationTitle(page.title)
    }

    /// 左のサイドバー。設定のページでは、アルバムの一覧の代わりに設定の項目の一覧を出す。
    @ViewBuilder
    private var sidebarColumn: some View {
        if case .settings(let pane) = viewModel.selection {
            SettingsSidebarView(
                selected: pane,
                onSelect: { viewModel.openSettings($0) },
                onBack: { viewModel.closeSettings() }
            )
        } else {
            MainSidebarView(
                dataManager: dataManager,
                webServerManager: viewModel.webServerManager,
                selection: $viewModel.selection,
                columnWidth: sidebarWidth
            )
        }
    }

    /// ミニプレイヤー表示中は通常再生の裏でライブラリも操作できるようにする。
    private var shouldShowLibraryView: Bool {
        guard let mode = playbackCoordinator.mode else { return true }
        if case .single = mode {
            return playbackCoordinator.isMiniPlayerActive
        }
        return false
    }

    private var isToolbarHidden: Bool {
        guard let mode = playbackCoordinator.mode else { return false }
        if case .single = mode, playbackCoordinator.isMiniPlayerActive { return false }
        return true
    }

    /// sheet は別ウィンドウ扱いになり、ContentView のプレイヤーをその上へ重ねられない。
    /// 同じ ZStack に探索画面を置き、再生時はこの View を残したままプレイヤーを最前面へ出す。
    private func variantFinderOverlay(albumID: UUID) -> some View {
        ZStack {
            Color.black.opacity(0.24)
                .ignoresSafeArea()

            VariantVideoView(
                items: variantFinderItems,
                dataManager: dataManager,
                hostWindowSize: playbackCoordinator.variantFinderHostSize,
                initialSearchMode: playbackCoordinator.variantFinderAlignmentMode == .content
                    ? .partial
                    : .normal,
                onClose: playbackCoordinator.closeVariantFinder
            )
            .environment(viewModel.variantFinder)
            .appSheet()
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(NeomorphicTheme.cardBorder, lineWidth: 0.5)
            )
            .id("\(albumID.uuidString)-\(String(describing: playbackCoordinator.variantFinderAlignmentMode))")
        }
    }

    /// 開いた時点の検索・並べ替え順を保ちつつ、削除された項目は現在のライブラリから除く。
    private var variantFinderItems: [VideoItem] {
        let itemsByID = Dictionary(
            dataManager.videos.map { ($0.id, $0) },
            uniquingKeysWith: { current, _ in current }
        )
        return playbackCoordinator.variantFinderItemIDs.compactMap { id in
            guard let item = itemsByID[id], !item.isInTrash else { return nil }
            return item
        }
    }

    /// 再生中はウィンドウ全体を占有するプレイヤー（通常再生はIキーでミニプレイヤー化できる）
    @ViewBuilder
    private func playerOverlay(for mode: PlaybackCoordinator.Mode) -> some View {
        switch mode {
        case .single(let playlist, let current):
            VideoPlayerView(
                videos: playlist,
                currentVideo: current,
                dataManager: dataManager,
                watchState: viewModel.watchState,
                settings: viewModel.playbackSettings,
                heatmapStore: viewModel.heatmapStore,
                initialStartTime: playbackCoordinator.singleStartTime
            )
                .id(current.id)
        case .tour(let session):
            PlaybackTourView(session: session, dataManager: dataManager)
                .id(session.id)
        case .multi(let videos):
            MultiVideoPlayerView(videos: videos, dataManager: dataManager)
                .ignoresSafeArea()
        case .variantSwitch(let videos, let alignment):
            VariantSwitchPlayerView(
                videos: videos,
                dataManager: dataManager,
                alignmentMode: alignment
            )
                // 再生中に iPhone から別の組を送られたら，プレイヤーを作り直す
                // （識別子が無いと，前の組の ViewModel が残って新しい組が映らない）．
                .id("\(videos.map(\.id.uuidString).joined(separator: ","))-\(alignment)")
                .ignoresSafeArea()
        case .slideshow(let videos):
            SlideshowPlayerView(videos: videos, dataManager: dataManager)
                .ignoresSafeArea()
        case .splitPlay(let video, let splitCount):
            SplitVideoPlayerView(
                video: video,
                splitCount: splitCount,
                dataManager: dataManager
            )
                .ignoresSafeArea()
        case .photos(let playlist, let current):
            PhotoViewerView(
                photos: playlist,
                current: current,
                dataManager: dataManager
            )
        }
    }

    private var libraryView: some View {
        ZStack {
            // ツールバーの背後まで同じ背景（窓の枠の色）を広げ，フルスクリーン時の色の段差をなくす。
            NeomorphicTheme.rail.ignoresSafeArea()

            // 標準の NavigationSplitView は macOS 26 でサイドバーが「浮いた角丸のガラス」になり、
            // 窓の端や上下に余白ができて平らにできない。そこで左カラムを自前で組み、窓の端から端まで
            // 単色で伸ばす（タイトルバーの帯もサイドバーと同じ色にして、一続きに見せる）。
            HStack(spacing: 0) {
                // 左端のアイコンのレール。サイドバーを隠しても残り、主要な行き先と設定へいつでも移れる。
                SidebarRailView(
                    dataManager: dataManager,
                    watchState: viewModel.watchState,
                    selection: $viewModel.selection,
                    allVideosAlbumID: dataManager.albums.first { $0.name == LibraryViewModel.allVideosAlbumName }?.id,
                    allPhotosAlbumID: dataManager.albums.first { $0.name == LibraryViewModel.allPhotosAlbumName }?.id,
                    onShowStorage: { viewModel.isShowingStorageManager = true },
                    onShowPreferences: { viewModel.toggleSettings() }
                )
                .background(NeomorphicTheme.rail.ignoresSafeArea())

                // サイドバーと内容は、窓の枠の内側にはめ込んだ1枚の角丸パネルにする。
                HStack(spacing: 0) {
                if isSidebarVisible {
                    sidebarColumn
                        .frame(width: sidebarWidth)
                        .frame(maxHeight: .infinity)
                        .background(NeomorphicTheme.sidebar.ignoresSafeArea())
                        .overlay(alignment: .trailing) {
                            SidebarResizeHandle(
                                currentWidth: sidebarWidth,
                                dragStartWidth: $sidebarDragStartWidth,
                                onWidthChange: { updated in
                                    storedSidebarWidth = Double(updated)
                                },
                                onReset: {
                                    storedSidebarWidth = Double(SidebarLayoutMetrics.defaultWidth)
                                }
                            )
                            .ignoresSafeArea()
                        }
                        .transition(.move(edge: .leading))
                }

                NavigationStack {
                    switch viewModel.selection {
                    case .home:
                        dashboard(.connection)
                    case .files:
                        dashboard(.files)
                    case .usage:
                        dashboard(.usage)
                    case .favorites:
                        LibraryCategoryView(
                            kind: .favorites,
                            dataManager: dataManager,
                            onAnalyzeScenes: viewModel.openSceneExtraction
                        )
                            .navigationTitle("お気に入り")
                    case .continueWatching:
                        LibraryCategoryView(
                            kind: .continueWatching,
                            dataManager: dataManager,
                            onAnalyzeScenes: viewModel.openSceneExtraction
                        )
                            .navigationTitle("続きを見る")
                    case .history:
                        LibraryCategoryView(
                            kind: .history,
                            dataManager: dataManager,
                            onAnalyzeScenes: viewModel.openSceneExtraction
                        )
                            .navigationTitle("再生履歴")
                    case .smartAlbum(let id):
                        if let rule = viewModel.mediaMetadata.smartAlbum(id: id) {
                            LibraryCategoryView(
                                kind: .smartAlbum(id),
                                dataManager: dataManager,
                                onAnalyzeScenes: viewModel.openSceneExtraction
                            )
                                .navigationTitle(rule.name)
                                // 別のスマートアルバムへ移ったら，選択や検索を持ち越さない。
                                .id(id)
                        } else {
                            ContentUnavailableView("スマートアルバムが見つかりません", systemImage: "questionmark.folder")
                        }
                    case .trash:
                        LibraryCategoryView(
                            kind: .trash,
                            dataManager: dataManager,
                            onAnalyzeScenes: viewModel.openSceneExtraction
                        )
                            .navigationTitle("ゴミ箱")
                    case .sceneExtraction:
                        SceneExtractionView(
                            viewModel: viewModel.sceneExtraction,
                            onClose: viewModel.closeSceneExtraction,
                            onSendToMusicVideo: viewModel.sendAcceptedScenesToMusicVideo
                        )
                    case .musicVideo:
                        MusicVideoView(
                            viewModel: viewModel.musicVideo,
                            dataManager: dataManager
                        )
                    case .sceneSearch:
                        SceneSearchView(
                            viewModel: viewModel.sceneSearch,
                            dataManager: dataManager
                        )
                            .navigationTitle("シーン検索")
                    case .albums:
                        AlbumOverviewView(
                            dataManager: dataManager,
                            selection: $viewModel.selection
                        )
                            .navigationTitle("アルバム一覧")
                    case .album(let albumID):
                        if let album = dataManager.albums.first(
                            where: { $0.id == albumID }
                        ) {
                            AlbumDetailView(
                                album: album,
                                dataManager: dataManager,
                                onAnalyzeScenes: viewModel.openSceneExtraction
                            )
                                .navigationTitle(album.displayTitle)
                        } else {
                            ContentUnavailableView("アルバムが見つかりません", systemImage: "questionmark.folder")
                        }
                    case .folder(let path, let isPhoto):
                        FolderDetailView(
                            path: path,
                            isPhoto: isPhoto,
                            dataManager: dataManager,
                            selection: $viewModel.selection,
                            onAnalyzeScenes: viewModel.openSceneExtraction
                        )
                            .navigationTitle(path.components(separatedBy: "/").last ?? path)
                    case .settings(let pane):
                        SettingsPageView(
                            pane: pane,
                            dataManager: dataManager,
                            webServerManager: viewModel.webServerManager,
                            appSettings: appSettings
                        )
                            .navigationTitle("設定")
                    case .none:
                        ContentUnavailableView("サイドバーから項目を選択してください", systemImage: "sidebar.left")
                    }
                }
                // ツールバーのメニューだけがアクセントの青になり、ボタンの中立色とちぐはぐに見えるので、
                // 内容側（ツールバー含む）の色味は文字色にそろえる。ホームは自分でアクセントを指定している。
                .tint(NeomorphicTheme.ink)
                // ページ見出しと同じ文字がタイトルバーにも出て重複するので、ツールバーのタイトルは外す
                // （ウィンドウ自体のタイトルは残るので、Mission Control などでは識別できる）。
                .toolbar(removing: .title)
                // タイトルを外すと、右寄せだった各画面のボタンが左へ詰まるので、中央に伸びる空きを置いて右側に戻す。
                .toolbar { principalSpacer }
                }
                // パネルの上端は、ツールバー（タイトルバーの帯）の下から始める。右と下には枠の色を少し残す。
                // 下地を持たない画面（ライブラリの一覧など）でも、窓の枠の色が透けないよう、内容の下地はパネルが持つ。
                .background(NeomorphicTheme.canvas)
                .clipShape(RoundedRectangle(cornerRadius: DS.cardCornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DS.cardCornerRadius, style: .continuous)
                        .strokeBorder(NeomorphicTheme.cardBorder, lineWidth: 1)
                )
                .padding(.top, 44)
                .padding(.trailing, 8)
                .padding(.bottom, 8)
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Group {
                        AppUpdateAvailabilityButton()
                    }
                    .appToolbarItem()
                }
                ToolbarItemGroup(placement: .navigation) {
                    Group {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) { isSidebarVisible.toggle() }
                        } label: {
                            Label("サイドバー", systemImage: "sidebar.leading")
                        }
                        .keyboardShortcut("s", modifiers: [.command, .control])
                        .help(isSidebarVisible ? "サイドバーを隠す（⌃⌘S）" : "サイドバーを表示（⌃⌘S）")

                    }
                    .appToolbarItem()
                }
            }
        }
        // tint / preferredColorScheme / toolbarBackground / WindowChromeConfigurator は
        // 再生中もウィンドウに効かせ続ける必要があるため body 側（常駐する階層）に付けてある。
        .ignoresSafeArea()
    }

    /// ツールバーの中央に伸びる透明な空き。macOS 26 では部品ごとに丸い背景が付くので、その背景は消す。
    @ToolbarContentBuilder
    private var principalSpacer: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarItem(placement: .principal) {
                Color.clear.frame(minWidth: 40, maxWidth: .infinity, minHeight: 1)
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .principal) {
                Color.clear.frame(minWidth: 40, maxWidth: .infinity, minHeight: 1)
            }
        }
    }

    private var appMenuContext: AppMenuContext {
        AppMenuContext(
            isLibraryLoaded: dataManager.isLibraryLoaded,
            isServerRunning: viewModel.isServerRunning,
            serverURL: viewModel.currentServerURL,
            canRefreshLinkedFolders: dataManager.linkedFolderCount > 0,
            isPresentingPlayer: playbackCoordinator.isPresenting,
            canToggleMiniPlayer: isSingleVideoPlayback,
            isMiniPlayerActive: playbackCoordinator.isMiniPlayerActive,
            showPreferences: { viewModel.openSettings() },
            showStorageManager: { viewModel.isShowingStorageManager = true },
            showAccessLog: { viewModel.isShowingAccessLog = true },
            exportDiagnostics: {
                DiagnosticsExporter.export(
                    dataManager: dataManager, server: viewModel.webServerManager, isServerRunning: viewModel.isServerRunning)
            },
            showHome: { viewModel.selection = .home },
            showAllVideos: {
                selectSystemAlbum(named: LibraryViewModel.allVideosAlbumName)
            },
            showAllPhotos: {
                selectSystemAlbum(named: LibraryViewModel.allPhotosAlbumName)
            },
            showFavorites: { viewModel.selection = .favorites },
            showTrash: { viewModel.selection = .trash },
            refreshLinkedFolders: {
                Task { await dataManager.rescanAllLinkedFolders() }
            },
            openDataFolder: dataManager.openAppRootFolderInFinder,
            startServer: viewModel.webServerManager.startServer,
            stopServer: viewModel.webServerManager.stopServer,
            openServerInBrowser: openServerInBrowser,
            copyServerURL: copyServerURL,
            closePlayer: playbackCoordinator.close,
            toggleMiniPlayer: toggleMiniPlayer
        )
    }

    private var isSingleVideoPlayback: Bool {
        guard let mode = playbackCoordinator.mode else { return false }
        if case .single = mode {
            return true
        }
        return false
    }

    private func selectSystemAlbum(named name: String) {
        guard let albumID = dataManager.albums.first(
            where: { $0.name == name }
        )?.id else {
            return
        }
        viewModel.selection = .album(albumID)
    }

    private func openServerInBrowser() {
        guard let value = viewModel.currentServerURL,
              let url = URL(string: value) else {
            return
        }
        NSWorkspace.shared.open(url)
    }

    private func copyServerURL() {
        guard let value = viewModel.currentServerURL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    private func toggleMiniPlayer() {
        guard isSingleVideoPlayback else { return }
        playbackCoordinator.isMiniPlayerActive.toggle()
    }
}

/// 保存先・保存結果の警告バナー．保存に失敗したときと，読み取り専用で開いているときに，画面の上部へ出す．
private struct StorageStatusBanners: View {
    let library: LibraryViewModel
    let server: ServerViewModel

    var body: some View {
        VStack(spacing: 8) {
            if let version = library.libraryReadOnlySchemaVersion {
                banner(
                    icon: "lock.fill",
                    message: "このライブラリは新しい形式（v\(version)）で保存されているため，読み取り専用で開いています．変更は保存されません．アプリを最新版に更新してください．",
                    actions: [
                        .init(title: "Finder で確認", systemImage: "folder") { revealInFinder(library.dataFileURL.path) },
                    ]
                )
            }
            if let failure = library.librarySaveFailure {
                banner(
                    icon: "exclamationmark.triangle.fill",
                    message: "ライブラリを保存できませんでした．\(failure.reason)　ディスクの空き容量と書き込み権限を確認してください．",
                    actions: [
                        .init(title: "再試行", systemImage: "arrow.clockwise") { library.retrySavingLibrary() },
                        .init(title: "Finder で確認", systemImage: "folder") { revealInFinder(failure.filePath) },
                    ]
                )
            }
            if let message = server.syncSaveFailureMessage {
                banner(
                    icon: "exclamationmark.triangle.fill",
                    message: "再生位置・履歴・お気に入りを保存できませんでした．\(message)",
                    actions: [
                        .init(title: "再試行", systemImage: "arrow.clockwise") { server.retrySyncSave() },
                    ]
                )
            }
        }
        .padding(.top, 8)
        .padding(.horizontal, 16)
    }

    private struct BannerAction: Identifiable {
        let title: String
        let systemImage: String
        let run: () -> Void
        var id: String { title }
    }

    private func banner(icon: String, message: String, actions: [BannerAction]) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(.orange)
            Text(message)
                .font(.appCaptionStrong)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(actions) { action in
                Button(action: action.run) {
                    Label(action.title, systemImage: action.systemImage)
                }
                .controlSize(.small)
            }
        }
        .padding(12)
        .frame(maxWidth: 760)
        .background(NeomorphicTheme.card, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.orange.opacity(0.6), lineWidth: 1))
    }
}

/// Finder で，指定のパス（無ければ存在する一番近い親フォルダ）を見せる．
private func revealInFinder(_ path: String) {
    NSWorkspace.shared.activateFileViewerSelecting([LibraryViewModel.nearestExistingURL(forPath: path)])
}

/// ライブラリの読み込みに失敗したときの画面．空のライブラリで初期化・上書きしないために，ここで止める．
private struct LibraryLoadFailureView: View {
    let failure: LibraryLoadFailure
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "externaldrive.badge.exclamationmark")
                .font(.system(size: 52, weight: .semibold))
                .foregroundStyle(.red)

            VStack(spacing: 8) {
                Text(failure.title)
                    .font(.appTitle)
                Text("データを保護するため，空のライブラリでの初期化と上書き保存を止めています．")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            VStack(alignment: .leading, spacing: 14) {
                row(title: "ファイル", value: failure.filePath)
                row(title: "原因", value: failure.reason)
                row(title: "対処", value: failure.recoverySuggestion)
            }
            .padding(20)
            .frame(maxWidth: 680, alignment: .leading)
            .background(NeomorphicTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            HStack(spacing: 12) {
                Button(action: onRetry) {
                    Label("再試行", systemImage: "arrow.clockwise")
                }
                .keyboardShortcut(.defaultAction)

                Button {
                    revealInFinder(failure.filePath)
                } label: {
                    Label("Finder で確認", systemImage: "folder")
                }

                Button("終了") {
                    NSApplication.shared.terminate(nil)
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func row(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.appCaptionStrong)
                .foregroundStyle(.secondary)
            Text(value)
                .textSelection(.enabled)
        }
    }
}

private struct LibraryStorageInitializationErrorView: View {
    let error: LibraryStorageInitializationError
    let onRetry: () -> Void

    /// ディレクトリを作れなかった場合だけ，その場で再試行できる．保存先の URL が取れない場合は再起動が必要．
    private var canRetry: Bool { error.stage == .directoryCreation }

    var body: some View {
        VStack(spacing: 24) {
            Image(systemName: "externaldrive.badge.exclamationmark")
                .font(.system(size: 52, weight: .semibold))
                .foregroundStyle(.red)

            VStack(spacing: 8) {
                Text("ライブラリ保存先を準備できませんでした")
                    .font(.appTitle)
                Text("データを保護するため，ライブラリの読み込みとサーバー起動を停止しています．")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            VStack(alignment: .leading, spacing: 14) {
                errorRow(title: "対象", value: error.locationName)
                errorRow(title: "パス", value: error.targetPath)
                errorRow(title: "原因", value: error.reason)
                errorRow(title: "確認事項", value: error.recoverySuggestion)
            }
            .padding(20)
            .frame(maxWidth: 680, alignment: .leading)
            .background(NeomorphicTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))

            HStack(spacing: 12) {
                if canRetry {
                    Button(action: onRetry) {
                        Label("再試行", systemImage: "arrow.clockwise")
                    }
                    .keyboardShortcut(.defaultAction)
                }

                Button {
                    revealInFinder(error.targetPath)
                } label: {
                    Label("Finder で確認", systemImage: "folder")
                }

                // 外付けディスクが使えないときなどに，別の場所を選び直せる（次回の起動から使う）．
                Button {
                    LibraryStorageLocationPicker.chooseAndApply()
                } label: {
                    Label("保存先を選び直す…", systemImage: "externaldrive.badge.plus")
                }

                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(
                        error.targetPath,
                        forType: .string
                    )
                } label: {
                    Label("パスをコピー", systemImage: "doc.on.doc")
                }

                Button("終了") {
                    NSApplication.shared.terminate(nil)
                }
                .keyboardShortcut(.cancelAction)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func errorRow(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.appCaptionStrong)
                .foregroundStyle(.secondary)
            Text(value)
                .textSelection(.enabled)
        }
    }
}

private struct SidebarResizeHandle: View {
    let currentWidth: CGFloat
    @Binding var dragStartWidth: CGFloat?
    let onWidthChange: (CGFloat) -> Void
    let onReset: () -> Void

    @State private var isHovering = false
    @State private var hasPushedCursor = false

    private var isActive: Bool { isHovering || dragStartWidth != nil }

    var body: some View {
        ZStack(alignment: .trailing) {
            Color.clear
                .frame(width: 7)
                .contentShape(Rectangle())
            Rectangle()
                .fill(isActive ? NeomorphicTheme.accent.opacity(0.65) : NeomorphicTheme.separator)
                .frame(width: isActive ? 2 : 1)
        }
        .onHover { hovering in
            isHovering = hovering
            if hovering && !hasPushedCursor {
                NSCursor.resizeLeftRight.push()
                hasPushedCursor = true
            } else if !hovering && hasPushedCursor && dragStartWidth == nil {
                NSCursor.pop()
                hasPushedCursor = false
            }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    let base = dragStartWidth ?? currentWidth
                    if dragStartWidth == nil { dragStartWidth = base }
                    onWidthChange(SidebarLayoutMetrics.resizedWidth(startingAt: base, translationX: value.translation.width))
                }
                .onEnded { _ in
                    dragStartWidth = nil
                    if !isHovering && hasPushedCursor {
                        NSCursor.pop()
                        hasPushedCursor = false
                    }
                }
        )
        .onTapGesture(count: 2) {
            onReset()
        }
        .onDisappear {
            if hasPushedCursor {
                NSCursor.pop()
                hasPushedCursor = false
            }
        }
        .help("ドラッグでサイドバー幅を変更（ダブルクリックで標準幅にリセット）")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("サイドバーの幅を調整")
        .accessibilityValue("\(Int(currentWidth.rounded()))ポイント")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment:
                onWidthChange(SidebarLayoutMetrics.resizedWidth(startingAt: currentWidth, translationX: 20))
            case .decrement:
                onWidthChange(SidebarLayoutMetrics.resizedWidth(startingAt: currentWidth, translationX: -20))
            @unknown default:
                break
            }
        }
    }
}
