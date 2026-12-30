// Disposable selected folder only. No NSOpenPanel, user workspace or Axis data.
import Foundation
import Darwin

private enum Fixture: Error { case fail(String) }
private func check(_ value: @autoclosure () -> Bool, _ label: String) throws {
    if !value() { throw Fixture.fail(label) }
}
@MainActor
private func denied(_ code: AxisConversationSaveError, _ label: String,
                    stage: AxisDirectoryExportStage? = nil,
                    _ operation: () async throws -> Void) async throws {
    do { try await operation() }
    catch let failure as AxisDirectoryExportFailure {
        try check(failure.code == code && (stage == nil || failure.stage == stage), label)
        return
    }
    catch let error as AxisConversationSaveError {
        try check(error == code && stage == nil, label)
        return
    }
    throw Fixture.fail(label)
}

@main
struct AxisDirectorySaveTests {
    @MainActor
    static func main() async throws {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
            .appendingPathComponent("axis-dir-export-test-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let folder = root.appendingPathComponent("selected", isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        let unrelated = folder.appendingPathComponent("unrelated.txt")
        let unrelatedBytes = Data("Synthetic unrelated content".utf8)
        try unrelatedBytes.write(to: unrelated)
        let bytes = Data("{\"synthetic\":\"中文🙂\"}\n".utf8)
        let name = "会话记录.json"
        let intent = try AxisConversationSaveIntent(digest: AxisConversationSaveIntent.hash(bytes),
                                                   count: bytes.count, basename: name)
        let url = folder.appendingPathComponent(name)
        var clock: TimeInterval = 100
        let save = AxisConversationExportDirectorySave(now: { clock })
        let handle = try await save.select(intent) { shown in
            assert(shown == name)
            return folder
        }
        let before = try fm.contentsOfDirectory(atPath: folder.path)
        try check(before == ["unrelated.txt"], "selection does not create any file")
        try save.commit(handle, bytes: bytes)
        let result = try Data(contentsOf: url)
        try check(result == bytes, "exact UTF-8 result")
        let perms = try fm.attributesOfItem(atPath: url.path)
        try check((perms[.posixPermissions] as? NSNumber)?.intValue == 0o600, "private 0600")
        let after = try fm.contentsOfDirectory(atPath: folder.path)
        try check(Set(after) == Set([name, "unrelated.txt"]), "no staging residue")
        let other = try Data(contentsOf: unrelated)
        try check(other == unrelatedBytes, "unrelated file untouched")
        try await denied(.expired, "duplicate handle") { try save.commit(handle, bytes: bytes) }
        try await denied(.destinationExists, "existing same-name file", stage: .collision) {
            _ = try await save.select(intent) { _ in folder }
        }
        let old = try Data(contentsOf: url)
        try check(old == bytes, "existing file unchanged")
        try fm.removeItem(at: url)
        // Actual selection retains exactly a folder authority and basename.
        try await denied(.cancelled, "cancelled panel") {
            _ = try await save.select(intent) { _ in nil }
        }
        let revoked = try await save.select(intent) { _ in folder }
        save.cancelAll()
        try await denied(.expired, "scope invalidation") { try save.commit(revoked, bytes: bytes) }
        let wrong = try await save.select(intent) { _ in folder }
        try await denied(.invalid, "digest mismatch") { try save.commit(wrong, bytes: Data(repeating: 0, count: bytes.count)) }
        try await denied(.expired, "mismatch consumes") { try save.commit(wrong, bytes: bytes) }
        let late = try await save.select(intent) { _ in folder }
        clock += 60
        try await denied(.expired, "expiry") { try save.commit(late, bytes: bytes) }
        clock += 1
        try check(!fm.fileExists(atPath: url.path), "no writes on failures")
        let symlinkDir = root.appendingPathComponent("alias", isDirectory: true)
        try fm.createSymbolicLink(at: symlinkDir, withDestinationURL: folder)
        try await denied(.unsafeDestination, "symlink folder", stage: .directoryOpen) {
            _ = try await save.select(intent) { _ in symlinkDir }
        }
        let child = folder.appendingPathComponent("subdir", isDirectory: true)
        try fm.createDirectory(at: child, withIntermediateDirectories: false)
        try await denied(.unsafeDestination, "symlink ancestor without traversal", stage: .directoryOpen) {
            _ = try await save.select(intent) { _ in symlinkDir.appendingPathComponent("subdir", isDirectory: true) }
        }
        try fm.createSymbolicLink(at: url, withDestinationURL: unrelated)
        try await denied(.destinationExists, "final symlink", stage: .collision) {
            _ = try await save.select(intent) { _ in folder }
        }
        try fm.removeItem(at: url)
        let beforeRace = try await save.select(intent) { _ in folder }
        try fm.createSymbolicLink(at: url, withDestinationURL: unrelated)
        try await denied(.destinationExists, "final symlink inserted after selection", stage: .collision) {
            try save.commit(beforeRace, bytes: bytes)
        }
        try fm.removeItem(at: url)
        let race = try await save.select(intent) { _ in folder }
        try unrelatedBytes.write(to: url)
        try await denied(.destinationExists, "final collision inserted after selection", stage: .collision) {
            try save.commit(race, bytes: bytes)
        }
        let collision = try Data(contentsOf: url)
        try check(collision == unrelatedBytes, "no overwrite")
        try fm.removeItem(at: url)
        // Inject races at the precise boundary after fsync/readback but
        // before final exclusive rename. Fixture only; no release hook.
        func onlyStage() throws -> URL {
            let names = try fm.contentsOfDirectory(atPath: folder.path)
                .filter { $0.hasPrefix(".axis-export-") && $0.hasSuffix(".partial") }
            try check(names.count == 1, "one private stage")
            return folder.appendingPathComponent(names[0], isDirectory: true)
        }
        save.beforePublishForTest = {
            let stage = try onlyStage()
            let attributes = try fm.attributesOfItem(atPath: stage.path)
            try check((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700,
                      "owner-private staging directory")
            let payload = stage.appendingPathComponent("payload")
            let payloadAttrs = try fm.attributesOfItem(atPath: payload.path)
            try check((payloadAttrs[.posixPermissions] as? NSNumber)?.intValue == 0o600,
                      "owner-private staged payload")
            let stagedBytes = try Data(contentsOf: payload)
            try check(stagedBytes == bytes, "staged exact payload verified")
            try unrelatedBytes.write(to: url)
        }
        let postStageCollision = try await save.select(intent) { _ in folder }
        try await denied(.destinationExists, "collision inserted after stage readback", stage: .collision) {
            try save.commit(postStageCollision, bytes: bytes)
        }
        let finalCollision = try Data(contentsOf: url)
        try check(finalCollision == unrelatedBytes, "post-stage collision never overwritten")
        try fm.removeItem(at: url)
        let afterStageCollision = try fm.contentsOfDirectory(atPath: folder.path)
        try check(Set(afterStageCollision) == Set(["unrelated.txt", "subdir"]),
                  "collision cleans exact private stage")

        var movedStage: URL?
        var replacedStage: URL?
        save.beforePublishForTest = {
            let stage = try onlyStage()
            let moved = folder.appendingPathComponent("moved-private-fixture", isDirectory: true)
            try fm.moveItem(at: stage, to: moved)
            try fm.createDirectory(at: stage, withIntermediateDirectories: false,
                                   attributes: [.posixPermissions: 0o700])
            try unrelatedBytes.write(to: stage.appendingPathComponent("payload"))
            movedStage = moved
            replacedStage = stage
        }
        let stageRename = try await save.select(intent) { _ in folder }
        try await denied(.publicationUncertain, "stage directory rename/replacement fails closed", stage: .cleanup) {
            try save.commit(stageRename, bytes: bytes)
        }
        let retainedOwned = try Data(contentsOf: movedStage!.appendingPathComponent("payload"))
        let retainedForeign = try Data(contentsOf: replacedStage!.appendingPathComponent("payload"))
        try check(retainedOwned == bytes && retainedForeign == unrelatedBytes,
                  "cleanup touches neither relocated private payload nor replacement")
        try check(!fm.fileExists(atPath: url.path), "stage replacement no publication")
        // Removing our disposable synthetic fixtures is test cleanup only.
        try fm.removeItem(at: movedStage!)
        try fm.removeItem(at: replacedStage!)

        var alteredStage: URL?
        save.beforePublishForTest = {
            let stage = try onlyStage()
            let payload = stage.appendingPathComponent("payload")
            try fm.moveItem(at: payload, to: stage.appendingPathComponent("owned-fixture"))
            try fm.createSymbolicLink(at: payload, withDestinationURL: unrelated)
            alteredStage = stage
        }
        let payloadReplacement = try await save.select(intent) { _ in folder }
        try await denied(.publicationUncertain, "stage payload substitution fails closed", stage: .cleanup) {
            try save.commit(payloadReplacement, bytes: bytes)
        }
        let stillOwned = try Data(contentsOf: alteredStage!.appendingPathComponent("owned-fixture"))
        let stillUnrelated = try Data(contentsOf: unrelated)
        try check(stillOwned == bytes && stillUnrelated == unrelatedBytes,
                  "replaced payload and unrelated target never removed or modified")
        try check(!fm.fileExists(atPath: url.path), "payload substitution no publication")
        try fm.removeItem(at: alteredStage!)
        save.beforePublishForTest = nil

        let rename = try await save.select(intent) { _ in folder }
        let moved = root.appendingPathComponent("moved", isDirectory: true)
        try fm.moveItem(at: folder, to: moved)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        try await denied(.unsafeDestination, "renamed/replaced directory rejects exact revalidation", stage: .directoryIdentity) {
            try save.commit(rename, bytes: bytes)
        }
        try check(!fm.fileExists(atPath: url.path) &&
                  !fm.fileExists(atPath: moved.appendingPathComponent(name).path),
                  "neither renamed nor replacement gets export")
        try await denied(.scopeChanged, "scope changed while panel open") {
            _ = try await save.select(intent) { _ in save.cancelAll(); return folder }
        }
        let contents = try fm.contentsOfDirectory(atPath: moved.path)
        try check(Set(contents) == Set(["unrelated.txt", "subdir"]), "no staging residue on denied cases")
        print("Directory-scoped save, exact exclusive rename, one-use/digest/expiry, ancestor symlink & collision: PASS")
    }
}
