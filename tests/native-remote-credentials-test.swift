// Synthetic Keychain API only. The system SecItem* adapter is compiled out
// by AXIS_REMOTE_CREDENTIAL_TEST; no real Keychain or device data is accessed.
import Foundation
import Security
import LocalAuthentication
import CoreFoundation

private enum Fixture: Error { case failed(String) }
private func check(_ ok: @autoclosure () -> Bool, _ label: String) throws {
    guard ok() else { throw Fixture.failed(label) }
}
private func denied(_ error: AxisRemoteCredentialError, _ label: String,
                    _ action: () throws -> Void) throws {
    do { try action() }
    catch let actual as AxisRemoteCredentialError {
        try check(actual == error, label); return
    }
    throw Fixture.failed(label)
}

private let created: Int64 = 1_800_000_000_000
private let live: Int64 = created + 2_000
private let expires = created + AxisRemoteCredentialRecord.lifetime
private let tokenA = String(repeating: "A", count: 43)
private let tokenB = String(repeating: "B", count: 42) + "A"

private func flat(_ token: String = tokenA, createdAt: Int64 = created) -> [String: Any] {
    ["version": 1, "endpoint": "https://192.168.4.7:8789",
     "tlsFingerprint": String(repeating: "a", count: 64),
     "runtimeId": String(repeating: "b", count: 64),
     "journalId": String(repeating: "c", count: 64),
     "actorId": "remote-01234567-89ab-4cde-8fab-0123456789ab",
     "role": "approver", "createdAt": createdAt,
     "expiresAt": createdAt + AxisRemoteCredentialRecord.lifetime, "token": token]
}
private func item(_ data: Data, ref: Data = Data([1])) -> [String: Any] {
    [kSecClass as String: kSecClassGenericPassword,
     kSecAttrService as String: AxisRemoteCredentialStore.service,
     kSecAttrAccount as String: AxisRemoteCredentialStore.account,
     kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
     kSecAttrSynchronizable as String: false,
     kSecAttrAccessGroup as String: "SYNTHETIC.com.axis.local.axisClient",
     kSecValueData as String: data,
     kSecValuePersistentRef as String: ref]
}
private final class FakeAPI: AxisRemoteCredentialKeychainAPI {
    var items = [[String: Any]]()
    var reads = [[String: Any]](), adds = [[String: Any]](), deletes = [[String: Any]]()
    var plannedReads = [(OSStatus, Any?)]()
    var addHook: (([String: Any]) -> OSStatus)?
    var deleteHook: (([String: Any]) -> OSStatus)?
    func copyMatching(_ query: [String: Any]) -> (OSStatus, Any?) {
        reads.append(query)
        if !plannedReads.isEmpty { return plannedReads.removeFirst() }
        return items.isEmpty ? (errSecItemNotFound, nil) : (errSecSuccess, items)
    }
    func add(_ query: [String: Any]) -> OSStatus {
        adds.append(query)
        if let hook = addHook { return hook(query) }
        guard items.isEmpty else { return errSecDuplicateItem }
        guard let data = query[kSecValueData as String] as? Data else { return errSecParam }
        items = [item(data)]
        return errSecSuccess
    }
    func delete(_ query: [String: Any]) -> OSStatus {
        deletes.append(query)
        if let hook = deleteHook { return hook(query) }
        guard let ref = query[kSecValuePersistentRef as String] as? Data else { return errSecParam }
        guard let index = items.firstIndex(where: { $0[kSecValuePersistentRef as String] as? Data == ref })
        else { return errSecItemNotFound }
        items.remove(at: index)
        return errSecSuccess
    }
}

@main
struct NativeRemoteCredentialTest {
    static func verifySelector(_ query: [String: Any], synchronization: StringOrBool) throws {
        try check(query[kSecClass as String] as? String == kSecClassGenericPassword as String, "generic class")
        try check(query[kSecAttrService as String] as? String == AxisRemoteCredentialStore.service, "fixed service")
        try check(query[kSecAttrAccount as String] as? String == AxisRemoteCredentialStore.account, "fixed account")
        try check(query[kSecAttrAccessGroup as String] == nil, "no access-group expansion")
        try check((query[kSecUseAuthenticationContext as String] as? LAContext)?.interactionNotAllowed == true,
                  "no auth UI")
        switch synchronization {
        case .any:
            try check(query[kSecAttrSynchronizable as String] as? String == kSecAttrSynchronizableAny as String,
                      "read catches sync variants")
        case .local:
            guard let flag = query[kSecAttrSynchronizable as String] as? NSNumber else { throw Fixture.failed("sync false") }
            try check(CFGetTypeID(flag) == CFBooleanGetTypeID() && !flag.boolValue, "not synchronizable")
            try check(query[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String,
                      "this-device-only unlocked")
        }
    }
    enum StringOrBool { case any, local }

    static func schema() throws {
        let record = try AxisRemoteCredentialRecord(flat())
        let data = try record.encoded()
        let decoded = try AxisRemoteCredentialRecord.decode(data)
        try check(decoded == record, "record round-trip")
        try record.checkLive(now: created, reading: false)
        try record.checkLive(now: expires - 1, reading: true)
        try denied(.expired, "expiry exact boundary") { try record.checkLive(now: expires, reading: true) }
        try denied(.corrupt, "future createdAt on restore") { try record.checkLive(now: created - 1, reading: true) }
        try denied(.invalidInput, "future createdAt on save") { try record.checkLive(now: created - 1, reading: false) }
        try denied(.unavailable, "invalid local clock") { try record.checkLive(now: 0, reading: true) }

        for (key, value): (String, Any) in [
            ("version", true), ("version", 1.0), ("version", 2),
            ("endpoint", "https://127.0.0.1:8789"), ("endpoint", "https://8.8.8.8:8789"),
            ("endpoint", "http://192.168.4.7:8789"), ("tlsFingerprint", String(repeating: "A", count: 64)),
            ("role", "admin"), ("actorId", "host-admin"),
            ("actorId", "01234567-89ab-4cde-8fab-0123456789ab"),
            ("actorId", "remote-01234567-89AB-4cde-8fab-0123456789ab"),
            ("createdAt", 0), ("createdAt", NSNumber(value: Double(created))),
            ("expiresAt", expires + 1), ("expiresAt", UInt64.max),
            ("token", String(repeating: "A", count: 42) + "B"), ("token", tokenA + "="),
        ] {
            var bad = flat(); bad[key] = value
            try denied(.invalidInput, "bad record field") { _ = try AxisRemoteCredentialRecord(bad) }
        }
        for key in flat().keys {
            var bad = flat(); bad.removeValue(forKey: key)
            try denied(.invalidInput, "missing record field") { _ = try AxisRemoteCredentialRecord(bad) }
        }
        var extra = flat(); extra["extra"] = false
        try denied(.invalidInput, "unknown field") { _ = try AxisRemoteCredentialRecord(extra) }

        let text = String(decoding: data, as: UTF8.self)
        for altered in [Data(), Data(repeating: 65, count: 2049), Data("[]".utf8),
                        Data((" " + text).utf8),
                        Data(text.replacingOccurrences(of: "\"version\":1", with: "\"version\":1,\"version\":1").utf8),
                        Data(text.replacingOccurrences(of: "\"version\":1", with: "\"version\":1.0").utf8)] {
            try denied(.corrupt, "strict canonical stored bytes") { _ = try AxisRemoteCredentialRecord.decode(altered) }
        }
        _ = try AxisRemoteCredentialCommand(method: "load", arguments: nil)
        _ = try AxisRemoteCredentialCommand(method: "load", arguments: NSNull())
        _ = try AxisRemoteCredentialCommand(method: "save", arguments: ["record": flat()])
        _ = try AxisRemoteCredentialCommand(method: "forget", arguments: ["confirm": true])
        try denied(.invalidInput, "load no arguments") { _ = try AxisRemoteCredentialCommand(method: "load", arguments: [:] as [String: Any]) }
        for confirm: Any in [false, 1, "true", NSNull()] {
            try denied(.invalidInput, "explicit boolean consent") {
                _ = try AxisRemoteCredentialCommand(method: "forget", arguments: ["confirm": confirm])
            }
        }
        try denied(.invalidInput, "forget missing consent") { _ = try AxisRemoteCredentialCommand(method: "forget", arguments: nil) }
        try denied(.invalidInput, "save exact wrapper") { _ = try AxisRemoteCredentialCommand(method: "save", arguments: ["record": flat(), "extra": true]) }
        print("Remote credential exact schema, canonical bytes, time/consent rules: PASS")
    }

    static func normal() throws {
        let api = FakeAPI()
        var now = live
        let store = AxisRemoteCredentialStore(api: api, clock: { now })
        try check(api.reads.isEmpty && api.adds.isEmpty && api.deletes.isEmpty, "no startup calls")
        let missing = try store.load()
        try check(missing == nil, "absent nil")
        let record = try AxisRemoteCredentialRecord(flat())
        try store.save(record)
        try check(api.adds.count == 1, "single add")
        try verifySelector(api.adds[0], synchronization: .local)
        let encoded = try record.encoded()
        try check(api.adds[0][kSecValueData as String] as? Data == encoded, "exact encoded bytes")
        for query in api.reads {
            try verifySelector(query, synchronization: .any)
            try check(query[kSecMatchLimit as String] as? String == kSecMatchLimitAll as String, "read all to detect duplicates")
            for key in [kSecReturnAttributes, kSecReturnData, kSecReturnPersistentRef] {
                try check(query[key as String] as? Bool == true, "read verifies returned attrs/ref")
            }
        }
        try store.save(record)
        let loaded = try store.load()
        try check(loaded == record && api.adds.count == 1 && api.deletes.isEmpty, "exact idempotent")
        let different = try AxisRemoteCredentialRecord(flat(tokenB))
        try denied(.conflict, "different record never overwrite") { try store.save(different) }
        try check(api.adds.count == 1 && api.deletes.isEmpty, "no overwrite/delete")
        now = expires
        try denied(.expired, "expired record retained") { _ = try store.load() }
        try denied(.expired, "expired save denied") { try store.save(record) }
        let new = try AxisRemoteCredentialRecord(flat(tokenB, createdAt: expires))
        try denied(.conflict, "new enrollment requires forget") { try store.save(new) }
        try check(api.items.count == 1 && api.deletes.isEmpty, "expiry no delete")
        try store.forget()
        try check(api.deletes.count == 1 && api.items.isEmpty, "explicit expired forget")
        let delete = api.deletes[0]
        try verifySelector(delete, synchronization: .local)
        try check(delete[kSecValuePersistentRef as String] as? Data == Data([1]), "delete exact ref")
        try store.forget()
        try check(api.deletes.count == 1, "absent forget idempotent")
        try store.save(new)
        let newLoaded = try store.load()
        try check(newLoaded == new, "explicit new after forget")
        print("Fixed Keychain selectors, add/readback, idempotence, conflict/expiry and explicit reference forget: PASS")
    }

    static func corruptionAndRace() throws {
        let record = try AxisRemoteCredentialRecord(flat())
        let other = try AxisRemoteCredentialRecord(flat(tokenB))
        let bytes = try record.encoded(), otherBytes = try other.encoded()
        let api = FakeAPI(), store = AxisRemoteCredentialStore(api: api, clock: { live })
        api.items = [item(Data([0]))]
        try denied(.corrupt, "malformed data load") { _ = try store.load() }
        try denied(.corrupt, "malformed data no overwrite") { try store.save(record) }
        try check(api.deletes.isEmpty && api.adds.isEmpty, "corrupt not deleted")
        try store.forget()
        try check(api.items.isEmpty && api.deletes.count == 1, "explicit corrupt-data forget by verified ref")
        for (key, value): (String, Any) in [
            (kSecAttrService as String, "unrelated"),
            (kSecAttrAccount as String, "wrong-account"),
            (kSecAttrAccessible as String, kSecAttrAccessibleAfterFirstUnlock),
            (kSecAttrSynchronizable as String, true),
            (kSecAttrSynchronizable as String, 0),
            (kSecClass as String, kSecClassInternetPassword),
            (kSecClass as String, 123),
            (kSecValuePersistentRef as String, Data()),
            (kSecAttrAccessGroup as String, ""),
        ] {
            var bad = item(bytes); bad[key] = value; api.items = [bad]
            try denied(.corrupt, "invalid keychain attributes load") { _ = try store.load() }
            try denied(.corrupt, "invalid metadata forget") { try store.forget() }
            try check(api.deletes.count == 1, "metadata mismatch never delete")
        }
        api.items = [item(bytes), item(otherBytes, ref: Data([2]))]
        try denied(.corrupt, "duplicate read") { _ = try store.load() }
        try denied(.corrupt, "duplicate save") { try store.save(record) }
        try denied(.corrupt, "duplicate forget") { try store.forget() }
        for (status, expected) in [(errSecInteractionNotAllowed, AxisRemoteCredentialError.locked),
                                  (errSecAuthFailed, .locked), (errSecNotAvailable, .unavailable),
                                  (errSecMissingEntitlement, .unavailable), (errSecDecode, .corrupt),
                                  (errSecParam, .storageDenied)] {
            api.plannedReads = [(status, nil)]
            try denied(expected, "bounded keychain error") { _ = try store.load() }
        }
        api.items = []
        api.addHook = { _ in api.items = [item(bytes)]; return errSecDuplicateItem }
        try store.save(record) // duplicate race, same exact item, idempotent
        api.items = []
        api.addHook = { _ in api.items = [item(otherBytes)]; return errSecDuplicateItem }
        try denied(.conflict, "duplicate race different record") { try store.save(record) }
        api.items = []
        api.addHook = { _ in errSecDuplicateItem }
        try denied(.conflict, "duplicate race disappeared") { try store.save(record) }
        api.addHook = { _ in api.items = [item(otherBytes)]; return errSecSuccess }
        try denied(.conflict, "add readback mismatch") { try store.save(record) }
        api.addHook = nil
        let beforeDelete = api.deletes.count
        api.plannedReads = [(errSecSuccess, [item(bytes)]), (errSecSuccess, [item(otherBytes, ref: Data([2]))])]
        try denied(.conflict, "changed before delete") { try store.forget() }
        try check(api.deletes.count == beforeDelete, "no deletion of replacement")
        api.items = [item(bytes)]
        api.deleteHook = { _ in api.items = [item(otherBytes, ref: Data([2]))]; return errSecItemNotFound }
        try denied(.conflict, "new item after old ref removed") { try store.forget() }
        try check(api.deletes.count == beforeDelete + 1, "single exact delete attempt")
        try check(api.items[0][kSecValueData as String] as? Data == otherBytes, "new item intact")
        api.items = [item(bytes)]
        api.deleteHook = { _ in api.items = []; return errSecItemNotFound }
        try store.forget()
        try check(api.items.isEmpty, "disappeared exact item no repeated delete")
        // Break fake closures' captures before exit.
        api.addHook = nil; api.deleteHook = nil
        print("Corrupt/duplicate/locked attributes and add/delete race fail-closed tests: PASS")
    }

    static func main() throws {
        try schema()
        try normal()
        try corruptionAndRace()
    }
}
