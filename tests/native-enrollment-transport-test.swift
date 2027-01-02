// Synthetic pure transport harness. No Keychain / real device / app UI.
import Foundation
import CryptoKit
private enum TestError: Error { case failed }
private func check(_ value: Bool, _ label: String) throws { if !value { print("FAIL: \(label)"); throw TestError.failed } }
private func reject(_ expected: AxisNativeEnrollmentFailure, _ op: () async throws -> Void) async throws {
    do { try await op() } catch let error as AxisNativeEnrollmentFailure { try check(error == expected, "expected \(expected), got \(error)"); return }
    throw TestError.failed
}
private func invalid(_ op: () async throws -> Void) async throws {
    do { try await op() } catch AxisPinnedRemoteError.invalidInput { return }
    throw TestError.failed
}
private let now: Int64 = 1_800_000_000_000
private let actorId = "remote-aabbccdd-1111-4111-8111-123456789abc"
private let prior = String(repeating: "A", count: 43)
private let token = axisEnrollmentBase64URL(Data(repeating: 2, count: 32))
private let label = "Synthetic 手机"
private func invitation(_ mode: AxisEnrollmentMode = .enroll, scope: AxisPinnedRemoteScope? = nil) throws -> AxisEnrollmentV2Invitation {
    try AxisEnrollmentV2Invitation(["v":2,"endpoint":scope?.endpoint ?? "https://192.168.1.9:8789",
      "tlsFingerprint":scope?.tlsFingerprint ?? String(repeating:"a",count:64),"runtimeId":scope?.runtimeId ?? String(repeating:"b",count:64),
      "journalId":scope?.journalId ?? String(repeating:"c",count:64),"mode":mode.rawValue,"target":mode == .enroll ? NSNull() as Any : actorId,
      "code":String(repeating:"A",count:43),"expiresAt":now+300_000], allowTestLoopback: true)
}
private func proof(_ i: AxisEnrollmentV2Invitation, name: String = label) throws -> AxisEnrollmentV2Proof {
    let key=P256.Signing.PrivateKey(),pub=axisEnrollmentBase64URL(key.publicKey.x963Representation)
    let signed=try key.signature(for: AxisEnrollmentTranscript.bytes(invitation:i,publicKey:pub,name:name)).rawRepresentation
    return AxisEnrollmentV2Proof(invitation:i,publicKey:pub,signature:axisEnrollmentBase64URL(signed),name:name)
}
private func approval(_ i: AxisEnrollmentV2Invitation, name: String = label) throws -> AxisEnrollmentApproval {
    try AxisEnrollmentApproval(invitation:i,name:name,verifiedScope:i.scope,confirmed:true,permitNewKey:true)
}
private func encode(_ body:[String:Any]) throws -> Data { try JSONSerialization.data(withJSONObject:body) }
private func response(_ body: [String:Any], code:Int=200) throws -> AxisPinnedRemoteResponse { AxisPinnedRemoteResponse(status:code,body:try encode(body)) }
private func health() throws -> AxisPinnedRemoteResponse { try response(["ok":true,"transport":"synthetic-remote-tls-v2","capabilities":["history-v1","enrollment-v2"]]) }
private func identity(_ i: AxisEnrollmentV2Invitation) throws -> AxisPinnedRemoteResponse { try response(["runtimeId":i.scope.runtimeId,"journalId":i.scope.journalId,"tlsFingerprint":i.scope.tlsFingerprint]) }
private func paired(_ i: AxisEnrollmentV2Invitation, wrongActor:Bool=false) throws -> AxisPinnedRemoteResponse {
    try response(["device":["id":wrongActor ? "remote-00112233-1111-4111-8111-123456789abc":actorId,"name":label,"role":"approver","createdAt":i.mode == .enroll ? now : now-1000,"expiresAt":now+86_400_000,"revokedAt":NSNull()],"credentialIssuedAt":now,"token":token],code:201)
}
private final class Fake: AxisNativeEnrollmentRequesting,@unchecked Sendable {
    struct Call { let method:String;let path:String;let body:Data?;let bearer:String?;let timeout:TimeInterval }
    var responses=[AxisPinnedRemoteResponse](),calls=[Call](),closed=0, failAt:Int?, onRequest:((Int)->Void)?
    var pauseAt:Int?, entered:AsyncStream<Void>.Continuation?, gate:AsyncStream<Void>?
    func request(method:String,path:String,body:Data?,bearer:String?,timeout:TimeInterval) async throws -> AxisPinnedRemoteResponse {
        calls.append(Call(method:method,path:path,body:body,bearer:bearer,timeout:timeout));onRequest?(calls.count)
        if pauseAt == calls.count { entered?.yield(()); if let gate { for await _ in gate { break } } }
        if failAt==calls.count { throw AxisPinnedRemoteError.networkDenied }
        guard !responses.isEmpty else { throw TestError.failed }; return responses.removeFirst()
    }
    func close(){closed+=1}
}
private final class Time: @unchecked Sendable { var wall=now, up:TimeInterval=10 }
private func session(_ i:AxisEnrollmentV2Invitation,_ f:Fake,_ time:Time=Time()) -> AxisNativeEnrollmentTransport {
    AxisNativeEnrollmentTransport(invitation:i,transport:f,wallClock:{time.wall},uptime:{time.up})
}
@main private struct Tests {
    static func main() async throws {
        let loop = try AxisPinnedRemoteScope(endpoint:"https://127.0.0.1:8789",tlsFingerprint:String(repeating:"a",count:64),runtimeId:String(repeating:"b",count:64),journalId:String(repeating:"c",count:64),allowTestLoopback:true)
        let loopInvitation=try invitation(scope:loop)
        let exact=["enrollment-v2","credential-renewal-v1","credential-only-v1"]
        let info:[String:Any]=["ok":true,"transport":"synthetic-remote-tls-v2","capabilities":exact]
        let fixtureHealth=try response(info),fixtureIdentity=try identity(loopInvitation)
        let ordinary=Fake();ordinary.responses=[fixtureHealth,fixtureIdentity]
        try await reject(.capabilityDenied){_ = try await session(loopInvitation,ordinary).prepare()}
        try check(ordinary.calls.count==1 && ordinary.calls[0].method=="GET" && ordinary.calls[0].bearer==nil && ordinary.calls[0].body==nil,"ordinary session cannot consume credential-only profile")
        try check(AxisV2CapabilityProfile(exact)==nil,"ordinary capability parser remains closed")
        let observation=try AxisCredentialOnlyV2FixtureObservation(nativeVerifiedScope:loop,health:fixtureHealth,identity:fixtureIdentity)
        try check(observation.scope==loop && observation.enrollmentAdvertised && observation.renewalAdvertised && !observation.historyAdvertised,"exact credential-only fixture observation")
        let wrongProfiles:[[Any]]=[["history-v1","enrollment-v2","credential-renewal-v1"],["history-v1"]+exact,["credential-renewal-v1","enrollment-v2","credential-only-v1"],["enrollment-v2","credential-renewal-v1"],["enrollment-v2","credential-renewal-v1","credential-only-v1","unknown"],["enrollment-v2","enrollment-v2","credential-only-v1"],["enrollment-v2","credential-renewal-v1",1]]
        for caps in wrongProfiles {
            try await reject(.capabilityDenied){_ = try AxisCredentialOnlyV2FixtureObservation(nativeVerifiedScope:loop,health:response(["ok":true,"transport":"synthetic-remote-tls-v2","capabilities":caps]),identity:fixtureIdentity)}
        }
        for bad in [try response(info,code:201),try response(["ok":1,"transport":"synthetic-remote-tls-v2","capabilities":exact]),try response(info.merging(["token":"never"],uniquingKeysWith:{a,_ in a})),try response(["ok":true,"transport":"synthetic-remote-tls-v1","capabilities":exact])] {
            try await reject(.capabilityDenied){_ = try AxisCredentialOnlyV2FixtureObservation(nativeVerifiedScope:loop,health:bad,identity:fixtureIdentity)}
        }
        let repeated=AxisPinnedRemoteResponse(status:200,body:Data(#"{"ok":true,"ok":true,"transport":"synthetic-remote-tls-v2","capabilities":["enrollment-v2","credential-renewal-v1","credential-only-v1"]}"#.utf8))
        try await reject(.capabilityDenied){_ = try AxisCredentialOnlyV2FixtureObservation(nativeVerifiedScope:loop,health:repeated,identity:fixtureIdentity)}
        try await reject(.scopeDenied){_ = try AxisCredentialOnlyV2FixtureObservation(nativeVerifiedScope:invitation().scope,health:fixtureHealth,identity:fixtureIdentity)}
        for bad in [try response(["runtimeId":loop.runtimeId,"journalId":String(repeating:"d",count:64),"tlsFingerprint":loop.tlsFingerprint]),try response(["runtimeId":loop.runtimeId,"journalId":loop.journalId,"tlsFingerprint":loop.tlsFingerprint,"extra":true]),AxisPinnedRemoteResponse(status:403,body:fixtureIdentity.body)]{
            try await reject(.scopeDenied){_ = try AxisCredentialOnlyV2FixtureObservation(nativeVerifiedScope:loop,health:fixtureHealth,identity:bad)}
        }
        print("PASS: exact loopback credential-only fixture observation; ordinary enrollment and workbench admission unchanged")
        let i=try invitation(), p=try proof(i), a=try approval(i), f=Fake()
        f.responses=try [health(),identity(i),health(),identity(i),paired(i)]
        let s=session(i,f)
        try await reject(.stateDenied){_ = try await s.submit(proof:p,approval:a)}
        let verified=try await s.prepare();try check(verified==i.scope,"prepare scope")
        let receipt=try await s.submit(proof:p,approval:a)
        try check(receipt.actorId==actorId && receipt.bearer==token && receipt.createdAt==receipt.credentialIssuedAt,"exact receipt")
        try check(f.calls.map(\.path)==["/api/health","/api/remote/identity","/api/health","/api/remote/identity","/api/remote/pair-v2"],"fresh preflight once")
        try check(f.calls.dropLast().allSatisfy{$0.method=="GET" && $0.bearer==nil && $0.body==nil} && f.calls.last?.bearer==nil,"no bearer/secret preflight or enroll")
        try await reject(.stateDenied){_ = try await s.submit(proof:p,approval:a)}
        try check(f.calls.count==5 && f.closed==1,"no replay")
        for mode in [AxisEnrollmentMode.rotate,.bindLegacy] {
            let j=try invitation(mode),pp=try proof(j),aa=try approval(j), ff=Fake()
            ff.responses=try [health(),identity(j),health(),identity(j),paired(j)]
            let ss=session(j,ff);_ = try await ss.prepare()
            let legacy=mode == .bindLegacy ? try AxisLegacyEnrollmentAuthorization(scope:j.scope,actorId:actorId,bearer:prior,createdAt:now-1000,expiresAt:now-1000+86_400_000):nil
            let r=try await ss.submit(proof:pp,approval:aa,legacy:legacy)
            try check(r.actorId==actorId && r.createdAt==now-1000 && r.credentialIssuedAt==now,"stable actor creation")
            try check(ff.calls.last?.path == (mode == .bindLegacy ? "/api/remote/bind-legacy-v2":"/api/remote/pair-v2") && ff.calls.last?.bearer==legacy?.bearer,"exact mode + bearer")
        }
        let renewalHealth=try response(["ok":true,"transport":"synthetic-remote-tls-v2","capabilities":["history-v1","enrollment-v2","credential-renewal-v1"]])
        let newHost=Fake();newHost.responses=try [renewalHealth,identity(i),renewalHealth,identity(i),paired(i)]
        let newSession=session(i,newHost);_ = try await newSession.prepare()
        let newReceipt=try await newSession.submit(proof:p,approval:a)
        try check(newReceipt.capabilityProfile == .renewal,"renewal-capable host can initially enroll")
        let profileChanged=Fake();profileChanged.responses=try [renewalHealth,identity(i),health()]
        let profileSession=session(i,profileChanged);_ = try await profileSession.prepare()
        try await reject(.capabilityDenied){_ = try await profileSession.submit(proof:p,approval:a)}
        try check(profileChanged.calls.count==3 && profileChanged.calls.allSatisfy{$0.body==nil},"capability downgrade stops before POST")
        let future=Fake();future.responses=try [response(["ok":true,"transport":"synthetic-remote-tls-v2",
             "capabilities":["history-v1","enrollment-v2","credential-renewal-v1","unknown"]])]
        try await reject(.capabilityDenied){_ = try await session(i,future).prepare()}
        print("PASS: exact old/new V2 profile initial enrollment, profile switch and unknown denied before POST")
        print("PASS: explicit v2 health/identity, enroll/rotate/bind, one-shot, exact receipt")
        let downgrade=Fake();downgrade.responses=try [response(["ok":true,"transport":"synthetic-remote-tls-v1","capabilities":["history-v1"]])]
        try await reject(.capabilityDenied){_ = try await session(i,downgrade).prepare()}
        try check(downgrade.calls.count==1,"no downgrade")
        let duplicate=Fake();duplicate.responses=[AxisPinnedRemoteResponse(status:200,body:Data(#"{"ok":true,"transport":"synthetic-remote-tls-v2","\u0074ransport":"synthetic-remote-tls-v2","capabilities":["history-v1","enrollment-v2"]}"#.utf8))]
        try await reject(.scopeDenied){_ = try await session(i,duplicate).prepare()}
        let changed=Fake();changed.responses=try [health(),identity(i),health(),response(["runtimeId":i.scope.runtimeId,"journalId":String(repeating:"d",count:64),"tlsFingerprint":i.scope.tlsFingerprint])]
        let cs=session(i,changed);_ = try await cs.prepare();try await reject(.scopeDenied){_ = try await cs.submit(proof:p,approval:a)}
        try check(changed.calls.count==4 && changed.calls.allSatisfy{$0.body==nil},"scope changed no secret")
        let wrongProof=Fake();wrongProof.responses=try [health(),identity(i)]
        let ws=session(i,wrongProof);_ = try await ws.prepare()
        let tampered=AxisEnrollmentV2Proof(invitation:i,publicKey:p.publicKey,signature:p.signature,name:"Other")
        try await reject(.proofDenied){_ = try await ws.submit(proof:tampered,approval:approval(i,name:"Other"))}
        try check(wrongProof.calls.count==2,"signature validated locally")
        let bind=try invitation(.bindLegacy),bp=try proof(bind),ba=try approval(bind),bf=Fake();bf.responses=try [health(),identity(bind)]
        let bs=session(bind,bf);_ = try await bs.prepare()
        let wrongLegacy=try AxisLegacyEnrollmentAuthorization(scope:bind.scope,actorId:"remote-00112233-1111-4111-8111-123456789abc",bearer:prior,createdAt:now-1000,expiresAt:now-1000+86_400_000)
        try await reject(.legacyDenied){_ = try await bs.submit(proof:bp,approval:ba,legacy:wrongLegacy)}
        try check(bf.calls.count==2,"wrong legacy actor never sent")
        print("PASS: downgrade, duplicate keys, stale identity, invalid proof, wrong prior actor deny before POST")
        let timed=Fake(),t=Time();timed.responses=try [health(),identity(i)];timed.onRequest={_ in t.up+=1}
        try await reject(.deadline){_ = try await session(i,timed,t).prepare(timeout:0.9)}
        try check(timed.calls.count==1,"single cumulative deadline")
        let expired=Fake(),et=Time();expired.responses=try [health(),identity(i)];let es=session(i,expired,et);_ = try await es.prepare();et.wall=now+300_000
        try await reject(.expired){_ = try await es.submit(proof:p,approval:a)}
        for fail in [true,false] {
            let ff=Fake();ff.responses=try [health(),identity(i),health(),identity(i),response(["error":"unknown"],code:500)]
            if fail{ff.failAt=5}
            let ss=session(i,ff);_ = try await ss.prepare();try await reject(.outcomeUnknown){_ = try await ss.submit(proof:p,approval:a)}
            try await reject(.stateDenied){_ = try await ss.submit(proof:p,approval:a)}
            try check(ff.calls.count==5 && ff.closed==1,"unknown never retried")
        }
        // A deliberately late synthetic response after close is never
        // accepted as an enrollment receipt, even if the I/O ignored cancel.
        for phase in [1,5] {
            let ff=Fake();ff.responses=try [health(),identity(i),health(),identity(i),paired(i)]
            let entered=AsyncStream<Void>.makeStream(),gate=AsyncStream<Void>.makeStream()
            ff.pauseAt=phase;ff.entered=entered.continuation;ff.gate=gate.stream
            let ss=session(i,ff)
            if phase==5 {_ = try await ss.prepare()}
            let task=Task {
                if phase==1 {_ = try await ss.prepare()}
                else {_ = try await ss.submit(proof:p,approval:a)}
            }
            for await _ in entered.stream {break}
            await ss.close();gate.continuation.yield(());gate.continuation.finish();entered.continuation.finish()
            try await reject(phase==1 ? .cancelled:.outcomeUnknown){try await task.value}
            try check(ff.calls.count==phase,"late response after close cannot progress")
        }
        let ri=try invitation(.rotate),rp=try proof(ri),rf=Fake();rf.responses=try [health(),identity(ri),health(),identity(ri),paired(ri,wrongActor:true)]
        let rs=session(ri,rf);_ = try await rs.prepare();try await reject(.outcomeUnknown){_ = try await rs.submit(proof:rp,approval:approval(ri))}
        let v1=AxisPinnedRemoteTransport(scope:i.scope),v2=AxisPinnedRemoteTransport(scope:i.scope,lane:.enrollmentV2)
        let renewal=AxisPinnedRemoteTransport(scope:i.scope,lane:.credentialRenewalV1)
        defer{v1.close();v2.close();renewal.close()}
        let body=try encode(p.map)
        // All are rejected before any network operation, including private IP.
        for path in ["/api/remote/pair-v2","/api/remote/bind-legacy-v2"] {try await invalid{_ = try await v1.request(method:"POST",path:path,body:body)}}
        for path in ["/api/remote/pair","/api/remote/pair-v2/","/api/remote/pair-v2?x=1","/api/remote/pair%2Dv2","/api/actions/a/decisions"] {try await invalid{_ = try await v2.request(method:"POST",path:path,body:body)}}
        try await invalid{_ = try await v2.request(method:"POST",path:"/api/remote/pair-v2",body:body,bearer:prior)}
        try await invalid{_ = try await v2.request(method:"POST",path:"/api/remote/bind-legacy-v2",body:body)}
        try await invalid{_ = try await v2.request(method:"POST",path:"/api/remote/bind-legacy-v2",body:body,bearer:"bad")}
        try await invalid{_ = try await v2.request(method:"GET",path:"/api/state",bearer:prior)}
        for other in [v1,v2] {
            for path in ["/api/remote/renewal/challenge-v1","/api/remote/renewal/complete-v1"] {
                try await invalid{_ = try await other.request(method:"POST",path:path,body:body)}
            }
            try await invalid{_ = try await other.request(method:"GET",path:"/api/remote/credential-v1",bearer:prior)}
        }
        for path in ["/api/remote/pair","/api/remote/pair-v2","/api/remote/bind-legacy-v2","/api/remote/renewal/challenge-v1/",
                     "/api/remote/renewal/complete-v1?x=1","/api/actions/a/decisions","/api/recovery/lookup"] {
            try await invalid{_ = try await renewal.request(method:"POST",path:path,body:body)}
        }
        for path in ["/api/remote/renewal/challenge-v1","/api/remote/renewal/complete-v1"] {
            try await invalid{_ = try await renewal.request(method:"POST",path:path,body:body,bearer:prior)}
            try await invalid{_ = try await renewal.request(method:"GET",path:path)}
        }
        try await invalid{_ = try await renewal.request(method:"GET",path:"/api/remote/credential-v1")}
        try await invalid{_ = try await renewal.request(method:"GET",path:"/api/state",bearer:prior)}
        print("PASS: cumulative timeout, expiry, unknown no-retry, v1/v2/renewal lanes and bearer route grammar")
    }
}
