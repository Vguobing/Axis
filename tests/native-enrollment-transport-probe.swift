// Disposable TLS fixture probe. Reads only synthetic fixture data; no Keychain,
// app channel, real installation identity, or physical device. Output is fixed.
import Foundation
import CryptoKit
private enum Failure: Error { case invalid }
@main private struct Probe {
    static func main() async {
        var stage="input"
        do {
            guard CommandLine.arguments.count==2,
                  let data=try JSONSerialization.jsonObject(with:Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1]))) as? [String:Any],
                  let outcome=data["outcome"] as? String,
                  let raw=data["privateFixture"] as? String,
                  let fixture=Data(base64Encoded:raw) else {throw Failure.invalid}
            let invitation=try AxisEnrollmentV2Invitation(data["invitation"],allowTestLoopback:true)
            let session=AxisNativeEnrollmentTransport(invitation:invitation)
            defer {Task {await session.close()}}
            stage="preflight"
            let scope:AxisPinnedRemoteScope
            do {scope=try await session.prepare()}
            catch {
                guard outcome=="preflight-denied" else{throw Failure.invalid}
                print("PASS preflight denied");return
            }
            guard outcome != "preflight-denied" else{throw Failure.invalid}
            stage="proof"
            let key=try P256.Signing.PrivateKey(rawRepresentation:fixture),name="Synthetic v2 phone",pub=axisEnrollmentBase64URL(key.publicKey.x963Representation)
            let sig=try key.signature(for:AxisEnrollmentTranscript.bytes(invitation:invitation,publicKey:pub,name:name)).rawRepresentation
            let proof=AxisEnrollmentV2Proof(invitation:invitation,publicKey:pub,signature:axisEnrollmentBase64URL(sig),name:name)
            let approval=try AxisEnrollmentApproval(invitation:invitation,name:name,verifiedScope:scope,confirmed:true,permitNewKey:true)
            let legacy:AxisLegacyEnrollmentAuthorization?
            if let record=data["legacy"] as? [String:Any],let actor=record["actor"] as? String,let token=record["token"] as? String,
               let created=record["createdAt"] as? Int64,let expires=record["expiresAt"] as? Int64 {
                legacy=try AxisLegacyEnrollmentAuthorization(scope:scope,actorId:actor,bearer:token,createdAt:created,expiresAt:expires)
            }else{legacy=nil}
            stage="submit"
            do {
                let receipt=try await session.submit(proof:proof,approval:approval,legacy:legacy)
                guard outcome=="success",receipt.scope==scope,receipt.name==name,receipt.expiresAt-receipt.credentialIssuedAt==86_400_000,
                      receipt.actorId.hasPrefix("remote-"),invitation.target==nil || receipt.actorId==invitation.target else{throw Failure.invalid}
            }catch AxisNativeEnrollmentFailure.outcomeUnknown {
                guard outcome=="unknown" else{throw Failure.invalid}
            }catch AxisNativeEnrollmentFailure.scopeDenied {
                guard outcome=="scope-denied" else{throw Failure.invalid}
            }
            stage="one shot"
            do {_ = try await session.submit(proof:proof,approval:approval,legacy:legacy);throw Failure.invalid}
            catch AxisNativeEnrollmentFailure.stateDenied{}
            print("PASS native enrollment fixture")
        }catch{FileHandle.standardError.write(Data("FAIL native enrollment fixture at \(stage)\n".utf8));exit(1)}
    }
}
