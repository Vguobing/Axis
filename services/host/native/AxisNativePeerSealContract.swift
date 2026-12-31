// Disconnected detached peer-manifest verification contract. This module does
// NOT authenticate an OS peer, create an XPC connection, access a Keychain,
// read a signature/certificate from a running process, or load a production
// key. The existing C sealed loader remains false. A future publisher trust
// factory must be separately reviewed and independently pinned in both binaries.
//
// Reuses the canonical raw-byte Ed25519 verification pattern in
// apps/axis_client/native/AxisBuildInfo.swift; update trust is NOT peer trust.
import Foundation
import CoreFoundation
import CryptoKit

enum AxisNativePeerSealError: Error, Equatable {
    case denied
    case publisherUnavailable
}

enum AxisNativePeerSealPurpose: String {
    case localChatFD = "native-local-chat-fd-v1"
    case openAICallback = "siwc-loopback-callback-v1"
}
enum AxisNativePeerSealRole: String, CaseIterable {
    case ui = "ui-client"
    case ownerBroker = "owner-broker"
}

enum AxisNativePeerSealContract {
    static let domain = "axis.native-peer-seal.v1"
    static let transport = "axis-native-peer-xpc-v1"
    static let maxPayloadBytes = 4096
    // Candidate contract bound, not a committed production expiry policy.
    static let maximumLifetimeMs: Int64 = 7 * 86_400_000
    static let productionAvailable = false

    // There is intentionally NO caller-supplied production trust parameter,
    // environment/argv/config fallback, dynamic discovery, or default key.
    static func verifyProduction(payload _: Data, signature _: Data, nowMs _: Int64) throws {
        throw AxisNativePeerSealError.publisherUnavailable
    }

    private static func exact(_ text: String, pattern: String) -> Bool {
        let r = NSRange(text.startIndex..., in: text)
        return (try? NSRegularExpression(pattern: pattern))?.firstMatch(in: text, range: r)?.range == r
    }
    private static func hex(_ value: String, length: Int) -> Bool {
        value.utf8.count == length && exact(value, pattern: "[0-9a-f]{\(length)}") && value.contains { $0 != "0" }
    }
    private static func team(_ value: String) -> Bool {
        exact(value, pattern: "[A-Z0-9]{10}")
    }
    private static func identifier(_ value: String) -> Bool {
        guard (3...160).contains(value.utf8.count) else { return false }
        return exact(value, pattern: "[A-Za-z0-9](?:[A-Za-z0-9-]{0,62}[A-Za-z0-9])?(?:\\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,62}[A-Za-z0-9])?)+")
    }
    private static func publisher(_ value: String) -> Bool { exact(value, pattern: "[A-Za-z0-9._-]{1,128}") }
    private static func integer(_ value: Any?) -> Int64? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              ["c","s","i","l","q","C","S","I","L","Q"].contains(String(cString: n.objCType)),
              (1...9_007_199_254_740_991).contains(n.int64Value) else { return nil }
        return n.int64Value
    }
    private static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // This is the shape a later **independent pinned publisher** must bind
    // from audited build metadata, NOT metadata from the manifest itself.
    // No production factory creates this policy in this source.
    private struct Policy {
        let key: Curve25519.Signing.PublicKey
        let publisherID: String
        let teamID: String
        let uiBundleID: String
        let ownerBundleID: String
        let channel: String
        let architecture: String
        let buildNumber: Int64
        let sourceRevision: String
        let purpose: AxisNativePeerSealPurpose
        let protocolDigest: String
    }
    private struct Pin {
        let role: AxisNativePeerSealRole
        let bundleID: String
        let cdhash: String
        let teamID: String
        // Same exact-format requirement as the existing C transport. This
        // string alone is NOT evidence that a living peer satisfies it.
        var requirement: String {
            "anchor apple generic and identifier \"\(bundleID)\" and certificate leaf[subject.OU] = \"\(teamID)\" and cdhash H\"\(cdhash)\" and entitlement[\"com.apple.security.get-task-allow\"] absent"
        }
    }
    private struct Manifest {
        let payloadDigest: String // SHA256 of exact signed canonical payload, not an embedded circular field
        let ui, owner: Pin
        let expiresAtMs: Int64
        let purpose: AxisNativePeerSealPurpose
        let protocolDigest: String
    }
    private static func verify(payload bytes: Data, signature: Data, policy: Policy, nowMs: Int64) throws -> Manifest {
        let denied = AxisNativePeerSealError.denied
        // Signature is detached and verified over the exact bounded bytes
        // before parsing JSON. Raw canonical reconstruction denies escaped
        // aliases, duplicate keys, alternative number spellings/whitespace.
        guard (1...maxPayloadBytes).contains(bytes.count), bytes.allSatisfy({ (32...126).contains($0) }),
              signature.count == 64, policy.key.isValidSignature(signature, for: bytes),
              team(policy.teamID), publisher(policy.publisherID),
              identifier(policy.uiBundleID), identifier(policy.ownerBundleID),
              policy.uiBundleID.lowercased() != policy.ownerBundleID.lowercased(),
              ["preview","stable"].contains(policy.channel), ["arm64","x86_64"].contains(policy.architecture),
              (1...999_999_999).contains(policy.buildNumber), hex(policy.sourceRevision, length: 40),
              hex(policy.protocolDigest, length: 64), (1...9_007_199_254_740_991).contains(nowMs),
              let m = try? JSONSerialization.jsonObject(with: bytes) as? [String:Any],
              Set(m.keys) == ["domain","schema","publisherID","platform","architecture","teamID","channel","buildName","buildNumber","sourceRevision","transport","purpose","protocolDigest","issuedAtMs","expiresAtMs","peers"],
              let canonical = try? JSONSerialization.data(withJSONObject: m,options:[.sortedKeys,.withoutEscapingSlashes]),
              canonical == bytes, integer(m["schema"]) == 1,
              m["domain"] as? String == domain, m["publisherID"] as? String == policy.publisherID,
              m["platform"] as? String == "macos", m["architecture"] as? String == policy.architecture,
              m["teamID"] as? String == policy.teamID, m["channel"] as? String == policy.channel,
              integer(m["buildNumber"]) == policy.buildNumber, m["buildName"] as? String == "0.0.\(policy.buildNumber)",
              m["sourceRevision"] as? String == policy.sourceRevision, m["transport"] as? String == transport,
              m["purpose"] as? String == policy.purpose.rawValue, m["protocolDigest"] as? String == policy.protocolDigest,
              let issued = integer(m["issuedAtMs"]), let expires = integer(m["expiresAtMs"]),
              issued <= nowMs, nowMs < expires, expires - issued <= maximumLifetimeMs,
              let peers = m["peers"] as? [[String:Any]], peers.count == 2
        else { throw denied }
        func pin(_ row: [String:Any], _ role: AxisNativePeerSealRole, _ expectedBundle: String) throws -> Pin {
            guard Set(row.keys) == ["role","bundleID","cdhash"], row["role"] as? String == role.rawValue,
                  let bundle = row["bundleID"] as? String, bundle == expectedBundle, identifier(bundle),
                  let hash = row["cdhash"] as? String, hex(hash,length:40)
            else { throw denied }
            return Pin(role:role,bundleID:bundle,cdhash:hash,teamID:policy.teamID)
        }
        // Ordered two-role tuple avoids ambiguity when forming a peer lease.
        let ui = try pin(peers[0],.ui,policy.uiBundleID)
        let owner = try pin(peers[1],.ownerBroker,policy.ownerBundleID)
        guard ui.bundleID.lowercased() != owner.bundleID.lowercased(), ui.cdhash != owner.cdhash else { throw denied }
        return Manifest(payloadDigest:sha256(bytes),ui:ui,owner:owner,expiresAtMs:expires,
                        purpose:policy.purpose,protocolDigest:policy.protocolDigest)
    }

    #if AXIS_NATIVE_PEER_SEAL_TEST
    // Compiled only into an isolated synthetic test target. Ephemeral/caller
    // supplied public test keys are never linked to production authority.
    struct SyntheticTrust {
        let publicKey: Curve25519.Signing.PublicKey
        let publisherID, teamID, uiBundleID, ownerBundleID, channel, architecture: String
        let buildNumber: Int64
        let sourceRevision: String
        let purpose: AxisNativePeerSealPurpose
        let protocolDigest: String
    }
    struct SyntheticVerification {
        let payloadDigest, uiRequirement, ownerRequirement, protocolDigest: String
        let expiresAtMs: Int64
        let purpose: AxisNativePeerSealPurpose
        // Deliberately incapable of representing genuine OS/production proof.
        var productionAllowed: Bool { false }
        var osPeerIdentityVerified: Bool { false }
        var source: String { "synthetic-detached-peer-seal-test" }
    }
    static func verifySyntheticFixture(payload: Data, signature: Data, trust: SyntheticTrust,
                                       nowMs: Int64) throws -> SyntheticVerification {
        let policy = Policy(key:trust.publicKey,publisherID:trust.publisherID,teamID:trust.teamID,
                            uiBundleID:trust.uiBundleID,ownerBundleID:trust.ownerBundleID,
                            channel:trust.channel,architecture:trust.architecture,buildNumber:trust.buildNumber,
                            sourceRevision:trust.sourceRevision,purpose:trust.purpose,protocolDigest:trust.protocolDigest)
        let verified = try verify(payload:payload,signature:signature,policy:policy,nowMs:nowMs)
        return SyntheticVerification(payloadDigest:verified.payloadDigest,uiRequirement:verified.ui.requirement,
                                     ownerRequirement:verified.owner.requirement,protocolDigest:verified.protocolDigest,
                                     expiresAtMs:verified.expiresAtMs,purpose:verified.purpose)
    }
    #endif
}
