import Accelerate
import AVFoundation
import Foundation

/// GCC-PHAT（Generalized Cross-Correlation with Phase Transform）による2動画間の時間オフセット推定結果。
nonisolated struct AudioAlignmentEstimate: Equatable, Sendable {
  /// `target` が `reference` に対して持つ時間オフセット（秒）。
  /// 物理空間で同じ音が `reference` の t 秒、`target` の `t + offsetSeconds` 秒に現れる（`offsetSeconds > 0` なら target の方が後）。
  let offsetSeconds: Double
  /// 推定の信頼度（0〜1）。無音や相関ピークが埋もれている場合は 0 に近い。
  let confidence: Double
  /// 相関ピークのサイドローブ標準偏差に対する比（S/N 指標）。
  let peakToNoiseRatio: Double
}

/// 複数動画に対する一括アライメント結果。
nonisolated struct AudioMultiAlignmentResult: Equatable, Sendable {
  /// 各動画の先頭オフセット（秒）。最小値が 0 秒に正規化済み。
  let normalizedOffsets: [Double]
  /// 各動画の推定信頼度（動画0は基準のため 1.0）。
  let confidences: [Double]
  /// `SynchronizedPlayerGroup` へそのまま渡せるタイムラインマッピング。
  let timelineMappings: [VariantTimelineMapping]
  /// 全動画が同時に再生可能な共通再生尺（秒）。
  let commonDuration: Double?
}

/// 複数動画の音声波形から GCC-PHAT（Phase Transform 付き一般化相互相関）で開始オフセットを自動推定する（#134）。
nonisolated enum AudioGCCPHATAligner: Sendable {
  /// GCC-PHAT 解析に使う標準サンプリング周波数（Hz）。
  static let analysisSampleRate: Double = 16_000
  /// 1本あたり解析する最大音声長（秒）。
  static let defaultAnalysisWindowSeconds: Double = 45.0
  /// 許容する最大タイムラグ（秒）。
  static let defaultMaxLagSeconds: Double = 20.0

  /// 2本のモノラル PCM 波形間の時間オフセットを GCC-PHAT でサブサンプル精度推定する。
  static func estimateOffset(
    reference: [Float],
    target: [Float],
    sampleRate: Double,
    maxLagSeconds: Double = defaultMaxLagSeconds
  ) -> AudioAlignmentEstimate {
    guard !reference.isEmpty, !target.isEmpty, sampleRate > 0 else {
      return AudioAlignmentEstimate(offsetSeconds: 0, confidence: 0, peakToNoiseRatio: 0)
    }

    // 無音判定（どちらかの RMS が極小なら相関は無意味）。
    var refPower: Float = 0
    var tgtPower: Float = 0
    vDSP_svesq(reference, 1, &refPower, vDSP_Length(reference.count))
    vDSP_svesq(target, 1, &tgtPower, vDSP_Length(target.count))
    let refRMS = sqrt(refPower / Float(reference.count))
    let tgtRMS = sqrt(tgtPower / Float(target.count))
    guard refRMS > 1e-5, tgtRMS > 1e-5 else {
      return AudioAlignmentEstimate(offsetSeconds: 0, confidence: 0, peakToNoiseRatio: 0)
    }

    // 線形相関が循環折り返ししないよう reference.count + target.count 以上の最小2の冪にゼロパディングする。
    let requiredLength = reference.count + target.count
    var fftLength = 64
    while fftLength < requiredLength {
      fftLength <<= 1
    }
    let log2n = vDSP_Length(log2(Double(fftLength)))
    guard let fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2)) else {
      return AudioAlignmentEstimate(offsetSeconds: 0, confidence: 0, peakToNoiseRatio: 0)
    }
    defer { vDSP_destroy_fftsetup(fftSetup) }

    let halfN = fftLength / 2

    var refPadded = [Float](repeating: 0, count: fftLength)
    var tgtPadded = [Float](repeating: 0, count: fftLength)
    // 平均値（DC）を引いてからパディング。
    var refMean: Float = 0
    var tgtMean: Float = 0
    vDSP_meanv(reference, 1, &refMean, vDSP_Length(reference.count))
    vDSP_meanv(target, 1, &tgtMean, vDSP_Length(target.count))
    for i in reference.indices { refPadded[i] = reference[i] - refMean }
    for i in target.indices { tgtPadded[i] = target[i] - tgtMean }

    // Real -> SplitComplex へパックして順 FFT。
    var refReal = [Float](repeating: 0, count: halfN)
    var refImag = [Float](repeating: 0, count: halfN)
    var tgtReal = [Float](repeating: 0, count: halfN)
    var tgtImag = [Float](repeating: 0, count: halfN)

    forwardRealFFT(input: &refPadded, real: &refReal, imag: &refImag, log2n: log2n, setup: fftSetup)
    forwardRealFFT(input: &tgtPadded, real: &tgtReal, imag: &tgtImag, log2n: log2n, setup: fftSetup)

    // 相互パワースペクトル G(f) = Y(f) * conj(X(f)) / max(|Y(f) * conj(X(f))|, eps)
    // y[n] = x[n - d] のとき Y(f) * conj(X(f)) = |X(f)|^2 e^{-i 2π f d / N} となり、IFFT の +d にピークが立つ。
    var crossReal = [Float](repeating: 0, count: halfN)
    var crossImag = [Float](repeating: 0, count: halfN)
    let epsilon: Float = 1e-7

    // ビン 0 は DC（real[0]）と Nyquist（imag[0]）がパックされているため、音声帯域外として 0 化する。
    for k in 1..<halfN {
      let xr = refReal[k]
      let xi = refImag[k]
      let yr = tgtReal[k]
      let yi = tgtImag[k]
      // (yr + i*yi) * (xr - i*xi) = (yr*xr + yi*xi) + i*(yi*xr - yr*xi)
      let gr = yr * xr + yi * xi
      let gi = yi * xr - yr * xi
      let mag = max(hypot(gr, gi), epsilon)
      crossReal[k] = gr / mag
      crossImag[k] = gi / mag
    }

    // 逆 FFT で時間領域 GCC-PHAT 相関波形を復元。
    var correlation = inverseRealFFT(real: &crossReal, imag: &crossImag, fftLength: fftLength, log2n: log2n, setup: fftSetup)

    // 許容ラグ範囲 [-maxLagSamples, +maxLagSamples] の範囲からピークを探索する。
    let maxLagSamples = min(halfN - 1, max(1, Int((maxLagSeconds * sampleRate).rounded())))
    var bestLag = 0
    var bestVal: Float = -Float.greatestFiniteMagnitude
    var sumSquares = 0.0
    var lagCount = 0

    for lag in (-maxLagSamples)...maxLagSamples {
      let idx = lag >= 0 ? lag : fftLength + lag
      let val = correlation[idx]
      if val > bestVal {
        bestVal = val
        bestLag = lag
      }
      sumSquares += Double(val * val)
      lagCount += 1
    }

    guard lagCount > 2, bestVal > 0 else {
      return AudioAlignmentEstimate(offsetSeconds: 0, confidence: 0, peakToNoiseRatio: 0)
    }

    // サブサンプル放物線補間（±1 サンプルとの 2 次近似）。
    var refinedLag = Double(bestLag)
    if abs(bestLag) < maxLagSamples {
      let prevIdx = (bestLag - 1) >= 0 ? (bestLag - 1) : fftLength + (bestLag - 1)
      let curIdx = bestLag >= 0 ? bestLag : fftLength + bestLag
      let nextIdx = (bestLag + 1) >= 0 ? (bestLag + 1) : fftLength + (bestLag + 1)
      let y1 = Double(correlation[prevIdx])
      let y2 = Double(correlation[curIdx])
      let y3 = Double(correlation[nextIdx])
      let denom = 2.0 * (y1 - 2.0 * y2 + y3)
      if abs(denom) > 1e-12 {
        let delta = min(max((y1 - y3) / denom, -0.5), 0.5)
        refinedLag += delta
      }
    }

    // ピーク周辺（±8 サンプル）を除いたノイズ床からピーク対ノイズ比（PSR）を算出。
    let rmsBackground = sqrt(max(1e-12, (sumSquares - Double(bestVal * bestVal)) / Double(lagCount - 1)))
    let psr = Double(bestVal) / rmsBackground
    // PHAT の鋭いピークは通常 PSR >= 8〜40 程度になる。0〜1 に滑らかに写像する。
    let confidence = min(max((psr - 3.0) / 12.0, 0.0), 1.0)

    return AudioAlignmentEstimate(
      offsetSeconds: refinedLag / sampleRate,
      confidence: confidence,
      peakToNoiseRatio: psr
    )
  }

  /// 全トラックのオフセットのうち最小値を 0 秒に平行移動し、全トラックが 0 秒以上の開始位置になるよう正規化する。
  static func normalizeOffsets(_ rawOffsets: [Double]) -> [Double] {
    guard let minOffset = rawOffsets.min() else { return rawOffsets }
    return rawOffsets.map { max(0, $0 - minOffset) }
  }

  /// 正規化済み開始オフセットと各動画尺から、`SynchronizedPlayerGroup` 用の線形マッピングと共通再生尺を組み立てる。
  static func buildTimelineMappings(
    offsets: [Double],
    durations: [Double]
  ) -> (mappings: [VariantTimelineMapping], commonDuration: Double) {
    let remaining = zip(offsets, durations).map { offset, duration in
      max(0, duration - max(0, offset))
    }
    let commonDuration = remaining.filter { $0.isFinite && $0 > 0 }.min() ?? 0
    let anchorSpan = max(commonDuration, 1.0)
    let mappings = offsets.map { rawOffset -> VariantTimelineMapping in
      let offset = max(0, rawOffset)
      return VariantTimelineMapping(anchors: [
        VariantTimelineMapping.Anchor(logicalTime: 0, videoTime: offset),
        VariantTimelineMapping.Anchor(logicalTime: anchorSpan, videoTime: offset + anchorSpan)
      ])
    }
    return (mappings, commonDuration)
  }

  /// 複数動画ファイルの先頭区間から音声を抽出し、トラック 0 を基準に GCC-PHAT アライメントを一括算出する。
  static func alignFiles(
    urls: [URL],
    sampleRate: Double = analysisSampleRate,
    analysisWindowSeconds: Double = defaultAnalysisWindowSeconds,
    maxLagSeconds: Double = defaultMaxLagSeconds
  ) async -> AudioMultiAlignmentResult? {
    guard urls.count >= 2 else { return nil }

    // 各ファイルから PCM と総尺を並列取得する。
    let loaded: [(pcm: AudioPCMBuffer?, duration: Double)] = await withTaskGroup(
      of: (Int, AudioPCMBuffer?, Double).self
    ) { group in
      for (index, url) in urls.enumerated() {
        group.addTask {
          let asset = AVURLAsset(url: url)
          let cmDuration = (try? await asset.load(.duration)) ?? .zero
          let duration = cmDuration.seconds.isFinite && cmDuration.seconds > 0 ? cmDuration.seconds : 0
          let pcm = await AudioPCMExtractor.loadMonoPCM(
            from: url,
            sampleRate: sampleRate,
            maxDurationSeconds: analysisWindowSeconds
          )
          return (index, pcm, duration)
        }
      }
      var results: [(AudioPCMBuffer?, Double)] = Array(repeating: (nil, 0), count: urls.count)
      for await (index, pcm, duration) in group {
        results[index] = (pcm, duration)
      }
      return results
    }

    guard let referencePCM = loaded[0].pcm else { return nil }
    var rawOffsets = [Double](repeating: 0, count: urls.count)
    var confidences = [Double](repeating: 0, count: urls.count)
    confidences[0] = 1.0

    for index in 1..<urls.count {
      guard let targetPCM = loaded[index].pcm else { continue }
      let estimate = estimateOffset(
        reference: referencePCM.samples,
        target: targetPCM.samples,
        sampleRate: sampleRate,
        maxLagSeconds: maxLagSeconds
      )
      rawOffsets[index] = estimate.offsetSeconds
      confidences[index] = estimate.confidence
    }

    let normalized = normalizeOffsets(rawOffsets)
    let durations = loaded.map(\.duration)
    let built = buildTimelineMappings(offsets: normalized, durations: durations)
    return AudioMultiAlignmentResult(
      normalizedOffsets: normalized,
      confidences: confidences,
      timelineMappings: built.mappings,
      commonDuration: built.commonDuration > 0 ? built.commonDuration : nil
    )
  }

  // MARK: - Accelerate FFT Helpers

  private static func forwardRealFFT(
    input: inout [Float],
    real: inout [Float],
    imag: inout [Float],
    log2n: vDSP_Length,
    setup: FFTSetup
  ) {
    let halfCount = vDSP_Length(real.count)
    real.withUnsafeMutableBufferPointer { rBuf in
      imag.withUnsafeMutableBufferPointer { iBuf in
        var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
        input.withUnsafeMutableBytes { rawBytes in
          let complexPtr = rawBytes.bindMemory(to: DSPComplex.self).baseAddress!
          vDSP_ctoz(complexPtr, 2, &split, 1, halfCount)
        }
        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Forward))
      }
    }
  }

  private static func inverseRealFFT(
    real: inout [Float],
    imag: inout [Float],
    fftLength: Int,
    log2n: vDSP_Length,
    setup: FFTSetup
  ) -> [Float] {
    let halfCount = vDSP_Length(real.count)
    var output = [Float](repeating: 0, count: fftLength)
    real.withUnsafeMutableBufferPointer { rBuf in
      imag.withUnsafeMutableBufferPointer { iBuf in
        var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
        vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(kFFTDirection_Inverse))
        output.withUnsafeMutableBytes { rawBytes in
          let complexPtr = rawBytes.bindMemory(to: DSPComplex.self).baseAddress!
          vDSP_ztoc(&split, 1, complexPtr, 2, halfCount)
        }
      }
    }
    var scale = 1.0 / Float(2 * fftLength)
    vDSP_vsmul(output, 1, &scale, &output, 1, vDSP_Length(fftLength))
    return output
  }
}
