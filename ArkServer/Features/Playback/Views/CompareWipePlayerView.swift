import AppKit
import AVFoundation
import SwiftUI

// MARK: - 分割比較（#138）
// 2 本の動画を重ね，境界ハンドルの左に 1 本目，右に 2 本目を見せる。ハンドルを動かすと，
// 映像の見える割合と一緒に，ボーカル・伴奏の配合も変わる（配合は MultiVideoPlayerViewModel が決める）。

/// 境界ハンドル付きの比較表示。
struct CompareWipePlayerView: View {
  let leftPlayer: AVPlayer
  let rightPlayer: AVPlayer
  let leftTitle: String
  let rightTitle: String
  /// 左の動画が見えている割合（0〜1）。
  @Binding var leftFraction: Double

  /// キー操作・読み上げの調整 1 回で動かす幅。
  private let adjustmentStep = 0.05

  var body: some View {
    GeometryReader { geometry in
      let width = max(geometry.size.width, 1)
      let handleX = width * leftFraction
      ZStack(alignment: .topLeading) {
        CompareWipeLayerView(leftPlayer: leftPlayer, rightPlayer: rightPlayer, leftFraction: leftFraction)

        // どこを押してもその位置へ境界を動かせるようにする（細いハンドルだけを狙わなくてよい）。
        Color.clear
          .contentShape(Rectangle())
          .gesture(
            DragGesture(minimumDistance: 0)
              .onChanged { value in
                leftFraction = min(max(value.location.x / width, 0), 1)
              }
          )

        Rectangle()
          .fill(Color.white.opacity(0.9))
          .frame(width: 2)
          .frame(maxHeight: .infinity)
          .offset(x: handleX - 1)
          .allowsHitTesting(false)

        Image(systemName: "arrow.left.and.right")
          .font(.system(size: 13, weight: .bold))
          .foregroundStyle(.black)
          .frame(width: 34, height: 34)
          .background(Circle().fill(.white))
          .position(x: handleX, y: geometry.size.height / 2)
          .allowsHitTesting(false)

        HStack {
          titleBadge(number: 1, title: leftTitle)
          Spacer()
          titleBadge(number: 2, title: rightTitle)
        }
        .padding(10)
        .allowsHitTesting(false)
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel("比較の境界")
      .accessibilityValue("1本目 \(Int((leftFraction * 100).rounded()))パーセント")
      .accessibilityAdjustableAction { direction in
        switch direction {
        case .increment: leftFraction = min(leftFraction + adjustmentStep, 1)
        case .decrement: leftFraction = max(leftFraction - adjustmentStep, 0)
        @unknown default: break
        }
      }
    }
    .background(Color.black)
  }

  private func titleBadge(number: Int, title: String) -> some View {
    HStack(spacing: 5) {
      Text("\(number)")
        .font(.system(size: 12, weight: .bold).monospacedDigit())
      Text(title)
        .font(.appCaption)
        .lineLimit(1)
        .truncationMode(.middle)
    }
    .foregroundStyle(.white)
    .padding(.horizontal, 8)
    .padding(.vertical, 4)
    .background(Capsule().fill(.black.opacity(0.55)))
    .frame(maxWidth: 280)
  }
}

/// 2 つの映像レイヤーを重ね，上（左の動画）を境界の位置で切り抜く。
/// SwiftUI の切り抜きを映像面に掛けると再生中に描き直しが増えるので，レイヤーのマスクで行う。
private struct CompareWipeLayerView: NSViewRepresentable {
  let leftPlayer: AVPlayer
  let rightPlayer: AVPlayer
  let leftFraction: Double

  func makeNSView(context: Context) -> CompareWipeNSView {
    let view = CompareWipeNSView()
    view.update(leftPlayer: leftPlayer, rightPlayer: rightPlayer, leftFraction: leftFraction)
    return view
  }

  func updateNSView(_ nsView: CompareWipeNSView, context: Context) {
    nsView.update(leftPlayer: leftPlayer, rightPlayer: rightPlayer, leftFraction: leftFraction)
  }
}

private final class CompareWipeNSView: NSView {
  private let rightLayer = AVPlayerLayer()
  private let leftLayer = AVPlayerLayer()
  private let maskLayer = CALayer()
  private var leftFraction: CGFloat = 0.5

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.backgroundColor = NSColor.black.cgColor
    rightLayer.videoGravity = .resizeAspect
    leftLayer.videoGravity = .resizeAspect
    maskLayer.backgroundColor = NSColor.black.cgColor
    leftLayer.mask = maskLayer
    layer?.addSublayer(rightLayer)
    layer?.addSublayer(leftLayer)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func update(leftPlayer: AVPlayer, rightPlayer: AVPlayer, leftFraction: Double) {
    if leftLayer.player !== leftPlayer { leftLayer.player = leftPlayer }
    if rightLayer.player !== rightPlayer { rightLayer.player = rightPlayer }
    self.leftFraction = CGFloat(min(max(leftFraction, 0), 1))
    layoutLayers()
  }

  override func layout() {
    super.layout()
    layoutLayers()
  }

  private func layoutLayers() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    rightLayer.frame = bounds
    leftLayer.frame = bounds
    // マスクは leftLayer の座標で置く。左端から境界までだけを見せる。
    maskLayer.frame = CGRect(x: 0, y: 0, width: bounds.width * leftFraction, height: bounds.height)
    CATransaction.commit()
  }
}
