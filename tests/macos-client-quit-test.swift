// Isolated synthetic native key/action tests; does not send events to the
// real user's app, stop a host, or perform an actual user-app termination.
import Cocoa
import Darwin

enum FixtureError: Error { case failed(String) }

@main
struct AxisQuitTest {
  static func check(_ condition: Bool, _ label: String) throws {
    guard condition else { throw FixtureError.failed(label) }
  }
  static func main() {
    do {
      try run()
    } catch {
      fputs("Native quit fixture failed: \(error)\n", stderr)
      exit(1)
    }
  }
  static func run() throws {
    func event(_ key: String, flags: NSEvent.ModifierFlags, repeatKey: Bool = false,
               type: NSEvent.EventType = .keyDown) -> NSEvent {
      NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                       timestamp: 0, windowNumber: 0, context: nil,
                       characters: key, charactersIgnoringModifiers: key,
                       isARepeat: repeatKey, keyCode: 12)!
    }
    let quit = event("q", flags: .command)
    try check(AxisQuitKeyPolicy.accepts(quit, active: true), "exact Command Q")
    try check(!AxisQuitKeyPolicy.accepts(quit, active: false), "inactive app")
    try check(AxisQuitKeyPolicy.accepts(event("Q", flags: [.command, .capsLock]), active: true), "CapsLock")
    for flags: NSEvent.ModifierFlags in [
      .control, .shift, .option, [], [.command,.shift], [.command,.option], [.command,.control],
    ] {
      try check(!AxisQuitKeyPolicy.accepts(event("q", flags: flags), active: true), "not exact modifiers")
    }
    for key in ["c", "v", "x", ",", "w", "f", ""] {
      try check(!AxisQuitKeyPolicy.accepts(event(key, flags: .command), active: true), "unrelated key")
    }
    try check(!AxisQuitKeyPolicy.accepts(event("q", flags: .command, repeatKey: true), active: true), "repeat")
    try check(!AxisQuitKeyPolicy.accepts(event("q", flags: .command, type: .keyUp), active: true), "key up")
    print("Exact app-active Command-Q only; no modifier variants, repetition, key-up or unrelated editing shortcuts: PASS")

    var intent = AxisExplicitQuitIntent()
    try check(intent.terminationReply == nil, "no deliberate request uses superclass")
    try check(intent.begin(), "first deliberate request")
    try check(intent.terminationReply == .terminateNow, "normal AppKit explicit exit")
    try check(!intent.begin(), "duplicate action ignored")
    print("Explicit-only AppKit termination reply and idempotent deliberate action: PASS")
  }
}
