import AppKit
import Charts
import SwiftUI

// MARK: - 管理の画面（接続・ファイル・使用状況）

/// サイドバーで分けた，管理の 3 つの画面。
enum DashboardPage: Hashable {
    /// サーバーの開始・停止，接続先，PIN，自動停止，スケジュール
    case connection
    /// 容量，重複チェック，リンクフォルダ
    case files
    /// Mac の負荷，端末からのアクセス
    case usage

    var title: String {
        switch self {
        case .connection: return "接続"
        case .files: return "ファイル"
        case .usage: return "使用状況"
        }
    }

    var symbol: String {
        switch self {
        case .connection: return "antenna.radiowaves.left.and.right"
        case .files: return "folder"
        case .usage: return "gauge.with.dots.needle.50percent"
        }
    }
}

// MARK: - HomeView（管理の画面）

/// 設定画面と同じく，見出しの下に「左に項目名と説明，右に値や操作」の行を縦に並べる。
/// 面は付けず，見出しの下と行の間の細い線だけで区切る。
struct HomeView: View {
    let page: DashboardPage
    @Bindable var dataManager: LibraryViewModel
    @Bindable var webServerManager: ServerViewModel
    // @Observable の状態は，body の中で読んだ項目だけが追跡されるので，ラッパーは付けない（#109）。
    private let duplicateCheckStatus: DuplicateCheckStatus
    private let linkedFolderScanStatus: LinkedFolderScanStatus
    @State private var systemMonitor = DashboardViewModel()
    @Environment(AppSettings.self) private var appSettings

    @State private var isShowingAccessLog = false
    /// 接続の QR を，どちらで読み取る用にするか（既定は iPhoneアプリ）。
    @AppStorage("connect.qrTarget") private var qrTarget: ConnectQRTarget = .iPhoneApp
    @State private var isShowingStorageManager = false
    @State private var logFilter: Int = 0 // 0: 全て, 1: 動画本体, 2: サムネ, 3: その他
    /// 見出しの2行目に出す、ライブラリの規模（「動画 1,038本 · 画像 26,529枚 · アルバム 513」）。
    @State private var librarySummary = ""

    init(page: DashboardPage = .connection, dataManager: LibraryViewModel, webServerManager: ServerViewModel) {
        self.page = page
        self.dataManager = dataManager
        self.webServerManager = webServerManager
        self.duplicateCheckStatus = dataManager.duplicateCheckStatus
        self.linkedFolderScanStatus = dataManager.linkedFolderScanStatus
    }

    /// ページ周囲の余白（4pt刻み）。
    private static let pagePadding: CGFloat = 32
    /// 見出しどうしの間。
    private static let sectionSpacing: CGFloat = 40

    var body: some View {
        ZStack {
            CommandDeckBackground()
            ScrollView {
                VStack(alignment: .leading, spacing: Self.sectionSpacing) {
                    header
                    switch page {
                    case .connection: connectionPage
                    case .files: filesPage
                    case .usage: usagePage
                    }
                }
                .frame(maxWidth: settingsColumnWidth, alignment: .leading)
                .padding(Self.pagePadding)
                // ウィンドウを広げても，項目の列は真ん中に置く（詳細設定の画面と同じ）。
                .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        // ウィンドウを開いた直後に最初の入力欄（ポート番号）が自動で選択されないようにする。
        .background(InitialFirstResponderClearer())
        .tint(NeomorphicTheme.accent)
        .foregroundStyle(NeomorphicTheme.ink)
        .preferredColorScheme(appSettings.neomorphicDarkBase ? .dark : .light)
        .sheet(isPresented: $isShowingAccessLog) {
            AccessLogView(webServerManager: webServerManager)
        }
        // 重複チェックの件数キャッシュは自動チェックのループ（起動から90秒後に開始，オフなら初回のみ）でしか
        // 作られないため，それまで 0/0 のままになり「今すぐすべてチェック」も押せない．
        // 画面を開いたとき・ライブラリの読み込みが終わったときに一度作っておく．
        .onAppear(perform: refreshDuplicateCheckCountsIfNeeded)
        .onAppear(perform: refreshLibrarySummary)
        .onChange(of: dataManager.isLibraryLoaded) { refreshDuplicateCheckCountsIfNeeded() }
        .onChange(of: dataManager.videos) { refreshLibrarySummary() }
        .onChange(of: dataManager.albums) { refreshLibrarySummary() }
        .sheet(isPresented: $isShowingStorageManager) {
            StorageManagerView(dataManager: dataManager)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(page.title)
                .font(.appLargeTitle)
                .foregroundStyle(NeomorphicTheme.ink)
                .accessibilityAddTraits(.isHeader)
            Text(subtitle)
                .font(.appBody)
                .foregroundStyle(NeomorphicTheme.muted)
        }
    }

    private var subtitle: String {
        switch page {
        case .connection: return "iPhone・ブラウザからの接続を管理します"
        case .files: return librarySummary
        case .usage: return "このMacの負荷と，端末からのアクセスを確認できます"
        }
    }

    /// 見出しと，その下の行。
    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        SettingsSection(title: title) {
            SettingsGroup(plain: true) { content() }
        }
    }

    /// 行の右に置く値（数や状態）。
    private func value(_ text: String) -> some View {
        Text(text)
            .font(.appBody.monospacedDigit())
            .foregroundStyle(NeomorphicTheme.muted)
    }

    // MARK: - 接続

    private var pinState: ConnectPINState {
        ConnectPINState(authEnabled: webServerManager.authEnabled, pin: webServerManager.authPIN)
    }

    @ViewBuilder
    private var connectionPage: some View {
        serverSection
        pinSection
        portSection
        scheduleSection
    }

    private var serverSection: some View {
        section("サーバー") {
            SettingsRow(
                title: webServerManager.isRunning ? "配信中" : "停止中",
                detail: webServerManager.isRunning ? "稼働 \(webServerManager.uptimeString)" : "開始すると，iPhone・ブラウザから接続できます"
            ) {
                serverToggleButton
            }
            if let problem = serverProblem {
                SettingsRow(title: "問題があります", detail: problem) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                        .accessibilityHidden(true)
                }
            }
            if let url = webServerManager.serverURL {
                SettingsRow(title: "ブラウザの接続先", detail: "クリックでコピーできます") {
                    HStack(spacing: 8) {
                        CopyableText(text: url, font: .appMonoBody, tint: NeomorphicTheme.ink)
                        Button("開く") {
                            if let target = URL(string: url) { NSWorkspace.shared.open(target) }
                        }
                        .buttonStyle(.quiet)
                        .accessibilityLabel("ブラウザの接続先を開く")
                    }
                }
                connectQRRow(serverURL: url)
            }
        }
    }

    private var pinSection: some View {
        section("PIN認証") {
            SettingsRow(title: "PINを必須にする", detail: "オフにすると，同じWi-Fi内の誰でも接続できます") {
                SettingsSwitch(title: "PINを必須にする", isOn: $webServerManager.authEnabled)
            }
            if webServerManager.authEnabled {
                SettingsRow(title: "接続PIN", detail: "iPhoneアプリ・ブラウザで入力する番号") {
                    HStack(spacing: 8) {
                        CopyableText(
                            text: webServerManager.authPIN,
                            font: .system(size: 17, weight: .semibold, design: .monospaced),
                            tint: NeomorphicTheme.ink
                        )
                        Button("作り直す") { webServerManager.regeneratePIN() }
                            .buttonStyle(.quiet)
                            .accessibilityLabel("PINを作り直す")
                    }
                }
            }
        }
    }

    private var portSection: some View {
        section("ポートと自動停止") {
            SettingsRow(
                title: "ポート番号",
                detail: webServerManager.isRunning ? "サーバーを停止すると変更できます" : "既定は 8080"
            ) {
                HStack(spacing: 6) {
                    TextField("8080", value: $webServerManager.targetPort, format: .number.grouping(.never))
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 70)
                        .multilineTextAlignment(.center)
                        .accessibilityLabel("ポート番号")
                    Button("戻す") { webServerManager.targetPort = 8080 }
                        .buttonStyle(.quiet)
                        .help("既定(8080)に戻す")
                        .accessibilityLabel("ポート番号を既定(8080)に戻す")
                }
                .disabled(webServerManager.isRunning)
            }
            SettingsRow(title: "自動で停止", detail: "開始してから決まった時間で，アプリを終了します") {
                SettingsSwitch(title: "自動で停止", isOn: $webServerManager.autoStopEnabled)
                    .disabled(webServerManager.isRunning)
            }
            if webServerManager.autoStopEnabled {
                SettingsRow(title: "終了までの時間") {
                    HStack(spacing: 5) {
                        TextField("分", value: $webServerManager.autoStopIntervalMinutes, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 54)
                            .multilineTextAlignment(.trailing)
                            .accessibilityLabel("終了までの時間（分）")
                        Text("分").font(.appCaption).foregroundStyle(NeomorphicTheme.muted)
                            .accessibilityHidden(true)
                    }
                    .disabled(webServerManager.isRunning)
                }
            }
        }
    }

    private var scheduleSection: some View {
        section("スケジュール") {
            SettingsRow(title: "毎日自動で起動・停止", detail: "スリープ中でも，決まった時刻に起動します") {
                SettingsSwitch(title: "毎日自動で起動・停止", isOn: $webServerManager.scheduleEnabled)
            }
            if webServerManager.scheduleEnabled {
                SettingsRow(title: "起動時刻") {
                    AppTimePicker("起動時刻", selection: $webServerManager.scheduleStartTime, displayedComponents: .hourAndMinute)
                        .labelsHidden()
                }
                SettingsRow(title: "停止時刻", detail: "停止時刻になると，アプリは終了します") {
                    AppTimePicker("停止時刻", selection: $webServerManager.scheduleStopTime, displayedComponents: .hourAndMinute)
                        .labelsHidden()
                }
                SettingsRow(
                    title: "このスケジュールを適用",
                    detail: webServerManager.scheduleStatusMessage.isEmpty
                        ? "管理者パスワードの入力を求められます"
                        : webServerManager.scheduleStatusMessage
                ) {
                    Button("適用") { webServerManager.applySchedule() }
                        .buttonStyle(.quiet)
                        .accessibilityLabel("スケジュールを適用")
                }
            }
        }
    }

    private var serverProblem: String? {
        let message = webServerManager.statusMessage
        guard !message.isEmpty, message.contains("❌") || message.contains("⚠️") else { return nil }
        return message
    }

    @ViewBuilder
    private var serverToggleButton: some View {
        if webServerManager.isRunning {
            // 停止は主役の操作ではない（誤って押したくもない）ので、塗りつぶさない。
            Button { webServerManager.stopServer() } label: {
                Text("停止")
            }
            .buttonStyle(AppActionButtonStyle())
            .tint(NeomorphicTheme.ink)
            .accessibilityLabel("サーバーを停止")
        } else {
            Button { webServerManager.startServer() } label: {
                Text("開始")
            }
            .buttonStyle(AppActionButtonStyle(isPrimary: true))
            .accessibilityLabel("サーバーを開始")
        }
    }

    /// 接続の QR。下の切り替えで，iPhoneアプリ用とブラウザ用を選ぶ。
    /// - iPhoneアプリ：PIN 認証がオンなら使い捨ての合言葉を入れ，PIN を打たずに接続できる。
    ///   合言葉は使われるか 4 分たつと替わるので，少しずつ描き直す。
    /// - ブラウザ：接続先の URL だけを入れる。PIN は入れない（画面を見られても漏れないようにする）。
    private func connectQRRow(serverURL: String) -> some View {
        SettingsRow(title: qrTarget.rowTitle, detail: qrTarget.detail(pinState: pinState)) {
            VStack(spacing: 8) {
                TimelineView(.periodic(from: .now, by: 5)) { timeline in
                    if let text = qrText(serverURL: serverURL, now: timeline.date) {
                        QRCodeView(text: text, size: 88)
                            .accessibilityLabel(qrTarget.qrAccessibilityLabel)
                    }
                }
                .frame(width: 88, height: 88)
                FlatSegmentedControl(
                    options: ConnectQRTarget.allCases,
                    title: { $0.optionTitle },
                    selection: $qrTarget,
                    width: 168
                )
                .accessibilityLabel("QRコードの読み取り先")
            }
        }
    }

    private func qrText(serverURL: String, now: Date) -> String? {
        switch qrTarget {
        case .iPhoneApp: return webServerManager.pairingURL(now: now)
        case .browser: return serverURL
        }
    }

    // MARK: - ファイル

    @ViewBuilder
    private var filesPage: some View {
        storageSection
        duplicateSection
        linkedFolderSection
        if !dataManager.linkedFolderConflicts.isEmpty {
            conflictSection
        }
    }

    private var storageSection: some View {
        section("容量") {
            SettingsRow(title: "メディア") { value("\(dataManager.videos.count.formatted())件") }
            SettingsRow(title: "使用容量") { value(dataManager.totalStorageSizeText) }
            SettingsRow(title: "ストレージ管理", detail: "保存先と，ファイルの整理") {
                Button("開く") { isShowingStorageManager = true }
                    .buttonStyle(.quiet)
                    .accessibilityLabel("ストレージ管理を開く")
            }
        }
    }

    private var duplicateSection: some View {
        let checked = duplicateCheckStatus.checkedAlbums.count
        let unchecked = duplicateCheckStatus.uncheckedAlbums.count
        return section("重複チェック") {
            SettingsRow(title: "自動でチェック", detail: "読み込みのあとなどに，裏で同じファイルを探します") {
                SettingsSwitch(title: "自動でチェック", isOn: $dataManager.isAutoDuplicateCheckEnabled)
            }
            SettingsRow(title: "チェック済みのアルバム") { value(checked.formatted()) }
            SettingsRow(title: "未チェックのアルバム") { value(unchecked.formatted()) }
            SettingsRow(
                title: "今すぐすべてチェック",
                detail: duplicateCheckStatus.isAutoChecking ? duplicateCheckStatus.statusMessage : nil
            ) {
                if duplicateCheckStatus.isAutoChecking {
                    ProgressView(value: duplicateCheckStatus.progress, total: 1.0)
                        .progressViewStyle(.linear)
                        .frame(width: 120)
                        .accessibilityLabel("重複チェックの進み具合")
                } else {
                    Button("チェック") { Task { await dataManager.checkAllAlbumsForDuplicatesNow() } }
                        .buttonStyle(.quiet)
                        .disabled(dataManager.isDuplicateCheckRunning || checked + unchecked == 0)
                        .accessibilityLabel("すべてのアルバムの重複をチェック")
                }
            }
        }
    }

    private var linkedFolderSection: some View {
        let folderCount = dataManager.linkedFolderCount
        let scan = linkedFolderScanStatus
        return section("リンクフォルダ") {
            SettingsRow(title: "リンク中のフォルダ") { value("\(folderCount.formatted())フォルダ") }
            SettingsRow(
                title: "リンクフォルダを更新",
                detail: scan.isScanning
                    ? scanDetail(scan)
                    : (folderCount == 0
                        ? "アルバムのツールバーの「フォルダ紐づけ」で紐づけます"
                        : "元のフォルダに追加・削除したメディアを取り込みます")
            ) {
                if scan.isScanning {
                    ProgressView(value: Double(scan.processedCount), total: Double(max(scan.totalCount, 1)))
                        .progressViewStyle(.linear)
                        .frame(width: 120)
                        .accessibilityLabel("リンクフォルダの更新の進み具合")
                } else {
                    Button("更新") { Task { await dataManager.rescanAllLinkedFolders() } }
                        .buttonStyle(.quiet)
                        .disabled(folderCount == 0)
                        .accessibilityLabel("リンクフォルダを更新")
                }
            }
        }
    }

    private var conflictSection: some View {
        section("フォルダ紐づけ候補") {
            ForEach(dataManager.linkedFolderConflicts) { conflict in
                ForEach(conflict.candidates) { candidate in
                    SettingsRow(title: candidate.folderPath, detail: "\(conflict.albumName) · \(candidate.matchCount)件一致") {
                        Button("選択") { dataManager.confirmLinkedFolderCandidate(candidate) }
                            .buttonStyle(.quiet)
                            .accessibilityLabel("\(conflict.albumName)にこのフォルダを紐づける")
                    }
                    .help(candidate.folderPath)
                }
            }
        }
    }

    private func scanDetail(_ scan: LinkedFolderScanStatus) -> String {
        let progress = scan.totalCount > 0 ? "\(min(scan.processedCount + 1, scan.totalCount)) / \(scan.totalCount)" : ""
        if let name = scan.currentFolderName { return "更新中… \(progress)　\(name)" }
        return "更新中… \(progress)"
    }

    // MARK: - 使用状況

    @ViewBuilder
    private var usagePage: some View {
        macSection
        accessSection
    }

    private var macSection: some View {
        section("Mac") {
            SettingsRow(title: "CPU", detail: "Mac全体の使用率") { value("\(Int(systemMonitor.cpuUsage))%") }
            SettingsRow(title: "メモリ", detail: "Mac全体の使用率") { value("\(Int(systemMonitor.memoryUsage))%") }
            SettingsRow(title: "CPUの推移") { cpuChart }
        }
    }

    private var accessSection: some View {
        let logs = filteredLogs
        return section("最近のアクセス") {
            SettingsRow(title: "絞り込み") {
                FlatSegmentedControl(
                    options: [0, 1, 2, 3],
                    title: { ["すべて", "動画本体", "サムネ", "その他"][$0] },
                    selection: $logFilter,
                    width: 280
                )
                .accessibilityLabel("アクセスの絞り込み")
            }
            if logs.isEmpty {
                SettingsRow(title: "まだアクセスがありません") { EmptyView() }
            } else {
                ForEach(logs.prefix(12)) { entry in
                    SettingsRow(
                        title: entry.path,
                        detail: "\(entry.date.formatted(.dateTime.hour().minute().second())) · \(entry.method) · \(entry.ip)"
                    ) {
                        Image(systemName: entry.authorized ? "checkmark.circle.fill" : "xmark.octagon.fill")
                            .foregroundStyle(entry.authorized ? .green : .red)
                            .accessibilityLabel(entry.authorized ? "許可" : "拒否")
                    }
                    .help(entry.path)
                }
            }
            SettingsRow(title: "すべてのアクセス") {
                Button("見る") { isShowingAccessLog = true }
                    .buttonStyle(.quiet)
                    .accessibilityLabel("すべてのアクセスを見る")
            }
        }
    }

    private var filteredLogs: [AccessLogEntry] {
        webServerManager.accessLogs.filter { entry in
            switch logFilter {
            case 1: return entry.path.hasPrefix("/video/")
            case 2: return entry.path.hasPrefix("/thumbnail/")
            case 3: return !entry.path.hasPrefix("/video/") && !entry.path.hasPrefix("/thumbnail/")
            default: return true
            }
        }
    }

    private var cpuChart: some View {
        Chart {
            ForEach(systemMonitor.cpuHistory) { point in
                LineMark(x: .value("Time", point.time), y: .value("CPU(%)", point.value))
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(NeomorphicTheme.accent)
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
                AreaMark(x: .value("Time", point.time), y: .value("CPU(%)", point.value))
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(
                        LinearGradient(
                            colors: [NeomorphicTheme.accent.opacity(0.3), NeomorphicTheme.accent.opacity(0)],
                            startPoint: .top, endPoint: .bottom
                        )
                    )
            }
        }
        .chartYScale(domain: 0...100)
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .frame(width: 240, height: 44)
        .accessibilityLabel("CPU使用率の推移")
    }

    // MARK: - 読み込み

    /// 1回の走査で本数・枚数を数える（画面は1秒ごとに再描画されるので、body の中では数えない）。
    private func refreshLibrarySummary() {
        var videoCount = 0
        var photoCount = 0
        for item in dataManager.videos where !item.isInTrash {
            if item.mediaType == .video { videoCount += 1 } else { photoCount += 1 }
        }
        let albumCount = [false, true].reduce(0) {
            $0 + SidebarViewModel.treeAlbums(from: dataManager.albums, isPhoto: $1).count
        }
        librarySummary = "動画 \(videoCount.formatted())本 · 画像 \(photoCount.formatted())枚 · アルバム \(albumCount.formatted())"
    }

    private func refreshDuplicateCheckCountsIfNeeded() {
        guard dataManager.isLibraryLoaded, !dataManager.isDuplicateCheckRunning else { return }
        dataManager.refreshDuplicateCheckAlbumCaches()
    }
}
