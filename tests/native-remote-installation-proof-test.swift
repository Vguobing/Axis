// Synthetic-only P-256 signing fixture. No SecItem, Secure Enclave, device
// identifier, real invitation, persistent key, filesystem or network access.
import Foundation
import CryptoKit

private enum FixtureError: Error { case failed, unavailable }
private func check(_ ok: @autoclosure () -> Bool, _ message: String) throws {
    guard ok() else { print("FAIL: \(message)"); throw FixtureError.failed }
}
private func denied(_ code: AxisInstallationProofError, _ message: String, _ work: () throws -> Void) throws {
    do { try work() }
    catch let failure as AxisInstallationProofError { try check(failure == code, message); return }
    throw FixtureError.failed
}
private final class FixtureKey: AxisInstallationSigningKey {
    let key: P256.Signing.PrivateKey
    var protection: AxisInstallationKeyProtection = .syntheticEphemeral
    var signs = 0
    var wrongSigningKey: P256.Signing.PrivateKey?
    var wrongPublic: Data?
    var onSign: (() -> Void)?
    init(_ key: P256.Signing.PrivateKey = P256.Signing.PrivateKey()) { self.key = key }
    func publicKeyX963() throws -> Data { wrongPublic ?? key.publicKey.x963Representation }
    func signSHA256P1363(_ transcript: Data) throws -> Data {
        signs += 1
        onSign?()
        return try (wrongSigningKey ?? key).signature(for: transcript).rawRepresentation
    }
}
private final class FixtureStore: AxisInstallationKeyStorage {
    var creationProtection: AxisInstallationKeyProtection = .syntheticEphemeral
    var records = [AxisInstallationJournal: AxisStoredInstallationKey]()
    var reads = 0, creates = 0
    var failRead = false, failCreateAfterAdd = false, dropCreated = false, duplicate = false
    var readbackDifferentKey = false
    var overrideRead: AxisStoredInstallationKey?
    var overrideAfterReadCount = 0
    func read(_ namespace: AxisInstallationJournal) throws -> AxisInstallationKeyLookup {
        reads += 1
        if failRead { throw FixtureError.unavailable }
        if let overrideRead, reads >= overrideAfterReadCount { return .present(overrideRead) }
        if let existing = records[namespace] { return .present(existing) }
        return .absent
    }
    func createIfAbsent(_ namespace: AxisInstallationJournal) throws -> AxisInstallationKeyCreation {
        creates += 1
        if duplicate || records[namespace] != nil { return .alreadyPresent }
        let original = FixtureKey()
        if !dropCreated {
            records[namespace] = AxisStoredInstallationKey(namespace: namespace, signer: readbackDifferentKey ? FixtureKey() : original)
        }
        if failCreateAfterAdd { throw FixtureError.unavailable }
        return .created(publicKeyX963: try original.publicKeyX963())
    }
}
private let firstTime: Int64 = 1_800_000_000_000
private let label = "iPhone 15 Pro Max · 星轨"
private let target = "remote-01234567-89ab-4cde-8fab-0123456789ab"
private func fields(mode: AxisEnrollmentMode = .enroll, journal: String = String(repeating: "c", count: 64),
                    endpoint: String = "https://192.168.4.7:8789", pin: String = String(repeating: "a", count: 64),
                    expiry: Int64 = firstTime + 300_000) -> [String: Any] {
    ["v": 2, "endpoint": endpoint, "tlsFingerprint": pin, "runtimeId": String(repeating: "b", count: 64),
     "journalId": journal, "mode": mode.rawValue, "target": mode == .enroll ? NSNull() as Any : target,
     "code": String(repeating: "A", count: 43), "expiresAt": expiry]
}
private func invitation(mode: AxisEnrollmentMode = .enroll, journal: String = String(repeating: "c", count: 64),
                        endpoint: String = "https://192.168.4.7:8789", pin: String = String(repeating: "a", count: 64),
                        expiry: Int64 = firstTime + 300_000) throws -> AxisEnrollmentV2Invitation {
    try AxisEnrollmentV2Invitation(fields(mode: mode, journal: journal, endpoint: endpoint, pin: pin, expiry: expiry))
}
private func approval(_ invite: AxisEnrollmentV2Invitation, name: String = label, creation: Bool = true) throws -> AxisEnrollmentApproval {
    try AxisEnrollmentApproval(invitation: invite, name: name, verifiedScope: invite.scope, confirmed: true, permitNewKey: creation)
}
private func proof(_ signer: AxisInstallationProofSigner, _ invite: AxisEnrollmentV2Invitation, name: String = label,
                   creation: Bool = true) throws -> AxisEnrollmentV2Proof {
    try signer.proof(invitation: invite, name: name, verifiedScope: invite.scope, approval: approval(invite, name: name, creation: creation))
}
private func fixture(_ store: FixtureStore) -> AxisInstallationProofSigner {
    AxisInstallationProofSigner(store: store, clock: { firstTime }, policy: .syntheticFixtureOnly)
}
private func selfTests() throws {
    let i = try invitation(), store = FixtureStore(), signer = fixture(store)
    let signed = try proof(signer, i)
    try check(store.reads == 3 && store.creates == 1, "atomic create and exact read-back before and after signature")
    try check(signed.publicKey.utf8.count == 87 && signed.signature.utf8.count == 86, "canonical wire lengths")
    try AxisEnrollmentTranscript.verify(invitation: i, publicKey: signed.publicKey, name: label, signature: signed.signature)
    let transcript = try AxisEnrollmentTranscript.bytes(invitation: i, publicKey: signed.publicKey, name: label)
    let decoded = String(decoding: transcript, as: UTF8.self)
    try check(decoded.split(separator: "\n", omittingEmptySubsequences: false).count == 11 && !decoded.hasSuffix("\n"), "exact field separators")
    try check(decoded.hasPrefix("axis/remote-enrollment-proof/v2\nenroll\n-\n") && decoded.hasSuffix("\n\(label)"), "domain and verbatim UTF-8 display label")
    let json = try JSONSerialization.data(withJSONObject: signed.map)
    let jsonMap = try JSONSerialization.jsonObject(with: json) as? [String: Any]
    try check((jsonMap?["invitation"] as? [String: Any])?["target"] is NSNull, "enroll target JSON null")
    let again = try proof(signer, i, name: "相同安装再次确认", creation: false)
    try check(again.publicKey == signed.publicKey && store.creates == 1, "existing key reused only with explicit approval")
    let moved = try invitation(mode: .rotate, endpoint: "https://192.168.4.7:8790", pin: String(repeating: "d", count: 64))
    let rotated = try proof(signer, moved, creation: false)
    try check(rotated.publicKey == signed.publicKey && store.creates == 1, "journal scoped key survives a newly approved endpoint/pin")
    let another = try invitation(journal: String(repeating: "e", count: 64))
    let other = try proof(signer, another)
    try check(other.publicKey != signed.publicKey && store.creates == 2, "different journal not linked by private key")
    try denied(.identityMismatch, "pinned scope mismatch") {
        _ = try signer.proof(invitation: i, name: label, verifiedScope: moved.scope, approval: approval(i))
    }
    try denied(.consentDenied, "different signed name") {
        _ = try signer.proof(invitation: i, name: "changed name", verifiedScope: i.scope, approval: approval(i))
    }
    try denied(.consentDenied, "unicode normalization cannot silently change exact bytes") {
        _ = try signer.proof(invitation: i, name: "e\u{301}", verifiedScope: i.scope, approval: approval(i, name: "é"))
    }
    try denied(.consentDenied, "enrollment confirmation cannot authorize rotation") {
        _ = try signer.proof(invitation: moved, name: label, verifiedScope: moved.scope, approval: approval(i))
    }
    try denied(.consentDenied, "no explicit confirmation") {
        _ = try AxisEnrollmentApproval(invitation: i, name: label, verifiedScope: i.scope, confirmed: false, permitNewKey: true)
    }
    try denied(.expired, "expiry exact boundary") { _ = try proof(signer, invitation(expiry: firstTime)) }
    try denied(.expired, "future beyond invite TTL") { _ = try proof(signer, invitation(expiry: firstTime + 300_001)) }
    try denied(.invalidProof, "wrong transcript label") {
        try AxisEnrollmentTranscript.verify(invitation: i, publicKey: signed.publicKey, name: "another name", signature: signed.signature)
    }
    try denied(.invalidProof, "wrong public key") {
        try AxisEnrollmentTranscript.verify(invitation: i, publicKey: other.publicKey, name: label, signature: signed.signature)
    }
    try denied(.invalidProof, "noncanonical raw signature") {
        try AxisEnrollmentTranscript.verify(invitation: i, publicKey: signed.publicKey, name: label, signature: signed.signature + "=")
    }
    try denied(.invalidKey, "off-curve X9.63 point") { _ = try AxisEnrollmentTranscript.fingerprint(axisEnrollmentBase64URL(Data(repeating: 4, count: 65))) }
    for invalid in ["", "\nabc", "\u{feff}\u{00a0}", String(repeating: "😀", count: 33)] {
        try denied(.invalidName, "invalid signed name") { try AxisEnrollmentTranscript.validateName(invalid) }
    }
    let nonWhitespace = "\u{0085}" // ECMAScript trim does not strip NEL.
    try AxisEnrollmentTranscript.validateName(nonWhitespace)
    for (key, value): (String, Any) in [("v", true), ("v", 1), ("target", target), ("code", String(repeating: "A", count: 42) + "B"), ("expiresAt", 9_007_199_254_740_991 as Int64), ("endpoint", "http://192.168.4.7:8789")] {
        var bad = fields(); bad[key] = value
        try denied(.invalidInvitation, "invalid exact invite") { _ = try AxisEnrollmentV2Invitation(bad) }
    }
    var badTarget = fields(mode: .rotate); badTarget["target"] = "remote-01234567-89ab-1cde-8fab-0123456789ab"
    try denied(.invalidInvitation, "v2 actor must be UUIDv4") { _ = try AxisEnrollmentV2Invitation(badTarget) }
    print("PASS byte contract, scope, explicit consent, key reuse, canonical inputs and P-256 verification")

    let absent = FixtureStore()
    try denied(.creationDenied, "no creation without consent") { _ = try proof(fixture(absent), i, creation: false) }
    try denied(.creationDenied, "rotate missing private key never creates") { _ = try proof(fixture(absent), moved) }
    try check(absent.creates == 0, "no creation attempts")
    try denied(.keyProtectionDenied, "default production policy rejects synthetic fallback before creation") {
        _ = try proof(AxisInstallationProofSigner(store: absent, clock: { firstTime }), i)
    }
    try check(absent.creates == 0, "no unapproved protection creation")
    let locked = FixtureStore(); locked.failRead = true
    try denied(.keyUnavailable, "unreadable key never generated") { _ = try proof(fixture(locked), i) }
    try check(locked.creates == 0, "read error no fallback")
    let uncertain = FixtureStore(); uncertain.failCreateAfterAdd = true
    try denied(.keyUnavailable, "uncertain add not retried") { _ = try proof(fixture(uncertain), i) }
    try check(uncertain.creates == 1 && uncertain.records.count == 1, "possible committed add retained")
    let recovered = try proof(fixture(uncertain), i, creation: false)
    try check(recovered.publicKey.utf8.count == 87 && uncertain.creates == 1, "explicit recovery reads exact key")
    let duplicate = FixtureStore(); duplicate.duplicate = true
    try denied(.keyConflict, "racing creation requires explicit review") { _ = try proof(fixture(duplicate), i) }
    try check(duplicate.creates == 1, "no replay")
    let dropped = FixtureStore(); dropped.dropCreated = true
    try denied(.keyUnavailable, "no persistent read-back") { _ = try proof(fixture(dropped), i) }
    let different = FixtureStore(); different.readbackDifferentKey = true
    try denied(.keyConflict, "read-back key mismatch") { _ = try proof(fixture(different), i) }
    let changedAfterSign = FixtureStore()
    changedAfterSign.overrideRead = AxisStoredInstallationKey(namespace: i.keyNamespace, signer: FixtureKey())
    changedAfterSign.overrideAfterReadCount = 3
    try denied(.keyConflict, "durable key changes after signature") { _ = try proof(fixture(changedAfterSign), i) }
    try check(changedAfterSign.creates == 1, "no replacement of changed key")
    var signTime = firstTime
    let lateKey = FixtureKey(); lateKey.onSign = { signTime = i.expiresAt }
    let late = FixtureStore(); late.records[i.keyNamespace] = AxisStoredInstallationKey(namespace: i.keyNamespace, signer: lateKey)
    try denied(.expired, "invitation expires while signing") {
        _ = try proof(AxisInstallationProofSigner(store: late, clock: { signTime }, policy: .syntheticFixtureOnly), i)
    }
    try check(late.creates == 0 && lateKey.signs == 1, "expired output rejected; original key retained")
    let wrongJournal = FixtureStore(); wrongJournal.overrideRead = AxisStoredInstallationKey(namespace: another.keyNamespace, signer: FixtureKey())
    try denied(.identityMismatch, "wrong stored namespace") { _ = try proof(fixture(wrongJournal), i) }
    try check(wrongJournal.creates == 0, "existing mismatch no replacement")
    let badSigner = FixtureKey(); badSigner.wrongSigningKey = P256.Signing.PrivateKey()
    let mismatch = FixtureStore(); mismatch.records[i.keyNamespace] = AxisStoredInstallationKey(namespace: i.keyNamespace, signer: badSigner)
    try denied(.invalidProof, "adapter cannot return signature from different key") { _ = try proof(fixture(mismatch), i) }
    let badProtection = FixtureKey(); badProtection.protection = .unsupported
    mismatch.records[i.keyNamespace] = AxisStoredInstallationKey(namespace: i.keyNamespace, signer: badProtection)
    try denied(.keyProtectionDenied, "existing unsupported key rejected") { _ = try proof(fixture(mismatch), i) }
    try check(mismatch.creates == 0 && badProtection.signs == 0, "no signing/replacement on denied backing")
    var time = firstTime
    let rollback = AxisInstallationProofSigner(store: FixtureStore(), clock: { time }, policy: .syntheticFixtureOnly)
    _ = try proof(rollback, i); time -= 1
    try denied(.clockUnavailable, "clock rollback fails closed") { _ = try proof(rollback, i) }
    time += 5
    try denied(.clockUnavailable, "clock fault latched") { _ = try proof(rollback, i) }
    print("PASS explicit durable storage/read-back contract, no creation on failure, no rotation substitute, clock rollback")
}

@main struct NativeInstallationProofProbe {
    static func main() {
        do {
            if CommandLine.arguments.count == 1 { try selfTests(); return }
            guard CommandLine.arguments.count == 2,
                  let request = try JSONSerialization.jsonObject(with: FileHandle.standardInput.readDataToEndOfFile()) as? [String: Any],
                  let name = request["name"] as? String,
                  let now = request["now"] as? Int64 else { throw FixtureError.failed }
            let i = try AxisEnrollmentV2Invitation(request["invitation"], allowTestLoopback: true)
            try i.requireLive(at: now)
            let output: [String: Any]
            switch CommandLine.arguments[1] {
            case "prove":
                let signer = AxisInstallationProofSigner(store: FixtureStore(), clock: { now }, policy: .syntheticFixtureOnly)
                output = try proof(signer, i, name: name).map
            case "verify":
                guard let pub = request["publicKey"] as? String, let signature = request["signature"] as? String else { throw FixtureError.failed }
                try AxisEnrollmentTranscript.verify(invitation: i, publicKey: pub, name: name, signature: signature)
                let transcript = try AxisEnrollmentTranscript.bytes(invitation: i, publicKey: pub, name: name)
                output = ["transcriptSHA256": axisEnrollmentSHA256(transcript), "fingerprint": try AxisEnrollmentTranscript.fingerprint(pub)]
            default: throw FixtureError.failed
            }
            // Only explicitly supplied public synthetic fixtures in this CLI.
            FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: output))
        } catch let error as AxisInstallationProofError {
            FileHandle.standardError.write(Data(error.rawValue.utf8)); exit(2)
        } catch {
            FileHandle.standardError.write(Data("fixture_failed".utf8)); exit(1)
        }
    }
}
