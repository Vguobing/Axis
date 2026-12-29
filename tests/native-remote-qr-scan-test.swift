import Foundation

@main struct AxisQRScanTests {
  static func main() {
    var gate = AxisQRScanGate()
    let a = gate.begin()!
    precondition(gate.accepts(a))
    precondition(gate.begin() == nil) // only one explicit scan
    precondition(!gate.finish(UUID()))
    precondition(gate.finish(a)) // success, user cancel, timeout, or dispose
    precondition(!gate.finish(a))
    let b = gate.begin()!
    precondition(b != a)
    precondition(!gate.accepts(a))
    precondition(!gate.finish(a)) // old camera result cannot end a new scan
    precondition(gate.accepts(b))
    precondition(gate.finish(b))
    precondition(gate.active == nil)
    print("QR operation gate: single-flight, exact generation, stale/duplicate cancellation ignored PASS")
    for operation in [true, false] {
      for app in [true, false] {
        for scene in [true, false] {
          precondition(AxisQRScanVisibility.allowsPreview(operation: operation,
            appActive: app, sceneActive: scene) == (operation && app && scene))
        }
      }
    }
    print("QR preview policy: live operation and active app/scene required PASS")

    let cases: [(String?, Bool)] = [
      (nil, false), ("", false), ("{}", true),
      (String(repeating: "a", count: 2048), true),
      (String(repeating: "a", count: 2049), false),
      (String(repeating: "界", count: 683), false),
      ("abc\n123", false), ("\u{0}", false), ("a\u{7f}z", false)
    ]
    for (raw, allowed) in cases {
      precondition((AxisQRScanText.valid(raw) != nil) == allowed)
    }
    precondition(AxisQRScanText.valid("{\"synthetic\":true}") == "{\"synthetic\":true}")
    print("QR metadata payload: exact value, UTF-8 byte cap, no raw controls PASS")
  }
}
