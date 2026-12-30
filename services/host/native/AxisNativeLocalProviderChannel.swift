// Native-only metadata dispatcher, no Flutter import/registration. Default
// unavailable preflight is self-only; no creator of actual ledger/vault yet.
// Renderer cannot supply key/ref, native confirmation, signing facts or host.
import Foundation
import CoreFoundation

enum AxisLocalProviderConsentRequest:Sendable,Equatable{
    case mutation(AxisLocalProviderIntent)
    case refresh(accountRef:String,epoch:Int64,intentId:String)
}
@MainActor protocol AxisLocalProviderNativePresenter:AnyObject{
    func confirm(scope:AxisLocalProviderScope,request:AxisLocalProviderConsentRequest)async->Bool
    func presentEntry(scope:AxisLocalProviderScope,intent:AxisLocalProviderIntent,controller:AxisNativeLocalProviderController)async->AxisLocalProviderRecovery
    func invalidate()
}
private enum AxisLocalChannelError:Error{case invalid}
private func channelExact(_ value:Any?,_ keys:Set<String>)throws->[String:Any]{
    guard let fields=value as? [String:Any],Set(fields.keys)==keys else{throw AxisLocalChannelError.invalid}
    return fields
}
private func channelInteger(_ value:Any?)throws->Int64{
    guard let n=value as? NSNumber,CFGetTypeID(n)==CFNumberGetTypeID(),!CFNumberIsFloatType(n),
          (1...9_007_199_254_740_991).contains(n.int64Value),
          n.compare(NSNumber(value:n.int64Value)) == .orderedSame else{throw AxisLocalChannelError.invalid}
    return n.int64Value
}
private func channelString(_ value:Any?)throws->String{
    guard let s=value as? String,(1...200).contains(s.utf8.count),s.utf8.allSatisfy({(33...126).contains($0)}) else{throw AxisLocalChannelError.invalid}
    return s
}
private func channelUUID(_ value:String)->Bool{
    let r=NSRange(value.startIndex...,in:value)
    return (try? NSRegularExpression(pattern:"[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}"))?.firstMatch(in:value,range:r)?.range==r
}
private func scopeDTO(_ s:AxisLocalProviderScope)->[String:Any]{
    ["kind":AxisLocalProviderScope.kind,"installationId":s.installationId,"registryId":s.registryId]
}
private func intentDTO(_ i:AxisLocalProviderIntent)->[String:Any]{
    var out:[String:Any]=["action":i.action.rawValue,"intentId":i.intentId]
    if let value=i.accountRef{out["accountRef"]=value}
    if let value=i.credentialEpoch{out["credentialEpoch"]=value}
    if let value=i.attemptId{out["attemptId"]=value}
    if let value=i.authorizationExpiresAt{out["authorizationExpiresAt"]=value}
    if i.action == .begin{out["provider"]="deepseek"}
    return out
}
private func parseIntent(_ raw:Any?)throws->AxisLocalProviderIntent{
    guard let raw=raw as? [String:Any],let actionRaw=raw["action"] as? String,let action=AxisLocalProviderAction(rawValue:actionRaw) else{throw AxisLocalChannelError.invalid}
    var keys:Set<String>=["action","intentId"]
    if action == .begin{keys.insert("provider")}
    else{keys.formUnion(["accountRef","credentialEpoch"])}
    if action == .bind || action == .cancel{keys.insert("attemptId")}
    if action == .bind{keys.insert("authorizationExpiresAt")}
    let fields=try channelExact(raw,keys)
    if action == .begin{guard fields["provider"] as? String=="deepseek" else{throw AxisLocalChannelError.invalid}}
    let id=try channelString(fields["intentId"])
    return try AxisLocalProviderIntent(action:action,intentId:id,
        accountRef:fields["accountRef"]==nil ? nil:channelString(fields["accountRef"]),
        credentialEpoch:fields["credentialEpoch"]==nil ? nil:channelInteger(fields["credentialEpoch"]),
        attemptId:fields["attemptId"]==nil ? nil:channelString(fields["attemptId"]),
        authorizationExpiresAt:fields["authorizationExpiresAt"]==nil ? nil:channelInteger(fields["authorizationExpiresAt"]))
}
private func receiptDTO(_ r:AxisLocalProviderReceipt)->[String:Any]{
    var out:[String:Any]=["kind":r.kind.rawValue,"accountRef":r.accountRef,"credentialEpoch":r.credentialEpoch,"state":r.state,"createdAt":r.createdAt]
    if r.kind == .attempt{
        out["attemptId"]=r.attemptId;out["mode"]=r.mode;out["expiresAt"]=r.terminalTime
    }else{out["updatedAt"]=r.terminalTime}
    return out
}
private func recoveryDTO(_ r:AxisLocalProviderRecovery)->[String:Any]{
    switch r{
    case .unknown:return ["disposition":"unknown"]
    case .confirmed(let receipt,let at):return ["disposition":"confirmed","historical":true,"committedAt":at,"receipt":receiptDTO(receipt)]
    case .rejected(let at):return ["disposition":"rejected","historical":true,"rejectedAt":at,"reason":"local_no_effect"]
    }
}
private func balanceDTO(_ b:AxisLocalProviderBalance)->[String:Any]{
    ["source":AxisLocalProviderBalance.source,"meter":AxisLocalProviderBalance.meter,"accountRef":b.accountRef,
     "credentialEpoch":b.credentialEpoch,"observedAt":b.observedAt,"apiAvailable":b.apiAvailable,
     "status":b.balances.isEmpty ? "no_data":"observed",
     "balances":b.balances.map{["currency":$0.currency,"totalBalance":$0.totalBalance,"grantedBalance":$0.grantedBalance,"toppedUpBalance":$0.toppedUpBalance]}]
}

@MainActor final class AxisNativeLocalProviderChannel{
    static let channelName="axis/native-local-provider-v1"
    private let controller:AxisNativeLocalProviderController,scope:AxisLocalProviderScope?
    private let presenter:(any AxisLocalProviderNativePresenter)?
    private let unavailableReason:()->AxisLocalProviderPreflightReason
    private var closed=false,foreground=false,busy=false,generation:UInt64=0
    // Actual production entry is default unavailable, not a test factory.
    // No secret or account store is constructed by availability/status.
    init(){
        controller=AxisNativeLocalProviderController();scope=nil;presenter=nil
        unavailableReason={AxisNativeLocalProviderPreflight.runningTaskReason()}
    }
    // Trusted native injection for future signed factory and fake presenter
    // tests only. Rendered arguments cannot select this constructor or scope.
    init(trustedController:AxisNativeLocalProviderController,presenter:any AxisLocalProviderNativePresenter){
        controller=trustedController;self.scope=trustedController.authoritativeScope;self.presenter=presenter
        unavailableReason={.profileUnverified}
    }
    private func ready()->Bool{!closed && controller.availability == .ready && scope != nil && scope==controller.authoritativeScope && presenter != nil}
    private func envelope(_ value:[String:Any],withScope:Bool=true)->[String:Any]{
        var result:[String:Any]=["version":1,"source":AxisLocalProviderScope.kind,"value":value]
        if withScope,let scope,ready(){result["scope"]=scopeDTO(scope)}
        return result
    }
    func foregroundChanged(_ active:Bool){
        guard !closed else{return}
        generation &+= 1;foreground=active
        controller.setForeground(active)
        if !active{presenter?.invalidate()}
    }
    func close(){
        guard !closed else{return};generation &+= 1;foreground=false;closed=true
        controller.setForeground(false);presenter?.invalidate();controller.close()
    }
    private func checkScope(_ raw:Any?)throws{
        guard let scope else{throw AxisLocalChannelError.invalid}
        let expected=scopeDTO(scope),actual=try channelExact(raw,Set(expected.keys))
        guard expected.allSatisfy({key,value in
            guard let a=actual[key] as? String,let b=value as? String else{return false};return a==b
        }) else{throw AxisLocalChannelError.invalid}
    }
    private func args(_ raw:Any?,_ keys:Set<String>)throws->[String:Any]{
        let fields=try channelExact(raw,keys.union(["scope"]));try checkScope(fields["scope"]);return fields
    }
    // Future Flutter registration will simply bridge this exact dispatcher;
    // never serialize NSError, raw signing metadata, key or native ref.
    func handle(method:String,arguments:Any?)async->[String:Any]{
        if method=="availability"{
            guard arguments==nil || arguments is NSNull else{return envelope(["error":"invalid_request"],withScope:false)}
            if ready(){return envelope(["state":"ready"])}
            return envelope(["state":"unavailable","reason":closed ? "closed":unavailableReason().rawValue],withScope:false)
        }
        guard ready(),foreground,let scope,let presenter else{return envelope(["error":"unavailable"],withScope:false)}
        guard !busy else{return envelope(["error":"busy"])}
        busy=true;defer{busy=false}
        let gen=generation;var mutationPossible=false
        func current()->Bool{ready()&&foreground&&generation==gen}
        do{
            switch method{
            case "list":
                _=try args(arguments,[])
                let accounts=try controller.list().map{a->[String:Any] in
                    var p:[String:Any]=["provider":"deepseek","accountRef":a.accountRef,"state":a.state,"credentialEpoch":a.credentialEpoch,
                      "createdAt":a.createdAt,"updatedAt":a.updatedAt,"authorization":a.authorization,"providerIdentity":"unknown","plan":"unknown"]
                    if let balance=try controller.observed(accountRef:a.accountRef,credentialEpoch:a.credentialEpoch){p["balance"]=balanceDTO(balance)}
                    else{p["balance"]=NSNull()}
                    return p
                }
                return envelope(["accounts":accounts])
            case "pending":
                _=try args(arguments,[])
                return envelope(["intents":try controller.pending().map(intentDTO)])
            case "lookup":
                let fields=try args(arguments,["intent"]),intent=try parseIntent(fields["intent"])
                return envelope(recoveryDTO(try controller.lookup(intent)))
            case "refresh":
                let f=try args(arguments,["accountRef","credentialEpoch","intentId"]),
                    account=try channelString(f["accountRef"]),epoch=try channelInteger(f["credentialEpoch"]),id=try channelString(f["intentId"])
                guard account.hasPrefix("account-"),channelUUID(String(account.dropFirst(8))),channelUUID(id) else{throw AxisLocalChannelError.invalid}
                guard await presenter.confirm(scope:scope,request:.refresh(accountRef:account,epoch:epoch,intentId:id)),current()
                else{return envelope(["status":"not_confirmed"])}
                mutationPossible=true
                let value=await controller.refresh(accountRef:account,credentialEpoch:epoch,intentId:id,nativeConfirmed:true)
                guard current() else{return envelope(["status":"unknown"])}
                switch value{
                case .observed(let b):return envelope(balanceDTO(b))
                case .unavailable(let reason):return envelope(["status":"unavailable","reason":reason.rawValue])
                }
            default:
                guard let action=AxisLocalProviderAction(rawValue:method) else{throw AxisLocalChannelError.invalid}
                let fields=try args(arguments,["intent"]),intent=try parseIntent(fields["intent"])
                guard intent.action==action else{throw AxisLocalChannelError.invalid}
                // Renderer cannot provide confirmation; await real native UI.
                guard await presenter.confirm(scope:scope,request:.mutation(intent)),current()
                else{return envelope(["status":"not_confirmed"])}
                mutationPossible=true
                if action == .bind{
                    let result=await presenter.presentEntry(scope:scope,intent:intent,controller:controller)
                    guard current() else{return envelope(["disposition":"unknown"])}
                    return envelope(recoveryDTO(result))
                }
                _=try controller.mutate(intent,nativeConfirmed:true)
                guard current() else{return envelope(["disposition":"unknown"])}
                return envelope(recoveryDTO(try controller.lookup(intent)))
            }
        }catch is AxisLocalChannelError{if mutationPossible{return envelope(method=="refresh" ? ["status":"unknown"]:["disposition":"unknown"])};return envelope(["error":"invalid_request"])}
        catch let e as AxisLocalProviderError{
            // Never emit exception context, private path, native metadata or
            // unverified rejected outcome. Only explicit lookup proves it.
            if mutationPossible{return envelope(method=="refresh" ? ["status":"unknown"]:["disposition":"unknown"])}
            if e == .invalid || e == .scopeDenied{return envelope(["error":"invalid_request"])}
            if method=="list"||method=="pending"||method=="lookup"{return envelope(["error":"unavailable"])}
            return envelope(["disposition":"unknown"])
        }catch{if mutationPossible{return envelope(method=="refresh" ? ["status":"unknown"]:["disposition":"unknown"])};return envelope(["error":"unavailable"])}
    }
}
