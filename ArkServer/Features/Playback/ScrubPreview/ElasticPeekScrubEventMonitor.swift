// ArkServer/Features/Playback/ScrubPreview/ElasticPeekScrubEventMonitor.swift

import AppKit
import SwiftUI

/// ⌥ を押したままのトラックパッド左右スワイプ（またはホイール）をウィンドウ単位で拾い，ピークスクラブへ渡す (#139)。
///
/// - ⌥ を押したまま左右へなぞる：アンカー（今の再生位置）を残したまま，なぞった先のフレームを扇状に並べて見せる。
/// - ⌥ を離す / Esc：元の位置へ弾んで戻る（再生位置は動かさない）。
/// - ピーク中に Space / Return：その位置へ移動して確定する。
///
/// `HoldBoostKeyMonitor` と同じく，クリックでフォーカスが移っても届くようにローカルのイベント監視を使う。
struct ElasticPeekScrubEventMonitor: NSViewRepresentable {
    let controller: ElasticPeekScrubController
    /// ピークを始めてよいときだけ，再生画面の今の状態を返す。
    let makeContext: () -> ElasticPeekScrubContext?
    let onCommit: (Double) -> Void

    func makeNSView(context: Context) -> ElasticPeekScrubEventMonitorView {
        let view = ElasticPeekScrubEventMonitorView()
        update(view)
        return view
    }

    func updateNSView(_ nsView: ElasticPeekScrubEventMonitorView, context: Context) {
        update(nsView)
    }

    static func dismantleNSView(_ nsView: ElasticPeekScrubEventMonitorView, coordinator: ()) {
        nsView.stopMonitoring()
    }

    private func update(_ view: ElasticPeekScrubEventMonitorView) {
        view.controller = controller
        view.makeContext = makeContext
        view.onCommit = onCommit
    }
}

final class ElasticPeekScrubEventMonitorView: NSView {
    weak var controller: ElasticPeekScrubController?
    var makeContext: (() -> ElasticPeekScrubContext?)?
    var onCommit: ((Double) -> Void)?
    private var eventMonitor: Any?

    private static let spaceKeyCode: UInt16 = 49
    private static let returnKeyCode: UInt16 = 36
    private static let keypadEnterKeyCode: UInt16 = 76
    private static let escapeKeyCode: UInt16 = 53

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
        // ⌥ を離したことはもう届かないので，ピークを片付ける。
        controller?.cancel()
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
        NotificationCenter.default.removeObserver(self)
    }

    private func startMonitoring() {
        guard eventMonitor == nil, let window else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .scrollWheel, .keyDown]) { [weak self] event in
            guard let self else { return event }
            return self.handle(event)
        }
        let center = NotificationCenter.default
        center.addObserver(
            self, selector: #selector(handleInterruption(_:)),
            name: NSWindow.didResignKeyNotification, object: window
        )
        center.addObserver(
            self, selector: #selector(handleInterruption(_:)),
            name: NSApplication.didResignActiveNotification, object: NSApp
        )
    }

    @objc private func handleInterruption(_ notification: Notification) {
        controller?.cancel()
    }

    private static func isPeekModifierHeld(_ flags: NSEvent.ModifierFlags) -> Bool {
        ElasticPeekScrubInput.isPeekModifierHeld(
            option: flags.contains(.option),
            command: flags.contains(.command),
            control: flags.contains(.control)
        )
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard let controller, let window, event.window === window else { return event }

        switch event.type {
        case .flagsChanged:
            if controller.isPeeking, !Self.isPeekModifierHeld(event.modifierFlags) {
                controller.snapBack()
            }
            return event

        case .scrollWheel:
            guard window.isKeyWindow,
                  Self.isPeekModifierHeld(event.modifierFlags),
                  !(window.firstResponder is NSText) else { return event }
            let location = convert(event.locationInWindow, from: nil)
            guard bounds.contains(location) else { return event }
            guard let delta = ElasticPeekScrubInput.dragDelta(
                deltaX: Double(event.scrollingDeltaX),
                deltaY: Double(event.scrollingDeltaY),
                hasPreciseDeltas: event.hasPreciseScrollingDeltas,
                isDirectionInverted: event.isDirectionInvertedFromDevice,
                isMomentum: event.momentumPhase != []
            ) else {
                // ピーク中の慣性スクロールなどは，下の動画一覧などへ流さない。
                return controller.isPeeking ? nil : event
            }
            if !controller.isPeeking {
                guard let context = makeContext?() else { return event }
                controller.begin(context)
            }
            controller.drag(by: delta)
            return nil

        case .keyDown:
            guard controller.isPeeking else { return event }
            switch event.keyCode {
            case Self.spaceKeyCode, Self.returnKeyCode, Self.keypadEnterKeyCode:
                // ⌥Space（閉じる）はピーク中だけ「確定」に使う。
                if let target = controller.commit() {
                    onCommit?(target)
                }
                return nil
            case Self.escapeKeyCode:
                controller.snapBack()
                return nil
            default:
                return event
            }

        default:
            return event
        }
    }
}
