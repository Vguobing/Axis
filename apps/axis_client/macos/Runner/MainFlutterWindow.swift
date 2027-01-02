import Cocoa
import CoreImage
import CryptoKit
import Darwin
#if !AXIS_CREDENTIAL_TEST
import FlutterMacOS
#endif
import Security

// Local-only presentation of an already verified, short-lived invitation.
// The caller owns authorization and expiry. This encoder accepts only bounded
// UTF-8 input, never performs I/O or logging and returns an in-memory PNG.
enum AxisPairingQR {
  static func render(_ text: String) -> Data? {
    let payload = Data(text.utf8)
    guard !payload.isEmpty, payload.count <= 2048,
          !payload.contains(0),
          let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
    filter.setValue(payload, forKey: "inputMessage")
    filter.setValue("M", forKey: "inputCorrectionLevel")
    guard let output = filter.outputImage, output.extent == output.extent.integral,
          output.extent.width == output.extent.height,
          output.extent.width >= 21, output.extent.width <= 177 else { return nil }
    let modules = Int(output.extent.width)
    // Four integral white modules on every edge; nearest-neighbor 8x raster.
    let scale = 8, border = 4
    let side = (modules + border * 2) * scale
    let context = CIContext(options: [.cacheIntermediates: false, .useSoftwareRenderer: true])
    guard let source = context.createCGImage(output, from: output.extent),
          let bitmap = CGContext(data: nil, width: side, height: side,
                                 bitsPerComponent: 8, bytesPerRow: side * 4,
                                 space: CGColorSpaceCreateDeviceRGB(),
                                 bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    bitmap.setFillColor(CGColor(gray: 1, alpha: 1))
    bitmap.fill(CGRect(x: 0, y: 0, width: side, height: side))
    bitmap.interpolationQuality = .none
    bitmap.setShouldAntialias(false)
    bitmap.draw(source, in: CGRect(x: border * scale, y: border * scale,
                                  width: modules * scale, height: modules * scale))
    guard let raster = bitmap.makeImage(),
          let png = NSBitmapImageRep(cgImage: raster).representation(using: .png, properties: [:]),
          !png.isEmpty, png.count <= 1024 * 1024 else { return nil }
    return png
  }
}

/// Owns only a read-only, app-scoped bookmark chosen by the user. Never
/// persists token text, never touches a runtime during launch, nor logs URLs.
enum AxisCredentialFileError: Error { case unsafe }
// A bounded diagnostic only. Never forward the underlying NSError, URL,
// bookmark bytes, token, or operating-system path to Flutter/UI.
enum AxisBookmarkFailure: String, Error {
  case create, resolve, stale, scope, path, file, storage, write
}


// Explicit consent in a separate native three-button dialog, not a hidden
// NSOpenPanel accessory. The first/default action never persists access.
enum AxisCredentialFileChoice: Equatable {
  case once, remember, cancel

  static func labels(english: Bool) -> [String] {
    english ? ["This connection only", "Choose and remember file", "Cancel"]
            : ["仅本次连接", "选择并记住文件", "取消"]
  }

  static func choice(_ response: NSApplication.ModalResponse) -> Self {
    switch response {
    case .alertFirstButtonReturn: return .once
    case .alertSecondButtonReturn: return .remember
    default: return .cancel
    }
  }
}

struct AxisCredentialBookmarkStore {
  private let directory: URL
  private var bookmarkURL: URL { directory.appendingPathComponent("local-admin.bookmark") }
  private var automaticScopeURL: URL { directory.appendingPathComponent("local-admin-auto-entry-v1") }
  static func digest(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }
  static func runtimeIdentity(_ token: String) -> String {
    HMAC<SHA256>.authenticationCode(for: Data("axis/runtime-identity/v1".utf8),
      using: SymmetricKey(data: Data(token.utf8))).map { String(format: "%02x", $0) }.joined()
  }
  static func automaticScopeKey(_ token: String, bookmark: String) -> SymmetricKey {
    // Ephemeral derivation from the exact authorized token, never persisted.
    SymmetricKey(data: Data(HMAC<SHA256>.authenticationCode(
      for: Data("axis/automatic-entry-key/v1\n\(bookmark)".utf8),
      using: SymmetricKey(data: Data(token.utf8)))))
  }
  struct AutomaticScope: Equatable {
    let bookmark: String, runtime: String, journal: String, seal: String
    static func hex(_ s: String) -> Bool {
      s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    var valid: Bool { Self.hex(bookmark) && Self.hex(runtime) && Self.hex(journal) && Self.hex(seal) }
    private static func transcript(_ bookmark: String, _ runtime: String, _ journal: String) -> Data {
      Data("axis/automatic-entry-scope/v1\nhttp://127.0.0.1:8788\n\(bookmark)\n\(runtime)\n\(journal)".utf8)
    }
    static func bound(bookmark: String, runtime: String, journal: String, key: SymmetricKey) -> Self {
      let seal = HMAC<SHA256>.authenticationCode(for: transcript(bookmark, runtime, journal), using: key)
        .map { String(format: "%02x", $0) }.joined()
      return Self(bookmark: bookmark, runtime: runtime, journal: journal, seal: seal)
    }
    func authentic(_ key: SymmetricKey) -> Bool {
      guard valid else { return false }
      let expected = Self.bound(bookmark: bookmark, runtime: runtime, journal: journal, key: key).seal
      // Equal-length fixed hex, constant-time content comparison.
      return zip(seal.utf8, expected.utf8).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }
    var encoded: Data { Data("1\n\(bookmark)\n\(runtime)\n\(journal)\n\(seal)\n".utf8) }
    static func parse(_ data: Data) -> Self? {
      guard let text = String(data: data, encoding: .utf8) else { return nil }
      let fields = text.components(separatedBy: "\n")
      guard fields.count == 6, fields[0] == "1", fields[5].isEmpty else { return nil }
      let value = Self(bookmark: fields[1], runtime: fields[2], journal: fields[3], seal: fields[4])
      return value.valid ? value : nil
    }
  }
  private static let maxBookmarkSize = 64 * 1024

  init(directory: URL? = nil) {
    let target = directory ?? FileManager.default.urls(for: .applicationSupportDirectory,
                                                       in: .userDomainMask)[0]
      .appendingPathComponent("Axis-Credentials-v1", isDirectory: true)
    // Standard system temporary/container aliases may canonically resolve
    // elsewhere; canonicalize the directory once, not chosen token files.
    self.directory = Self.canonicalFileParent(target) ?? target.standardizedFileURL
  }

  /// realpath preserves the physical macOS path (unlike Foundation's
  /// sometimes user-facing /var spelling). For not-yet-created container
  /// directories, resolve the nearest existing ancestor. Never canonicalize
  /// a selected file itself: final symlinks are rejected by O_NOFOLLOW.
  static func canonicalDirectory(_ url: URL) -> URL? {
    let path = url.path
    if let resolved = Darwin.realpath(path, nil) {
      defer { free(resolved) }
      return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
    }
    guard errno == ENOENT, path != "/" else { return nil }
    guard let parent = canonicalDirectory(url.deletingLastPathComponent()) else { return nil }
    return parent.appendingPathComponent(url.lastPathComponent, isDirectory: true)
  }

  static func canonicalFileParent(_ url: URL) -> URL? {
    canonicalDirectory(url.deletingLastPathComponent())?.appendingPathComponent(url.lastPathComponent)
  }

  // The descriptor checks apply before reading any bytes. O_NOFOLLOW and
  // fstat reject aliases, links and special files; F_GETPATH also rejects
  // traversal to a different canonical path after the user's selection.
  static func readPrivateFile(_ url: URL, maxSize: Int) throws -> Data {
    let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard fd >= 0 else { throw AxisCredentialFileError.unsafe }
    defer { _ = Darwin.close(fd) }
    var info = stat()
    guard Darwin.fstat(fd, &info) == 0,
          (info.st_mode & S_IFMT) == S_IFREG,
          (info.st_mode & 0o777) == 0o600,
          info.st_uid == geteuid(), info.st_nlink == 1,
          info.st_size > 0, info.st_size <= maxSize else {
      throw AxisCredentialFileError.unsafe
    }
    var path = [CChar](repeating: 0, count: Int(PATH_MAX))
    guard Darwin.fcntl(fd, F_GETPATH, &path) == 0 else { throw AxisCredentialFileError.unsafe }
    let actualPath = path.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    guard actualPath == url.path else { throw AxisCredentialFileError.unsafe }
    // Bounded reads even if the file grows after the metadata check.
    var data = Data()
    var chunk = [UInt8](repeating: 0, count: 4096)
    while true {
      let limit = min(chunk.count, maxSize + 1 - data.count)
      if limit <= 0 { throw AxisCredentialFileError.unsafe }
      let count = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, limit) }
      if count < 0 {
        if errno == EINTR { continue }
        throw AxisCredentialFileError.unsafe
      }
      if count == 0 { break }
      data.append(contentsOf: chunk.prefix(count))
    }
    guard !data.isEmpty, data.count <= maxSize else { throw AxisCredentialFileError.unsafe }
    return data
  }

  static func readToken(_ url: URL) throws -> String {
    var data = try readPrivateFile(url, maxSize: 128)
    // Host-generated 32-byte base64url secret (43 ASCII characters) plus
    // optional line ending. Reject other formats rather than reading a
    // different kind of chosen file as a credential.
    if data.last == 10 {
      data.removeLast()
      if data.last == 13 { data.removeLast() }
    }
    guard data.count == 43,
          data.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
                            (48...57).contains($0) || $0 == 45 || $0 == 95 }),
          let token = String(data: data, encoding: .utf8) else {
      throw AxisCredentialFileError.unsafe
    }
    return token
  }

  private func checkDirectory(create: Bool) throws {
    let fm = FileManager.default
    if create && !fm.fileExists(atPath: directory.path) {
      try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                             attributes: [.posixPermissions: 0o700])
    }
    var info = stat()
    // Do not chmod or replace anything unexpected in the container.
    guard Darwin.lstat(directory.path, &info) == 0,
          (info.st_mode & S_IFMT) == S_IFDIR,
          (info.st_mode & 0o777) == 0o700, info.st_uid == geteuid() else {
      throw AxisCredentialFileError.unsafe
    }
  }

  /// Status only: do not resolve/read the bookmark or either token file.
  /// A present but damaged file remains present until the person explicitly
  /// forgets or replaces it through the authorized selection flow.
  func bookmarkExists() throws -> Bool {
    var info = stat()
    if Darwin.lstat(directory.path, &info) != 0 {
      if errno == ENOENT { return false }
      throw AxisBookmarkFailure.storage
    }
    guard (info.st_mode & S_IFMT) == S_IFDIR,
          (info.st_mode & 0o777) == 0o700, info.st_uid == geteuid() else {
      throw AxisBookmarkFailure.storage
    }
    if Darwin.lstat(bookmarkURL.path, &info) == 0 { return true }
    if errno == ENOENT { return false }
    throw AxisBookmarkFailure.storage
  }

  var hasBookmark: Bool { (try? bookmarkExists()) == true }

  func save(_ bookmark: Data) throws {
    guard !bookmark.isEmpty, bookmark.count <= Self.maxBookmarkSize else { throw AxisCredentialFileError.unsafe }
    try checkDirectory(create: true)
    // Replacing even byte-identical bookmark access must never inherit an
    // earlier automatic connection scope. Explicit proof will bind it anew.
    guard clearAutomaticScope() else { throw AxisCredentialFileError.unsafe }
    try writePrivate(bookmark, to: bookmarkURL, maxSize: Self.maxBookmarkSize)
  }

  private func writePrivate(_ bookmark: Data, to destination: URL, maxSize: Int) throws {
    // Never write through a link or overwrite an unrelated/special file.
    // Stage the capability with mode 0600 from creation, then atomically
    // replace a capability previously written by this app.
    var info = stat()
    if Darwin.lstat(destination.path, &info) == 0 {
      _ = try Self.readPrivateFile(destination, maxSize: maxSize)
    } else if errno != ENOENT { throw AxisCredentialFileError.unsafe }
    let staged = directory.appendingPathComponent(".stage-" + UUID().uuidString)
    let fd = Darwin.open(staged.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw AxisCredentialFileError.unsafe }
    defer {
      _ = Darwin.close(fd)
      _ = Darwin.unlink(staged.path)
    }
    var offset = 0
    while offset < bookmark.count {
      let wrote = bookmark.withUnsafeBytes { bytes in
        Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bookmark.count - offset)
      }
      if wrote < 0 && errno == EINTR { continue }
      guard wrote > 0 else { throw AxisCredentialFileError.unsafe }
      offset += wrote
    }
    guard Darwin.fsync(fd) == 0,
          try Self.readPrivateFile(staged, maxSize: maxSize) == bookmark,
          Darwin.rename(staged.path, destination.path) == 0 else { throw AxisCredentialFileError.unsafe }
    let directoryFD = Darwin.open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard directoryFD >= 0 else { throw AxisCredentialFileError.unsafe }
    defer { _ = Darwin.close(directoryFD) }
    guard Darwin.fsync(directoryFD) == 0 else { throw AxisCredentialFileError.unsafe }
  }

  func forget() -> Bool {
    var info = stat()
    if Darwin.lstat(directory.path, &info) != 0 { return errno == ENOENT }
    guard (info.st_mode & S_IFMT) == S_IFDIR,
          (info.st_mode & 0o777) == 0o700, info.st_uid == geteuid() else { return false }
    // unlink only the single capability file, never the user token,
    // and never recursively remove a directory.
    let removed = Darwin.unlink(bookmarkURL.path) == 0 || errno == ENOENT
    // Even if scope cleanup fails, absent bookmark cannot authorize entry.
    return removed && clearAutomaticScope()
  }

  static func makeReadOnlyBookmark(_ chosen: URL) throws -> Data {
    do {
      return try chosen.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                                     includingResourceValuesForKeys: nil, relativeTo: nil)
    } catch { throw AxisBookmarkFailure.create }
  }

  private static func resolveBookmark(_ data: Data, expected: URL) throws -> URL {
    var stale = false
    let url: URL
    do {
      url = try URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                    relativeTo: nil, bookmarkDataIsStale: &stale)
    } catch { throw AxisBookmarkFailure.resolve }
    guard !stale else { throw AxisBookmarkFailure.stale }
    guard url.lastPathComponent == expected.lastPathComponent else { throw AxisBookmarkFailure.path }
    return url
  }

  private static func scopedToken(_ data: Data, expected: URL) throws -> String {
    let url = try resolveBookmark(data, expected: expected)
    guard url.startAccessingSecurityScopedResource() else { throw AxisBookmarkFailure.scope }
    defer { url.stopAccessingSecurityScopedResource() }
    guard canonicalFileParent(url)?.path == expected.path else { throw AxisBookmarkFailure.path }
    do { return try readToken(expected) } catch { throw AxisBookmarkFailure.file }
  }

  // Prove a bookmark can be resolved, scoped, and points at a safe token
  // file before persisting it after a verified connection.
  static func validate(_ data: Data, expected: URL) throws {
    _ = try scopedToken(data, expected: expected)
  }

  private func bookmarkData() throws -> Data? {
    guard try bookmarkExists() else { return nil }
    do { return try Self.readPrivateFile(bookmarkURL, maxSize: Self.maxBookmarkSize) }
    catch { throw AxisBookmarkFailure.storage }
  }

  func restoreWithDigest(expected: URL) throws -> (token: String, digest: String)? {
    guard let data = try bookmarkData() else { return nil }
    // Never silently delete a failed bookmark: the explicit forget or
    // replacement action belongs to the person using Axis.
    return (try Self.scopedToken(data, expected: expected), Self.digest(data))
  }

  func restore(expected: URL) throws -> String? { try restoreWithDigest(expected: expected)?.token }

  private func clearAutomaticScope() -> Bool {
    Darwin.unlink(automaticScopeURL.path) == 0 || errno == ENOENT
  }

  // Non-secret metadata ties a separately authenticated runtime and journal
  // to the exact previously authorized bookmark bytes. Missing, damaged or
  // legacy metadata cannot grant automatic entry. The domain-separated
  // HMAC seal prevents a metadata-only writer from choosing another journal.
  // Never store tokens or the derived signing key.
  private func automaticScope(for data: Data) -> AutomaticScope? {
    guard let raw = try? Self.readPrivateFile(automaticScopeURL, maxSize: 320),
          let scope = AutomaticScope.parse(raw), scope.bookmark == Self.digest(data) else { return nil }
    return scope
  }
  func automaticScope() -> AutomaticScope? {
    guard let data = try? bookmarkData() else { return nil }
    return automaticScope(for: data)
  }
  func bindAutomaticScope(_ scope: AutomaticScope) throws {
    try checkDirectory(create: false)
    guard scope.valid, let data = try bookmarkData(), Self.digest(data) == scope.bookmark else {
      throw AxisCredentialFileError.unsafe
    }
    // A different previously bound journal/runtime needs explicit new file
    // authorization (save() clears the binding); another click on a legacy
    // manual Connect may not silently replace a durable authority.
    var info = stat()
    if Darwin.lstat(automaticScopeURL.path, &info) == 0 {
      guard automaticScope(for: data) == scope else { throw AxisCredentialFileError.unsafe }
    } else if errno != ENOENT { throw AxisCredentialFileError.unsafe }
    try writePrivate(scope.encoded, to: automaticScopeURL, maxSize: 320)
  }
  func restoreAutomatic(expected: URL) throws -> (token: String, scope: AutomaticScope)? {
    guard let data = try bookmarkData(), let scope = automaticScope(for: data) else { return nil }
    let token = try Self.scopedToken(data, expected: expected)
    guard Self.runtimeIdentity(token) == scope.runtime,
          scope.authentic(Self.automaticScopeKey(token, bookmark: scope.bookmark)) else {
      throw AxisBookmarkFailure.path
    }
    return (token, scope)
  }

}


/// Durable metadata-only outbox. This is not an authorization mechanism: a
/// recovery receipt from the authenticated host is still authoritative.
enum AxisOutboxError: Error {
  case invalid, storage, conflict, full
}

struct AxisOutboxEntry {
  let requestId: String
  let canonical: Data
  static let maxBytes = 4096

  private enum Value {
    case text(String), integer(Int64)
    var text: String? { if case let .text(s) = self { return s }; return nil }
    var integer: Int64? { if case let .integer(n) = self { return n }; return nil }
    var object: Any {
      switch self { case let .text(s): return s; case let .integer(n): return n }
    }
  }

  // Narrow flat ASCII JSON grammar: no duplicate keys, escapes, nested
  // values, Booleans, floating-point numbers, arbitrary data or unknown keys.
  // Canonical output is stable regardless of harmless whitespace/key order.
  private struct Parser {
    let bytes: [UInt8]
    var i = 0
    mutating func skipSpace() {
      while i < bytes.count && [UInt8(9), 10, 13, 32].contains(bytes[i]) { i += 1 }
    }
    mutating func take(_ byte: UInt8) -> Bool {
      skipSpace()
      guard i < bytes.count && bytes[i] == byte else { return false }
      i += 1
      return true
    }
    mutating func string() throws -> String {
      guard take(34) else { throw AxisOutboxError.invalid }
      let start = i
      while i < bytes.count && bytes[i] != 34 {
        let b = bytes[i]
        guard b >= 32, b <= 126, b != 92 else { throw AxisOutboxError.invalid }
        i += 1
      }
      guard i < bytes.count else { throw AxisOutboxError.invalid }
      let value = String(decoding: bytes[start..<i], as: UTF8.self)
      i += 1
      return value
    }
    mutating func value() throws -> Value {
      skipSpace()
      if i < bytes.count && bytes[i] == 34 { return .text(try string()) }
      let start = i
      while i < bytes.count && (48...57).contains(bytes[i]) { i += 1 }
      guard i > start, i - start <= 16,
            i - start == 1 || bytes[start] != 48,
            let n = Int64(String(decoding: bytes[start..<i], as: UTF8.self)),
            n > 0, n <= 9_007_199_254_740_991 else { throw AxisOutboxError.invalid }
      return .integer(n)
    }
    mutating func parse() throws -> [String: Value] {
      guard take(123) else { throw AxisOutboxError.invalid }
      var fields: [String: Value] = [:]
      if !take(125) {
        while true {
          let key = try string()
          guard fields[key] == nil, fields.count < 12, take(58) else { throw AxisOutboxError.invalid }
          fields[key] = try value()
          if take(125) { break }
          guard take(44) else { throw AxisOutboxError.invalid }
        }
      }
      skipSpace()
      guard i == bytes.count else { throw AxisOutboxError.invalid }
      return fields
    }
  }

  static func lowerHex(_ value: String, count: Int) -> Bool {
    value.utf8.count == count &&
      value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }

  static func parse(_ string: String) throws -> AxisOutboxEntry {
    let bytes = Array(string.utf8)
    guard !bytes.isEmpty, bytes.count <= maxBytes else { throw AxisOutboxError.invalid }
    var parser = Parser(bytes: bytes)
    let fields = try parser.parse()
    guard fields["version"]?.integer == 1,
          let runtime = fields["runtimeId"]?.text, lowerHex(runtime, count: 64),
          let journal = fields["journalId"]?.text, lowerHex(journal, count: 64),
          fields["actorId"]?.text == "host-admin",
          let kind = fields["kind"]?.text,
          ["project", "session", "message", "demo_approval", "decision"].contains(kind),
          let target = fields["target"]?.text,
          let digest = fields["digest"]?.text, lowerHex(digest, count: 64),
          let request = fields["requestId"]?.text, lowerHex(request, count: 48),
          fields["createdAt"]?.integer != nil else { throw AxisOutboxError.invalid }
    if kind == "project" {
      guard target.isEmpty else { throw AxisOutboxError.invalid }
    } else {
      guard (1...128).contains(target.utf8.count),
            target.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                                    (97...122).contains($0) || $0 == 45 }) else { throw AxisOutboxError.invalid }
    }
    var keys: Set<String> = ["version", "runtimeId", "journalId", "actorId", "kind",
                             "target", "digest", "requestId", "createdAt"]
    if kind == "decision" {
      keys.formUnion(["revision", "choice"])
      guard fields["revision"]?.integer != nil,
            let choice = fields["choice"]?.text,
            ["approve", "reject"].contains(choice) else { throw AxisOutboxError.invalid }
    }
    guard Set(fields.keys) == keys else { throw AxisOutboxError.invalid }
    let data = try JSONSerialization.data(withJSONObject: fields.mapValues { $0.object }, options: [.sortedKeys])
    guard data.count <= maxBytes else { throw AxisOutboxError.invalid }
    return AxisOutboxEntry(requestId: request, canonical: data)
  }

  var fileName: String { requestId + ".json" }
  var json: String { String(decoding: canonical, as: UTF8.self) }
}

struct AxisMetadataOutboxStore {
  static let maxEntries = 128
  private let directory: URL

  init(directory: URL? = nil) {
    self.directory = directory ?? FileManager.default.urls(for: .applicationSupportDirectory,
                                                           in: .userDomainMask)[0]
      .appendingPathComponent("Axis-Outbox-v1", isDirectory: true)
  }

  /// Open a private, owned directory and verify the actual descriptor path.
  /// All subsequent operations are relative to this descriptor, not paths
  /// supplied by Dart. No symlink at the final storage directory is allowed.
  private func openDirectory() throws -> Int32 {
    let fm = FileManager.default
    let parent = directory.deletingLastPathComponent()
    if !fm.fileExists(atPath: parent.path) {
      // The sandbox's Application Support may not exist on first run.
      // Sync the newly-created parent entry before using it.
      try fm.createDirectory(at: parent, withIntermediateDirectories: true,
                             attributes: [.posixPermissions: 0o700])
      guard let grand = AxisCredentialBookmarkStore.canonicalDirectory(parent.deletingLastPathComponent())
      else { throw AxisOutboxError.storage }
      let holder = Darwin.open(grand.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      guard holder >= 0 else { throw AxisOutboxError.storage }
      defer { _ = Darwin.close(holder) }
      guard Darwin.fsync(holder) == 0 else { throw AxisOutboxError.storage }
    }
    guard let canonicalParent = AxisCredentialBookmarkStore.canonicalDirectory(parent)
    else { throw AxisOutboxError.storage }
    let parentFD = Darwin.open(canonicalParent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard parentFD >= 0 else { throw AxisOutboxError.storage }
    defer { _ = Darwin.close(parentFD) }
    let leaf = directory.lastPathComponent
    guard Darwin.mkdirat(parentFD, leaf, 0o700) == 0 || errno == EEXIST
    else { throw AxisOutboxError.storage }
    let fd = Darwin.openat(parentFD, leaf, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw AxisOutboxError.storage }
    do {
      var info = stat()
      guard Darwin.fstat(fd, &info) == 0,
            (info.st_mode & S_IFMT) == S_IFDIR,
            (info.st_mode & 0o777) == 0o700, info.st_uid == geteuid(),
            try descriptorPath(fd) == canonicalParent.appendingPathComponent(leaf).path,
            Darwin.fsync(parentFD) == 0 else { throw AxisOutboxError.storage }
      return fd
    } catch {
      _ = Darwin.close(fd)
      throw error
    }
  }

  private func descriptorPath(_ fd: Int32) throws -> String {
    var bytes = [CChar](repeating: 0, count: Int(PATH_MAX))
    guard Darwin.fcntl(fd, F_GETPATH, &bytes) == 0 else { throw AxisOutboxError.storage }
    return bytes.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
  }

  /// A directory flock is a cooperative cross-process lock, with a bounded
  /// wait. It needs no separately replaceable lock/PID file. All methods use
  /// independent directory descriptors and lock before scanning/mutating.
  /// It is not protection from an already-compromised same-UID process.
  private func locked<T>(_ operation: (Int32) throws -> T) throws -> T {
    let fd = try openDirectory()
    defer { _ = Darwin.close(fd) }
    for attempt in 0..<200 {
      if flock(fd, LOCK_EX | LOCK_NB) == 0 {
        defer { _ = flock(fd, LOCK_UN) }
        return try operation(fd)
      }
      guard errno == EWOULDBLOCK || errno == EINTR, attempt < 199 else {
        throw AxisOutboxError.storage
      }
      usleep(10_000)
    }
    throw AxisOutboxError.storage
  }

  private func read(_ fd: Int32, name: String) throws -> Data {
    let file = Darwin.openat(fd, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard file >= 0 else { throw AxisOutboxError.storage }
    defer { _ = Darwin.close(file) }
    var info = stat()
    guard Darwin.fstat(file, &info) == 0,
          (info.st_mode & S_IFMT) == S_IFREG,
          (info.st_mode & 0o777) == 0o600, info.st_uid == geteuid(), info.st_nlink == 1,
          info.st_size > 0, info.st_size <= AxisOutboxEntry.maxBytes,
          try descriptorPath(file) == (try descriptorPath(fd)) + "/" + name
    else { throw AxisOutboxError.storage }
    var data = Data()
    var bytes = [UInt8](repeating: 0, count: AxisOutboxEntry.maxBytes+1)
    while true {
      let limit = bytes.count - data.count
      guard limit > 0 else { throw AxisOutboxError.storage }
      let n = bytes.withUnsafeMutableBytes { Darwin.read(file, $0.baseAddress, limit) }
      if n < 0 && errno == EINTR { continue }
      guard n >= 0 else { throw AxisOutboxError.storage }
      if n == 0 { break }
      data.append(contentsOf: bytes.prefix(n))
    }
    guard !data.isEmpty, data.count <= AxisOutboxEntry.maxBytes else { throw AxisOutboxError.storage }
    return data
  }

  private func scan(_ fd: Int32) throws -> [String: AxisOutboxEntry] {
    let listing = Darwin.openat(fd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard listing >= 0 else { throw AxisOutboxError.storage }
    guard let stream = fdopendir(listing) else { _ = Darwin.close(listing); throw AxisOutboxError.storage }
    defer { _ = closedir(stream) }
    // Unexpected names, crash-staged files, malformed JSON and excess
    // entries always block operations. No auto-delete, prune or quarantine.
    var found: [String: AxisOutboxEntry] = [:]
    while true {
      errno = 0
      guard let item = readdir(stream) else {
        guard errno == 0 else { throw AxisOutboxError.storage }
        break
      }
      let name = withUnsafePointer(to: &item.pointee.d_name) {
        $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN)+1) { String(validatingUTF8: $0) }
      }
      guard let name = name else { throw AxisOutboxError.storage }
      if name == "." || name == ".." { continue }
      guard name.hasSuffix(".json") else { throw AxisOutboxError.storage }
      let request = String(name.dropLast(5))
      guard AxisOutboxEntry.lowerHex(request, count: 48), found.count < Self.maxEntries
      else { throw AxisOutboxError.storage }
      let data = try read(fd, name: name)
      guard let string = String(data: data, encoding: .utf8),
            let entry = try? AxisOutboxEntry.parse(string),
            entry.fileName == name, found[request] == nil
      else { throw AxisOutboxError.storage }
      found[request] = entry
    }
    return found
  }

  func list() throws -> [String] {
    try locked { fd in
      let found = try scan(fd)
      return found.values.sorted { $0.requestId < $1.requestId }.map { $0.json }
    }
  }

  func put(_ raw: String) throws -> Bool {
    let entry = try AxisOutboxEntry.parse(raw)
    return try locked { fd in
      let found = try scan(fd)
      if let previous = found[entry.requestId] {
        guard previous.canonical == entry.canonical else { throw AxisOutboxError.conflict }
        guard Darwin.fsync(fd) == 0 else { throw AxisOutboxError.storage }
        return true
      }
      guard found.count < Self.maxEntries else { throw AxisOutboxError.full }
      let stage = ".stage-" + UUID().uuidString.lowercased()
      let file = Darwin.openat(fd, stage, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
      guard file >= 0 else { throw AxisOutboxError.storage }
      var published = false
      defer {
        if !published {
          // Remove only our own unpublished stage (by inode), not any
          // unexpected object occupying this filename. A crash leaves the
          // stage untouched and blocks future operations for review.
          var live = stat(), original = stat()
          if Darwin.fstat(file, &original) == 0,
             Darwin.fstatat(fd, stage, &live, AT_SYMLINK_NOFOLLOW) == 0,
             live.st_dev == original.st_dev, live.st_ino == original.st_ino {
            _ = Darwin.unlinkat(fd, stage, 0)
            _ = Darwin.fsync(fd)
          }
        }
        _ = Darwin.close(file)
      }
      var offset = 0
      while offset < entry.canonical.count {
        let n = entry.canonical.withUnsafeBytes {
          Darwin.write(file, $0.baseAddress!.advanced(by: offset), entry.canonical.count-offset)
        }
        if n < 0 && errno == EINTR { continue }
        guard n > 0 else { throw AxisOutboxError.storage }
        offset += n
      }
      guard Darwin.fsync(file) == 0,
            try read(fd, name: stage) == entry.canonical else { throw AxisOutboxError.storage }
      // No overwrite even if a non-cooperating writer races this process.
      guard Darwin.renameatx_np(fd, stage, fd, entry.fileName, UInt32(RENAME_EXCL)) == 0
      else { throw AxisOutboxError.storage }
      published = true
      // Failure at this point is unknown durability: keep the published
      // entry, report failure to Dart, never signal that the POST may start.
      guard Darwin.fsync(fd) == 0 else { throw AxisOutboxError.storage }
      return true
    }
  }

  func remove(_ raw: String) throws -> Bool {
    let entry = try AxisOutboxEntry.parse(raw)
    return try locked { fd in
      let found = try scan(fd)
      if let stored = found[entry.requestId] {
        guard stored.canonical == entry.canonical else { throw AxisOutboxError.conflict }
        guard Darwin.unlinkat(fd, entry.fileName, 0) == 0 else { throw AxisOutboxError.storage }
      }
      // Also sync idempotent absent removes: a prior unlink may have
      // completed before its directory sync was acknowledged.
      guard Darwin.fsync(fd) == 0 else { throw AxisOutboxError.storage }
      return true
    }
  }
}


/// Non-sensitive desktop geometry only. This is a local visual preference,
/// not an outbox, credential store, host state or durable database.
struct AxisWorkspaceLayout {
  let leftWidth: Double
  let rightWidth: Double
  let leftOpen: Bool
  let rightOpen: Bool

  static let version = 1
  private static let schema: Set<String> = ["version", "leftWidth", "rightWidth", "leftOpen", "rightOpen"]

  // NSNumber bridges both numbers and Boolean values from Flutter and
  // UserDefaults. Check CFBoolean explicitly; never accept 1 for true or
  // true for a width.
  private static func finiteNumber(_ value: Any?) -> Double? {
    guard let number = value as? NSNumber,
          CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
    let n = number.doubleValue
    return n.isFinite ? n : nil
  }

  private static func boolean(_ value: Any?) -> Bool? {
    guard let number = value as? NSNumber,
          CFGetTypeID(number) == CFBooleanGetTypeID() else { return nil }
    return number.boolValue
  }

  static func parse(_ value: Any?) -> Self? {
    guard let fields = value as? [String: Any], Set(fields.keys) == schema,
          finiteNumber(fields["version"]) == Double(version),
          let left = finiteNumber(fields["leftWidth"]), (200...420).contains(left),
          let right = finiteNumber(fields["rightWidth"]), (250...480).contains(right),
          let leftOpen = boolean(fields["leftOpen"]), let rightOpen = boolean(fields["rightOpen"])
    else { return nil }
    return Self(leftWidth: left, rightWidth: right, leftOpen: leftOpen, rightOpen: rightOpen)
  }

  var dictionary: [String: Any] {
    ["version": Self.version, "leftWidth": leftWidth, "rightWidth": rightWidth,
     "leftOpen": leftOpen, "rightOpen": rightOpen]
  }
}

struct AxisWorkspaceLayoutPreferences {
  static let key = "axis.workspace.layout.v1"
  private let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) { self.defaults = defaults }

  func load() -> [String: Any]? {
    // Missing/corrupt/unknown-version preference is harmless: Flutter
    // chooses its default view. Nothing else is read or silently deleted.
    AxisWorkspaceLayout.parse(defaults.object(forKey: Self.key))?.dictionary
  }

  // New clients need an affirmative absence signal before choosing a
  // first-use layout. Never equate a corrupt/unknown-version value with nil.
  func loadEvidence() -> [String: Any] {
    guard let value = defaults.object(forKey: Self.key) else {
      return ["state": "absent"]
    }
    guard let layout = AxisWorkspaceLayout.parse(value) else {
      return ["state": "unavailable"]
    }
    return ["state": "saved", "layout": layout.dictionary]
  }

  func save(_ value: Any?) -> Bool {
    guard let layout = AxisWorkspaceLayout.parse(value) else { return false }
    defaults.set(layout.dictionary, forKey: Self.key)
    // Accepted by app-local UserDefaults, NOT a database/fsync or
    // power-loss durability promise; normal GUI preferences may be lost
    // if the process dies before the OS flushes them.
    return true
  }
}


/// Non-sensitive appearance metadata, independent from workspace layout,
/// credential bookmarks and host state.
struct AxisAppearancePreferences {
  static let key = "axis.appearance.v1"
  private let defaults: UserDefaults
  init(defaults: UserDefaults = .standard) { self.defaults = defaults }

  static func validate(_ value: Any?) -> [String: Any]? {
    guard let raw = value as? [String: Any],
          Set(raw.keys) == ["version", "theme", "english"],
          let version = raw["version"] as? NSNumber,
          CFGetTypeID(version) != CFBooleanGetTypeID(), version.doubleValue == 1,
          let theme = raw["theme"] as? String, ["dark", "light", "system"].contains(theme),
          let english = raw["english"] as? NSNumber,
          CFGetTypeID(english) == CFBooleanGetTypeID() else { return nil }
    return ["version": 1, "theme": theme, "english": english.boolValue]
  }

  func load() -> [String: Any]? {
    Self.validate(defaults.object(forKey: Self.key))
  }

  func save(_ value: Any?) -> Bool {
    guard let valid = Self.validate(value) else { return false }
    defaults.set(valid, forKey: Self.key)
    // UserDefaults accepted only; not a guarantee of an fsync or survival
    // across an abrupt process/system/power interruption.
    return true
  }
}

/// Keep the actual macOS window controls and native menu; only merge the
/// transparent titlebar with Flutter's toolbar. No global appearance setting.
@MainActor enum AxisWindowChrome {
  static func configure(_ window: NSWindow, theme: String) {
    window.styleMask.insert(.fullSizeContentView)
    window.titleVisibility = .hidden
    window.titlebarAppearsTransparent = true
    if #available(macOS 11.0, *) { window.titlebarSeparatorStyle = .none }
    updateTheme(window, theme: theme)
  }

  static func updateTheme(_ window: NSWindow, theme: String) {
    switch theme {
    case "light": window.appearance = NSAppearance(named: .aqua)
    case "dark": window.appearance = NSAppearance(named: .darkAqua)
    case "system": window.appearance = nil
    default: return
    }
    let dark = window.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    // Match AxisTheme surfaceContainerLow to avoid a flash/seam before the
    // Flutter frame is painted. The actual integrated surface is Flutter.
    window.backgroundColor = dark
      ? NSColor(srgbRed: 29.0/255, green: 32.0/255, blue: 34.0/255, alpha: 1)
      : NSColor(srgbRed: 244.0/255, green: 245.0/255, blue: 247.0/255, alpha: 1)
  }
}

#if !AXIS_CREDENTIAL_TEST
class MainFlutterWindow: NSWindow {
  private var buildInfoChannel: AxisBuildInfoChannel?
  private var pairingQRChannel: FlutterMethodChannel?
  private var localProjectPreviewChannel: AxisLocalProjectPreviewChannel?
  private var conversationExportChannel: AxisConversationExportChannel?
  private var nativeModelQAChannel: AxisNativeModelQAChannel?
  private var nativeLocalProviderBridge: AxisNativeLocalProviderFlutterBridge?
  private var credentialChannel: FlutterMethodChannel?
  private var workspaceLayoutChannel: FlutterMethodChannel?
  private var appearanceChannel: FlutterMethodChannel?
  private let appearancePreferences = AxisAppearancePreferences()
  private let workspaceLayoutPreferences = AxisWorkspaceLayoutPreferences()
  private var hostChannel: FlutterMethodChannel?
  private var outboxChannel: FlutterMethodChannel?
  private let outboxStore = AxisMetadataOutboxStore()
  private let outboxQueue = DispatchQueue(label: "axis.outbox.private", qos: .utility)
  private let rememberedCredential = AxisCredentialBookmarkStore()
  private var pendingBookmark: (data: Data, expected: URL)?
  private var pendingRememberRequested = false
  private var pendingAutomaticScope: (digest: String, runtime: String, key: SymmetricKey)?
  private var lastAutomaticBinding: AxisCredentialBookmarkStore.AutomaticScope?
  private var authorizationOutcome: (state: String, reason: String?)?

  private func authorizationStatus() -> [String: String] {
    // Keep a meaningful operation outcome until another explicit attempt.
    // Otherwise status is only metadata; it does not read a real token.
    if let outcome = authorizationOutcome, outcome.state != "saved", outcome.state != "none" {
      var status = ["state": outcome.state]
      if let reason = outcome.reason { status["reason"] = reason }
      return status
    }
    do { return ["state": try rememberedCredential.bookmarkExists() ? "saved" : "none"] }
    catch { return ["state": "restore_failed", "reason": AxisBookmarkFailure.storage.rawValue] }
  }

  private func discardPendingBookmark() {
    pendingBookmark = nil
    pendingRememberRequested = false
    pendingAutomaticScope = nil
  }

  private func automaticEntryAllowed(_ args: [String: Any]) -> Bool {
    Bundle.main.bundleIdentifier == "com.axis.local.axisClient" &&
      (args["endpoint"] as? String == "http://127.0.0.1:8788" ||
       args["endpoint"] as? String == "http://127.0.0.1:8788/") &&
      managedTokenURL(arguments: args) != nil
  }

  private func bindAutomaticScope(_ args: [String: Any]) {
    lastAutomaticBinding = nil
    guard automaticEntryAllowed(args), let pending = pendingAutomaticScope,
          let runtime = args["runtimeId"] as? String, runtime == pending.runtime,
          let journal = args["journalId"] as? String else { return }
    // A failure affects only the next automatic startup, not this successful
    // explicit connection. Never rewrite or delete the authorized bookmark.
    let scope = AxisCredentialBookmarkStore.AutomaticScope.bound(bookmark: pending.digest, runtime: runtime,
      journal: journal, key: pending.key)
    do {
      try rememberedCredential.bindAutomaticScope(scope)
      lastAutomaticBinding = scope
    } catch { /* Stay manual next startup. */ }
  }

  /// The credential file and port are sourced only from the signed,
  /// embedded host configuration, never from a Flutter-supplied path.
  private func managedTokenURL(arguments: [String: Any]) -> URL? {
    guard arguments["managed"] as? Bool == true,
          arguments["pairing"] as? Bool != true else { return nil }
    let helperURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/AxisHost.app", isDirectory: true)
    let expectedID = Bundle.main.bundleIdentifier == "com.axis.local.axisClient"
      ? "com.axis.local.hostHelper"
      : (Bundle.main.bundleIdentifier == "com.axis.local.hostLifecycleQA" ? "com.axis.local.hostHelperQA" : nil)
    guard let expectedID = expectedID, let helper = Bundle(url: helperURL),
          helper.bundleIdentifier == expectedID,
          let root = helper.object(forInfoDictionaryKey: "AxisRuntimePath") as? String,
          root.hasPrefix("/"),
          let port = helper.object(forInfoDictionaryKey: "AxisPort") as? Int,
          (1024...65535).contains(port),
          let endpoint = arguments["endpoint"] as? String,
          endpoint == "http://127.0.0.1:\(port)" || endpoint == "http://127.0.0.1:\(port)/"
    else { return nil }
    var outerCode: SecStaticCode?
    var innerCode: SecStaticCode?
    guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &outerCode) == errSecSuccess,
          SecStaticCodeCreateWithPath(helperURL as CFURL, [], &innerCode) == errSecSuccess,
          let outerCode = outerCode, let innerCode = innerCode,
          SecStaticCodeCheckValidity(outerCode, SecCSFlags(rawValue: kSecCSCheckNestedCode), nil) == errSecSuccess,
          SecStaticCodeCheckValidity(innerCode, [], nil) == errSecSuccess else { return nil }
    // Canonicalize only the configured directory's parent. The final
    // runtime leaf and token must not be followed through a symlink.
    let directory = URL(fileURLWithPath: root, isDirectory: true).standardizedFileURL
    return (AxisCredentialBookmarkStore.canonicalFileParent(directory) ?? directory).appendingPathComponent("admin-token")
  }

  override func awakeFromNib() {
    #if AXIS_LOCAL_PROJECT_PREVIEW_QA
    if let code = AxisLocalPreviewQA.provisionIfRequested() {
      print(code == 0 ? "QA public preview manifest committed; no GUI" : "QA public preview manifest refused")
      Darwin.exit(code)
    }
    #endif
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    // Keep the native window, traffic lights, resizing and system menu;
    // make the Flutter toolbar the single visible titlebar surface.
    #if AXIS_LOCAL_PROJECT_PREVIEW_QA
    AxisWindowChrome.configure(self, theme: "dark")
    #else
    AxisWindowChrome.configure(self, theme: (appearancePreferences.load()?["theme"] as? String) ?? "dark")
    #endif
    self.contentViewController = flutterViewController
    // Prefer a roomy three-column workspace; adapt to the current display.
    let visible = (self.screen ?? NSScreen.main)?.visibleFrame ?? windowFrame
    let w = min(CGFloat(1250), max(CGFloat(680), visible.width - 40))
    let h = min(CGFloat(820), max(CGFloat(500), visible.height - 60))
    let frame = NSRect(x: visible.midX - w / 2, y: visible.midY - h / 2, width: w, height: h)
    self.setFrame(frame, display: true)
    // Permit true responsive resizing down to a readable single-column
    // viewport, instead of allowing unusable zero-sized native windows.
    self.contentMinSize = NSSize(width: 390, height: 500)
    #if !AXIS_LOCAL_PROJECT_PREVIEW_QA
    RegisterGeneratedPlugins(registry: flutterViewController)
    #endif

    #if AXIS_LOCAL_PROJECT_PREVIEW_QA
    localProjectPreviewChannel = AxisLocalProjectPreviewChannel(window: self, messenger: flutterViewController.engine.binaryMessenger)
    self.title = "天枢 · 独立文件预览验证"
    super.awakeFromNib()
    return
    #else
    // This native channel remains unavailable unless the running task has
    // explicit selected-directory write entitlement AND the signed product
    // configuration enables export. No panel or file read occurs here.
    conversationExportChannel = AxisConversationExportChannel(
      window: self, messenger: flutterViewController.engine.binaryMessenger)
    localProjectPreviewChannel = AxisLocalProjectPreviewChannel(
      window: self, messenger: flutterViewController.engine.binaryMessenger)
    // Ordinary signed product has no dedicated QA profile; no token is selected/read.
    nativeModelQAChannel = AxisNativeModelQAChannel(window: self, messenger: flutterViewController.engine.binaryMessenger)
    // Default-off native metadata only; no ledger, vault or provider request.
    nativeLocalProviderBridge = AxisNativeLocalProviderFlutterBridge(window: self, messenger: flutterViewController.engine.binaryMessenger)

    // Explicit invocation only; no clipboard, files, network, cache or
    // diagnostics that could persist an invitation. Flutter owns visibility.
    buildInfoChannel?.dispose()
    buildInfoChannel = AxisBuildInfoChannel(messenger: flutterViewController.engine.binaryMessenger)
    let pairingQR = FlutterMethodChannel(name: "axis/remote-qr-render",
                                         binaryMessenger: flutterViewController.engine.binaryMessenger)
    pairingQRChannel = pairingQR
    pairingQR.setMethodCallHandler { call, result in
      guard call.method == "render" else { result(FlutterMethodNotImplemented); return }
      guard let payload = call.arguments as? String,
            let png = AxisPairingQR.render(payload) else {
        result(FlutterError(code: "qr_unavailable", message: nil, details: nil))
        return
      }
      result(FlutterStandardTypedData(bytes: png))
    }

    // Isolated channel: only validated, non-sensitive layout geometry can
    // reach this fixed app-sandbox preference. No user file/path access.
    let layout = FlutterMethodChannel(name: "axis/workspace-layout",
                                     binaryMessenger: flutterViewController.engine.binaryMessenger)
    workspaceLayoutChannel = layout
    layout.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(call.method == "save" ? false : nil)
        return
      }
      DispatchQueue.main.async {
        switch call.method {
        case "load":
          guard call.arguments == nil || call.arguments is NSNull else {
            result(nil)
            return
          }
          result(self.workspaceLayoutPreferences.load())
        case "loadEvidence":
          guard call.arguments == nil || call.arguments is NSNull else {
            result(["state": "unavailable"])
            return
          }
          result(self.workspaceLayoutPreferences.loadEvidence())
        case "save":
          result(self.workspaceLayoutPreferences.save(call.arguments))
        default:
          result(FlutterMethodNotImplemented)
        }
      }
    }

    let appearance = FlutterMethodChannel(name: "axis/appearance",
                                         binaryMessenger: flutterViewController.engine.binaryMessenger)
    appearanceChannel = appearance
    appearance.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(call.method == "save" ? false : nil); return }
      DispatchQueue.main.async {
        switch call.method {
        case "load":
          guard call.arguments == nil || call.arguments is NSNull else { result(nil); return }
          result(self.appearancePreferences.load())
        case "save":
          guard let value = AxisAppearancePreferences.validate(call.arguments),
                let theme = value["theme"] as? String else { result(false); return }
          AxisWindowChrome.updateTheme(self, theme: theme)
          result(self.appearancePreferences.save(value))
        default:
          result(FlutterMethodNotImplemented)
        }
      }
    }

    // Native secure prompt avoids the FlutterMacOS accessibility bridge's
    // text-editing crash. Bookmark persistence is opt-in and exact-file only.
    let channel = FlutterMethodChannel(name: "axis/credential",
                                       binaryMessenger: flutterViewController.engine.binaryMessenger)
    credentialChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(nil); return }
      let args = call.arguments as? [String: Any] ?? [:]
      DispatchQueue.main.async {
        switch call.method {
        case "rememberedStatus":
          // Compatibility status: metadata only, not a token read.
          result(self.rememberedCredential.hasBookmark)
        case "authorizationStatus":
          result(self.authorizationStatus())
        case "automaticEntryStatus":
          result(self.automaticEntryAllowed(args) && self.rememberedCredential.automaticScope() != nil)
        case "automaticEntryMatches":
          guard self.automaticEntryAllowed(args), let scope = self.rememberedCredential.automaticScope() else { result(false); return }
          result(scope == self.lastAutomaticBinding && scope.runtime == args["runtimeId"] as? String && scope.journal == args["journalId"] as? String)
        case "restoreAutomatic":
          guard self.automaticEntryAllowed(args), let expected = self.managedTokenURL(arguments: args) else { result(nil); return }
          do {
            guard let restored = try self.rememberedCredential.restoreAutomatic(expected: expected) else { result(nil); return }
            result(["token": restored.token, "runtimeId": restored.scope.runtime, "journalId": restored.scope.journal])
          } catch { result(nil) }
        case "restoreRemembered":
          self.discardPendingBookmark()
          guard let expected = self.managedTokenURL(arguments: args) else { result(nil); return }
          do {
            let restored = try self.rememberedCredential.restoreWithDigest(expected: expected)
            if let restored = restored {
              self.pendingAutomaticScope = (restored.digest, AxisCredentialBookmarkStore.runtimeIdentity(restored.token),
                AxisCredentialBookmarkStore.automaticScopeKey(restored.token, bookmark: restored.digest))
            }
            self.authorizationOutcome = (restored == nil ? "none" : "saved", nil)
            result(restored?.token)
          } catch {
            let failure = (error as? AxisBookmarkFailure) ?? .storage
            self.authorizationOutcome = ("restore_failed", failure.rawValue)
            result(nil)
          }
        case "discardRemembered":
          self.discardPendingBookmark()
          result(nil)
        case "forgetRemembered":
          self.discardPendingBookmark()
          self.lastAutomaticBinding = nil
          let forgotten = self.rememberedCredential.forget()
          self.authorizationOutcome = forgotten ? ("none", nil) : ("restore_failed", AxisBookmarkFailure.storage.rawValue)
          result(forgotten)
        case "commitRemembered":
          // Called only after authenticated host proof and snapshot. If the
          // user chose once-only, preserve any prior restore diagnostic.
          guard self.pendingRememberRequested else {
            defer { self.discardPendingBookmark() }
            self.bindAutomaticScope(args)
            if self.authorizationOutcome?.state != "restore_failed",
               self.authorizationOutcome?.state != "save_failed",
               !self.rememberedCredential.hasBookmark {
              self.authorizationOutcome = ("not_requested", nil)
            }
            result(true)
            return
          }
          defer { self.discardPendingBookmark() }
          guard let staged = self.pendingBookmark else {
            self.authorizationOutcome = ("save_failed", AxisBookmarkFailure.create.rawValue)
            result(false)
            return
          }
          do {
            try AxisCredentialBookmarkStore.validate(staged.data, expected: staged.expected)
          } catch {
            let failure = (error as? AxisBookmarkFailure) ?? .resolve
            self.authorizationOutcome = ("save_failed", failure.rawValue)
            result(false)
            return
          }
          do {
            try self.rememberedCredential.save(staged.data)
            self.bindAutomaticScope(args)
            self.authorizationOutcome = ("saved", nil)
            result(true)
          } catch {
            self.authorizationOutcome = ("save_failed", AxisBookmarkFailure.write.rawValue)
            result(false)
          }
        case "prompt":
          self.discardPendingBookmark()
          guard self.attachedSheet == nil else { result(nil); return }
          self.promptCredential(args: args, result: result)
        default:
          result(FlutterMethodNotImplemented)
        }
      }
    }
    // Dedicated sandbox-private metadata store. All filesystem work runs
    // off the UI thread; errors never expose paths, JSON, or file contents.
    let outbox = FlutterMethodChannel(name: "axis/outbox",
                                      binaryMessenger: flutterViewController.engine.binaryMessenger)
    outboxChannel = outbox
    outbox.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterError(code: "outbox_storage", message: "Local request recovery is unavailable.", details: nil))
        return
      }
      guard ["list", "put", "remove"].contains(call.method) else { result(FlutterMethodNotImplemented); return }
      let args = call.arguments as? [String: Any]
      if call.method == "list" {
        guard call.arguments == nil || call.arguments is NSNull || args?.isEmpty == true else {
          result(FlutterError(code: "outbox_invalid", message: "Invalid request metadata.", details: nil)); return
        }
      } else {
        guard args?.count == 1, let entry = args?["entry"] as? String,
              entry.utf8.count <= AxisOutboxEntry.maxBytes else {
          result(FlutterError(code: "outbox_invalid", message: "Invalid request metadata.", details: nil)); return
        }
      }
      self.outboxQueue.async {
        do {
          let output: Any
          switch call.method {
          case "list": output = try self.outboxStore.list()
          case "put": output = try self.outboxStore.put(args!["entry"] as! String)
          default: output = try self.outboxStore.remove(args!["entry"] as! String)
          }
          DispatchQueue.main.async { result(output) }
        } catch {
          let code: String
          switch error as? AxisOutboxError {
          case .invalid: code = "outbox_invalid"
          case .conflict: code = "outbox_conflict"
          case .full: code = "outbox_full"
          default: code = "outbox_storage"
          }
          DispatchQueue.main.async {
            result(FlutterError(code: code, message: "Local request recovery needs attention; no automatic clearing.", details: nil))
          }
        }
      }
    }

    // The sandboxed GUI requests launch of a separately packaged, fixed
    // local host app. It never runs node/shell itself or reads project tokens.
    let host = FlutterMethodChannel(name: "axis/local-host",
                                    binaryMessenger: flutterViewController.engine.binaryMessenger)
    hostChannel = host
    host.setMethodCallHandler { call, result in
      guard call.method == "launch" || call.method == "stop" else { result(FlutterMethodNotImplemented); return }
      let helperURL = Bundle.main.bundleURL
        .appendingPathComponent("Contents/Helpers/AxisHost.app", isDirectory: true)
      let expectedID = Bundle.main.bundleIdentifier == "com.axis.local.axisClient"
        ? "com.axis.local.hostHelper"
        : (Bundle.main.bundleIdentifier == "com.axis.local.hostLifecycleQA" ? "com.axis.local.hostHelperQA" : nil)
      guard let expectedID = expectedID,
            let helper = Bundle(url: helperURL),
            helper.bundleIdentifier == expectedID else {
        result(["state": "unavailable"]); return
      }
      // Validate the sealed app and nested helper. Local ad-hoc debug signatures
      // guard accidental changes, not a malicious same-user app replacement.
      var outerCode: SecStaticCode?
      var innerCode: SecStaticCode?
      guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &outerCode) == errSecSuccess,
            SecStaticCodeCreateWithPath(helperURL as CFURL, [], &innerCode) == errSecSuccess,
            let outerCode = outerCode, let innerCode = innerCode,
            SecStaticCodeCheckValidity(outerCode, SecCSFlags(rawValue: kSecCSCheckNestedCode), nil) == errSecSuccess,
            SecStaticCodeCheckValidity(innerCode, [], nil) == errSecSuccess else {
        result(["state": "invalid_helper"]); return
      }
      let configuration = NSWorkspace.OpenConfiguration()
      configuration.activates = call.method == "stop"
      configuration.arguments = call.method == "stop" ? ["--stop"] : []
      configuration.allowsRunningApplicationSubstitution = false
      configuration.createsNewApplicationInstance = false
      NSWorkspace.shared.openApplication(at: helperURL, configuration: configuration) { _, error in
        DispatchQueue.main.async {
          // Launch request completion is not proof that the host is ready.
          result(["state": error == nil ? "requested" : "launch_failed"])
        }
      }
    }
    super.awakeFromNib()
    #endif
  }

  private func promptCredential(args: [String: Any], result: @escaping FlutterResult) {
    let pairing = args["pairing"] as? Bool ?? false
    let english = args["english"] as? Bool ?? false
    let expected = managedTokenURL(arguments: args)
    let alert = NSAlert()
    alert.messageText = pairing
      ? (english ? "One-time pairing code" : "输入一次性配对码")
      : (english ? "Local admin token" : "输入本机管理员令牌")
    if pairing || expected == nil {
      alert.informativeText = english
        ? "For the local Axis host only. Not an OpenAI key or computer password."
        : "仅用于本机天枢主机，不是 OpenAI API Key 或电脑密码。"
    } else {
      alert.informativeText = english
        ? "Enter a local token, choose a file for this connection only, or explicitly remember a read-only authorization for future automatic connections to the same verified host and journal. Axis does not store token text."
        : "可以输入本机令牌，选择文件仅用于本次连接，或者主动选择并记住只读访问授权，以后启动时核验并自动连接同一主机和日志。天枢不保存令牌文本。"
    }
    let entry = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 330, height: 28))
    entry.placeholderString = english ? "Credential" : "令牌 / 配对码"
    alert.accessoryView = entry
    alert.addButton(withTitle: english ? "Connect" : "连接")
    alert.addButton(withTitle: english ? "Cancel" : "取消")
    if expected != nil {
      alert.addButton(withTitle: english ? "Choose local token file…" : "选择本机令牌文件…")
    }
    alert.window.initialFirstResponder = entry
    alert.beginSheetModal(for: self) { response in
      let value: String? = response == .alertFirstButtonReturn ? entry.stringValue : nil
      entry.stringValue = ""
      guard response == .alertThirdButtonReturn, let expected = expected else {
        result(value)
        return
      }
      DispatchQueue.main.async {
        // Use a dedicated consent question with a once-only default:
        // visibility is guaranteed by ordinary NSAlert buttons, not a
        // collapsible accessory in the system file-picker window.
        let consent = NSAlert()
        consent.messageText = english ? "How should Axis use this token file?" : "如何使用这个令牌文件？"
        consent.informativeText = english
          ? "Remembering allows future read-only access to just this file. Axis does not store the token text. You can forget authorization later."
          : "记住后，天枢在以后连接时可只读访问这个文件，不保存令牌文本。你可以随时取消记住。"
        let labels = AxisCredentialFileChoice.labels(english: english)
        consent.addButton(withTitle: labels[0]).keyEquivalent = "\r"
        consent.addButton(withTitle: labels[1]).keyEquivalent = ""
        consent.addButton(withTitle: labels[2]).keyEquivalent = "\u{1b}"
        consent.beginSheetModal(for: self) { decision in
          let choice = AxisCredentialFileChoice.choice(decision)
          guard choice != .cancel else { result(nil); return }
          DispatchQueue.main.async {
            self.selectTokenFile(args: args, expected: expected, english: english,
                                 requestedRemember: choice == .remember, result: result)
          }
        }
      }
    }
  }

  private func selectTokenFile(args: [String: Any], expected: URL, english: Bool,
                               requestedRemember: Bool, result: @escaping FlutterResult) {
    let panel = NSOpenPanel()
    panel.directoryURL = expected.deletingLastPathComponent()
    panel.canChooseFiles = true
    panel.canChooseDirectories = false
    panel.allowsMultipleSelection = false
    panel.resolvesAliases = false
    panel.showsHiddenFiles = true
    panel.message = requestedRemember
      ? (english
          ? "Choose this installation’s admin-token file to remember read-only access for future automatic connections to the same verified host and journal. Axis does not store token text."
          : "选择本安装的 admin-token 文件，授权天枢以后启动时只读访问此文件、核验并自动连接同一主机和日志。天枢不保存令牌文本。")
      : (english
          ? "Choose this installation’s admin-token file for this connection only."
          : "选择本安装的 admin-token 文件，仅用于本次连接。")
    panel.prompt = requestedRemember
      ? (english ? "Choose & remember" : "选择并记住")
      : (english ? "Choose once" : "仅本次选择")
    panel.beginSheetModal(for: self) { choice in
      guard choice == .OK, let chosen = panel.url else { result(nil); return }
      let didAccess = chosen.startAccessingSecurityScopedResource()
      defer { if didAccess { chosen.stopAccessingSecurityScopedResource() } }
      // Re-derive the sealed path after the OS grants access to this one file.
      guard let expected = self.managedTokenURL(arguments: args),
            AxisCredentialBookmarkStore.canonicalFileParent(chosen)?.path == expected.path else {
        result(FlutterError(code: "token_file", message: english ? "Please choose this Axis host’s admin-token file." : "请选择本天枢主机的 admin-token 文件。", details: nil))
        return
      }
      do {
        let token = try AxisCredentialBookmarkStore.readToken(expected)
        if requestedRemember {
          self.pendingRememberRequested = true
          do {
            let bookmark = try AxisCredentialBookmarkStore.makeReadOnlyBookmark(chosen)
            self.pendingBookmark = (data: bookmark, expected: expected)
            let digest = AxisCredentialBookmarkStore.digest(bookmark)
            self.pendingAutomaticScope = (digest, AxisCredentialBookmarkStore.runtimeIdentity(token),
              AxisCredentialBookmarkStore.automaticScopeKey(token, bookmark: digest))
          } catch {
            // Login still proceeds once; commit reports the bounded
            // creation failure after the host is authenticated.
            self.pendingBookmark = nil
          }
        }
        result(token)
      } catch {
        result(FlutterError(code: "token_file", message: english ? "Local token could not be read safely." : "无法安全读取本机令牌。", details: nil))
      }
    }
  }

}

#endif
