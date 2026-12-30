// Disposable fixture directories only. NSSavePanel, real app sandbox and
// user files are never accessed by this standalone test.
import Foundation
import Darwin

private enum Fixture: Error { case failed(String) }
private func check(_ condition: @autoclosure () -> Bool, _ label: String) throws {
    if !condition() { throw Fixture.failed(label) }
}
@MainActor
private func denied(_ expected: AxisConversationSaveError, _ label: String,
                    _ action: () async throws -> Void) async throws {
    do { try await action() }
    catch let error as AxisConversationSaveError {
        try check(expected == error, label)
        return
    }
    throw Fixture.failed(label)
}

@main
struct NativeConversationSaveTest {
    @MainActor
    static func main() async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("axis-conversation-save-test-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let tmp = root.appendingPathComponent("private-staging", isDirectory: true)
        let chosen = root.appendingPathComponent("user-fixture", isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: false)
        try fm.createDirectory(at: chosen, withIntermediateDirectories: false)
        var clock: TimeInterval = 100
        let data = Data("{\"synthetic\":\"中文🙂\"}\n".utf8)
        let intent = try AxisConversationSaveIntent(
            digest: AxisConversationSaveIntent.hash(data), count: data.count,
            basename: "axis-conversation-20261230-120000Z.json")
        let saver = AxisConversationExportSave(now: { clock }, temporaryRoot: tmp)
        let file = chosen.appendingPathComponent("会话记录.json")
        let first = try await saver.select(intent) { name in
            assert(name == intent.basename)
            return file
        }
        try check(!fm.fileExists(atPath: file.path), "no destination on selection")
        let stagedBefore = try fm.contentsOfDirectory(atPath: tmp.path)
        try check(stagedBefore.isEmpty, "no stages before explicit commit")
        try saver.commit(first, bytes: data)
        let actual = try Data(contentsOf: file)
        try check(actual == data, "exact payload saved")
        let attributes = try fm.attributesOfItem(atPath: file.path)
        try check((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600,
                  "new transcript private permissions")
        let stagedAfter = try fm.contentsOfDirectory(atPath: tmp.path)
        try check(stagedAfter.isEmpty, "private staging cleaned")
        try await denied(.expired, "duplicate handle does not write") { try saver.commit(first, bytes: data) }
        try await denied(.destinationExists, "existing destination never overwritten") {
            _ = try await saver.select(intent) { _ in file }
        }
        let existing = try Data(contentsOf: file)
        try check(existing == data, "previous file untouched")

        let each = chosen.appendingPathComponent("unused.json")
        try await denied(.cancelled, "panel cancellation") {
            _ = try await saver.select(intent) { _ in nil }
        }
        let cancelled = try await saver.select(intent) { _ in each }
        saver.cancel(cancelled)
        try await denied(.expired, "cancelled handle invalidates") { try saver.commit(cancelled, bytes: data) }
        let old = try await saver.select(intent) { _ in each }
        let current = try await saver.select(intent) { _ in each }
        try await denied(.expired, "replacement invalidates old only") { try saver.commit(old, bytes: data) }
        try await denied(.invalid, "digest or length mismatch consumes handle") {
            try saver.commit(current, bytes: Data(repeating: 0, count: data.count))
        }
        try await denied(.expired, "failed commit not retryable") { try saver.commit(current, bytes: data) }
        try check(!fm.fileExists(atPath: each.path), "cancel/mismatch no write")
        let late = try await saver.select(intent) { _ in each }
        clock += 60
        try await denied(.expired, "expiration at boundary") { try saver.commit(late, bytes: data) }
        let stale = try await saver.select(intent) { _ in each }
        clock -= 1
        try await denied(.expired, "clock regression rejects") { try saver.commit(stale, bytes: data) }
        clock += 10
        try check(!fm.fileExists(atPath: each.path), "expiry no write")

        let symlink = chosen.appendingPathComponent("symbolic.json")
        try fm.createSymbolicLink(at: symlink, withDestinationURL: each)
        try await denied(.destinationExists, "existing dangling final symlink prohibited") {
            _ = try await saver.select(intent) { _ in symlink }
        }
        let alias = root.appendingPathComponent("alias", isDirectory: true)
        try fm.createSymbolicLink(at: alias, withDestinationURL: chosen)
        try await denied(.unsafeDestination, "symlinked ancestor prohibited") {
            _ = try await saver.select(intent) { _ in alias.appendingPathComponent("foreign.json") }
        }
        let swapped = try await saver.select(intent) { _ in each }
        try fm.createSymbolicLink(at: each, withDestinationURL: file)
        try await denied(.destinationExists, "post-selection symlink insertion prohibited") {
            try saver.commit(swapped, bytes: data)
        }
        try fm.removeItem(at: each)
        let race = try await saver.select(intent) { _ in each }
        let foreign = Data("synthetic foreign file".utf8)
        try foreign.write(to: each)
        try await denied(.destinationExists, "post-selection regular file collision") {
            try saver.commit(race, bytes: data)
        }
        let raceBytes = try Data(contentsOf: each)
        try check(raceBytes == foreign, "no replacement or truncation")
        try fm.removeItem(at: each)

        let rename = try await saver.select(intent) { _ in each }
        let moved = root.appendingPathComponent("renamed", isDirectory: true)
        try fm.moveItem(at: chosen, to: moved)
        try fm.createDirectory(at: chosen, withIntermediateDirectories: false)
        try await denied(.unsafeDestination, "renamed parent cannot redirect selection") {
            try saver.commit(rename, bytes: data)
        }
        try check(!fm.fileExists(atPath: each.path) &&
                  !fm.fileExists(atPath: moved.appendingPathComponent("unused.json").path),
                  "parent race writes neither directory")
        try await denied(.scopeChanged, "scope cancellation during panel await") {
            _ = try await saver.select(intent) { _ in
                saver.cancelAll()
                return each
            }
        }
        for bad in ["../path.json", ".hidden.json", "x/y.json", "x:y.json", "x\\y.json",
                    "test.exe", "x .json", "x..json", "x\u{200f}.json", "x\n.json", "x\0.json"] {
            try check(!AxisConversationSaveIntent.safeBasename(bad), "unsafe filename")
        }
        for safe in ["a.json", "会话记录.json", "Axis 2026-12-30.json", "Café.json"] {
            try check(AxisConversationSaveIntent.safeBasename(safe), "safe filename")
        }
        try await denied(.invalid, "malformed digest") {
            _ = try AxisConversationSaveIntent(digest: "secret", count: data.count, basename: "ok.json")
        }
        try await denied(.invalid, "oversize") {
            _ = try AxisConversationSaveIntent(digest: intent.digest,
                count: AxisConversationSaveIntent.maxBytes + 1, basename: "ok.json")
        }
        let laterStages = try fm.contentsOfDirectory(atPath: tmp.path)
        try check(laterStages.isEmpty, "staging empty after every denial")
        print("Native explicit export selection, expiry/one-use/digest, symlink/no-overwrite, atomic publication: PASS")
    }
}
