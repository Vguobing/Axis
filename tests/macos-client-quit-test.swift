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
               type: NSEvent.EventType = .keyDown, keyCode: UInt16 = 12) -> NSEvent {
      NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags,
                       timestamp: 0, windowNumber: 0, context: nil,
                       characters: key, charactersIgnoringModifiers: key,
                       isARepeat: repeatKey, keyCode: keyCode)!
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

    let release = event("q", flags: [], type: .keyUp)
    let repeatQuit = event("q", flags: .command, repeatKey: true)
    let wrongRelease = event("c", flags: [], type: .keyUp, keyCode: 8)
    let other = event("c", flags: .command, keyCode: 8)
    var gate = AxisDoubleQuitGate()

    try check(gate.handle(quit, active: true, now: 10) == .armed, "first press arms only")
    try check(gate.handle(quit, active: true, now: 10.01) == .consume, "duplicate keydown cannot confirm")
    try check(gate.handle(wrongRelease, active: true, now: 10.02) == .pass, "wrong keyup not consumed")
    try check(gate.handle(quit, active: true, now: 10.03) == .consume, "wrong keyup cannot confirm")
    try check(gate.handle(release, active: true, now: 10.04) == .consume, "matching physical release")
    try check(gate.handle(quit, active: true, now: 11.999) == .confirm, "second independent press inside two seconds")
    try check(!gate.isArmed, "confirmation disarms")

    gate.reset()
    try check(gate.handle(quit, active: true, now: 20) == .armed, "new confirmation")
    try check(gate.handle(repeatQuit, active: true, now: 20.2) == .consume, "repeat consumed")
    try check(!gate.isArmed, "repeat cancels first press")
    try check(gate.handle(repeatQuit, active: true, now: 20.3) == .consume, "holding never arms again")
    _ = gate.handle(release, active: true, now: 20.4)
    try check(gate.handle(quit, active: true, now: 20.5) == .armed, "release and press after hold still requires two")

    gate.reset()
    _ = gate.handle(quit, active: true, now: 30)
    _ = gate.handle(release, active: true, now: 30.1)
    try check(gate.handle(quit, active: true, now: 32) == .armed, "at deadline is a new first press")
    _ = gate.handle(release, active: true, now: 32.1)
    try check(gate.handle(quit, active: true, now: 34.2) == .armed, "expired confirmation is not reused")

    gate.reset()
    _ = gate.handle(quit, active: true, now: 40)
    _ = gate.handle(release, active: true, now: 40.1)
    try check(gate.handle(other, active: true, now: 40.2) == .pass, "other shortcut passed through")
    try check(!gate.isArmed, "unrelated keydown cancels confirmation")
    try check(gate.handle(quit, active: true, now: 40.3) == .armed, "new first press after unrelated key")
    _ = gate.handle(release, active: true, now: 40.4)
    try check(gate.handle(event("q", flags: [.command,.shift]), active: true, now: 40.5) == .pass,
              "different modifiers passed")
    try check(!gate.isArmed, "different modifiers cancel")

    gate.reset()
    _ = gate.handle(quit, active: true, now: 50)
    _ = gate.handle(release, active: true, now: 50.1)
    gate.reset() // native resign-active/resign-key notification
    try check(gate.handle(quit, active: true, now: 50.2) == .armed, "focus loss cancels")
    _ = gate.handle(release, active: true, now: 50.3)
    try check(gate.handle(quit, active: false, now: 50.4) == .pass, "inactive event passed")
    try check(!gate.isArmed, "inactive event cancels")
    try check(gate.handle(quit, active: true, now: 50.5) == .armed, "new first after activation")

    gate.reset()
    _ = gate.handle(quit, active: true, now: 60)
    _ = gate.handle(release, active: true, now: 60.1)
    gate.cancelArm() // UI hint timer
    try check(gate.handle(quit, active: true, now: 60.2) == .armed, "timer cancels confirmation")
    _ = gate.handle(release, active: true, now: 60.3)
    try check(gate.handle(quit, active: true, now: 59) == .armed, "clock rollback cannot confirm")
    print("Double press: physical release, <2s, repeat/other modifier/focus/timer reset, unrelated key passthrough: PASS")

    var intent = AxisExplicitQuitIntent()
    try check(intent.terminationReply == nil, "no deliberate request uses superclass")
    try check(intent.begin(), "first deliberate request")
    try check(intent.terminationReply == .terminateNow, "normal AppKit explicit exit")
    try check(!intent.begin(), "duplicate action ignored")
    print("Explicit-only AppKit termination reply and idempotent deliberate action: PASS")
  }
}
