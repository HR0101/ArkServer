// ArkServer/Features/Playback/MultiView/TileAudioRenderState.swift

import Foundation

/// 2 次の IIR フィルタ（biquad）の係数。`a0` で割った後の値を持つ。
nonisolated struct BiquadCoefficients: Equatable, Sendable {
    var b0: Float
    var b1: Float
    var b2: Float
    var a1: Float
    var a2: Float

    static let identity = BiquadCoefficients(b0: 1, b1: 0, b2: 0, a1: 0, a2: 0)

    /// ピーキング EQ（RBJ の式）。`centerFrequency` のまわりだけを `linearGain` 倍にし，離れた帯域はそのまま通す。
    static func peaking(linearGain: Float, centerFrequency: Double, q: Double, sampleRate: Double) -> BiquadCoefficients {
        guard sampleRate > 0, linearGain > 0, q > 0 else { return .identity }
        let frequency = min(max(centerFrequency, 1), sampleRate * 0.45)
        let a = Double(linearGain).squareRoot()
        let w0 = 2 * Double.pi * frequency / sampleRate
        let alpha = sin(w0) / (2 * q)
        let cosW0 = cos(w0)
        let a0 = 1 + alpha / a
        return BiquadCoefficients(
            b0: Float((1 + alpha * a) / a0),
            b1: Float(-2 * cosW0 / a0),
            b2: Float((1 - alpha * a) / a0),
            a1: Float(-2 * cosW0 / a0),
            a2: Float((1 - alpha / a) / a0)
        )
    }

    /// `frequency` での振幅の倍率。
    func magnitude(atFrequency frequency: Double, sampleRate: Double) -> Double {
        let w = 2 * Double.pi * frequency / sampleRate
        let cos1 = cos(w), sin1 = sin(w), cos2 = cos(2 * w), sin2 = sin(2 * w)
        let numeratorReal = Double(b0) + Double(b1) * cos1 + Double(b2) * cos2
        let numeratorImag = -(Double(b1) * sin1 + Double(b2) * sin2)
        let denominatorReal = 1 + Double(a1) * cos1 + Double(a2) * cos2
        let denominatorImag = -(Double(a1) * sin1 + Double(a2) * sin2)
        let numerator = (numeratorReal * numeratorReal + numeratorImag * numeratorImag).squareRoot()
        let denominator = (denominatorReal * denominatorReal + denominatorImag * denominatorImag).squareRoot()
        return denominator > 0 ? numerator / denominator : 0
    }
}

/// 同時再生の 1 タイルぶんの，音声スレッドだけが触る処理の状態（#150）。
///
/// 処理タップ（`MultiPlayerAudio`）が使う。フィルタの記憶と，前回のバッファで掛けたゲインを覚えておき，
/// ゲインを変えたときに 1 バッファかけて滑らかに移す（いきなり変えるとプツッと鳴る）。
/// 同じタップの処理は同じ音声スレッドから順に呼ばれるので，ロックは取らない。
nonisolated final class TileAudioRenderState: @unchecked Sendable {
    /// 声の帯域の中心と幅。人の声の明瞭さを決める 0.6〜3.5kHz あたりを下げる。
    static let vocalCenterFrequency = 1_500.0
    static let vocalBandQ = 0.6
    /// 1 バッファで目標の倍率へ近づける割合。
    static let vocalGainSmoothing: Float = 0.4

    private(set) var sampleRate: Double = 44_100
    private(set) var appliedVocalGain: Float = 1
    private var coefficients = BiquadCoefficients.identity
    private var x1: Float = 0
    private var x2: Float = 0
    private var y1: Float = 0
    private var y2: Float = 0
    private var hasAppliedGains = false
    private var appliedLeft: Float = 1
    private var appliedRight: Float = 1

    func prepare(sampleRate: Double) {
        if sampleRate > 0 { self.sampleRate = sampleRate }
        resetFilterMemory()
        appliedVocalGain = 1
        coefficients = .identity
        hasAppliedGains = false
    }

    /// 今回のバッファの始まりで掛けるゲイン（前回の終わりのゲイン）を返し，終わりのゲインを `target` として覚える。
    func gainRampStart(to target: (left: Float, right: Float)) -> (left: Float, right: Float) {
        let start = hasAppliedGains ? (left: appliedLeft, right: appliedRight) : target
        appliedLeft = target.left
        appliedRight = target.right
        hasAppliedGains = true
        return start
    }

    /// 中央（左右に共通する成分）の声の帯域だけを `targetGain` 倍へ近づける。左右に分かれた成分（広がりのある BGM など）はそのまま。
    ///
    /// 左右が別バッファなら `stride` は 1，左右が交互に並ぶなら `right` に `left + 1` を渡して `stride` は 2。
    /// モノラルなら `right` は nil。
    func attenuateVocals(
        left: UnsafeMutablePointer<Float>,
        right: UnsafeMutablePointer<Float>?,
        stride: Int,
        frameCount: Int,
        targetGain: Float
    ) {
        let target = min(max(targetGain, 0.05), 1)
        if appliedVocalGain >= 0.999 && target >= 0.999 {
            // 下げていないときは何もしない。次に下げ始めたとき古い記憶で音が跳ねないよう，記憶を消しておく。
            appliedVocalGain = 1
            resetFilterMemory()
            return
        }
        appliedVocalGain += (target - appliedVocalGain) * Self.vocalGainSmoothing
        if abs(target - appliedVocalGain) < 0.002 { appliedVocalGain = target }
        coefficients = .peaking(
            linearGain: appliedVocalGain,
            centerFrequency: Self.vocalCenterFrequency,
            q: Self.vocalBandQ,
            sampleRate: sampleRate
        )

        let c = coefficients
        let step = max(stride, 1)
        for frame in 0..<max(frameCount, 0) {
            let position = frame * step
            let l = left[position]
            let r = right?[position] ?? l
            let mid = right == nil ? l : (l + r) * 0.5
            let y = c.b0 * mid + c.b1 * x1 + c.b2 * x2 - c.a1 * y1 - c.a2 * y2
            x2 = x1
            x1 = mid
            y2 = y1
            y1 = y
            let delta = y - mid
            left[position] = l + delta
            if let right { right[position] = r + delta }
        }
    }

    private func resetFilterMemory() {
        x1 = 0
        x2 = 0
        y1 = 0
        y2 = 0
    }
}
