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
    func request(method:String,path:String,body:Data?,bearer:String?,timeout:TimeInterval)async throws->AxisPinnedRemoteResponse{
        calls.append((method,path,bearer))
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
    }
}
