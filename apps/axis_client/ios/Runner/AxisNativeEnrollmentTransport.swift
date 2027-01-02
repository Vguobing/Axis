// Isolated enrollment-v2 client. Not registered in Runner or Flutter channels.
// Never reads/writes Keychain or creates keys. The caller must use the separate
// proof signer after explicit confirmation. A single handle may submit once.
import Foundation
import CoreFoundation

// Every post-dispatch error remains unknown, even an HTTP rejection: a prior
// request might have been consumed or a commit followed by a lost response.
// No retry, fallback, or automatic replacement. Codes carry no secret fields.
enum AxisNativeEnrollmentFailure: String, Error, Equatable {
    case stateDenied, consentDenied, scopeDenied, capabilityDenied, legacyDenied
    case proofDenied, preflightUnavailable, expired, deadline, cancelled
    case outcomeUnknown
}

private func enrollmentWireMatch(_ pattern: String, _ text: String) -> Bool {
    let full = NSRange(text.startIndex..., in: text)
    guard let regex = try? NSRegularExpression(pattern: pattern), let match = regex.firstMatch(in: text, range: full) else { return false }
    return match.range == full
}
private func enrollmentWireTime(_ value: Any?) -> Int64? {
    guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
          ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(String(cString: number.objCType)),
          (0...9_007_199_254_740_991).contains(number.int64Value) else { return nil }
    return number.int64Value
}
private func enrollmentWireBearer(_ value: String) -> Bool {
    guard enrollmentWireMatch("[A-Za-z0-9_-]{43}", value),
          let data = Data(base64Encoded: value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + "="),
          data.count == 32 else { return false }
    return axisEnrollmentBase64URL(data) == value
}
private func enrollmentWireActor(_ value: String) -> Bool {
    enrollmentWireMatch("remote-[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}", value)
}

// A legacy bearer is a validated native credential record, not a bare string
// accepted from an invitation. Future wiring must create this only from the
// exact saved/live v1 credential with its already verified actor and scope.
// V2 hosts deny v1 tokens on /state; exact bind endpoint authenticates again.
struct AxisLegacyEnrollmentAuthorization: Sendable {
    let scope: AxisPinnedRemoteScope
    let actorId: String
    let bearer: String
    let createdAt: Int64
    let expiresAt: Int64
    init(scope: AxisPinnedRemoteScope, actorId: String, bearer: String, createdAt: Int64, expiresAt: Int64) throws {
        guard enrollmentWireActor(actorId), enrollmentWireBearer(bearer),
              (0...AxisEnrollmentV2Invitation.maxTime).contains(createdAt),
              expiresAt == createdAt + 86_400_000 else { throw AxisNativeEnrollmentFailure.legacyDenied }
        self.scope = scope; self.actorId = actorId; self.bearer = bearer; self.createdAt = createdAt; self.expiresAt = expiresAt
    }
    func matches(_ invitation: AxisEnrollmentV2Invitation, now: Int64) -> Bool {
        invitation.mode == .bindLegacy && invitation.scope == scope && invitation.target == actorId && createdAt <= now && now < expiresAt
    }
}

// Only the two exact known V2 health profiles. Enrollment/read need not
// require renewal, but cannot silently change profile within an attempt.
enum AxisV2CapabilityProfile:Sendable,Equatable {
    case enrollment, renewal
    init?(_ raw:Any?){
        guard let values=raw as? [String] else{return nil}
        switch values {
        case ["history-v1","enrollment-v2"]:self = .enrollment
        case ["history-v1","enrollment-v2","credential-renewal-v1"]:self = .renewal
        default:return nil
        }
    }
}

// A receipt confirms ONLY that the pinned host returned a well-formed 201.
// It does not imply saved local credentials, current state, or a completed
// session. The future client must verify exact actor/state and save atomically.
struct AxisNativeEnrollmentReceipt: Sendable {
    let scope: AxisPinnedRemoteScope
    let actorId: String
    let name: String
    let bearer: String
    let createdAt: Int64
    let credentialIssuedAt: Int64
    let expiresAt: Int64
    let capabilityProfile:AxisV2CapabilityProfile?
    init(scope:AxisPinnedRemoteScope,actorId:String,name:String,bearer:String,createdAt:Int64,credentialIssuedAt:Int64,expiresAt:Int64,
         capabilityProfile:AxisV2CapabilityProfile?=nil){
        self.scope=scope;self.actorId=actorId;self.name=name;self.bearer=bearer;self.createdAt=createdAt
        self.credentialIssuedAt=credentialIssuedAt;self.expiresAt=expiresAt;self.capabilityProfile=capabilityProfile
    }
}

// Strict duplicate-key rejection for security-critical pinned JSON (Foundation
// JSONSerialization otherwise accepts duplicates). JSONSerialization validates
// the whole grammar; this bounded scan decodes escaped keys and rejects repeated
// keys and non-canonical/malformed UTF-8. All input is limited to 16 KiB.
enum AxisEnrollmentJSON {
    private struct Scanner {
        let bytes: [UInt8]
        var p = 0
        mutating func skip() { while p < bytes.count && [9,10,13,32].contains(bytes[p]) { p += 1 } }
        mutating func take(_ byte: UInt8) -> Bool { skip(); guard p < bytes.count, bytes[p] == byte else { return false }; p += 1; return true }
        mutating func string() throws -> Data {
            skip(); let start = p
            guard take(34) else { throw AxisNativeEnrollmentFailure.scopeDenied }
            while p < bytes.count {
                let value = bytes[p]; p += 1
                if value == 92 { guard p < bytes.count else { throw AxisNativeEnrollmentFailure.scopeDenied }; p += 1; continue }
                if value == 34 {
                    let slice = Data(bytes[start..<p])
                    guard let text = try JSONSerialization.jsonObject(with: slice, options: .fragmentsAllowed) as? String else { throw AxisNativeEnrollmentFailure.scopeDenied }
                    return Data(text.utf8)
                }
            }
            throw AxisNativeEnrollmentFailure.scopeDenied
        }
        mutating func value(_ depth: Int = 0) throws {
            skip(); guard p < bytes.count, depth < 16 else { throw AxisNativeEnrollmentFailure.scopeDenied }
            if take(123) {
                if take(125) { return }
                var keys = Set<Data>()
                repeat {
                    guard keys.insert(try string()).inserted, take(58) else { throw AxisNativeEnrollmentFailure.scopeDenied }
                    try value(depth + 1)
                } while take(44)
                guard take(125) else { throw AxisNativeEnrollmentFailure.scopeDenied }
            } else if take(91) {
                if take(93) { return }
                repeat { try value(depth + 1) } while take(44)
                guard take(93) else { throw AxisNativeEnrollmentFailure.scopeDenied }
            } else if bytes[p] == 34 { _ = try string() }
            else {
                let start = p
                while p < bytes.count && ![9,10,13,32,44,93,125].contains(bytes[p]) { p += 1 }
                guard p > start else { throw AxisNativeEnrollmentFailure.scopeDenied }
            }
        }
    }
    static func decode(_ bytes: Data, maxBytes: Int = 16*1024) throws -> [String: Any] {
        guard (1...1024*1024).contains(maxBytes), !bytes.isEmpty, bytes.count <= maxBytes, let utf8 = String(data: bytes, encoding: .utf8),
              Data(utf8.utf8) == bytes, let map = try JSONSerialization.jsonObject(with: bytes) as? [String: Any]
        else { throw AxisNativeEnrollmentFailure.scopeDenied }
        var scanner = Scanner(bytes: Array(bytes)); try scanner.value(); scanner.skip()
        guard scanner.p == bytes.count else { throw AxisNativeEnrollmentFailure.scopeDenied }
        return map
    }
}

// Exact separate profile for the disposable credential-only loopback host.
// Only a trusted caller who has already verified the pinned transport may
// supply these responses. This observation performs no I/O, proves no actor
// or credential and confers no authority to enroll, renew or read workbench.
// It is intentionally *not* AxisV2CapabilityProfile; existing enrollment,
// receipt, reconnect and actor-state flows continue to reject this profile.
struct AxisCredentialOnlyV2FixtureObservation: Sendable {
    let scope: AxisPinnedRemoteScope
    var enrollmentAdvertised: Bool { true }
    var renewalAdvertised: Bool { true }
    var historyAdvertised: Bool { false }
    init(nativeVerifiedScope: AxisPinnedRemoteScope, health: AxisPinnedRemoteResponse,
         identity: AxisPinnedRemoteResponse) throws {
        guard nativeVerifiedScope.host == "127.0.0.1" else { throw AxisNativeEnrollmentFailure.scopeDenied }
        guard health.status == 200, let h = try? AxisEnrollmentJSON.decode(health.body),
              Set(h.keys) == ["ok","transport","capabilities"],
              let ok = h["ok"] as? NSNumber, CFGetTypeID(ok) == CFBooleanGetTypeID(), ok.boolValue,
              h["transport"] as? String == "synthetic-remote-tls-v2",
              h["capabilities"] as? [String] == ["enrollment-v2","credential-renewal-v1","credential-only-v1"]
        else { throw AxisNativeEnrollmentFailure.capabilityDenied }
        guard identity.status == 200, let i = try? AxisEnrollmentJSON.decode(identity.body),
              Set(i.keys) == ["runtimeId","journalId","tlsFingerprint"],
              i["runtimeId"] as? String == nativeVerifiedScope.runtimeId,
              i["journalId"] as? String == nativeVerifiedScope.journalId,
              i["tlsFingerprint"] as? String == nativeVerifiedScope.tlsFingerprint
        else { throw AxisNativeEnrollmentFailure.scopeDenied }
        self.scope = nativeVerifiedScope
    }
}

protocol AxisNativeEnrollmentRequesting: AnyObject, Sendable {
    func request(method: String, path: String, body: Data?, bearer: String?, timeout: TimeInterval) async throws -> AxisPinnedRemoteResponse
    func close()
}
extension AxisPinnedRemoteTransport: AxisNativeEnrollmentRequesting {}

actor AxisNativeEnrollmentTransport {
    private enum Phase { case idle, checking, prepared, submitting, terminal }
    private let invitation: AxisEnrollmentV2Invitation
    private let transport: any AxisNativeEnrollmentRequesting
    private let wallClock: @Sendable () -> Int64
    private let uptime: @Sendable () -> TimeInterval
    private var phase: Phase = .idle
    private var capabilityProfile:AxisV2CapabilityProfile?
    private var lastNow: Int64 = -1
    private var lastUptime: TimeInterval = -1
    init(invitation: AxisEnrollmentV2Invitation) {
        self.invitation = invitation
        self.transport = AxisPinnedRemoteTransport(scope: invitation.scope, lane: .enrollmentV2)
        self.wallClock = { Int64(Date().timeIntervalSince1970 * 1000) }
        self.uptime = { ProcessInfo.processInfo.systemUptime }
    }
    // Trusted test seam: never exposed via app/channel or external model.
    init(invitation: AxisEnrollmentV2Invitation, transport: any AxisNativeEnrollmentRequesting,
         wallClock: @escaping @Sendable () -> Int64, uptime: @escaping @Sendable () -> TimeInterval) {
        self.invitation = invitation; self.transport = transport; self.wallClock = wallClock; self.uptime = uptime
    }
    private func now() throws -> Int64 {
        let value = wallClock()
        guard value >= lastNow else { throw AxisNativeEnrollmentFailure.expired }
        lastNow = value
        do { try invitation.requireLive(at: value) } catch { throw AxisNativeEnrollmentFailure.expired }
        return value
    }
    private func monotonic() throws -> TimeInterval {
        let value = uptime()
        guard value.isFinite, value >= 0, value >= lastUptime else { throw AxisNativeEnrollmentFailure.deadline }
        lastUptime = value; return value
    }
    private func remaining(_ deadline: TimeInterval, _ expectedPhase: Phase) throws -> TimeInterval {
        guard phase == expectedPhase else { throw AxisNativeEnrollmentFailure.cancelled }
        guard !Task.isCancelled else { throw AxisNativeEnrollmentFailure.cancelled }
        let remain = deadline - (try monotonic())
        guard remain > 0, remain <= 30 else { throw AxisNativeEnrollmentFailure.deadline }
        _ = try now()
        return remain
    }
    private func deadline(_ timeout: TimeInterval) throws -> TimeInterval {
        guard timeout.isFinite, timeout > 0, timeout <= 30 else { throw AxisNativeEnrollmentFailure.deadline }
        return try monotonic() + timeout
    }
    private func end() { phase = .terminal; transport.close() }
    func close() { end() }

    private func preflight(deadline: TimeInterval, phase expectedPhase: Phase) async throws {
        do {
            let health = try await transport.request(method: "GET", path: "/api/health", body: nil, bearer: nil,
                                                    timeout: remaining(deadline, expectedPhase))
            _ = try remaining(deadline, expectedPhase)
            let info = try AxisEnrollmentJSON.decode(health.body)
            guard health.status == 200, Set(info.keys) == ["ok", "transport", "capabilities"],
                  let ok = info["ok"] as? NSNumber, CFGetTypeID(ok) == CFBooleanGetTypeID(), ok.boolValue,
                  info["transport"] as? String == "synthetic-remote-tls-v2",
                  let profile=AxisV2CapabilityProfile(info["capabilities"]),
                  capabilityProfile==nil || capabilityProfile==profile
            else { throw AxisNativeEnrollmentFailure.capabilityDenied }
            capabilityProfile=profile
            let response = try await transport.request(method: "GET", path: "/api/remote/identity", body: nil, bearer: nil,
                                                      timeout: remaining(deadline, expectedPhase))
            _ = try remaining(deadline, expectedPhase)
            let identity = try AxisEnrollmentJSON.decode(response.body)
            guard response.status == 200, Set(identity.keys) == ["runtimeId", "journalId", "tlsFingerprint"],
                  identity["runtimeId"] as? String == invitation.scope.runtimeId,
                  identity["journalId"] as? String == invitation.scope.journalId,
                  identity["tlsFingerprint"] as? String == invitation.scope.tlsFingerprint
            else { throw AxisNativeEnrollmentFailure.scopeDenied }
        } catch let failure as AxisNativeEnrollmentFailure { throw failure }
        catch { throw AxisNativeEnrollmentFailure.preflightUnavailable }
    }

    // Call before user consent/key generation. No secrets leave this phase.
    func prepare(timeout: TimeInterval = 7) async throws -> AxisPinnedRemoteScope {
        guard phase == .idle else { throw AxisNativeEnrollmentFailure.stateDenied }
        phase = .checking
        do {
            try await preflight(deadline: deadline(timeout), phase: .checking)
            guard phase == .checking, !Task.isCancelled else { throw AxisNativeEnrollmentFailure.cancelled }
            phase = .prepared; return invitation.scope
        } catch { end(); throw error }
    }
    private func receipt(_ response: AxisPinnedRemoteResponse, proof: AxisEnrollmentV2Proof,
                         legacy: AxisLegacyEnrollmentAuthorization?, now: Int64) throws -> AxisNativeEnrollmentReceipt {
        let body = try AxisEnrollmentJSON.decode(response.body)
        guard response.status == 201, Set(body.keys) == ["device", "token", "credentialIssuedAt"],
              let device = body["device"] as? [String: Any], Set(device.keys) == ["id", "name", "role", "createdAt", "expiresAt", "revokedAt"],
              let id = device["id"] as? String, enrollmentWireActor(id),
              let name = device["name"] as? String, Data(name.utf8) == Data(proof.name.utf8),
              device["role"] as? String == "approver", device["revokedAt"] is NSNull,
              let created = enrollmentWireTime(device["createdAt"]),
              let issued = enrollmentWireTime(body["credentialIssuedAt"]),
              let expires = enrollmentWireTime(device["expiresAt"]),
              created <= issued, issued <= now, now < expires, expires - issued == 86_400_000,
              let token = body["token"] as? String, enrollmentWireBearer(token),
              invitation.mode == .enroll ? created == issued : id == invitation.target,
              legacy == nil || (legacy?.createdAt == created && legacy?.bearer != token)
        else { throw AxisNativeEnrollmentFailure.outcomeUnknown }
        return AxisNativeEnrollmentReceipt(scope: invitation.scope, actorId: id, name: name, bearer: token,
                                           createdAt: created, credentialIssuedAt: issued, expiresAt: expires,capabilityProfile:capabilityProfile)
    }

    // One-shot: even failed preflight ends this handle. A lost response is
    // never retried. Caller must request explicit admin recovery/new invite.
    func submit(proof: AxisEnrollmentV2Proof, approval: AxisEnrollmentApproval,
                legacy: AxisLegacyEnrollmentAuthorization? = nil, timeout: TimeInterval = 7) async throws -> AxisNativeEnrollmentReceipt {
        guard phase == .prepared else { throw AxisNativeEnrollmentFailure.stateDenied }
        phase = .submitting
        defer { end() }
        guard proof.invitation == invitation,
              approval.matches(invitation, name: proof.name, scope: invitation.scope) else { throw AxisNativeEnrollmentFailure.consentDenied }
        let at = try now()
        if invitation.mode == .bindLegacy {
            guard let legacy, legacy.matches(invitation, now: at) else { throw AxisNativeEnrollmentFailure.legacyDenied }
        } else if legacy != nil { throw AxisNativeEnrollmentFailure.legacyDenied }
        do { try AxisEnrollmentTranscript.verify(invitation: invitation, publicKey: proof.publicKey, name: proof.name, signature: proof.signature) }
        catch { throw AxisNativeEnrollmentFailure.proofDenied }
        let body = try JSONSerialization.data(withJSONObject: proof.map, options: [.sortedKeys])
        let until = try deadline(timeout)
        try await preflight(deadline: until, phase: .submitting)
        if let legacy, !legacy.matches(invitation, now: try now()) { throw AxisNativeEnrollmentFailure.legacyDenied }
        let remainingTime = try remaining(until, .submitting)
        // Beyond this boundary the outcome may be committed regardless of
        // cancellation, HTTP error, invalid/late response or local close.
        do {
            let response = try await transport.request(method: "POST", path: invitation.mode == .bindLegacy ? "/api/remote/bind-legacy-v2" : "/api/remote/pair-v2",
                                                      body: body, bearer: legacy?.bearer, timeout: remainingTime)
            _ = try remaining(until, .submitting)
            return try receipt(response, proof: proof, legacy: legacy, now: now())
        } catch { throw AxisNativeEnrollmentFailure.outcomeUnknown }
    }
}
