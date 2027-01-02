import Cocoa
#if !AXIS_QUIT_TEST
import FlutterMacOS
#endif

/// The only app-local accelerator handled before Flutter's key-equivalent
/// redispatch. Do not consume unrelated shortcuts or global keyboard events.
enum AxisQuitKeyPolicy {
  static func accepts(_ event: NSEvent, active: Bool) -> Bool {
    matchesChord(event, active: active) && !event.isARepeat
  }

  static func matchesChord(_ event: NSEvent, active: Bool) -> Bool {
    guard active, event.type == .keyDown,
          event.charactersIgnoringModifiers?.lowercased() == "q" else { return false }
    let significant: NSEvent.ModifierFlags = [.command, .shift, .control, .option]
    return event.modifierFlags.intersection(significant) == .command
  }
}

/// First press arms, a genuine physical key release is required, and a
/// second distinct press inside the interval confirms. Nothing global.
struct AxisDoubleQuitGate {
  enum Decision: Equatable { case pass, consume, armed, confirm }
  static let interval: TimeInterval = 2
  private var armedAt: TimeInterval?
  private var heldKey: UInt16?
  private(set) var released = false
  var isArmed: Bool { armedAt != nil }

  mutating func cancelArm() {
    armedAt = nil
    released = false
  }

  mutating func reset() {
    cancelArm()
    heldKey = nil
  }

  mutating func handle(_ event: NSEvent, active: Bool, now: TimeInterval) -> Decision {
    guard active else { reset(); return .pass }
    if let armed = armedAt, now < armed || now - armed >= Self.interval {
      cancelArm()
    }
    if event.type == .keyUp {
      guard heldKey == event.keyCode else { return .pass }
      heldKey = nil
      released = isArmed
      // Flutter did not receive the intercepted Q keyDown.
      return .consume
    }
    guard event.type == .keyDown else { return .pass }
    guard AxisQuitKeyPolicy.matchesChord(event, active: active) else {
      cancelArm()
      return .pass
    }
    if event.isARepeat {
      // Holding the key can never confirm (or arm) a quit.
      cancelArm()
      heldKey = event.keyCode
      return .consume
    }
    if heldKey != nil {
      // Even duplicate non-repeat events without a physical keyUp cannot
      // confirm. If two differently mapped Q keys overlap, re-arm later.
      if heldKey != event.keyCode { cancelArm() }
      return .consume
    }
    heldKey = event.keyCode
    if isArmed && released {
      cancelArm()
      return .confirm
    }
    armedAt = now
    released = false
    return .armed
  }
}

/// A deliberate application-menu/keyboard quit may not get stranded waiting
/// for Flutter's asynchronous exit channel. System/app lifecycle exit requests
/// with no explicit user quit continue through the Flutter superclass.
struct AxisExplicitQuitIntent {
  private(set) var requested = false

  mutating func begin() -> Bool {
    guard !requested else { return false }
    requested = true
    return true
  }

  var terminationReply: NSApplication.TerminateReply? {
    requested ? .terminateNow : nil
  }
}

#if !AXIS_QUIT_TEST

// This tiny visual-only overlay never becomes a responder or intercepts a
// click. It is attached only to Axis's Flutter content, not the titlebar.
private final class AxisQuitHintView: NSView {
  override func hitTest(_ point: NSPoint) -> NSView? { nil }
  static let message = "2 秒内再次按下 ⌘Q 退出 Axis"

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.backgroundColor = NSColor(calibratedWhite: 0.12, alpha: 0.94).cgColor
    layer?.cornerRadius = 9
    let label = NSTextField(labelWithString: Self.message)
    label.font = .systemFont(ofSize: 13, weight: .medium)
    label.textColor = .white
    label.translatesAutoresizingMaskIntoConstraints = false
    addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 15),
      label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -15),
      label.topAnchor.constraint(equalTo: topAnchor, constant: 9),
      label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -9),
    ])
  }

  required init?(coder: NSCoder) { nil }
}

@main
class AppDelegate: FlutterAppDelegate {
  private var quitIntent = AxisExplicitQuitIntent()
  private var quitGate = AxisDoubleQuitGate()
  private var quitKeyMonitor: Any?
  private var quitHint: AxisQuitHintView?
  private var quitHintTimer: Timer?

  override func applicationWillFinishLaunching(_ notification: Notification) {
    super.applicationWillFinishLaunching(notification)
    // Observe app-local keyboard events before Flutter's async redispatch.
    // A keyUp must precede the second independent Command-Q. Other keyboard
    // input remains native/responder-routed, and clears the confirmation.
    quitKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
      guard let self else { return event }
      return self.handleQuitKey(event) ? nil : event
    }
    let notifications = NotificationCenter.default
    notifications.addObserver(self, selector: #selector(cancelQuitOnFocusLoss(_:)),
                              name: NSApplication.didResignActiveNotification, object: NSApp)
    notifications.addObserver(self, selector: #selector(cancelQuitOnFocusLoss(_:)),
                              name: NSWindow.didResignKeyNotification, object: nil)
  }

  deinit {
    if let monitor = quitKeyMonitor { NSEvent.removeMonitor(monitor) }
    NotificationCenter.default.removeObserver(self)
    quitHintTimer?.invalidate()
  }

  private func handleQuitKey(_ event: NSEvent) -> Bool {
    let decision = quitGate.handle(event, active: NSApp.isActive,
                                   now: ProcessInfo.processInfo.systemUptime)
    switch decision {
    case .armed:
      showQuitHint()
      return true
    case .confirm:
      hideQuitHint()
      performExplicitQuit(nil)
      return true
    case .consume:
      if !quitGate.isArmed { hideQuitHint() }
      return true
    case .pass:
      if !quitGate.isArmed { hideQuitHint() }
      return false
    }
  }

  @objc private func cancelQuitOnFocusLoss(_ notification: Notification) {
    quitGate.reset()
    hideQuitHint()
  }

  private func hideQuitHint() {
    quitHintTimer?.invalidate()
    quitHintTimer = nil
    quitHint?.removeFromSuperview()
    quitHint = nil
  }

  private func showQuitHint() {
    hideQuitHint()
    if let window = mainFlutterWindow, window.isVisible,
       let content = window.contentView {
      let hint = AxisQuitHintView(frame: .zero)
      hint.translatesAutoresizingMaskIntoConstraints = false
      content.addSubview(hint, positioned: .above, relativeTo: nil)
      NSLayoutConstraint.activate([
        hint.centerXAnchor.constraint(equalTo: content.centerXAnchor),
        hint.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -18),
      ])
      quitHint = hint
      NSAccessibility.post(element: window, notification: .announcementRequested,
                           userInfo: [.announcement: AxisQuitHintView.message,
                                      .priority: NSAccessibilityPriorityLevel.high.rawValue])
    } else {
      // No window available (e.g. shell state): still inform via the native
      // accessibility announcement, without creating a focus-stealing panel.
      NSSound.beep()
      NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                           userInfo: [.announcement: AxisQuitHintView.message,
                                      .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
    let timer = Timer(timeInterval: AxisDoubleQuitGate.interval, repeats: false) { [weak self] _ in
      guard let self else { return }
      self.quitGate.cancelArm()
      self.hideQuitHint()
    }
    quitHintTimer = timer
    RunLoop.main.add(timer, forMode: .common)
  }

  @IBAction func quitAxisClient(_ sender: Any?) {
    // Clicking the explicit application menu's Quit item, or deliberately
    // choosing it with Return, is a single deliberate action. A keyboard
    // equivalent reaching the menu by another responder path is still gated.
    if let event = NSApp.currentEvent, [NSEvent.EventType.keyDown, .keyUp].contains(event.type),
       event.charactersIgnoringModifiers?.lowercased() == "q" {
      _ = handleQuitKey(event)
      return
    }
    quitGate.reset()
    hideQuitHint()
    performExplicitQuit(sender)
  }

  private func performExplicitQuit(_ sender: Any?) {
    guard quitIntent.begin() else { return }
    // Normal AppKit termination; never exit(), signal, search for processes,
    // or stop the independent AxisHost app/Node service.
    // Unsent drafts remain in memory; sent mutations already use outbox.
    NSApp.terminate(sender)
  }

  override func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if let reply = quitIntent.terminationReply { return reply }
    return super.applicationShouldTerminate(sender)
  }

  // Native application menu (⌘,). Keep native text editing shortcuts on
  // the standard responder chain, rather than intercepting key events.
  @IBAction func openPreferences(_ sender: Any?) {
    guard let window = mainFlutterWindow,
          window.attachedSheet == nil,
          let controller = window.contentViewController as? FlutterViewController else {
      NSSound.beep()
      return
    }
    // A minimized or obscured main window must be visible before routing
    // the request to Flutter. The Dart UI owns modal/approval state guards.
    if window.isMiniaturized { window.deminiaturize(sender) }
    window.makeKeyAndOrderFront(sender)
    let channel = FlutterMethodChannel(
      name: "axis/preferences",
      binaryMessenger: controller.engine.binaryMessenger
    )
    channel.invokeMethod("open", arguments: nil)
  }

  /// An explicit native menu action owns Cmd+F. AppKit can resolve a menu
  /// equivalent before Flutter's focused-widget key handler (even when a
  /// generic native Find panel is unavailable). Send this navigation intent
  /// to the same live workspace action; never inject a keyboard event.
  @IBAction func focusWorkspaceSearch(_ sender: Any?) {
    guard NSApp.isActive, let window = mainFlutterWindow,
          NSApp.keyWindow === window, window.isVisible, !window.isMiniaturized,
          window.attachedSheet == nil, NSApp.modalWindow == nil,
          let controller = window.contentViewController as? FlutterViewController else { return }
    if let event = NSApp.currentEvent, event.type == .keyDown, event.isARepeat {
      return
    }
    // Dart owns the current Route and text composition guards. No host
    // request, session mutation, or global event monitor is performed here.
    let channel = FlutterMethodChannel(
      name: "axis/workspace-search",
      binaryMessenger: controller.engine.binaryMessenger
    )
    channel.invokeMethod("focus", arguments: nil)
  }

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
#endif
