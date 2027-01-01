// Read-only V2 saved-authorization verification. No workspace write route,
// token return, automatic renewal, fallback, or selector mutation.
import Foundation
import CoreFoundation

enum AxisV2ReconnectFailure:String,Error,Equatable {
    case expired, cancelled, selectionDenied, unverified
}

struct AxisV2ReconnectSummary:Sendable {
    let selected:AxisV2SelectedLocator
    let name:String
}

@MainActor final class AxisV2ReconnectCoordinator {
    private let selected:AxisV2SelectedLocator
    private let vault:AxisV2CredentialVault
    private let transport:any AxisNativeEnrollmentRequesting
    private let verifierFactory:(AxisNativeEnrollmentReceipt)->AxisNativeVerifiedActorState
    private let available:()->Bool,clock:()->Int64,uptime:()->TimeInterval
    private var used=false,lastClock:Int64 = -1,lastUptime:TimeInterval = -1
    convenience init(selected:AxisV2SelectedLocator,vault:AxisV2CredentialVault,available:@escaping ()->Bool){
        self.init(selected:selected,vault:vault,transport:AxisPinnedRemoteTransport(scope:selected.locator.scope,lane:.credentialRenewalV1),
                  verifierFactory:{AxisNativeVerifiedActorState(receipt:$0)},available:available,
                  clock:{Int64(Date().timeIntervalSince1970*1000)},uptime:{ProcessInfo.processInfo.systemUptime})
    }
    init(selected:AxisV2SelectedLocator,vault:AxisV2CredentialVault,transport:any AxisNativeEnrollmentRequesting,
         verifierFactory:@escaping (AxisNativeEnrollmentReceipt)->AxisNativeVerifiedActorState,available:@escaping ()->Bool,
         clock:@escaping ()->Int64,uptime:@escaping ()->TimeInterval){
        self.selected=selected;self.vault=vault;self.transport=transport;self.verifierFactory=verifierFactory
        self.available=available;self.clock=clock;self.uptime=uptime
    }
    private func now()throws->Int64{
        guard available(),!Task.isCancelled else{throw AxisV2ReconnectFailure.cancelled}
        let t=clock()
        guard t>=selected.locator.credentialIssuedAt,t>=lastClock,t<selected.expiresAt else{throw AxisV2ReconnectFailure.expired}
        lastClock=t;return t
    }
    private func monotonic()throws->TimeInterval{
        let t=uptime()
        guard t.isFinite,t>=0,t>=lastUptime else{throw AxisV2ReconnectFailure.unverified}
        lastUptime=t;return t
    }
    private func remaining(_ deadline:TimeInterval)throws->TimeInterval{
        _=try now()
        let t=deadline-(try monotonic())
        guard t>0,t<=30 else{throw AxisV2ReconnectFailure.unverified}
        return t
    }
    private func get(_ path:String,bearer:String?=nil,deadline:TimeInterval)async throws->[String:Any]{
        let r=try await transport.request(method:"GET",path:path,body:nil,bearer:bearer,timeout:remaining(deadline))
        _=try remaining(deadline)
        guard r.status==200 else{throw AxisV2ReconnectFailure.unverified}
        return try AxisEnrollmentJSON.decode(r.body)
    }
    private func preflight(_ deadline:TimeInterval)async throws->AxisV2CapabilityProfile{
        let m=try await get("/api/health",deadline:deadline)
        guard Set(m.keys)==["ok","transport","capabilities"],let ok=m["ok"] as? NSNumber,CFGetTypeID(ok)==CFBooleanGetTypeID(),ok.boolValue,
              m["transport"] as? String=="synthetic-remote-tls-v2",let profile=AxisV2CapabilityProfile(m["capabilities"]),
              selected.locator.generation==nil || profile == .renewal else{throw AxisV2ReconnectFailure.unverified}
        let s=selected.locator.scope,i=try await get("/api/remote/identity",deadline:deadline)
        guard Set(i.keys)==["runtimeId","journalId","tlsFingerprint"],i["runtimeId"] as? String==s.runtimeId,
              i["journalId"] as? String==s.journalId,i["tlsFingerprint"] as? String==s.tlsFingerprint else{throw AxisV2ReconnectFailure.unverified}
        return profile
    }
    private func integer(_ val:Any?)->Int64?{
        guard let n=val as? NSNumber,CFGetTypeID(n) != CFBooleanGetTypeID(),
              ["c","s","i","l","q","C","S","I","L","Q"].contains(String(cString:n.objCType)),
              (0...9_007_199_254_740_991).contains(n.int64Value) else{return nil}
        return n.int64Value
    }
    func verify(timeout:TimeInterval=20)async throws->AxisV2ReconnectSummary{
        guard !used,timeout.isFinite,timeout>0,timeout<=30 else{throw AxisV2ReconnectFailure.unverified}
        used=true;defer{transport.close()}
        let deadline=try monotonic()+timeout
        _=try remaining(deadline)
        // Public identity first, then exact local candidate. No secret leaves
        // the device until trusted capability and current actor are bound.
        do{
            let profile=try await preflight(deadline)
            let record:AxisV2CredentialRecord
            do{record=try vault.loadSelected(selected.locator)}catch let e as AxisV2CredentialFailure{
                throw e == .expired ? AxisV2ReconnectFailure.expired : AxisV2ReconnectFailure.selectionDenied
            }catch{throw AxisV2ReconnectFailure.selectionDenied}
            if profile == .renewal{
                let m=try await get("/api/remote/credential-v1",bearer:record.bearer,deadline:deadline)
                guard Set(m.keys)==["v","actor","credentialIssuedAt","expiresAt","generation"],integer(m["v"])==1,
                      m["actor"] as? String==record.actorId,integer(m["credentialIssuedAt"])==record.credentialIssuedAt,
                      integer(m["expiresAt"])==record.expiresAt,let gen=integer(m["generation"]),gen>0,
                      record.generation.map({$0==gen}) ?? true else{throw AxisV2ReconnectFailure.unverified}
                // Unknown local generation remains unknown; authenticated
                // status alone is not a new persisted locator/receipt.
            }
            let receipt=AxisNativeEnrollmentReceipt(scope:record.scope,actorId:record.actorId,name:selected.name,
                         bearer:record.bearer,createdAt:record.actorCreatedAt,credentialIssuedAt:record.credentialIssuedAt,
                         expiresAt:record.expiresAt,capabilityProfile:profile)
            let verifier=verifierFactory(receipt)
            let result=try await verifier.verify(timeout:remaining(deadline))
            _=try remaining(deadline)
            guard result.scope==record.scope,result.actorId==record.actorId,Data(result.name.utf8)==Data(selected.name.utf8),
                  try vault.loadSelected(selected.locator)==record else{throw AxisV2ReconnectFailure.unverified}
            return AxisV2ReconnectSummary(selected:selected,name:result.name)
        }catch let e as AxisV2ReconnectFailure{throw e}catch{throw AxisV2ReconnectFailure.unverified}
    }
}
