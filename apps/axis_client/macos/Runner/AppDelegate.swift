import Cocoa
#if !AXIS_QUIT_TEST
import FlutterMacOS
#endif

/// The only app-local accelerator handled before Flutter's key-equivalent
/// redispatch. Do not consume unrelated shortcuts or global keyboard events.
enum AxisQuitKeyPolicy {
  static func accepts(_ event: NSEvent, active: Bool) -> Bool {
    guard active, event.type == .keyDown, !event.isARepeat,
          event.charactersIgnoringModifiers?.lowercased() == "q" else { return false }
    let significant: NSEvent.ModifierFlags = [.command, .shift, .control, .option]
    return event.modifierFlags.intersection(significant) == .command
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

@main
class AppDelegate: FlutterAppDelegate {
  private var quitIntent = AxisExplicitQuitIntent()
  private var quitKeyMonitor: Any?

  override func applicationWillFinishLaunching(_ notification: Notification) {
    super.applicationWillFinishLaunching(notification)
    // Local monitors run only for key events delivered to this app; no
    // accessibility grant or global event tap is required. Intercept one
    // exact Command-Q before the Flutter responder's async redispatch.
    quitKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      guard let self = self, AxisQuitKeyPolicy.accepts(event, active: NSApp.isActive) else {
        return event
      }
      self.quitAxisClient(nil)
      return nil
    }
  }

  deinit {
    if let monitor = quitKeyMonitor { NSEvent.removeMonitor(monitor) }
  }

  @IBAction func quitAxisClient(_ sender: Any?) {
    guard quitIntent.begin() else { return }
    // A normal AppKit terminate, not exit(), SIGTERM or a process search.
    // The independent AxisHost app/Node service is never stopped here.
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

  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return true
  }

  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }
}
#endif
