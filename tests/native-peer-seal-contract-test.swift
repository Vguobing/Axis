// Actual Ed25519 cryptography with in-memory ephemeral synthetic keys only.
// No Apple code identity, certificates, filesystem credentials or XPC.
import Foundation
import CryptoKit

private enum Failure: Error { case assertion }
private func check(_ value: @autoclosure () -> Bool, _ label: String) throws {
    guard value() else { print("FAIL: \(label)"); throw Failure.assertion }
}
private func denied(_ expected: AxisNativePeerSealError = .denied, _ label: String, _ body: () throws -> Void) throws {
    do { try body() }
    catch let error as AxisNativePeerSealError { try check(error == expected,label); return }
    throw Failure.assertion
}
private let now: Int64 = 1_800_000_000_000
private let revision = String(repeating:"a",count:40)
private let protocolHash = String(repeating:"b",count:64)
private let uiHash = String(repeating:"c",count:40)
private let ownerHash = String(repeating:"d",count:40)
private let uiID = "com.axis.fixture.ui"
private let ownerID = "com.axis.fixture.broker"
private let team = "TESTTEAM01"
private let publisher = "axis-peer-seal-fixture-publisher"
private let c = AxisNativePeerSealContract.self
private func trust(_ key: Curve25519.Signing.PublicKey, purpose: AxisNativePeerSealPurpose = .localChatFD,
                   architecture: String = "arm64", channel: String = "preview", build: Int64 = 145,
                   teamID: String = team, sourceRevision: String = revision,
                   protocolDigest: String = protocolHash, ui: String = uiID, owner: String = ownerID) -> AxisNativePeerSealContract.SyntheticTrust {
    .init(publicKey:key,publisherID:publisher,teamID:teamID,uiBundleID:ui,ownerBundleID:owner,channel:channel,
          architecture:architecture,buildNumber:build,sourceRevision:sourceRevision,purpose:purpose,protocolDigest:protocolDigest)
}
private func payload(purpose: AxisNativePeerSealPurpose = .localChatFD) -> [String:Any] {
    ["domain":c.domain,"schema":1,"publisherID":publisher,"platform":"macos","architecture":"arm64",
     "teamID":team,"channel":"preview","buildName":"0.0.145","buildNumber":145,"sourceRevision":revision,
     "transport":c.transport,"purpose":purpose.rawValue,"protocolDigest":protocolHash,"issuedAtMs":now-1000,
     "expiresAtMs":now+60_000,"peers":[["role":"ui-client","bundleID":uiID,"cdhash":uiHash],
                                     ["role":"owner-broker","bundleID":ownerID,"cdhash":ownerHash]]]
}
private func encoded(_ m: [String:Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject:m,options:[.sortedKeys,.withoutEscapingSlashes])
}

@main struct Main {
    static func main() throws {
        let signer = Curve25519.Signing.PrivateKey(), another = Curve25519.Signing.PrivateKey()
        let base = payload(), raw = try encoded(base), signature = try signer.signature(for:raw)
        let policy = trust(signer.publicKey)
        let good = try c.verifySyntheticFixture(payload:raw,signature:signature,trust:policy,nowMs:now)
        let expectedDigest = SHA256.hash(data:raw).map { String(format:"%02x",$0) }.joined()
        try check(good.payloadDigest == expectedDigest && good.purpose == .localChatFD && good.protocolDigest == protocolHash &&
                  good.expiresAtMs == now+60_000 && !good.productionAllowed && !good.osPeerIdentityVerified &&
                  good.source == "synthetic-detached-peer-seal-test", "real detached fixture signature, never real authority")
        try check(good.uiRequirement == "anchor apple generic and identifier \"\(uiID)\" and certificate leaf[subject.OU] = \"\(team)\" and cdhash H\"\(uiHash)\" and entitlement[\"com.apple.security.get-task-allow\"] absent", "exact ui requirement")
        try check(good.ownerRequirement.contains("identifier \"\(ownerID)\"") && good.ownerRequirement.contains("cdhash H\"\(ownerHash)\""), "bound owner requirement")
        try check(!c.productionAvailable,"hard-default production deny")
        try denied(.publisherUnavailable,"synthetic bytes cannot publish") { try c.verifyProduction(payload:raw,signature:signature,nowMs:now) }
        print("PASS: canonical signed payload/digest and exact synthetic peer requirements; production unavailable")

        func signedReject(_ m: [String:Any], label: String, policy override: AxisNativePeerSealContract.SyntheticTrust? = nil, clock: Int64 = now) throws {
            let b = try encoded(m), s = try signer.signature(for:b)
            try denied(.denied,label) { _ = try c.verifySyntheticFixture(payload:b,signature:s,trust:override ?? policy,nowMs:clock) }
        }
        let wrongSignature = try another.signature(for:raw)
        try denied(.denied,"wrong signer") { _ = try c.verifySyntheticFixture(payload:raw,signature:wrongSignature,trust:policy,nowMs:now) }
        try denied(.denied,"wrong pinned key") { _ = try c.verifySyntheticFixture(payload:raw,signature:signature,trust:trust(another.publicKey),nowMs:now) }
        try denied(.denied,"short signature") { _ = try c.verifySyntheticFixture(payload:raw,signature:Data(signature.dropLast()),trust:policy,nowMs:now) }
        var corrupted=raw;corrupted[corrupted.startIndex+1] ^= 1
        try denied(.denied,"mutated signed bytes") { _ = try c.verifySyntheticFixture(payload:corrupted,signature:signature,trust:policy,nowMs:now) }
        print("PASS: detached signature/key/length/payload tampering")

        // Even a synthetically signed malformed equivalent is unauthorizable.
        let text=String(decoding:raw,as:UTF8.self)
        for noncanonical in [text+" ", text+"\n", "{\"schema\":1,"+text.dropFirst(), text.replacingOccurrences(of:"\"schema\":1",with:"\"schema\":1.0"),
                             text.replacingOccurrences(of:"\"schema\":1",with:"\"schema\":true"),text.replacingOccurrences(of:"\"schema\"",with:"\"\\u0073chema\"")] {
            let b=Data(noncanonical.utf8),s=try signer.signature(for:b)
            try denied(.denied,"noncanonical duplicate/escaped/type/whitespace") { _ = try c.verifySyntheticFixture(payload:b,signature:s,trust:policy,nowMs:now) }
        }
        var extra=base;extra["publisherPublicKey"]="fake"
        try signedReject(extra,label:"manifest cannot supply trust key")
        let oversized=Data(repeating:32,count:c.maxPayloadBytes+1),oversizedSig=try signer.signature(for:oversized)
        try denied(.denied,"oversized") { _ = try c.verifySyntheticFixture(payload:oversized,signature:oversizedSig,trust:policy,nowMs:now) }
        print("PASS: strict canonical ASCII object, duplicate/unknown/type/size denial")

        for (k,v) in [("domain","axis.update.manifest"),("publisherID","other"),("platform","ios"),("architecture","x86_64"),("teamID","OTHERTEAM1"),("channel","stable"),
                      ("buildName","0.0.0145"),("buildNumber",146),("sourceRevision",String(repeating:"e",count:40)),("transport","other"),
                      ("purpose",AxisNativePeerSealPurpose.openAICallback.rawValue),("protocolDigest",String(repeating:"f",count:64))] as [(String,Any)] {
            var changed=base;changed[k]=v;try signedReject(changed,label:"binding mismatch "+k)
        }
        try signedReject(base,label:"independent build policy",policy:trust(signer.publicKey,build:146))
        try signedReject(base,label:"other purpose policy",policy:trust(signer.publicKey,purpose:.openAICallback))
        try signedReject(base,label:"other arch policy",policy:trust(signer.publicKey,architecture:"x86_64"))
        let oauth = try encoded(payload(purpose:.openAICallback)), oauthSig = try signer.signature(for:oauth)
        let oauthResult = try c.verifySyntheticFixture(payload:oauth,signature:oauthSig,trust:trust(signer.publicKey,purpose:.openAICallback),nowMs:now)
        try check(oauthResult.purpose == .openAICallback && oauthResult.payloadDigest != good.payloadDigest && !oauthResult.productionAllowed,"separate purpose")
        try denied(.denied,"same key cannot substitute other purpose") { _ = try c.verifySyntheticFixture(payload:oauth,signature:oauthSig,trust:policy,nowMs:now) }
        print("PASS: scoped publisher/team/channel/architecture/version/source/transport/purpose/protocol digest")

        let peers=base["peers"] as! [[String:String]]
        for changed in [
            [peers[1],peers[0]], [peers[0]], [peers[0],peers[1],peers[1]],
            [peers[0],["role":"owner-broker","bundleID":ownerID,"cdhash":uiHash]],
            [peers[0],["role":"owner-broker","bundleID":uiID,"cdhash":ownerHash]],
            [["role":"owner-broker","bundleID":uiID,"cdhash":uiHash],peers[1]],
            [["role":"ui-client","bundleID":uiID,"cdhash":String(repeating:"0",count:40)],peers[1]],
            [["role":"ui-client","bundleID":uiID,"cdhash":String(repeating:"C",count:40)],peers[1]],
            [["role":"ui-client","bundleID":"com.axis.\"injection","cdhash":uiHash],peers[1]]
        ] {
            var bad=base;bad["peers"]=changed;try signedReject(bad,label:"peer pin shape/role/identity/hash mismatch")
        }
        var bad=base;bad["peers"]=[["role":"ui-client","bundleID":uiID,"cdhash":uiHash,"teamID":"OTHERTEAM1"],peers[1]]
        try signedReject(bad,label:"extra peer field forbidden")
        try signedReject(base,label:"same ID policy",policy:trust(signer.publicKey,owner:uiID))
        print("PASS: ordered distinct roles, independent bundle IDs, distinct exact CDHashes, injection denied")

        try signedReject(base,label:"expired at boundary",clock:now+60_000)
        try signedReject(base,label:"not issued yet",clock:now-1001)
        try signedReject(base,label:"invalid time",clock:0)
        var late=base;late["expiresAtMs"]=now-1000+c.maximumLifetimeMs+1
        try signedReject(late,label:"excessive expiry window")
        var invalid=base;invalid["issuedAtMs"]=now+1000
        try signedReject(invalid,label:"future issued")
        print("PASS: issuance/expiry boundaries and bounded candidate validity window")
    }
}
