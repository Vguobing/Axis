// No real URLSession, network, account or key access. The injected resolver and
// transport use only synthetic data; production HTTPS delegate is typechecked.
import Foundation
private enum Failure:Error{case failed}
private func check(_ value:Bool)throws{if !value{throw Failure.failed}}
private func deny(_ expected:AxisDeepSeekBalanceFailure,_ op:()async throws->Void)async throws{
    do{try await op()}catch let e as AxisDeepSeekBalanceFailure{try check(e==expected);return}
    throw Failure.failed
}
private let at:Int64=1_800_000_000_000
private let localKey="synthetic-fixture-key-not-real"
private func binding(epoch:Int64=1,expires:Int64=at+600_000)throws->AxisDeepSeekBalanceBinding{
    try AxisDeepSeekBalanceBinding(accountRef:"account-00000000-0000-4000-8000-000000000001",runtimeId:String(repeating:"a",count:64),
        credentialRef:"nativecred-00000000-0000-4000-8000-000000000003",credentialEpoch:epoch,expiresAt:expires)
}
private final class Environment:@unchecked Sendable{
    var now=at
    var permitted=true
    var generation:Int64=1
    func allowed(_ b:AxisDeepSeekBalanceBinding)->Bool{permitted && b.credentialEpoch==generation}
}
private final class Resolver:AxisDeepSeekBalanceKeyResolver,@unchecked Sendable{
    var calls:[AxisDeepSeekBalanceBinding]=[],result=localKey,fail=false
    var didResolve:(()->Void)?
    func resolveExplicitlyGrantedBalanceKey(_ b:AxisDeepSeekBalanceBinding)throws->String{
        calls.append(b);didResolve?();if fail{throw Failure.failed};return result
    }
}
private final class Wire:AxisDeepSeekBalanceRequesting,@unchecked Sendable{
    var calls:[URLRequest]=[]
    var result=AxisDeepSeekBalanceHTTPResponse(status:200,body:Data(#"{"is_available":true,"balance_infos":[]}"#.utf8))
    var error:AxisDeepSeekBalanceFailure?
    var pause:AsyncStream<Void>?,entered:AsyncStream<Void>.Continuation?
    func request(_ request:URLRequest,timeout:TimeInterval)async throws->AxisDeepSeekBalanceHTTPResponse{
        calls.append(request)
        if let entered{entered.yield(())}
        if let pause{for await _ in pause{break}}
        if let error{throw error};return result
    }
}
private func setup(_ environment:Environment=Environment(),_ keys:Resolver=Resolver(),_ wire:Wire=Wire())->(AxisDeepSeekPrivateBalanceBroker,Environment,Resolver,Wire){
    (AxisDeepSeekPrivateBalanceBroker(resolver:keys,authorize:{environment.allowed($0)},transport:wire,clock:{environment.now}),environment,keys,wire)
}
@main private struct Tests{
    static func main()async throws{
        let b=try binding(),(broker,e,keys,wire)=setup()
        try check(keys.calls.isEmpty&&wire.calls.isEmpty)
        e.permitted=false
        try await deny(.authorizationDenied){_ = try await broker.read(b)}
        try check(keys.calls.isEmpty&&wire.calls.isEmpty)
        e.permitted=true
        try await deny(.authorizationDenied){_ = try await broker.read(binding(epoch:2))}
        try await deny(.expired){_ = try await broker.read(binding(expires:at))}
        try check(keys.calls.isEmpty&&wire.calls.isEmpty)
        let result=try await broker.read(b)
        try check(result.binding==b&&result.status==200&&result.body==wire.result.body)
        let request=wire.calls[0]
        try check(request.url?.absoluteString=="https://api.deepseek.com/user/balance"&&request.httpMethod=="GET"&&request.httpBody==nil&&request.httpBodyStream==nil)
        try check(request.value(forHTTPHeaderField:"Authorization")=="Bearer "+localKey && request.value(forHTTPHeaderField:"Accept")=="application/json")
        try check(request.value(forHTTPHeaderField:"Accept-Encoding")=="identity" && !request.httpShouldHandleCookies)
        try check(keys.calls==[b]&&wire.calls.count==1)
        wire.result=AxisDeepSeekBalanceHTTPResponse(status:401,body:Data(localKey.utf8))
        let rejected=try await broker.read(b)
        try check(rejected.status==401&&rejected.body.isEmpty)
        print("PASS: private reference, explicit current scope, fixed balance-only request, no error body")

        let (invalid,_,invalidKeys,invalidWire)=setup()
        invalidKeys.result="fixture\r\nInjected: 1"
        try await deny(.keyUnavailable){_ = try await invalid.read(b)}
        try check(invalidWire.calls.isEmpty)
        invalidKeys.result=localKey;invalidKeys.fail=true
        try await deny(.keyUnavailable){_ = try await invalid.read(b)}
        try check(invalidWire.calls.isEmpty)
        let (changed,changedEnv,changedKeys,changedWire)=setup()
        changedKeys.didResolve={changedEnv.generation=2}
        try await deny(.authorizationDenied){_ = try await changed.read(b)}
        try check(changedWire.calls.isEmpty)
        let (errors,_,_,errorWire)=setup()
        errorWire.result=AxisDeepSeekBalanceHTTPResponse(status:302,body:Data())
        try await deny(.redirectDenied){_ = try await errors.read(b)}
        errorWire.result=AxisDeepSeekBalanceHTTPResponse(status:200,body:Data(repeating:32,count:16385))
        try await deny(.invalidResponse){_ = try await errors.read(b)}
        for code:AxisDeepSeekBalanceFailure in [.deadline,.trustDenied,.transportUnavailable]{
            errorWire.error=code
            try await deny(code){_ = try await errors.read(b)}
        }
        try check(errorWire.calls.count==5)
        print("PASS: malformed key, before-dispatch generation change, redirect/size/transport fail closed")

        let (delayed,delayedEnv,_,delayedWire)=setup()
        let entered=AsyncStream<Void>.makeStream(),pause=AsyncStream<Void>.makeStream()
        delayedWire.entered=entered.continuation;delayedWire.pause=pause.stream
        let pending=Task{try await delayed.read(b)}
        var iterator=entered.stream.makeAsyncIterator();_ = await iterator.next()
        try await deny(.busy){_ = try await delayed.read(b)}
        delayedEnv.generation=2;pause.continuation.yield(());pause.continuation.finish()
        try await deny(.authorizationDenied){_ = try await pending.value}
        try check(delayedWire.calls.count==1)
        let (cancelled,_,_,cancelWire)=setup()
        let entered2=AsyncStream<Void>.makeStream(),pause2=AsyncStream<Void>.makeStream()
        cancelWire.entered=entered2.continuation;cancelWire.pause=pause2.stream
        let pending2=Task{try await cancelled.read(b)}
        var iterator2=entered2.stream.makeAsyncIterator();_ = await iterator2.next()
        pending2.cancel();pause2.continuation.yield(());pause2.continuation.finish()
        try await deny(.cancelled){_ = try await pending2.value}
        let (rollback,rollbackEnv,_,rollbackWire)=setup()
        _ = try await rollback.read(b);rollbackEnv.now=at-1
        try await deny(.expired){_ = try await rollback.read(b)}
        rollbackEnv.now=at+1;try await deny(.expired){_ = try await rollback.read(b)}
        try check(rollbackWire.calls.count==1)
        print("PASS: single flight, late revocation/cancel and clock rollback deny, no retry")
    }
}
