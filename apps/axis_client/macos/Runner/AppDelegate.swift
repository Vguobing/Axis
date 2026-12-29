import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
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
