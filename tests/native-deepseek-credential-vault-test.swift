// All item storage and network I/O are fakes. No Keychain API/provider call,
// hardware, credentials or signed entitlement access.
import Foundation
import CryptoKit
import Security
import CoreFoundation
import LocalAuthentication
private enum Failure:Error{case failed}
private func check(_ value:Bool)throws{if !value{throw Failure.failed}}
private func deny(_ expected:AxisDeepSeekVaultFailure,_ fn:()throws->Void)throws{
    do{try fn()}catch let e as AxisDeepSeekVaultFailure{try check(e==expected);return}
    throw Failure.failed
}
private let at:Int64=1_800_000_000_000,runtime=String(repeating:"a",count:64),journal=String(repeating:"b",count:64)
private let group="FAKETEAM01.org.axis.vault.fixture",bundle="org.axis.vault.fixture"
private let fakeKey="synthetic-vault-key-not-provider"
private func attempt(id:String=UUID().uuidString.lowercased(),account:String="account-00000000-0000-4000-8000-000000000001",
                     epoch:Int64=1,owner:String="admin-a",runtimeId:String=runtime,journalId:String=journal,expires:Int64=at+600000)throws->AxisDeepSeekProvisioningAttempt{
    try AxisDeepSeekProvisioningAttempt(attemptId:id,accountRef:account,ownerId:owner,runtimeId:runtimeId,journalId:journalId,
      credentialEpoch:epoch,attemptExpiresAt:at+300000,authorizationExpiresAt:expires)
}
private final class Policy:@unchecked Sendable{
    var pending:[String:AxisDeepSeekProvisioningAttempt]=[:],current:[String:AxisDeepSeekNativeCredentialMetadata]=[:]
    var now=at
    func pendingAllowed(_ m:AxisDeepSeekNativeCredentialMetadata)->Bool{pending[m.attempt.attemptId]==m.attempt}
    func active(_ b:AxisDeepSeekBalanceBinding)->AxisDeepSeekNativeCredentialMetadata?{
        guard let m=current[b.credentialRef],(try? m.binding)==b else{return nil};return m
    }
}
private final class FakeItems:AxisDeepSeekVaultItems,@unchecked Sendable{
    var rows:[String:[String:Any]]=[:],reads=0,adds=0,bad=false
    var nextAdd:OSStatus?,persistUnknown=false,wrongMetadata=false,duplicate=false,numericFalse=false,missingSync=false
    var onAdd:(()->Void)?,onRead:((Int)->Void)?
    func common(_ q:[String:Any])->String?{
        guard q[kSecClass as String] as? String==kSecClassGenericPassword as String,
              q[kSecAttrService as String] as? String==AxisDeepSeekCredentialVault.service,
              q[kSecAttrAccessGroup as String] as? String==group,
              q[kSecUseDataProtectionKeychain as String] as? Bool==true,
              (q[kSecUseAuthenticationContext as String] as? LAContext)?.interactionNotAllowed==true,
              let tag=q[kSecAttrAccount as String] as? String,tag.count==64 else{bad=true;return nil}
        return tag
    }
    func copy(_ q:[String:Any])->(OSStatus,Any?){
        reads+=1;onRead?(reads)
        guard let tag=common(q),q[kSecReturnAttributes as String] as? Bool==true else{return(errSecParam,nil)}
        guard var row=rows[tag] else{return(errSecItemNotFound,nil)}
        if missingSync{row.removeValue(forKey:kSecAttrSynchronizable as String)}
        if wrongMetadata{row[kSecAttrAccessible as String]=kSecAttrAccessibleAfterFirstUnlock}
        if numericFalse{row[kSecAttrSynchronizable as String]=NSNumber(value:Int64(0))}
        if q[kSecMatchLimit as String] as? String==kSecMatchLimitAll as String{
            guard q[kSecAttrSynchronizable as String] as? String==kSecAttrSynchronizableAny as String,
                  q[kSecReturnData as String]==nil,q[kSecReturnPersistentRef as String]==nil else{bad=true;return(errSecParam,nil)}
            row.removeValue(forKey:kSecValueData as String);row.removeValue(forKey:kSecValuePersistentRef as String)
            return(errSecSuccess,duplicate ? [row,row]:[row])
        }
        guard q[kSecMatchLimit as String] as? String==kSecMatchLimitOne as String,
              q[kSecAttrSynchronizable as String] as? Bool==false,q[kSecReturnData as String] as? Bool==true,
              q[kSecReturnPersistentRef as String] as? Bool==true else{bad=true;return(errSecParam,nil)}
        return(errSecSuccess,row)
    }
    func add(_ q:[String:Any])->OSStatus{
        adds+=1
        guard let tag=common(q),q[kSecAttrAccessible as String] as? String==kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String,
              q[kSecAttrSynchronizable as String] as? Bool==false,
              let data=q[kSecValueData as String] as? Data,!data.isEmpty else{return errSecParam}
        if rows[tag] != nil{return errSecDuplicateItem}
        if let nextAdd,!persistUnknown{return nextAdd}
        var row=q;row[kSecAttrSynchronizable as String]=kCFBooleanFalse
        row[kSecValuePersistentRef as String]=Data(UUID().uuidString.utf8)
        rows[tag]=row;onAdd?();return nextAdd ?? errSecSuccess
    }
}
private func make(_ p:Policy=Policy(),_ items:FakeItems=FakeItems())throws->(AxisDeepSeekCredentialVault,Policy,FakeItems){
    let profile=try AxisDeepSeekVaultProfile(trustedAppPrivateGroup:group,bundleIdentifier:bundle)
    let vault=try AxisDeepSeekCredentialVault(profile:profile,runtimeId:runtime,journalId:journal,items:items,
        pendingPolicy:{p.pendingAllowed($0)},currentPolicy:{p.active($0)},clock:{p.now})
    return(vault,p,items)
}
private func prepared(_ v:AxisDeepSeekCredentialVault,_ p:Policy,_ a:AxisDeepSeekProvisioningAttempt)throws->AxisDeepSeekNativeCredentialMetadata{
    p.pending[a.attemptId]=a;return try v.prepare(a)
}
private func store(_ v:AxisDeepSeekCredentialVault,_ p:Policy,_ a:AxisDeepSeekProvisioningAttempt,key:String=fakeKey)throws->AxisDeepSeekNativeCredentialMetadata{
    let m=try prepared(v,p,a),c=try v.confirm(m,manuallyEnteredKey:key,confirmed:true)
    let saved=try v.provision(m,manuallyEnteredKey:key,consent:c)
    try check(try v.verifyNativeBinding(saved)==saved)
    p.pending.removeValue(forKey:a.attemptId);p.current[m.credentialRef]=m
    return saved
}
private final class Wire:AxisDeepSeekBalanceRequesting,@unchecked Sendable{
    var requests:[URLRequest]=[]
    var pause:AsyncStream<Void>?,entered:AsyncStream<Void>.Continuation?
    func request(_ request:URLRequest,timeout:TimeInterval)async throws->AxisDeepSeekBalanceHTTPResponse{
        requests.append(request);entered?.yield(())
        if let pause{for await _ in pause{break}}
        return AxisDeepSeekBalanceHTTPResponse(status:200,body:Data(#"{"is_available":true,"balance_infos":[]}"#.utf8))
    }
}
@main private struct Test{
    static func main()async throws{
        try deny(.profileUnavailable){_ = try AxisDeepSeekVaultProfile(trustedAppPrivateGroup:nil,bundleIdentifier:bundle)}
        try deny(.profileUnavailable){_ = try AxisDeepSeekVaultProfile(trustedAppPrivateGroup:"FAKETEAM01.org.other",bundleIdentifier:bundle)}
        try deny(.profileUnavailable){_ = try AxisDeepSeekCredentialVault(trustedAppPrivateGroup:nil,bundleIdentifier:bundle,
            runtimeId:runtime,journalId:journal,pendingPolicy:{_ in false},currentPolicy:{_ in nil})}
        let(v,p,items)=try make(),a=try attempt()
        try check(items.reads==0&&items.adds==0)
        try deny(.attemptDenied){_ = try v.prepare(a)}
        let m=try prepared(v,p,a)
        try check(items.reads==0&&items.adds==0)
        try deny(.consentDenied){_ = try v.confirm(m,manuallyEnteredKey:fakeKey,confirmed:false)}
        try deny(.invalidKey){_ = try v.confirm(m,manuallyEnteredKey:"fake\r\n",confirmed:true)}
        let oldConsent=try v.confirm(m,manuallyEnteredKey:"oldSynthetic",confirmed:true)
        try deny(.consentDenied){_ = try v.confirm(m,manuallyEnteredKey:fakeKey,confirmed:false)}
        try deny(.consentDenied){_ = try v.provision(m,manuallyEnteredKey:"oldSynthetic",consent:oldConsent)}
        let superseded=try v.confirm(m,manuallyEnteredKey:"oldSynthetic",confirmed:true)
        let c=try v.confirm(m,manuallyEnteredKey:fakeKey,confirmed:true)
        try deny(.consentDenied){_ = try v.provision(m,manuallyEnteredKey:"oldSynthetic",consent:superseded)}
        try deny(.consentDenied){_ = try v.provision(m,manuallyEnteredKey:"other",consent:c)}
        try check(items.adds==0&&items.reads==0)
        let saved=try v.provision(m,manuallyEnteredKey:fakeKey,consent:c)
        try check(saved==m&&items.adds==1&&items.reads==4 && !items.bad)
        let evidence=try v.verifyNativeBinding(m).registryEvidence
        try check(Set(evidence.keys)==["attemptId","accountRef","ownerId","provider","runtimeId","journalId","credentialEpoch","credentialRef","expiresAt"])
        try check(!(String(data:try JSONSerialization.data(withJSONObject:evidence),encoding:.utf8) ?? "").contains(fakeKey))
        try deny(.consentDenied){_ = try v.provision(m,manuallyEnteredKey:fakeKey,consent:c)}
        let b=try m.binding,before=items.reads
        try deny(.authorizationDenied){_ = try v.resolveExplicitlyGrantedBalanceKey(b)}
        try check(items.reads==before)
        p.pending.removeValue(forKey:a.attemptId);p.current[m.credentialRef]=m
        try check(try v.resolveExplicitlyGrantedBalanceKey(b)==fakeKey)
        try deny(.attemptDenied){_ = try v.verifyNativeBinding(m)}
        print("PASS: no default profile or storage access, exact manual key consent, add/readback metadata only")

        let (v2,p2,items2)=try make(),a2=try attempt()
        let cancelled=try prepared(v2,p2,a2),cancelConsent=try v2.confirm(cancelled,manuallyEnteredKey:fakeKey,confirmed:true)
        v2.cancel(cancelled)
        try deny(.consentDenied){_ = try v2.provision(cancelled,manuallyEnteredKey:fakeKey,consent:cancelConsent)}
        try check(items2.adds==0&&items2.reads==0)
        let wrong=try attempt(runtimeId:String(repeating:"f",count:64));p2.pending[wrong.attemptId]=wrong
        try deny(.invalidBinding){_ = try v2.prepare(wrong)}
        let wrong2=try attempt(),pending=try prepared(v2,p2,wrong2),consent2=try v2.confirm(pending,manuallyEnteredKey:fakeKey,confirmed:true)
        p2.pending.removeValue(forKey:wrong2.attemptId)
        try deny(.attemptDenied){_ = try v2.provision(pending,manuallyEnteredKey:fakeKey,consent:consent2)}
        p2.pending[wrong2.attemptId]=wrong2
        try deny(.consentDenied){_ = try v2.provision(pending,manuallyEnteredKey:fakeKey,consent:consent2)}
        try check(items2.adds==0)
        let a3=try attempt(),m3=try prepared(v2,p2,a3),c3=try v2.confirm(m3,manuallyEnteredKey:fakeKey,confirmed:true)
        items2.nextAdd=errSecNotAvailable;items2.persistUnknown=true
        try deny(.addUnconfirmed){_ = try v2.provision(m3,manuallyEnteredKey:fakeKey,consent:c3)}
        try check(items2.adds==1&&items2.rows.count==1)
        try deny(.consentDenied){_ = try v2.provision(m3,manuallyEnteredKey:fakeKey,consent:c3)}
        try deny(.attemptDenied){_ = try v2.verifyNativeBinding(m3)}
        // Even after process recreation, same host attempt maps to one
        // atomic private slot. A previously committed but unknown add cannot
        // create another key item by generating a different opaque ref.
        let (restartAfterUnknown,_,_)=try make(p2,items2)
        items2.nextAdd=nil
        let restarted=try restartAfterUnknown.prepare(a3)
        let restartedConsent=try restartAfterUnknown.confirm(restarted,manuallyEnteredKey:"otherSynthetic",confirmed:true)
        try deny(.addUnconfirmed){_ = try restartAfterUnknown.provision(restarted,manuallyEnteredKey:"otherSynthetic",consent:restartedConsent)}
        try check(items2.rows.count==1)
        try deny(.attemptDenied){_ = try restartAfterUnknown.verifyNativeBinding(restarted)}
        let a4=try attempt(),m4=try prepared(v2,p2,a4),c4=try v2.confirm(m4,manuallyEnteredKey:fakeKey,confirmed:true)
        items2.nextAdd=nil;items2.onAdd={p2.pending.removeValue(forKey:a4.attemptId)}
        try deny(.readbackUnconfirmed){_ = try v2.provision(m4,manuallyEnteredKey:fakeKey,consent:c4)}
        try deny(.attemptDenied){_ = try v2.verifyNativeBinding(m4)}
        try check(items2.adds==3&&items2.rows.count==2)
        print("PASS: cancellation, wrong attempt, uncertain add and late revoke quarantine without retry/delete")

        let (v3,p3,items3)=try make()
        let one=try store(v3,p3,attempt()),two=try store(v3,p3,attempt(account:"account-00000000-0000-4000-8000-000000000002"),key:"otherSynthetic")
        try check(one.credentialRef != two.credentialRef)
        try check(try v3.resolveExplicitlyGrantedBalanceKey(two.binding)=="otherSynthetic")
        let forged=try AxisDeepSeekBalanceBinding(accountRef:one.attempt.accountRef,runtimeId:runtime,credentialRef:two.credentialRef,
            credentialEpoch:1,expiresAt:at+600000)
        let before3=items3.reads
        try deny(.authorizationDenied){_ = try v3.resolveExplicitlyGrantedBalanceKey(forged)}
        try check(items3.reads==before3)
        // Exact non-sync/device-only metadata must be present on both queries.
        items3.numericFalse=true;try check(try v3.resolveExplicitlyGrantedBalanceKey(one.binding)==fakeKey)
        items3.numericFalse=false;items3.missingSync=true
        try deny(.storageUnavailable){_ = try v3.resolveExplicitlyGrantedBalanceKey(one.binding)}
        items3.missingSync=false;items3.duplicate=true
        try deny(.storageUnavailable){_ = try v3.resolveExplicitlyGrantedBalanceKey(one.binding)}
        items3.duplicate=false;items3.wrongMetadata=true
        try deny(.storageUnavailable){_ = try v3.resolveExplicitlyGrantedBalanceKey(one.binding)}
        items3.wrongMetadata=false
        // Restart uses only the explicitly selected current native metadata;
        // no startup query or automatic account selection.
        let (reopened,_,_)=try make(p3,items3)
        try check(try reopened.resolveExplicitlyGrantedBalanceKey(one.binding)==fakeKey)
        try reopened.invalidate(one.binding)
        let beforeDenied=items3.reads
        try deny(.authorizationDenied){_ = try reopened.resolveExplicitlyGrantedBalanceKey(one.binding)}
        try check(items3.reads==beforeDenied)
        try check(try reopened.resolveExplicitlyGrantedBalanceKey(two.binding)=="otherSynthetic")
        print("PASS: multiple account refs, exact metadata/group/sync/profile, restart selection and local invalidation")

        let (v4,p4,items4)=try make(),selected=try store(v4,p4,attempt())
        items4.onRead={n in if n==items4.reads{p4.current.removeValue(forKey:selected.credentialRef)}}
        try deny(.authorizationDenied){_ = try v4.resolveExplicitlyGrantedBalanceKey(selected.binding)}
        items4.onRead=nil
        p4.current[selected.credentialRef]=selected
        let wire=Wire(),entered=AsyncStream<Void>.makeStream(),pause=AsyncStream<Void>.makeStream()
        wire.entered=entered.continuation;wire.pause=pause.stream
        let broker=AxisDeepSeekPrivateBalanceBroker(resolver:v4,authorize:{p4.active($0) != nil},transport:wire,clock:{p4.now})
        let sb=try selected.binding,pending4=Task{try await broker.read(sb)}
        var iterator=entered.stream.makeAsyncIterator();_ = await iterator.next()
        p4.current.removeValue(forKey:selected.credentialRef);try v4.invalidate(sb)
        pause.continuation.yield(());pause.continuation.finish()
        do{_ = try await pending4.value;throw Failure.failed}catch AxisDeepSeekBalanceFailure.authorizationDenied{}
        try check(wire.requests.count==1)
        let (v5,p5,items5)=try make(),exp=try store(v5,p5,attempt())
        p5.now=at+600000
        let before5=items5.reads
        try deny(.authorizationDenied){_ = try v5.resolveExplicitlyGrantedBalanceKey(exp.binding)}
        try check(items5.reads==before5)
        p5.now=at
        try deny(.expired){_ = try v5.resolveExplicitlyGrantedBalanceKey(exp.binding)}
        print("PASS: policy recheck after item read, expiry/rollback, broker late revoke denies returned balance")
    }
}
