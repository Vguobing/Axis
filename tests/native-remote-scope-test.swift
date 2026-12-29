import Foundation

// Pure schema boundary test, no request/socket, no actual credential or host.
@main struct AxisNativeRemoteScopeTest {
  static func make(_ endpoint: String, pin: String = String(repeating:"a",count:64),
                   runtime: String = String(repeating:"b",count:64),
                   journal: String = String(repeating:"c",count:64),
                   allowTestLoopback: Bool = false) throws -> AxisPinnedRemoteScope {
    try AxisPinnedRemoteScope(endpoint: endpoint, tlsFingerprint: pin, runtimeId: runtime,
                              journalId: journal, allowTestLoopback: allowTestLoopback)
  }
  static func denied(_ body: () throws -> AxisPinnedRemoteScope, _ label: String) {
    do { _ = try body(); fatalError("Unacceptable native scope accepted: \(label)") }
    catch { /* expected fail closed */ }
  }
  // Structural DER-only fixtures; no signature or credential. Real TLS
  // authentication is separately tested with actually signed certificates.
  static func tlv(_ tag: UInt8, _ body: [UInt8]) -> [UInt8] {
    if body.count < 128 { return [tag, UInt8(body.count)] + body }
    if body.count <= 255 { return [tag, 0x81, UInt8(body.count)] + body }
    return [tag, 0x82, UInt8(body.count >> 8), UInt8(body.count & 255)] + body
  }
  static func ext(_ oid: [UInt8], _ body: [UInt8]) -> [UInt8] {
    tlv(0x30, tlv(0x06, oid) + tlv(0x04, body))
  }
  static func der(names: [[UInt8]] = [tlv(0x87, [192,168,10,20])],
                  eku: [[UInt8]]? = [[0x2b,0x06,0x01,0x05,0x05,0x07,0x03,0x01]],
                  duplicate: Bool = false, duplicateEKU: Bool = false, start: String = "261229000000Z",
                  stop: String = "261230000000Z") -> Data {
    let san = ext([0x55,0x1d,0x11], tlv(0x30, names.flatMap { $0 }))
    var extensions = san
    if duplicate { extensions += san }
    if let eku {
      let extensionBytes = ext([0x55,0x1d,0x25], tlv(0x30, eku.flatMap { tlv(0x06, $0) }))
      extensions += extensionBytes
      if duplicateEKU { extensions += extensionBytes }
    }
    let tbs = tlv(0xa0, tlv(0x02,[2])) + tlv(0x02,[1]) + tlv(0x30,[]) + tlv(0x30,[]) +
      tlv(0x30, tlv(0x17,Array(start.utf8)) + tlv(0x17,Array(stop.utf8))) +
      tlv(0x30,[]) + tlv(0x30,[]) + tlv(0xa3,tlv(0x30,extensions))
    return Data(tlv(0x30,tlv(0x30,tbs) + tlv(0x30,[]) + tlv(0x03,[0])))
  }
  static func main() throws {
    for value in ["https://10.1.2.3:1024", "https://172.16.0.1:8789", "https://172.31.255.254:65535", "https://192.168.10.20:8789"] {
      _ = try make(value)
    }
    let malformed = [
      "http://192.168.10.20:8789", "https://192.168.10.20", "https://192.168.10.20:443",
      "https://192.168.10.20:65536", "https://192.168.10.020:8789", "https://192.168.10.20:08789",
      "https://0xc0a80a14:8789", "https://3232238100:8789", "https://192.168.10.256:8789",
      "https://172.15.1.1:8789", "https://172.32.1.1:8789", "https://8.8.8.8:8789", "https://0.0.0.0:8789",
      "https://[::1]:8789", "https://localhost:8789", "https://127.0.0.1:8789", "https://127.0.0.2:8789",
      "https://example.test:8789", "https://user@192.168.10.20:8789", "https://192.168.10.20:8789/",
      "https://192.168.10.20:8789?x=1", "https://192.168.10.20:8789#x", "https://192.168.10.20:8789\n",
      " https://192.168.10.20:8789", "https://192.168.10.20:8789\\x", "HTTPS://192.168.10.20:8789",
    ]
    for (i, value) in malformed.enumerated() { denied({ try make(value) }, "endpoint \(i)") }
    denied({ try make("https://127.0.0.2:8789", allowTestLoopback:true) }, "alternate loopback")
    _ = try make("https://127.0.0.1:12345", allowTestLoopback:true)
    denied({ try make("https://192.168.10.20:8789",pin:String(repeating:"A",count:64)) }, "uppercase pin")
    denied({ try make("https://192.168.10.20:8789",runtime:String(repeating:"b",count:63)) }, "short runtime")
    denied({ try make("https://192.168.10.20:8789",journal:"not-hex") }, "invalid journal")
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let now = calendar.date(from: DateComponents(year: 2026,month: 12,day: 29,hour: 12))!
    let good = der()
    precondition(AxisPinnedRemoteDER.allows(good,host:"192.168.10.20",now:now))
    let malformedDER = [
      Data(), Data([0x30,0x80,0,0]), Data([0x30,0x81,0]), Data([0x30,0x82,0xff,0xff,0]),
      good + Data([0]), der(names:[tlv(0x82,Array("192.168.10.20".utf8))]),
      der(names:[tlv(0x87,[192,168,10,21])]),
      der(names:[tlv(0x87,[192,168,10,20]),tlv(0x87,[192,168,10,20])]),
      der(duplicate:true), der(duplicateEKU:true), der(eku:nil), der(eku:[]),
      der(eku:[[0x2b,0x06,0x01,0x05,0x05,0x07,0x03,0x02]]),
      der(eku:[[0x2b,0x06,0x01,0x05,0x05,0x07,0x03,0x01],[0x2b,0x06,0x01,0x05,0x05,0x07,0x03,0x01]]),
      der(eku:[[0x80,0x2b,0x06,0x01,0x05,0x05,0x07,0x03,0x01]]),
      der(start:"261230000000Z",stop:"261231000000Z"), der(start:"261228000000Z",stop:"261229000000Z"),
      der(start:"261229246000Z"), der(start:"261229000000+00"),
    ]
    for item in malformedDER { precondition(!AxisPinnedRemoteDER.allows(item,host:"192.168.10.20",now:now)) }
    print("Native exact HTTPS scope, private IPv4, bounded DER SAN/EKU/lifetime schema: PASS")
  }
}
