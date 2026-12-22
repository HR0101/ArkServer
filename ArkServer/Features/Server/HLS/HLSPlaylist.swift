// ArkServer/Features/Server/HLS/HLSPlaylist.swift

import CoreGraphics
import Foundation

/// H.264 のプロファイル（HLS の `CODECS` と，エンコーダーへ渡す設定の両方に使う）．
nonisolated enum HLSH264Profile: String, Sendable {
    case baseline30
    case main31
    case high40

    /// `CODECS` に書く `avc1.PPCCLL`．
    var codecString: String {
        switch self {
        case .baseline30: return "avc1.42e01e"
        case .main31: return "avc1.4d401f"
        case .high40: return "avc1.640028"
        }
    }
}

/// ABR（Adaptive Bitrate）の段（#131）．`label` は URL の一部になる．
nonisolated struct HLSVariantProfile: Equatable, Hashable, Sendable {
    let label: String
    /// 出力の短い辺の高さ（縦長の動画では幅）．
    let height: Int
    /// 映像のビットレート．
    let videoBitsPerSecond: Int
    let profile: HLSH264Profile

    static let audioBitsPerSecond = 128_000

    static let defaultLadder: [HLSVariantProfile] = [
        HLSVariantProfile(label: "1080p", height: 1080, videoBitsPerSecond: 5_800_000, profile: .high40),
        HLSVariantProfile(label: "720p", height: 720, videoBitsPerSecond: 2_600_000, profile: .main31),
        HLSVariantProfile(label: "480p", height: 480, videoBitsPerSecond: 1_000_000, profile: .baseline30)
    ]

    static func named(_ label: String) -> HLSVariantProfile? {
        defaultLadder.first { $0.label == label }
    }
}

/// 元動画から読んだ，プレイリストと変換に要る情報．
nonisolated struct HLSSourceInfo: Equatable, Sendable {
    let durationSeconds: Double
    /// 回転を反映した表示上の大きさ．
    let displaySize: CGSize
    let hasAudio: Bool
}

/// 1 つの段を，この動画に当てはめた結果（出力の大きさまで決めたもの）．
nonisolated struct HLSRendition: Equatable, Sendable {
    let variant: HLSVariantProfile
    let width: Int
    let height: Int

    func bandwidth(hasAudio: Bool) -> Int {
        variant.videoBitsPerSecond + (hasAudio ? HLSVariantProfile.audioBitsPerSecond : 0)
    }

    func codecs(hasAudio: Bool) -> String {
        hasAudio ? "\(variant.profile.codecString),mp4a.40.2" : variant.profile.codecString
    }

    /// 元動画の大きさに合わせて出力の大きさを決める．短い辺を段の高さにそろえ，拡大はしない．幅・高さは偶数．
    static func make(variant: HLSVariantProfile, displaySize: CGSize) -> HLSRendition? {
        let sourceWidth = abs(displaySize.width), sourceHeight = abs(displaySize.height)
        let shortSide = min(sourceWidth, sourceHeight)
        guard shortSide >= 2 else { return nil }
        let scale = min(1, Double(variant.height) / Double(shortSide))
        return HLSRendition(
            variant: variant,
            width: evenDimension(Double(sourceWidth) * scale),
            height: evenDimension(Double(sourceHeight) * scale)
        )
    }

    /// この動画で配信する段．元より大きい段は出さない（元が 480p より小さいときは，最も小さい段を元の大きさで出す）．
    static func ladder(for source: HLSSourceInfo, variants: [HLSVariantProfile] = HLSVariantProfile.defaultLadder) -> [HLSRendition] {
        let shortSide = Int(min(abs(source.displaySize.width), abs(source.displaySize.height)))
        // 元の短い辺より少しだけ大きい段（1080 に対する 1088 など）は同じ画質とみなす．
        var chosen = variants.filter { $0.height <= shortSide + 16 }
        if chosen.isEmpty, let smallest = variants.min(by: { $0.height < $1.height }) {
            chosen = [smallest]
        }
        return chosen.compactMap { make(variant: $0, displaySize: source.displaySize) }
    }

    /// 最も近い偶数に丸める（H.264 は幅・高さが偶数）．1280×720 の 480p は 853.33 → 854．
    private static func evenDimension(_ value: Double) -> Int {
        max(2, Int((value / 2).rounded()) * 2)
    }
}

/// `/hls/:id/:variant/:file` の `:file`．
nonisolated enum HLSFileName: Hashable, Sendable {
    case mediaPlaylist
    case initialization
    case segment(Int)

    init?(_ name: String) {
        switch name {
        case "playlist.m3u8": self = .mediaPlaylist
        case "init.mp4": self = .initialization
        default:
            guard name.hasPrefix("seg_"), name.hasSuffix(".m4s") else { return nil }
            let digits = name.dropFirst(4).dropLast(4)
            // 「seg_+1.m4s」や先頭 0 の別名を受け付けない（キャッシュのファイル名と 1 対 1 にする）．
            guard !digits.isEmpty, digits.count <= 7, digits.allSatisfy({ $0.isASCII && $0.isNumber }),
                  digits == "0" || !digits.hasPrefix("0"),
                  let index = Int(digits) else { return nil }
            self = .segment(index)
        }
    }

    var fileName: String {
        switch self {
        case .mediaPlaylist: return "playlist.m3u8"
        case .initialization: return "init.mp4"
        case .segment(let index): return "seg_\(index).m4s"
        }
    }
}

/// HLS のプレイリストを作る．URI は相対にする（`/hls/:id/master.m3u8` から見て `720p/playlist.m3u8`，
/// `/hls/:id/720p/playlist.m3u8` から見て `init.mp4` や `seg_0.m4s`）．リバースプロキシの下でも，そのまま解決される．
nonisolated enum HLSPlaylist {
    /// `#EXT-X-STREAM-INF` を並べたマスタープレイリスト．
    static func master(renditions: [HLSRendition], hasAudio: Bool) -> String {
        var lines = ["#EXTM3U", "#EXT-X-VERSION:7", "#EXT-X-INDEPENDENT-SEGMENTS"]
        for rendition in renditions {
            lines.append(
                "#EXT-X-STREAM-INF:BANDWIDTH=\(rendition.bandwidth(hasAudio: hasAudio)),"
                    + "RESOLUTION=\(rendition.width)x\(rendition.height),"
                    + "CODECS=\"\(rendition.codecs(hasAudio: hasAudio))\""
            )
            lines.append("\(rendition.variant.label)/\(HLSFileName.mediaPlaylist.fileName)")
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// セグメントの数．最後のセグメントは短くなる．
    static func segmentCount(durationSeconds: Double, segmentDuration: Double) -> Int {
        guard durationSeconds.isFinite, durationSeconds > 0, segmentDuration > 0 else { return 0 }
        return Int(ceil(durationSeconds / segmentDuration - 1e-6))
    }

    /// fMP4 の `#EXT-X-MAP` を含む VOD のメディアプレイリスト．
    static func media(durationSeconds: Double, segmentDuration: Double) -> String {
        let count = segmentCount(durationSeconds: durationSeconds, segmentDuration: segmentDuration)
        var lines = [
            "#EXTM3U",
            "#EXT-X-VERSION:7",
            "#EXT-X-TARGETDURATION:\(Int(ceil(segmentDuration)))",
            "#EXT-X-PLAYLIST-TYPE:VOD",
            "#EXT-X-MEDIA-SEQUENCE:0",
            "#EXT-X-INDEPENDENT-SEGMENTS",
            "#EXT-X-MAP:URI=\"\(HLSFileName.initialization.fileName)\""
        ]
        for index in 0..<count {
            let start = Double(index) * segmentDuration
            let length = min(segmentDuration, durationSeconds - start)
            lines.append(String(format: "#EXTINF:%.3f,", max(0.001, length)))
            lines.append(HLSFileName.segment(index).fileName)
        }
        lines.append("#EXT-X-ENDLIST")
        return lines.joined(separator: "\n") + "\n"
    }
}
