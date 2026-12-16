import AppKit
import SwiftUI

/// バックアップ世代一覧の確認、現在との差分比較、復元前退避付き復元を順番に進める対話型ウィザード。
struct BackupRestoreWizardView: View {
    let dataManager: LibraryViewModel
    @Environment(\.dismiss) private var dismiss

    enum Step {
        case select
        case confirm(LibraryBackupCandidate)
        case completed(LibraryRestoreOutcome)
    }

    @State private var step: Step = .select
    @State private var candidates: [LibraryBackupCandidate] = []
    @State private var selectedID: String?
    @State private var currentDiff: LibraryBackupDiff?
    @State private var errorMessage: String?
    @State private var isRestoring = false

    private var selectedCandidate: LibraryBackupCandidate? {
        candidates.first { $0.id == selectedID }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            header
            Divider()

            switch step {
            case .select:
                selectStep
            case .confirm(let candidate):
                confirmStep(candidate)
            case .completed(let outcome):
                completedStep(outcome)
            }

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                    .font(.appCaption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()
            footer
        }
        .padding(24)
        .frame(width: 600, height: 500)
        .onAppear {
            reloadCandidates()
        }
    }

    // MARK: - ヘッダ・フッタ

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(stepTitle)
                .font(.appTitle)
            Text(stepSubtitle)
                .font(.appCaption)
                .foregroundStyle(.secondary)
        }
    }

    private var stepTitle: String {
        switch step {
        case .select: return "バックアップから復元"
        case .confirm: return "復元内容と差分の確認"
        case .completed: return "バックアップの復元が完了しました"
        }
    }

    private var stepSubtitle: String {
        switch step {
        case .select:
            return "ステップ 1 / 3 — 整合性チェック済みのバックアップ世代を選んでください"
        case .confirm:
            return "ステップ 2 / 3 — 現在のライブラリとの差分とロールバック用退避を確認してください"
        case .completed:
            return "ステップ 3 / 3 — ライブラリを復元しました（退避ファイルから元の状態へ戻すことも可能です）"
        }
    }

    @ViewBuilder
    private var footer: some View {
        HStack {
            switch step {
            case .select:
                Button("再読み込み") { reloadCandidates() }
                Spacer()
                Button("閉じる") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("次へ（差分を確認）") {
                    guard let candidate = selectedCandidate, candidate.status.isRestorable else { return }
                    currentDiff = LibraryBackupRestoreService.diff(
                        currentVideos: dataManager.videos,
                        currentAlbums: dataManager.albums,
                        candidateURL: candidate.url
                    )
                    errorMessage = nil
                    step = .confirm(candidate)
                }
                .buttonStyle(AppActionButtonStyle(isPrimary: true))
                .disabled(!(selectedCandidate?.status.isRestorable ?? false))

            case .confirm(let candidate):
                Button("戻る") {
                    errorMessage = nil
                    step = .select
                }
                .disabled(isRestoring)
                Spacer()
                Button("キャンセル") { dismiss() }
                    .disabled(isRestoring)
                Button("現在の状態を退避して復元") {
                    performRestore(candidate)
                }
                .buttonStyle(AppActionButtonStyle(isPrimary: true))
                .disabled(isRestoring)

            case .completed:
                Button("保存先フォルダを開く") {
                    NSWorkspace.shared.open(dataManager.appRootURL)
                }
                Spacer()
                Button("完了") { dismiss() }
                    .buttonStyle(AppActionButtonStyle(isPrimary: true))
                    .keyboardShortcut(.defaultAction)
            }
        }
        // 主役のピルの隣に標準のボタンが混ざらないよう，残りは通常のピルにする。
        .buttonStyle(AppActionButtonStyle())
    }

    // MARK: - 各ステップ本文

    private var selectStep: some View {
        Group {
            if candidates.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "externaldrive.badge.questionmark")
                        .font(.system(size: 36))
                        .foregroundStyle(.secondary)
                    Text("復元できるバックアップファイルが見つかりませんでした")
                        .font(.appBodyStrong)
                    Text("正常にライブラリを読み込むと，\(dataManager.appRootURL.lastPathComponent)/library.backup.json に最大 3 世代まで自動保存されます。")
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(candidates) { candidate in
                            candidateRow(candidate)
                        }
                    }
                }
            }
        }
    }

    private func candidateRow(_ candidate: LibraryBackupCandidate) -> some View {
        let isSelected = selectedID == candidate.id
        return Button {
            guard candidate.status.isRestorable else { return }
            selectedID = candidate.id
            errorMessage = nil
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(candidate.status.isRestorable ? (isSelected ? Color.accentColor : Color.secondary) : Color.secondary.opacity(0.4))
                    .font(.system(size: 16))
                    .padding(.top, 2)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(candidate.displayLabel)
                            .font(.appBodyStrong)
                        Spacer()
                        integrityBadge(candidate.status)
                    }
                    Text(candidate.fileName)
                        .font(.appCaption.monospaced())
                        .foregroundStyle(.secondary)
                    HStack(spacing: 14) {
                        if let date = candidate.modifiedAt {
                            Text("更新: \(date.formatted(date: .abbreviated, time: .shortened))")
                        }
                        Text(ByteCountFormatter.string(fromByteCount: candidate.fileSizeBytes, countStyle: .file))
                        if case .valid(let summary) = candidate.status {
                            Text("動画 \(summary.videoCount) / 写真 \(summary.photoCount) / アルバム \(summary.albumCount)")
                        }
                    }
                    .font(.appCaption)
                    .foregroundStyle(.secondary)

                    if case .unreadable(let reason) = candidate.status {
                        Text(reason)
                            .font(.appCaption)
                            .foregroundStyle(.red)
                    } else if case .newerSchema(let ver) = candidate.status {
                        Text("スキーマ v\(ver)（このビルドの上限 v\(LibraryViewModel.librarySchemaVersion) を超過）")
                            .font(.appCaption)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.10) : Color.primary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(!candidate.status.isRestorable)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder
    private func integrityBadge(_ status: LibraryBackupCandidate.IntegrityStatus) -> some View {
        switch status {
        case .valid:
            Label("整合性 OK", systemImage: "checkmark.shield")
                .font(.appMicro.weight(.semibold))
                .foregroundStyle(.green)
        case .newerSchema(let version):
            Label("非対応版 v\(version)", systemImage: "exclamationmark.shield")
                .font(.appMicro.weight(.semibold))
                .foregroundStyle(.orange)
        case .unreadable:
            Label("読込不可", systemImage: "xmark.shield")
                .font(.appMicro.weight(.semibold))
                .foregroundStyle(.red)
        }
    }

    private func confirmStep(_ candidate: LibraryBackupCandidate) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("復元元")
                        .font(.appCaption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text("\(candidate.displayLabel)（\(candidate.fileName)）")
                        .font(.appBodyStrong)
                    if let date = candidate.modifiedAt {
                        Text("バックアップ日時: \(date.formatted(date: .long, time: .standard))")
                            .font(.appCaption)
                            .foregroundStyle(.secondary)
                    }
                }

                if let diff = currentDiff {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("現在との差分プレビュー")
                            .font(.appCaption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        diffRow(label: "動画数", current: diff.currentVideoCount, after: diff.backupVideoCount)
                        diffRow(label: "写真数", current: diff.currentPhotoCount, after: diff.backupPhotoCount)
                        diffRow(label: "アルバム数", current: diff.currentAlbumCount, after: diff.backupAlbumCount)
                        Divider()
                        HStack(spacing: 16) {
                            Label("復活する項目: \(diff.restoredMediaCount) 件", systemImage: "plus.circle")
                            Label("復元後に消える登録: \(diff.removedMediaCount) 件", systemImage: "minus.circle")
                        }
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
                }

                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "lock.shield")
                        .foregroundStyle(.blue)
                        .padding(.top, 2)
                    Text("復元を実行すると、現在の `library.json` は自動的に `library.pre-restore-*.json` として退避されます。実メディアファイル（Videos フォルダ等）自体は削除されません。")
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                }
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.blue.opacity(0.08)))
            }
        }
    }

    private func diffRow(label: String, current: Int, after: Int) -> some View {
        let delta = after - current
        let deltaText = delta == 0 ? "±0" : (delta > 0 ? "+\(delta)" : "\(delta)")
        return HStack {
            Text(label)
                .font(.appBody)
            Spacer()
            Text("\(current) → \(after)（\(deltaText)）")
                .font(.appBody.monospacedDigit())
                .foregroundStyle(delta == 0 ? Color.secondary : Color.primary)
        }
    }

    private func completedStep(_ outcome: LibraryRestoreOutcome) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            let summary = LibraryBackupRestoreService.summarize(outcome.container)
            Label("ライブラリデータを復元し、アプリ状態を更新しました。", systemImage: "checkmark.circle.fill")
                .font(.appBodyStrong)
                .foregroundStyle(.green)

            VStack(alignment: .leading, spacing: 6) {
                Text("復元後: 動画 \(summary.videoCount) 件 / 写真 \(summary.photoCount) 件 / アルバム \(summary.albumCount) 件")
                    .font(.appBody)
                if let safetyURL = outcome.safetyBackupURL {
                    Text("復元前の退避ファイル: \(safetyURL.lastPathComponent)")
                        .font(.appCaption.monospaced())
                        .foregroundStyle(.secondary)
                    Text("元の状態へ戻したい場合は、再度ウィザードを開いて上記の退避バックアップを選択してください。")
                        .font(.appCaption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.04)))
            Spacer()
        }
    }

    // MARK: - アクション

    private func reloadCandidates() {
        candidates = LibraryBackupRestoreService.discoverCandidates(in: dataManager.appRootURL)
        selectedID = candidates.first(where: { $0.status.isRestorable })?.id
        errorMessage = nil
    }

    private func performRestore(_ candidate: LibraryBackupCandidate) {
        isRestoring = true
        errorMessage = nil
        Task { @MainActor in
            do {
                let outcome = try await dataManager.restoreLibrary(from: candidate.url)
                isRestoring = false
                step = .completed(outcome)
            } catch {
                isRestoring = false
                errorMessage = error.localizedDescription
            }
        }
    }
}
