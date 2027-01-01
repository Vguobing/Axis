// Product V2 native read-only workspace. Bearer stays in native vault and is
// reloaded from the exact selected key+generation only after public pin checks.
// No arbitrary path/method, request retry, write operation, or fallback.
import Foundation
import CoreFoundation

enum AxisV2WorkbenchFailure:String,Error {case invalidInput,closed,selectionDenied,clockDenied,scopeDenied,actorDenied,remoteDenied,stateDenied,staleState}
enum AxisV2WorkbenchRead:Sendable {
    case state(String?)
    case history(String,Int64,Int)
    var session:String? {switch self{case .state(let s):return s;case .history(let s,_,_):return s}}
}
struct AxisV2WorkbenchReadResult {
    let selected:AxisV2SelectedLocator
    let body:[String:Any]
    let sequence:Int64,serverTime:Int64,observedGeneration:Int64
    let selectedSession:String?
    let nextBeforeSeq:Int64?
}

@MainActor final class AxisV2WorkbenchReadCoordinator {
    private let selected:AxisV2SelectedLocator,selection:any AxisV2SelectionStoring,vault:AxisV2CredentialVault
    private let transport:any AxisNativeEnrollmentRequesting
    private let available:()->Bool,clock:()->Int64,uptime:()->TimeInterval
    private var used=false,lastClock:Int64 = -1,lastUptime:TimeInterval = -1
    convenience init(selected:AxisV2SelectedLocator,selection:any AxisV2SelectionStoring,vault:AxisV2CredentialVault,available:@escaping ()->Bool){
        self.init(selected:selected,selection:selection,vault:vault,transport:AxisPinnedRemoteTransport(scope:selected.locator.scope,lane:.workbenchReadV2),
            available:available,clock:{Int64(Date().timeIntervalSince1970*1000)},uptime:{ProcessInfo.processInfo.systemUptime})
    }
    init(selected:AxisV2SelectedLocator,selection:any AxisV2SelectionStoring,vault:AxisV2CredentialVault,
         transport:any AxisNativeEnrollmentRequesting,available:@escaping ()->Bool,clock:@escaping ()->Int64,uptime:@escaping ()->TimeInterval){
        self.selected=selected;self.selection=selection;self.vault=vault;self.transport=transport
        self.available=available;self.clock=clock;self.uptime=uptime
    }
    nonisolated static func integer(_ v:Any?)->Int64?{
        guard let n=v as? NSNumber,CFGetTypeID(n) != CFBooleanGetTypeID(),
              ["c","s","i","l","q","C","S","I","L","Q"].contains(String(cString:n.objCType)),
              (0...9_007_199_254_740_991).contains(n.int64Value) else{return nil};return n.int64Value
    }
    nonisolated static func identifier(_ v:Any?)->String?{
        guard let s=v as? String,(1...128).contains(s.utf8.count),s.utf8.allSatisfy({(48...57).contains($0)||(65...90).contains($0)||(97...122).contains($0)||$0==45}) else{return nil};return s
    }
    private func now()throws->Int64 {
        guard available(),!Task.isCancelled else{throw AxisV2WorkbenchFailure.closed}
        let t=clock();guard t>=lastClock,t>=selected.locator.credentialIssuedAt,t<selected.expiresAt else{throw AxisV2WorkbenchFailure.clockDenied}
        lastClock=t;return t
    }
    private func monotonic()throws->TimeInterval{
        let t=uptime();guard t.isFinite,t>=0,t>=lastUptime else{throw AxisV2WorkbenchFailure.clockDenied};lastUptime=t;return t
    }
    private func remaining(_ deadline:TimeInterval)throws->TimeInterval{
        _=try now();let t=deadline-(try monotonic());guard t>0,t<=30 else{throw AxisV2WorkbenchFailure.clockDenied};return t
    }
    private func current()throws{
        guard try selection.load()==selected else{throw AxisV2WorkbenchFailure.selectionDenied}
    }
    private func get(_ path:String,bearer:String?=nil,deadline:TimeInterval)async throws->AxisPinnedRemoteResponse{
        try current();let r=try await transport.request(method:"GET",path:path,body:nil,bearer:bearer,timeout:remaining(deadline))
        _=try remaining(deadline);try current();guard r.status==200 else{throw AxisV2WorkbenchFailure.remoteDenied};return r
    }
    private func publicCheck(_ deadline:TimeInterval)async throws{
        let health=try AxisEnrollmentJSON.decode(try await get("/api/health",deadline:deadline).body)
        guard Set(health.keys)==["ok","transport","capabilities"],let ok=health["ok"] as? NSNumber,CFGetTypeID(ok)==CFBooleanGetTypeID(),ok.boolValue,
              health["transport"] as? String=="synthetic-remote-tls-v2",AxisV2CapabilityProfile(health["capabilities"]) == .renewal else{throw AxisV2WorkbenchFailure.scopeDenied}
        let id=try AxisEnrollmentJSON.decode(try await get("/api/remote/identity",deadline:deadline).body),s=selected.locator.scope
        guard Set(id.keys)==["runtimeId","journalId","tlsFingerprint"],id["runtimeId"] as? String==s.runtimeId,
              id["journalId"] as? String==s.journalId,id["tlsFingerprint"] as? String==s.tlsFingerprint else{throw AxisV2WorkbenchFailure.scopeDenied}
    }
    private func credential(_ record:AxisV2CredentialRecord,_ deadline:TimeInterval)async throws->Int64{
        let d=try AxisEnrollmentJSON.decode(try await get("/api/remote/credential-v1",bearer:record.bearer,deadline:deadline).body)
        guard Set(d.keys)==["v","actor","credentialIssuedAt","expiresAt","generation"],Self.integer(d["v"])==1,
              d["actor"] as? String==record.actorId,Self.integer(d["credentialIssuedAt"])==record.credentialIssuedAt,
              Self.integer(d["expiresAt"])==record.expiresAt,let g=Self.integer(d["generation"]),g>0,
              record.generation.map({$0==g}) ?? true else{throw AxisV2WorkbenchFailure.actorDenied};return g
    }
    static func messages(_ value:Any?,session:String,limit:Int,before:Int64?=nil)throws->[[String:Any]]{
        guard let rows=value as? [[String:Any]],rows.count<=limit else{throw AxisV2WorkbenchFailure.stateDenied}
        var prev:Int64=0,ids=Set<String>()
        for r in rows{
            guard Set(r.keys)==["seq","id","sessionId","role","body","createdAt","actionId"],r["sessionId"] as? String==session,
              let seq=integer(r["seq"]),seq>prev,before.map({seq<$0}) ?? true,let id=identifier(r["id"]),ids.insert(id).inserted,
              let role=r["role"] as? String,["user","assistant","system"].contains(role),let body=r["body"] as? String,body.utf16.count<=2000,
              let time=integer(r["createdAt"]),time<=8_640_000_000_000_000,r["actionId"] is NSNull || identifier(r["actionId"]) != nil else{throw AxisV2WorkbenchFailure.stateDenied}
            prev=seq
        };return rows
    }
    // Do not forward arbitrary nested data (e.g. newly added host metadata or
    // credentials) through the Flutter channel. Every non-message record has
    // the current exact host schema and only bounded scalar values.
    private static func checkedRows(_ value:Any?,keys:Set<String>,nullable:Set<String>=[])throws{
        guard let rows=value as? [[String:Any]] else{throw AxisV2WorkbenchFailure.stateDenied}
        for row in rows{
            guard Set(row.keys)==keys else{throw AxisV2WorkbenchFailure.stateDenied}
            for (key,value) in row {
                if value is NSNull{guard nullable.contains(key) else{throw AxisV2WorkbenchFailure.stateDenied}}
                else if let text=value as? String{guard text.utf8.count<=16_384 else{throw AxisV2WorkbenchFailure.stateDenied}}
                else if integer(value)==nil{throw AxisV2WorkbenchFailure.stateDenied}
            }
        }
    }
    private static func checkedSnapshotRows(_ state:[String:Any],_ workbench:[String:Any])throws{
        let actionKeys:Set<String>=["id","sessionId","kind","title","description","revision","digest","status","createdAt","decidedAt","decidedBy","effectCount"]
        let actionNulls:Set<String>=["decidedAt","decidedBy"]
        try checkedRows(state["sessions"],keys:["id","title","createdAt"])
        try checkedRows(state["actions"],keys:actionKeys,nullable:actionNulls)
        try checkedRows(state["events"],keys:["seq","kind","actionId","actor","at","detail"],nullable:["actionId"])
        try checkedRows(workbench["projects"],keys:["id","name","createdAt"])
        try checkedRows(workbench["sessions"],keys:["id","title","projectId","updatedAt","messageCount","pendingCount"])
        try checkedRows(workbench["actions"],keys:actionKeys,nullable:actionNulls)
    }
    private static func validateHistory(_ data:[String:Any],session:String,before:Int64,limit:Int)throws->Int64?{
        guard Set(data.keys)==["sessionId","messages","hasMore","nextBeforeSeq"],data["sessionId"] as? String==session,
              let more=data["hasMore"] as? NSNumber,CFGetTypeID(more)==CFBooleanGetTypeID() else{throw AxisV2WorkbenchFailure.stateDenied}
        let rows=try messages(data["messages"],session:session,limit:limit,before:before)
        if more.boolValue{guard rows.count==limit,let cursor=integer(data["nextBeforeSeq"]),cursor==integer(rows.first?["seq"]) else{throw AxisV2WorkbenchFailure.stateDenied};return cursor}
        guard data["nextBeforeSeq"] is NSNull else{throw AxisV2WorkbenchFailure.stateDenied};return nil
    }
    // Only the exact host-verified read body is returned. Read state before
    // history too, so that the requested session/actor and sequence are fresh.
    func read(_ request:AxisV2WorkbenchRead,minimumSequence:Int64=0,minimumServerTime:Int64=0,expectedGeneration:Int64?=nil,timeout:TimeInterval=20)async throws->AxisV2WorkbenchReadResult{
        guard !used,timeout.isFinite,timeout>0,timeout<=30 else{throw AxisV2WorkbenchFailure.invalidInput}
        used=true;defer{transport.close()}
        guard request.session==nil || Self.identifier(request.session) != nil else{throw AxisV2WorkbenchFailure.invalidInput}
        if case .history(_,let before,let limit)=request{guard (1...9_007_199_254_740_991).contains(before),(1...50).contains(limit) else{throw AxisV2WorkbenchFailure.invalidInput}}
        let deadline=try monotonic()+timeout
        do{
            try await publicCheck(deadline)
            let record=try vault.loadSelected(selected.locator)
            let gen=try await credential(record,deadline)
            guard expectedGeneration==nil || gen==expectedGeneration else{throw AxisV2WorkbenchFailure.actorDenied}
            let proof=AxisNativeEnrollmentReceipt(scope:record.scope,actorId:record.actorId,name:selected.name,bearer:record.bearer,createdAt:record.actorCreatedAt,
                credentialIssuedAt:record.credentialIssuedAt,expiresAt:record.expiresAt,capabilityProfile:.renewal)
            let path=request.session.map{"/api/state?sessionId="+$0} ?? "/api/state"
            let (_,serverTime,state)=try AxisNativeVerifiedActorState.parseSnapshot(try await get(path,bearer:record.bearer,deadline:deadline),selectedSession:request.session,receipt:proof)
            guard let seq=Self.integer(state["sequence"]),seq>=minimumSequence,serverTime>=minimumServerTime,
                  record.credentialIssuedAt<=serverTime,serverTime <= (try now()),(try now())-serverTime<=30_000,
                  let w=state["workbench"] as? [String:Any] else{throw AxisV2WorkbenchFailure.staleState}
            try Self.checkedSnapshotRows(state,w)
            let selectedSession=Self.identifier(w["selectedSessionId"])
            let currentMessages=try selectedSession.map{try Self.messages(w["messages"],session:$0,limit:100)} ?? []
            var cursor=Self.integer(currentMessages.first?["seq"]),body=state
            if case .history(let session,let before,let limit)=request{
                let r=try await get("/api/sessions/\(session)/history?beforeSeq=\(before)&limit=\(limit)",bearer:record.bearer,deadline:deadline)
                body=try AxisEnrollmentJSON.decode(r.body,maxBytes:1024*1024);cursor=try Self.validateHistory(body,session:session,before:before,limit:limit)
            }
            try await publicCheck(deadline)
            guard try await credential(record,deadline)==gen,try vault.loadSelected(selected.locator)==record else{throw AxisV2WorkbenchFailure.actorDenied}
            try current();_ = try remaining(deadline)
            guard try now()-serverTime<=30_000 else{throw AxisV2WorkbenchFailure.staleState}
            return AxisV2WorkbenchReadResult(selected:selected,body:body,sequence:seq,serverTime:serverTime,observedGeneration:gen,selectedSession:selectedSession,nextBeforeSeq:cursor)
        }catch let e as AxisV2WorkbenchFailure{throw e}catch{throw AxisV2WorkbenchFailure.remoteDenied}
    }
}
