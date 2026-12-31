import Foundation

@main
struct PortableHostConfigurationTests {
  static func manifest(replacing: [String: String] = [:]) -> Data {
    let values = [
      "axis-portable-host-v1", "portable-release", "macos", "arm64", "13.5",
      "com.axis.local.axisClient", "com.axis.local.hostHelper", "TEST000001",
      String(repeating: "a", count: 40), "0.0.128", "128", "24.1.2",
      "Contents/MacOS/AxisNode", String(repeating: "b", count: 64), "1234",
      "Contents/Resources/host/host-manager.mjs", String(repeating: "c", count: 64),
      "Library/Application Support/com.axis.local.hostHelper/runtime"
    ]
    return Data(zip(AxisPortableHostManifest.fields, values).map {
      "\($0)=\(replacing[$0] ?? $1)"
    }.joined(separator: "\n").appending("\n").utf8)
  }

  static func deny(_ candidate: Data, _ pinned: Data, _ expected: AxisPortableHostConfigError) {
    do {
      _ = try AxisPortableHostManifest.syntheticFixture(candidate: candidate, expected: pinned)
      fatalError("unexpected acceptance")
    } catch let error as AxisPortableHostConfigError {
      precondition(error == expected)
    } catch { fatalError("unexpected error") }
  }
  static func main() throws {
    let fixed = manifest()
    let valid = try AxisPortableHostManifest.syntheticFixture(candidate: fixed, expected: fixed)
    precondition(valid.versionSequence == 128 && valid.nodeLength == 1234)
    let rejected: [(String,String)] = [
      ("format","axis-portable-host-v2"), ("channel","debug"), ("platform","ios"),
      ("architecture","x86_64"), ("minimum-os","11.0"), ("minimum-os","12.0"), ("minimum-os","13.4"), ("app-id","com.axis.local.other"),
      ("helper-id","com.axis.local.hostHelper.evil"), ("team","NOTSIGNED"),
      ("source",String(repeating: "A", count: 40)), ("version","0.0.0128"),
      ("build","0128"), ("build","129"), ("build","0"), ("build","1000000000"),
      ("node-version","25.1.0"), ("node-version","24.01.0"), ("node-version","24.1.2-beta"),
      ("node-path","/opt/homebrew/bin/node"), ("node-path","Contents/MacOS/../AxisNode"),
      ("node-path","Contents/MacOS/AxisNode/"), ("node-sha256","deadbeef"),
      ("node-length","0"), ("node-length","01234"), ("node-length","1073741825"),
      ("entry-path","Contents/Resources/host/../host-manager.mjs"),
      ("runtime-suffix","/Users/person/.axis-runtime"), ("runtime-suffix","Library/../runtime")
    ]
    for (key,value) in rejected { deny(manifest(replacing: [key:value]), fixed, .malformed) }
    for (key,value) in [
      ("team","TEST000002"), ("source",String(repeating:"d",count:40)),
      ("node-version","24.1.3"), ("node-sha256",String(repeating:"e",count:64)),
      ("node-length","1235"), ("closure-sha256",String(repeating:"f",count:64))
    ] { deny(manifest(replacing:[key:value]), fixed, .mismatch) }
    deny(fixed + Data("build=128\n".utf8), fixed, .malformed)
    deny(Data(fixed.dropLast()), fixed, .malformed)
    deny(Data([0xff]) + fixed, fixed, .malformed)
    deny(Data(repeating: 32, count: 4097), fixed, .malformed)
    deny(Data(String(decoding: fixed,as:UTF8.self).replacingOccurrences(of:"\n",with:"\r\n").utf8), fixed, .malformed)
    do {
      _ = try AxisPortableHostManifest.openProduction()
      fatalError("production unexpectedly enabled")
    } catch AxisPortableHostConfigError.unavailable {}
    print("PASS portable host manifest: valid canonical; 29 malformed; 6 mismatches; 5 encoding/shape; production unavailable")
  }
}
