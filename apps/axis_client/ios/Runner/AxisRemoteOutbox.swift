// Remote iOS metadata outbox. Authoritative receipt verification remains
// in Dart; this file never stores request text, token, invitation or model data.
import Foundation
import CoreFoundation
import Darwin
#if !AXIS_REMOTE_OUTBOX_TEST
import Flutter
#endif

enum AxisRemoteOutboxError: String, Error {
  case invalid = "outbox_invalid"
  case storage = "outbox_storage"
  case conflict = "outbox_conflict"
  case full = "outbox_full"
}

private func axisRemoteOutboxExact(_ pattern: String, _ value: String) -> Bool {
  guard let regex = try? NSRegularExpression(pattern: pattern),
        let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) else { return false }
  return match.range == NSRange(value.startIndex..., in: value)
}

struct AxisRemoteOutboxScope: Equatable {
  let endpoint: String, tlsFingerprint: String, runtimeId: String, journalId: String, actorId: String
  static let keys: Set<String> = ["endpoint", "tlsFingerprint", "runtimeId", "journalId", "actorId"]

  init(_ fields: [String: Any]) throws {
    guard Set(fields.keys) == Self.keys,
          let endpoint = fields["endpoint"] as? String,
          let tlsFingerprint = fields["tlsFingerprint"] as? String,
          let runtimeId = fields["runtimeId"] as? String,
          let journalId = fields["journalId"] as? String,
          let actorId = fields["actorId"] as? String,
          axisRemoteOutboxExact("remote-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", actorId)
    else { throw AxisRemoteOutboxError.invalid }
    // Reuse the exact private HTTPS scope validator; no loopback option.
    do {
      _ = try AxisPinnedRemoteScope(endpoint: endpoint, tlsFingerprint: tlsFingerprint,
                                   runtimeId: runtimeId, journalId: journalId)
    } catch { throw AxisRemoteOutboxError.invalid }
    self.endpoint = endpoint; self.tlsFingerprint = tlsFingerprint
    self.runtimeId = runtimeId; self.journalId = journalId; self.actorId = actorId
  }
}

struct AxisRemoteOutboxEntry {
  let requestId: String
  let scope: AxisRemoteOutboxScope
  let canonical: Data
  let fields: [String: Any]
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
      guard take(34) else { throw AxisRemoteOutboxError.invalid }
      let start = i
      while i < bytes.count && bytes[i] != 34 {
        let b = bytes[i]
        guard b >= 32, b <= 126, b != 92 else { throw AxisRemoteOutboxError.invalid }
        i += 1
      }
      guard i < bytes.count else { throw AxisRemoteOutboxError.invalid }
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
            n > 0, n <= 9_007_199_254_740_991 else { throw AxisRemoteOutboxError.invalid }
      return .integer(n)
    }
    mutating func parse() throws -> [String: Value] {
      guard take(123) else { throw AxisRemoteOutboxError.invalid }
      var fields: [String: Value] = [:]
      if !take(125) {
        while true {
          let key = try string()
          guard fields[key] == nil, fields.count < 14, take(58) else { throw AxisRemoteOutboxError.invalid }
          fields[key] = try value()
          if take(125) { break }
          guard take(44) else { throw AxisRemoteOutboxError.invalid }
        }
      }
      skipSpace()
      guard i == bytes.count else { throw AxisRemoteOutboxError.invalid }
      return fields
    }
  }

  static func lowerHex(_ value: String, count: Int) -> Bool {
    value.utf8.count == count && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }

  private static func positiveInteger(_ value: Any?) -> Int64? {
    guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
          ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(String(cString: n.objCType)),
          n.int64Value > 0, n.int64Value <= 9_007_199_254_740_991
    else { return nil }
    return n.int64Value
  }

  static func fromFields(_ raw: [String: Any]) throws -> AxisRemoteOutboxEntry {
    var expected = AxisRemoteOutboxScope.keys.union(["version", "kind", "target", "digest", "requestId", "createdAt"])
    guard positiveInteger(raw["version"]) == 1,
          let kind = raw["kind"] as? String, ["message", "decision"].contains(kind),
          let target = raw["target"] as? String, axisRemoteOutboxExact("[a-zA-Z0-9-]{1,128}", target),
          let digest = raw["digest"] as? String, lowerHex(digest, count: 64),
          let requestId = raw["requestId"] as? String, lowerHex(requestId, count: 48),
          let created = positiveInteger(raw["createdAt"])
    else { throw AxisRemoteOutboxError.invalid }
    let scope = try AxisRemoteOutboxScope(raw.filter { AxisRemoteOutboxScope.keys.contains($0.key) })
    var fields = raw
    fields["version"] = Int64(1); fields["createdAt"] = created
    if kind == "decision" {
      expected.formUnion(["revision", "choice"])
      guard let revision = positiveInteger(raw["revision"]),
            let choice = raw["choice"] as? String, ["approve", "reject"].contains(choice)
      else { throw AxisRemoteOutboxError.invalid }
      fields["revision"] = revision
    }
    guard Set(raw.keys) == expected else { throw AxisRemoteOutboxError.invalid }
    let canonical = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys, .withoutEscapingSlashes])
    guard canonical.count <= maxBytes else { throw AxisRemoteOutboxError.invalid }
    return AxisRemoteOutboxEntry(requestId: requestId, scope: scope, canonical: canonical, fields: fields)
  }

  static func parse(_ text: String) throws -> AxisRemoteOutboxEntry {
    let bytes = Array(text.utf8)
    guard !bytes.isEmpty, bytes.count <= maxBytes else { throw AxisRemoteOutboxError.invalid }
    var parser = Parser(bytes: bytes)
    let fields = try parser.parse()
    return try fromFields(fields.mapValues { $0.object })
  }

  var fileName: String { requestId + ".json" }
  var kind: String { fields["kind"] as! String }
  var target: String { fields["target"] as! String }
  func sameBinding(_ other: AxisRemoteOutboxEntry) -> Bool {
    // Logical request identity deliberately excludes creation time. Preserve
    // the original stored entry on idempotent put, never replace its metadata.
    let left = fields.filter { $0.key != "createdAt" }
    let right = other.fields.filter { $0.key != "createdAt" }
    return NSDictionary(dictionary: left).isEqual(to: right)
  }
}

struct AxisRemoteOutboxStore {
  static let maxEntries = 128
  private let directory: URL

  private let installProtection: (URL) throws -> Void
  private let verifyProtection: (URL) throws -> Void

  init() {
    directory = FileManager.default.urls(for: .applicationSupportDirectory,
                                          in: .userDomainMask)[0]
      .appendingPathComponent("Axis-Remote-Outbox-v1", isDirectory: true)
    installProtection = Self.protect
    verifyProtection = Self.verify
  }

#if AXIS_REMOTE_OUTBOX_TEST
  // Host tests may inject isolated fixture locations and protection failures;
  // neither this initializer nor the bypass closure exists in iOS release.
  init(testDirectory: URL, installProtection: @escaping (URL) throws -> Void = { _ in },
       verifyProtection: @escaping (URL) throws -> Void = { _ in }) {
    directory = testDirectory
    self.installProtection = installProtection
    self.verifyProtection = verifyProtection
  }
#endif

  private static func protect(_ url: URL) throws {
    try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
    var resource = URLResourceValues()
    resource.isExcludedFromBackup = true
    var path = url
    try path.setResourceValues(resource)
    try verify(url)
  }

  private static func verify(_ url: URL) throws {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    let fresh = URL(fileURLWithPath: url.path)
    guard attributes[.protectionKey] as? FileProtectionType == .complete,
          try fresh.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true
    else { throw AxisRemoteOutboxError.storage }
  }

  private func canonicalDirectory(_ url: URL) throws -> URL {
    guard let resolved = Darwin.realpath(url.path, nil) else { throw AxisRemoteOutboxError.storage }
    defer { free(resolved) }
    let path = URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
    var info = stat()
    guard Darwin.lstat(path.path, &info) == 0,
          (info.st_mode & S_IFMT) == S_IFDIR,
          info.st_uid == geteuid()
    else { throw AxisRemoteOutboxError.storage }
    return path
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
      let grand = try canonicalDirectory(parent.deletingLastPathComponent())
      let holder = Darwin.open(grand.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
      guard holder >= 0 else { throw AxisRemoteOutboxError.storage }
      defer { _ = Darwin.close(holder) }
      guard Darwin.fsync(holder) == 0 else { throw AxisRemoteOutboxError.storage }
    }
    let canonicalParent = try canonicalDirectory(parent)
    let parentFD = Darwin.open(canonicalParent.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard parentFD >= 0 else { throw AxisRemoteOutboxError.storage }
    defer { _ = Darwin.close(parentFD) }
    let leaf = directory.lastPathComponent
    let created = Darwin.mkdirat(parentFD, leaf, 0o700) == 0
    guard created || errno == EEXIST else { throw AxisRemoteOutboxError.storage }
    let fd = Darwin.openat(parentFD, leaf, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard fd >= 0 else { throw AxisRemoteOutboxError.storage }
    do {
      var info = stat()
      guard Darwin.fstat(fd, &info) == 0,
            (info.st_mode & S_IFMT) == S_IFDIR,
            (info.st_mode & 0o777) == 0o700, info.st_uid == geteuid(),
            try descriptorPath(fd) == canonicalParent.appendingPathComponent(leaf).path
      else { throw AxisRemoteOutboxError.storage }
      let actual = URL(fileURLWithPath: try descriptorPath(fd))
      // Set protection and exclusion only for freshly created storage; do not
      // silently repair an existing unprotected or corrupted directory.
      if created { try installProtection(actual) }
      try verifyProtection(actual)
      guard try descriptorPath(fd) == actual.path, Darwin.fsync(fd) == 0,
            Darwin.fsync(parentFD) == 0 else { throw AxisRemoteOutboxError.storage }
      return fd
    } catch {
      _ = Darwin.close(fd)
      throw error
    }
  }

  private func descriptorPath(_ fd: Int32) throws -> String {
    var bytes = [CChar](repeating: 0, count: Int(PATH_MAX))
    guard Darwin.fcntl(fd, F_GETPATH, &bytes) == 0 else { throw AxisRemoteOutboxError.storage }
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
        throw AxisRemoteOutboxError.storage
      }
      usleep(10_000)
    }
    throw AxisRemoteOutboxError.storage
  }

  private func read(_ fd: Int32, name: String) throws -> Data {
    let file = Darwin.openat(fd, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard file >= 0 else { throw AxisRemoteOutboxError.storage }
    defer { _ = Darwin.close(file) }
    var info = stat()
    guard Darwin.fstat(file, &info) == 0,
          (info.st_mode & S_IFMT) == S_IFREG,
          (info.st_mode & 0o777) == 0o600, info.st_uid == geteuid(), info.st_nlink == 1,
          info.st_size > 0, info.st_size <= AxisRemoteOutboxEntry.maxBytes,
          try descriptorPath(file) == (try descriptorPath(fd)) + "/" + name
    else { throw AxisRemoteOutboxError.storage }
    let actual = URL(fileURLWithPath: try descriptorPath(file))
    try verifyProtection(actual)
    guard try descriptorPath(file) == actual.path else { throw AxisRemoteOutboxError.storage }
    var data = Data()
    var bytes = [UInt8](repeating: 0, count: AxisRemoteOutboxEntry.maxBytes+1)
    while true {
      let limit = bytes.count - data.count
      guard limit > 0 else { throw AxisRemoteOutboxError.storage }
      let n = bytes.withUnsafeMutableBytes { Darwin.read(file, $0.baseAddress, limit) }
      if n < 0 && errno == EINTR { continue }
      guard n >= 0 else { throw AxisRemoteOutboxError.storage }
      if n == 0 { break }
      data.append(contentsOf: bytes.prefix(n))
    }
    guard !data.isEmpty, data.count <= AxisRemoteOutboxEntry.maxBytes else { throw AxisRemoteOutboxError.storage }
    return data
  }

  private func scan(_ fd: Int32) throws -> [String: AxisRemoteOutboxEntry] {
    let listing = Darwin.openat(fd, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard listing >= 0 else { throw AxisRemoteOutboxError.storage }
    guard let stream = fdopendir(listing) else { _ = Darwin.close(listing); throw AxisRemoteOutboxError.storage }
    defer { _ = closedir(stream) }
    // Unexpected names, crash-staged files, malformed JSON and excess
    // entries always block operations. No auto-delete, prune or quarantine.
    var found: [String: AxisRemoteOutboxEntry] = [:]
    while true {
      errno = 0
      guard let item = readdir(stream) else {
        guard errno == 0 else { throw AxisRemoteOutboxError.storage }
        break
      }
      let name = withUnsafePointer(to: &item.pointee.d_name) {
        $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN)+1) { String(validatingUTF8: $0) }
      }
      guard let name = name else { throw AxisRemoteOutboxError.storage }
      if name == "." || name == ".." { continue }
      guard name.hasSuffix(".json") else { throw AxisRemoteOutboxError.storage }
      let request = String(name.dropLast(5))
      guard AxisRemoteOutboxEntry.lowerHex(request, count: 48), found.count < Self.maxEntries
      else { throw AxisRemoteOutboxError.storage }
      let data = try read(fd, name: name)
      guard let string = String(data: data, encoding: .utf8),
            let entry = try? AxisRemoteOutboxEntry.parse(string),
            entry.fileName == name, found[request] == nil
      else { throw AxisRemoteOutboxError.storage }
      // A second key claiming the same pending kind/target in one scope is
      // not a valid outbox state. Never silently choose one on recovery.
      guard !found.values.contains(where: {
        $0.scope == entry.scope && $0.kind == entry.kind && $0.target == entry.target
      }) else { throw AxisRemoteOutboxError.storage }
      found[request] = entry
    }
    return found
  }

  private func requireScope(_ found: [String: AxisRemoteOutboxEntry], _ scope: AxisRemoteOutboxScope) throws {
    guard found.values.allSatisfy({ $0.scope == scope }) else { throw AxisRemoteOutboxError.conflict }
  }

  func list(scope: AxisRemoteOutboxScope) throws -> [[String: Any]] {
    try locked { fd in
      let found = try scan(fd)
      try requireScope(found, scope)
      return found.values.sorted { $0.requestId < $1.requestId }.map { $0.fields }
    }
  }

  func put(_ entry: AxisRemoteOutboxEntry) throws {
    try locked { fd in
      let found = try scan(fd)
      try requireScope(found, entry.scope)
      if let previous = found[entry.requestId] {
        guard previous.sameBinding(entry) else { throw AxisRemoteOutboxError.conflict }
        guard Darwin.fsync(fd) == 0 else { throw AxisRemoteOutboxError.storage }
        return
      }
      // Check under the same descriptor flock as publication: independent
      // coordinators cannot stage a second intent for the exact pending target.
      guard !found.values.contains(where: { $0.kind == entry.kind && $0.target == entry.target })
      else { throw AxisRemoteOutboxError.conflict }
      guard found.count < Self.maxEntries else { throw AxisRemoteOutboxError.full }
      let stage = ".stage-" + UUID().uuidString.lowercased()
      let file = Darwin.openat(fd, stage, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
      guard file >= 0 else { throw AxisRemoteOutboxError.storage }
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
      // No metadata bytes are written until protection/exclusion is verified.
      let actual = URL(fileURLWithPath: try descriptorPath(file))
      guard actual.path == (try descriptorPath(fd)) + "/" + stage else { throw AxisRemoteOutboxError.storage }
      try installProtection(actual)
      try verifyProtection(actual)
      guard try descriptorPath(file) == actual.path else { throw AxisRemoteOutboxError.storage }
      var offset = 0
      while offset < entry.canonical.count {
        let n = entry.canonical.withUnsafeBytes {
          Darwin.write(file, $0.baseAddress!.advanced(by: offset), entry.canonical.count-offset)
        }
        if n < 0 && errno == EINTR { continue }
        guard n > 0 else { throw AxisRemoteOutboxError.storage }
        offset += n
      }
      guard Darwin.fsync(file) == 0,
            try read(fd, name: stage) == entry.canonical else { throw AxisRemoteOutboxError.storage }
      // No overwrite even if a non-cooperating writer races this process.
      guard Darwin.renameatx_np(fd, stage, fd, entry.fileName, UInt32(RENAME_EXCL)) == 0
      else { throw AxisRemoteOutboxError.storage }
      published = true
      // Failure at this point is unknown durability: keep the published
      // entry, report failure to Dart, never signal that the POST may start.
      guard try read(fd, name: entry.fileName) == entry.canonical,
            Darwin.fsync(fd) == 0 else { throw AxisRemoteOutboxError.storage }
    }
  }

  func remove(_ entry: AxisRemoteOutboxEntry) throws {
    try locked { fd in
      let found = try scan(fd)
      try requireScope(found, entry.scope)
      if let stored = found[entry.requestId] {
        guard stored.canonical == entry.canonical else { throw AxisRemoteOutboxError.conflict }
        guard Darwin.unlinkat(fd, entry.fileName, 0) == 0 else { throw AxisRemoteOutboxError.storage }
      }
      // Also sync idempotent absent removes: a prior unlink may have
      // completed before its directory sync was acknowledged.
      guard Darwin.fsync(fd) == 0 else { throw AxisRemoteOutboxError.storage }
    }
  }
}


/// One registration owns one lifetime. Engine replacement never authorizes
/// old queued work; already-started durable I/O may finish but its late reply
/// is rejected without attempting to undo the mutation.
final class AxisRemoteOutboxLifetime: @unchecked Sendable {
  private let lock = NSLock()
  private var active = true
  var isActive: Bool {
    lock.lock(); defer { lock.unlock() }
    return active
  }
  func invalidate() {
    lock.lock(); defer { lock.unlock() }
    active = false
  }
}

#if !AXIS_REMOTE_OUTBOX_TEST
final class AxisRemoteOutboxChannel {
  private let channel: FlutterMethodChannel
  private let store = AxisRemoteOutboxStore()
  private let queue = DispatchQueue(label: "axis.remote-outbox.private", qos: .utility)
  private let lifetime = AxisRemoteOutboxLifetime()

  func dispose() {
    lifetime.invalidate()
    channel.setMethodCallHandler(nil)
  }

  private func reply(_ result: @escaping FlutterResult, value: Any? = nil,
                     error: AxisRemoteOutboxError? = nil) {
    // The UI messenger is answered only on main. Don't return a durable
    // success to an engine that has been replaced since I/O began.
    DispatchQueue.main.async {
      if !self.lifetime.isActive {
        result(FlutterError(code: AxisRemoteOutboxError.storage.rawValue, message: nil, details: nil))
      } else if let error {
        result(FlutterError(code: error.rawValue, message: nil, details: nil))
      } else {
        result(value)
      }
    }
  }

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "axis/remote-outbox", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self, self.lifetime.isActive else {
        result(FlutterError(code: AxisRemoteOutboxError.storage.rawValue, message: nil, details: nil)); return
      }
      guard ["list", "put", "remove"].contains(call.method) else { result(FlutterMethodNotImplemented); return }
      let method = call.method
      guard let args = call.arguments as? [String: Any],
            Set(args.keys) == [method == "list" ? "scope" : "entry"]
      else {
        result(FlutterError(code: AxisRemoteOutboxError.invalid.rawValue, message: nil, details: nil)); return
      }
      // Validate and freeze typed values before asynchronous file operations.
      do {
        if method == "list" {
          guard let raw = args["scope"] as? [String: Any] else { throw AxisRemoteOutboxError.invalid }
          let scope = try AxisRemoteOutboxScope(raw)
          self.queue.async {
            guard self.lifetime.isActive else { self.reply(result, error: .storage); return }
            do {
              let entries = try self.store.list(scope: scope)
              self.reply(result, value: entries)
            } catch {
              self.reply(result, error: error as? AxisRemoteOutboxError ?? .storage)
            }
          }
        } else {
          guard let raw = args["entry"] as? [String: Any] else { throw AxisRemoteOutboxError.invalid }
          let entry = try AxisRemoteOutboxEntry.fromFields(raw)
          self.queue.async {
            guard self.lifetime.isActive else { self.reply(result, error: .storage); return }
            do {
              if method == "put" { try self.store.put(entry) }
              else { try self.store.remove(entry) }
              self.reply(result)
            } catch {
              self.reply(result, error: error as? AxisRemoteOutboxError ?? .storage)
            }
          }
        }
      } catch {
        result(FlutterError(code: AxisRemoteOutboxError.invalid.rawValue, message: nil, details: nil))
      }
    }
  }
}
#endif
