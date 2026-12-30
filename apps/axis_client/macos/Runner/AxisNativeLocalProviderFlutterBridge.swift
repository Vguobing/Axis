// The Runner registers only the dormant metadata endpoint. No factory,
// credential store, sheet or network exists in this path.
import AppKit
import FlutterMacOS

@MainActor final class AxisNativeLocalProviderFlutterBridge {
    private let native = AxisNativeLocalProviderChannel()
    private let channel: FlutterMethodChannel
    private weak var window: NSWindow?
    private var observers: [NSObjectProtocol] = []
    private var active = false
    private var closed = false
    init(window: NSWindow, messenger: FlutterBinaryMessenger) {
        self.window = window
        channel = FlutterMethodChannel(name: AxisNativeLocalProviderChannel.channelName, binaryMessenger: messenger)
        channel.setMethodCallHandler { [weak self] call, result in
            Task { @MainActor in
                guard let self, !self.closed else {
                    result(["version":1,"source":AxisLocalProviderScope.kind,"value":["error":"unavailable"]]); return
                }
                self.updateForeground()
                let response = await self.native.handle(method: call.method, arguments: call.arguments)
                result(response)
            }
        }
        let center = NotificationCenter.default
        for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification,
                     NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                     NSWindow.willCloseNotification, NSApplication.willTerminateNotification] {
            let object: Any? = [NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
                               NSWindow.willCloseNotification].contains(name) ? window : NSApp
            observers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] event in
                MainActor.assumeIsolated {
                    if event.name == NSWindow.willCloseNotification || event.name == NSApplication.willTerminateNotification {
                        self?.close()
                    } else if event.name == NSApplication.didResignActiveNotification || event.name == NSWindow.didMiniaturizeNotification {
                        self?.setForeground(false)
                    } else { self?.updateForeground() }
                }
            })
        }
    }
    private func setForeground(_ next: Bool) {
        guard !closed, next != active else { return }
        active = next
        native.foregroundChanged(next)
    }
    private func updateForeground() {
        setForeground(NSApp.isActive && window?.isVisible == true && window?.isMiniaturized == false)
    }
    private func close() {
        guard !closed else { return }
        closed = true
        native.close()
        channel.setMethodCallHandler(nil)
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers.removeAll()
    }
    deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }
}
