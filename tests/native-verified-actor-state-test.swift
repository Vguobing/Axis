import Foundation
private enum Failure:Error {case invalid}
private func check(_ value:Bool)throws {if !value {throw Failure.invalid}}
private func reject(_ expected:AxisVerifiedActorFailure,_ operation:()async throws->Void)async throws {
    do{try await operation()}catch let e as AxisVerifiedActorFailure{try check(e==expected);return}
    throw Failure.invalid
}
private let at:Int64=1_800_000_000_000
private let actorId="remote-aabbccdd-1111-4111-8111-123456789abc"
private let name="Synthetic é 手机"
private let token=axisEnrollmentBase64URL(Data(repeating:2,count:32))
private func receipt(actor:String=actorId,bearer:String=token,created:Int64=at-1000,issued:Int64=at,expires:Int64=at+86_400_000)throws->AxisNativeEnrollmentReceipt {
    let scope=try AxisPinnedRemoteScope(endpoint:"https://192.168.1.9:8789",tlsFingerprint:String(repeating:"a",count:64),runtimeId:String(repeating:"b",count:64),journalId:String(repeating:"c",count:64))
    return AxisNativeEnrollmentReceipt(scope:scope,actorId:actor,name:name,bearer:bearer,createdAt:created,credentialIssuedAt:issued,expiresAt:expires)
}
private func response(_ value:[String:Any],status:Int=200)throws->AxisPinnedRemoteResponse {
    AxisPinnedRemoteResponse(status:status,body:try JSONSerialization.data(withJSONObject:value))
}
private func health(_ version:Int=2)throws->AxisPinnedRemoteResponse {
    try response(["ok":true,"transport":"synthetic-remote-tls-v\(version)","capabilities":["history-v1","enrollment-v2"]])
}
private func identity(_ r:AxisNativeEnrollmentReceipt,journal:String?=nil)throws->AxisPinnedRemoteResponse {
    try response(["tlsFingerprint":r.scope.tlsFingerprint,"runtimeId":r.scope.runtimeId,"journalId":journal ?? r.scope.journalId])
}
private func state(actor:String=actorId,label:String=name,role:String="approver",selected:String="s-1",serverTime:Int64=at,seq:Int64=3,messageSession:String="s-1",eventSeq:Int64=3)throws->AxisPinnedRemoteResponse {
    try response(["device":["id":actor,"name":label,"role":role],"sessions":[],"actions":[],"events":[["seq":eventSeq]],"sequence":seq,
                  "serverTime":serverTime,"workbench":["mode":"scripted-demo","modelCalls":0,"projects":[["id":"p-1"]],
                    "sessions":[["id":"s-1","projectId":"p-1"],["id":"s-2","projectId":"p-1"]],"selectedSessionId":selected,
                    "messages":[["sessionId":messageSession,"seq":1]],"actions":[]]])
}
private final class Clock:@unchecked Sendable {var wall=at,up:TimeInterval=1}
private final class Fake:AxisNativeEnrollmentRequesting,@unchecked Sendable {
    struct Call {let path:String;let method:String;let body:Data?;let bearer:String?;let timeout:TimeInterval}
    var responses:[AxisPinnedRemoteResponse]=[],calls:[Call]=[],closed=0
    var onRequest:((Int)->Void)?
    var pauseAt:Int?,entered:AsyncStream<Void>.Continuation?,gate:AsyncStream<Void>?
    func request(method:String,path:String,body:Data?,bearer:String?,timeout:TimeInterval)async throws->AxisPinnedRemoteResponse {
        calls.append(Call(path:path,method:method,body:body,bearer:bearer,timeout:timeout));onRequest?(calls.count)
        if pauseAt==calls.count {entered?.yield(());if let gate {for await _ in gate {break}}}
        guard !responses.isEmpty else{throw Failure.invalid};return responses.removeFirst()
    }
    func close(){closed+=1}
}
private func make(_ r:AxisNativeEnrollmentReceipt,_ f:Fake,_ c:Clock=Clock())->AxisNativeVerifiedActorState{
    AxisNativeVerifiedActorState(receipt:r,transport:f,wallClock:{c.wall},uptime:{c.up})
}
private func full(_ r:AxisNativeEnrollmentReceipt,_ snapshot:AxisPinnedRemoteResponse?=nil)throws->[AxisPinnedRemoteResponse] {
    try [health(),identity(r),snapshot ?? state(),health(),identity(r)]
}
@main private struct Test {
    static func main()async throws {
        let r=try receipt(),f=Fake();f.responses=try full(r);let verifier=make(r,f)
        let verified=try await verifier.verify(selectedSession:"s-1")
        try check(verified.actorId==r.actorId && verified.scope==r.scope && verified.name==r.name && verified.serverTime==at)
        try check(f.calls.map(\.path)==["/api/health","/api/remote/identity","/api/state?sessionId=s-1","/api/health","/api/remote/identity"])
        try check(f.calls.allSatisfy{$0.method=="GET" && $0.body==nil} && f.calls.compactMap(\.bearer)==[token] && f.closed==1)
        try await reject(.stateDenied){_ = try await verifier.verify()}
        // Even exact new fixture advertisement cannot authorize an ordinary
        // workbench state read or disclose an existing bearer.
        let onlyHealth=try response(["ok":true,"transport":"synthetic-remote-tls-v2","capabilities":["enrollment-v2","credential-renewal-v1","credential-only-v1"]])
        let credentialOnly=Fake();credentialOnly.responses=[onlyHealth]
        try await reject(.capabilityDenied){_ = try await make(r,credentialOnly).verify()}
        try check(credentialOnly.calls.map(\.path)==["/api/health"] && credentialOnly.calls.compactMap(\.bearer).isEmpty && credentialOnly.closed==1)
        let renewalHealth=try response(["ok":true,"transport":"synthetic-remote-tls-v2","capabilities":["history-v1","enrollment-v2","credential-renewal-v1"]])
        let newReceipt=AxisNativeEnrollmentReceipt(scope:r.scope,actorId:r.actorId,name:r.name,bearer:r.bearer,
                            createdAt:r.createdAt,credentialIssuedAt:r.credentialIssuedAt,expiresAt:r.expiresAt,capabilityProfile:.renewal)
        let newHost=Fake();newHost.responses=try [renewalHealth,identity(r),state(),renewalHealth,identity(r)]
        try check(try await make(newReceipt,newHost).verify().actorId==r.actorId)
        let wrongProfile=Fake();wrongProfile.responses=try [health()]
        try await reject(.capabilityDenied){_ = try await make(newReceipt,wrongProfile).verify()}
        try check(wrongProfile.calls.compactMap(\.bearer).isEmpty)
        let switched=Fake();switched.responses=try [renewalHealth,identity(r),state(),health()]
        try await reject(.capabilityDenied){_ = try await make(newReceipt,switched).verify()}
        try check(switched.calls.compactMap(\.bearer)==[token])
        print("PASS: renewable host verified actor state, receipt and in-flight capability profile downgrade rejected")
        print("PASS: exact actor evidence after public and authenticated read checks, one shot")

        for bad in try [receipt(bearer:"invalid"),receipt(actor:"wrong"),receipt(expires:at+1)]{
            let ff=Fake();try await reject(.invalidReceipt){_ = try await make(bad,ff).verify()};try check(ff.calls.isEmpty && ff.closed==1)
        }
        for (responses,error) in try [
            ([health(1)],AxisVerifiedActorFailure.capabilityDenied),
            ([health(),identity(r,journal:String(repeating:"d",count:64))],.scopeDenied),
            ([health(),identity(r),response(["error":"denied"],status:401)],.remoteDenied),
            (full(r,state(actor:"remote-aabbccdd-1111-4111-8111-123456789abd")),.actorDenied),
            (full(r,state(label:"Synthetic e\u{301} 手机")),.actorDenied),
            (full(r,state(role:"admin")),.actorDenied),
            (full(r,state(selected:"s-2",messageSession:"s-2")),.stateDenied),
            (full(r,state(messageSession:"s-2")),.stateDenied),
            (full(r,state(eventSeq:2)),.stateDenied),
            (full(r,state(serverTime:at+1)),.expired),
            (full(r,state(serverTime:at-1)),.expired),
            ([health(),identity(r),state(),health(),identity(r,journal:String(repeating:"d",count:64))],.scopeDenied)
        ]{
            let ff=Fake();ff.responses=responses;try await reject(error){_ = try await make(r,ff).verify(selectedSession:"s-1")}
            try check(ff.closed==1 && ff.calls.compactMap(\.bearer).count<=1)
        }
        let duplicate=Fake();duplicate.responses=try [health(),identity(r),AxisPinnedRemoteResponse(status:200,body:Data(#"{"device":{"id":"one","\u0069d":"two"}}"#.utf8))]
        try await reject(.stateDenied){_ = try await make(r,duplicate).verify()}
        let strict=try AxisEnrollmentJSON.decode(Data(#"{"value":"synthetic"}"#.utf8),maxBytes:1024*1024)
        try check(strict["value"] as? String=="synthetic")
        print("PASS: exact byte-level name, role/scope/session/sequence, expiry, duplicate-key rejection")

        let c=Clock(),timed=Fake();timed.responses=try full(r);timed.onRequest={count in if count==1{c.up=20}}
        try await reject(.deadline){_ = try await make(r,timed,c).verify(timeout:7)}
        try check(timed.calls.count==1 && timed.calls.compactMap(\.bearer).isEmpty)
        let c2=Clock(),expired=Fake();expired.responses=try full(r);expired.onRequest={count in if count==2{c2.wall=at+86_400_000}}
        try await reject(.expired){_ = try await make(r,expired,c2).verify()}
        try check(expired.calls.compactMap(\.bearer).isEmpty)
        let delayed=Fake();delayed.responses=try full(r);delayed.pauseAt=3
        let entered=AsyncStream<Void>.makeStream(),gate=AsyncStream<Void>.makeStream()
        delayed.entered=entered.continuation;delayed.gate=gate.stream
        let v=make(r,delayed),pending=Task{try await v.verify()}
        var iterator=entered.stream.makeAsyncIterator();_ = await iterator.next()
        await v.close();gate.continuation.yield(());gate.continuation.finish()
        try await reject(.cancelled){_ = try await pending.value}
        try check(delayed.calls.count==3 && delayed.closed==1)
        print("PASS: cumulative deadline, expiry before bearer, cancellation discards late state")
    }
}
