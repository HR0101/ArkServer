// ArkServer/Features/Server/Companion/WhisperSyncEngine.swift

import Foundation

/// Mac 大画面ミュート＋手元 iPhone/AirPods フレーム同期音声配信のクロック同期コントローラ (#152)。
nonisolated struct WhisperSyncEngine: Equatable, Sendable {
    private(set) var isHostSpeakerMuted: Bool = false
    private(set) var activeListenerIDs: Set<String> = []
    /// Bluetooth イヤホン遅延補正（ミリ秒, -500...+500）。
    private(set) var manualBluetoothOffsetMilliseconds: Double = 0
    private(set) var estimatedClockOffsetSeconds: Double = 0
    private(set) var lastRoundTripSeconds: Double = 0

    mutating func joinListener(id: String) {
        activeListenerIDs.insert(id)
        isHostSpeakerMuted = !activeListenerIDs.isEmpty
    }

    mutating func leaveListener(id: String) {
        activeListenerIDs.remove(id)
        if activeListenerIDs.isEmpty {
            isHostSpeakerMuted = false
        }
    }

    mutating func setBluetoothCalibrationMilliseconds(_ ms: Double) {
        manualBluetoothOffsetMilliseconds = min(max(ms, -500), 500)
    }

    /// NTP ライクな RTT / 時刻オフセット推定を更新する。
    mutating func recordClockSample(
        clientSendTime: Double,
        serverReceiveTime: Double,
        serverSendTime: Double,
        clientReceiveTime: Double
    ) {
        let rtt = max(0, (clientReceiveTime - clientSendTime) - (serverSendTime - serverReceiveTime))
        let offset = ((serverReceiveTime - clientSendTime) + (serverSendTime - clientReceiveTime)) * 0.5
        lastRoundTripSeconds = rtt
        estimatedClockOffsetSeconds = offset
    }

    /// 目標時刻と手元再生時刻の微小ズレを 0.98x〜1.02x の `playbackRate` で滑らかに補正する。
    func recommendedPlaybackRate(
        targetMediaSeconds: Double,
        clientMediaSeconds: Double
    ) -> Double {
        let bluetoothShift = manualBluetoothOffsetMilliseconds / 1000.0
        let error = (targetMediaSeconds + bluetoothShift) - clientMediaSeconds
        if abs(error) < 0.015 {
            return 1.0
        }
        let raw = 1.0 + error * 0.15
        return min(max(raw, 0.98), 1.02)
    }
}
