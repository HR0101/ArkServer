import SwiftUI

struct MediaShortcutSettingsSection: View {
    @AppStorage(MediaShortcutSettings.versionKey) private var settingsVersion = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            category("一覧", actions: MediaShortcutAction.libraryActions)
            category("動画", actions: MediaShortcutAction.videoActions)
            HoldBoostSettingsSection()
            ClimaxRecapSettingsSection()
            category("差分切り替え再生", actions: MediaShortcutAction.variantActions)
            category("画像", actions: MediaShortcutAction.photoActions)

            if hasDuplicateAssignments {
                Label("同じキーが複数の操作に割り当てられています．画面ごとの先に判定された操作が優先されます．", systemImage: "exclamationmark.triangle")
                    .font(.appCaption)
                    .foregroundStyle(NeomorphicTheme.caution)
            }

            SettingsGroup {
                SettingsRow(title: "既定値に戻す", detail: "すべてのショートカットキーを初期の割り当てに戻します．") {
                    Button("戻す") {
                        MediaShortcutSettings.resetDefaults()
                    }
                    .buttonStyle(.quiet)
                }
            }
        }
    }

    private func category(_ title: String, actions: [MediaShortcutAction]) -> some View {
        SettingsSection(title: title) {
            SettingsGroup {
                ForEach(actions) { action in
                    MediaShortcutAssignmentRow(action: action)
                }
            }
        }
    }

    private var hasDuplicateAssignments: Bool {
        _ = settingsVersion
        let libraryDuplicates = hasDuplicateKeys(in: MediaShortcutAction.libraryActions)
        // 差分切り替え再生は動画のキーもそのまま使うので、まとめて重複を見る。
        let videoDuplicates = hasDuplicateKeys(in: MediaShortcutAction.videoActions + MediaShortcutAction.variantActions)
        let photoDuplicates = hasDuplicateKeys(in: MediaShortcutAction.photoActions)
        return libraryDuplicates || videoDuplicates || photoDuplicates
    }

    private func hasDuplicateKeys(in actions: [MediaShortcutAction]) -> Bool {
        let rawValues = actions.flatMap { MediaShortcutSettings.keys(for: $0).map(\.rawValue) }
        return Set(rawValues).count != rawValues.count
    }
}

/// 通常再生でスペースキーを長押ししている間だけ速く再生する機能の設定．
private struct HoldBoostSettingsSection: View {
    @AppStorage(HoldBoostSettings.Keys.isEnabled)
    private var isEnabled = HoldBoostSettings.defaultIsEnabled
    @AppStorage(HoldBoostSettings.Keys.thresholdMilliseconds)
    private var storedThreshold = HoldBoostSettings.defaultThresholdMilliseconds

    var body: some View {
        SettingsSection(
            title: "スペースキー長押しで速く再生",
            footer: "通常再生の画面で，スペースキーを押している間だけ音の高さを保ったまま\(HoldBoostSettings.rateText(HoldBoostSettings.boostRate))倍速で再生します．選んでいる再生速度（1倍，1.5倍など）に関わらず\(HoldBoostSettings.rateText(HoldBoostSettings.boostRate))倍速になり，離すと元の速度に戻ります．短く押したときは従来どおり再生/一時停止を切り替えます．"
        ) {
            SettingsGroup {
                SettingsRow(
                    title: "長押しで速く再生",
                    detail: "オフにすると，スペースキーは押した瞬間に再生/一時停止を切り替えます．"
                ) {
                    SettingsSwitch(title: "長押しで速く再生", isOn: $isEnabled)
                }
                SettingsRow(title: "長押しと判定するまでの時間", detail: "短くするとタップを長押しと取り違えやすくなります．") {
                    AppChoicePicker("長押しと判定するまでの時間", selection: thresholdBinding) {
                        ForEach(HoldBoostSettings.thresholdOptions, id: \.self) { milliseconds in
                            Text("\(milliseconds) ms").tag(milliseconds)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                .disabled(!isEnabled)
            }
        }
    }

    /// 範囲外の値が保存されていても，選択肢のどれかに当たるよう丸めて見せる．
    private var thresholdBinding: Binding<Int> {
        Binding(
            get: { HoldBoostSettings.clampedThreshold(storedThreshold) },
            set: { storedThreshold = HoldBoostSettings.clampedThreshold($0) }
        )
    }
}

private struct MediaShortcutAssignmentRow: View {
    let action: MediaShortcutAction
    @AppStorage(MediaShortcutSettings.versionKey) private var settingsVersion = 0
    @FocusState private var isCaptureFocused: Bool
    @State private var isCapturing = false

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            // セクション名（一覧・動画・画像…）と重なる「一覧: 」のような接頭辞は省く。
            Text(action.settingsTitle.components(separatedBy: ": ").last ?? action.settingsTitle)
                .font(.appBody.weight(.medium))
                .foregroundStyle(NeomorphicTheme.ink)
            Spacer(minLength: 12)
            FlowLayout(spacing: 6) {
                ForEach(keys) { key in
                    HStack(spacing: 4) {
                        Text(key.displayName)
                            .font(.appMonoCaption.weight(.medium))
                        Button {
                            MediaShortcutSettings.removeKey(key, for: action)
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .imageScale(.small)
                        }
                        .buttonStyle(.plain)
                        .disabled(keys.count <= 1)
                        .help(keys.count <= 1 ? "少なくとも1つのキーが必要です" : "このキーを削除")
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(NeomorphicTheme.control, in: Capsule())
                }
            }
            Button {
                isCapturing = true
                DispatchQueue.main.async {
                    isCaptureFocused = true
                }
            } label: {
                Label(isCapturing ? "キーを押してください" : "キーを追加", systemImage: isCapturing ? "keyboard" : "plus.circle")
            }
            .buttonStyle(.quiet)
            .help(isCapturing ? "登録したいキーを押してください．Escでキャンセルします．" : "キーを押して追加")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .frame(minHeight: 48)
        .focusable()
        .focused($isCaptureFocused)
        .background(
            Rectangle()
                .fill(isCapturing ? NeomorphicTheme.accent.opacity(0.12) : Color.clear)
        )
        .onKeyPress(phases: .down, action: captureKeyPress)
        .onChange(of: settingsVersion) { _, _ in
            // UserDefaults の配列変更を設定行へ伝播させるための依存関係です。
        }
    }

    private var keys: [MediaShortcutKey] {
        _ = settingsVersion
        return MediaShortcutSettings.keys(for: action)
    }

    private func captureKeyPress(_ press: KeyPress) -> KeyPress.Result {
        guard isCapturing else { return .ignored }

        if press.key == .escape {
            isCapturing = false
            isCaptureFocused = false
            return .handled
        }

        guard let key = MediaShortcutKey.captured(from: press) else {
            return .handled
        }

        MediaShortcutSettings.addKey(key, for: action)
        isCapturing = false
        isCaptureFocused = false
        return .handled
    }
}

private struct FlowLayout<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: Content

    var body: some View {
        if #available(macOS 13.0, *) {
            Grid(horizontalSpacing: spacing, verticalSpacing: spacing) {
                GridRow {
                    content
                }
            }
        }
    }
}
