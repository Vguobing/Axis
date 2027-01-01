// Actual coordinator, signer/transport/verifier/vault logic; all I/O is fake.
// Test P256 models the hardware boundary, not evidence of Secure Enclave.
import Foundation
import Security
import CoreFoundation
import CryptoKit
private enum Failure:Error{case invalid}
private func check(_ condition:Bool)throws{if !condition{throw Failure.invalid}}
@MainActor private func reject(_ expected:AxisV2CoordinatorFailure,_ f:()async throws->Void)async throws{
    do{try await f()}catch let error as AxisV2CoordinatorFailure{try check(error==expected);return}
    throw Failure.invalid
}
private let at:Int64=1_800_000_000_000
private let actorId="remote-aabbccdd-1111-4111-8111-123456789abc",otherActor="remote-aabbccdd-1111-4111-8111-123456789abd",name="Synthetic 手机"
private func token(_ n:UInt8)->String{axisEnrollmentBase64URL(Data(repeating:n,count:32))}
private final class Clock:@unchecked Sendable {var time=at,uptime:TimeInterval=1}
private final class Key:AxisInstallationSigningKey {
    let protection=AxisInstallationKeyProtection.secureEnclaveThisDeviceOnly
    private let key=P256.Signing.PrivateKey()
    func publicKeyX963()throws->Data{key.publicKey.x963Representation}
    func signSHA256P1363(_ data:Data)throws->Data{try key.signature(for:data).rawRepresentation}
}
private final class Keys:AxisInstallationKeyStorage{
    let creationProtection=AxisInstallationKeyProtection.secureEnclaveThisDeviceOnly
    var key:Key?,reads=0,creates=0
    func read(_ namespace:AxisInstallationJournal)throws->AxisInstallationKeyLookup{
        reads+=1
        if let key{return .present(AxisStoredInstallationKey(namespace:namespace,signer:key))}
        return .absent
    }
    func createIfAbsent(_ namespace:AxisInstallationJournal)throws->AxisInstallationKeyCreation{
        creates+=1
        guard key==nil else{return .alreadyPresent}
        let value=Key();key=value;return .created(publicKeyX963:try value.publicKeyX963())
    }
}
private final class Items:AxisInstallationItemAPI{
    var rows=[String:[String:Any]](),queries=0,adds=0,nextAdd:OSStatus?,persistUnknown=true
    func copy(_ q:[String:Any])->(OSStatus,Any?){
        queries+=1
        guard let tag=q[kSecAttrAccount as String] as? String,
              q[kSecAttrService as String] as? String==AxisV2CredentialVault.service,
              q[kSecAttrAccessGroup as String] as? String=="FAKETEAM.org.axis.fixture" else{return(errSecParam,nil)}
        if q[kSecAttrSynchronizable as String] as? Bool==true{return(errSecItemNotFound,nil)}
        guard var row=rows[tag] else{return(errSecItemNotFound,nil)}
        if q[kSecMatchLimit as String] as? String==kSecMatchLimitAll as String{
            row.removeValue(forKey:kSecValueData as String);row.removeValue(forKey:kSecValuePersistentRef as String)
            return(errSecSuccess,[row])
        }
        return(errSecSuccess,row)
    }
    func add(_ q:[String:Any])->OSStatus{
        adds+=1
        guard let tag=q[kSecAttrAccount as String] as? String,rows[tag]==nil else{return errSecDuplicateItem}
        if let nextAdd,!persistUnknown{return nextAdd}
        var row=q;row[kSecAttrSynchronizable as String]=kCFBooleanFalse
        row[kSecValuePersistentRef as String]=Data(UUID().uuidString.utf8)
        row[kSecAttrCreationDate as String]=Date(timeIntervalSince1970:Double(at)/1000)
        rows[tag]=row
        return nextAdd ?? errSecSuccess
    }
}
private final class Wire:AxisNativeEnrollmentRequesting,@unchecked Sendable{
    struct Call{let method:String,path:String;let bearer:String?;let body:Data?}
    var calls:[Call]=[],responses:[AxisPinnedRemoteResponse]=[],failAt:Int?,closed=0
    var pauseAt:Int?,entered:AsyncStream<Void>.Continuation?,gate:AsyncStream<Void>?
    func request(method:String,path:String,body:Data?,bearer:String?,timeout:TimeInterval)async throws->AxisPinnedRemoteResponse{
        calls.append(Call(method:method,path:path,bearer:bearer,body:body))
        if pauseAt==calls.count{entered?.yield(());if let gate{for await _ in gate{break}}}
        if failAt==calls.count{throw AxisPinnedRemoteError.networkDenied}
        guard !responses.isEmpty else{throw Failure.invalid};return responses.removeFirst()
    }
    func close(){closed+=1}
}
private func response(_ body:[String:Any],code:Int=200)throws->AxisPinnedRemoteResponse{AxisPinnedRemoteResponse(status:code,body:try JSONSerialization.data(withJSONObject:body))}
private func invitation(_ mode:AxisEnrollmentMode = .enroll,issued:Int64=at)throws->AxisEnrollmentV2Invitation{
    try AxisEnrollmentV2Invitation(["v":2,"endpoint":"https://192.168.1.9:8789","tlsFingerprint":String(repeating:"a",count:64),
       "runtimeId":String(repeating:"b",count:64),"journalId":String(repeating:"c",count:64),"mode":mode.rawValue,
       "target":mode == .enroll ? NSNull() as Any:actorId,"code":token(0),"expiresAt":issued+300_000])
}
private func publicReplies(_ i:AxisEnrollmentV2Invitation)throws->[AxisPinnedRemoteResponse]{
    try [response(["ok":true,"transport":"synthetic-remote-tls-v2","capabilities":["history-v1","enrollment-v2"]]),
        response(["runtimeId":i.scope.runtimeId,"journalId":i.scope.journalId,"tlsFingerprint":i.scope.tlsFingerprint])]
}
private func receipt(_ i:AxisEnrollmentV2Invitation,issued:Int64=at,n:UInt8=1)throws->AxisPinnedRemoteResponse{
    try response(["device":["id":actorId,"name":name,"role":"approver","createdAt":i.mode == .bindLegacy ? at-1000:at,
                             "expiresAt":issued+86_400_000,"revokedAt":NSNull()],"credentialIssuedAt":issued,"token":token(n)],code:201)
}
private func snapshot(actor:String=actorId,issued:Int64=at)throws->AxisPinnedRemoteResponse{
    try response(["device":["id":actor,"name":name,"role":"approver"],"sessions":[],"actions":[],"events":[["seq":1]],"sequence":1,"serverTime":issued,
      "workbench":["mode":"scripted-demo","modelCalls":0,"projects":[["id":"p-1"]],"sessions":[["id":"s-1","projectId":"p-1"]],
                   "selectedSessionId":"s-1","messages":[],"actions":[]]])
}
@MainActor private final class Scenario{
    let clock=Clock(),keys=Keys(),items=Items()
    lazy var signer=AxisInstallationProofSigner(store:keys,clock:{[unowned self] in self.clock.time})
    lazy var vault=try! AxisV2CredentialVault(appPrivateAccessGroup:"FAKETEAM.org.axis.fixture",protectedDataAvailable:{true},keyStore:keys,clock:{[unowned self] in self.clock.time},items:items)
    func make(_ i:AxisEnrollmentV2Invitation,actor:String=actorId,issued:Int64=at,n:UInt8=1)throws->(AxisV2EnrollmentCoordinator,Wire,Wire){
        let e=Wire(),v=Wire(),clock=self.clock
        e.responses=try publicReplies(i)+publicReplies(i)+[receipt(i,issued:issued,n:n)]
        v.responses=try publicReplies(i)+[snapshot(actor:actor,issued:issued)]+publicReplies(i)
        let transport=AxisNativeEnrollmentTransport(invitation:i,transport:e,wallClock:{clock.time},uptime:{clock.uptime})
        let coordinator=AxisV2EnrollmentCoordinator(invitation:i,name:name,signer:signer,vault:vault,enrollment:transport,
            verifierFactory:{AxisNativeVerifiedActorState(receipt:$0,transport:v,wallClock:{clock.time},uptime:{clock.uptime})},clock:{clock.time})
        return(coordinator,e,v)
    }
}
private func consent(_ i:AxisEnrollmentV2Invitation,_ scope:AxisPinnedRemoteScope,label:String=name,new:Bool=true)throws->AxisEnrollmentApproval{
    try AxisEnrollmentApproval(invitation:i,name:label,verifiedScope:scope,confirmed:true,permitNewKey:new)
}
// One-shot renewal exercises the actual native parser, P256 signer,
// capacity/identity preflight and authenticated generation verification on
// fake I/O. No real Keychain, phone, or host. No generation persistence yet.
@MainActor private func testRenewal()async throws {
    func reject(_ expected:AxisRenewalFailure,_ action:()async throws->Void)async throws{
        do{try await action()}catch let e as AxisRenewalFailure{try check(e==expected);return}
        throw Failure.invalid
    }
    let golden=try AxisPinnedRemoteScope(endpoint:"https://127.0.0.1:8044",tlsFingerprint:String(repeating:"b",count:64),
        runtimeId:String(repeating:"c",count:64),journalId:String(repeating:"d",count:64),allowTestLoopback:true)
    let goldenActor="remote-12345678-1234-4234-9234-123456789abc",goldenFingerprint=String(repeating:"a",count:64)
    try check(axisEnrollmentSHA256(AxisRenewalTranscript.start(scope:golden,actor:goldenActor,fingerprint:goldenFingerprint,
            nonce:token(1),expiresAt:1_800_000_060_000))=="9ae7bafde5b53db5277742523562ae460aa380abe3e06c8c68459a8267515865")
    try check(axisEnrollmentSHA256(AxisRenewalTranscript.finish(scope:golden,actor:goldenActor,fingerprint:goldenFingerprint,
            clientNonce:token(1),hostNonce:token(2),grant:3,generation:7,listener:token(4),expiresAt:1_800_000_050_000))=="f13511bbec93c65fbdf812dc7ee8e762f089e33d38636e459eff3e0939fdf403")
    print("PASS: Swift and Node fixed renewal transcript SHA-256 golden vectors")
    let s=Scenario(),i=try invitation(),(c,_,_)=try s.make(i)
    let scope=try await c.prepare()
    _=try await c.enroll(approval:consent(i,scope))
    let locator=try c.save(confirmed:true)
    s.clock.time=at+86_400_001
    let current=s.clock.time,client=token(7),host=token(8),listener=token(9),generation:Int64=41
    let h:[String:Any]=["ok":true,"transport":"synthetic-remote-tls-v2","capabilities":["history-v1","enrollment-v2","credential-renewal-v1"]]
    let id:[String:Any]=["runtimeId":scope.runtimeId,"journalId":scope.journalId,"tlsFingerprint":scope.tlsFingerprint]
    let challenge:[String:Any]=["v":1,"actor":actorId,"keyFingerprint":locator.fingerprint,"endpoint":scope.endpoint,
        "tlsFingerprint":scope.tlsFingerprint,"runtimeId":scope.runtimeId,"journalId":scope.journalId,
        "clientNonce":client,"hostNonce":host,"grantEpoch":4,"currentGeneration":generation,"listenerEpoch":listener,"expiresAt":current+60_000]
    let receipt:[String:Any]=["v":1,"device":["id":actorId,"name":name,"role":"approver","createdAt":at,
        "expiresAt":current+86_400_000,"revokedAt":NSNull()],"token":token(2),"credentialIssuedAt":current,"generation":generation+1]
    let credential:[String:Any]=["v":1,"actor":actorId,"credentialIssuedAt":current,"expiresAt":current+86_400_000,"generation":generation+1]
    var foreground=true
    func make(ch:[String:Any]?=nil,r:[String:Any]?=nil,status:[String:Any]?=nil,health:[String:Any]?=nil,failAt:Int?=nil,
              selected:AxisV2CredentialLocator?=nil)throws->(AxisRemoteCredentialRenewal,Wire) {
        let wire=Wire()
        wire.responses=try [response(health ?? h),response(id),response(ch ?? challenge),response(r ?? receipt,code:201),
                            response(status ?? credential),response(h),response(id)]
        wire.failAt=failAt
        return (AxisRemoteCredentialRenewal(locator:selected ?? locator,vault:s.vault,keyStore:s.keys,transport:wire,foreground:{foreground},
            clock:{s.clock.time},uptime:{s.clock.uptime},nonce:{client}),wire)
    }
    let (denied,deniedWire)=try make()
    try await reject(.consentDenied){_ = try await denied.renew(confirmed:false)}
    try check(deniedWire.calls.isEmpty && s.items.adds==1 && s.keys.creates==1)
    foreground=false
    let (locked,lockedWire)=try make()
    try await reject(.notForeground){_ = try await locked.renew(confirmed:true)}
    try check(lockedWire.calls.isEmpty)
    foreground=true
    let (unsupported,unsupportedWire)=try make(health:["ok":true,"transport":"synthetic-remote-tls-v2","capabilities":["history-v1","enrollment-v2"]])
    try await reject(.preflightDenied){_ = try await unsupported.renew(confirmed:true)}
    try check(unsupportedWire.calls.count==1)
    var bad=challenge;bad["actor"]=otherActor
    let (wrong,wrongWire)=try make(ch:bad)
    try await reject(.challengeDenied){_ = try await wrong.renew(confirmed:true)}
    try check(wrongWire.calls.filter{$0.method=="POST"}.count==1)
    bad=challenge;bad["expiresAt"]=current
    let (expired,expiredWire)=try make(ch:bad)
    try await reject(.challengeDenied){_ = try await expired.renew(confirmed:true)}
    try check(expiredWire.calls.filter{$0.method=="POST"}.count==1)
    bad=challenge;bad["listenerEpoch"]="not-a-nonce"
    let (badEpoch,badEpochWire)=try make(ch:bad)
    try await reject(.challengeDenied){_ = try await badEpoch.renew(confirmed:true)}
    try check(badEpochWire.calls.filter{$0.method=="POST"}.count==1)
    print("PASS: renewal explicit foreground consent, pinned capability, wrong actor/expired challenge/malformed listener stop")
    let originalKey=s.keys.key
    s.keys.key=nil
    let (lost,lostWire)=try make()
    try await reject(.selectionDenied){_ = try await lost.renew(confirmed:true)}
    try check(lostWire.calls.count==2 && s.keys.creates==1)
    s.keys.key=Key()
    let (swapped,swappedWire)=try make()
    try await reject(.selectionDenied){_ = try await swapped.renew(confirmed:true)}
    try check(swappedWire.calls.count==2 && s.keys.creates==1)
    s.keys.key=originalKey
    // Fixed eight-account capacity is checked before any signed POST. Fake
    // populate exact existing slots with successive issuedAt values without
    // touching the real vault. Selecting the latest ninth attempt is denied.
    let originalRows=s.items.rows
    guard let original=originalRows.values.first,let bytes=original[kSecValueData as String] as? Data,
          let text=String(data:bytes,encoding:.utf8) else{throw Failure.invalid}
    for slot in 1..<8{
        var row=original,fields=text.components(separatedBy:"\n")
        fields[8]=String(at+Int64(slot));fields[9]=String(at+Int64(slot)+86_400_000);fields[10]=token(UInt8(12+slot))
        let account=AxisV2CredentialVault.account(scope:scope,actorId:actorId,slot:slot)
        row[kSecAttrAccount as String]=account;row[kSecValueData as String]=Data(fields.joined(separator:"\n").utf8)
        row[kSecValuePersistentRef as String]=Data(("slot-"+String(slot)).utf8);s.items.rows[account]=row
    }
    let full=try AxisV2CredentialLocator(scope:scope,actorId:actorId,fingerprint:locator.fingerprint,actorCreatedAt:at,
                                      credentialIssuedAt:at+7,slot:7)
    let fullWire=Wire();fullWire.responses=try [response(h),response(id)]
    let capacity=AxisRemoteCredentialRenewal(locator:full,vault:s.vault,keyStore:s.keys,transport:fullWire,
         foreground:{true},clock:{s.clock.time},uptime:{s.clock.uptime},nonce:{client})
    try await reject(.selectionDenied){_ = try await capacity.renew(confirmed:true)}
    try check(fullWire.calls.count==2 && s.items.adds==1)
    s.items.rows=originalRows
    print("PASS: renewal missing/replaced hardware key, bounded full vault deny before signed POST")
    let (unknown,unknownWire)=try make(failAt:4)
    try await reject(.outcomeUnknown){_ = try await unknown.renew(confirmed:true)}
    try await reject(.stateDenied){_ = try await unknown.renew(confirmed:true)}
    try check(unknownWire.calls.filter{$0.method=="POST"}.count==2 && unknownWire.calls.compactMap(\.bearer).isEmpty)
    var badReceipt=receipt;badReceipt["generation"]=generation+2
    let (badReply,replyWire)=try make(r:badReceipt)
    try await reject(.receiptUnverified){_ = try await badReply.renew(confirmed:true)}
    try check(replyWire.calls.count==4)
    var badStatus=credential;badStatus["generation"]=generation
    let (badGet,getWire)=try make(status:badStatus)
    try await reject(.receiptUnverified){_ = try await badGet.renew(confirmed:true)}
    try check(getWire.calls.count==5 && getWire.calls.compactMap(\.bearer)==[token(2)])
    let (lockedFinish,lockedFinishWire)=try make()
    let entered=AsyncStream<Void>.makeStream(),gate=AsyncStream<Void>.makeStream()
    lockedFinishWire.pauseAt=4;lockedFinishWire.entered=entered.continuation;lockedFinishWire.gate=gate.stream
    let dispatch=Task{@MainActor in try await lockedFinish.renew(confirmed:true)}
    var wait=entered.stream.makeAsyncIterator();_ = await wait.next()
    foreground=false;gate.continuation.yield(());gate.continuation.finish()
    try await reject(.outcomeUnknown){_ = try await dispatch.value}
    foreground=true
    try check(lockedFinishWire.calls.count==4 && lockedFinishWire.calls.compactMap(\.bearer).isEmpty)
    let (duplicate,duplicateWire)=try make()
    let canonical=try JSONSerialization.data(withJSONObject:challenge)
    guard let json=String(data:canonical,encoding:.utf8) else{throw Failure.invalid}
    duplicateWire.responses[2]=AxisPinnedRemoteResponse(status:200,body:Data(("{\"v\":1,"+json.dropFirst()).utf8))
    try await reject(.challengeDenied){_ = try await duplicate.renew(confirmed:true)}
    try check(duplicateWire.calls.count==3)
    print("PASS: lost or locked finish remains unknown with no retry; wrong receipt or authenticated generation and duplicate challenge never accepted")
    let (good,wire)=try make()
    let verified=try await good.renew(confirmed:true)
    try check(verified.generation==generation+1 && verified.issuedAt==current && verified.selection.locator==locator)
    try check(wire.calls.map(\.path)==["/api/health","/api/remote/identity","/api/remote/renewal/challenge-v1",
                  "/api/remote/renewal/complete-v1","/api/remote/credential-v1","/api/health","/api/remote/identity"])
    try check(wire.calls.compactMap(\.bearer)==[token(2)] && s.items.adds==1 && s.keys.creates==1)
    guard let raw=try s.keys.key?.publicKeyX963(),let startBody=wire.calls[2].body,let endBody=wire.calls[3].body else{throw Failure.invalid}
    let pub=try P256.Signing.PublicKey(x963Representation:raw)
    func verify(_ raw:Data,_ fields:[String])throws{
        let body=try AxisEnrollmentJSON.decode(raw)
        guard let str=body["signature"] as? String,
              let bytes=Data(base64Encoded:str.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")+"==") else{throw Failure.invalid}
        let sig=try P256.Signing.ECDSASignature(rawRepresentation:bytes)
        try check(pub.isValidSignature(sig,for:Data(fields.joined(separator:"\n").utf8)))
    }
    let fields=[actorId,locator.fingerprint,scope.endpoint,scope.tlsFingerprint,scope.runtimeId,scope.journalId,client]
    try verify(startBody,["axis/remote-credential-renewal-start/v1"]+fields+[String(current+60_000)])
    try verify(endBody,["axis/remote-credential-renewal-finish/v1"]+fields+[axisEnrollmentSHA256(Data(host.utf8)),"4",String(generation),listener,String(current+60_000)])
    print("PASS: expired V2 selection, exact signed start/finish, independent bearer status, same actor, no storage or key creation")
    // Consent and generation persistence are independently tested. Old
    // generationless bytes remain unchanged, not parsed as a generation.
    func storageDeny(_ expected:AxisV2CredentialFailure,_ action:()throws->Void)throws{
        do{try action()}catch let e as AxisV2CredentialFailure{try check(e==expected);return}
        throw Failure.invalid
    }
    try storageDeny(.consentDenied){_ = try AxisV2RenewalStorageConsent(receipt:verified,confirmed:false)}
    let consented=try AxisV2RenewalStorageConsent(receipt:verified,confirmed:true)
    s.keys.key=nil
    try storageDeny(.keyUnavailable){_ = try s.vault.saveRenewed(verified,consent:consented)}
    s.keys.key=originalKey
    try check(s.items.adds==1)
    let new=try s.vault.saveRenewed(verified,consent:consented)
    try check(new.generation==generation+1 && new.actorId==locator.actorId && new.actorCreatedAt==locator.actorCreatedAt &&
              new.fingerprint==locator.fingerprint && new.slot != locator.slot && s.items.adds==2 && s.items.rows.count==2)
    for account in originalRows.keys {
        try check(s.items.rows[account]?[kSecValueData as String] as? Data==originalRows[account]?[kSecValueData as String] as? Data)
    }
    // Reconstruct the vault object (same injected durable fixture rows) and
    // ensure only the exact returned locator can restore a local candidate.
    let reopened=try AxisV2CredentialVault(appPrivateAccessGroup:"FAKETEAM.org.axis.fixture",protectedDataAvailable:{true},
         keyStore:s.keys,clock:{s.clock.time},items:s.items)
    let saved=try reopened.loadSelected(new)
    try check(saved.generation==generation+1 && saved.bearer==token(2) && saved.credentialIssuedAt==current)
    try storageDeny(.staleSelection){_ = try reopened.loadSelected(locator)}
    let generationless=try AxisV2CredentialLocator(scope:scope,actorId:actorId,fingerprint:locator.fingerprint,actorCreatedAt:at,
                                        credentialIssuedAt:current,slot:new.slot)
    try storageDeny(.staleSelection){_ = try reopened.loadSelected(generationless)}
    try storageDeny(.staleSelection){_ = try reopened.saveRenewed(verified,consent:consented)}
    try check(s.items.adds==2)
    print("PASS: separately consented generation-aware add-only save, exact locator reopen, no legacy overwrite or retry")
    // A known local generation is a real lower bound, never a timestamp
    // substitute. Same-millisecond rotation can be valid.
    let (rollback,rollbackWire)=try make(selected:new)
    try await reject(.challengeDenied){_ = try await rollback.renew(confirmed:true)}
    try check(rollbackWire.calls.count==3)
    var nextChallenge=challenge;nextChallenge["currentGeneration"]=generation+1
    var nextReceipt=receipt;nextReceipt["generation"]=generation+2;nextReceipt["token"]=token(3)
    var nextStatus=credential;nextStatus["generation"]=generation+2
    let (sameMillisecond,_)=try make(ch:nextChallenge,r:nextReceipt,status:nextStatus,selected:new)
    let verifiedNext=try await sameMillisecond.renew(confirmed:true)
    try storageDeny(.consentDenied){_ = try reopened.saveRenewed(verifiedNext,consent:consented)}
    let nextConsent=try AxisV2RenewalStorageConsent(receipt:verifiedNext,confirmed:true)
    let next=try reopened.saveRenewed(verifiedNext,consent:nextConsent)
    try check(next.generation==generation+2 && next.credentialIssuedAt==new.credentialIssuedAt && next.slot != new.slot)
    try check(try reopened.loadSelected(next).bearer==token(3))
    try storageDeny(.staleSelection){_ = try reopened.loadSelected(new)}
    try check(s.items.adds==3)
    print("PASS: authenticated same-millisecond generations ordered correctly; downgraded challenge, stale locator and wrong consent rejected")
    // Simulated add may have committed despite an error. Never retry or
    // delete. Explicit selection recovery remains a separate product gate.
    nextChallenge["currentGeneration"]=generation+2
    nextReceipt["generation"]=generation+3;nextReceipt["token"]=token(4)
    nextStatus["generation"]=generation+3
    let (noWrite,_)=try make(ch:nextChallenge,r:nextReceipt,status:nextStatus,selected:next)
    let verifiedNoWrite=try await noWrite.renew(confirmed:true)
    let noWriteConsent=try AxisV2RenewalStorageConsent(receipt:verifiedNoWrite,confirmed:true)
    s.items.nextAdd=errSecNotAvailable;s.items.persistUnknown=false
    try storageDeny(.addUnknown){_ = try reopened.saveRenewed(verifiedNoWrite,consent:noWriteConsent)}
    let newConsentOldReceipt=try AxisV2RenewalStorageConsent(receipt:verifiedNoWrite,confirmed:true)
    try storageDeny(.addUnknown){_ = try reopened.saveRenewed(verifiedNoWrite,consent:newConsentOldReceipt)}
    try check(s.items.adds==4 && s.items.rows.count==3)
    // Only a new explicit host verification can yield a new receipt and
    // attempt a different generation after an uncertain earlier save.
    nextChallenge["currentGeneration"]=generation+3
    nextReceipt["generation"]=generation+4;nextReceipt["token"]=token(5)
    nextStatus["generation"]=generation+4
    let (uncertainSave,_)=try make(ch:nextChallenge,r:nextReceipt,status:nextStatus,selected:next)
    let verifiedUncertain=try await uncertainSave.renew(confirmed:true)
    let uncertainConsent=try AxisV2RenewalStorageConsent(receipt:verifiedUncertain,confirmed:true)
    s.items.nextAdd=errSecNotAvailable;s.items.persistUnknown=true
    try storageDeny(.addUnknown){_ = try reopened.saveRenewed(verifiedUncertain,consent:uncertainConsent)}
    try check(s.items.adds==5 && s.items.rows.count==4)
    try storageDeny(.staleSelection){_ = try reopened.saveRenewed(verifiedUncertain,consent:uncertainConsent)}
    try storageDeny(.staleSelection){_ = try reopened.loadSelected(next)}
    try check(s.items.adds==5 && s.items.rows.count==4)
    s.clock.time+=30_001
    try storageDeny(.expired){_ = try reopened.saveRenewed(verifiedUncertain,consent:uncertainConsent)}
    print("PASS: uncertain native add preserves exact slots and rejects replay; expired evidence cannot persist")
}

// Actual product-native session state machine + real isolated metadata
// pointer + fake Keychain/network. Initial enroll -> explicit save -> reopen
// -> 24h expiry -> same actor renewal/save -> reopen read-only verification.
// No physical device, app entitlement, or production activation.
@MainActor private func testSavedJourney()async throws {
    let base=try invitation(),fixture=Scenario(),scope=base.scope
    let folder=URL(fileURLWithPath:NSTemporaryDirectory(),isDirectory:true).appendingPathComponent("axis-channel-selector-"+UUID().uuidString,isDirectory:true)
    try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
    defer{try? FileManager.default.removeItem(at:folder)}
    let dir=folder.appendingPathComponent("selection",isDirectory:true)
    let h:[String:Any]=["ok":true,"transport":"synthetic-remote-tls-v2","capabilities":["history-v1","enrollment-v2","credential-renewal-v1"]]
    let id:[String:Any]=["runtimeId":scope.runtimeId,"journalId":scope.journalId,"tlsFingerprint":scope.tlsFingerprint]
    func pubs()throws->[AxisPinnedRemoteResponse]{try [response(h),response(id)]}
    var factoryCalls=0,renewWire:Wire?,verifyWire:Wire?,initialWire:Wire?,verificationFactoryCalls=0
    var foreground=true,hostGeneration:Int64=1
    var workbenchWire:Wire?,workbenchCalls=0,unexpectedRowField=false
    func selectionStore()->AxisV2SelectionFileStore{AxisV2SelectionFileStore(testDirectory:dir,available:{foreground})}
    func makeSession()->AxisV2EnrollmentChannelSession{
        AxisV2EnrollmentChannelSession(factory:{i,label in
            factoryCalls+=1
            try check(label==name)
            let (c,e,v)=try fixture.make(i)
            e.responses=try pubs()+pubs()+[receipt(i)]
            v.responses=try pubs()+[snapshot()]+pubs()
            initialWire=e;return c
        },canStart:{foreground},deviceFactory:{
            let store=selectionStore()
            return AxisV2DeviceDependencies(selection:store,clock:{fixture.clock.time},
                verify:{selected,timeout in
                    verificationFactoryCalls+=1
                    let wire=Wire()
                    let l=selected.locator
                    wire.responses=try pubs()+[response(["v":1,"actor":l.actorId,"generation":hostGeneration,
                          "credentialIssuedAt":l.credentialIssuedAt,"expiresAt":selected.expiresAt])]
                    let state=Wire();state.responses=try pubs()+[snapshot(issued:fixture.clock.time)]+pubs()
                    verifyWire=wire
                    return try await AxisV2ReconnectCoordinator(selected:selected,vault:fixture.vault,transport:wire,
                        verifierFactory:{AxisNativeVerifiedActorState(receipt:$0,transport:state,wallClock:{fixture.clock.time},uptime:{fixture.clock.uptime})},
                        available:{foreground},clock:{fixture.clock.time},uptime:{fixture.clock.uptime}).verify(timeout:timeout)
                },renew:{selected,timeout in
                    let wire=Wire(),l=selected.locator,now=fixture.clock.time,client=token(7)
                    let challenge:[String:Any]=["v":1,"actor":l.actorId,"keyFingerprint":l.fingerprint,"endpoint":scope.endpoint,
                        "tlsFingerprint":scope.tlsFingerprint,"runtimeId":scope.runtimeId,"journalId":scope.journalId,
                        "clientNonce":client,"hostNonce":token(8),"grantEpoch":1,"currentGeneration":hostGeneration,
                        "listenerEpoch":token(9),"expiresAt":now+60_000]
                    let result:[String:Any]=["v":1,"device":["id":l.actorId,"name":name,"role":"approver","createdAt":l.actorCreatedAt,
                        "expiresAt":now+86_400_000,"revokedAt":NSNull()],"token":token(3),"credentialIssuedAt":now,"generation":hostGeneration+1]
                    let status:[String:Any]=["v":1,"actor":l.actorId,"credentialIssuedAt":now,"expiresAt":now+86_400_000,"generation":hostGeneration+1]
                    wire.responses=try pubs()+[response(challenge),response(result,code:201),response(status)]+pubs()
                    renewWire=wire
                    let receipt=try await AxisRemoteCredentialRenewal(locator:l,vault:fixture.vault,keyStore:fixture.keys,
                        transport:wire,foreground:{foreground},clock:{fixture.clock.time},uptime:{fixture.clock.uptime},nonce:{client})
                        .renew(confirmed:true,timeout:timeout)
                    hostGeneration+=1;return receipt
                },saveRenewed:{receipt in try fixture.vault.saveRenewed(receipt,consent:AxisV2RenewalStorageConsent(receipt:receipt,confirmed:true))},
                readWorkbench:{selected,request,minSeq,minTime,generation,timeout in
                    workbenchCalls+=1
                    let wire=Wire(),l=selected.locator,t=fixture.clock.time
                    let status=try response(["v":1,"actor":l.actorId,"generation":hostGeneration,
                            "credentialIssuedAt":l.credentialIssuedAt,"expiresAt":selected.expiresAt])
                    func message(_ seq:Int)->[String:Any]{["seq":seq,"id":"m-\(seq)","sessionId":"s-1",
                        "role":"user","body":"fixture message \(seq)","createdAt":t,"actionId":NSNull()]}
                    var state=try AxisEnrollmentJSON.decode(snapshot(issued:t).body)
                    var workbench=state["workbench"] as! [String:Any]
                    workbench["messages"]=[message(5)]
                    workbench["projects"]=[["id":"p-1","name":"fixture","createdAt":t]]
                    workbench["sessions"]=[["id":"s-1","title":"fixture","projectId":"p-1","updatedAt":t,"messageCount":2,"pendingCount":0]]
                    state["events"]=[["seq":1,"kind":"fixture","actionId":NSNull(),"actor":actorId,"at":t,"detail":""]]
                    if unexpectedRowField{workbench["projects"]=[["id":"p-1","name":"fixture","createdAt":t,"extra":"should never cross bridge"]]}
                    state["workbench"]=workbench
                    wire.responses=try pubs()+[status,response(state)]
                    if case .history=request {
                        wire.responses.append(try response(["sessionId":"s-1","messages":[message(2)],"hasMore":false,"nextBeforeSeq":NSNull()]))
                    }
                    wire.responses+=try pubs()+[status]
                    workbenchWire=wire
                    return try await AxisV2WorkbenchReadCoordinator(selected:selected,selection:store,vault:fixture.vault,
                        transport:wire,available:{foreground},clock:{fixture.clock.time},uptime:{fixture.clock.uptime})
                        .read(request,minimumSequence:minSeq,minimumServerTime:minTime,expectedGeneration:generation,timeout:timeout)
                })
        })
    }
    func ask(_ start:(@escaping AxisV2EnrollmentChannelSession.Completion)->Void)async throws->[String:Any]{
        let result=try await withCheckedThrowingContinuation{(c:CheckedContinuation<[String:Any]?,Error>) in
            start{c.resume(with:$0.mapError{$0 as Error})}
        }
        guard let result else{throw Failure.invalid};return result
    }
    func deny(_ expected:AxisV2ChannelFailure,_ action:()throws->Void)throws{
        do{try action()}catch let e as AxisV2ChannelFailure{try check(e==expected);return};throw Failure.invalid
    }
    func denyAsync(_ expected:AxisV2ChannelFailure,_ action:()async throws->Void)async throws{
        do{try await action()}catch let e as AxisV2ChannelFailure{try check(e==expected);return};throw Failure.invalid
    }
    func handle(_ m:[String:Any])throws->String{guard let h=m["handle"] as? String else{throw Failure.invalid};return h}
    let group="FAKETEAM01.org.axis.fixture"
    try deny(.storageProfileUnavailable){_ = try AxisV2EnrollmentBuildConfiguration.productGroup(flag:false,group:group,bundleID:"org.axis.fixture")}
    try deny(.storageProfileUnavailable){_ = try AxisV2EnrollmentBuildConfiguration.productGroup(flag:1,group:group,bundleID:"org.axis.fixture")}
    try check(try AxisV2EnrollmentBuildConfiguration.productGroup(flag:true,group:group,bundleID:"org.axis.fixture")==group)
    let first=makeSession()
    try check(!FileManager.default.fileExists(atPath:dir.path) && factoryCalls==0 && fixture.keys.reads==0)
    let invitationJSON=String(decoding:try JSONSerialization.data(withJSONObject:base.map),as:UTF8.self)
    let prepare=try AxisV2EnrollmentChannelSchema.prepare(["invitationJson":invitationJSON,"name":name,"timeoutMs":7000])
    let prepared=try await ask{first.prepare(prepare,completion:$0)},firstHandle=try handle(prepared)
    try deny(.busy){_ = try first.prepareReconnect()}
    let confirmation=try AxisV2EnrollmentChannelSchema.confirm(["handle":firstHandle,"confirmed":true,"permitNewKey":true,"timeoutMs":7000])
    let accepted=try await ask{first.confirm(confirmation,completion:$0)}
    try check(accepted["actorId"] as? String==actorId && accepted["saved"] as? Bool==false && accepted["bearer"]==nil)
    try check(fixture.items.adds==0 && initialWire?.calls.filter{$0.method=="POST"}.count==1)
    do{_ = try selectionStore().load();throw Failure.invalid}catch AxisV2SelectionFailure.unknown{}
    try check(FileManager.default.fileExists(atPath:dir.appendingPathComponent("enrollment.pending").path))
    try deny(.saveDenied){_ = try first.save(AxisV2EnrollmentChannelSchema.save(["handle":firstHandle,"confirmed":false]))}
    let persisted=try first.save(AxisV2EnrollmentChannelSchema.save(["handle":firstHandle,"confirmed":true]))
    try check(persisted["generation"] is NSNull && persisted["saved"] as? Bool==true && persisted["bearer"]==nil && fixture.items.adds==1)
    guard let old=try selectionStore().load() else{throw Failure.invalid}
    try check(old.locator.actorId==actorId && old.locator.generation==nil)
    first.shutdown()
    let second=makeSession(),selected=try second.prepareReconnect(),h2=try handle(selected)
    try check(selected["status"] as? String=="ready" && selected["generation"] is NSNull && verificationFactoryCalls==0)
    let reconnect=try AxisV2EnrollmentChannelSchema.reconnect(["handle":h2,"timeoutMs":7000])
    let verified=try await ask{second.reconnect(reconnect,completion:$0)}
    try check(verified["status"] as? String=="verified" && verified["saved"] as? Bool==true && verified["generation"] is NSNull && verified["bearer"]==nil)
    try check(verifyWire?.calls.compactMap(\.bearer)==[token(1)] && fixture.items.adds==1 && verificationFactoryCalls==1)
    let stateInput=try AxisV2EnrollmentChannelSchema.workbenchState(["handle":h2,"timeoutMs":7000,"sessionId":NSNull()])
    let stateResult=try await ask{second.workbench(stateInput,completion:$0)}
    try check(Set(stateResult.keys)==["handle","scope","actorId","generation","state"] && stateResult["generation"] is NSNull &&
        stateResult["actorId"] as? String==actorId && stateResult["bearer"]==nil)
    try check(workbenchWire?.calls.map(\.path)==["/api/health","/api/remote/identity","/api/remote/credential-v1",
        "/api/state","/api/health","/api/remote/identity","/api/remote/credential-v1"] &&
        workbenchWire?.calls.compactMap(\.bearer)==[token(1),token(1),token(1)])
    let wrong=try AxisV2EnrollmentChannelSchema.workbenchHistory(["handle":h2,"timeoutMs":7000,"sessionId":"s-1","beforeSeq":4,"limit":2])
    try await denyAsync(.invalidInput){_ = try await ask{second.workbench(wrong,completion:$0)}}
    try check(workbenchCalls==1)
    let history=try AxisV2EnrollmentChannelSchema.workbenchHistory(["handle":h2,"timeoutMs":7000,"sessionId":"s-1","beforeSeq":5,"limit":2])
    let historyResult=try await ask{second.workbench(history,completion:$0)}
    try check(Set(historyResult.keys)==["handle","scope","actorId","generation","history"] &&
        (historyResult["history"] as? [String:Any])?["nextBeforeSeq"] is NSNull &&
        historyResult["generation"] is NSNull)
    try check(workbenchWire?.calls.map(\.path)==["/api/health","/api/remote/identity","/api/remote/credential-v1",
        "/api/state?sessionId=s-1","/api/sessions/s-1/history?beforeSeq=5&limit=2","/api/health","/api/remote/identity","/api/remote/credential-v1"] &&
        workbenchWire?.calls.compactMap(\.bearer)==Array(repeating:token(1),count:4) &&
        workbenchWire?.calls.allSatisfy{$0.method=="GET" && $0.body==nil}==true)
    try await denyAsync(.invalidInput){_ = try await ask{second.workbench(history,completion:$0)}}
    try check(workbenchCalls==2)
    hostGeneration=2
    try await denyAsync(.workbenchDenied){_ = try await ask{second.workbench(stateInput,completion:$0)}}
    try check(workbenchWire?.calls.count==3 && workbenchCalls==3)
    try await denyAsync(.staleHandle){_ = try await ask{second.workbench(stateInput,completion:$0)}}
    hostGeneration=1
    print("PASS: selected native V2 workbench state and exact bounded history, no exported credential, cursor replay and generation change denied")
    try await denyAsync(.selectionConflict){_ = try await ask{second.prepare(prepare,completion:$0)}}
    try check(factoryCalls==1)
    print("PASS: product native initial enrollment, separately saved selector, reopen/verified read-only, no actor replacement")
    fixture.clock.time=at+86_400_001
    let third=makeSession(),expired=try third.prepareReconnect(),h3=try handle(expired)
    try check(expired["status"] as? String=="renewal_required" && renewWire==nil)
    try await denyAsync(.renewalRequired){_ = try await ask{third.reconnect(AxisV2EnrollmentChannelSchema.Reconnect(handle:h3,timeout:7),completion:$0)}}
    try await denyAsync(.consentDenied){_ = try await ask{third.renew(AxisV2EnrollmentChannelSchema.Renew(handle:h3,confirmed:false,timeout:7),completion:$0)}}
    try check(renewWire==nil)
    let ready=try third.prepareReconnect(),h4=try handle(ready)
    let renewed=try await ask{third.renew(AxisV2EnrollmentChannelSchema.Renew(handle:h4,confirmed:true,timeout:20),completion:$0)}
    try check(renewed["status"] as? String=="renewed_unstored" && renewed["generation"] as? Int64==2 &&
              renewed["actorId"] as? String==actorId && renewed["saved"] as? Bool==false && renewed["bearer"]==nil)
    try check(hostGeneration==2 && fixture.items.adds==1 && (try selectionStore().load())==old)
    try deny(.saveDenied){_ = try third.save(AxisV2EnrollmentChannelSchema.Save(handle:h4,confirmed:false))}
    try check(renewWire?.calls.filter{$0.method=="POST"}.count==2 && fixture.items.adds==1)
    let newResult=try third.save(AxisV2EnrollmentChannelSchema.Save(handle:h4,confirmed:true))
    guard let new=try selectionStore().load() else{throw Failure.invalid}
    try check(newResult["generation"] as? Int64==2 && new.locator.generation==2 && new.locator.actorId==actorId && fixture.items.adds==2)
    try check(new.isSuccessor(of:old) && fixture.keys.creates==1)
    third.shutdown()
    let fourth=makeSession(),again=try fourth.prepareReconnect(),h5=try handle(again)
    let reconnected=try await ask{fourth.reconnect(AxisV2EnrollmentChannelSchema.Reconnect(handle:h5,timeout:7),completion:$0)}
    try check(reconnected["status"] as? String=="verified" && reconnected["generation"] as? Int64==2 &&
              verifyWire?.calls.compactMap(\.bearer)==[token(3)])
    let freshInput=try AxisV2EnrollmentChannelSchema.workbenchState(["handle":h5,"timeoutMs":7000,"sessionId":"s-1"])
    let freshState=try await ask{fourth.workbench(freshInput,completion:$0)}
    try check(freshState["generation"] as? Int64==2 && workbenchWire?.calls.compactMap(\.bearer)==Array(repeating:token(3),count:3))
    unexpectedRowField=true
    try await denyAsync(.workbenchDenied){_ = try await ask{fourth.workbench(freshInput,completion:$0)}}
    try check(workbenchWire?.calls.count==4)
    unexpectedRowField=false
    let fifth=makeSession(),h6=try handle(fifth.prepareReconnect())
    _ = try await ask{fifth.reconnect(AxisV2EnrollmentChannelSchema.Reconnect(handle:h6,timeout:7),completion:$0)}
    let cancelInput=try AxisV2EnrollmentChannelSchema.workbenchState(["handle":h6,"timeoutMs":7000,"sessionId":NSNull()])
    let previousCalls=workbenchCalls
    let cancelled=await withCheckedContinuation{(c:CheckedContinuation<Result<[String:Any]?,AxisV2ChannelFailure>,Never>) in
        fifth.workbench(cancelInput){c.resume(returning:$0)}
        foreground=false
    }
    if case .failure(.foregroundRequired)=cancelled{}else{throw Failure.invalid}
    try check(workbenchCalls==previousCalls)
    foreground=true
    print("PASS: renewed native workbench generation, unexpected nested fields and inactive pre-dispatch denied")
    print("PASS: native product same actor 24h renewal, separately saved generation pointer, explicit reopen status verification")
    foreground=false
    try deny(.foregroundRequired){_ = try fourth.prepareReconnect()}
    try check(fixture.items.adds==2)
    foreground=true
    let raceFixture=Scenario(),raceDir=folder.appendingPathComponent("race",isDirectory:true),raceStore=AxisV2SelectionFileStore(testDirectory:raceDir)
    let (raceC,raceW,_)=try raceFixture.make(base)
    func raceSession()->AxisV2EnrollmentChannelSession{
        AxisV2EnrollmentChannelSession(factory:{_,_ in raceC},canStart:{foreground},deviceFactory:{
            AxisV2DeviceDependencies(selection:raceStore,clock:{raceFixture.clock.time},verify:{_,_ in throw Failure.invalid},
                renew:{_,_ in throw Failure.invalid},saveRenewed:{_ in throw Failure.invalid})
        })
    }
    let race=raceSession(),racePrep=try await ask{race.prepare(prepare,completion:$0)},raceHandle=try handle(racePrep)
    let raceResult=await withCheckedContinuation{(c:CheckedContinuation<Result<[String:Any]?,AxisV2ChannelFailure>,Never>) in
        race.confirm(AxisV2EnrollmentChannelSchema.Confirm(handle:raceHandle,confirmed:true,permitNewKey:true,timeout:7)){c.resume(returning:$0)}
        // The event arrives after durable intent but before async task runs.
        foreground=false
    }
    if case .failure(.foregroundRequired)=raceResult{}else{throw Failure.invalid}
    try check(raceW.calls.count==2 && raceFixture.keys.reads==0 && raceFixture.items.adds==0)
    foreground=true;race.shutdown()
    let restartedRace=raceSession()
    try await denyAsync(.selectionUnconfirmed){_ = try await ask{restartedRace.prepare(prepare,completion:$0)}}
    try deny(.selectionUnconfirmed){_ = try restartedRace.prepareReconnect()}
    try check(raceW.calls.count==2 && raceFixture.keys.reads==0)
    print("PASS: inactive race after durable initial fence blocks all network/key dispatch and restart re-enrollment")
}

@main private struct Tests {
    @MainActor static func main()async throws{
        try await testRenewal()
        try await testSavedJourney()
        let i=try invitation(),s=Scenario(),(c,e,v)=try s.make(i)
        try await reject(.stateDenied){_ = try c.save(confirmed:true)}
        let scope=try await c.prepare()
        try check(s.keys.reads==0 && s.keys.creates==0 && s.items.queries==0 && s.items.adds==0 && e.calls.count==2 && v.calls.isEmpty)
        let summary=try await c.enroll(approval:consent(i,scope),selectedSession:"s-1")
        try check(summary.actorId==actorId && summary.credentialIssuedAt==at && s.keys.creates==1 && s.items.adds==0)
        try check(e.calls.filter{$0.method=="POST"}.map(\.path)==["/api/remote/pair-v2"] && e.calls.compactMap(\.bearer).isEmpty)
        try check(v.calls.map(\.path)==["/api/health","/api/remote/identity","/api/state?sessionId=s-1","/api/health","/api/remote/identity"] && v.calls.compactMap(\.bearer)==[token(1)])
        try await reject(.saveDenied){_ = try c.save(confirmed:false)};try check(s.items.queries==0)
        let locator=try c.save(confirmed:true)
        let record=try s.vault.loadSelected(locator)
        try check(s.items.adds==1 && record.actorId==actorId && record.bearer==token(1))
        try await reject(.stateDenied){_ = try c.save(confirmed:true)}
        try await reject(.stateDenied){_ = try await c.enroll(approval:consent(i,scope))}
        print("PASS: prepare no key, exact proof enrollment, actor verification, separately consented vault save")

        s.clock.time+=1000
        let rotation=try invitation(.rotate,issued:s.clock.time),(rot,rotWire,_)=try s.make(rotation,issued:s.clock.time,n:2)
        let rs=try await rot.prepare();let summary2=try await rot.enroll(approval:consent(rotation,rs,new:false))
        try check(summary2.actorCreatedAt==summary.actorCreatedAt && summary2.credentialIssuedAt==at+1000 && s.keys.creates==1)
        let next=try rot.save(confirmed:true,previous:locator)
        try check(next.actorId==locator.actorId && next.credentialIssuedAt>locator.credentialIssuedAt && s.items.adds==2 && rotWire.calls.compactMap(\.bearer).isEmpty)

        let l=Scenario(),li=try invitation(.bindLegacy),(lc,le,_)=try l.make(li,n:2)
        let ls=try await lc.prepare(),old=try AxisLegacyEnrollmentAuthorization(scope:ls,actorId:actorId,bearer:token(1),createdAt:at-1000,expiresAt:at-1000+86_400_000)
        _ = try await lc.enroll(approval:consent(li,ls),legacy:old)
        try check(le.calls.last?.path=="/api/remote/bind-legacy-v2" && le.calls.compactMap(\.bearer)==[old.bearer] && l.items.adds==0)
        _ = try lc.save(confirmed:true)
        try check(l.items.adds==1)
        let missing=Scenario(),(mc,me,_)=try missing.make(li);let ms=try await mc.prepare()
        try await reject(.legacyDenied){_ = try await mc.enroll(approval:consent(li,ms))}
        try check(missing.keys.reads==0 && me.calls.count==2)
        print("PASS: same actor rotation plus exact legacy selection, no inferred credentials")

        let wrong=Scenario(),(wc,we,_)=try wrong.make(i);let ws=try await wc.prepare()
        try await reject(.consentDenied){_ = try await wc.enroll(approval:consent(i,ws,label:"other"))}
        try check(wrong.keys.creates==0 && we.calls.count==2)
        let absent=Scenario();absent.clock.time=at+1000;let (ac,ae,_)=try absent.make(rotation,issued:at+1000,n:2);let ascope=try await ac.prepare()
        try await reject(.proofDenied){_ = try await ac.enroll(approval:consent(rotation,ascope))}
        try check(absent.keys.creates==0 && ae.calls.count==2)

        let lost=Scenario(),(lostC,lostE,lostV)=try lost.make(i);lostE.failAt=5;let lostScope=try await lostC.prepare()
        try await reject(.outcomeUnknown){_ = try await lostC.enroll(approval:consent(i,lostScope))}
        try check(lostE.calls.filter{$0.method=="POST"}.count==1 && lostV.calls.isEmpty && lost.items.adds==0)
        try await reject(.stateDenied){_ = try await lostC.enroll(approval:consent(i,lostScope))}
        let unverified=Scenario(),(uc,ue,uv)=try unverified.make(i,actor:otherActor);let us=try await uc.prepare()
        try await reject(.enrolledUnverified){_ = try await uc.enroll(approval:consent(i,us))}
        try check(ue.calls.filter{$0.method=="POST"}.count==1 && uv.calls.compactMap(\.bearer).count==1 && unverified.items.adds==0)
        try await reject(.stateDenied){_ = try uc.save(confirmed:true)}
        let uncertain=Scenario(),(sc,_,_)=try uncertain.make(i);let ss=try await sc.prepare()
        _ = try await sc.enroll(approval:consent(i,ss));uncertain.items.nextAdd=errSecNotAvailable
        try await reject(.saveUnconfirmed){_ = try sc.save(confirmed:true)}
        try check(uncertain.items.adds==1);try await reject(.stateDenied){_ = try sc.save(confirmed:true)}
        print("PASS: wrong consent/key, lost reply, unverified actor, unknown add fail closed, no automatic retry")

        let cancel=Scenario(),(cc,ce,cv)=try cancel.make(i);let cs=try await cc.prepare()
        let entered=AsyncStream<Void>.makeStream(),gate=AsyncStream<Void>.makeStream()
        ce.pauseAt=5;ce.entered=entered.continuation;ce.gate=gate.stream
        let approval=try consent(i,cs),task=Task{@MainActor in try await cc.enroll(approval:approval)}
        var iterator=entered.stream.makeAsyncIterator();_ = await iterator.next()
        await cc.close();gate.continuation.yield(());gate.continuation.finish()
        try await reject(.outcomeUnknown){_ = try await task.value}
        try check(cv.calls.isEmpty && cancel.items.adds==0)
        print("PASS: close during dispatch conservatively retains unknown outcome")

        // Registered typed channel session runs the real coordinator with
        // fake I/O, no V1 fallback, exact opaque handle and separate save.
        let channelScenario=Scenario(),(channelCoordinator,channelEnroll,channelVerify)=try channelScenario.make(i)
        var made=0
        let channel=AxisV2EnrollmentChannelSession(factory:{invite,label in
            try check(invite==i && label==name);made+=1;return channelCoordinator
        },canStart:{true})
        try check(made==0 && channelScenario.keys.reads==0 && channelEnroll.calls.isEmpty)
        let requestJSON=String(data:try JSONSerialization.data(withJSONObject:i.map),encoding:.utf8)!
        let raw:[String:Any]=["invitationJson":requestJSON,"name":name,"timeoutMs":7000]
        let valid=try AxisV2EnrollmentChannelSchema.prepare(raw)
        func rejects(_ code:AxisV2ChannelFailure,_ body:()throws->Void)throws {
            do{try body()}catch let e as AxisV2ChannelFailure{try check(e==code);return}
            throw Failure.invalid
        }
        try rejects(.invalidInput){_ = try AxisV2EnrollmentChannelSchema.prepare(raw.merging(["bearer":token(9)]){$1})}
        try rejects(.invalidInput){_ = try AxisV2EnrollmentChannelSchema.prepare(raw.merging(["timeoutMs":true]){$1})}
        let duplicate=requestJSON.replacingOccurrences(of:"{",with:"{\"v\":1,",range:requestJSON.startIndex..<requestJSON.index(after:requestJSON.startIndex))
        try rejects(.invalidInput){_ = try AxisV2EnrollmentChannelSchema.prepare(raw.merging(["invitationJson":duplicate]){$1})}
        let rotatedJSON=String(data:try JSONSerialization.data(withJSONObject:rotation.map),encoding:.utf8)!
        try rejects(.unsupportedMode){_ = try AxisV2EnrollmentChannelSchema.prepare(raw.merging(["invitationJson":rotatedJSON]){$1})}
        let legacyJSON=String(data:try JSONSerialization.data(withJSONObject:li.map),encoding:.utf8)!
        try rejects(.unsupportedMode){_ = try AxisV2EnrollmentChannelSchema.prepare(raw.merging(["invitationJson":legacyJSON]){$1})}
        try rejects(.storageProfileUnavailable){_ = try AxisV2EnrollmentBuildConfiguration.privateGroup(nil,bundleID:"org.axis.fixture")}
        try rejects(.storageProfileUnavailable){_ = try AxisV2EnrollmentBuildConfiguration.privateGroup("FAKETEAM01.org.other",bundleID:"org.axis.fixture")}
        try check(try AxisV2EnrollmentBuildConfiguration.privateGroup("FAKETEAM01.org.axis.fixture",bundleID:"org.axis.fixture")=="FAKETEAM01.org.axis.fixture")
        let blocked=AxisV2EnrollmentChannelSession(factory:{_,_ in throw AxisV2ChannelFailure.storageProfileUnavailable},canStart:{true})
        let noProfile=await withCheckedContinuation{(continuation:CheckedContinuation<Result<[String:Any]?,AxisV2ChannelFailure>,Never>) in blocked.prepare(valid){continuation.resume(returning:$0)}}
        if case .failure(.storageProfileUnavailable)=noProfile{}else{throw Failure.invalid}
        let prepared=try await withCheckedThrowingContinuation{(continuation:CheckedContinuation<[String:Any]?,Error>) in
            channel.prepare(valid){continuation.resume(with:$0.mapError{$0 as Error})}
        }
        guard let prepared,let handle=prepared["handle"] as? String else{throw Failure.invalid}
        try check(made==1 && channelEnroll.calls.count==2 && channelVerify.calls.isEmpty && channelScenario.items.adds==0)
        try check(Set(prepared.keys)==["handle","scope","mode","name","expiresAt"])
        try rejects(.invalidInput){_ = try AxisV2EnrollmentChannelSchema.confirm(["handle":handle,"confirmed":1,"permitNewKey":true,"timeoutMs":7000])}
        let confirmation=try AxisV2EnrollmentChannelSchema.confirm(["handle":handle,"confirmed":true,"permitNewKey":true,"timeoutMs":7000])
        let result=try await withCheckedThrowingContinuation{(continuation:CheckedContinuation<[String:Any]?,Error>) in
            channel.confirm(confirmation){continuation.resume(with:$0.mapError{$0 as Error})}
        }
        guard let result else{throw Failure.invalid}
        try check(result["actorId"] as? String==actorId && result["saved"] as? Bool==false && result["token"]==nil && result["bearer"]==nil)
        try check(channelScenario.items.adds==0 && channelEnroll.calls.filter{$0.method=="POST"}.map(\.path)==["/api/remote/pair-v2"])
        try rejects(.saveDenied){_ = try channel.save(AxisV2EnrollmentChannelSchema.save(["handle":handle,"confirmed":false]))}
        let saved=try channel.save(AxisV2EnrollmentChannelSchema.save(["handle":handle,"confirmed":true]))
        try check(saved["saved"] as? Bool==true && saved["bearer"]==nil && channelScenario.items.adds==1)
        try rejects(.staleHandle){_ = try channel.save(AxisV2EnrollmentChannelSchema.save(["handle":handle,"confirmed":true]))}
        print("PASS: channel inert registration, strict typed whitelist, absent profile, no fallback, independent remember")

        let lifecycleScenario=Scenario(),(lifecycleCoordinator,lifecycleWire,lifecycleVerifier)=try lifecycleScenario.make(i)
        let lifecycle=AxisV2EnrollmentChannelSession(factory:{_,_ in lifecycleCoordinator},canStart:{true})
        let prepared2=try await withCheckedThrowingContinuation{(continuation:CheckedContinuation<[String:Any]?,Error>) in
            lifecycle.prepare(valid){continuation.resume(with:$0.mapError{$0 as Error})}
        }
        guard let handle2=prepared2?["handle"] as? String else{throw Failure.invalid}
        let entered2=AsyncStream<Void>.makeStream(),gate2=AsyncStream<Void>.makeStream()
        lifecycleWire.pauseAt=5;lifecycleWire.entered=entered2.continuation;lifecycleWire.gate=gate2.stream
        let confirm2=try AxisV2EnrollmentChannelSchema.confirm(["handle":handle2,"confirmed":true,"permitNewKey":true,"timeoutMs":7000])
        let pending2=Task{@MainActor in await withCheckedContinuation{(continuation:CheckedContinuation<Result<[String:Any]?,AxisV2ChannelFailure>,Never>) in
            lifecycle.confirm(confirm2){continuation.resume(returning:$0)}
        }}
        var iterator2=entered2.stream.makeAsyncIterator();_ = await iterator2.next()
        lifecycle.cancelActive();gate2.continuation.yield(());gate2.continuation.finish()
        let cancelled=await pending2.value
        if case .failure(.outcomeUnknown)=cancelled{}else{throw Failure.invalid}
        try check(lifecycleVerifier.calls.isEmpty && lifecycleScenario.items.adds==0)
        try rejects(.staleHandle){try lifecycle.close(handle2)}
        lifecycle.shutdown()
        print("PASS: lifecycle cancel detaches active handle, late dispatch outcome stays unknown")

        var activeApp=true,protectedData=true,queries=0,factoryCalls=0
        let gateState=AxisV2EnrollmentLifecycleGate(active:{queries+=1;return activeApp},protectedData:{queries+=1;return protectedData})
        let guarded=Scenario(),(g1,g1wire,_)=try guarded.make(i)
        let guardedSession=AxisV2EnrollmentChannelSession(factory:{_,_ in factoryCalls+=1;return g1},canStart:{gateState.canStart()})
        try check(queries==0 && factoryCalls==0)
        // Background event arrives even before UIKit's property changes.
        gateState.didEnterBackground()
        let background=await withCheckedContinuation{(continuation:CheckedContinuation<Result<[String:Any]?,AxisV2ChannelFailure>,Never>) in
            guardedSession.prepare(valid){continuation.resume(returning:$0)}
        }
        if case .failure(.foregroundRequired)=background{}else{throw Failure.invalid}
        try check(factoryCalls==0 && g1wire.calls.isEmpty)
        gateState.didBecomeActive();protectedData=false
        let locked=await withCheckedContinuation{(continuation:CheckedContinuation<Result<[String:Any]?,AxisV2ChannelFailure>,Never>) in
            guardedSession.prepare(valid){continuation.resume(returning:$0)}
        }
        if case .failure(.foregroundRequired)=locked{}else{throw Failure.invalid}
        try check(factoryCalls==0 && g1wire.calls.isEmpty)
        protectedData=true;gateState.willLock()
        try check(!gateState.canStart());gateState.didUnlock()
        // Foreground was true in the handler, but false before its Task ran.
        let blockedExecution=await withCheckedContinuation{(continuation:CheckedContinuation<Result<[String:Any]?,AxisV2ChannelFailure>,Never>) in
            guardedSession.prepare(valid){continuation.resume(returning:$0)}
            activeApp=false
        }
        if case .failure(.foregroundRequired)=blockedExecution{}else{throw Failure.invalid}
        try check(factoryCalls==1 && g1wire.calls.isEmpty && guarded.keys.reads==0 && guarded.items.adds==0)
        activeApp=true;guardedSession.shutdown()
        print("PASS: lazy lifecycle gate blocks background/locked handlers and late task execution without I/O")

        let g2Scenario=Scenario(),(g2,g2wire,_)=try g2Scenario.make(i)
        let g2Session=AxisV2EnrollmentChannelSession(factory:{_,_ in g2},canStart:{gateState.canStart()})
        let prepG2=try await withCheckedThrowingContinuation{(continuation:CheckedContinuation<[String:Any]?,Error>) in
            g2Session.prepare(valid){continuation.resume(with:$0.mapError{$0 as Error})}
        }
        guard let g2Handle=prepG2?["handle"] as? String else{throw Failure.invalid}
        let g2Confirm=try AxisV2EnrollmentChannelSchema.confirm(["handle":g2Handle,"confirmed":true,"permitNewKey":true,"timeoutMs":7000])
        let deniedConfirm=await withCheckedContinuation{(continuation:CheckedContinuation<Result<[String:Any]?,AxisV2ChannelFailure>,Never>) in
            g2Session.confirm(g2Confirm){continuation.resume(returning:$0)}
            protectedData=false
        }
        if case .failure(.foregroundRequired)=deniedConfirm{}else{throw Failure.invalid}
        try check(g2wire.calls.count==2 && g2Scenario.keys.reads==0)
        protectedData=true;g2Session.shutdown()

        let g3Scenario=Scenario(),(g3,_,_)=try g3Scenario.make(i)
        let g3Session=AxisV2EnrollmentChannelSession(factory:{_,_ in g3},canStart:{gateState.canStart()})
        let prepG3=try await withCheckedThrowingContinuation{(continuation:CheckedContinuation<[String:Any]?,Error>) in
            g3Session.prepare(valid){continuation.resume(with:$0.mapError{$0 as Error})}
        }
        guard let g3Handle=prepG3?["handle"] as? String else{throw Failure.invalid}
        let g3Confirm=try AxisV2EnrollmentChannelSchema.confirm(["handle":g3Handle,"confirmed":true,"permitNewKey":true,"timeoutMs":7000])
        _ = try await withCheckedThrowingContinuation{(continuation:CheckedContinuation<[String:Any]?,Error>) in
            g3Session.confirm(g3Confirm){continuation.resume(with:$0.mapError{$0 as Error})}
        }
        gateState.willLock()
        try rejects(.foregroundRequired){_ = try g3Session.save(AxisV2EnrollmentChannelSchema.save(["handle":g3Handle,"confirmed":true]))}
        try check(g3Scenario.items.adds==0 && g3Scenario.items.queries==0)
        gateState.didUnlock();g3Session.shutdown()

        // The notification handler synchronously detaches the *current*
        // handle. Its deferred coordinator cleanup cannot cancel a new one.
        let oldScenario=Scenario(),(oldC,oldW,_)=try oldScenario.make(i)
        let newScenario=Scenario(),(newC,newW,_)=try newScenario.make(i)
        var factories=0
        let transitions=AxisV2EnrollmentChannelSession(factory:{_,_ in factories+=1;return factories==1 ? oldC:newC},canStart:{gateState.canStart()})
        let oldEntered=AsyncStream<Void>.makeStream(),oldWait=AsyncStream<Void>.makeStream()
        oldW.pauseAt=1;oldW.entered=oldEntered.continuation;oldW.gate=oldWait.stream
        let oldTask=Task{@MainActor in await withCheckedContinuation{(continuation:CheckedContinuation<Result<[String:Any]?,AxisV2ChannelFailure>,Never>) in
            transitions.prepare(valid){continuation.resume(returning:$0)}
        }}
        var oldIterator=oldEntered.stream.makeAsyncIterator();_ = await oldIterator.next()
        gateState.didEnterBackground();transitions.cancelActive()
        gateState.didBecomeActive()
        let newPrep=try await withCheckedThrowingContinuation{(continuation:CheckedContinuation<[String:Any]?,Error>) in
            transitions.prepare(valid){continuation.resume(with:$0.mapError{$0 as Error})}
        }
        oldWait.continuation.yield(());oldWait.continuation.finish()
        let oldResult=await oldTask.value
        if case .failure(.cancelled)=oldResult{}else{throw Failure.invalid}
        guard let newHandle=newPrep?["handle"] as? String else{throw Failure.invalid}
        try check(factories==2 && newW.closed==0)
        try transitions.close(newHandle)
        print("PASS: foreground/lock rechecks before confirm/save; synchronous detach never closes new foreground handle")


    }
}
