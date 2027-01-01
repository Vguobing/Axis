// Actual Swift transcript/P256 and Apple pinned HTTPS over disposable loopback.
// Only fake enrollment key material is supplied by the Node fixture; no vault,
// Keychain, app, LAN or production profile is accessed.
import Foundation
import CryptoKit

private enum ProbeError: Error { case invalid }
private func require(_ ok: Bool) throws { if !ok { throw ProbeError.invalid } }
private func object(_ raw: Data) throws -> [String:Any] { try AxisEnrollmentJSON.decode(raw) }
private func string(_ o: [String:Any], _ k: String) throws -> String {
    guard let v = o[k] as? String else { throw ProbeError.invalid }; return v
}
private func integer(_ o: [String:Any], _ k: String) throws -> Int64 {
    guard let v = o[k] as? Int64 else { throw ProbeError.invalid }; return v
}
private func fromURL(_ s: String) throws -> Data {
    guard let d = Data(base64Encoded: s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + "="), d.count == 32 else { throw ProbeError.invalid }; return d
}
@main private struct Probe {
    static func main() async {
        var stage = "fixture"
        do {
            guard CommandLine.arguments.count == 2 else { throw ProbeError.invalid }
            let f = try object(Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))
            let scope = try AxisPinnedRemoteScope(endpoint: string(f,"endpoint"),tlsFingerprint: string(f,"tlsFingerprint"),runtimeId: string(f,"runtimeId"),journalId: string(f,"journalId"),allowTestLoopback:true)
            try require(scope.host == "127.0.0.1")
            let actor = try string(f,"actor"), fingerprint = try string(f,"keyFingerprint"), now = try integer(f,"now")
            let key = try P256.Signing.PrivateKey(rawRepresentation: fromURL(string(f,"scalar")))
            let pub = axisEnrollmentBase64URL(key.publicKey.x963Representation)
            try require(try AxisEnrollmentTranscript.fingerprint(pub) == fingerprint)
            let transport = AxisPinnedRemoteTransport(scope:scope,lane:.credentialRenewalV1)
            defer { transport.close() }
            stage = "verified public scope and capability"
            let health = try await transport.request(method:"GET",path:"/api/health",timeout:5)
            let h = try object(health.body)
            try require(health.status == 200 && h["capabilities"] as? [String] == ["history-v1","enrollment-v2","credential-renewal-v1"])
            let identity = try await transport.request(method:"GET",path:"/api/remote/identity",timeout:5)
            let i = try object(identity.body)
            try require(identity.status == 200 && i["runtimeId"] as? String == scope.runtimeId && i["journalId"] as? String == scope.journalId && i["tlsFingerprint"] as? String == scope.tlsFingerprint)
            let nonce = axisEnrollmentBase64URL(Data((0..<32).map { _ in UInt8.random(in:0...255) }))
            var start:[String:Any] = ["v":1,"actor":actor,"keyFingerprint":fingerprint,"endpoint":scope.endpoint,"tlsFingerprint":scope.tlsFingerprint,"runtimeId":scope.runtimeId,"journalId":scope.journalId,"clientNonce":nonce,"clientExpiresAt":now+60_000]
            start["signature"] = axisEnrollmentBase64URL(try key.signature(for:AxisRenewalTranscript.start(scope:scope,actor:actor,fingerprint:fingerprint,nonce:nonce,expiresAt:now+60_000)).rawRepresentation)
            stage = "signed start on native HTTPS"
            let challenge = try await transport.request(method:"POST",path:"/api/remote/renewal/challenge-v1",body:JSONSerialization.data(withJSONObject:start),timeout:5)
            var c = try object(challenge.body)
            try require(challenge.status == 200 && c["actor"] as? String == actor && c["keyFingerprint"] as? String == fingerprint && c["clientNonce"] as? String == nonce)
            for field in ["endpoint","tlsFingerprint","runtimeId","journalId"] { try require(try string(c,field) == string(start,field)) }
            let generation = try integer(c,"currentGeneration"), expiry = try integer(c,"expiresAt")
            try require(generation == 1 && expiry > now && expiry <= now+60_000)
            let transcript = try AxisRenewalTranscript.finish(scope:scope,actor:actor,fingerprint:fingerprint,clientNonce:nonce,hostNonce:string(c,"hostNonce"),grant:integer(c,"grantEpoch"),generation:generation,listener:string(c,"listenerEpoch"),expiresAt:expiry)
            c["signature"] = axisEnrollmentBase64URL(try key.signature(for:transcript).rawRepresentation)
            stage = "signed finish on native HTTPS"
            let finish = try await transport.request(method:"POST",path:"/api/remote/renewal/complete-v1",body:JSONSerialization.data(withJSONObject:c),timeout:5)
            let r = try object(finish.body)
            guard finish.status == 201, let device = r["device"] as? [String:Any], device["id"] as? String == actor,
                  try integer(r,"generation") == generation+1, try integer(r,"credentialIssuedAt") == now else { throw ProbeError.invalid }
            let newBearer = try string(r,"token")
            stage = "independent authenticated generation on native HTTPS"
            let status = try await transport.request(method:"GET",path:"/api/remote/credential-v1",bearer:newBearer,timeout:5)
            let g = try object(status.body)
            try require(status.status == 200 && g["actor"] as? String == actor && (try integer(g,"generation")) == generation+1 && (try integer(g,"expiresAt")) == now+86_400_000)
            print("PASS actual Swift P256 + pinned HTTPS Node renewal; same actor and generation 2")
        } catch {
            FileHandle.standardError.write(Data("FAIL native renewal wire fixture at \(stage)\n".utf8)); exit(1)
        }
    }
}
