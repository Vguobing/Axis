// Independent source only. Never in Runner target. Fixed synthetic receipt,
// no network request or actual remote authorization. No output of key/bearer.
import Foundation
import CryptoKit

enum AxisCredentialPersistenceQAFailure:Error { case denied, unexpected }
final class AxisCredentialPersistenceQA {
    static let bundleID="com.axis.qa.credentialPersistence.6b3d875d"
    private static let actor="remote-2a67161b-4b1d-4a27-8fee-15ddfe389feb"
    private static let name="Axis independent credential QA"
    private static let start:Int64=1_800_000_000_000
    private static let lifetime:Int64=86_400_000
    static func checkedGroup(bundleID:String?,group:String?)throws->String{
        guard bundleID==Self.bundleID,let group,
              group.hasSuffix("."+Self.bundleID),
              group.components(separatedBy:".").first.map({p in p.count==10 && p.utf8.allSatisfy{(65...90).contains($0)||(48...57).contains($0)}})==true,
              group.count==10+1+Self.bundleID.count else{throw AxisCredentialPersistenceQAFailure.denied}
        return group
    }
    private let keys:any AxisInstallationKeyStorage
    private let selection:any AxisV2SelectionStoring
    private let factory:(@escaping ()->Int64)throws->AxisV2CredentialVault
    private var attemptedOperation=false
    init(keys:any AxisInstallationKeyStorage,selection:any AxisV2SelectionStoring,vault:@escaping (@escaping ()->Int64)throws->AxisV2CredentialVault){
        self.keys=keys;self.selection=selection;self.factory=vault
    }
    private func scope()throws->AxisPinnedRemoteScope{
        // Private LAN syntax is required by the real vault codec, but this
        // value is only stored metadata: this source never calls transport.
        try .init(endpoint:"https://10.255.255.254:65535",tlsFingerprint:String(repeating:"a",count:64),
                  runtimeId:String(repeating:"d",count:64),journalId:String(repeating:"e",count:64))
    }
    private func token(_ n:UInt8)->String{axisEnrollmentBase64URL(Data(repeating:n,count:32))}
    private func invitation(_ scope:AxisPinnedRemoteScope)throws->AxisEnrollmentV2Invitation{
        try .init(["v":2,"endpoint":scope.endpoint,"tlsFingerprint":scope.tlsFingerprint,"runtimeId":scope.runtimeId,
                   "journalId":scope.journalId,"mode":"enroll","target":NSNull(),"code":token(23),"expiresAt":Self.start+300_000])
    }
    private func assertSelection(_ selected:AxisV2SelectedLocator,_ scope:AxisPinnedRemoteScope)throws{
        let l=selected.locator
        guard l.scope==scope,l.actorId==Self.actor,l.actorCreatedAt==Self.start,l.credentialIssuedAt==Self.start,
              l.generation==nil,l.slot==0,selected.name==Self.name,selected.expiresAt==Self.start+Self.lifetime
        else{throw AxisCredentialPersistenceQAFailure.unexpected}
    }
    private func beginOperation()throws{
        // A process/controller may perform one explicit attempt, even if
        // it cannot establish a verdict. No retry or phase change.
        guard !attemptedOperation else{throw AxisCredentialPersistenceQAFailure.denied}
        attemptedOperation=true
    }
    func create()throws{
        try beginOperation()
        let scope=try scope(),namespace=AxisInstallationJournal(scope:scope)
        guard keys.creationProtection == .secureEnclaveThisDeviceOnly,try selection.load()==nil,
              case .absent=try keys.read(namespace) else{throw AxisCredentialPersistenceQAFailure.denied}
        let invitation=try invitation(scope)
        // Durable existing initial fence is written BEFORE key creation.
        // If any step becomes unknown, a later Create/Verify may not repair it.
        let intent=try AxisV2InitialIntent(handle:"b621523b-c4ab-485f-8e68-ef95df5da3d2",invitation:invitation,name:Self.name)
        try selection.beginInitial(intent);try selection.verifyInitial(intent)
        guard case .created(let publicBytes)=try keys.createIfAbsent(namespace),
              case .present(let key)=try keys.read(namespace),key.namespace==namespace,
              key.signer.protection == .secureEnclaveThisDeviceOnly,try key.signer.publicKeyX963()==publicBytes
        else{throw AxisCredentialPersistenceQAFailure.unexpected}
        let pub=axisEnrollmentBase64URL(publicBytes)
        let signed=try key.signer.signSHA256P1363(AxisEnrollmentTranscript.bytes(invitation:invitation,publicKey:pub,name:Self.name))
        let proof=AxisEnrollmentV2Proof(invitation:invitation,publicKey:pub,signature:axisEnrollmentBase64URL(signed),name:Self.name)
        let receipt=AxisNativeEnrollmentReceipt(scope:scope,actorId:Self.actor,name:Self.name,bearer:token(42),createdAt:Self.start,credentialIssuedAt:Self.start,expiresAt:Self.start+Self.lifetime)
        let state=try AxisV2VerifiedActorState(verifiedScope:scope,requestedBearer:token(42),device:["id":Self.actor,"name":Self.name,"role":"approver"],serverTime:Self.start)
        let evidence=try AxisV2CredentialEvidence(receipt:receipt,proof:proof,state:state)
        let vault=try factory({Self.start+1}),locator=try vault.save(evidence,consent:AxisV2CredentialStorageConsent(evidence:evidence,confirmed:true))
        let selected=try AxisV2SelectedLocator(locator:locator,name:Self.name)
        try assertSelection(selected,scope)
        try selection.publishInitial(selected,intent:intent)
        guard try selection.load()==selected,try vault.loadSelected(locator).bearer==token(42) else{throw AxisCredentialPersistenceQAFailure.unexpected}
    }
    func verify()throws{
        // The app retains ONE controller object for its entire process.
        // Even an unavailable or unknown Verify consumes the attempt.
        try beginOperation()
        guard let selected=try selection.load() else{throw AxisCredentialPersistenceQAFailure.denied}
        let scope=try scope(),namespace=AxisInstallationJournal(scope:scope)
        try assertSelection(selected,scope)
        guard case .present(let key)=try keys.read(namespace),key.namespace==namespace,key.signer.protection == .secureEnclaveThisDeviceOnly
        else{throw AxisCredentialPersistenceQAFailure.unexpected}
        let pub=try key.signer.publicKeyX963()
        guard try AxisEnrollmentTranscript.fingerprint(axisEnrollmentBase64URL(pub))==selected.locator.fingerprint else{throw AxisCredentialPersistenceQAFailure.unexpected}
        let data=Data("axis/cold-credential-synthetic/v1".utf8)
        let sig=try key.signer.signSHA256P1363(data)
        guard try P256.Signing.PublicKey(x963Representation:pub).isValidSignature(P256.Signing.ECDSASignature(rawRepresentation:sig),for:data)
        else{throw AxisCredentialPersistenceQAFailure.unexpected}
        var time=selected.expiresAt-1
        let vault=try factory({time}),live=try vault.loadSelected(selected.locator)
        guard live.actorId==Self.actor,live.bearer==token(42),live.expiresAt==selected.expiresAt else{throw AxisCredentialPersistenceQAFailure.unexpected}
        for injected in [selected.expiresAt,selected.expiresAt+1]{
            time=injected
            do{_ = try vault.loadSelected(selected.locator);throw AxisCredentialPersistenceQAFailure.unexpected}
            catch AxisV2CredentialFailure.expired{}
            let candidate=try vault.checkRenewalSelection(selected.locator)
            guard candidate.locator==selected.locator,candidate.expiresAt==selected.expiresAt,
                  candidate.previousBearerDigest==axisEnrollmentSHA256(Data(token(42).utf8))
            else{throw AxisCredentialPersistenceQAFailure.unexpected}
        }
        guard try selection.load()==selected else{throw AxisCredentialPersistenceQAFailure.unexpected}
    }
}
