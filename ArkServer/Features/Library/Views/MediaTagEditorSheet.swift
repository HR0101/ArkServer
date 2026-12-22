import SwiftUI

// MARK: - 星の数を選ぶ部品（#121）

/// ★を 5 つ並べ，押した数を選ぶ。いま選んでいる星をもう一度押すと 0（評価なし）に戻す。
struct StarRatingControl: View {
    @Binding var rating: Int
    var size: CGFloat = 16

    var body: some View {
        HStack(spacing: 2) {
            ForEach(1...5, id: \.self) { star in
                Button {
                    rating = rating == star ? 0 : star
                } label: {
                    Image(systemName: star <= rating ? "star.fill" : "star")
                        .font(.system(size: size))
                        .foregroundStyle(star <= rating ? Color.yellow : NeomorphicTheme.muted)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(rating == star ? "評価を外す" : "★\(star)")
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("星の数")
        .accessibilityValue(rating == 0 ? "評価なし" : "\(rating)")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: rating = min(5, rating + 1)
            case .decrement: rating = max(0, rating - 1)
            @unknown default: break
            }
        }
    }
}

// MARK: - タグと星の編集シート（#121）

/// グリッドの右クリックメニュー「タグと星を編集…」で開く。
/// 複数選択中なら選択全体が対象になり，足したタグ・外したタグ・選んだ星はすべての項目に効く。
/// 変更はその場で `MediaMetadataStore` へ書く（WebSyncStore 経由でブラウザ・iPhone とも共有される）。
struct MediaTagEditorSheet: View {
    let items: [VideoItem]
    let metadata: MediaMetadataStore
    let onClose: () -> Void

    @State private var newTag = ""
    @FocusState private var isTagFieldFocused: Bool

    private var itemIDs: [UUID] { items.map(\.id) }

    /// 対象のどれかに付いているタグ（名前順）。複数選択時は「一部の項目だけ」に付いたものも出す。
    private var currentTags: [String] {
        SmartAlbumEvaluator.normalizeTags(itemIDs.flatMap { metadata.tags(for: $0) })
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    /// 対象すべてに付いているか（付いていない項目があれば「一部」と表示する）。
    private func isOnAll(_ tag: String) -> Bool {
        itemIDs.allSatisfy { id in
            metadata.tags(for: id).contains { $0.localizedCaseInsensitiveCompare(tag) == .orderedSame }
        }
    }

    /// 入力欄の下に出す候補。ライブラリで使われているタグのうち，まだ全項目には付いていないもの。
    private var suggestions: [String] {
        let query = SmartAlbumEvaluator.normalizeTag(newTag)
        return metadata.allTags
            .filter { !isOnAll($0) }
            .filter { query == nil || $0.localizedStandardContains(query!) }
            .prefix(12)
            .map { $0 }
    }

    /// 対象の星の数。複数選択でばらばらなら 0 として表示する。
    private var sharedRating: Int {
        let ratings = Set(itemIDs.map { metadata.rating(for: $0) })
        return ratings.count == 1 ? ratings.first ?? 0 : 0
    }

    private var subtitle: String {
        if items.count == 1, let item = items.first { return item.originalFilename }
        return "\(items.count)項目に同じ変更をします"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            SheetHeader(icon: "tag", title: "タグと星", subtitle: subtitle)

            VStack(alignment: .leading, spacing: 8) {
                Text("星の数")
                    .font(.appCaptionStrong)
                    .foregroundStyle(NeomorphicTheme.muted)
                HStack(spacing: 10) {
                    StarRatingControl(
                        rating: Binding(
                            get: { sharedRating },
                            set: { metadata.setRating($0, for: itemIDs) }
                        ),
                        size: 20
                    )
                    if items.count > 1, Set(itemIDs.map { metadata.rating(for: $0) }).count > 1 {
                        Text("項目ごとに異なります")
                            .font(.appMicro)
                            .foregroundStyle(NeomorphicTheme.muted)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 8) {
                Text("タグ")
                    .font(.appCaptionStrong)
                    .foregroundStyle(NeomorphicTheme.muted)

                if currentTags.isEmpty {
                    Text("タグはまだありません")
                        .font(.appCaption)
                        .foregroundStyle(NeomorphicTheme.muted)
                } else {
                    TagChipList(tags: currentTags) { tag in
                        TagChip(
                            title: tag,
                            note: isOnAll(tag) ? nil : "一部",
                            onRemove: { metadata.removeTag(tag, from: itemIDs) }
                        )
                    }
                }

                HStack(spacing: 8) {
                    TextField("タグを入力して Enter", text: $newTag)
                        .textFieldStyle(.roundedBorder)
                        .focused($isTagFieldFocused)
                        .onSubmit(addTypedTag)
                    Button("追加", action: addTypedTag)
                        .buttonStyle(AppActionButtonStyle())
                        .disabled(SmartAlbumEvaluator.normalizeTag(newTag) == nil)
                }

                if !suggestions.isEmpty {
                    Text("使っているタグから選ぶ")
                        .font(.appMicro)
                        .foregroundStyle(NeomorphicTheme.muted)
                    TagChipList(tags: suggestions) { tag in
                        Button {
                            metadata.addTag(tag, to: itemIDs)
                        } label: {
                            TagChip(title: tag, systemImage: "plus")
                        }
                        .buttonStyle(.plain)
                        .help("「\(tag)」を付ける")
                    }
                }
            }

            HStack {
                Text("ブラウザや iPhone とも同期されます．")
                    .font(.appMicro)
                    .foregroundStyle(NeomorphicTheme.muted)
                Spacer()
                Button("完了", action: onClose)
                    .buttonStyle(AppActionButtonStyle(isPrimary: true))
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: 420)
        .appSheet()
        .onAppear { isTagFieldFocused = true }
    }

    private func addTypedTag() {
        guard SmartAlbumEvaluator.normalizeTag(newTag) != nil else { return }
        metadata.addTag(newTag, to: itemIDs)
        newTag = ""
    }
}

// MARK: - タグの表示部品

/// タグを横に並べ，幅が足りなければ折り返す。
struct TagChipList<Chip: View>: View {
    let tags: [String]
    @ViewBuilder let chip: (String) -> Chip

    var body: some View {
        TagFlowLayout(spacing: 6) {
            ForEach(tags, id: \.self) { tag in
                chip(tag)
            }
        }
    }
}

struct TagChip: View {
    let title: String
    var note: String? = nil
    var systemImage: String? = nil
    var onRemove: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(NeomorphicTheme.muted)
            }
            Text(title)
                .font(.appCaption)
                .lineLimit(1)
            if let note {
                Text(note)
                    .font(.appMicro)
                    .foregroundStyle(NeomorphicTheme.muted)
            }
            if let onRemove {
                Button(action: onRemove) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(NeomorphicTheme.muted)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("「\(title)」を外す")
                .accessibilityLabel("\(title)を外す")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(Capsule().fill(Color.primary.opacity(0.07)))
        .overlay(Capsule().strokeBorder(NeomorphicTheme.cardBorder, lineWidth: 0.5))
    }
}

/// 子を左から並べ，はみ出したら次の行へ送るだけのレイアウト。
struct TagFlowLayout: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(subviews: subviews, maxWidth: proposal.width ?? .infinity)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews: subviews, maxWidth: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(subviews: Subviews, maxWidth: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if needed > maxWidth, !current.indices.isEmpty {
                rows.append(current)
                current = Row()
            }
            current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}
