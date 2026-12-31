import Foundation

// Pure metadata gate for a future separately built portable host. This file
// does not open paths, verify signatures, create a runtime or launch a process.
// A trusted package resolver and exact signed identity are separate gates.
enum AxisPortableHostConfigError: Error, Equatable {
  case unavailable, malformed, mismatch
}

struct AxisPortableHostManifest: Equatable {
  static let serviceID = "com.axis.local.hostHelper"
  static let appID = "com.axis.local.axisClient"
  static let executable = "Contents/MacOS/AxisNode"
  // Node 24 official prebuilt macOS arm64 requires macOS 13.5.
  // This is the host floor, not a statement that the GUI cannot open on 12.0.
  static let minimumHostOS = "13.5"
  static let entry = "Contents/Resources/host/host-manager.mjs"
  static let runtimeSuffix = "Library/Application Support/com.axis.local.hostHelper/runtime"
  static let fields = ["format", "channel", "platform", "architecture", "minimum-os",
    "app-id", "helper-id", "team", "source", "version", "build", "node-version",
    "node-path", "node-sha256", "node-length", "entry-path", "closure-sha256", "runtime-suffix"]

  let values: [String]
  let versionSequence: UInt32
  let nodeLength: UInt64

  private static func matches(_ s: String, _ pattern: String) -> Bool {
    s.range(of: pattern, options: .regularExpression) == s.startIndex..<s.endIndex
  }
  private static func integer<T: FixedWidthInteger & UnsignedInteger>(_ s: String, max: T) -> T? {
    guard matches(s, "[1-9][0-9]*"), let n = T(s), n <= max else { return nil }
    return n
  }
  private init(canonical data: Data) throws {
    guard data.count <= 4096, !data.isEmpty,
          data.allSatisfy({ $0 == 10 || (32...126).contains($0) }),
          let str = String(data: data, encoding: .ascii), str.hasSuffix("\n")
    else { throw AxisPortableHostConfigError.malformed }
    let rows = str.dropLast().split(separator: "\n", omittingEmptySubsequences: false)
    guard rows.count == Self.fields.count else { throw AxisPortableHostConfigError.malformed }
    var parsed: [String] = []
    for (index, row) in rows.enumerated() {
      let prefix = Self.fields[index] + "="
      guard row.hasPrefix(prefix) else { throw AxisPortableHostConfigError.malformed }
      parsed.append(String(row.dropFirst(prefix.count)))
    }
    guard parsed[0] == "axis-portable-host-v1", parsed[1] == "portable-release",
      parsed[2] == "macos", parsed[3] == "arm64", parsed[4] == Self.minimumHostOS,
      parsed[5] == Self.appID, parsed[6] == Self.serviceID,
      Self.matches(parsed[7], "[A-Z0-9]{10}"), Self.matches(parsed[8], "[0-9a-f]{40}"),
      let build: UInt32 = Self.integer(parsed[10], max: 999_999_999),
      parsed[9] == "0.0.\(build)",
      Self.matches(parsed[11], "24\\.(0|[1-9][0-9]{0,3})\\.(0|[1-9][0-9]{0,3})"),
      parsed[12] == Self.executable, Self.matches(parsed[13], "[0-9a-f]{64}"),
      let length: UInt64 = Self.integer(parsed[14], max: 1_073_741_824),
      parsed[15] == Self.entry, Self.matches(parsed[16], "[0-9a-f]{64}"),
      parsed[17] == Self.runtimeSuffix
    else { throw AxisPortableHostConfigError.malformed }
    values = parsed
    versionSequence = build
    nodeLength = length
  }

  // Shape parsing only. This value is never execution authority. The shared
  // resolver must authenticate the exact bytes and bind the final artifacts.
  static func parseUntrustedCanonical(_ data: Data) throws -> Self {
    try Self(canonical: data)
  }

  // The real build deliberately exposes no caller-supplied trust override.
  // Parsing a manifest is not authentication of a package or OS identity.
  static func openProduction() throws -> Self {
    throw AxisPortableHostConfigError.unavailable
  }

#if AXIS_PORTABLE_HOST_CONFIG_TEST
  // A test-only caller supplies two *synthetic* canonical manifests. This
  // does not establish provenance and must never be linked in a real launcher.
  static func syntheticFixture(candidate: Data, expected: Data) throws -> Self {
    let actual = try Self(canonical: candidate)
    let pinned = try Self(canonical: expected)
    guard actual == pinned, candidate == expected else { throw AxisPortableHostConfigError.mismatch }
    return actual
  }
#endif
}
