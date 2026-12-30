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
    var rows=[String:[String:Any]](),queries=0,adds=0,nextAdd:OSStatus?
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
@main private struct Tests {
    @MainActor static func main()async throws{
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
    }
}
