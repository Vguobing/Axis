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
                    stage: AxisRemoteCredentialStage? = nil, _ action: () throws -> Void) throws {
    do { try action() }
    catch let actual as AxisRemoteCredentialError {
        try check(actual == error && stage == nil, label); return
    }
    catch let actual as AxisRemoteCredentialFailure {
        try check(actual.code == error && (stage == nil || actual.stage == stage), label); return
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
private func metadata(_ item: [String: Any]) -> [String: Any] {
    item.filter { key, _ in key != kSecValueData as String && key != kSecValuePersistentRef as String }
}
private func readCycle(_ item: [String: Any]) -> [(OSStatus, Any?)] {
    [(errSecSuccess, [metadata(item)]), (errSecSuccess, item), (errSecSuccess, [metadata(item)])]
}
private final class FakeAPI: AxisRemoteCredentialKeychainAPI {
    var items = [[String: Any]]()
    var reads = [[String: Any]](), adds = [[String: Any]](), deletes = [[String: Any]]()
    var plannedReads = [(OSStatus, Any?)]()
    var addHook: (([String: Any]) -> OSStatus)?
    var deleteHook: (([String: Any]) -> OSStatus)?
    func copyMatching(_ query: [String: Any]) -> (OSStatus, Any?) {
        reads.append(query)
        let all = query[kSecMatchLimit as String] as? String == kSecMatchLimitAll as String
        let one = query[kSecMatchLimit as String] as? String == kSecMatchLimitOne as String
        let anySync = query[kSecAttrSynchronizable as String] as? String == kSecAttrSynchronizableAny as String
        let onlySync = (query[kSecAttrSynchronizable as String] as? NSNumber).map {
            CFGetTypeID($0) == CFBooleanGetTypeID() && $0.boolValue
        } == true
        let group = query[kSecAttrAccessGroup as String] as? String
        let local = query[kSecAttrSynchronizable as String] == nil
        let data = query[kSecReturnData as String] as? Bool == true
        let ref = query[kSecReturnPersistentRef as String] as? Bool == true
        let attrs = query[kSecReturnAttributes as String] as? Bool == true
        // Model Apple's actual supported password queries, not invented
        // combinations. Match-limit-all cannot return password data; sync-any
        // metadata must not expose secrets or request persistent references.
        guard attrs && ((all && (anySync || ((onlySync || local) && group != nil)) && !data && !ref) ||
                       (one && local && data && ref))
        else { return (errSecParam, nil) }
        if !plannedReads.isEmpty { return plannedReads.removeFirst() }
        let matching = items.filter { item in
            if let group, item[kSecAttrAccessGroup as String] as? String != group { return false }
            let isSync = (item[kSecAttrSynchronizable as String] as? NSNumber)?.boolValue == true
            return anySync || (onlySync && isSync) || (local && !isSync)
        }
        if all { return matching.isEmpty ? (errSecItemNotFound, nil) : (errSecSuccess, matching.map(metadata)) }
        guard let item = matching.first else { return (errSecItemNotFound, nil) }
        return (errSecSuccess, item)
    }
    func add(_ query: [String: Any]) -> OSStatus {
        adds.append(query)
        if let hook = addHook { return hook(query) }
        guard items.isEmpty else { return errSecDuplicateItem }
        guard query[kSecAttrSynchronizable as String] == nil,
              let data = query[kSecValueData as String] as? Data else { return errSecParam }
        items = [item(data)]
        return errSecSuccess
    }
    func delete(_ query: [String: Any]) -> OSStatus {
        deletes.append(query)
        if let hook = deleteHook { return hook(query) }
        guard query[kSecAttrSynchronizable as String] == nil,
              let ref = query[kSecValuePersistentRef as String] as? Data else { return errSecParam }
        guard let index = items.firstIndex(where: { $0[kSecValuePersistentRef as String] as? Data == ref })
        else { return errSecItemNotFound }
        items.remove(at: index)
        return errSecSuccess
    }
}

@main
struct NativeRemoteCredentialTest {
    static func verifySelector(_ query: [String: Any], synchronization: Selection) throws {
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
        case .localRead, .localMutation:
            try check(query[kSecAttrSynchronizable as String] == nil, "default non-synchronizable")
            if synchronization == .localMutation {
                try check(query[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String,
                          "this-device-only unlocked")
            }
        }
    }
    enum Selection { case any, localRead, localMutation }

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
        try verifySelector(api.adds[0], synchronization: .localMutation)
        let encoded = try record.encoded()
        try check(api.adds[0][kSecValueData as String] as? Data == encoded, "exact encoded bytes")
        for query in api.reads {
            if query[kSecMatchLimit as String] as? String == kSecMatchLimitAll as String {
                try verifySelector(query, synchronization: .any)
                try check(query[kSecReturnAttributes as String] as? Bool == true, "enumerate attributes")
                try check(query[kSecReturnData as String] == nil && query[kSecReturnPersistentRef as String] == nil,
                          "no secrets or persistent refs in all-items query")
            } else {
                try verifySelector(query, synchronization: .localRead)
                try check(query[kSecMatchLimit as String] as? String == kSecMatchLimitOne as String, "single local only")
                for key in [kSecReturnAttributes, kSecReturnData, kSecReturnPersistentRef] {
                    try check(query[key as String] as? Bool == true, "read verifies returned attrs/ref")
                }
            }
        }
        let unsupported = [kSecMatchLimit as String: kSecMatchLimitAll,
                           kSecAttrSynchronizable as String: kSecAttrSynchronizableAny,
                           kSecReturnAttributes as String: true, kSecReturnData as String: true,
                           kSecReturnPersistentRef as String: true] as [String: Any]
        try check(api.copyMatching(unsupported).0 == errSecParam, "Apple rejects old query")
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
        try verifySelector(delete, synchronization: .localMutation)
        try check(delete[kSecValuePersistentRef as String] as? Data == Data([1]), "delete exact ref")
        try store.forget()
        try check(api.deletes.count == 1, "absent forget idempotent")
        try store.save(new)
        let newLoaded = try store.load()
        try check(newLoaded == new, "explicit new after forget")
        print("Fixed Keychain selectors, add/readback, idempotence, conflict/expiry and explicit reference forget: PASS")
    }

    static func numericSyncCompatibility() throws {
        let record = try AxisRemoteCredentialRecord(flat())
        let bytes = try record.encoded()
        let api = FakeAPI(), store = AxisRemoteCredentialStore(api: api, clock: { live })
        let syncKey = kSecAttrSynchronizable as String
        let groupKey = kSecAttrAccessGroup as String
        var numeric = item(bytes)
        numeric[syncKey] = NSNumber(value: 0)
        try check(CFGetTypeID(numeric[syncKey] as! NSNumber) == CFNumberGetTypeID(),
                  "fixture must actually be CFNumber, not CFBoolean")
        api.items = [numeric]
        let loaded = try store.load()
        try check(loaded == record, "numeric zero restores exact record via query proof")
        try check(api.reads.count == 7 && api.adds.isEmpty && api.deletes.isEmpty,
                  "proof before and after exact read, no mutation")
        let expectedGroup = numeric[groupKey] as! String
        for index in [1, 2, 4 + 1, 4 + 2] {
            let query = api.reads[index]
            try check(query[groupKey] as? String == expectedGroup, "proof scoped to exact access group")
            try check(query[kSecMatchLimit as String] as? String == kSecMatchLimitAll as String &&
                      query[kSecReturnAttributes as String] as? Bool == true &&
                      query[kSecReturnData as String] == nil &&
                      query[kSecReturnPersistentRef as String] == nil, "attributes-only proof")
        }
        for index in [1, 5] {
            let flag = api.reads[index][syncKey] as? NSNumber
            try check(flag.map { CFGetTypeID($0) == CFBooleanGetTypeID() && $0.boolValue } == true,
                      "explicit sync-only query")
        }
        try check(api.reads[2][syncKey] == nil && api.reads[6][syncKey] == nil, "documented local-only query")
        try check(api.reads[3][groupKey] as? String == expectedGroup && api.reads[3][syncKey] == nil,
                  "data read exact group and local-only")
        try store.save(record)
        try check(api.adds.isEmpty && api.deletes.isEmpty, "exact restore never overwrites")
        let all: (OSStatus, Any?) = (errSecSuccess, [metadata(numeric)])
        let noSync: (OSStatus, Any?) = (errSecItemNotFound, nil)
        let local: (OSStatus, Any?) = (errSecSuccess, [metadata(numeric)])
        var synced = numeric
        synced[syncKey] = true
        api.plannedReads = [all, (errSecSuccess, [metadata(synced)])]
        try denied(.corrupt, "sync collision even with singleton sync-any", stage: .syncUnexpected) { _ = try store.load() }
        api.plannedReads = [all, (errSecInteractionNotAllowed, nil)]
        try denied(.locked, "sync status unknown", stage: .metadataStatus) { _ = try store.load() }
        api.plannedReads = [all, (errSecItemNotFound, [metadata(synced)])]
        try denied(.corrupt, "contradictory no-sync result", stage: .metadataShape) { _ = try store.load() }
        api.plannedReads = [all, noSync, (errSecItemNotFound, nil)]
        try denied(.conflict, "missing local proof", stage: .metadataChanged) { _ = try store.load() }
        api.plannedReads = [all, noSync, (errSecSuccess, [metadata(numeric), metadata(numeric)])]
        try denied(.corrupt, "duplicate local proof", stage: .metadataShape) { _ = try store.load() }
        var wrongGroup = numeric; wrongGroup[groupKey] = "SYNTHETIC.other"
        api.plannedReads = [all, noSync, (errSecSuccess, [metadata(wrongGroup)])]
        try denied(.conflict, "wrong group in local proof", stage: .metadataChanged) { _ = try store.load() }
        api.plannedReads = [all, noSync, local, (errSecSuccess, numeric), all,
                            (errSecSuccess, [metadata(synced)])]
        try denied(.corrupt, "late sync collision", stage: .syncUnexpected) { _ = try store.load() }
        var noGroup = numeric; noGroup.removeValue(forKey: groupKey)
        api.plannedReads = [(errSecSuccess, [metadata(noGroup)])]
        try denied(.corrupt, "numeric zero without access group", stage: .syncInvalid) { _ = try store.load() }
        try check(api.adds.isEmpty && api.deletes.isEmpty, "failed proofs never mutate")
    }

    static func corruptionAndRace() throws {
        let record = try AxisRemoteCredentialRecord(flat())
        let other = try AxisRemoteCredentialRecord(flat(tokenB))
        let bytes = try record.encoded(), otherBytes = try other.encoded()
        let api = FakeAPI(), store = AxisRemoteCredentialStore(api: api, clock: { live })
        api.items = [item(Data([0]))]
        try denied(.corrupt, "malformed data load", stage: .recordDecode) { _ = try store.load() }
        try denied(.corrupt, "malformed data no overwrite") { try store.save(record) }
        try check(api.deletes.isEmpty && api.adds.isEmpty, "corrupt not deleted")
        try store.forget()
        try check(api.items.isEmpty && api.deletes.count == 1, "explicit corrupt-data forget by verified ref")
        for (key, value): (String, Any) in [
            (kSecAttrService as String, "unrelated"),
            (kSecAttrAccount as String, "wrong-account"),
            (kSecAttrAccessible as String, kSecAttrAccessibleAfterFirstUnlock),
            (kSecAttrSynchronizable as String, true),
            (kSecAttrSynchronizable as String, 2),
            (kSecAttrSynchronizable as String, "0"),
            (kSecAttrSynchronizable as String, -1),
            (kSecAttrSynchronizable as String, 0.5),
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
        try denied(.corrupt, "duplicate read", stage: .metadataShape) { _ = try store.load() }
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
        // A successful add may have committed even if its exact read-back
        // fails. Leave it intact; a later explicit exact save is idempotent.
        api.items = []
        api.addHook = { query in
            api.items = [item(query[kSecValueData as String] as! Data)]
            api.plannedReads = [(errSecSuccess, [metadata(api.items[0])]), (errSecParam, nil)]
            return errSecSuccess
        }
        try denied(.storageDenied, "add committed, single read-back failed") { try store.save(record) }
        let afterUncertain = api.adds.count
        api.addHook = nil
        try store.save(record)
        try check(api.adds.count == afterUncertain && api.items.count == 1, "explicit same-record save is idempotent")
        // Metadata inventory can change between the attributes-only and
        // exact-read stages. Never treat disappearance as an empty vault.
        api.plannedReads = [(errSecSuccess, [metadata(item(bytes))]), (errSecItemNotFound, nil)]
        try denied(.conflict, "vanished during exact read") { _ = try store.load() }
        api.plannedReads = [(errSecSuccess, [metadata(item(bytes))]), (errSecSuccess, item(bytes)),
                            (errSecSuccess, [metadata(item(bytes)), metadata(item(otherBytes))])]
        try denied(.corrupt, "duplicate appeared during exact read") { _ = try store.load() }
        var modified = item(bytes)
        modified[kSecAttrModificationDate as String] = Date(timeIntervalSince1970: 2)
        api.plannedReads = [(errSecSuccess, [metadata(item(bytes))]), (errSecSuccess, modified)]
        try denied(.conflict, "metadata changed during read") { _ = try store.load() }
        api.plannedReads = [(errSecSuccess, [metadata(item(bytes))]), (errSecSuccess, [item(bytes)])]
        try denied(.corrupt, "single read rejects array response", stage: .singleShape) { _ = try store.load() }
        for (key, value): (String, Any) in [
            (kSecClass as String, kSecClassInternetPassword),
            (kSecAttrService as String, "unexpected"),
            (kSecAttrAccount as String, "unexpected"),
            (kSecAttrAccessible as String, kSecAttrAccessibleAfterFirstUnlock),
            (kSecAttrSynchronizable as String, true),
        ] {
            var changed = item(bytes); changed[key] = value
            api.plannedReads = [(errSecSuccess, [metadata(item(bytes))]), (errSecSuccess, changed)]
            let stage: AxisRemoteCredentialStage = key == kSecAttrAccessible as String ? .accessibilityMismatch
                : key == kSecAttrSynchronizable as String ? .syncUnexpected : .singleProfile
            try denied(.corrupt, "single read independently verifies metadata", stage: stage) { _ = try store.load() }
        }
        var absentSync = item(bytes); absentSync.removeValue(forKey: kSecAttrSynchronizable as String)
        api.plannedReads = [(errSecSuccess, [metadata(absentSync)])]
        try denied(.corrupt, "no proof of nonsync metadata", stage: .syncMissing) { _ = try store.load() }
        var invalidSync = item(bytes); invalidSync[kSecAttrSynchronizable as String] = "false"
        api.plannedReads = [(errSecSuccess, [metadata(invalidSync)])]
        try denied(.corrupt, "non-boolean nonnumeric sync flag", stage: .syncUnsupportedType) { _ = try store.load() }
        invalidSync[kSecAttrSynchronizable as String] = 1
        api.plannedReads = [(errSecSuccess, [metadata(invalidSync)])]
        try denied(.corrupt, "numeric sync flag nonzero", stage: .syncNonzero) { _ = try store.load() }
        api.plannedReads = [(errSecSuccess, [item(bytes)])]
        try denied(.corrupt, "unexpected secret/ref in metadata result") { _ = try store.load() }
        var changedGroup = item(bytes); changedGroup[kSecAttrAccessGroup as String] = "SYNTHETIC.other"
        api.plannedReads = [(errSecSuccess, [metadata(item(bytes))]), (errSecSuccess, item(bytes)),
                            (errSecSuccess, [metadata(changedGroup)])]
        try denied(.conflict, "group changed before final enumeration", stage: .metadataChanged) { _ = try store.load() }
        let beforeDelete = api.deletes.count
        api.plannedReads = readCycle(item(bytes)) + readCycle(item(otherBytes, ref: Data([2])))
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
        try check(AxisDeviceModelLabel.label(machine: "iPhone16,2") == "iPhone 15 Pro Max", "exact Apple profile label")
        try check(AxisDeviceModelLabel.label(machine: "iPhone16,1") == "iPhone 15 Pro", "distinct phone model")
        try check(AxisDeviceModelLabel.label(machine: "iPhone10,3") == "iPhone X", "represented model alias")
        try check(AxisDeviceModelLabel.label(machine: "iPhone99,999") == "iPhone", "unknown model generic")
        try check(AxisDeviceModelLabel.label(machine: "iPad99,1") == "iPad", "unknown iPad generic")
        try check(AxisDeviceModelLabel.label(machine: "arm64") == "iPhone", "simulator arch not exposed")
        print("Display-only device model mapping: PASS")
        try schema()
        try normal()
        try numericSyncCompatibility()
        try corruptionAndRace()
    }
}
