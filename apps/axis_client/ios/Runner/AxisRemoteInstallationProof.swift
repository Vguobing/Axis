// Isolated enrollment-v2 signing contract. Not registered in the app, not a
// network client or Keychain implementation. A future trusted native adapter
// must prove device-only durable key protection before enabling this flow.
import Foundation
import CoreFoundation
import CryptoKit

enum AxisInstallationProofError: String, Error, Equatable {
    case invalidInvitation, invalidKey, invalidName, invalidProof, expired
    case consentDenied, identityMismatch, keyUnavailable, creationDenied
    case keyConflict, keyProtectionDenied, clockUnavailable
}

private func axisEnrollmentExact(_ pattern: String, _ value: String) -> Bool {
    let full = NSRange(value.startIndex..., in: value)
    guard let regex = try? NSRegularExpression(pattern: pattern),
          let match = regex.firstMatch(in: value, range: full) else { return false }
    return match.range == full
}

private func axisEnrollmentInteger(_ value: Any?) -> Int64? {
    guard let number = value as? NSNumber,
          CFGetTypeID(number) != CFBooleanGetTypeID(),
          ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(String(cString: number.objCType)),
          (0...9_007_199_168_340_991).contains(number.int64Value) else { return nil }
    return number.int64Value
}

func axisEnrollmentBase64URL(_ bytes: Data) -> String {
    bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}

private func axisEnrollmentBytes(_ value: String, count: Int) -> Data? {
    guard value.utf8.count == (count * 8 + 5) / 6,
          axisEnrollmentExact("[A-Za-z0-9_-]+", value) else { return nil }
    let padded = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        + String(repeating: "=", count: (4 - value.count % 4) % 4)
    guard let bytes = Data(base64Encoded: padded), bytes.count == count,
          axisEnrollmentBase64URL(bytes) == value else { return nil }
    return bytes
}

func axisEnrollmentSHA256(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

// Key namespaces are per trusted runtime/journal, not per IP or hostname.
// A host-scope move needs a fresh explicit rotate proof, but uses the same key.
struct AxisInstallationJournal: Hashable, Sendable {
    let runtimeId: String
    let journalId: String
    init(scope: AxisPinnedRemoteScope) {
        runtimeId = scope.runtimeId; journalId = scope.journalId
    }
}

enum AxisEnrollmentMode: String, Sendable { case enroll, rotate, bindLegacy = "bind-legacy" }

struct AxisEnrollmentV2Invitation: Equatable, Sendable {
    private static let fields: Set<String> = ["v", "endpoint", "tlsFingerprint", "runtimeId", "journalId", "mode", "target", "code", "expiresAt"]
    static let maxTime: Int64 = 9_007_199_168_340_991 // Number.MAX_SAFE_INTEGER - 86,400,000
    static let ttl: Int64 = 300_000
    let scope: AxisPinnedRemoteScope
    let mode: AxisEnrollmentMode
    let target: String?
    let code: String
    let expiresAt: Int64

    init(_ value: Any?, allowTestLoopback: Bool = false) throws {
        guard let map = value as? [String: Any], Set(map.keys) == Self.fields,
              axisEnrollmentInteger(map["v"]) == 2,
              let endpoint = map["endpoint"] as? String,
              let tls = map["tlsFingerprint"] as? String,
              let runtime = map["runtimeId"] as? String,
              let journal = map["journalId"] as? String,
              let modeValue = map["mode"] as? String,
              let mode = AxisEnrollmentMode(rawValue: modeValue),
              let code = map["code"] as? String, axisEnrollmentBytes(code, count: 32) != nil,
              let expiresAt = axisEnrollmentInteger(map["expiresAt"]) else {
            throw AxisInstallationProofError.invalidInvitation
        }
        let target: String?
        if mode == .enroll {
            guard map["target"] is NSNull else { throw AxisInstallationProofError.invalidInvitation }
            target = nil
        } else {
            guard let value = map["target"] as? String,
                  axisEnrollmentExact("remote-[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}", value)
            else { throw AxisInstallationProofError.invalidInvitation }
            target = value
        }
        do {
            scope = try AxisPinnedRemoteScope(endpoint: endpoint, tlsFingerprint: tls, runtimeId: runtime,
                                              journalId: journal, allowTestLoopback: allowTestLoopback)
        } catch { throw AxisInstallationProofError.invalidInvitation }
        self.mode = mode; self.target = target; self.code = code; self.expiresAt = expiresAt
    }

    var map: [String: Any] {
        ["v": 2, "endpoint": scope.endpoint, "tlsFingerprint": scope.tlsFingerprint,
         "runtimeId": scope.runtimeId, "journalId": scope.journalId, "mode": mode.rawValue,
         "target": target as Any? ?? NSNull(), "code": code, "expiresAt": expiresAt]
    }
    var challengeHash: String { axisEnrollmentSHA256(Data(code.utf8)) }
    var keyNamespace: AxisInstallationJournal { AxisInstallationJournal(scope: scope) }
    func requireLive(at now: Int64) throws {
        guard (0...Self.maxTime).contains(now) else { throw AxisInstallationProofError.clockUnavailable }
        guard expiresAt > now, expiresAt - now <= Self.ttl else { throw AxisInstallationProofError.expired }
    }
}

enum AxisEnrollmentTranscript {
    // ECMAScript trim's Unicode whitespace/line-terminator set. This is not
    // Swift's (different) Unicode whitespace policy. Preserve signed UTF-8
    // name verbatim: no normalization, truncation or trimming before signing.
    private static func jsWhitespace(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 9...13, 32, 0x00a0, 0x1680, 0x2000...0x200a, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000, 0xfeff: return true
        default: return false
        }
    }
    static func validateName(_ name: String) throws {
        guard (1...64).contains(name.utf16.count),
              name.unicodeScalars.allSatisfy({ $0.value > 0x1f && $0.value != 0x7f }),
              name.unicodeScalars.contains(where: { !jsWhitespace($0) }) else { throw AxisInstallationProofError.invalidName }
    }

    static func publicKey(_ encoded: String) throws -> P256.Signing.PublicKey {
        guard let bytes = axisEnrollmentBytes(encoded, count: 65), bytes.first == 4 else {
            throw AxisInstallationProofError.invalidKey
        }
        do { return try P256.Signing.PublicKey(x963Representation: bytes) }
        catch { throw AxisInstallationProofError.invalidKey }
    }
    static func fingerprint(_ encoded: String) throws -> String {
        axisEnrollmentSHA256(try publicKey(encoded).x963Representation)
    }
    static func bytes(invitation: AxisEnrollmentV2Invitation, publicKey: String, name: String) throws -> Data {
        _ = try self.publicKey(publicKey)
        try validateName(name)
        return Data([
            "axis/remote-enrollment-proof/v2", invitation.mode.rawValue, invitation.target ?? "-",
            invitation.scope.endpoint, invitation.scope.tlsFingerprint, invitation.scope.runtimeId, invitation.scope.journalId,
            invitation.challengeHash, String(invitation.expiresAt), publicKey, name,
        ].joined(separator: "\n").utf8)
    }
    static func verify(invitation: AxisEnrollmentV2Invitation, publicKey: String, name: String, signature: String) throws {
        let key = try self.publicKey(publicKey)
        guard let raw = axisEnrollmentBytes(signature, count: 64),
              let signed = try? P256.Signing.ECDSASignature(rawRepresentation: raw),
              key.isValidSignature(signed, for: try bytes(invitation: invitation, publicKey: publicKey, name: name))
        else { throw AxisInstallationProofError.invalidProof }
    }
}

// This immutable approval is a local capability boundary for a trusted UI,
// not proof that a human clicked anything by itself. The future app must
// create it only from an explicit confirmation of the exact invitation and
// display name after pinned host identity verification. No background signing.
struct AxisEnrollmentApproval: Sendable {
    private let scope: AxisPinnedRemoteScope
    private let mode: AxisEnrollmentMode
    private let target: String?
    private let challengeHash: String
    private let expiresAt: Int64
    private let name: String
    let permitNewKey: Bool

    init(invitation: AxisEnrollmentV2Invitation, name: String, verifiedScope: AxisPinnedRemoteScope,
         confirmed: Bool, permitNewKey: Bool) throws {
        guard confirmed else { throw AxisInstallationProofError.consentDenied }
        guard invitation.scope == verifiedScope else { throw AxisInstallationProofError.identityMismatch }
        try AxisEnrollmentTranscript.validateName(name)
        scope = invitation.scope; mode = invitation.mode; target = invitation.target
        challengeHash = invitation.challengeHash; expiresAt = invitation.expiresAt; self.name = name
        self.permitNewKey = permitNewKey
    }
    func matches(_ invitation: AxisEnrollmentV2Invitation, name: String, scope: AxisPinnedRemoteScope) -> Bool {
        self.scope == scope && scope == invitation.scope && mode == invitation.mode && target == invitation.target &&
        challengeHash == invitation.challengeHash && expiresAt == invitation.expiresAt &&
        Data(self.name.utf8) == Data(name.utf8)
    }
}

// Signer deliberately exposes NO private-key bytes/export API. Future real
// backing must be non-synchronizable, ThisDeviceOnly, hardware protected,
// persisted and read back with exact app/service/journal binding. This slice
// does not implement or validate that actual Keychain/Secure Enclave adapter.
enum AxisInstallationKeyProtection: Sendable {
    case secureEnclaveThisDeviceOnly
    case syntheticEphemeral
    case unsupported
}
protocol AxisInstallationSigningKey: AnyObject {
    var protection: AxisInstallationKeyProtection { get }
    func publicKeyX963() throws -> Data
    func signSHA256P1363(_ transcript: Data) throws -> Data
}
struct AxisStoredInstallationKey {
    let namespace: AxisInstallationJournal
    let signer: any AxisInstallationSigningKey
}
enum AxisInstallationKeyLookup { case absent, present(AxisStoredInstallationKey) }
enum AxisInstallationKeyCreation {
    case created(publicKeyX963: Data)
    case alreadyPresent
}
protocol AxisInstallationKeyStorage: AnyObject {
    // Declare the protection the trusted adapter can guarantee before any
    // creation. A missing/unsupported Secure Enclave is not permission to
    // fall back to a software/exportable key.
    var creationProtection: AxisInstallationKeyProtection { get }
    // `.absent` means positively confirmed absent, not locked/unreadable/
    // malformed/unknown. Those cases MUST throw. Creation is atomic add-only:
    // never replace any existing key, even one unreadable or mismatched.
    func read(_ namespace: AxisInstallationJournal) throws -> AxisInstallationKeyLookup
    func createIfAbsent(_ namespace: AxisInstallationJournal) throws -> AxisInstallationKeyCreation
}

// All request data remains in memory. Don't print/log a proof (invitation
// contains a short-lived secret). No replay cache here: host consumes invite
// once, and the future UI must never silently re-sign/re-submit a lost reply.
struct AxisEnrollmentV2Proof {
    let invitation: AxisEnrollmentV2Invitation
    let publicKey: String
    let signature: String
    let name: String
    var map: [String: Any] {
        ["invitation": invitation.map, "publicKey": publicKey, "signature": signature, "name": name]
    }
}

final class AxisInstallationProofSigner {
    enum Policy { case requireHardwareDeviceOnly, syntheticFixtureOnly }
    private let store: any AxisInstallationKeyStorage
    private let clock: () -> Int64
    private let policy: Policy
    private let lock = NSLock()
    private var lastTime: Int64 = -1
    private var clockFaulted = false

    init(store: any AxisInstallationKeyStorage, clock: @escaping () -> Int64,
         policy: Policy = .requireHardwareDeviceOnly) {
        self.store = store; self.clock = clock; self.policy = policy
    }

    private func now() throws -> Int64 {
        let current = clock()
        guard !clockFaulted, (0...AxisEnrollmentV2Invitation.maxTime).contains(current), current >= lastTime else {
            clockFaulted = true; throw AxisInstallationProofError.clockUnavailable
        }
        lastTime = current; return current
    }
    private func requireProtection(_ protection: AxisInstallationKeyProtection) throws {
        switch (policy, protection) {
        case (.requireHardwareDeviceOnly, .secureEnclaveThisDeviceOnly), (.syntheticFixtureOnly, .syntheticEphemeral): break
        default: throw AxisInstallationProofError.keyProtectionDenied
        }
    }
    private func checkedKey(_ record: AxisStoredInstallationKey, expected: AxisInstallationJournal) throws -> Data {
        guard record.namespace == expected else { throw AxisInstallationProofError.identityMismatch }
        try requireProtection(record.signer.protection)
        let raw: Data
        do { raw = try record.signer.publicKeyX963() }
        catch { throw AxisInstallationProofError.keyUnavailable }
        _ = try AxisEnrollmentTranscript.publicKey(axisEnrollmentBase64URL(raw))
        return raw
    }
    private func read(_ namespace: AxisInstallationJournal) throws -> AxisInstallationKeyLookup {
        do { return try store.read(namespace) }
        catch { throw AxisInstallationProofError.keyUnavailable }
    }

    func proof(invitation: AxisEnrollmentV2Invitation, name: String, verifiedScope: AxisPinnedRemoteScope,
               approval: AxisEnrollmentApproval) throws -> AxisEnrollmentV2Proof {
        lock.lock(); defer { lock.unlock() }
        guard invitation.scope == verifiedScope else { throw AxisInstallationProofError.identityMismatch }
        guard approval.matches(invitation, name: name, scope: verifiedScope) else { throw AxisInstallationProofError.consentDenied }
        try invitation.requireLive(at: now())
        let namespace = invitation.keyNamespace, record: AxisStoredInstallationKey, raw: Data
        switch try read(namespace) {
        case .present(let existing):
            record = existing; raw = try checkedKey(record, expected: namespace)
        case .absent:
            // Rotation proves possession of a known key: absence may never
            // generate a substitute. Enrollment/bind needs explicit consent.
            guard invitation.mode != .rotate, approval.permitNewKey else { throw AxisInstallationProofError.creationDenied }
            try requireProtection(store.creationProtection)
            try invitation.requireLive(at: now())
            let created: AxisInstallationKeyCreation
            do { created = try store.createIfAbsent(namespace) }
            catch { throw AxisInstallationProofError.keyUnavailable }
            guard case .created(let expectedPublic) = created else { throw AxisInstallationProofError.keyConflict }
            // Persisted read-back must exactly match what the atomic add
            // created. A lost/uncertain/duplicate add is never retried here.
            guard case .present(let reloaded) = try read(namespace) else { throw AxisInstallationProofError.keyUnavailable }
            record = reloaded; raw = try checkedKey(record, expected: namespace)
            guard raw == expectedPublic else { throw AxisInstallationProofError.keyConflict }
        }
        try invitation.requireLive(at: now())
        let publicKey = axisEnrollmentBase64URL(raw)
        let transcript = try AxisEnrollmentTranscript.bytes(invitation: invitation, publicKey: publicKey, name: name)
        let signature: Data
        do { signature = try record.signer.signSHA256P1363(transcript) }
        catch { throw AxisInstallationProofError.keyUnavailable }
        let encoded = axisEnrollmentBase64URL(signature)
        // Verify the exact raw ECDSA output locally; guard against a key
        // substitution/incorrect adapter encoding without returning a proof.
        try AxisEnrollmentTranscript.verify(invitation: invitation, publicKey: publicKey, name: name, signature: encoded)
        guard try checkedKey(record, expected: namespace) == raw else { throw AxisInstallationProofError.keyConflict }
        // The trusted adapter promises add-only durable storage. Recheck the
        // exact persisted key before returning a network-ready proof as well;
        // a disappeared, replaced or unreadable key denies this attempt.
        guard case .present(let persisted) = try read(namespace) else { throw AxisInstallationProofError.keyUnavailable }
        guard try checkedKey(persisted, expected: namespace) == raw else { throw AxisInstallationProofError.keyConflict }
        try invitation.requireLive(at: now())
        return AxisEnrollmentV2Proof(invitation: invitation, publicKey: publicKey, signature: encoded, name: name)
    }
}
