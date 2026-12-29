// Native metadata-only outbox tests with synthetic fixtures. Uses no
// user app container, real runtime, actual credentials, or Flutter engine.
import Foundation
import Darwin

enum FixtureError: Error { case failed(String) }

@main
struct AxisOutboxTest {
  static func main() {
    do { try run() } catch {
      fputs("Outbox synthetic test failed: \(error)\n", stderr)
      exit(1)
    }
  }
  static func check(_ condition: Bool, _ label: String) throws {
    guard condition else { throw FixtureError.failed(label) }
  }
  static func expectFailure(_ expected: String, _ label: String, _ operation: () throws -> Void) throws {
    do { try operation() }
    catch let e as AxisOutboxError {
      try check(String(describing: e) == expected, label + " wrong error")
      return
    }
    throw FixtureError.failed(label + " unexpectedly succeeded")
  }
  static func entry(_ number: Int = 1, kind: String = "message", createdAt: Int64 = 1,
                    revision: Int64 = 1, choice: String = "approve") -> [String: Any] {
    var fields: [String: Any] = [
      "version": 1, "runtimeId": String(repeating: "a", count: 64),
      "journalId": String(repeating: "b", count: 64), "actorId": "host-admin",
      "kind": kind, "target": kind == "project" ? "" : "fixture-id",
      "digest": String(repeating: "c", count: 64),
      "requestId": String(repeating: "0", count: 40) + String(format: "%08x", number),
      "createdAt": createdAt,
    ]
    if kind == "decision" { fields["revision"] = revision; fields["choice"] = choice }
    return fields
  }
  static func json(_ fields: [String: Any], pretty: Bool = false) throws -> String {
    let options: JSONSerialization.WritingOptions = pretty ? [.sortedKeys,.prettyPrinted] : [.sortedKeys]
    return String(decoding: try JSONSerialization.data(withJSONObject: fields, options: options), as: UTF8.self)
  }
  static func run() throws {
    let args = CommandLine.arguments
    if args.count == 4 && args[1] == "--child-put" {
      let store = AxisMetadataOutboxStore(directory: URL(fileURLWithPath: args[2]))
      do { if try store.put(args[3]) { exit(0) } }
      catch AxisOutboxError.conflict { exit(3) }
      exit(4)
    }
    let root = AxisCredentialBookmarkStore.canonicalDirectory(FileManager.default.temporaryDirectory)!
      .appendingPathComponent("axis-outbox-test-" + UUID().uuidString, isDirectory: true)
    let fm = FileManager.default
    try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: root) }
    let dir = root.appendingPathComponent("store", isDirectory: true)
    let store = AxisMetadataOutboxStore(directory: dir)
    let a = try json(entry())
    let parsed = try AxisOutboxEntry.parse(a)
    for kind in ["project", "session", "message", "demo_approval", "decision"] {
      _ = try AxisOutboxEntry.parse(json(entry(kind: kind)))
    }
    for (key, value) in [("version", 2 as Any), ("createdAt", 0 as Any),
                         ("createdAt", 1.5 as Any), ("createdAt", true as Any),
                         ("createdAt", 9_007_199_254_740_992 as Any),
                         ("runtimeId", "bad" as Any), ("journalId", String(repeating:"B",count:64) as Any),
                         ("target", "../fixture" as Any), ("target", "" as Any),
                         ("actorId", "remote-actor" as Any), ("kind", "launch" as Any),
                         ("requestId", String(repeating:"c",count:49) as Any),
                         ("digest", String(repeating:"A",count:64) as Any)] {
      var wrong = entry(); wrong[key] = value
      try expectFailure("invalid", "invalid field " + key) { _ = try AxisOutboxEntry.parse(json(wrong)) }
    }
    var extra = entry(); extra["secret"] = "synthetic"
    try expectFailure("invalid","extra key") { _ = try AxisOutboxEntry.parse(json(extra)) }
    let duplicated = a.replacingOccurrences(of: "{", with: "{\"version\":1,")
    try expectFailure("invalid","duplicate keys") { _ = try AxisOutboxEntry.parse(duplicated) }
    let escaped = a.replacingOccurrences(of: "host-admin", with: "host-\\u0061dmin")
    try expectFailure("invalid","escaped string") { _ = try AxisOutboxEntry.parse(escaped) }
    var project = entry(kind: "project"); project["target"] = "not-empty"
    try expectFailure("invalid","project target not empty") { _ = try AxisOutboxEntry.parse(json(project)) }
    var decision = entry(kind: "decision"); decision.removeValue(forKey:"choice")
    try expectFailure("invalid","decision missing choice") { _ = try AxisOutboxEntry.parse(json(decision)) }
    decision = entry(kind:"decision", revision:0)
    try expectFailure("invalid","decision zero revision") { _ = try AxisOutboxEntry.parse(json(decision)) }
    decision = entry(kind:"decision", choice:"launch")
    try expectFailure("invalid","bad decision choice") { _ = try AxisOutboxEntry.parse(json(decision)) }
    var message = entry(); message["revision"] = 1
    try expectFailure("invalid","revision on non-decision") { _ = try AxisOutboxEntry.parse(json(message)) }
    try expectFailure("invalid","oversize JSON") { _ = try AxisOutboxEntry.parse(a + String(repeating:" ",count:4096)) }
    print("Exact bounded metadata grammar (duplicate keys, types, schema, scope, no payload) PASS")

    try check(try store.list().isEmpty,"initial empty")
    try check(try store.put(a),"put")
    let reordered = try json(entry(), pretty:true)
    try check(try store.put(reordered),"idempotent reordered put")
    try check(try AxisMetadataOutboxStore(directory:dir).list() == [parsed.json],"reopened exact entry")
    let persisted = dir.appendingPathComponent(parsed.fileName)
    try check(try Data(contentsOf:persisted) == parsed.canonical,"canonical persisted content")
    let perms = try fm.attributesOfItem(atPath:persisted.path)[.posixPermissions] as? NSNumber
    let dirPerms = try fm.attributesOfItem(atPath:dir.path)[.posixPermissions] as? NSNumber
    try check(perms?.intValue == 0o600 && dirPerms?.intValue == 0o700,"private mode")
    let mismatch = try json(entry(createdAt:2))
    try expectFailure("conflict","mismatch put") { _ = try store.put(mismatch) }
    try expectFailure("conflict","mismatch remove") { _ = try store.remove(mismatch) }
    try check(try store.list() == [parsed.json],"conflict preserves")
    try check(try store.remove(reordered),"exact remove")
    try check(try store.remove(a),"absent remove")
    try check(try store.list().isEmpty,"empty after remove")
    print("Atomic private canonical store, reopen, exact/idempotent binding, fail-conflict PASS")

    let bad = dir.appendingPathComponent(parsed.fileName)
    func write(_ text:String, mode:Int = 0o600) throws {
      try Data(text.utf8).write(to:bad)
      try fm.setAttributes([.posixPermissions:mode],ofItemAtPath:bad.path)
    }
    try write("{}")
    try expectFailure("storage","malformed persisted list") { _ = try store.list() }
    try expectFailure("storage","malformed persisted put") { _ = try store.put(a) }
    try expectFailure("storage","malformed persisted remove") { _ = try store.remove(a) }
    try check(fm.fileExists(atPath:bad.path),"malformation preserved")
    try fm.removeItem(at:bad)
    try write(json(entry(2)))
    try expectFailure("storage","filename mismatch") { _ = try store.list() }
    try fm.removeItem(at:bad)
    try write(a, mode:0o644)
    try expectFailure("storage","wide file permissions") { _ = try store.list() }
    try fm.removeItem(at:bad)
    let external = root.appendingPathComponent("external")
    try Data(a.utf8).write(to:external)
    try fm.setAttributes([.posixPermissions:0o600],ofItemAtPath:external.path)
    try fm.createSymbolicLink(at:bad,withDestinationURL:external)
    try expectFailure("storage","entry symlink") { _ = try store.list() }
    try fm.removeItem(at:bad)
    try fm.linkItem(at:external,to:bad)
    try expectFailure("storage","entry hardlink") { _ = try store.list() }
    try fm.removeItem(at:bad)
    try check(mkfifo(bad.path,0o600)==0,"fixture fifo")
    try expectFailure("storage","entry special file") { _ = try store.list() }
    try fm.removeItem(at:bad)
    let stage = dir.appendingPathComponent(".stage-synthetic-orphan")
    try Data("interrupted write".utf8).write(to:stage)
    try expectFailure("storage","orphaned staging blocks") { _ = try store.list() }
    try expectFailure("storage","orphaned staging no mutation") { _ = try store.put(a) }
    try check(fm.fileExists(atPath:stage.path),"orphan preserved")
    try fm.removeItem(at:stage)
    let linkedDirectory = root.appendingPathComponent("linked-outbox")
    try fm.createSymbolicLink(at:linkedDirectory,withDestinationURL:dir)
    try expectFailure("storage","directory symlink") {
      _ = try AxisMetadataOutboxStore(directory:linkedDirectory).put(a)
    }
    try check(try store.list().isEmpty,"redirect did not write")
    print("Corrupt/mismatched/unsafe/special files and orphan stage block all operations, no pruning PASS")

    let processURL = URL(fileURLWithPath:args[0])
    func child(_ entry:String) throws -> Process {
      let p = Process()
      p.executableURL = processURL
      p.arguments = ["--child-put",dir.path,entry]
      try p.run(); return p
    }
    let workers = try (0..<4).map { _ in try child(a) }
    for worker in workers { worker.waitUntilExit(); try check(worker.terminationStatus==0,"parallel equal put") }
    let conflictingWorker = try child(mismatch)
    conflictingWorker.waitUntilExit()
    try check(conflictingWorker.terminationStatus==3,"cross-process conflict")
    try check(try store.list()==[parsed.json],"concurrent idempotence preserved exact entry")
    let others = try (2...5).map { try child(json(entry($0))) }
    for worker in others { worker.waitUntilExit(); try check(worker.terminationStatus==0,"parallel independent put") }
    try check(try store.list().count==5,"cross-process distinct writes preserved")
    print("Multiple real Swift processes: concurrent identical requests and independent writes, conflicting binding refused PASS")

    for i in 6...AxisMetadataOutboxStore.maxEntries { try check(try store.put(json(entry(i))),"fill capacity") }
    try check(try store.list().count==AxisMetadataOutboxStore.maxEntries,"capacity count")
    try expectFailure("full","capacity no silent pruning") { _ = try store.put(json(entry(AxisMetadataOutboxStore.maxEntries+1))) }
    try check(try store.put(a),"same key retries at capacity")
    try check(try store.remove(a),"remove at capacity")
    try check(try store.list().count==AxisMetadataOutboxStore.maxEntries-1,"remove capacity")
    print("128-entry cap enforced without eviction, exact retry/remove remain available PASS")
  }
}
