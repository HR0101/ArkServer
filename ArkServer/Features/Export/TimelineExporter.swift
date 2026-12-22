import Foundation

/// タイムライン書き出しの形式（#137）。
nonisolated enum TimelineExportFormat: String, CaseIterable, Sendable {
  case fcpxml
  case edl

  /// 画面に出す名前。
  var displayName: String {
    switch self {
    case .fcpxml: return "FCPXML（Final Cut Pro）"
    case .edl: return "EDL（DaVinci Resolve など）"
    }
  }

  var fileExtension: String {
    switch self {
    case .fcpxml: return "fcpxml"
    case .edl: return "edl"
    }
  }

  /// レシピをこの形式の文字列にする。
  func export(recipe: MediaRecipe, sources: [UUID: TimelineSourceMedia] = [:]) -> String {
    switch self {
    case .fcpxml: return TimelineExporter.exportFCPXML(recipe: recipe, sources: sources)
    case .edl: return TimelineExporter.exportEDL(recipe: recipe)
    }
  }

  /// 保存パネルに出す既定のファイル名。ファイル名に使えない文字は `_` にする。
  func suggestedFileName(for recipe: MediaRecipe) -> String {
    let invalid = CharacterSet(charactersIn: "/:\\?%*|\"<>").union(.controlCharacters)
    let base = recipe.title.components(separatedBy: invalid).joined(separator: "_")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return "\(base.isEmpty ? "timeline" : base).\(fileExtension)"
  }
}

/// 書き出し時に分かる元動画の実体。FCPXML の `<media-rep>` に使い，Final Cut Pro が素材を自動でつなげるようにする。
nonisolated struct TimelineSourceMedia: Equatable, Sendable {
  let fileURL: URL?
  let durationSeconds: Double?
}

/// Final Cut Pro XML (FCPXML v1.10) および CMX 3600 EDL 形式のタイムライン書き出し（#137）。
nonisolated enum TimelineExporter: Sendable {
  /// 秒数とフレームレートから SMPTE 非ドロップタイムコード（`HH:MM:SS:FF`）を生成する。
  static func smpteTimecode(seconds: Double, fps: Double) -> String {
    let safeFPS = max(1, Int(fps.rounded()))
    let safeSeconds = seconds.isFinite ? max(0, seconds) : 0
    let totalFrames = Int((safeSeconds * Double(safeFPS)).rounded())
    let frames = totalFrames % safeFPS
    let totalWholeSeconds = totalFrames / safeFPS
    let secs = totalWholeSeconds % 60
    let mins = (totalWholeSeconds / 60) % 60
    let hours = totalWholeSeconds / 3600
    return String(format: "%02d:%02d:%02d:%02d", hours, mins, secs, frames)
  }

  /// CMX 3600 EDL 形式でタイムラインを書き出す。
  static func exportEDL(recipe: MediaRecipe, title: String? = nil) -> String {
    let effectiveTitle = sanitizeEDLText(title ?? recipe.title)
    let fps = recipe.frameRate > 0 ? recipe.frameRate : 30.0
    var lines: [String] = [
      "TITLE: \(effectiveTitle)",
      "FCM: NON-DROP FRAME",
      ""
    ]

    for (index, segment) in recipe.segments.enumerated() {
      let eventNumber = String(format: "%03d", min(999, index + 1))
      let reel = "AX"
      let srcIn = smpteTimecode(seconds: segment.sourceStartSeconds, fps: fps)
      let srcOut = smpteTimecode(seconds: segment.sourceStartSeconds + max(0, segment.durationSeconds), fps: fps)
      let recIn = smpteTimecode(seconds: segment.timelineStartSeconds, fps: fps)
      let recOut = smpteTimecode(seconds: segment.timelineEndSeconds, fps: fps)

      lines.append("\(eventNumber)  \(reel)       V     C        \(srcIn) \(srcOut) \(recIn) \(recOut)")
      lines.append("* FROM CLIP NAME: \(sanitizeEDLText(segment.sourceFilename))")
    }
    return lines.joined(separator: "\n") + "\n"
  }

  /// Final Cut Pro FCPXML v1.10 形式でタイムラインを書き出す。
  /// - Parameter sources: 元動画の実体（分かるものだけ）。ファイルの場所が分かれば `<media-rep>` を書き，
  ///   長さが分かれば `<asset>` の長さに使う。分からない素材は名前だけの（オフラインの）素材になる。
  static func exportFCPXML(
    recipe: MediaRecipe,
    title: String? = nil,
    sources: [UUID: TimelineSourceMedia] = [:]
  ) -> String {
    let fpsInt = max(1, Int((recipe.frameRate > 0 ? recipe.frameRate : 30.0).rounded()))
    let projectTitle = escapeXML(title ?? recipe.title)
    let width = max(1, recipe.width)
    let height = max(1, recipe.height)

    // 同一ソース動画は同じ <asset> リソースを参照するよう重複排除する。
    var assetIDByVideoID: [UUID: String] = [:]
    var orderedAssets: [(id: String, videoID: UUID, name: String, durationSeconds: Double)] = []
    for segment in recipe.segments {
      let neededEnd = segment.sourceStartSeconds + max(0.01, segment.durationSeconds)
      if let existingID = assetIDByVideoID[segment.sourceVideoID],
         let idx = orderedAssets.firstIndex(where: { $0.id == existingID }) {
        orderedAssets[idx].durationSeconds = max(orderedAssets[idx].durationSeconds, neededEnd)
      } else {
        let assetID = "r\(orderedAssets.count + 2)"
        assetIDByVideoID[segment.sourceVideoID] = assetID
        orderedAssets.append((assetID, segment.sourceVideoID, segment.sourceFilename, neededEnd))
      }
    }

    let totalDurationSeconds = recipe.segments.map(\.timelineEndSeconds).max() ?? 0
    var xml: [String] = []
    xml.append(#"<?xml version="1.0" encoding="UTF-8"?>"#)
    xml.append(#"<!DOCTYPE fcpxml>"#)
    xml.append(#"<fcpxml version="1.10">"#)
    xml.append(#"    <resources>"#)
    // 縦長など標準外のサイズもあるため，format の name（FFVideoFormat…）は付けず，寸法とフレーム長だけで表す。
    xml.append(
      #"        <format id="r1" frameDuration="1/\#(fpsInt)s" width="\#(width)" height="\#(height)"/>"#
    )
    for asset in orderedAssets {
      let escapedName = escapeXML(asset.name)
      let source = sources[asset.videoID]
      let knownDuration = source?.durationSeconds.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 0
      let dur = rationalTime(seconds: max(asset.durationSeconds, knownDuration), fps: fpsInt)
      let opening = #"        <asset id="\#(asset.id)" name="\#(escapedName)" start="0s" duration="\#(dur)" hasVideo="1" hasAudio="1" format="r1""#
      if let fileURL = source?.fileURL {
        xml.append(opening + ">")
        xml.append(#"            <media-rep kind="original-media" src="\#(escapeXML(fileURL.absoluteString))"/>"#)
        xml.append(#"        </asset>"#)
      } else {
        xml.append(opening + "/>")
      }
    }
    xml.append(#"    </resources>"#)
    xml.append(#"    <library>"#)
    xml.append(#"        <event name="ArkServer Export">"#)
    xml.append(#"            <project name="\#(projectTitle)">"#)
    xml.append(#"                <sequence format="r1" duration="\#(rationalTime(seconds: totalDurationSeconds, fps: fpsInt))" tcStart="0s" tcFormat="NDF">"#)
    xml.append(#"                    <spine>"#)
    for segment in recipe.segments {
      let ref = assetIDByVideoID[segment.sourceVideoID] ?? "r2"
      let clipName = escapeXML(segment.sourceFilename)
      let offset = rationalTime(seconds: segment.timelineStartSeconds, fps: fpsInt)
      let start = rationalTime(seconds: segment.sourceStartSeconds, fps: fpsInt)
      let duration = rationalTime(seconds: max(0.01, segment.durationSeconds), fps: fpsInt)
      xml.append(
        #"                        <asset-clip ref="\#(ref)" offset="\#(offset)" name="\#(clipName)" start="\#(start)" duration="\#(duration)" tcFormat="NDF"/>"#
      )
    }
    xml.append(#"                    </spine>"#)
    xml.append(#"                </sequence>"#)
    xml.append(#"            </project>"#)
    xml.append(#"        </event>"#)
    xml.append(#"    </library>"#)
    xml.append(#"</fcpxml>"#)
    return xml.joined(separator: "\n") + "\n"
  }

  // MARK: - Helpers

  private static func rationalTime(seconds: Double, fps: Int) -> String {
    let safeSeconds = seconds.isFinite ? max(0, seconds) : 0
    let frames = Int((safeSeconds * Double(fps)).rounded())
    if frames == 0 { return "0s" }
    return "\(frames)/\(fps)s"
  }

  private static func escapeXML(_ text: String) -> String {
    text
      .replacingOccurrences(of: "&", with: "&amp;")
      .replacingOccurrences(of: "<", with: "&lt;")
      .replacingOccurrences(of: ">", with: "&gt;")
      .replacingOccurrences(of: "\"", with: "&quot;")
      .replacingOccurrences(of: "'", with: "&apos;")
  }

  private static func sanitizeEDLText(_ text: String) -> String {
    text
      .replacingOccurrences(of: "\r", with: " ")
      .replacingOccurrences(of: "\n", with: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }
}
