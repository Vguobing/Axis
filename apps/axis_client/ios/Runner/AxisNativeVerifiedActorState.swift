// ADR0010 isolated trusted native enrollment receipt -> actor-state evidence.
// No app registration, storage, pairing, mutation or fallback. The real
// initializer owns a dedicated pinned read-only lane; injected transport is
// for trusted fixtures only. Evidence remains time-bound, not authorization
// to skip a future state check.
import Foundation
import CoreFoundation

enum AxisVerifiedActorFailure: String, Error, Equatable {
    case invalidReceipt, stateDenied, expired, deadline, cancelled
    case capabilityDenied, scopeDenied, actorDenied, remoteDenied, unavailable
}
private func actorStateMatch(_ pattern:String,_ value:String)->Bool {
    let range=NSRange(value.startIndex...,in:value)
    guard let regex=try? NSRegularExpression(pattern:pattern),let match=regex.firstMatch(in:value,range:range) else{return false}
    return match.range == range
}
private func actorStateInt(_ value:Any?)->Int64? {
    guard let n=value as? NSNumber,CFGetTypeID(n) != CFBooleanGetTypeID(),
          ["c","s","i","l","q","C","S","I","L","Q"].contains(String(cString:n.objCType)),
          (0...9_007_199_254_740_991).contains(n.int64Value) else{return nil}
    return n.int64Value
}
private func actorStateID(_ value:Any?)->String? {
    guard let s=value as? String, actorStateMatch("[a-zA-Z0-9-]{1,128}",s) else{return nil}
    return s
}
private func actorStateRows(_ value:Any?,max:Int)->[[String:Any]]? {
    guard let rows=value as? [[String:Any]],rows.count<=max else{return nil}
    return rows
}

actor AxisNativeVerifiedActorState {
    private enum Phase {case idle,checking,terminal}
    private let receipt:AxisNativeEnrollmentReceipt
    private let transport:any AxisNativeEnrollmentRequesting
    private let wallClock:@Sendable ()->Int64
    private let uptime:@Sendable ()->TimeInterval
    private var phase:Phase = .idle
    private var capabilityProfile:AxisV2CapabilityProfile?
    private var lastNow:Int64 = -1
    private var lastUptime:TimeInterval = -1

    init(receipt:AxisNativeEnrollmentReceipt) {
        self.receipt=receipt
        self.transport=AxisPinnedRemoteTransport(scope:receipt.scope,lane:.authenticatedReadV2)
        self.wallClock={Int64(Date().timeIntervalSince1970*1000)}
        self.uptime={ProcessInfo.processInfo.systemUptime}
    }
    init(receipt:AxisNativeEnrollmentReceipt,transport:any AxisNativeEnrollmentRequesting,
         wallClock:@escaping @Sendable ()->Int64,uptime:@escaping @Sendable ()->TimeInterval) {
        self.receipt=receipt;self.transport=transport;self.wallClock=wallClock;self.uptime=uptime
    }
    private func validateReceipt() throws {
        let r=receipt
        guard actorStateMatch("remote-[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}",r.actorId),
              actorStateMatch("[A-Za-z0-9_-]{43}",r.bearer),
              let bytes=Data(base64Encoded:r.bearer.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")+"="),
              bytes.count==32,axisEnrollmentBase64URL(bytes)==r.bearer,
              (0...AxisEnrollmentV2Invitation.maxTime).contains(r.createdAt),
              (r.createdAt...AxisEnrollmentV2Invitation.maxTime).contains(r.credentialIssuedAt),
              r.expiresAt==r.credentialIssuedAt+86_400_000 else{throw AxisVerifiedActorFailure.invalidReceipt}
        do{try AxisEnrollmentTranscript.validateName(r.name)}catch{throw AxisVerifiedActorFailure.invalidReceipt}
    }
    private func now() throws ->Int64 {
        let t=wallClock()
        guard (0...9_007_199_254_740_991).contains(t),t>=lastNow,
              receipt.credentialIssuedAt<=t,t<receipt.expiresAt else{throw AxisVerifiedActorFailure.expired}
        lastNow=t;return t
    }
    private func monotonic()throws->TimeInterval {
        let t=uptime()
        guard t.isFinite,t>=0,t>=lastUptime else{throw AxisVerifiedActorFailure.deadline}
        lastUptime=t;return t
    }
    private func remaining(_ deadline:TimeInterval)throws->TimeInterval {
        guard phase == .checking,!Task.isCancelled else{throw AxisVerifiedActorFailure.cancelled}
        let t=deadline-(try monotonic())
        guard t>0,t<=30 else{throw AxisVerifiedActorFailure.deadline}
        _ = try now()
        return t
    }
    private func end(){if phase != .terminal {phase = .terminal;transport.close()}}
    func close(){end()}

    private func get(_ path:String,deadline:TimeInterval,bearer:String?=nil)async throws->AxisPinnedRemoteResponse {
        let timeout=try remaining(deadline)
        let result:AxisPinnedRemoteResponse
        do{result=try await transport.request(method:"GET",path:path,body:nil,bearer:bearer,timeout:timeout)}
        catch{
            _ = try remaining(deadline)
            if let e=error as? AxisPinnedRemoteError,e == .deadline {throw AxisVerifiedActorFailure.deadline}
            throw AxisVerifiedActorFailure.unavailable
        }
        _ = try remaining(deadline)
        return result
    }
    private func preflight(_ deadline:TimeInterval)async throws {
        let health=try await get("/api/health",deadline:deadline)
        guard health.status==200,let h=try? AxisEnrollmentJSON.decode(health.body),
              Set(h.keys)==["ok","transport","capabilities"],
              let ok=h["ok"] as? NSNumber,CFGetTypeID(ok)==CFBooleanGetTypeID(),ok.boolValue,
              h["transport"] as? String=="synthetic-remote-tls-v2",
              let profile=AxisV2CapabilityProfile(h["capabilities"]),
              receipt.capabilityProfile==nil || receipt.capabilityProfile==profile,
              capabilityProfile==nil || capabilityProfile==profile else{throw AxisVerifiedActorFailure.capabilityDenied}
        capabilityProfile=profile
        let identity=try await get("/api/remote/identity",deadline:deadline)
        guard identity.status==200,let i=try? AxisEnrollmentJSON.decode(identity.body),
              Set(i.keys)==["runtimeId","journalId","tlsFingerprint"],
              i["runtimeId"] as? String==receipt.scope.runtimeId,
              i["journalId"] as? String==receipt.scope.journalId,
              i["tlsFingerprint"] as? String==receipt.scope.tlsFingerprint else{throw AxisVerifiedActorFailure.scopeDenied}
    }
    static func parseSnapshot(_ response:AxisPinnedRemoteResponse,selectedSession:String?,receipt:AxisNativeEnrollmentReceipt) throws ->([String:Any],Int64,[String:Any]) {
        guard response.status==200 else{throw AxisVerifiedActorFailure.remoteDenied}
        guard let d=try? AxisEnrollmentJSON.decode(response.body,maxBytes:1024*1024),
              Set(d.keys)==["device","sessions","actions","events","sequence","serverTime","workbench"],
              let sequence=actorStateInt(d["sequence"]),let serverTime=actorStateInt(d["serverTime"]),
              actorStateRows(d["sessions"],max:100) != nil,actorStateRows(d["actions"],max:200) != nil,
              let events=actorStateRows(d["events"],max:200),
              let w=d["workbench"] as? [String:Any],
              Set(w.keys)==["mode","modelCalls","projects","sessions","selectedSessionId","messages","actions"],
              w["mode"] as? String=="scripted-demo",actorStateInt(w["modelCalls"])==0,
              let projects=actorStateRows(w["projects"],max:50),let sessions=actorStateRows(w["sessions"],max:100),
              let messages=actorStateRows(w["messages"],max:100),let actions=actorStateRows(w["actions"],max:50)
        else{throw AxisVerifiedActorFailure.stateDenied}
        guard let device=d["device"] as? [String:Any],Set(device.keys)==["id","name","role"],
              device["id"] as? String==receipt.actorId,device["role"] as? String=="approver",
              let name=device["name"] as? String,Data(name.utf8)==Data(receipt.name.utf8)
        else{throw AxisVerifiedActorFailure.actorDenied}
        var projectIDs=Set<String>(),sessionIDs=Set<String>()
        for project in projects {
            guard let id=actorStateID(project["id"]),projectIDs.insert(id).inserted else{throw AxisVerifiedActorFailure.stateDenied}
        }
        for session in sessions {
            guard let id=actorStateID(session["id"]),let project=actorStateID(session["projectId"]),
                  projectIDs.contains(project),sessionIDs.insert(id).inserted else{throw AxisVerifiedActorFailure.stateDenied}
        }
        let selected=actorStateID(w["selectedSessionId"])
        guard selected != nil || (w["selectedSessionId"] is NSNull && sessionIDs.isEmpty),
              selected.map(sessionIDs.contains) ?? sessionIDs.isEmpty,
              selectedSession==nil || selected==selectedSession else{throw AxisVerifiedActorFailure.stateDenied}
        var previous:Int64=0
        for message in messages {
            guard let selected,message["sessionId"] as? String==selected,
                  let seq=actorStateInt(message["seq"]),seq>previous else{throw AxisVerifiedActorFailure.stateDenied}
            previous=seq
        }
        for action in actions {
            guard let selected,action["sessionId"] as? String==selected else{throw AxisVerifiedActorFailure.stateDenied}
        }
        previous=0
        for event in events {
            guard let seq=actorStateInt(event["seq"]),seq>previous,seq<=sequence else{throw AxisVerifiedActorFailure.stateDenied}
            previous=seq
        }
        guard previous==sequence else{throw AxisVerifiedActorFailure.stateDenied}
        return(device,serverTime,d)
    }

    // Explicit one-shot verification. Close in all outcomes; there is no
    // retry path and no evidence is published until postflight passes.
    func verify(selectedSession:String?=nil,timeout:TimeInterval=7)async throws->AxisV2VerifiedActorState {
        guard phase == .idle else{throw AxisVerifiedActorFailure.stateDenied}
        phase = .checking
        defer{end()}
        try validateReceipt()
        guard selectedSession==nil || actorStateID(selectedSession) != nil else{throw AxisVerifiedActorFailure.stateDenied}
        guard timeout.isFinite,timeout>0,timeout<=30 else{throw AxisVerifiedActorFailure.deadline}
        let deadline=try monotonic()+timeout
        try await preflight(deadline)
        let path=selectedSession.map{"/api/state?sessionId="+$0} ?? "/api/state"
        let response=try await get(path,deadline:deadline,bearer:receipt.bearer)
        let (device,serverTime,_)=try Self.parseSnapshot(response,selectedSession:selectedSession,receipt:receipt)
        try await preflight(deadline)
        _ = try remaining(deadline)
        let at=try now()
        guard receipt.credentialIssuedAt<=serverTime,serverTime<=at,serverTime<receipt.expiresAt,at-serverTime<=30_000 else{throw AxisVerifiedActorFailure.expired}
        do{return try AxisV2VerifiedActorState(verifiedScope:receipt.scope,requestedBearer:receipt.bearer,device:device,serverTime:serverTime)}
        catch{throw AxisVerifiedActorFailure.actorDenied}
    }
}
