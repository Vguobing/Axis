// Fake Keychain and signing key, actual isolated selector/lock filesystem.
// No system Keychain API, user DB, real model, device, or network execution.
import Foundation
import CryptoKit
import Security
import CoreFoundation
import Darwin
private enum TestError:Error{case failed}
private func check(_ value:Bool,_ label:String)throws{guard value else{print("FAIL: \(label)");throw TestError.failed}}
private func deny(_ expected:AxisV2CredentialFailure,_ action:()async throws->Void)async throws{
    do{try await action()}catch let e as AxisV2CredentialFailure{try check(e==expected,"expected \(expected), got \(e)");return};throw TestError.failed
}
private func denied(_ action:()async throws->Void)async throws{
    do{try await action()}catch{return};throw TestError.failed
}
private let at:Int64=1_800_000_000_000
private let actor="remote-12345678-1111-4111-8111-123456789abc",name="Synthetic 手机",group="FAKETEAM.org.axis.fixture"
private func token(_ n:UInt8)->String{axisEnrollmentBase64URL(Data(repeating:n,count:32))}
private final class Key:AxisInstallationSigningKey{
    let protection=AxisInstallationKeyProtection.secureEnclaveThisDeviceOnly
    let key=P256.Signing.PrivateKey()
    func publicKeyX963()throws->Data{key.publicKey.x963Representation}
    func signSHA256P1363(_ message:Data)throws->Data{try key.signature(for:message).rawRepresentation}
}
private final class Keys:AxisInstallationKeyStorage{
    let creationProtection=AxisInstallationKeyProtection.secureEnclaveThisDeviceOnly
    var key:Key?=Key(),creates=0
    func read(_ namespace:AxisInstallationJournal)throws->AxisInstallationKeyLookup{
        if let key{return .present(AxisStoredInstallationKey(namespace:namespace,signer:key))}
        return .absent
    }
    func createIfAbsent(_ namespace:AxisInstallationJournal)throws->AxisInstallationKeyCreation{creates+=1;throw TestError.failed}
}
private final class Items:AxisInstallationItemAPI{
    var rows=[String:[String:Any]](),adds=0,deletes=0,bad=false,nextDelete:OSStatus=errSecSuccess
    var deleteEffect=true,syncFound=false,locked=false,onDelete:(()->Void)?
    func copy(_ q:[String:Any])->(OSStatus,Any?){
        guard q[kSecClass as String] as? String==kSecClassGenericPassword as String,
              q[kSecAttrService as String] as? String==AxisV2CredentialVault.service,
              q[kSecAttrAccessGroup as String] as? String==group,
              let tag=q[kSecAttrAccount as String] as? String else{bad=true;return(errSecParam,nil)}
        if locked{return(errSecInteractionNotAllowed,nil)}
        if q[kSecAttrSynchronizable as String] as? Bool==true,!syncFound{return(errSecItemNotFound,nil)}
        guard var row=rows[tag] else{return(errSecItemNotFound,nil)}
        if q[kSecMatchLimit as String] as? String==kSecMatchLimitAll as String{
            row.removeValue(forKey:kSecValueData as String);row.removeValue(forKey:kSecValuePersistentRef as String)
            return(errSecSuccess,[row])
        }
        return(errSecSuccess,row)
    }
    func add(_ q:[String:Any])->OSStatus{
        adds+=1
        guard q[kSecAttrService as String] as? String==AxisV2CredentialVault.service,
              q[kSecAttrAccessGroup as String] as? String==group,
              let tag=q[kSecAttrAccount as String] as? String,rows[tag]==nil else{bad=true;return errSecParam}
        var row=q;row[kSecAttrSynchronizable as String]=kCFBooleanFalse
        row[kSecValuePersistentRef as String]=Data(UUID().uuidString.utf8)
        row[kSecAttrCreationDate as String]=Date(timeIntervalSince1970:Double(at)/1000)
        rows[tag]=row;return errSecSuccess
    }
    func delete(_ q:[String:Any])->OSStatus{
        deletes+=1
        guard Set(q.keys)==[kSecClass as String,kSecAttrService as String,kSecAttrAccount as String,kSecAttrAccessGroup as String,
                           kSecAttrAccessible as String,kSecValuePersistentRef as String],
              q[kSecClass as String] as? String==kSecClassGenericPassword as String,
              q[kSecAttrService as String] as? String==AxisV2CredentialVault.service,
              q[kSecAttrAccessGroup as String] as? String==group,
              q[kSecAttrAccessible as String] as? String==kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String,
              let tag=q[kSecAttrAccount as String] as? String,let row=rows[tag],
              q[kSecValuePersistentRef as String] as? Data==row[kSecValuePersistentRef as String] as? Data
        else{bad=true;return errSecParam}
        if deleteEffect{rows.removeValue(forKey:tag)}
        onDelete?();return nextDelete
    }
}
private final class Wire:AxisNativeEnrollmentRequesting,@unchecked Sendable{
    var responses=[AxisPinnedRemoteResponse](),calls=[(String,String,String?)](),closed=0,expectedBearer:String?
    var pauseAt:Int?,entered:AsyncStream<Void>.Continuation?,gate:AsyncStream<Void>?
    func request(method:String,path:String,body:Data?,bearer:String?,timeout:TimeInterval)async throws->AxisPinnedRemoteResponse{
        calls.append((method,path,bearer))
        if calls.count==pauseAt{entered?.yield(());if let gate{for await _ in gate{break}}}
        guard !responses.isEmpty,bearer==nil || bearer==expectedBearer else{throw TestError.failed};return responses.removeFirst()
    }
    func close(){closed+=1}
}
private func response(_ v:[String:Any],status:Int=200)throws->AxisPinnedRemoteResponse{
    AxisPinnedRemoteResponse(status:status,body:try JSONSerialization.data(withJSONObject:v))
}
@MainActor private final class Fixture{
    let root:URL,scope:AxisPinnedRemoteScope,keys=Keys(),items=Items()
    var time=at+1_000,hostGeneration:Int64=8,hostIssued=at,hostToken=token(8),wireCount=0
    var failAtWire:Int?,statusOverride:Int64?,wires=[Wire](),unlocked=true
    var pauseAtWire:Int?,entered:AsyncStream<Void>.Continuation?,gate:AsyncStream<Void>?
    let fingerprint:String
    lazy var store=AxisV2SelectionFileStore(testDirectory:root.appendingPathComponent("selection",isDirectory:true),available:{[unowned self] in unlocked})
    lazy var vault=try! AxisV2CredentialVault(appPrivateAccessGroup:group,protectedDataAvailable:{[unowned self] in unlocked},
        keyStore:keys,clock:{[unowned self] in time},items:items,testWriterDirectory:root.appendingPathComponent("writer",isDirectory:true))
    lazy var maintenance=AxisV2GenerationMaintenance(store:store,vault:vault,clock:{[unowned self] in time},
        wire:{[unowned self] _ in self.makeStatusWire()},uptime:{1})
    init(root:URL,full:Bool=true,initialOnly:Bool=false)throws{
        self.root=root
        scope=try AxisPinnedRemoteScope(endpoint:"https://192.168.1.9:8789",tlsFingerprint:String(repeating:"a",count:64),
                 runtimeId:String(repeating:"b",count:64),journalId:String(repeating:"c",count:64))
        fingerprint=axisEnrollmentSHA256(try keys.key!.publicKeyX963())
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        let old=try selected(slot:0,gen:nil)
        try seed(slot:0,gen:nil,n:1)
        let pending=try initialIntent()
        try store.beginInitial(pending);try store.publishInitial(old,intent:pending)
        if full{
            for i in 1..<8{try seed(slot:i,gen:Int64(i+1),n:UInt8(i+1))}
            try store.publish(selected(slot:7,gen:8),expected:old)
        }else if initialOnly{hostGeneration=1;hostToken=token(1)}
        else{
            try seed(slot:1,gen:2,n:2);hostGeneration=2;hostToken=token(2)
            try store.publish(selected(slot:1,gen:2),expected:old)
        }
    }
    func initialIntent()throws->AxisV2InitialIntent{
        let invitation=try AxisEnrollmentV2Invitation(["v":2,"endpoint":scope.endpoint,"tlsFingerprint":scope.tlsFingerprint,
           "runtimeId":scope.runtimeId,"journalId":scope.journalId,"mode":"enroll","target":NSNull(),"code":token(0),"expiresAt":at+300_000])
        return try AxisV2InitialIntent(handle:"00000000-0000-4000-8000-000000000001",invitation:invitation,name:name)
    }
    func selected(slot:Int,gen:Int64?,scope s:AxisPinnedRemoteScope?=nil,issued:Int64=at)throws->AxisV2SelectedLocator{
        try AxisV2SelectedLocator(locator:AxisV2CredentialLocator(scope:s ?? scope,actorId:actor,fingerprint:fingerprint,
            actorCreatedAt:at,credentialIssuedAt:issued,slot:slot,generation:gen),name:name)
    }
    func account(_ slot:Int)->String{AxisV2CredentialVault.account(scope:scope,actorId:actor,slot:slot)}
    func seed(slot:Int,gen:Int64?,n:UInt8,scope s:AxisPinnedRemoteScope?=nil,numeric:Bool=false,issued:Int64=at)throws{
        let scope=s ?? self.scope,tag=account(slot)
        var fields=[gen==nil ? "axis/remote-credential/v2":"axis/remote-credential/v2-generation-v1",scope.endpoint,
            scope.tlsFingerprint,scope.runtimeId,scope.journalId,actor,fingerprint,String(at),String(issued),String(issued+86_400_000),token(n)]
        if let gen{fields.append(String(gen))}
        items.rows[tag]=[kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:AxisV2CredentialVault.service,
            kSecAttrAccount as String:tag,kSecAttrAccessGroup as String:group,kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrGeneric as String:Data("axis/local-bearer-generation/v2".utf8),kSecAttrSynchronizable as String:numeric ? NSNumber(value:0) as Any:kCFBooleanFalse! as Any,
            kSecValueData as String:Data(fields.joined(separator:"\n").utf8),kSecValuePersistentRef as String:Data(("ref-"+String(slot)+"-"+String(n)).utf8),
            kSecAttrCreationDate as String:Date(timeIntervalSince1970:Double(at)/1000)]
    }
    func pubs()throws->[AxisPinnedRemoteResponse]{
        try [response(["ok":true,"transport":"synthetic-remote-tls-v2","capabilities":["history-v1","enrollment-v2","credential-renewal-v1"]]),
             response(["runtimeId":scope.runtimeId,"journalId":scope.journalId,"tlsFingerprint":scope.tlsFingerprint])]
    }
    func makeStatusWire()->Wire{
        wireCount+=1;let wire=Wire();wire.expectedBearer=hostToken;wires.append(wire)
        if pauseAtWire==wireCount{wire.pauseAt=1;wire.entered=entered;wire.gate=gate}
        wire.responses=try! pubs()+[response(["v":1,"actor":actor,"credentialIssuedAt":hostIssued,"expiresAt":hostIssued+86_400_000,
              "generation":statusOverride ?? hostGeneration],status:failAtWire==wireCount ? 401:200)]+pubs()
        return wire
    }
    func selectedCurrent()throws->AxisV2SelectedLocator{guard let p=try store.load() else{throw TestError.failed};return p}
    func renewal(_ selected:AxisV2SelectedLocator,n:UInt8,newGeneration:Int64)async throws->AxisRenewalVerifiedReceipt{
        let wire=Wire(),l=selected.locator,client=token(90)
        wire.expectedBearer=token(n)
        let challenge:[String:Any]=["v":1,"actor":actor,"keyFingerprint":l.fingerprint,"endpoint":scope.endpoint,"tlsFingerprint":scope.tlsFingerprint,
          "runtimeId":scope.runtimeId,"journalId":scope.journalId,"clientNonce":client,"hostNonce":token(91),"grantEpoch":1,
          "currentGeneration":newGeneration-1,"listenerEpoch":token(92),"expiresAt":time+60_000]
        let r:[String:Any]=["v":1,"device":["id":actor,"name":name,"role":"approver","createdAt":at,"expiresAt":time+86_400_000,"revokedAt":NSNull()],
          "token":token(n),"credentialIssuedAt":time,"generation":newGeneration]
        let status:[String:Any]=["v":1,"actor":actor,"credentialIssuedAt":time,"expiresAt":time+86_400_000,"generation":newGeneration]
        wire.responses=try pubs()+[response(challenge),response(r,status:201),response(status)]+pubs()
        return try await AxisRemoteCredentialRenewal(locator:l,vault:vault,keyStore:keys,transport:wire,foreground:{true},
           clock:{self.time},uptime:{1},nonce:{client}).renew(confirmed:true)
    }
}
@MainActor private func testMaintenanceChannel(root:URL)async throws{
    func fixture(_ leaf:String,full:Bool=true,initialOnly:Bool=false)throws->Fixture{
        try Fixture(root:root.appendingPathComponent(leaf,isDirectory:true),full:full,initialOnly:initialOnly)
    }
    func ask(_ start:(@escaping AxisV2EnrollmentChannelSession.Completion)->Void)async throws->[String:Any]{
        let response=try await withCheckedThrowingContinuation{(c:CheckedContinuation<[String:Any]?,Error>) in
            start{c.resume(with:$0.mapError{$0 as Error})}
        }
        guard let response else{throw TestError.failed};return response
    }
    func denyChannel(_ expected:AxisV2ChannelFailure,_ action:()async throws->Void)async throws{
        do{try await action()}catch let e as AxisV2ChannelFailure{try check(e==expected,"channel \(expected) != \(e)");return};throw TestError.failed
    }
    func handle(_ m:[String:Any])throws->String{guard let h=m["handle"] as? String else{throw TestError.failed};return h}
    var foreground=true
    func session(_ f:Fixture,enabled:Bool=true)->AxisV2EnrollmentChannelSession{
        AxisV2EnrollmentChannelSession(factory:{_,_ in throw TestError.failed},canStart:{foreground},deviceFactory:{
            AxisV2DeviceDependencies(selection:f.store,clock:{f.time},verify:{_,_ in throw TestError.failed},
                 renew:{_,_ in throw TestError.failed},saveRenewed:{_ in throw TestError.failed},maintenance:enabled ? f.maintenance:nil)
        })
    }
    let f=try fixture("channel"),off=session(f,enabled:false)
    try await denyChannel(.storageProfileUnavailable){_ = try await ask{off.maintenanceList(completion:$0)}}
    try check(f.wireCount==0 && f.items.deletes==0,"disabled maintenance no I/O")
    let group="FAKETEAM01.org.axis.fixture"
    for flags:[Any?] in [[true,nil],[true,1],[true,false],[false,true]]{
        try await denyChannel(.storageProfileUnavailable){_ = try AxisV2EnrollmentBuildConfiguration.maintenanceGroup(
            productFlag:flags[0],maintenanceFlag:flags[1],group:group,bundleID:"org.axis.fixture")}
    }
    try check(try AxisV2EnrollmentBuildConfiguration.maintenanceGroup(productFlag:true,maintenanceFlag:true,group:group,bundleID:"org.axis.fixture")==group,"exact double flag")
    let c=session(f)
    let list=try await ask{c.maintenanceList(completion:$0)},h=try handle(list)
    try check(Set(list.keys)==["handle","scope","actorId","currentGeneration","storedCount","freeSlots","obsolete","status"] &&
          list["status"] as? String=="listed" && list["currentGeneration"] as? Int64==8 &&
          list["storedCount"] as? Int==8 && list["freeSlots"] as? Int==0,"exact safe inventory map")
    guard let rows=list["obsolete"] as? [[String:Any]] else{throw TestError.failed}
    try check(rows.count==6 && rows.allSatisfy{Set($0.keys)==["generation","credentialIssuedAt"]} &&
              rows.compactMap{$0["generation"] as? Int64}==[2,3,4,5,6,7],"known obsolete only, no slot/ref/data")
    try await denyChannel(.busy){_ = try c.prepareReconnect()}
    try await denyChannel(.invalidInput){_ = try AxisV2EnrollmentChannelSchema.maintenancePlan(["handle":h,"generation":true])}
    try await denyChannel(.invalidInput){_ = try AxisV2EnrollmentChannelSchema.maintenancePlan(["handle":h,"generation":2,"slot":1])}
    try await denyChannel(.cleanupDenied){_ = try await ask{c.maintenancePlan(AxisV2EnrollmentChannelSchema.MaintenancePlan(handle:h,generation:8),completion:$0)}}
    let p=try await ask{c.maintenancePlan(AxisV2EnrollmentChannelSchema.MaintenancePlan(handle:h,generation:2),completion:$0)}
    try check(Set(p.keys)==["handle","scope","actorId","currentGeneration","targetGeneration","targetIssuedAt","freeSlotsAfter","status"] &&
              p["targetGeneration"] as? Int64==2 && p["targetIssuedAt"] as? Int64==at &&
              p["freeSlotsAfter"] as? Int==1 && p["status"] as? String=="cleanup_ready" && f.items.deletes==0,"read-only exact plan")
    let count=f.wireCount
    try await denyChannel(.consentDenied){_ = try await ask{c.maintenanceConfirm(AxisV2EnrollmentChannelSchema.MaintenanceConfirm(handle:h,confirmed:false),completion:$0)}}
    try check(f.wireCount==count && f.items.deletes==0,"decline no network/delete")
    try await denyChannel(.staleHandle){_ = try await ask{c.maintenanceConfirm(AxisV2EnrollmentChannelSchema.MaintenanceConfirm(handle:h,confirmed:true),completion:$0)}}
    let l2=try await ask{c.maintenanceList(completion:$0)},h2=try handle(l2)
    _=try await ask{c.maintenancePlan(AxisV2EnrollmentChannelSchema.MaintenancePlan(handle:h2,generation:2),completion:$0)}
    let outcome=try await ask{c.maintenanceConfirm(AxisV2EnrollmentChannelSchema.MaintenanceConfirm(handle:h2,confirmed:true),completion:$0)}
    try check(Set(outcome.keys)==["handle","scope","actorId","currentGeneration","targetGeneration","result","freeSlots","status"] &&
              outcome["result"] as? String=="deleted" && outcome["freeSlots"] as? Int==1 && outcome["status"] as? String=="cleanup_verified" &&
              f.items.deletes==1,"one explicit cleanup with safe final metadata")
    try await denyChannel(.staleHandle){_ = try await ask{c.maintenanceConfirm(AxisV2EnrollmentChannelSchema.MaintenanceConfirm(handle:h2,confirmed:true),completion:$0)}}
    try check(f.items.deletes==1,"terminal handle cannot repeat")
    let stale=try fixture("channel-stale-inventory"),staleChannel=session(stale)
    let staleList=try await ask{staleChannel.maintenanceList(completion:$0)},staleHandle=try handle(staleList)
    // A separate synthetic actor-slot change after listing must not silently
    // change how much capacity the confirmation says will be recovered.
    stale.items.rows.removeValue(forKey:stale.account(6))
    try await denyChannel(.cleanupDenied){_ = try await ask{staleChannel.maintenancePlan(AxisV2EnrollmentChannelSchema.MaintenancePlan(handle:staleHandle,generation:2),completion:$0)}}
    try check(stale.items.deletes==0,"changed inventory count denies stale plan")
    print("PASS: guarded native maintenance list/plan/consent maps, exact known generation selection, one terminal delete")
    let initial=try fixture("channel-initial",full:false,initialOnly:true),ic=session(initial)
    let im=try await ask{ic.maintenanceList(completion:$0)},ih=try handle(im)
    try check(im["currentGeneration"] is NSNull && (im["obsolete"] as? [[String:Any]])?.isEmpty==true && im["freeSlots"] as? Int==7,
              "unknown local generation stays unknown and no deletion targets")
    try ic.close(ih)
    let race=try fixture("channel-race"),rc=session(race)
    let rm=try await ask{rc.maintenanceList(completion:$0)},rh=try handle(rm)
    _=try await ask{rc.maintenancePlan(AxisV2EnrollmentChannelSchema.MaintenancePlan(handle:rh,generation:2),completion:$0)}
    let raceCount=race.wireCount
    let cancelled=await withCheckedContinuation{(cont:CheckedContinuation<Result<[String:Any]?,AxisV2ChannelFailure>,Never>) in
        rc.maintenanceConfirm(AxisV2EnrollmentChannelSchema.MaintenanceConfirm(handle:rh,confirmed:true)){cont.resume(returning:$0)}
        foreground=false;rc.cancelActive()
    }
    if case .failure(.deleteUnknown)=cancelled{}else{throw TestError.failed}
    foreground=true
    try check(race.wireCount==raceCount && race.items.deletes==0,"cancel before task starts no dispatch; conservative unknown")
    let new=try await ask{rc.maintenanceList(completion:$0)},newHandle=try handle(new)
    try check(newHandle != rh,"fresh handle after cancellation")
    try rc.close(newHandle)
    // Cancel after the exact local delete, while the independent post-status
    // GET is pending. Must report unknown, never completed or replayed.
    let late=try fixture("channel-late-cancel"),lc=session(late)
    let lm=try await ask{lc.maintenanceList(completion:$0)},lh=try handle(lm)
    _=try await ask{lc.maintenancePlan(AxisV2EnrollmentChannelSchema.MaintenancePlan(handle:lh,generation:2),completion:$0)}
    let entered=AsyncStream<Void>.makeStream(),gate=AsyncStream<Void>.makeStream()
    late.pauseAtWire=late.wireCount+2;late.entered=entered.continuation;late.gate=gate.stream
    let pending=Task{@MainActor in await withCheckedContinuation{(cont:CheckedContinuation<Result<[String:Any]?,AxisV2ChannelFailure>,Never>) in
        lc.maintenanceConfirm(AxisV2EnrollmentChannelSchema.MaintenanceConfirm(handle:lh,confirmed:true)){cont.resume(returning:$0)}
    }}
    var iterator=entered.stream.makeAsyncIterator();_ = await iterator.next()
    try check(late.items.deletes==1,"post-delete status in flight")
    foreground=false;lc.cancelActive()
    gate.continuation.yield(());gate.continuation.finish()
    let cancelledLate=await pending.value
    if case .failure(.deleteUnknown)=cancelledLate{}else{throw TestError.failed}
    foreground=true
    try await denyChannel(.staleHandle){_ = try await ask{lc.maintenanceConfirm(AxisV2EnrollmentChannelSchema.MaintenanceConfirm(handle:lh,confirmed:true),completion:$0)}}
    try check(late.items.deletes==1 && late.items.rows.count==7,"no completion/replay after post-delete cancellation")
    print("PASS: unknown-generation inventory safe, background before/after exact delete detaches handle without replay")
    let recovery=try fixture("channel-recover",full:false),prior=try recovery.selectedCurrent(),recoverChannel=session(recovery)
    try recovery.seed(slot:2,gen:3,n:3);recovery.hostGeneration=3;recovery.hostToken=token(3)
    let preview=try await ask{recoverChannel.recoveryPreview(completion:$0)},ph=try handle(preview)
    try check(Set(preview.keys)==["handle","scope","actorId","name","actorCreatedAt","credentialIssuedAt","expiresAt","generation","status"] &&
              preview["generation"] as? Int64==3 && preview["actorId"] as? String==actor && preview["status"] as? String=="recovery_ready" &&
              (try recovery.store.load())==prior,"read-only exact recovery preview")
    try await denyChannel(.consentDenied){_ = try await ask{recoverChannel.recoveryConfirm(AxisV2EnrollmentChannelSchema.MaintenanceConfirm(handle:ph,confirmed:false),completion:$0)}}
    try check(try recovery.store.load()==prior,"declined recovery leaves pointer unchanged")
    let preview2=try await ask{recoverChannel.recoveryPreview(completion:$0)},ph2=try handle(preview2)
    let recovered=try await ask{recoverChannel.recoveryConfirm(AxisV2EnrollmentChannelSchema.MaintenanceConfirm(handle:ph2,confirmed:true),completion:$0)}
    try check(Set(recovered.keys)==["handle","scope","actorId","name","actorCreatedAt","credentialIssuedAt","expiresAt","generation","status","saved"] &&
              recovered["saved"] as? Bool==true && recovered["status"] as? String=="recovered" && recovered["actorId"] as? String==actor &&
              (try recovery.store.load())?.locator.generation==3 && recovery.items.deletes==0,"separately verified same actor recovery")
    try await denyChannel(.staleHandle){_ = try await ask{recoverChannel.recoveryConfirm(AxisV2EnrollmentChannelSchema.MaintenanceConfirm(handle:ph2,confirmed:true),completion:$0)}}
    print("PASS: recovery preview/confirm exact maps, decline/terminal replay reject; no credential deletion")
}

@main private struct Tests{
    @MainActor static func main()async throws{
        let root=URL(fileURLWithPath:NSTemporaryDirectory(),isDirectory:true).appendingPathComponent("axis-maintenance-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer{try? FileManager.default.removeItem(at:root)}
        func fixture(_ leaf:String,full:Bool=true,initialOnly:Bool=false)throws->Fixture{
            try Fixture(root:root.appendingPathComponent(leaf,isDirectory:true),full:full,initialOnly:initialOnly)
        }
        let f=try fixture("full"),current=try f.selectedCurrent(),old=try f.selected(slot:1,gen:2)
        try await denied{_ = try f.vault.checkRenewalSelection(current.locator)}
        try await deny(.cleanupDenied){_ = try await f.maintenance.prepareCleanup(targetGeneration:0)}
        try await deny(.cleanupDenied){_ = try await f.maintenance.prepareCleanup(targetGeneration:8)}
        let plan=try await f.maintenance.prepareCleanup(targetGeneration:2)
        try check(plan.generation==2 && plan.slot==1 && plan.remainingStored==7 && f.items.deletes==0,"exact old generation plan")
        let count=f.wireCount
        try await deny(.consentDenied){_ = try await f.maintenance.cleanup(plan,confirmed:false)}
        try check(count==f.wireCount && f.items.deletes==0,"decline has no new host/read/delete")
        let before=f.items.rows.mapValues{$0[kSecValueData as String] as? Data}
        let result=try await f.maintenance.cleanup(plan,confirmed:true)
        try check(result == .deleted(freeSlots:1) && f.items.deletes==1 && !f.items.bad,"exact ref delete and free one slot")
        try check(f.wires.suffix(2).allSatisfy{$0.calls.filter{$0.2 != nil}.count==1 && $0.calls.allSatisfy{$0.0=="GET"}},"fresh host verify before/after")
        for i in [0,2,3,4,5,6,7]{try check(f.items.rows[f.account(i)]?[kSecValueData as String] as? Data==before[f.account(i)]!,"unrelated slot unchanged")}
        try check(try f.vault.loadSelected(current.locator).generation==8,"current remains live")
        _=try f.vault.checkRenewalSelection(current.locator)
        let renewed=try await f.renewal(current,n:9,newGeneration:9)
        let loc=try f.vault.saveRenewed(renewed,consent:AxisV2RenewalStorageConsent(receipt:renewed,confirmed:true))
        let switched=try AxisV2SelectedLocator(locator:loc,name:name)
        try f.store.publish(switched,expected:current)
        try check(loc.slot==old.locator.slot && loc.generation==9 && f.items.adds==1 && f.items.rows.count==8,"freed slot reused with new attested generation")
        try await denied{_ = try f.vault.loadSelected(old.locator)}
        try check(f.keys.creates==0,"no keys generated")
        print("PASS: full vault exact obsolete delete, host before/after status, one free slot and actual next generation reuse")
        let mismatch=try fixture("mismatch"),p=try await mismatch.maintenance.prepareCleanup(targetGeneration:2)
        mismatch.statusOverride=7
        try await deny(.cleanupDenied){_ = try await mismatch.maintenance.cleanup(p,confirmed:true)}
        try check(mismatch.items.deletes==0,"host mismatch no delete")
        mismatch.statusOverride=nil
        mismatch.items.rows[mismatch.account(1)]?[kSecValuePersistentRef as String]=Data("new-ref".utf8)
        try await deny(.cleanupDenied){_ = try await mismatch.maintenance.cleanup(p,confirmed:true)}
        try check(mismatch.items.deletes==0,"persistent ref race no delete")
        let foreign=try fixture("foreign"),moved=try AxisPinnedRemoteScope(endpoint:"https://192.168.2.9:8789",tlsFingerprint:String(repeating:"a",count:64),
             runtimeId:foreign.scope.runtimeId,journalId:foreign.scope.journalId)
        try foreign.seed(slot:1,gen:2,n:2,scope:moved)
        try await deny(.cleanupDenied){_ = try await foreign.maintenance.prepareCleanup(targetGeneration:2)}
        try check(foreign.items.deletes==0,"foreign endpoint not deleted")
        let missing=try fixture("missing"),missingPlan=try await missing.maintenance.prepareCleanup(targetGeneration:2)
        missing.keys.key=nil
        try await denied{_ = try await missing.maintenance.cleanup(missingPlan,confirmed:true)}
        try check(missing.items.deletes==0,"missing installation key no delete")
        let numeric=try fixture("numeric")
        try numeric.seed(slot:1,gen:2,n:2,numeric:true)
        numeric.items.syncFound=true
        try await denied{_ = try await numeric.maintenance.prepareCleanup(targetGeneration:2)}
        try check(numeric.items.deletes==0,"numeric sync proof must show no synced item")
        numeric.items.syncFound=false
        let numericPlan=try await numeric.maintenance.prepareCleanup(targetGeneration:2)
        try check(try await numeric.maintenance.cleanup(numericPlan,confirmed:true) == .deleted(freeSlots:1),"valid numeric-zero compatibility exact delete")
        print("PASS: mismatched status/ref/key/scope, synced numeric metadata denied; exact valid compatibility delete")
        let unknown=try fixture("unknown"),up=try await unknown.maintenance.prepareCleanup(targetGeneration:2)
        unknown.items.nextDelete=errSecNotAvailable;unknown.items.deleteEffect=false
        try await deny(.deleteUnknown){_ = try await unknown.maintenance.cleanup(up,confirmed:true)}
        try await deny(.deleteUnknown){_ = try await unknown.maintenance.cleanup(up,confirmed:true)}
        try check(unknown.items.deletes==1 && unknown.items.rows.count==8,"unknown no-write never retry same plan")
        let notFound=try fixture("notfound"),np=try await notFound.maintenance.prepareCleanup(targetGeneration:2)
        notFound.items.nextDelete=errSecItemNotFound
        try check(try await notFound.maintenance.cleanup(np,confirmed:true) == .alreadyAbsent(freeSlots:1),"notfound reported only after exact absent+current checks")
        let falseSuccess=try fixture("falsesuccess"),fsp=try await falseSuccess.maintenance.prepareCleanup(targetGeneration:2)
        falseSuccess.items.deleteEffect=false
        try await deny(.deleteUnknown){_ = try await falseSuccess.maintenance.cleanup(fsp,confirmed:true)}
        try check(falseSuccess.items.deletes==1,"post-read still present unknown")
        let post=try fixture("post"),pp=try await post.maintenance.prepareCleanup(targetGeneration:2)
        post.failAtWire=post.wireCount+2
        try await deny(.deleteUnknown){_ = try await post.maintenance.cleanup(pp,confirmed:true)}
        try check(post.items.deletes==1,"post-host verification failure no completion or repeat")
        let changed=try fixture("changed"),cp=try await changed.maintenance.prepareCleanup(targetGeneration:2)
        changed.items.onDelete={changed.items.rows[changed.account(7)]?[kSecValuePersistentRef as String]=Data("changed-current".utf8)}
        try await deny(.deleteUnknown){_ = try await changed.maintenance.cleanup(cp,confirmed:true)}
        try check(changed.items.deletes==1,"post-current exact ref change unknown")
        let locked=try fixture("locked"),lp=try await locked.maintenance.prepareCleanup(targetGeneration:2)
        let lockDir=locked.root.appendingPathComponent("writer",isDirectory:true)
        try FileManager.default.createDirectory(at:lockDir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        let lock=open(lockDir.path,O_RDONLY|O_DIRECTORY|O_CLOEXEC)
        try check(lock>=0 && flock(lock,LOCK_EX|LOCK_NB)==0,"fixture OS writer lock")
        try await deny(.conflict){_ = try await locked.maintenance.cleanup(lp,confirmed:true)}
        _=flock(lock,LOCK_UN);_=close(lock)
        try check(locked.items.deletes==0,"competing compliant writer denied")
        print("PASS: unknown/delete-no-write no retry, not-found exact absent, false success, post-status/ref change and writer lock")
        let stale=try fixture("stale",full:false),prior=try stale.selectedCurrent()
        try stale.seed(slot:2,gen:3,n:3);stale.hostGeneration=3;stale.hostToken=token(3)
        let rp=try await stale.maintenance.prepareRecovery()
        try check(rp.candidate.locator.generation==3 && (try stale.store.load())==prior,"stale pointer proposed, not silently selected")
        try await deny(.consentDenied){_ = try await stale.maintenance.recover(rp,confirmed:false)}
        let recovered=try await stale.maintenance.recover(rp,confirmed:true)
        try check(recovered.locator.generation==3 && (try stale.store.load())==recovered && stale.items.deletes==0,"exact current generation published, no credential deletion")
        let staged=try fixture("staged",full:false),stagePrior=try staged.selectedCurrent()
        try staged.seed(slot:2,gen:3,n:3);staged.hostGeneration=3;staged.hostToken=token(3)
        let stageCandidate=try staged.selected(slot:2,gen:3)
        let stageURL=staged.root.appendingPathComponent("selection/selected.pending")
        try stageCandidate.encode().write(to:stageURL);try check(chmod(stageURL.path,0o600)==0,"fixture stage file mode")
        try await denied{_ = try staged.store.load()}
        let stagePlan=try await staged.maintenance.prepareRecovery()
        try check(stagePlan.candidate==stageCandidate,"exact stage candidate")
        let stageResult=try await staged.maintenance.recover(stagePlan,confirmed:true)
        try check(stageResult==stageCandidate && stageResult.isSuccessor(of:stagePrior) && (try staged.store.load())==stageCandidate,"staged selector verified and published")
        print("PASS: stale and staged pointer recovery requires explicit consent and fresh authenticated same-actor generation")
        let initial=try fixture("initial",full:false,initialOnly:true),initialSelected=try initial.selectedCurrent()
        let initialMarker=initial.root.appendingPathComponent("selection/enrollment.pending")
        try initial.initialIntent().encode().write(to:initialMarker);try check(chmod(initialMarker.path,0o600)==0,"initial marker fixture")
        let ip=try await initial.maintenance.prepareRecovery()
        try check(ip.candidate.locator.generation==nil,"initial unknown generation not invented")
        let ir=try await initial.maintenance.recover(ip,confirmed:true)
        try check(ir==initialSelected && (try initial.store.load())==initialSelected && !FileManager.default.fileExists(atPath:initialMarker.path),
                  "exact committed initial pointer verified, clears own marker")
        let only=try fixture("only",full:false,initialOnly:true)
        let onlyDir=only.root.appendingPathComponent("selection"),onlyMarker=onlyDir.appendingPathComponent("enrollment.pending")
        try only.initialIntent().encode().write(to:onlyMarker);try check(chmod(onlyMarker.path,0o600)==0,"marker mode")
        try FileManager.default.removeItem(at:onlyDir.appendingPathComponent("selected.v1"))
        try await denied{_ = try await only.maintenance.prepareRecovery()}
        try check(only.wireCount==0 && FileManager.default.fileExists(atPath:onlyMarker.path),"marker-only no actor guess/network")
        print("PASS: exact committed initial pointer can recover without inferred generation; marker-only remains blocked")
        try await testMaintenanceChannel(root:root)
    }
}
