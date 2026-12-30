// Actual native controller + private vault/broker wrappers backed only by
// fake item storage and fake transport. No AppKit window or system Keychain.
import Foundation
import CoreFoundation
import Security

private enum Failure:Error{case failed}
private func check(_ x:Bool)throws{if !x{throw Failure.failed}}
private let at:Int64=1_800_000_000_000,key="synthetic-local-connector-key"
private final class Items:AxisDeepSeekVaultItems,@unchecked Sendable{
    private let lock=NSLock()
    private var rows:[String:[String:Any]]=[:],adds=0,reads=0
    var entered:AsyncStream<Void>.Continuation?,hold:DispatchSemaphore?
    func copy(_ q:[String:Any])->(OSStatus,Any?){
        lock.lock();defer{lock.unlock()};reads+=1
        guard let tag=q[kSecAttrAccount as String] as? String,var row=rows[tag] else{return(errSecItemNotFound,nil)}
        if q[kSecMatchLimit as String] as? String==kSecMatchLimitAll as String{
            row.removeValue(forKey:kSecValueData as String);row.removeValue(forKey:kSecValuePersistentRef as String);return(errSecSuccess,[row])
        }
        return(errSecSuccess,row)
    }
    func add(_ q:[String:Any])->OSStatus{
        lock.lock();adds+=1;let signal=entered,pause=hold;lock.unlock()
        signal?.yield(());pause?.wait()
        lock.lock();defer{lock.unlock()}
        guard let tag=q[kSecAttrAccount as String] as? String,rows[tag]==nil else{return errSecDuplicateItem}
        var r=q;r[kSecAttrSynchronizable as String]=kCFBooleanFalse;r[kSecValuePersistentRef as String]=Data(UUID().uuidString.utf8)
        rows[tag]=r;return errSecSuccess
    }
    func counts()->(Int,Int){lock.lock();defer{lock.unlock()};return(adds,reads)}
}
private actor Transport:AxisDeepSeekBalanceRequesting{
    var calls=0
    var hold:CheckedContinuation<Void,Never>?
    var entered:AsyncStream<Void>.Continuation?
    var shouldHold=false
    var response=Data("{\"is_available\":true,\"balance_infos\":[{\"currency\":\"CNY\",\"total_balance\":\"12.340000000000000001\",\"granted_balance\":\"2.00\",\"topped_up_balance\":\"10.34\"}]}".utf8)
    func request(_ request:URLRequest,timeout:TimeInterval)async throws->AxisDeepSeekBalanceHTTPResponse{
        guard request.url==AxisDeepSeekPrivateBalanceBroker.endpoint,request.httpMethod=="GET",request.value(forHTTPHeaderField:"Authorization")=="Bearer "+key else{throw Failure.failed}
        calls+=1;entered?.yield(())
        if shouldHold{await withCheckedContinuation{hold=$0}}
        return AxisDeepSeekBalanceHTTPResponse(status:200,body:response)
    }
    func count()->Int{calls}
    func pause(_ next:AsyncStream<Void>.Continuation){entered=next;shouldHold=true}
    func release(){hold?.resume();hold=nil;shouldHold=false}
}
private func owner()throws->AxisLocalProviderOwner{
    try AxisLocalProviderOwner(AxisLocalProviderSigningFacts(featureEnabled:true,validSignature:true,hardenedRuntime:true,debugAttachAllowed:false,profileAuthorizesGroup:true,
        teamId:"FAKETEAM01",bundleId:"org.axis.native.local.fixture",applicationId:"FAKETEAM01.org.axis.native.local.fixture",privateGroup:"FAKETEAM01.org.axis.native.local.fixture"))
}
private func id()->String{UUID().uuidString.lowercased()}
private func begin()->AxisLocalProviderIntent{try! AxisLocalProviderIntent(action:.begin,intentId:id())}
private func intent(_ action:AxisLocalProviderAction,_ r:AxisLocalProviderReceipt,auth:Int64?=nil)throws->AxisLocalProviderIntent{
    try AxisLocalProviderIntent(action:action,intentId:id(),accountRef:r.accountRef,credentialEpoch:r.credentialEpoch,
      attemptId:action == .bind || action == .cancel ? r.attemptId:nil,authorizationExpiresAt:auth)
}
@MainActor private func make()throws->(AxisNativeLocalProviderController,AxisNativeLocalProviderLedger,Items,Transport,URL){
    let dir=FileManager.default.temporaryDirectory.appendingPathComponent("axis-local-controller-"+UUID().uuidString)
    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
    let ledger=try AxisNativeLocalProviderLedger(directory:dir.resolvingSymlinksInPath().path,mode:.create,owner:owner(),clock:{at})
    let policy=AxisLocalProviderLivePolicy(ledger:ledger),items=Items(),transport=Transport()
    let ns=ledger.scope.privateVaultNamespace,profile=try AxisDeepSeekVaultProfile(trustedAppPrivateGroup:ledger.scope.owner.privateGroup,bundleIdentifier:ledger.scope.owner.bundleId)
    let vault=try AxisDeepSeekCredentialVault(profile:profile,runtimeId:ns.installDigest,journalId:ns.registryDigest,items:items,
        pendingPolicy:{policy.permitsPending($0)},currentPolicy:{policy.current($0)},clock:{at})
    let broker=AxisDeepSeekPrivateBalanceBroker(resolver:vault,authorize:{policy.authorize($0)},transport:transport,clock:{at})
    let c=try AxisNativeLocalProviderController(ledger:ledger,policy:policy,vault:vault,broker:broker,clock:{at})
    return(c,ledger,items,transport,dir)
}
@main private struct Test{
    @MainActor static func main()async throws{
        let unavailable=AxisNativeLocalProviderController();unavailable.setForeground(true)
        try check(unavailable.availability == .unavailable)
        do{_ = try unavailable.list();throw Failure.failed}catch AxisLocalProviderError.unavailable{}
        unavailable.close()
        let (c,ledger,items,transport,dir)=try make()
        defer{c.close();try? FileManager.default.removeItem(at:dir)}
        try check(c.availability == .ready && items.counts()==(0,0));try check(await transport.count()==0)
        c.setForeground(true)
        let add=try c.mutate(begin(),nativeConfirmed:true),bind=try intent(.bind,add,auth:at+600000)
        let results=AsyncStream<AxisLocalProviderRecovery>.makeStream(),handle=try c.prepareNativeEntry(bind,nativeConfirmed:true,completion:{results.continuation.yield($0)})
        try check(items.counts()==(0,0));try check(try c.lookup(bind) == .unknown)
        try check(!c.submitNativeEntry(handle:UUID(),manuallyEnteredKey:key,nativeConfirmed:true))
        try check(c.submitNativeEntry(handle:handle.handle,manuallyEnteredKey:key,nativeConfirmed:true))
        var iterator=results.stream.makeAsyncIterator()
        guard let result=await iterator.next(),case .confirmed(let receipt,_)=result else{throw Failure.failed}
        try check(receipt.accountRef==add.accountRef && receipt.state=="enabled");try check(try c.list().count==1)
        try check(items.counts().0==1);try check(await transport.count()==0)
        try check(!String(describing:result).contains("nativecred-") && !String(describing:result).contains(key))
        print("PASS: native foreground controller real fake-vault secure entry, exact claim/receipt, no pre-confirm I/O or provider query")
        let refresh=id();let outcome=await c.refresh(accountRef:receipt.accountRef,credentialEpoch:1,intentId:refresh,nativeConfirmed:true)
        guard case .observed(let value)=outcome else{throw Failure.failed}
        try check(value.balances.first?.totalBalance=="12.340000000000000001")
        try check(try c.observed(accountRef:receipt.accountRef,credentialEpoch:1)==value);try check(await transport.count()==1)
        try check(await c.refresh(accountRef:receipt.accountRef,credentialEpoch:1,intentId:refresh,nativeConfirmed:true) == .unavailable(.cancelled))
        try check(await transport.count()==1)
        let entered=AsyncStream<Void>.makeStream();await transport.pause(entered.continuation)
        let task=Task{await c.refresh(accountRef:receipt.accountRef,credentialEpoch:1,intentId:id(),nativeConfirmed:true)}
        var wait=entered.stream.makeAsyncIterator();_ = await wait.next()
        _=try c.mutate(intent(.revoke,receipt),nativeConfirmed:true);await transport.release()
        try check(await task.value == .unavailable(.cancelled))
        try check(try c.observed(accountRef:receipt.accountRef,credentialEpoch:1)==nil)
        try check(try c.lookup(bind)==result)
        print("PASS: exact manual fixed GET fake broker, precise decimals, no duplicate refresh, revoke aborts in-flight/late observation")
        let attempt=try c.mutate(begin(),nativeConfirmed:true),unknown=try intent(.bind,attempt,auth:at+600000)
        let unknownStream=AsyncStream<AxisLocalProviderRecovery>.makeStream(),h=try c.prepareNativeEntry(unknown,nativeConfirmed:true,completion:{unknownStream.continuation.yield($0)})
        let nativeEntered=AsyncStream<Void>.makeStream(),pause=DispatchSemaphore(value:0)
        items.entered=nativeEntered.continuation;items.hold=pause
        try check(c.submitNativeEntry(handle:h.handle,manuallyEnteredKey:key,nativeConfirmed:true))
        var waitNative=nativeEntered.stream.makeAsyncIterator();_ = await waitNative.next()
        c.setForeground(false)
        var unknownIterator=unknownStream.stream.makeAsyncIterator();try check(await unknownIterator.next() == .unknown)
        pause.signal();try await Task.sleep(for:.milliseconds(50));c.setForeground(true)
        try check(try c.lookup(unknown) == .unknown && c.pending().contains(unknown))
        try check(try c.list().count==1) // only revoked old account
        do{_ = try c.prepareNativeEntry(intent(.bind,attempt,auth:at+600000),nativeConfirmed:true,completion:{_ in});throw Failure.failed}catch AxisLocalProviderError.attemptConsumed{}
        print("PASS: foreground loss during fake native storage leaves unknown, no late bind or automatic retry")
        let binding=try AxisDeepSeekBalanceBinding(accountRef:receipt.accountRef,runtimeId:ledger.scope.privateVaultNamespace.installDigest,
            credentialRef:"nativecred-"+id(),credentialEpoch:1,expiresAt:at+600000)
        for bad in ["{\"is_available\":true,\"is_available\":true,\"balance_infos\":[]}",
                    "{\"is_available\":true,\"balance_infos\":[{\"currency\":\"CNY\",\"total_balance\":0,\"granted_balance\":\"0\",\"topped_up_balance\":\"0\"}]}",
                    "{\"is_available\":true,\"balance_infos\":[],\"api_key\":\"fake\"}"]{
            do{_ = try parseAxisLocalProviderBalance(AxisDeepSeekBalanceResponse(binding:binding,status:200,body:Data(bad.utf8)),accountRef:receipt.accountRef,credentialEpoch:1,observedAt:at);throw Failure.failed}
            catch AxisLocalProviderBalanceFailure.invalidResponse{}
        }
        print("PASS: duplicate-key/numeric/extra field native response rejected")
    }
}
