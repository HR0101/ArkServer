// ArkServer/Features/MusicVideo/Views/LiveGrooveDeckView.swift

import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

/// Live Groove Deck の画面 (#148)。選んだ曲に合わせて，素材動画を小節ごとにその場でつないで映す。
///
/// 書き出しは待たない。曲を親時計に，2 台のデッキを小節頭で入れ替えて映す。
struct LiveGrooveDeckView: View {
    @Bindable var viewModel: LiveGrooveDeckViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var saveErrorMessage: String?

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Color.black
                ForEach(viewModel.deckPlayers.indices, id: \.self) { index in
                    PlayerLayerContainerView(player: viewModel.deckPlayers[index])
                        .opacity(viewModel.visibleDeck == index ? 1 : 0)
                }
                if viewModel.hasReachedEnd {
                    Text("曲の終わりまで再生しました")
                        .font(.appCaption)
                        .foregroundStyle(.white.opacity(0.8))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(.black.opacity(0.6)))
                }
            }
            .overlay(alignment: .topLeading) { nowPlayingBadge }
            controls
        }
        .frame(minWidth: 960, minHeight: 620)
        .onAppear { viewModel.start() }
        .onDisappear { viewModel.cleanup() }
        .appAlert(
            "EDL を保存できませんでした",
            isPresented: Binding(
                get: { saveErrorMessage != nil },
                set: { if !$0 { saveErrorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { saveErrorMessage = nil }
        } message: {
            Text(saveErrorMessage ?? "")
        }
    }

    private var nowPlayingBadge: some View {
        HStack(spacing: 8) {
            Image(systemName: "music.note")
            Text(viewModel.musicTitle)
                .lineLimit(1)
            Text(String(format: "%.0f BPM", viewModel.bpm))
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.7))
            if !viewModel.currentClipTitle.isEmpty {
                Divider().frame(height: 12)
                Image(systemName: "film")
                Text(viewModel.currentClipTitle)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 280, alignment: .leading)
            }
            if viewModel.loopRange != nil {
                Label("4小節ループ中", systemImage: "repeat")
                    .foregroundStyle(.yellow)
            }
        }
        .font(.appCaption)
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Capsule().fill(.black.opacity(0.5)))
        .padding(14)
        .allowsHitTesting(false)
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button {
                viewModel.togglePlayPause()
            } label: {
                Image(systemName: viewModel.isPlaying ? "pause.fill" : "play.fill")
                    .frame(width: 20)
            }
            .buttonStyle(AppActionButtonStyle(isPrimary: true))
            .keyboardShortcut(.space, modifiers: [])
            .help("再生／一時停止（スペース）")

            Text("\(formatTime(viewModel.musicTime)) / \(formatTime(viewModel.musicDuration))")
                .font(.appCaption.monospacedDigit())
                .foregroundStyle(.secondary)

            Divider().frame(height: 22)

            Button("Drop へ") { viewModel.jumpToDrop() }
                .buttonStyle(AppActionButtonStyle())
                .disabled(!viewModel.hasDrop)
                .keyboardShortcut("d", modifiers: [])
                .help(viewModel.hasDrop
                    ? "曲の次の盛り上がりの頭へ飛び，そこから映し直します（D）"
                    : "この曲では盛り上がりの切れ目を見つけられませんでした")

            Button {
                viewModel.toggleFourBarLoop()
            } label: {
                Label(viewModel.loopRange == nil ? "4小節ループ" : "ループを解く", systemImage: "repeat")
            }
            .buttonStyle(AppActionButtonStyle(isPrimary: viewModel.loopRange != nil))
            .keyboardShortcut("l", modifiers: [])
            .help("いまの小節の頭から4小節を繰り返します．映像は繰り返すたびに別の素材でつなぎます（L）")

            Toggle(isOn: $viewModel.isHighEnergyShuffle) {
                Text("高エネルギーシャッフル").font(.appCaption.weight(.semibold))
            }
            .toggleStyle(AppToggleStyle())
            .controlSize(.mini)
            .help("1小節ごとに素材を入れ替えます")

            AppChoicePicker("1区間", selection: $viewModel.barsPerSegment) {
                ForEach(LiveGrooveDeckEngine.supportedBarsPerSegment, id: \.self) { bars in
                    Text("\(bars)小節").tag(bars)
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
            .disabled(viewModel.isHighEnergyShuffle)
            .help("何小節ごとに素材を入れ替えるか")

            Spacer()

            Text("素材 \(viewModel.sourceCount)本")
                .font(.appCaption)
                .foregroundStyle(.secondary)

            Button("EDL を保存…") { saveEDL() }
                .buttonStyle(AppActionButtonStyle())
                .disabled(viewModel.recordedEventCount == 0 && viewModel.musicTime < 1)
                .help("ここまでに映したつなぎを CMX 3600 形式の EDL として保存します")

            Button("閉じる") { dismiss() }
                .buttonStyle(AppActionButtonStyle())
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(NeomorphicTheme.canvas)
    }

    private func saveEDL() {
        let text = viewModel.exportEDL()
        let panel = NSSavePanel()
        panel.nameFieldStringValue = viewModel.suggestedEDLFileName
        panel.allowedContentTypes = [UTType(filenameExtension: "edl") ?? .plainText]
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            saveErrorMessage = error.localizedDescription
        }
    }

    private func formatTime(_ time: Double) -> String {
        let seconds = max(0, Int(time.isFinite ? time : 0))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
