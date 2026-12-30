// Actual metadata dispatcher + native controller/vault/broker fake storage
// and fake presenter only. No AppKit window, actual provider or Keychain.
import Foundation
import Security
import CoreFoundation

private enum Failure:Error{case failed}
private func check(_ x:Bool)throws{if !x{throw Failure.failed}}
private func id()->String{UUID().uuidString.lowercased()}
private let at:Int64=1_800_000_000_000,key="synthetic-channel-entry-key"
private final class Items:AxisDeepSeekVaultItems,@unchecked Sendable{
    private let lock=NSLock();private var rows=[String:[String:Any]](),adds=0,reads=0
    func copy(_ q:[String:Any])->(OSStatus,Any?){
        lock.lock();defer{lock.unlock()};reads+=1
        guard let tag=q[kSecAttrAccount as String] as? String,var r=rows[tag] else{return(errSecItemNotFound,nil)}
        if q[kSecMatchLimit as String] as? String==kSecMatchLimitAll as String{r.removeValue(forKey:kSecValueData as String);r.removeValue(forKey:kSecValuePersistentRef as String);return(errSecSuccess,[r])}
        return(errSecSuccess,r)
    }
    func add(_ q:[String:Any])->OSStatus{
        lock.lock();defer{lock.unlock()};adds+=1
        guard let tag=q[kSecAttrAccount as String] as? String,rows[tag]==nil else{return errSecDuplicateItem}
        var r=q;r[kSecAttrSynchronizable as String]=kCFBooleanFalse;r[kSecValuePersistentRef as String]=Data(UUID().uuidString.utf8);rows[tag]=r;return errSecSuccess
    }
    func counts()->(Int,Int){lock.lock();defer{lock.unlock()};return(adds,reads)}
}
private actor Transport:AxisDeepSeekBalanceRequesting{
    var calls=0
    func request(_ r:URLRequest,timeout:TimeInterval)async throws->AxisDeepSeekBalanceHTTPResponse{
        guard r.url==AxisDeepSeekPrivateBalanceBroker.endpoint,r.httpMethod=="GET",r.value(forHTTPHeaderField:"Authorization")=="Bearer "+key else{throw Failure.failed}
        calls+=1;return AxisDeepSeekBalanceHTTPResponse(status:200,body:Data("{\"is_available\":true,\"balance_infos\":[{\"currency\":\"CNY\",\"total_balance\":\"12.340000000000000001\",\"granted_balance\":\"2\",\"topped_up_balance\":\"10.34\"}]}".utf8))
    }
}
@MainActor private final class Presenter:AxisLocalProviderNativePresenter{
    var calls=[AxisLocalProviderConsentRequest](),entries=0,approve=true,pause=false
    var entered:AsyncStream<Void>.Continuation?,hold:CheckedContinuation<Bool,Never>?
    func confirm(scope:AxisLocalProviderScope,request:AxisLocalProviderConsentRequest)async->Bool{
        calls.append(request)
        if pause{entered?.yield(());return await withCheckedContinuation{hold=$0}}
        return approve
    }
    func presentEntry(scope:AxisLocalProviderScope,intent:AxisLocalProviderIntent,controller:AxisNativeLocalProviderController)async->AxisLocalProviderRecovery{
        entries+=1
        do{
            let stream=AsyncStream<AxisLocalProviderRecovery>.makeStream()
            let h=try controller.prepareNativeEntry(intent,nativeConfirmed:true,completion:{stream.continuation.yield($0)})
            guard controller.submitNativeEntry(handle:h.handle,manuallyEnteredKey:key,nativeConfirmed:true) else{return .unknown}
            var i=stream.stream.makeAsyncIterator();return await i.next() ?? .unknown
        }catch{return .unknown}
    }
    func invalidate(){} // intentionally ignores cancellation to test generation
    func release(_ value:Bool){hold?.resume(returning:value);hold=nil;pause=false}
}
private func owner()throws->AxisLocalProviderOwner{
    try AxisLocalProviderOwner(AxisLocalProviderSigningFacts(featureEnabled:true,validSignature:true,hardenedRuntime:true,debugAttachAllowed:false,profileAuthorizesGroup:true,
        teamId:"FAKETEAM01",bundleId:"org.axis.local.channel.fixture",applicationId:"FAKETEAM01.org.axis.local.channel.fixture",privateGroup:"FAKETEAM01.org.axis.local.channel.fixture"))
}
private func value(_ r:[String:Any])throws->[String:Any]{guard let v=r["value"] as? [String:Any] else{throw Failure.failed};return v}
private func hidden(_ r:[String:Any])throws{
    let text=String(data:try JSONSerialization.data(withJSONObject:r),encoding:.utf8) ?? ""
    try check(!text.contains("nativecred-") && !text.contains(key) && !text.contains("credentialRef") && !text.contains("privateGroup") && !text.contains("runtimeId") && !text.contains("journalId"))
}
@main private struct Test{
    @MainActor static func main()async throws{
        let normal=AxisNativeLocalProviderChannel()
        let denied=try await value(normal.handle(method:"availability",arguments:nil))
        try check(denied["state"] as? String=="unavailable")
        normal.foregroundChanged(true)
        try check(try await value(normal.handle(method:"begin",arguments:[:]))["error"] as? String=="unavailable")
        normal.close()
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent("axis-local-channel-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer{try? FileManager.default.removeItem(at:dir)}
        let ledger=try AxisNativeLocalProviderLedger(directory:dir.resolvingSymlinksInPath().path,mode:.create,owner:owner(),clock:{at})
        let policy=AxisLocalProviderLivePolicy(ledger:ledger),items=Items(),transport=Transport(),ns=ledger.scope.privateVaultNamespace
        let profile=try AxisDeepSeekVaultProfile(trustedAppPrivateGroup:ledger.scope.owner.privateGroup,bundleIdentifier:ledger.scope.owner.bundleId)
        let vault=try AxisDeepSeekCredentialVault(profile:profile,runtimeId:ns.installDigest,journalId:ns.registryDigest,items:items,pendingPolicy:{policy.permitsPending($0)},currentPolicy:{policy.current($0)},clock:{at})
        let broker=AxisDeepSeekPrivateBalanceBroker(resolver:vault,authorize:{policy.authorize($0)},transport:transport,clock:{at})
        let controller=try AxisNativeLocalProviderController(ledger:ledger,policy:policy,vault:vault,broker:broker,clock:{at}),presenter=Presenter()
        let channel=AxisNativeLocalProviderChannel(trustedController:controller,presenter:presenter);defer{channel.close()}
        let ready=await channel.handle(method:"availability",arguments:nil);try hidden(ready)
        guard let scope=ready["scope"] as? [String:Any] else{throw Failure.failed}
        try check(Set(scope.keys)==Set(["kind","installationId","registryId"]))
        try check(scope["installationId"] as? String==ledger.scope.installationId)
        let begin:[String:Any]=["action":"begin","intentId":id(),"provider":"deepseek"],args:[String:Any]=["scope":scope,"intent":begin]
        try check(try await value(channel.handle(method:"begin",arguments:args))["error"] as? String=="unavailable")
        channel.foregroundChanged(true)
        for bad in [
            ["scope":scope,"intent":begin,"confirmed":true],
            ["scope":scope,"intent":begin.merging(["key":"fake"]){_,b in b}],
            ["scope":scope,"intent":begin.merging(["credentialRef":"fake"]){_,b in b}],
            ["scope":scope.merging(["registryId":String(repeating:"a",count:64)]){_,b in b},"intent":begin]
        ]{
            try check(try await value(channel.handle(method:"begin",arguments:bad))["error"] as? String=="invalid_request")
        }
        try check(try await value(channel.handle(method:"bind",arguments:args))["error"] as? String=="invalid_request")
        try check(presenter.calls.isEmpty && items.counts()==(0,0));try check(await transport.calls==0)
        presenter.approve=false
        try check(try await value(channel.handle(method:"begin",arguments:args))["status"] as? String=="not_confirmed")
        try check(try ledger.pending().isEmpty)
        presenter.approve=true
        let b=await channel.handle(method:"begin",arguments:args);try hidden(b)
        guard let attempt=try value(b)["receipt"] as? [String:Any],let ref=attempt["accountRef"] as? String,let aid=attempt["attemptId"] as? String else{throw Failure.failed}
        try check(try value(b)["disposition"] as? String=="confirmed")
        let bind:[String:Any]=["action":"bind","intentId":id(),"accountRef":ref,"credentialEpoch":1,"attemptId":aid,"authorizationExpiresAt":at+600000]
        let bound=await channel.handle(method:"bind",arguments:["scope":scope,"intent":bind]);try hidden(bound)
        try check(try value(bound)["disposition"] as? String=="confirmed" && presenter.entries==1 && items.counts().0==1)
        try check(await transport.calls==0)
        let status=await channel.handle(method:"list",arguments:["scope":scope]);try hidden(status)
        guard let accounts=try value(status)["accounts"] as? [[String:Any]] else{throw Failure.failed}
        try check(accounts.count==1 && accounts[0]["balance"] is NSNull)
        try check(await transport.calls==0)
        let recovered=await channel.handle(method:"lookup",arguments:["scope":scope,"intent":bind]);try hidden(recovered)
        try check(try value(recovered)["disposition"] as? String=="confirmed")
        let refresh:[String:Any]=["scope":scope,"accountRef":ref,"credentialEpoch":1,"intentId":id()]
        presenter.approve=false
        try check(try await value(channel.handle(method:"refresh",arguments:refresh))["status"] as? String=="not_confirmed")
        try check(await transport.calls==0)
        presenter.approve=true
        let read=await channel.handle(method:"refresh",arguments:refresh);try hidden(read)
        guard let money=try value(read)["balances"] as? [[String:Any]] else{throw Failure.failed}
        try check(money.first?["totalBalance"] as? String=="12.340000000000000001");try check(await transport.calls==1)
        try check(try await value(channel.handle(method:"refresh",arguments:refresh))["status"] as? String=="unavailable")
        try check(await transport.calls==1)
        let revoke:[String:Any]=["action":"revoke","intentId":id(),"accountRef":ref,"credentialEpoch":1]
        try check(try await value(channel.handle(method:"revoke",arguments:["scope":scope,"intent":revoke]))["disposition"] as? String=="confirmed")
        let after=await channel.handle(method:"list",arguments:["scope":scope]);guard let rows=try value(after)["accounts"] as? [[String:Any]] else{throw Failure.failed}
        try check(rows[0]["state"] as? String=="revoked" && rows[0]["balance"] is NSNull)
        try check(try await value(channel.handle(method:"lookup",arguments:["scope":scope,"intent":bind]))["disposition"] as? String=="confirmed")
        print("PASS: actual native fake controller via exact metadata channel, native approval+entry, no raw key/ref/host scope, manual refresh only and historical recovery")
        let wait=AsyncStream<Void>.makeStream();presenter.entered=wait.continuation;presenter.pause=true
        let pending:[String:Any]=["action":"begin","intentId":id(),"provider":"deepseek"]
        let task=Task{await channel.handle(method:"begin",arguments:["scope":scope,"intent":pending])}
        var it=wait.stream.makeAsyncIterator();_ = await it.next()
        channel.foregroundChanged(false);presenter.release(true)
        try check(try await value(task.value)["status"] as? String=="not_confirmed")
        channel.foregroundChanged(true)
        try check(try await value(channel.handle(method:"lookup",arguments:["scope":scope,"intent":pending]))["disposition"] as? String=="unknown")
        try check(try ledger.pending().isEmpty)
        channel.close();try check(try await value(channel.handle(method:"availability",arguments:nil))["state"] as? String=="unavailable")
        print("PASS: stale native approval after foreground generation change cannot submit; closed/default remain unavailable")
    }
}
