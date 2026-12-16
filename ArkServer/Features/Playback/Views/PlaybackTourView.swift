import AppKit
import AVKit
import Combine
import Foundation
import SwiftUI

// MARK: - 履歴を更新せずに区間を試す専用プレイヤー

struct PlaybackTourView: View {
  @State private var model: PlaybackTourViewModel
  @Environment(PlaybackCoordinator.self) private var coordinator
  private let session: PlaybackTourSession
  private let dataManager: LibraryViewModel

  init(session: PlaybackTourSession, dataManager: LibraryViewModel) {
    self.session = session
    self.dataManager = dataManager
    _model = State(initialValue: PlaybackTourViewModel(session: session, dataManager: dataManager))
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 16) {
        VStack(alignment: .leading, spacing: 5) {
          Text(model.channelName.map { "マイチャンネル · \($0)" } ?? session.title).font(.appTitle.bold())
          Text(model.currentEntry?.video.originalFilename ?? "")
            .font(.appBody).lineLimit(1).truncationMode(.middle)
        }
        Spacer()
        Text("\(model.index + 1) / \(session.entries.count)").monospacedDigit()
        Button("一覧に戻る", systemImage: "xmark") { coordinator.close() }
          .keyboardShortcut(.escape, modifiers: [])
      }
      .padding(20)

      ZStack {
        Color.black
        PlayerLayerContainerView(player: model.player)
        if model.isLoading {
          ProgressView("動画を読み込み中…").tint(.white)
        }
        if let error = model.errorMessage {
          VStack(spacing: 16) {
            Text("この項目を再生できません").font(.appTitle.bold())
            Text(error).multilineTextAlignment(.center)
            HStack {
              Button("再試行") { model.retry() }
              Button("次へ進む") { model.next() }
            }
          }
          .padding(24)
          .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 16))
        }
        if model.isFinished {
          VStack(spacing: 16) {
            Text("一巡しました").font(.appLargeTitle.bold())
            Text("\(session.entries.count)件の区間の巡回が終了しました．")
            HStack {
              Button("もう一度巡回") { model.restart() }
              Button("一覧に戻る") { coordinator.close() }
            }
          }
          .padding(24)
          .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 16))
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)

      VStack(spacing: 12) {
        ProgressView(value: model.progress)
        HStack(spacing: 16) {
          Button(model.isChannelMode ? "前のCH" : "前へ", systemImage: "backward.end") { model.previous() }
            .keyboardShortcut(model.isChannelMode ? .upArrow : .leftArrow, modifiers: [])
            .disabled(!model.isChannelMode && model.index == 0)
          Button(model.isPlaying ? "一時停止" : "再生", systemImage: model.isPlaying ? "pause.fill" : "play.fill") {
            model.togglePlayback()
          }
          .keyboardShortcut(.space, modifiers: [])
          .disabled(model.isLoading || model.isFinished || model.errorMessage != nil)
          Button(model.isChannelMode ? "次のCH" : "次へ", systemImage: "forward.end") { model.next() }
            .keyboardShortcut(model.isChannelMode ? .downArrow : .rightArrow, modifiers: [])
            .disabled(model.isFinished)
          Text("残り\(Int(ceil(model.sessionRemaining)))秒").monospacedDigit()
          Spacer()
          // ピルは Label を文字だけにするので，音量スライダーの隣のこれはアイコンだけのラベルにする。
          Button {
            model.isMuted.toggle()
          } label: {
            Image(systemName: model.isMuted ? "speaker.slash" : "speaker.wave.2")
          }
          .accessibilityLabel(model.isMuted ? "消音を解除" : "消音")
          Slider(value: Bindable(model).volume, in: 0...1)
            .frame(width: 90)
            .accessibilityLabel("音量")
          Button("このまま見る", systemImage: "play.rectangle") { continueWatching() }
            .buttonStyle(AppActionButtonStyle(isPrimary: true))
            .keyboardShortcut(.return, modifiers: [])
            .disabled(model.isLoading || model.errorMessage != nil || model.isFinished)
        }
        HStack {
          if let entry = model.currentEntry {
            StockMomentButton(video: entry.video, time: model.currentTime,
              duration: entry.video.duration, dataManager: dataManager)
              .disabled(model.isLoading || model.errorMessage != nil || model.isFinished)
          }
          Spacer()
          if session.kind == .timed {
            Text("予定：\(Int((session.requestedSeconds ?? 0) / 60))分 · 一時停止・読み込み・手動送りで終了時刻は変わります．")
              .font(.appCaption)
          }
        }
        Text("試聴中は視聴位置・履歴を変更しません．「このまま見る」で通常再生へ切り替わります．")
          .font(.appCaption).foregroundStyle(.white.opacity(0.75))
      }
      .padding(20)
    }
    .foregroundStyle(.white)
    .background(Color.black)
    .tint(NeomorphicTheme.accent)
    .buttonStyle(AppActionButtonStyle())
    .preferredColorScheme(.dark)
    .onAppear {
      coordinator.setPlaybackActive(false)
      model.start()
    }
    .onChange(of: model.isPlaying) { _, playing in coordinator.setPlaybackActive(playing) }
    .onChange(of: model.isFinished) { _, finished in
      if finished { coordinator.setPlaybackActive(false) }
    }
    .onDisappear { model.cleanup() }
  }

  private func continueWatching() {
    guard let entry = model.currentEntry else { return }
    let time = model.currentTime
    model.cleanup()
    var seen = Set<UUID>()
    let source = model.isChannelMode ? session.channels[model.index].videos : session.entries.map(\.video)
    let videos = source.filter { seen.insert($0.id).inserted }
    coordinator.playSingle(playlist: videos, current: entry.video, startAt: time)
  }
}
