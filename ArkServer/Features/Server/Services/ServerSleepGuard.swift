import Foundation
import IOKit.ps
import notify

/// サーバーの稼働中，電源につながっている間だけ，Mac のアイドルスリープを止める。
///
/// 配信中でも通信だけでは Mac は起き続けないので，画面が消えたあとに放置するとスリープし，再生が切れる。
/// 画面のスリープは止めない（画面は消えてよい）。バッテリー駆動中は，電池を使い切らないように止めない。
/// ノートのふたを閉じたときのスリープと，利用者が選んだスリープは，この仕組みでは止まらない。
@MainActor
final class ServerSleepGuard {
    private let blocker: ScreenSleepBlocker
    private let isOnACPower: @MainActor () -> Bool
    private let observePowerSource: @MainActor (@escaping @MainActor () -> Void) -> PowerSourceObservation?
    private var observation: PowerSourceObservation?

    /// いま，アイドルスリープを止めているか。
    var isBlockingSleep: Bool { blocker.isActive }

    init(
        isOnACPower: @escaping @MainActor () -> Bool = PowerSource.isOnACPower,
        observePowerSource: @escaping @MainActor (@escaping @MainActor () -> Void) -> PowerSourceObservation? = PowerSource.observeChanges
    ) {
        self.blocker = ScreenSleepBlocker(reason: "サーバーが稼働中です", keepsDisplayAwake: false)
        self.isOnACPower = isOnACPower
        self.observePowerSource = observePowerSource
    }

    /// サーバーの開始・停止に合わせて呼ぶ。同じ状態で何度呼んでもよい。
    func setServerRunning(_ running: Bool) {
        guard running else {
            observation = nil
            blocker.setActive(false)
            return
        }
        if observation == nil {
            // 稼働中に電源を抜き差ししたら，止めるかどうかを決め直す。
            observation = observePowerSource { [weak self] in self?.refresh() }
        }
        blocker.setActive(isOnACPower())
    }

    private func refresh() {
        // 停止した直後に，届くのが遅れた通知で，止め直さないようにする。
        guard observation != nil else { return }
        blocker.setActive(isOnACPower())
    }
}

/// 電源の切り替わりの見張り。手放すと見張りをやめる。
nonisolated final class PowerSourceObservation {
    private let cancel: () -> Void

    init(cancel: @escaping () -> Void) {
        self.cancel = cancel
    }

    deinit { cancel() }
}

/// いまの電源（電源アダプタか，バッテリーか）。
enum PowerSource {
    /// 電源につながっているか。バッテリーのない Mac では，いつも true。
    static func isOnACPower() -> Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() else { return false }
        return type as String == kIOPMACPowerKey
    }

    /// 電源が切り替わるたびに，メインスレッドで `onChange` を呼ぶ。見張れなかったときは nil。
    static func observeChanges(_ onChange: @escaping @MainActor () -> Void) -> PowerSourceObservation? {
        var token: Int32 = NOTIFY_TOKEN_INVALID
        let status = notify_register_dispatch(kIOPSNotifyPowerSource, &token, .main) { _ in
            MainActor.assumeIsolated { onChange() }
        }
        guard status == NOTIFY_STATUS_OK else { return nil }
        let registered = token
        return PowerSourceObservation { notify_cancel(registered) }
    }
}
