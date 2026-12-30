// Do not instantiate the AppKit sheet, NSApplication, real Keychain or
// transport. Exercise lifecycle with fake worker and actual native vault
// wrapper backed only by an in-memory item API.
import Foundation
import Security
import CoreFoundation

private enum Failure:Error{case invalid}
private func check(_ value:Bool)throws{if !value{throw Failure.invalid}}
private func deny(_ expected:AxisDeepSeekEntryFailure,_ body:()throws->Void)throws{
    do{try body()}catch let e as AxisDeepSeekEntryFailure{try check(e==expected);return}
    throw Failure.invalid
}
private let at:Int64=1_800_000_000_000,runtime=String(repeating:"a",count:64),journal=String(repeating:"b",count:64),key="synthetic-fixture-entry-key"
private func attempt(account:String="account-00000000-0000-4000-8000-000000000001")throws->AxisDeepSeekProvisioningAttempt{
    try AxisDeepSeekProvisioningAttempt(attemptId:UUID().uuidString.lowercased(),accountRef:account,ownerId:"admin-fixture",
      runtimeId:runtime,journalId:journal,credentialEpoch:1,attemptExpiresAt:at+300000,authorizationExpiresAt:at+600000)
}
private final class Worker:AxisDeepSeekSecureEntryWorking,@unchecked Sendable{
    private let lock=NSLock()
    private var prepares=0,saves=0,cancels=0,metadata:AxisDeepSeekNativeCredentialMetadata?
    var wrongAttempt:AxisDeepSeekProvisioningAttempt?,error:AxisDeepSeekEntryFailure?,wrongReceipt=false
    var entered:AsyncStream<Void>.Continuation?,pause:DispatchSemaphore?
    func prepare(_ input:AxisDeepSeekProvisioningAttempt)throws->AxisDeepSeekNativeCredentialMetadata{
        lock.lock();defer{lock.unlock()};prepares+=1
        let m=try AxisDeepSeekNativeCredentialMetadata(attempt:wrongAttempt ?? input,credentialRef:"nativecred-"+UUID().uuidString.lowercased())
        metadata=m;return m
    }
    func saveConfirmed(_ input:AxisDeepSeekNativeCredentialMetadata,key:String)throws->AxisDeepSeekNativeCredentialMetadata{
        lock.lock();saves+=1;let expected=metadata,entered=self.entered,pause=self.pause,error=self.error,wrong=self.wrongReceipt;lock.unlock()
        guard input==expected,key=="synthetic-fixture-entry-key" else{throw AxisDeepSeekEntryFailure.invalidKey}
        entered?.yield(());pause?.wait()
        if let error{throw error}
        if wrong{return try AxisDeepSeekNativeCredentialMetadata(attempt:input.attempt,credentialRef:"nativecred-"+UUID().uuidString.lowercased())}
        return input
    }
    func cancel(_ input:AxisDeepSeekNativeCredentialMetadata){
        lock.lock();defer{lock.unlock()};if metadata==input{cancels+=1}
    }
    func counts()->(Int,Int,Int){lock.lock();defer{lock.unlock()};return(prepares,saves,cancels)}
}
@MainActor private final class Clock{var wall=at,up:TimeInterval=10}
@MainActor private final class Results{
    private(set)var values:[AxisDeepSeekEntryResult]=[]
    let stream=AsyncStream<AxisDeepSeekEntryResult>.makeStream()
    func add(_ result:AxisDeepSeekEntryResult){values.append(result);stream.continuation.yield(result)}
    func next()async->AxisDeepSeekEntryResult?{var iterator=stream.stream.makeAsyncIterator();return await iterator.next()}
}
@MainActor private func make(_ input:AxisDeepSeekProvisioningAttempt,_ worker:Worker=Worker(),_ inputClock:Clock?=nil)->(AxisDeepSeekSecureEntryCoordinator,Worker,Clock){
    let clock=inputClock ?? Clock()
    return (AxisDeepSeekSecureEntryCoordinator(attempt:input,vault:worker,clock:{clock.wall},uptime:{clock.up}),worker,clock)
}
private func waitCancel(_ worker:Worker)async throws{
    for _ in 0..<200{if worker.counts().2==1{return};try await Task.sleep(for:.milliseconds(2))}
    throw Failure.invalid
}

private final class Items:AxisDeepSeekVaultItems,@unchecked Sendable{
    var rows:[String:[String:Any]]=[:],adds=0,reads=0
    func copy(_ q:[String:Any])->(OSStatus,Any?){
        reads+=1
        guard let tag=q[kSecAttrAccount as String] as? String,var row=rows[tag] else{return(errSecItemNotFound,nil)}
        if q[kSecMatchLimit as String] as? String==kSecMatchLimitAll as String{
            row.removeValue(forKey:kSecValueData as String);row.removeValue(forKey:kSecValuePersistentRef as String)
            return(errSecSuccess,[row])
        }
        return(errSecSuccess,row)
    }
    func add(_ q:[String:Any])->OSStatus{
        adds+=1;guard let tag=q[kSecAttrAccount as String] as? String,rows[tag]==nil else{return errSecDuplicateItem}
        var row=q;row[kSecAttrSynchronizable as String]=kCFBooleanFalse;row[kSecValuePersistentRef as String]=Data(UUID().uuidString.utf8)
        rows[tag]=row;return errSecSuccess
    }
}
@main private struct Tests{
    @MainActor static func main()async throws{
        let a=try attempt(),(c,w,_)=make(a),r=Results()
        try check(w.counts()==(0,0,0))
        let p=try c.begin(completion:r.add)
        try check(w.counts()==(1,0,0)&&p.metadata.attempt==a)
        try deny(.stateDenied){_ = try c.begin(completion:r.add)}
        try check(!c.submit(handle:UUID(),manuallyEnteredKey:key,confirmed:true))
        try check(!c.cancel(handle:UUID())&&w.counts()==(1,0,0))
        try check(c.submit(handle:p.handle,manuallyEnteredKey:key,confirmed:true))
        try check(await r.next() == .verified(p.metadata))
        try check(r.values.count==1&&w.counts()==(1,1,0))
        try check(!c.submit(handle:p.handle,manuallyEnteredKey:key,confirmed:true) && !c.cancel(handle:p.handle))
        try check(!(String(data:try JSONSerialization.data(withJSONObject:p.metadata.registryEvidence),encoding:.utf8) ?? "").contains(key))
        print("PASS: explicit begin/confirm, exact handle, metadata only, no duplicate or automatic save")

        let (cancelled,cw,_)=make(a),cr=Results(),cp=try cancelled.begin(completion:cr.add)
        try check(cancelled.cancel(handle:cp.handle))
        try check(await cr.next() == .failed(.cancelled))
        try await waitCancel(cw);try check(cw.counts()==(1,0,1))
        let (expired,ew,ec)=make(a),er=Results(),ep=try expired.begin(completion:er.add)
        ec.wall=at+300000
        try check(!expired.poll(handle:ep.handle)&&er.values==[.failed(.expired)])
        try await waitCancel(ew);try check(ew.counts()==(1,0,1))
        let (clockFault,fw,fc)=make(a),fr=Results(),fp=try clockFault.begin(completion:fr.add)
        fc.up=9
        try check(!clockFault.poll(handle:fp.handle)&&fr.values==[.failed(.expired)])
        try await waitCancel(fw)
        let (bad,bw,_)=make(a),br=Results(),bp=try bad.begin(completion:br.add)
        try check(!bad.submit(handle:bp.handle,manuallyEnteredKey:"fake\n",confirmed:true)&&br.values==[.failed(.invalidKey)])
        try await waitCancel(bw);try check(bw.counts()==(1,0,1))
        let (denied,dw,_)=make(a),dr=Results(),dp=try denied.begin(completion:dr.add)
        try check(!denied.submit(handle:dp.handle,manuallyEnteredKey:key,confirmed:false)&&dr.values==[.failed(.cancelled)])
        try await waitCancel(dw);try check(dw.counts()==(1,0,1))
        let (wrong,ww,_)=make(a);ww.wrongAttempt=try attempt(account:"account-00000000-0000-4000-8000-000000000002")
        try deny(.unavailable){_ = try wrong.begin(completion:{_ in throwImpossible()})}
        try check(ww.counts()==(1,0,0)) // wrong account must not be cancelled
        print("PASS: stale handle, cutoff/clock rollback, explicit decline, wrong attempt deny; no storage before confirmation")

        for expire in [false,true]{
            let (active,aw,ac)=make(a),ar=Results(),ap=try active.begin(completion:ar.add)
            let entered=AsyncStream<Void>.makeStream(),gate=DispatchSemaphore(value:0)
            aw.entered=entered.continuation;aw.pause=gate
            try check(active.submit(handle:ap.handle,manuallyEnteredKey:key,confirmed:true))
            var iterator=entered.stream.makeAsyncIterator();_ = await iterator.next()
            if expire{ac.wall=at+300000;try check(!active.poll(handle:ap.handle))}
            else{try check(active.cancel(handle:ap.handle))}
            try check(await ar.next() == .failed(.saveUnconfirmed))
            gate.signal();try await waitCancel(aw);try await Task.sleep(for:.milliseconds(10))
            try check(ar.values==[.failed(.saveUnconfirmed)]&&aw.counts()==(1,1,1))
            try check(!active.submit(handle:ap.handle,manuallyEnteredKey:key,confirmed:true))
        }
        let (wrongReceipt,rw,_)=make(a),rr=Results(),rp=try wrongReceipt.begin(completion:rr.add)
        rw.wrongReceipt=true
        try check(wrongReceipt.submit(handle:rp.handle,manuallyEnteredKey:key,confirmed:true))
        try check(await rr.next() == .failed(.saveUnconfirmed))
        try await waitCancel(rw);try check(rw.counts()==(1,1,1))
        print("PASS: cancel/expiry during submitted storage conservatively unknown; late/wrong receipt cannot finish twice")

        // Real production wrapper methods with fake Keychain items and clock.
        let items=Items(),profile=try AxisDeepSeekVaultProfile(trustedAppPrivateGroup:"FAKETEAM01.org.axis.entry.fixture",bundleIdentifier:"org.axis.entry.fixture")
        let vault=try AxisDeepSeekCredentialVault(profile:profile,runtimeId:runtime,journalId:journal,items:items,
            pendingPolicy:{$0.attempt==a},currentPolicy:{_ in nil},clock:{at})
        let actual=AxisDeepSeekSecureEntryCoordinator(attempt:a,vault:vault,clock:{at},uptime:{10})
        let actualResults=Results(),actualPresentation=try actual.begin(completion:actualResults.add)
        try check(items.adds==0&&items.reads==0)
        try check(actual.submit(handle:actualPresentation.handle,manuallyEnteredKey:key,confirmed:true))
        try check(await actualResults.next() == .verified(actualPresentation.metadata))
        try check(items.adds==1&&items.reads==8)
        print("PASS: coordinator integrates actual native vault prepare/confirm/provision/verified metadata with fake item API")
    }
}
private func throwImpossible(){fatalError("unexpected completion")}
