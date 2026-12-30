// Pure channel/core tests; fake session and typed bytes only. No actual
// Flutter window, NSSavePanel, NSOpenPanel, filesystem or entitlement read.
import Foundation
import CoreFoundation

private enum Fixture: Error { case failed(String) }
private func check(_ value: @autoclosure () -> Bool, _ label: String) throws {
    if !value() { throw Fixture.failed(label) }
}
@MainActor
private func denied(_ expected: String, _ label: String, _ operation: () async throws -> Void) async throws {
    do { try await operation() }
    catch let error as AxisConversationExportChannelFailure {
        try check(error.rawValue == expected, label); return
    }
    catch let error as AxisConversationSaveError {
        try check(error.rawValue == expected, label); return
    }
    throw Fixture.failed(label)
}

private struct Typed {
    let type: String
    let data: Data
}
private func decoder(_ value: Any) -> Data? {
    guard let typed = value as? Typed, typed.type == "uint8" else { return nil }
    return typed.data
}

@MainActor
private final class FakeSession: AxisConversationExportSession {
    let handle = "12345678-1234-1234-1234-1234567890ab"
    var selectCount = 0
    var commitCount = 0
    var invalidateCount = 0
    var cancellations: [String] = []
    var nextHandle: String?
    var nextError: AxisConversationSaveError?
    var pending: CheckedContinuation<String?, Never>?
    var delay = false
    var savedBytes: Data?
    var lastIntent: AxisConversationSaveIntent?
    var lastEnglish: Bool?
    var commitError: AxisConversationSaveError?
    init() { nextHandle = handle }

    func select(_ intent: AxisConversationSaveIntent, english: Bool) async throws -> String? {
        selectCount += 1
        lastIntent = intent
        lastEnglish = english
        if let nextError { throw nextError }
        if delay {
            return await withCheckedContinuation { pending = $0 }
        }
        return nextHandle
    }
    func commit(_ handle: String, bytes: Data) throws {
        commitCount += 1
        if let commitError { throw commitError }
        savedBytes = bytes
    }
    func cancel(_ handle: String) { cancellations.append(handle) }
    func cancelAll() { invalidateCount += 1 }
    func finishSelection(_ value: String?) {
        let continuation = pending
        pending = nil
        continuation?.resume(returning: value)
    }
}

@main
struct AxisExportChannelTest {
    @MainActor
    static func main() async throws {
        try check(AxisConversationExportChannelFailure.safeCode(.scopeChanged) == "scope_changed" &&
                  AxisConversationExportChannelFailure.safeCode(.publicationUncertain) == "publication_uncertain",
                  "fixed redacted channel codes")
        let rw = "com.apple.security.files.user-selected.read-write"
        let sb = "com.apple.security.app-sandbox"
        try check(!AxisConversationExportAvailability.enabled(configuration: nil) { _ in true },
                  "missing config default off")
        try check(!AxisConversationExportAvailability.enabled(configuration: 1) { _ in true },
                  "integer true not accepted")
        try check(!AxisConversationExportAvailability.enabled(configuration: "true") { _ in true },
                  "string true not accepted")
        try check(!AxisConversationExportAvailability.enabled(configuration: true) { key in key == sb ? true : nil },
                  "missing signed RW")
        try check(!AxisConversationExportAvailability.enabled(configuration: true) { key in key == rw ? true : nil },
                  "missing sandbox entitlement")
        try check(!AxisConversationExportAvailability.enabled(configuration: true) { key in key == rw ? 1 : true },
                  "integer entitlement not accepted")
        try check(AxisConversationExportAvailability.enabled(configuration: true) { key in
            key == rw || key == sb ? true : nil
        }, "exact configured and entitled only")

        let bytes = Data("{\"synthetic\":true}\n".utf8)
        let digest = AxisConversationSaveIntent.hash(bytes)
        let valid: [String: Any] = ["basename": "axis-conversation-synthetic.json",
                                    "digest": digest, "count": bytes.count, "english": false]
        let select = try AxisConversationExportCommand.parse(method: "select", args: valid, decodeBytes: decoder)
        let session = FakeSession()
        let id = session.handle
        let commit = try AxisConversationExportCommand.parse(method: "commit",
            args: ["handle": id, "bytes": Typed(type: "uint8", data: bytes)], decodeBytes: decoder)
        let unknown = try AxisConversationExportCommand.parse(method: "writeAnyFile",
            args: ["path": "synthetic"], decodeBytes: decoder)
        if case .unsupported = unknown {} else { throw Fixture.failed("unsupported method") }
        for args in [
            valid.merging(["path": "synthetic-forbidden"]) { _, b in b },
            valid.merging(["count": true]) { _, b in b },
            valid.merging(["count": 1.5]) { _, b in b },
            valid.merging(["count": "5"]) { _, b in b },
            valid.merging(["count": 0]) { _, b in b },
            valid.merging(["count": AxisConversationSaveIntent.maxBytes + 1]) { _, b in b },
            valid.merging(["english": 1]) { _, b in b },
            valid.merging(["english": "false"]) { _, b in b },
            valid.merging(["digest": "not-a-digest"]) { _, b in b },
            valid.merging(["basename": "../outside.json"]) { _, b in b },
        ] {
            try await denied("invalid", "malformed select exact contract") {
                _ = try AxisConversationExportCommand.parse(method: "select", args: args, decodeBytes: decoder)
            }
        }
        for args: [String: Any] in [
            ["handle": id, "bytes": bytes],
            ["handle": id, "bytes": Typed(type: "int32", data: bytes)],
            ["handle": id, "bytes": Typed(type: "uint8", data: Data())],
            ["handle": id.uppercased(), "bytes": Typed(type: "uint8", data: bytes)],
            ["handle": id + "\n", "bytes": Typed(type: "uint8", data: bytes)],
            ["handle": id, "bytes": Typed(type: "uint8", data: bytes), "path": "synthetic"],
        ] {
            try await denied("invalid", "malformed commit exact contract") {
                _ = try AxisConversationExportCommand.parse(method: "commit", args: args, decodeBytes: decoder)
            }
        }
        for method in ["availability", "cancelAll"] {
            try await denied("invalid", "no arguments accepted") {
                _ = try AxisConversationExportCommand.parse(method: method, args: [:] as [String: Any], decodeBytes: decoder)
            }
        }

        var enabled = false
        var ready = true
        var sheetFree = true
        let core = AxisConversationExportChannelCore(session: session, available: { enabled },
            windowReady: { ready }, canPresent: { sheetFree })
        var availability = try await core.execute(.availability)
        try check(availability?.count == 1 && availability?["available"] as? Bool == false,
                  "default off response")
        try await denied("unavailable", "disabled does not present panel") { _ = try await core.execute(select) }
        try check(session.selectCount == 0 && session.commitCount == 0, "no disabled file activity")
        try await denied("scopeChanged", "disabled cannot commit") { _ = try await core.execute(commit) }
        try check(session.commitCount == 0, "disabled commit no activity")

        enabled = true
        availability = try await core.execute(.availability)
        try check(availability?.count == 1 && availability?["available"] as? Bool == true,
                  "enabled exact availability")
        ready = false
        try await denied("busy", "inactive window prevents panel") { _ = try await core.execute(select) }
        ready = true
        sheetFree = false
        try await denied("busy", "existing sheet prevents second panel") { _ = try await core.execute(select) }
        sheetFree = true
        var value = try await core.execute(select)
        try check(value?.count == 1 && value?["handle"] as? String == id,
                  "exact opaque handle")
        try check(session.lastIntent?.digest == digest && session.lastIntent?.count == bytes.count &&
                  session.lastEnglish == false, "strict user intent reaches session")
        value = try await core.execute(commit)
        try check(value?.count == 1 && value?["saved"] as? Bool == true && session.savedBytes == bytes,
                  "exact confirmed result only")
        let cancelled = try await core.execute(.cancel(handle: id))
        try check(cancelled == nil && session.cancellations.last == id, "nil idempotent cancel")
        let invalidations = session.invalidateCount
        _ = try await core.execute(.cancelAll)
        try check(session.invalidateCount == invalidations + 1, "cancelAll lifecycle invalidation")
        try await denied("invalid", "malformed commit invalidates active native authority") {
            _ = try core.parse(method: "commit", args: ["handle": id, "bytes": bytes], decodeBytes: decoder)
        }
        try check(session.invalidateCount == invalidations + 2, "malformed commit consumes authority")

        session.nextError = .cancelled
        let cancelledSelect = try await core.execute(select)
        try check(cancelledSelect == nil, "native panel cancellation returns null")
        session.nextError = nil
        session.nextHandle = "not-a-handle"
        try await denied("invalid", "invalid native response cannot escape") { _ = try await core.execute(select) }
        session.nextHandle = id

        session.delay = true
        let late = Task { @MainActor in _ = try await core.execute(select) }
        while session.pending == nil { await Task.yield() }
        core.invalidate()
        session.finishSelection(id)
        try await denied("scopeChanged", "cancelAll while panel open rejects late handle") { _ = try await late.value }
        try check(session.cancellations.last == id, "late handle cancelled")
        let switched = Task { @MainActor in _ = try await core.execute(select) }
        while session.pending == nil { await Task.yield() }
        ready = false
        session.finishSelection(id)
        try await denied("scopeChanged", "window no longer active rejects late selection") { _ = try await switched.value }
        ready = true
        session.delay = false

        session.commitError = .publicationUncertain
        try await denied("publication_uncertain", "uncertain native commit never reports saved") { _ = try await core.execute(commit) }
        print("Native export channel exact schema/entitlement gates/late lifecycle/uncertainty: PASS")
    }
}
