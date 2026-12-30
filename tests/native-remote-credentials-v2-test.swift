// Fake items and ephemeral P256 only. Never instantiate a real Keychain API,
// read device credentials, create hardware keys or touch a persistent record.
import Foundation
import CoreFoundation
import CryptoKit
import Security
private enum Failure:Error{case failed}
private func check(_ value:Bool,_ label:String)throws{guard value else{print("FAIL: \(label)");throw Failure.failed}}
private func deny(_ expected:AxisV2CredentialFailure,_ op:()throws->Void)throws{do{try op()}catch let e as AxisV2CredentialFailure{try check(e==expected,"expected \(expected), got \(e)");return};throw Failure.failed}
private func denyStorage(_ expected:AxisSecureInstallationFailure,_ op:()throws->Void)throws{do{try op()}catch let e as AxisSecureInstallationFailure{try check(e==expected,"expected \(expected), got \(e)");return};throw Failure.failed}
private let origin:Int64=1_800_000_000_000
private let actor="remote-12345678-1111-4111-8111-123456789abc", otherActor="remote-22345678-1111-4111-8111-123456789abc", name="Synthetic phone"
private func token(_ n:UInt8)->String{axisEnrollmentBase64URL(Data(repeating:n,count:32))}
private func scope(endpoint:String="https://192.168.1.9:8789",journal:String="a",pin:String="b")throws->AxisPinnedRemoteScope{
    try AxisPinnedRemoteScope(endpoint:endpoint,tlsFingerprint:String(repeating:pin,count:64),runtimeId:String(repeating:"c",count:64),journalId:String(repeating:journal,count:64))
}
private final class Key:AxisInstallationSigningKey{
    // Synthetic signer models trusted hardware boundary, does not assert that
    // a software fixture is real hardware or export any private key material.
    var protection=AxisInstallationKeyProtection.secureEnclaveThisDeviceOnly
    private let key=P256.Signing.PrivateKey()
    func publicKeyX963()throws->Data{key.publicKey.x963Representation}
    func signSHA256P1363(_ bytes:Data)throws->Data{try key.signature(for:bytes).rawRepresentation}
}
private final class Keys:AxisInstallationKeyStorage{
    let creationProtection=AxisInstallationKeyProtection.unsupported
    var key=Key(),missing=false,wrongNamespace:AxisInstallationJournal?,reads=0,creates=0,onRead:((Int)->Void)?
    func read(_ namespace:AxisInstallationJournal)throws->AxisInstallationKeyLookup{reads+=1;onRead?(reads);if missing{return .absent};return .present(AxisStoredInstallationKey(namespace:wrongNamespace ?? namespace,signer:key))}
    func createIfAbsent(_ namespace:AxisInstallationJournal)throws->AxisInstallationKeyCreation{creates+=1;throw Failure.failed}
}
private final class Items:AxisInstallationItemAPI{
    var rows=[String:[String:Any]](),adds=0,queries=0,bad=false,numeric=false,syncFound=false,duplicate=false,locked=false
    var nextAdd:OSStatus?,persistUnknown=false,dropAdd=false,onAdd:((String)->Void)?,syncChecks=0
    func copy(_ q:[String:Any])->(OSStatus,Any?){
        queries+=1
        let all=q[kSecMatchLimit as String] as? String==kSecMatchLimitAll as String,sync=q[kSecAttrSynchronizable as String],syncOnly=(sync as? Bool)==true
        guard q[kSecClass as String] as? String==kSecClassGenericPassword as String,
              q[kSecAttrService as String] as? String==AxisV2CredentialVault.service,
              q[kSecAttrAccessGroup as String] as? String=="FAKETEAM.org.axis.fixture",
              let tag=q[kSecAttrAccount as String] as? String,tag.count==64,
              q[kSecReturnAttributes as String] as? Bool==true,
              all ? ((sync as? String==kSecAttrSynchronizableAny as String || syncOnly || sync==nil) && q[kSecReturnData as String]==nil && q[kSecReturnPersistentRef as String]==nil):
                  (sync==nil && q[kSecReturnData as String] as? Bool==true && q[kSecReturnPersistentRef as String] as? Bool==true && q[kSecMatchLimit as String] as? String==kSecMatchLimitOne as String)
        else{bad=true;return(errSecParam,nil)}
        if locked{return(errSecInteractionNotAllowed,nil)}
        if syncOnly{syncChecks+=1;if !syncFound{return(errSecItemNotFound,nil)}}
        guard var row=rows[tag] else{return(errSecItemNotFound,nil)}
        if all{row.removeValue(forKey:kSecValueData as String);row.removeValue(forKey:kSecValuePersistentRef as String);return(errSecSuccess,duplicate ? [row,row]:[row])}
        return(errSecSuccess,row)
    }
    func add(_ q:[String:Any])->OSStatus{
        adds+=1
        guard q[kSecClass as String] as? String==kSecClassGenericPassword as String,q[kSecAttrService as String] as? String==AxisV2CredentialVault.service,
              q[kSecAttrAccessGroup as String] as? String=="FAKETEAM.org.axis.fixture",q[kSecAttrAccessible as String] as? String==kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String,
              q[kSecAttrSynchronizable as String]==nil,let tag=q[kSecAttrAccount as String] as? String,tag.count==64 else{bad=true;return errSecParam}
        guard rows[tag]==nil else{return errSecDuplicateItem}
        if let nextAdd,!persistUnknown{return nextAdd}
        if !dropAdd{var row=q;row[kSecAttrSynchronizable as String]=numeric ? NSNumber(value:0):kCFBooleanFalse;row[kSecValuePersistentRef as String]=Data(UUID().uuidString.utf8);row[kSecAttrCreationDate as String]=Date(timeIntervalSince1970:Double(origin)/1000);rows[tag]=row}
        onAdd?(tag);return nextAdd ?? errSecSuccess
    }
}
private final class Scenario{
    let keys=Keys(),items=Items();var time=origin+1,unlocked=true
    lazy var vault=try! AxisV2CredentialVault(appPrivateAccessGroup:"FAKETEAM.org.axis.fixture",protectedDataAvailable:{[unowned self] in self.unlocked},keyStore:keys,clock:{[unowned self] in self.time},items:items)
}
private func parts(_ key:Key,scope:AxisPinnedRemoteScope,mode:AxisEnrollmentMode = .enroll,issued:Int64=origin,created:Int64=origin,actorId:String=actor,n:UInt8=1,
                   stateActor:String?=nil,stateBearer:String?=nil,stateTime:Int64?=nil)throws->(AxisNativeEnrollmentReceipt,AxisEnrollmentV2Proof,AxisV2VerifiedActorState){
    let invite=try AxisEnrollmentV2Invitation(["v":2,"endpoint":scope.endpoint,"tlsFingerprint":scope.tlsFingerprint,"runtimeId":scope.runtimeId,"journalId":scope.journalId,"mode":mode.rawValue,"target":mode == .enroll ? NSNull() as Any:actorId,"code":token(n),"expiresAt":issued+300_000])
    let pub=axisEnrollmentBase64URL(try key.publicKeyX963())
    let signed=try key.signSHA256P1363(AxisEnrollmentTranscript.bytes(invitation:invite,publicKey:pub,name:name))
    let proof=AxisEnrollmentV2Proof(invitation:invite,publicKey:pub,signature:axisEnrollmentBase64URL(signed),name:name)
    let receipt=AxisNativeEnrollmentReceipt(scope:scope,actorId:actorId,name:name,bearer:token(n),createdAt:created,credentialIssuedAt:issued,expiresAt:issued+86_400_000)
    let state=try AxisV2VerifiedActorState(verifiedScope:scope,requestedBearer:stateBearer ?? token(n),device:["id":stateActor ?? actorId,"name":name,"role":"approver"],serverTime:stateTime ?? issued)
    return(receipt,proof,state)
}
private func evidence(_ s:Scenario,_ scope:AxisPinnedRemoteScope,mode:AxisEnrollmentMode = .enroll,issued:Int64=origin,n:UInt8=1)throws->AxisV2CredentialEvidence{
    let p=try parts(s.keys.key,scope:scope,mode:mode,issued:issued,n:n)
    return try AxisV2CredentialEvidence(receipt:p.0,proof:p.1,state:p.2)
}
private func save(_ s:Scenario,_ evidence:AxisV2CredentialEvidence,previous:AxisV2CredentialLocator?=nil)throws->AxisV2CredentialLocator{
    try s.vault.save(evidence,consent:AxisV2CredentialStorageConsent(evidence:evidence,confirmed:true,previous:previous))
}
@main private struct Tests{
    static func main()throws{
        let base=try scope(),moved=try scope(endpoint:"https://192.168.2.9:8789",pin:"d")
        let s=Scenario(),e=try evidence(s,base)
        try deny(.consentDenied){_ = try AxisV2CredentialStorageConsent(evidence:e,confirmed:false)}
        try check(s.items.adds==0 && s.items.queries==0 && s.keys.creates==0,"declined consent no I/O")
        let first=try save(s,e),again=try save(s,e)
        try check(first==again && s.items.adds==1 && !s.items.bad,"exact idempotent add only")
        let saved=try s.vault.loadSelected(first)
        try check(saved.actorId==actor && saved.bearer==token(1) && saved.credentialIssuedAt==origin && saved.actorCreatedAt==origin,"exact selected record")
        try check(AxisV2CredentialVault.account(scope:base,actorId:actor,slot:0)==AxisV2CredentialVault.account(scope:moved,actorId:actor,slot:0),"scope move cannot expand capacity")
        let wrongFingerprint=try AxisV2CredentialLocator(scope:base,actorId:actor,fingerprint:String(repeating:"f",count:64),actorCreatedAt:origin,credentialIssuedAt:origin,slot:first.slot)
        try deny(.staleSelection){_ = try s.vault.loadSelected(wrongFingerprint)}
        let wrongScope=try AxisV2CredentialLocator(scope:moved,actorId:actor,fingerprint:first.fingerprint,actorCreatedAt:origin,credentialIssuedAt:origin,slot:first.slot)
        try deny(.staleSelection){_ = try s.vault.loadSelected(wrongScope)}
        s.time+=1000;let rotated=try evidence(s,moved,mode:.rotate,issued:origin+1000,n:2)
        try deny(.priorDenied){_ = try save(s,rotated)}
        let second=try save(s,rotated,previous:first)
        try check(second.scope==moved && second.actorId==first.actorId && second.actorCreatedAt==first.actorCreatedAt && second.fingerprint==first.fingerprint && s.items.adds==2,"authorized exact same-actor upgrade")
        try deny(.staleSelection){_ = try s.vault.loadSelected(first)}
        try deny(.staleSelection){_ = try save(s,e)}
        try check(try s.vault.loadSelected(second).bearer==token(2),"new selected generation")
        var latest=second
        for n in 3...8{s.time+=1000;let next=try evidence(s,base,mode:.rotate,issued:origin+Int64(n-1)*1000,n:UInt8(n));latest=try save(s,next,previous:latest)}
        s.time+=1000;let ninth=try evidence(s,moved,mode:.rotate,issued:origin+8000,n:9)
        try deny(.capacity){_ = try save(s,ninth,previous:latest)}
        try check(s.items.rows.count==8 && s.items.adds==8 && s.keys.creates==0,"fixed bounded generations, no eviction or key generation")
        print("PASS: consent, exact selected record, same-actor rotation, stale rejection, fixed capacity")
        let bad=Scenario(),good=try evidence(bad,base),alt=try evidence(bad,base,n:2)
        try deny(.consentDenied){_ = try bad.vault.save(alt,consent:AxisV2CredentialStorageConsent(evidence:good,confirmed:true))}
        let wrongActorParts=try parts(bad.keys.key,scope:base,stateActor:otherActor)
        try deny(.actorDenied){_ = try AxisV2CredentialEvidence(receipt:wrongActorParts.0,proof:wrongActorParts.1,state:wrongActorParts.2)}
        let wrongBearerParts=try parts(bad.keys.key,scope:base,stateBearer:token(3))
        try deny(.actorDenied){_ = try AxisV2CredentialEvidence(receipt:wrongBearerParts.0,proof:wrongBearerParts.1,state:wrongBearerParts.2)}
        let badState=try parts(bad.keys.key,scope:base,stateTime:origin-1)
        try deny(.actorDenied){_ = try AxisV2CredentialEvidence(receipt:badState.0,proof:badState.1,state:badState.2)}
        let goodParts=try parts(bad.keys.key,scope:base),wrongProof=AxisEnrollmentV2Proof(invitation:goodParts.1.invitation,publicKey:goodParts.1.publicKey,signature:axisEnrollmentBase64URL(Data(repeating:0,count:64)),name:name)
        try deny(.proofDenied){_ = try AxisV2CredentialEvidence(receipt:goodParts.0,proof:wrongProof,state:goodParts.2)}
        bad.keys.missing=true;try deny(.keyUnavailable){_ = try save(bad,good)}
        bad.keys.missing=false;bad.keys.key=Key();try deny(.keyMismatch){_ = try save(bad,good)}
        try check(bad.items.adds==0 && bad.keys.creates==0,"missing/substituted key cannot persist bearer")
        let stale=Scenario(),staleEvidence=try evidence(stale,base);stale.time=origin+30_001
        try deny(.expired){_ = try save(stale,staleEvidence)}
        let legacy=Scenario(),legacyParts=try parts(legacy.keys.key,scope:base,mode:.bindLegacy,created:origin-1000,n:2)
        try deny(.priorDenied){_ = try AxisV2CredentialEvidence(receipt:legacyParts.0,proof:legacyParts.1,state:legacyParts.2)}
        let old=try AxisLegacyEnrollmentAuthorization(scope:base,actorId:actor,bearer:token(1),createdAt:origin-1000,expiresAt:origin-1000+86_400_000)
        let bound=try AxisV2CredentialEvidence(receipt:legacyParts.0,proof:legacyParts.1,state:legacyParts.2,legacy:old)
        let boundLocator=try save(legacy,bound)
        try check(try legacy.vault.loadSelected(boundLocator).actorCreatedAt==origin-1000 && !legacy.items.bad,"legacy bind creates separate v2 slot, no v1 access")
        print("PASS: verified state/receipt/proof, explicit legacy bind, durable key, short-lived evidence")
        let numeric=Scenario();numeric.items.numeric=true;let ne=try evidence(numeric,base),loc=try save(numeric,ne)
        _ = try numeric.vault.loadSelected(loc);try check(numeric.items.syncChecks>0,"numeric proof on separate bearer slot")
        numeric.items.syncFound=true;try denyStorage(.syncUnexpected){_ = try numeric.vault.loadSelected(loc)}
        let uncertain=Scenario(),ue=try evidence(uncertain,base);uncertain.items.nextAdd=errSecNotAvailable;uncertain.items.persistUnknown=true
        try deny(.addUnknown){_ = try save(uncertain,ue)}
        try check(uncertain.items.adds==1 && uncertain.items.rows.count==1,"uncertain add preserved")
        _ = try save(uncertain,ue);try check(uncertain.items.adds==1,"fresh explicit exact idempotent confirmation")
        let duplicate=Scenario(),de=try evidence(duplicate,base);duplicate.items.nextAdd=errSecDuplicateItem
        try deny(.conflict){_ = try save(duplicate,de)};try check(duplicate.items.adds==1,"duplicate never retried")
        let missing=Scenario(),me=try evidence(missing,base);missing.items.dropAdd=true
        try deny(.readbackFailed){_ = try save(missing,me)}
        let changed=Scenario(),ce=try evidence(changed,base);changed.items.onAdd={tag in changed.items.rows[tag]?[kSecValueData as String]=Data("malformed".utf8)}
        try deny(.readbackFailed){_ = try save(changed,ce)};try check(changed.items.rows.count==1,"failed readback retains corrupt record for diagnosis")
        let locked=Scenario(),le=try evidence(locked,base);locked.unlocked=false
        try denyStorage(.locked){_ = try save(locked,le)};try check(locked.items.adds==0,"locked fails closed")
        let clock=Scenario(),cl=try evidence(clock,base);let selected=try save(clock,cl);clock.time=origin-1
        try deny(.expired){_ = try clock.vault.loadSelected(selected)};clock.time=origin+2
        try deny(.expired){_ = try clock.vault.loadSelected(selected)}
        print("PASS: numeric query proof, duplicate/unknown add, readback failure, lock and clock rollback")
    }
}
