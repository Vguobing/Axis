import Cocoa
import Vision

@main struct AxisPairingQRTest {
  static func main() throws {
    // Synthetic, expired fixture. Neither actual disk invite nor network.
    let fixture = #"{"v":1,"endpoint":"https://192.168.1.2:8789","tlsFingerprint":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa","runtimeId":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb","journalId":"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc","code":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA","expiresAt":1}"#
    precondition(AxisPairingQR.render("") == nil)
    precondition(AxisPairingQR.render(String(repeating: "a", count: 2049)) == nil)
    precondition(AxisPairingQR.render("a\u{0}b") == nil)
    guard let png = AxisPairingQR.render(fixture),
          let bitmap = NSBitmapImageRep(data: png),
          let image = bitmap.cgImage else { fatalError("synthetic QR rendering failed") }
    precondition(image.width == image.height && image.width <= 1536 && image.width % 8 == 0)
    // Verify every pixel of four full quiet modules, not just a margin in a screenshot.
    for x in 0..<image.width {
      for y in [0,1,15,31,image.height-32,image.height-1] {
        let c = bitmap.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
        precondition(c.redComponent > 0.98 && c.greenComponent > 0.98 && c.blueComponent > 0.98 && c.alphaComponent > 0.98)
      }
    }
    for y in 0..<image.height {
      for x in [0,1,15,31,image.width-32,image.width-1] {
        let c = bitmap.colorAt(x: x, y: y)!.usingColorSpace(.deviceRGB)!
        precondition(c.redComponent > 0.98 && c.greenComponent > 0.98 && c.blueComponent > 0.98 && c.alphaComponent > 0.98)
      }
    }
    let request = VNDetectBarcodesRequest()
    request.symbologies = [.qr]
    try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
    let observations = request.results ?? []
    precondition(observations.count == 1 && observations[0].payloadStringValue == fixture,
                 "synthetic QR decoded text does not equal original invitation bytes")
    // Optional, explicit visual QA output: the fixed expired synthetic
    // fixture only, never any actual code. Require a temporary directory.
    if let path = ProcessInfo.processInfo.environment["AXIS_QA_PAIRING_QR_DIR"] {
      let dir = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
      precondition(dir.path.hasPrefix("/tmp/") || dir.path.hasPrefix("/private/tmp/"))
      try png.write(to: dir.appendingPathComponent("expired-fixture.png"))
    }
    print("Pure local Mac CoreImage QR -> Vision exact synthetic invitation roundtrip, quiet zone and bounds: PASS")
  }
}
