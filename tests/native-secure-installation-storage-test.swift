// Synthetic only: no production adapter initialization, no Keychain calls,
// no Secure Enclave access. Wrapped data is a random fixture lookup handle;
// fixture software key exists only in process memory and is never exported.
import Foundation
import CryptoKit
import Security

private enum TestError: Error { case failed }
private func expect(_ ok: Bool, _ label: String) throws {
    guard ok else { print("FAIL: \(label)"); throw TestError.failed }
}
private func rejects(_ expected: AxisSecureInstallationFailure, _ op: () throws -> Void) throws {
    do { try op() } catch let error as AxisSecureInstallationFailure { try expect(error == expected, "expected \(expected), got \(error)"); return }
    throw TestError.failed
}
private final class FixtureKey: AxisInstallationSigningKey {
    // Deliberately models the trusted API's guarantee; NOT hardware proof.
    let protection = AxisInstallationKeyProtection.secureEnclaveThisDeviceOnly
    private let key = P256.Signing.PrivateKey()
    func publicKeyX963() throws -> Data { key.publicKey.x963Representation }
    func signSHA256P1363(_ transcript: Data) throws -> Data { try key.signature(for: transcript).rawRepresentation }
}
private final class FixtureEnclave: AxisInstallationEnclaveAPI {
    var isAvailable = true, creates = 0, restores = 0
    var lookup = [Data: FixtureKey]()
    var substitute = false, onCreate: (() -> Void)?, onRestore: (() -> Void)?
    func create() throws -> AxisWrappedInstallationKey {
        creates += 1
        let key = FixtureKey(), token = Data(UUID().uuidString.utf8)
        lookup[token] = key; onCreate?()
        return AxisWrappedInstallationKey(signer: key, wrapped: token)
    }
    func restore(_ wrapped: Data) throws -> any AxisInstallationSigningKey {
        restores += 1; onRestore?()
        if substitute { return FixtureKey() }
        guard let key = lookup[wrapped] else { throw AxisSecureInstallationFailure.recordDecode }
        return key
    }
}
private final class FixtureItems: AxisInstallationItemAPI {
    var rows = [String: [String: Any]](), queries = 0, adds = 0
    var locked = false, statusOverride: OSStatus?, nextAdd: OSStatus?, persistOnUnknown = false
    var mutateQuery: ((Int, Bool, inout [String: Any]) -> Void)?, onAdd: (() -> Void)?
    var duplicateInventory = false, omitLocal = false, omitInventory = false
    var badQuery = false, wrongShape = false
    var syncExists = false, syncStatus:OSStatus?, duplicateLocal = false, numericProofs=0
    func copy(_ query: [String: Any]) -> (OSStatus, Any?) {
        queries += 1
        let all = query[kSecMatchLimit as String] as? String == kSecMatchLimitAll as String
        let sync = query[kSecAttrSynchronizable as String]
        let syncOnly = (sync as? Bool) == true
        let localOnly = all && sync == nil
        guard query[kSecClass as String] as? String == kSecClassGenericPassword as String,
              query[kSecAttrService as String] as? String == AxisSecureInstallationKeyStorage.service,
              query[kSecAttrAccessGroup as String] as? String == "FAKETEAM.org.axis.fixture",
              let account = query[kSecAttrAccount as String] as? String,
              query[kSecReturnAttributes as String] as? Bool == true,
              all ? ((sync as? String == kSecAttrSynchronizableAny as String || syncOnly || localOnly) && query[kSecReturnData as String] == nil && query[kSecReturnPersistentRef as String] == nil) :
                  (query[kSecAttrSynchronizable as String] == nil && query[kSecReturnData as String] as? Bool == true && query[kSecReturnPersistentRef as String] as? Bool == true && query[kSecMatchLimit as String] as? String == kSecMatchLimitOne as String)
        else { badQuery = true; return (errSecParam, nil) }
        if locked { return (errSecInteractionNotAllowed, nil) }
        if syncOnly { numericProofs+=1; if let syncStatus {return(syncStatus,nil)};if !syncExists{return(errSecItemNotFound,nil)} }

        if let statusOverride { return (statusOverride, nil) }
        guard !(all ? omitInventory : omitLocal), var value = rows[account] else { return (errSecItemNotFound, nil) }
        if wrongShape { return (errSecSuccess, "invalid") }
        mutateQuery?(queries, all, &value)
        if all {
            value.removeValue(forKey: kSecValueData as String)
            value.removeValue(forKey: kSecValuePersistentRef as String)
            return (errSecSuccess, (duplicateInventory || (localOnly && duplicateLocal)) ? [value, value] : [value])
        }
        return (errSecSuccess, value)
    }
    func add(_ attrs: [String: Any]) -> OSStatus {
        adds += 1; onAdd?()
        guard attrs[kSecClass as String] as? String == kSecClassGenericPassword as String,
              attrs[kSecAttrService as String] as? String == AxisSecureInstallationKeyStorage.service,
              attrs[kSecAttrAccessGroup as String] as? String == "FAKETEAM.org.axis.fixture",
              attrs[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String,
              attrs[kSecAttrSynchronizable as String] == nil, attrs[kSecReturnData as String] == nil,
              let account = attrs[kSecAttrAccount as String] as? String else { badQuery = true; return errSecParam }
        guard rows[account] == nil else { return errSecDuplicateItem }
        if let nextAdd, !persistOnUnknown { return nextAdd }
        var stored = attrs
        stored[kSecAttrSynchronizable as String] = false
        stored[kSecAttrCreationDate as String] = Date(timeIntervalSince1970: 1_800_000_000)
        stored[kSecAttrModificationDate as String] = Date(timeIntervalSince1970: 1_800_000_000)
        stored[kSecValuePersistentRef as String] = Data(UUID().uuidString.utf8)
        rows[account] = stored
        return nextAdd ?? errSecSuccess
    }
}
private final class Scenario {
    let items = FixtureItems(), enclave = FixtureEnclave()
    var unlocked = true
    lazy var store: AxisSecureInstallationKeyStorage = try! AxisSecureInstallationKeyStorage(
        appPrivateAccessGroup: "FAKETEAM.org.axis.fixture", protectedDataAvailable: { [unowned self] in self.unlocked }, items: items, enclave: enclave)
}
private func namespace(_ journal: String = "b", runtime: String = "a", endpoint: String = "https://192.168.1.9:8789") throws -> AxisInstallationJournal {
    AxisInstallationJournal(scope: try AxisPinnedRemoteScope(endpoint: endpoint, tlsFingerprint: String(repeating: "c", count: 64), runtimeId: String(repeating: runtime, count: 64), journalId: String(repeating: journal, count: 64)))
}
private func create(_ s: Scenario, _ n: AxisInstallationJournal) throws -> Data {
    guard case .created(let publicKey) = try s.store.createIfAbsent(n) else { throw TestError.failed }
    return publicKey
}
private func read(_ s: Scenario, _ n: AxisInstallationJournal) throws -> AxisStoredInstallationKey {
    guard case .present(let record) = try s.store.read(n) else { throw TestError.failed }
    return record
}
@main private struct Tests {
    static func main() throws {
        let n = try namespace(), other = try namespace("d"), otherRuntime = try namespace(runtime: "e")
        let tag = AxisSecureInstallationKeyStorage.applicationTag(n)
        try expect(tag.count == 64 && tag != AxisSecureInstallationKeyStorage.applicationTag(other), "journal-scoped hashed tag")
        try expect(tag != AxisSecureInstallationKeyStorage.applicationTag(otherRuntime), "runtime isolation")
        try expect(tag == AxisSecureInstallationKeyStorage.applicationTag(try namespace(endpoint: "https://192.168.2.9:8789")), "endpoint move preserves key namespace")
        let s = Scenario()
        guard case .absent = try s.store.read(n) else { throw TestError.failed }
        try expect(s.enclave.creates == 0 && s.items.adds == 0, "read cannot create")
        let publicKey = try create(s, n)
        let record = try read(s, n)
        try expect(record.namespace == n && (try record.signer.publicKeyX963()) == publicKey, "exact persisted key")
        let message = Data("fixture message".utf8), signature = try record.signer.signSHA256P1363(message)
        let key = try P256.Signing.PublicKey(x963Representation: publicKey)
        try expect(signature.count == 64 && key.isValidSignature(try P256.Signing.ECDSASignature(rawRepresentation: signature), for: message), "raw P1363 signature verified")
        guard case .alreadyPresent = try s.store.createIfAbsent(n) else { throw TestError.failed }
        try expect(s.enclave.creates == 1 && s.items.adds == 1 && !s.items.badQuery, "add-only existing record unchanged")
        let otherKey = try create(s, other)
        try expect(otherKey != publicKey, "independent journal key")
        let storedOther = s.items.rows[AxisSecureInstallationKeyStorage.applicationTag(other)]!
        s.items.rows[tag]?[kSecValueData as String] = storedOther[kSecValueData as String]
        try rejects(.recordDecode) { _ = try s.store.read(n) }
        print("PASS: exact namespace, opaque envelope, signatures, add-only")

        let missing = Scenario(); _ = try create(missing, n)
        missing.items.rows[tag]?.removeValue(forKey: kSecAttrSynchronizable as String)
        try rejects(.syncMissing) { _ = try missing.store.read(n) }
        try rejects(.syncMissing) { _ = try missing.store.createIfAbsent(n) }
        try expect(missing.enclave.creates == 1 && missing.items.adds == 1, "no replacement of malformed record")
        for (value, error) in [("0" as Any, AxisSecureInstallationFailure.syncInvalid), (NSNumber(value:0.5) as Any,.syncInvalid), (NSNumber(value:1) as Any,.syncUnexpected), (true as Any, .syncUnexpected)] {
            let x = Scenario(); _ = try create(x, n); x.items.rows[tag]?[kSecAttrSynchronizable as String] = value
            try rejects(error) { _ = try x.store.read(n) }
        }
        let numeric=Scenario(); _ = try create(numeric,n)
        numeric.items.rows[tag]?[kSecAttrSynchronizable as String]=NSNumber(value:0)
        _ = try read(numeric,n)
        try expect(numeric.items.numericProofs >= 4 && !numeric.items.badQuery,"numeric zero exact local query proofs before/after data")
        numeric.items.syncExists=true
        try rejects(.syncUnexpected){_ = try numeric.store.read(n)}
        numeric.items.syncExists=false;numeric.items.syncStatus=errSecInteractionNotAllowed
        try rejects(.locked){_ = try numeric.store.read(n)}
        numeric.items.syncStatus=nil;numeric.items.duplicateLocal=true
        try rejects(.inventoryShape){_ = try numeric.store.read(n)}
        numeric.items.duplicateLocal=false
        numeric.items.rows[tag]?[kSecAttrSynchronizable as String]=false
        numeric.items.mutateQuery={_, all, value in if !all {value[kSecAttrSynchronizable as String]=NSNumber(value:0)}}
        _ = try read(numeric,n) // data-only representation difference
        for key in [kSecClass, kSecAttrService, kSecAttrAccount, kSecAttrAccessGroup, kSecAttrAccessible, kSecAttrGeneric] {
            let x = Scenario(); _ = try create(x, n); x.items.rows[tag]?[key as String] = "wrong"
            try rejects(.profile) { _ = try x.store.read(n) }
        }
        let omittedClass = Scenario(); _ = try create(omittedClass, n)
        omittedClass.items.rows[tag]?.removeValue(forKey: kSecClass as String)
        _ = try read(omittedClass, n) // exact selector supplies class
        let malformed = Scenario(); _ = try create(malformed, n)
        malformed.items.rows[tag]?[kSecValueData as String] = Data([1,2,3])
        try rejects(.recordDecode) { _ = try malformed.store.createIfAbsent(n) }
        try expect(malformed.enclave.creates == 1 && malformed.items.adds == 1, "corrupt existing record not replaced or reported valid")
        let duplicate = Scenario(); _ = try create(duplicate, n); duplicate.items.duplicateInventory = true
        try rejects(.conflict) { _ = try duplicate.store.createIfAbsent(n) }
        let locked = Scenario(); locked.unlocked = false
        try rejects(.locked) { _ = try locked.store.createIfAbsent(n) }
        try expect(locked.items.queries == 0 && locked.enclave.creates == 0, "protected data unavailable")
        locked.unlocked = true; locked.items.locked = true
        try rejects(.locked) { _ = try locked.store.createIfAbsent(n) }
        try expect(locked.enclave.creates == 0, "Keychain locked never absence")
        let noEnclave = Scenario(); noEnclave.enclave.isAvailable = false
        try rejects(.unavailable) { _ = try noEnclave.store.createIfAbsent(n) }
        try expect(noEnclave.store.creationProtection == .unsupported && noEnclave.items.queries == 0, "no fallback")
        let unknown = Scenario(); unknown.items.statusOverride = errSecMissingEntitlement
        try rejects(.queryStatus) { _ = try unknown.store.createIfAbsent(n) }
        try expect(unknown.enclave.creates == 0, "unknown status not absence")
        print("PASS: strict metadata, synced/corrupt/locked/unknown, no fallback")

        let race = Scenario()
        race.items.nextAdd = errSecDuplicateItem
        guard case .alreadyPresent = try race.store.createIfAbsent(n) else { throw TestError.failed }
        try expect(race.items.adds == 1 && race.enclave.creates == 1, "no duplicate retry")
        let uncertain = Scenario(); uncertain.items.nextAdd = errSecNotAvailable; uncertain.items.persistOnUnknown = true
        try rejects(.addUnknown) { _ = try uncertain.store.createIfAbsent(n) }
        try expect(uncertain.items.adds == 1 && uncertain.items.rows[tag] != nil, "preserve uncertain committed record")
        guard case .alreadyPresent = try uncertain.store.createIfAbsent(n) else { throw TestError.failed }
        try expect(uncertain.enclave.creates == 1, "no uncertain replacement")
        let changed = Scenario(); _ = try create(changed, n); changed.items.omitLocal = true
        try rejects(.changed) { _ = try changed.store.read(n) }
        changed.items.omitLocal = false; changed.items.mutateQuery = { index, all, result in
            if !all && index % 4 == 0 { result[kSecValuePersistentRef as String] = Data([1,2,3]) }
        }
        try rejects(.changed) { _ = try changed.store.read(n) }
        let afterRestore = Scenario(); _ = try create(afterRestore, n)
        afterRestore.enclave.onRestore = { afterRestore.items.rows.removeValue(forKey: tag) }
        try rejects(.changed) { _ = try afterRestore.store.read(n) }
        let mismatch = Scenario(); _ = try create(mismatch, n); mismatch.enclave.substitute = true
        try rejects(.keyMismatch) { _ = try mismatch.store.read(n) }
        let unreadback = Scenario(); unreadback.items.onAdd = { unreadback.items.omitLocal = true }
        try rejects(.changed) { _ = try unreadback.store.createIfAbsent(n) }
        try expect(unreadback.items.adds == 1 && unreadback.items.rows[tag] != nil, "failed readback preserves item")
        let proofScenario = Scenario()
        let now: Int64 = 1_800_000_000_000
        let proofSigner = AxisInstallationProofSigner(store: proofScenario.store, clock: { now })
        let invite = try AxisEnrollmentV2Invitation(["v": 2, "endpoint": "https://192.168.1.9:8789",
            "tlsFingerprint": String(repeating: "c", count: 64), "runtimeId": n.runtimeId, "journalId": n.journalId,
            "mode": "enroll", "target": NSNull(), "code": String(repeating: "A", count: 43), "expiresAt": now + 300_000])
        let consent = try AxisEnrollmentApproval(invitation: invite, name: "Fixture", verifiedScope: invite.scope, confirmed: true, permitNewKey: true)
        let proof = try proofSigner.proof(invitation: invite, name: "Fixture", verifiedScope: invite.scope, approval: consent)
        try AxisEnrollmentTranscript.verify(invitation: invite, publicKey: proof.publicKey, name: proof.name, signature: proof.signature)
        try expect(proofScenario.enclave.creates == 1 && proofScenario.items.adds == 1, "proof integrated with fake storage")
        print("PASS: duplicate/uncertain add, concurrent readback change and key substitution; proof integration")
    }
}
