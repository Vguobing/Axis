import Foundation
import Darwin

@main struct AxisRemoteOutboxTest {
  static let actor = "remote-01234567-89ab-4cde-8fab-0123456789ab"
  static let scopeFields: [String: Any] = [
    "endpoint": "https://192.168.20.9:8789",
    "tlsFingerprint": String(repeating: "a", count: 64),
    "runtimeId": String(repeating: "b", count: 64),
    "journalId": String(repeating: "c", count: 64),
    "actorId": actor,
  ]
  static func fields(_ id: String = String(repeating: "d", count: 48),
                     decision: Bool = false) -> [String: Any] {
    var value = scopeFields
    value["version"] = 1; value["kind"] = decision ? "decision" : "message"
    value["target"] = "synthetic-one"; value["digest"] = String(repeating: "e", count: 64)
    value["requestId"] = id; value["createdAt"] = 1700000000000
    if decision { value["revision"] = 1; value["choice"] = "reject" }
    return value
  }

  static func denied(_ expected: AxisRemoteOutboxError? = nil, _ block: () throws -> Void) {
    do { try block(); fatalError("unexpected metadata operation accepted") }
    catch {
      if let expected { precondition(error as? AxisRemoteOutboxError == expected) }
    }
  }

  static func check(_ condition: @autoclosure () throws -> Bool, line: UInt = #line) throws {
    let passed = try condition()
    precondition(passed, "fixture assertion failed at line \(line)")
  }

  static func equal(_ lhs: [String: Any], _ rhs: [String: Any]) -> Bool {
    NSDictionary(dictionary: lhs).isEqual(to: rhs)
  }

  static func newFolder(_ root: URL, _ name: String) -> URL {
    root.appendingPathComponent(name, isDirectory: true)
  }

  static func write(_ folder: URL, _ name: String, _ bytes: Data) throws {
    let file = folder.appendingPathComponent(name)
    try bytes.write(to: file)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
  }

  static func main() throws {
    let lifetime = AxisRemoteOutboxLifetime()
    precondition(lifetime.isActive)
    lifetime.invalidate(); lifetime.invalidate()
    precondition(!lifetime.isActive)
    precondition(AxisRemoteOutboxLifetime().isActive)
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("axis-remote-outbox-fixture-" + UUID().uuidString)
    try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: root) }
    let scope = try AxisRemoteOutboxScope(scopeFields)
    let entry = try AxisRemoteOutboxEntry.fromFields(fields())
    let decision = try AxisRemoteOutboxEntry.fromFields(fields(String(repeating: "f", count: 48), decision: true))
    precondition(entry.scope == scope)
    try check(try AxisRemoteOutboxEntry.parse(String(decoding: entry.canonical, as: UTF8.self)).canonical == entry.canonical)

    // Strict input types and exact metadata schema; no token or message text.
    for (key, value) in [
      ("token", "not-stored"), ("body", "never-store-this"), ("extra", 1),
      ("createdAt", true), ("createdAt", 1.0), ("createdAt", 0),
      ("createdAt", Int64(9_007_199_254_740_992)), ("version", 2),
      ("version", true), ("kind", "project"), ("digest", "bad"),
      ("requestId", String(repeating: "D", count: 48)), ("target", "../outside"),
      ("actorId", "host-admin"), ("endpoint", "https://127.0.0.1:8789"),
      ("endpoint", "https://192.168.20.09:8789"), ("choice", "reject"),
    ] as [(String, Any)] {
      var malformed = fields(); malformed[key] = value
      denied(.invalid) { _ = try AxisRemoteOutboxEntry.fromFields(malformed) }
    }
    var malformedDecision = fields(String(repeating: "f", count: 48), decision: true)
    malformedDecision["revision"] = 1.5
    denied(.invalid) { _ = try AxisRemoteOutboxEntry.fromFields(malformedDecision) }
    let canonical = String(decoding: entry.canonical, as: UTF8.self)
    let duplicate = String(canonical.dropLast()) + ",\"kind\":\"message\"}"
    for text in [duplicate, canonical + "x", canonical.replacingOccurrences(of: "\"version\":1", with: "\"version\":1.0"), "{}", String(repeating: "x", count: 4097)] {
      denied(.invalid) { _ = try AxisRemoteOutboxEntry.parse(text) }
    }

    // Install policy occurs before any payload is present and existing reads
    // must verify both directory and each file. The fake fixture records names.
    let folder = newFolder(root, "primary")
    var protected = Set<String>()
    let store = AxisRemoteOutboxStore(testDirectory: folder, installProtection: { url in
      if url.lastPathComponent.hasPrefix(".stage-") {
        let attrs = try fm.attributesOfItem(atPath: url.path)
        precondition((attrs[.size] as? NSNumber)?.intValue == 0)
      }
      protected.insert(url.lastPathComponent)
    }, verifyProtection: { url in
      // Simulate same-volume rename retaining protection.
      if url.pathExtension != "json" && !protected.contains(url.lastPathComponent) {
        throw AxisRemoteOutboxError.storage
      }
    })
    FileHandle.standardError.write(Data("schema and strict input PASS\n".utf8))
    try check(try store.list(scope: scope).isEmpty)
    FileHandle.standardError.write(Data("empty scope list PASS\n".utf8))
    try store.put(entry); try store.put(decision)
    FileHandle.standardError.write(Data("protected staging PASS\n".utf8))
    let reopened = AxisRemoteOutboxStore(testDirectory: folder)
    let records = try reopened.list(scope: scope)
    precondition(records.count == 2 && equal(records[0], entry.fields) && equal(records[1], decision.fields))
    var changedTime = fields(); changedTime["createdAt"] = 1700000000001
    let later = try AxisRemoteOutboxEntry.fromFields(changedTime)
    try reopened.put(later)
    var duplicateTarget = fields(String(repeating: "1", count: 48))
    // Same target/kind with different key, even identical digest, is not new work.
    denied(.conflict) { try reopened.put(try AxisRemoteOutboxEntry.fromFields(duplicateTarget)) }
    duplicateTarget["target"] = "synthetic-two"
    let separateTarget = try AxisRemoteOutboxEntry.fromFields(duplicateTarget)
    try reopened.put(separateTarget); try reopened.remove(separateTarget)
    try check(equal(try reopened.list(scope: scope)[0], entry.fields))
    denied(.conflict) { try reopened.remove(later) }
    var changedIntent = fields(); changedIntent["digest"] = String(repeating: "0", count: 64)
    denied(.conflict) { try reopened.put(try AxisRemoteOutboxEntry.fromFields(changedIntent)) }
    denied(.conflict) { try reopened.remove(try AxisRemoteOutboxEntry.fromFields(changedIntent)) }
    var other = scopeFields; other["journalId"] = String(repeating: "0", count: 64)
    denied(.conflict) { _ = try reopened.list(scope: AxisRemoteOutboxScope(other)) }
    var differentScope = fields(String(repeating: "1", count: 48))
    differentScope["actorId"] = "remote-11234567-89ab-4cde-8fab-0123456789ab"
    let foreign = try AxisRemoteOutboxEntry.fromFields(differentScope)
    denied(.conflict) { try reopened.put(foreign) }
    denied(.conflict) { try reopened.remove(foreign) }
    try reopened.remove(entry); try reopened.remove(entry)
    try check(try reopened.list(scope: scope).count == 1)
    try reopened.remove(decision)
    try check(try reopened.list(scope: scope).isEmpty)

    FileHandle.standardError.write(Data("scope, exact intent and remove PASS\n".utf8))
    // Fail closed if protection/exclusion fails before writing any stage bytes.
    let blocked = newFolder(root, "blocked")
    let protectionFailure = AxisRemoteOutboxStore(testDirectory: blocked, installProtection: { url in
      if url.lastPathComponent.hasPrefix(".stage-") {
        let attrs = try fm.attributesOfItem(atPath: url.path)
        precondition((attrs[.size] as? NSNumber)?.intValue == 0)
        throw AxisRemoteOutboxError.storage
      }
    })
    denied(.storage) { try protectionFailure.put(entry) }
    try check(try fm.contentsOfDirectory(atPath: blocked.path).isEmpty)
    let readFailure = AxisRemoteOutboxStore(testDirectory: folder, verifyProtection: { _ in throw AxisRemoteOutboxError.storage })
    denied(.storage) { _ = try readFailure.list(scope: scope) }

    FileHandle.standardError.write(Data("protection failure gates PASS\n".utf8))
    // Corruption/orphan/hardlink/symlink/unsafe name each block every operation;
    // user data is not deleted, overwritten or quarantined.
    for kind in ["duplicate", "orphan", "hardlink", "symlink", "filename"] {
      let damaged = newFolder(root, kind)
      let fixture = AxisRemoteOutboxStore(testDirectory: damaged)
      try fixture.put(entry)
      let file = damaged.appendingPathComponent(entry.fileName)
      let outside = root.appendingPathComponent("external-" + kind)
      if kind == "duplicate" { try write(damaged, entry.fileName, Data(duplicate.utf8)) }
      if kind == "orphan" { try write(damaged, ".stage-leftover", entry.canonical) }
      if kind == "hardlink" { precondition(Darwin.link(file.path, outside.path) == 0) }
      if kind == "symlink" {
        try fm.removeItem(at: file)
        try entry.canonical.write(to: outside)
        precondition(Darwin.symlink(outside.path, file.path) == 0)
      }
      if kind == "filename" { try write(damaged, String(repeating: "2", count: 48) + ".json", entry.canonical) }
      let before = try fm.contentsOfDirectory(atPath: damaged.path).sorted()
      denied { _ = try fixture.list(scope: scope) }
      denied { try fixture.put(decision) }
      denied { try fixture.remove(entry) }
      try check(try fm.contentsOfDirectory(atPath: damaged.path).sorted() == before)
    }
    let symlinkDir = newFolder(root, "directory-link")
    precondition(Darwin.symlink(folder.path, symlinkDir.path) == 0)
    denied { _ = try AxisRemoteOutboxStore(testDirectory: symlinkDir).list(scope: scope) }

    let capped = AxisRemoteOutboxStore(testDirectory: newFolder(root, "capacity"))
    for i in 0..<128 {
      let key = String(format: "%048x", i)
      var value = fields(key)
      value["target"] = "synthetic-\(i)"
      try capped.put(AxisRemoteOutboxEntry.fromFields(value))
    }
    denied(.full) { try capped.put(entry) }
    try check(try capped.list(scope: scope).count == 128)
    print("iOS remote outbox isolated exact metadata, scope, policy gates, corruption and capacity: PASS")
  }
}
