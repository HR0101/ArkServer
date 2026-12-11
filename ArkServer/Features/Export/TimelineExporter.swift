import Foundation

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
  static func exportFCPXML(recipe: MediaRecipe, title: String? = nil) -> String {
    let fpsInt = max(1, Int((recipe.frameRate > 0 ? recipe.frameRate : 30.0).rounded()))
    let projectTitle = escapeXML(title ?? recipe.title)
    let width = max(1, recipe.width)
    let height = max(1, recipe.height)

    // 同一ソース動画は同じ <asset> リソースを参照するよう重複排除する。
    var assetIDByVideoID: [UUID: String] = [:]
    var orderedAssets: [(id: String, name: String, durationSeconds: Double)] = []
    for segment in recipe.segments {
      let neededEnd = segment.sourceStartSeconds + max(0.01, segment.durationSeconds)
      if let existingID = assetIDByVideoID[segment.sourceVideoID],
         let idx = orderedAssets.firstIndex(where: { $0.id == existingID }) {
        orderedAssets[idx].durationSeconds = max(orderedAssets[idx].durationSeconds, neededEnd)
      } else {
        let assetID = "r\(orderedAssets.count + 2)"
        assetIDByVideoID[segment.sourceVideoID] = assetID
        orderedAssets.append((assetID, segment.sourceFilename, neededEnd))
      }
    }

    let totalDurationSeconds = recipe.segments.map(\.timelineEndSeconds).max() ?? 0
    var xml: [String] = []
    xml.append(#"<?xml version="1.0" encoding="UTF-8"?>"#)
    xml.append(#"<!DOCTYPE fcpxml>"#)
    xml.append(#"<fcpxml version="1.10">"#)
    xml.append(#"    <resources>"#)
    xml.append(
      #"        <format id="r1" name="FFVideoFormat\#(height)p\#(fpsInt)" frameDuration="1/\#(fpsInt)s" width="\#(width)" height="\#(height)"/>"#
    )
    for asset in orderedAssets {
      let escapedName = escapeXML(asset.name)
      let dur = rationalTime(seconds: asset.durationSeconds, fps: fpsInt)
      xml.append(
        #"        <asset id="\#(asset.id)" name="\#(escapedName)" start="0s" duration="\#(dur)" hasVideo="1" hasAudio="1" format="r1"/>"#
      )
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

  static func exportEDL(
    cutPlan: CutPlan,
    title: String,
    sourceFilenames: [UUID: String],
    render: MusicVideoRenderSettings
  ) -> String {
    let recipe = MediaRecipe.from(
      cutPlan: cutPlan,
      title: title,
      sourceFilenames: sourceFilenames,
      render: render
    )
    return exportEDL(recipe: recipe, title: title)
  }

  static func exportFCPXML(
    cutPlan: CutPlan,
    title: String,
    sourceFilenames: [UUID: String],
    render: MusicVideoRenderSettings
  ) -> String {
    let recipe = MediaRecipe.from(
      cutPlan: cutPlan,
      title: title,
      sourceFilenames: sourceFilenames,
      render: render
    )
    return exportFCPXML(recipe: recipe, title: title)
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
