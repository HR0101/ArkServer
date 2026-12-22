import SwiftUI

// MARK: - スマートアルバムの作成・編集シート（#121）

/// サイドバーの「スマートアルバム」の＋，行の右クリック「編集…」，一覧画面の「条件を編集」から開く。
/// 保存した定義は `MediaMetadataStore.upsertSmartAlbum` で WebSyncStore に入り，他の端末とも共有される。
struct SmartAlbumEditorSheet: View {
    /// 編集するときは元の定義。新しく作るときは nil。
    let initialRule: SmartAlbumRule?
    /// タグの条件で候補に出す，ライブラリで使われているタグ。
    let knownTags: [String]
    let onSave: (SmartAlbumRule) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var matchMode: SmartAlbumMatchMode
    @State private var rows: [ConditionRow]

    /// ForEach で行を見分けるための入れ物（条件そのものは同じ値が並びうる）。
    private struct ConditionRow: Identifiable {
        let id = UUID()
        var condition: SmartAlbumCondition
    }

    init(initialRule: SmartAlbumRule?, knownTags: [String], onSave: @escaping (SmartAlbumRule) -> Void) {
        self.initialRule = initialRule
        self.knownTags = knownTags
        self.onSave = onSave
        let draft = initialRule.map(SmartAlbumDraft.init(rule:)) ?? SmartAlbumDraft()
        _name = State(initialValue: draft.name)
        _matchMode = State(initialValue: draft.matchMode)
        _rows = State(initialValue: draft.conditions.map { ConditionRow(condition: $0) })
    }

    private var draft: SmartAlbumDraft {
        var draft = SmartAlbumDraft()
        draft.name = name
        draft.matchMode = matchMode
        draft.conditions = rows.map(\.condition)
        return draft
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(
                icon: "sparkles.rectangle.stack",
                title: initialRule == nil ? "新規スマートアルバム" : "スマートアルバムを編集",
                subtitle: "条件に合う項目が自動で並びます"
            )

            TextField("名前", text: $name)
                .textFieldStyle(.roundedBorder)

            HStack(spacing: 10) {
                Text("条件の組み合わせ")
                    .font(.appCaptionStrong)
                    .foregroundStyle(NeomorphicTheme.muted)
                FlatSegmentedControl(
                    options: SmartAlbumMatchMode.allCases,
                    title: { $0.displayName },
                    selection: $matchMode,
                    width: 280
                )
                .accessibilityLabel("条件の組み合わせ")
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach($rows) { $row in
                        conditionRow($row)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: 120, maxHeight: 280)

            Button {
                rows.append(ConditionRow(condition: .tagContains("")))
            } label: {
                Label("条件を追加", systemImage: "plus")
            }
            .buttonStyle(AppActionButtonStyle())

            HStack {
                if let message = draft.validationMessage {
                    Text(message)
                        .font(.appCaption)
                        .foregroundStyle(NeomorphicTheme.muted)
                }
                Spacer()
                Button("キャンセル") { dismiss() }
                    .buttonStyle(AppActionButtonStyle())
                    .keyboardShortcut(.cancelAction)
                Button(initialRule == nil ? "作成" : "保存") {
                    onSave(draft.makeRule(id: initialRule?.id ?? UUID()))
                    dismiss()
                }
                .buttonStyle(AppActionButtonStyle(isPrimary: true))
                .keyboardShortcut(.defaultAction)
                .disabled(draft.validationMessage != nil)
            }
        }
        .padding(24)
        .frame(width: 560)
        .appSheet()
    }

    // MARK: - 条件の行

    private func conditionRow(_ row: Binding<ConditionRow>) -> some View {
        let id = row.wrappedValue.id
        return HStack(spacing: 10) {
            AppChoicePicker(
                "条件",
                selection: Binding(
                    get: { row.wrappedValue.condition.kind },
                    set: { newKind in
                        guard newKind != row.wrappedValue.condition.kind else { return }
                        row.wrappedValue.condition = newKind.defaultCondition
                    }
                )
            ) {
                ForEach(SmartAlbumConditionKind.allCases) { kind in
                    Text(kind.displayName).tag(kind)
                }
            }
            .frame(width: 150, alignment: .leading)

            valueEditor(row)
                .frame(maxWidth: .infinity, alignment: .leading)

            Button {
                rows.removeAll { $0.id == id }
            } label: {
                Image(systemName: "minus.circle")
                    .foregroundStyle(NeomorphicTheme.muted)
            }
            .buttonStyle(.plain)
            .help("この条件を外す")
            .accessibilityLabel("この条件を外す")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
    }

    @ViewBuilder
    private func valueEditor(_ row: Binding<ConditionRow>) -> some View {
        switch row.wrappedValue.condition {
        case .tagContains(let text):
            HStack(spacing: 6) {
                TextField("タグ名（一部でも可）", text: Binding(
                    get: { text },
                    set: { row.wrappedValue.condition = .tagContains($0) }
                ))
                .textFieldStyle(.roundedBorder)
                if !knownTags.isEmpty {
                    AppChoiceMenu("使っているタグ") {
                        ForEach(knownTags, id: \.self) { tag in
                            Button(tag) { row.wrappedValue.condition = .tagContains(tag) }
                        }
                    }
                }
            }
        case .minRating(let stars):
            HStack(spacing: 8) {
                StarRatingControl(rating: Binding(
                    get: { stars },
                    set: { row.wrappedValue.condition = .minRating(max(1, $0)) }
                ))
                Text("以上")
                    .font(.appCaption)
                    .foregroundStyle(NeomorphicTheme.muted)
            }
        case .maxRating(let stars):
            HStack(spacing: 8) {
                StarRatingControl(rating: Binding(
                    get: { stars },
                    set: { row.wrappedValue.condition = .maxRating($0) }
                ))
                Text(stars == 0 ? "評価なしだけ" : "以下")
                    .font(.appCaption)
                    .foregroundStyle(NeomorphicTheme.muted)
            }
        case .minDurationSeconds(let seconds):
            durationStepper(seconds: seconds, suffix: "以上") {
                row.wrappedValue.condition = .minDurationSeconds($0)
            }
        case .maxDurationSeconds(let seconds):
            durationStepper(seconds: seconds, suffix: "以下") {
                row.wrappedValue.condition = .maxDurationSeconds($0)
            }
        case .isFavorite(let on):
            FlatSegmentedControl(
                options: [true, false],
                title: { $0 ? "お気に入り" : "お気に入り以外" },
                selection: Binding(get: { on }, set: { row.wrappedValue.condition = .isFavorite($0) }),
                width: 220
            )
        case .mediaType(let type):
            FlatSegmentedControl(
                options: [MediaType.video, MediaType.photo],
                title: { $0 == .video ? "動画" : "画像" },
                selection: Binding(get: { type }, set: { row.wrappedValue.condition = .mediaType($0) }),
                width: 160
            )
        case .filenameContains(let text):
            TextField("ファイル名に含む文字", text: Binding(
                get: { text },
                set: { row.wrappedValue.condition = .filenameContains($0) }
            ))
            .textFieldStyle(.roundedBorder)
        }
    }

    /// 長さは 30 秒きざみで選ぶ（ショートの「60秒以下」も作れるように，分より細かくする）。
    private func durationStepper(seconds: Double, suffix: String, set: @escaping (Double) -> Void) -> some View {
        let step = 30
        let value = Binding<Int>(
            get: { Int(seconds.rounded()) },
            set: { set(Double($0)) }
        )
        return AppNumberStepper(value: value, in: 0...(24 * 60 * 60), step: step) {
            Text("\(SmartAlbumCondition.minutesText(seconds))\(suffix)")
                .font(.appBody)
                .monospacedDigit()
        }
    }
}
