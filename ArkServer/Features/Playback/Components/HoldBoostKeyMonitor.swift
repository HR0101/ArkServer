import AppKit
import SwiftUI

/// スペースキーの押し下げと離しをウィンドウ単位で拾い，長押し判定へ渡す．
///
/// SwiftUI の `.onKeyPress` は再生ボタンなどをクリックするとフォーカスが移って届かなくなるので，
/// `DigitSeekDetector` と同じくウィンドウレベルのイベント監視を使う．
/// 長押し判定へ回したスペースキーのイベントは消費するため，既存の `.onKeyPress` の再生/一時停止や，
/// フォーカスされたボタンがスペースキーで押されることも起きない．
struct HoldBoostKeyMonitor: NSViewRepresentable {
    let controller: HoldBoostController

    func makeNSView(context: Context) -> HoldBoostKeyMonitorView {
        let view = HoldBoostKeyMonitorView()
        view.controller = controller
        return view
    }

    func updateNSView(_ nsView: HoldBoostKeyMonitorView, context: Context) {
        nsView.controller = controller
    }

    static func dismantleNSView(_ nsView: HoldBoostKeyMonitorView, coordinator: ()) {
        nsView.stopMonitoring()
    }
}

final class HoldBoostKeyMonitorView: NSView {
    weak var controller: HoldBoostController?
    private var eventMonitor: Any?
    private var observedWindow: NSWindow?

    /// keyUp が届かなくなる可能性があるウィンドウ側の出来事．
    private static let windowInterruptionNotifications: [Notification.Name] = [
        NSWindow.didResignKeyNotification,
        NSWindow.willCloseNotification,
        NSWindow.didMiniaturizeNotification,
        NSWindow.willEnterFullScreenNotification,
        NSWindow.willExitFullScreenNotification
    ]

    deinit {
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
        }
        NotificationCenter.default.removeObserver(self)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            stopMonitoring()
        } else {
            startMonitoring()
        }
    }

    func stopMonitoring() {
        // 画面を閉じた，ミニプレイヤーへ切り替えたなど．keyUp はもう届かないので長押しを終える．
        controller?.interrupt(.focusLost)
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
        removeObservers()
    }

    private func startMonitoring() {
        guard eventMonitor == nil, let window else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
        observe(window)
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard let controller,
              let window,
              event.window === window,
              event.keyCode == HoldBoostKeyFilter.spaceKeyCode else { return event }

        let phase: HoldBoostKeyFilter.Phase = event.type == .keyUp ? .keyUp : .keyDown
        let input = HoldBoostKeyFilter.Input(
            phase: phase,
            keyCode: event.keyCode,
            hasCommandControlOrOption: !event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
            isRepeat: phase == .keyDown && event.isARepeat,
            isTextInputActive: window.firstResponder is NSText,
            hasMarkedText: (window.firstResponder as? NSTextInputClient)?.hasMarkedText() ?? false,
            // 長押しはウィンドウがキーのときだけ始める．Space が再生/一時停止から外されていたら従来どおりにする．
            isFeatureAvailable: window.isKeyWindow
                && controller.isEnabled
                && MediaShortcutSettings.keys(for: .videoPlayPause).contains(.space),
            isTrackingPress: controller.isTrackingPress
        )

        switch HoldBoostKeyFilter.decide(input) {
        case .passThrough:
            return event
        case .swallow:
            return nil
        case .handle:
            switch phase {
            case .keyDown:
                controller.handleKeyDown(isRepeat: input.isRepeat)
            case .keyUp:
                controller.handleKeyUp()
            }
            return nil
        }
    }

    // MARK: - keyUp が届かないときの後始末

    private func observe(_ window: NSWindow) {
        removeObservers()
        observedWindow = window
        let center = NotificationCenter.default
        for name in Self.windowInterruptionNotifications {
            center.addObserver(self, selector: #selector(handleInterruption(_:)), name: name, object: window)
        }
        // Command + Tab や Mission Control で他のアプリへ移ったときもここに来る．
        center.addObserver(
            self,
            selector: #selector(handleInterruption(_:)),
            name: NSApplication.didResignActiveNotification,
            object: NSApp
        )
    }

    private func removeObservers() {
        NotificationCenter.default.removeObserver(self)
        observedWindow = nil
    }

    @objc private func handleInterruption(_ notification: Notification) {
        controller?.interrupt(.focusLost)
    }
}
