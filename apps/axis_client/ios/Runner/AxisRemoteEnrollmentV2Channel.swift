// Native V2 enrollment/reconnect/read-only workbench/maintenance app bridge. Registration is inert. No existing
// V1 UI/channel calls this bridge. A signed, explicitly configured private
// access group is required before the production factory can be selected.
// No raw bearer, key, endpoint override or arbitrary HTTP request crosses it.
import Foundation
import CoreFoundation
#if !AXIS_ENROLLMENT_V2_CHANNEL_TEST
import Flutter
import UIKit
#endif

enum AxisV2ChannelFailure:String,Error,Equatable {
    case invalidInput="invalid_input", unsupportedMode="unsupported_mode"
    case storageProfileUnavailable="storage_profile_unavailable"
    case staleHandle="stale_handle", busy, closed, cancelled
    case foregroundRequired="foreground_required"
    case consentDenied="consent_denied", preflightDenied="preflight_denied"
    case proofDenied="proof_denied", submitDenied="submit_denied"
    case outcomeUnknown="outcome_unknown", enrolledUnverified="enrolled_unverified"
    case saveDenied="save_denied", saveUnconfirmed="save_unconfirmed", unavailable
    case selectionAbsent="selection_absent", selectionConflict="selection_conflict", selectionUnconfirmed="selection_unconfirmed"
    case reconnectDenied="reconnect_denied", renewalRequired="renewal_required", receiptUnverified="receipt_unverified"
    case workbenchDenied="workbench_denied", staleState="stale_state"
    case cleanupDenied="cleanup_denied",deleteUnknown="delete_unknown",recoveryDenied="recovery_denied"

    static func redact(_ error:Error)->Self{
        if let e=error as? Self{return e}
        if let e=error as? AxisV2SelectionFailure{
            switch e{
            case .absent:return .selectionAbsent
            case .conflict,.invalid:return .selectionConflict
            case .unknown:return .selectionUnconfirmed
            case .storage:return .unavailable
            }
        }
        if let e=error as? AxisV2CredentialFailure{
            switch e{
            case .cleanupDenied,.capacity:return .cleanupDenied
            case .deleteUnknown:return .deleteUnknown
            case .recoveryDenied:return .recoveryDenied
            case .consentDenied:return .consentDenied
            case .expired:return .renewalRequired
            case .staleSelection,.conflict:return .selectionConflict
            case .absent:return .selectionAbsent
            default:return .unavailable
            }
        }
        if let e=error as? AxisV2WorkbenchFailure{
            switch e{
            case .invalidInput:return .invalidInput
            case .closed:return .cancelled
            case .selectionDenied:return .selectionConflict
            case .staleState:return .staleState
            default:return .workbenchDenied
            }
        }
        if let e=error as? AxisV2ReconnectFailure{
            switch e{
            case .expired:return .renewalRequired
            case .cancelled:return .cancelled
            case .selectionDenied:return .selectionConflict
            case .unverified:return .reconnectDenied
            }
        }
        if let e=error as? AxisRenewalFailure{
            switch e{
            case .consentDenied:return .consentDenied
            case .notForeground:return .foregroundRequired
            case .preflightDenied:return .preflightDenied
            case .selectionDenied:return .selectionConflict
            case .proofDenied:return .proofDenied
            case .challengeDenied,.clockDenied:return .reconnectDenied
            case .outcomeUnknown:return .outcomeUnknown
            case .receiptUnverified:return .receiptUnverified
            case .stateDenied:return .staleHandle
            }
        }
        guard let e=error as? AxisV2CoordinatorFailure else{return .unavailable}
        switch e{
        case .stateDenied:return .staleHandle
        case .consentDenied,.legacyDenied:return .consentDenied
        case .preflightDenied:return .preflightDenied
        case .proofDenied:return .proofDenied
        case .submitDenied:return .submitDenied
        case .outcomeUnknown:return .outcomeUnknown
        case .enrolledUnverified:return .enrolledUnverified
        case .saveDenied:return .saveDenied
        case .saveUnconfirmed:return .saveUnconfirmed
        case .cancelled:return .cancelled
        }
    }
}

enum AxisV2EnrollmentChannelSchema{
    struct Prepare {let invitation:AxisEnrollmentV2Invitation;let name:String;let timeout:TimeInterval}
    struct Confirm {let handle:String;let confirmed:Bool;let permitNewKey:Bool;let timeout:TimeInterval}
    struct Save {let handle:String;let confirmed:Bool}
    struct Reconnect {let handle:String;let timeout:TimeInterval}
    struct Renew {let handle:String;let confirmed:Bool;let timeout:TimeInterval}
    struct Workbench {let handle:String;let request:AxisV2WorkbenchRead;let timeout:TimeInterval}
    struct MaintenancePlan {let handle:String;let generation:Int64}
    struct MaintenanceConfirm {let handle:String;let confirmed:Bool}
    private static func exact(_ value:Any?,_ keys:Set<String>)throws->[String:Any]{
        guard let map=value as? [String:Any],Set(map.keys)==keys else{throw AxisV2ChannelFailure.invalidInput}
        return map
    }
    private static func boolean(_ value:Any?)throws->Bool{
        guard let number=value as? NSNumber,CFGetTypeID(number)==CFBooleanGetTypeID() else{throw AxisV2ChannelFailure.invalidInput}
        return number.boolValue
    }
    private static func handle(_ value:Any?)throws->String{
        guard let s=value as? String,s.utf8.count==36,let id=UUID(uuidString:s),id.uuidString.lowercased()==s else{throw AxisV2ChannelFailure.invalidInput}
        return s
    }
    private static func timeout(_ value:Any?)throws->TimeInterval{
        guard let number=value as? NSNumber,CFGetTypeID(number) != CFBooleanGetTypeID(),
              ["c","s","i","l","q","C","S","I","L","Q"].contains(String(cString:number.objCType)),
              (1...30000).contains(number.int64Value) else{throw AxisV2ChannelFailure.invalidInput}
        return TimeInterval(number.int64Value)/1000
    }
    static func prepare(_ value:Any?)throws->Prepare{
        let m=try exact(value,["invitationJson","name","timeoutMs"])
        guard let raw=m["invitationJson"] as? String,(1...16384).contains(raw.utf8.count),
              let name=m["name"] as? String else{throw AxisV2ChannelFailure.invalidInput}
        let invitation:AxisEnrollmentV2Invitation
        do{
            // Raw UTF8 JSON, duplicate decoded keys rejected by the existing
            // strict decoder. V1, unknown version, test loopback are invalid.
            invitation=try AxisEnrollmentV2Invitation(AxisEnrollmentJSON.decode(Data(raw.utf8)))
            try AxisEnrollmentTranscript.validateName(name)
        }catch{throw AxisV2ChannelFailure.invalidInput}
        // This first app integration slice intentionally supports new
        // enrollment only. Rotation needs a selected prior V2 locator,
        // bind-legacy needs exact native V1 authorization; neither is exposed.
        guard invitation.mode == .enroll else{throw AxisV2ChannelFailure.unsupportedMode}
        return Prepare(invitation:invitation,name:name,timeout:try timeout(m["timeoutMs"]))
    }
    static func confirm(_ value:Any?)throws->Confirm{
        let m=try exact(value,["handle","confirmed","permitNewKey","timeoutMs"])
        return Confirm(handle:try handle(m["handle"]),confirmed:try boolean(m["confirmed"]),
                       permitNewKey:try boolean(m["permitNewKey"]),timeout:try timeout(m["timeoutMs"]))
    }
    static func save(_ value:Any?)throws->Save{
        let m=try exact(value,["handle","confirmed"])
        return Save(handle:try handle(m["handle"]),confirmed:try boolean(m["confirmed"]))
    }
    static func close(_ value:Any?)throws->String{
        try handle(exact(value,["handle"])["handle"])
    }
    static func empty(_ value:Any?)throws{_ = try exact(value,[])}
    static func reconnect(_ value:Any?)throws->Reconnect{
        let m=try exact(value,["handle","timeoutMs"])
        return Reconnect(handle:try handle(m["handle"]),timeout:try timeout(m["timeoutMs"]))
    }
    static func workbenchState(_ value:Any?)throws->Workbench{
        let m=try exact(value,["handle","sessionId","timeoutMs"])
        let session=AxisV2WorkbenchReadCoordinator.identifier(m["sessionId"])
        guard session != nil || m["sessionId"] is NSNull else{throw AxisV2ChannelFailure.invalidInput}
        return Workbench(handle:try handle(m["handle"]),request:.state(session),timeout:try timeout(m["timeoutMs"]))
    }
    static func workbenchHistory(_ value:Any?)throws->Workbench{
        let m=try exact(value,["handle","sessionId","beforeSeq","limit","timeoutMs"])
        guard let s=AxisV2WorkbenchReadCoordinator.identifier(m["sessionId"]),let before=AxisV2WorkbenchReadCoordinator.integer(m["beforeSeq"]),before>0,
              let limit=AxisV2WorkbenchReadCoordinator.integer(m["limit"]),(1...50).contains(limit) else{throw AxisV2ChannelFailure.invalidInput}
        return Workbench(handle:try handle(m["handle"]),request:.history(s,before,Int(limit)),timeout:try timeout(m["timeoutMs"]))
    }
    static func maintenancePlan(_ value:Any?)throws->MaintenancePlan{
        let m=try exact(value,["handle","generation"])
        guard let n=AxisV2WorkbenchReadCoordinator.integer(m["generation"]),n>0 else{throw AxisV2ChannelFailure.invalidInput}
        return MaintenancePlan(handle:try handle(m["handle"]),generation:n)
    }
    static func maintenanceConfirm(_ value:Any?)throws->MaintenanceConfirm{
        let m=try exact(value,["handle","confirmed"])
        return MaintenanceConfirm(handle:try handle(m["handle"]),confirmed:try boolean(m["confirmed"]))
    }
    static func renew(_ value:Any?)throws->Renew{
        let m=try exact(value,["handle","confirmed","timeoutMs"])
        return Renew(handle:try handle(m["handle"]),confirmed:try boolean(m["confirmed"]),timeout:try timeout(m["timeoutMs"]))
    }
}

// Only trusted signed bundle metadata can enable native production storage.
// Do not accept group, team, or provisioning information from Flutter or
// infer an entitlement by querying existing Keychain records. This checks
// app-private spelling, not actual entitlement/hardware availability.
enum AxisV2EnrollmentBuildConfiguration{
    static func productGroup(flag:Any?,group:Any?,bundleID:String?)throws->String{
        guard let enabled=flag as? NSNumber,CFGetTypeID(enabled)==CFBooleanGetTypeID(),enabled.boolValue
        else{throw AxisV2ChannelFailure.storageProfileUnavailable}
        return try privateGroup(group,bundleID:bundleID)
    }
    static func maintenanceGroup(productFlag:Any?,maintenanceFlag:Any?,group:Any?,bundleID:String?)throws->String{
        guard let flag=maintenanceFlag as? NSNumber,CFGetTypeID(flag)==CFBooleanGetTypeID(),flag.boolValue
        else{throw AxisV2ChannelFailure.storageProfileUnavailable}
        return try productGroup(flag:productFlag,group:group,bundleID:bundleID)
    }
    static func privateGroup(_ value:Any?,bundleID:String?)throws->String{
        guard let group=value as? String,let bundleID,!bundleID.isEmpty,
              group.utf8.count<=255,group.hasSuffix("."+bundleID) else{throw AxisV2ChannelFailure.storageProfileUnavailable}
        let prefix=String(group.dropLast(bundleID.count+1))
        guard prefix.utf8.count==10,prefix.utf8.allSatisfy({(48...57).contains($0)||(65...90).contains($0)}),
              group==prefix+"."+bundleID,
              group.utf8.allSatisfy({(48...57).contains($0)||(65...90).contains($0)||(97...122).contains($0)||[45,46].contains($0)})
        else{throw AxisV2ChannelFailure.storageProfileUnavailable}
        return group
    }
}

// Event latches cover the interval between "will become unavailable" and
// UIKit's property update. Queries are lazy: registration does not probe
// application state or protected data. Both facts must be current at launch.
@MainActor final class AxisV2EnrollmentLifecycleGate {
    private let active:()->Bool
    private let protectedData:()->Bool
    private var backgrounded=false
    private var locked=false
    init(active:@escaping ()->Bool,protectedData:@escaping ()->Bool){
        self.active=active;self.protectedData=protectedData
    }
    func canStart()->Bool{!backgrounded && !locked && active() && protectedData()}
    func didEnterBackground(){backgrounded=true}
    func didBecomeActive(){backgrounded=false}
    func willLock(){locked=true}
    func didUnlock(){locked=false}
}

// One shared native lane for initial enrollment and persisted reconnect.
// Only trusted native factories inject I/O. Flutter supplies no locator, key,
// token or endpoint override; persistent selection is read on explicit click.
@MainActor struct AxisV2DeviceDependencies {
    let selection:any AxisV2SelectionStoring
    let clock:()->Int64
    let verify:(AxisV2SelectedLocator,TimeInterval)async throws->AxisV2ReconnectSummary
    let renew:(AxisV2SelectedLocator,TimeInterval)async throws->AxisRenewalVerifiedReceipt
    let saveRenewed:(AxisRenewalVerifiedReceipt)throws->AxisV2CredentialLocator
    var readWorkbench:((AxisV2SelectedLocator,AxisV2WorkbenchRead,Int64,Int64,Int64?,TimeInterval)async throws->AxisV2WorkbenchReadResult)? = nil
    var maintenance:AxisV2GenerationMaintenance? = nil
}

@MainActor final class AxisV2EnrollmentChannelSession{
    typealias Completion=(Result<[String:Any]?,AxisV2ChannelFailure>)->Void
    typealias Factory=(AxisEnrollmentV2Invitation,String)throws->AxisV2EnrollmentCoordinator
    typealias DeviceFactory=()throws->AxisV2DeviceDependencies
    private enum Stage{case preparing,prepared,enrolling,verified}
    private struct Flight{let id:UUID;let callback:Completion;var task:Task<Void,Never>?}
    private struct Active{
        let handle:String,request:AxisV2EnrollmentChannelSchema.Prepare,coordinator:AxisV2EnrollmentCoordinator
        var stage:Stage
        var flight:Flight?
        var verifiedScope:AxisPinnedRemoteScope?
        let device:AxisV2DeviceDependencies?
        var summary:AxisV2EnrollmentSummary?
        var initialIntent:AxisV2InitialIntent?
    }
    private enum ReconnectStage{case prepared,reconnecting,verified,readingWorkbench,renewing,renewed}
    private struct SavedActive {
        let handle:String,device:AxisV2DeviceDependencies,selected:AxisV2SelectedLocator
        var stage:ReconnectStage
        var flight:Flight?
        var receipt:AxisRenewalVerifiedReceipt?
        var lastSequence:Int64=0,lastServerTime:Int64=0,observedGeneration:Int64?
        var workbenchSession:String?,nextBeforeSeq:Int64?

    }
    private enum MaintenanceStage{case listing,listed,planning,cleanupReady,cleaning,recoveryPreparing,recoveryReady,recovering}
    private struct MaintenanceActive{
        let handle:String,coordinator:AxisV2GenerationMaintenance
        var stage:MaintenanceStage
        var flight:Flight?
        var inventory:AxisV2CleanupInventory?
        var cleanupPlan:AxisV2CredentialVault.CleanupPlan?
        var recoveryPlan:AxisV2GenerationMaintenance.RecoveryPlan?
    }
    private let factory:Factory
    private let deviceFactory:DeviceFactory?
    private let canStart:()->Bool
    private var active:Active?
    private var saved:SavedActive?
    private var maintenance:MaintenanceActive?
    private var disposed=false
    init(factory:@escaping Factory,canStart:@escaping ()->Bool,deviceFactory:DeviceFactory?=nil){
        self.factory=factory;self.canStart=canStart;self.deviceFactory=deviceFactory
    }

    private static func scope(_ v:AxisPinnedRemoteScope)->[String:Any]{
        ["endpoint":v.endpoint,"tlsFingerprint":v.tlsFingerprint,"runtimeId":v.runtimeId,"journalId":v.journalId]
    }
    func prepare(_ input:AxisV2EnrollmentChannelSchema.Prepare,completion:@escaping Completion){
        guard !disposed else{completion(.failure(.closed));return}
        guard active==nil,saved==nil,maintenance==nil else{completion(.failure(.busy));return}
        guard canStart() else{completion(.failure(.foregroundRequired));return}
        let coordinator:AxisV2EnrollmentCoordinator,device:AxisV2DeviceDependencies?
        do{
            device=try deviceFactory?()
            if let device,try device.selection.load() != nil{throw AxisV2ChannelFailure.selectionConflict}
            guard canStart() else{throw AxisV2ChannelFailure.foregroundRequired}
            coordinator=try factory(input.invitation,input.name)
        }catch{completion(.failure(.redact(error)));return}
        let handle=UUID().uuidString.lowercased(),epoch=UUID()
        active=Active(handle:handle,request:input,coordinator:coordinator,stage:.preparing,flight:Flight(id:epoch,callback:completion,task:nil),
                      device:device)
        let task=Task{[weak self,coordinator] in
            do{
                try Task.checkCancellation()
                guard self?.beginExecution(handle:handle,epoch:epoch)==true else{return}
                let verified=try await coordinator.prepare(timeout:input.timeout)
                self?.prepared(handle:handle,epoch:epoch,scope:verified)
            }catch{self?.finishFailure(handle:handle,epoch:epoch,error:.redact(error))}
        }
        active?.flight?.task=task
    }
    private func prepared(handle:String,epoch:UUID,scope:AxisPinnedRemoteScope){
        guard var value=active,value.handle==handle,let f=value.flight,f.id==epoch else{return}
        guard scope==value.request.invitation.scope else{finishFailure(handle:handle,epoch:epoch,error:.preflightDenied);return}
        value.stage = .prepared;value.verifiedScope=scope;value.flight=nil;active=value
        f.callback(.success(["handle":handle,"scope":Self.scope(scope),"mode":"enroll","name":value.request.name,
                             "expiresAt":value.request.invitation.expiresAt]))
    }
    func confirm(_ input:AxisV2EnrollmentChannelSchema.Confirm,completion:@escaping Completion){
        guard !disposed else{completion(.failure(.closed));return}
        guard var value=active,value.handle==input.handle else{completion(.failure(.staleHandle));return}
        guard value.flight==nil else{completion(.failure(.busy));return}
        guard value.stage == .prepared,let scope=value.verifiedScope else{completion(.failure(.staleHandle));return}
        guard canStart() else{detach(value);completion(.failure(.foregroundRequired));return}
        guard input.confirmed else{detach(value);completion(.failure(.consentDenied));return}
        do{
            if let device=value.device,try device.selection.load() != nil{throw AxisV2ChannelFailure.selectionConflict}
        }catch{detach(value);completion(.failure(.redact(error)));return}
        let approval:AxisEnrollmentApproval
        do{approval=try AxisEnrollmentApproval(invitation:value.request.invitation,name:value.request.name,verifiedScope:scope,
                                                confirmed:input.confirmed,permitNewKey:input.permitNewKey)}
        catch{detach(value);completion(.failure(.consentDenied));return}
        if let device=value.device{
            do{
                guard canStart() else{throw AxisV2ChannelFailure.foregroundRequired}
                do{try value.request.invitation.requireLive(at:device.clock())}catch{throw AxisV2ChannelFailure.consentDenied}
                let intent=try AxisV2InitialIntent(handle:input.handle,invitation:value.request.invitation,name:value.request.name)
                try device.selection.beginInitial(intent)
                value.initialIntent=intent
            }catch{detach(value);completion(.failure(.redact(error)));return}
        }
        let epoch=UUID();value.stage = .enrolling;value.flight=Flight(id:epoch,callback:completion,task:nil);active=value
        let coordinator=value.coordinator
        let task=Task{[weak self,coordinator] in
            do{
                try Task.checkCancellation()
                guard self?.beginExecution(handle:input.handle,epoch:epoch)==true else{return}
                if let device=value.device,let intent=value.initialIntent{try device.selection.verifyInitial(intent)}
                let summary=try await coordinator.enroll(approval:approval,timeout:input.timeout)
                self?.enrolled(handle:input.handle,epoch:epoch,summary:summary)
            }catch{self?.finishFailure(handle:input.handle,epoch:epoch,error:.redact(error))}
        }
        active?.flight?.task=task
    }
    private func enrolled(handle:String,epoch:UUID,summary:AxisV2EnrollmentSummary){
        guard var value=active,value.handle==handle,let f=value.flight,f.id==epoch else{return}
        guard summary.scope==value.verifiedScope,Data(summary.name.utf8)==Data(value.request.name.utf8) else{
            finishFailure(handle:handle,epoch:epoch,error:.enrolledUnverified);return
        }
        value.stage = .verified;value.summary=summary;value.flight=nil;active=value
        f.callback(.success(["handle":handle,"scope":Self.scope(summary.scope),"actorId":summary.actorId,"name":summary.name,
                             "actorCreatedAt":summary.actorCreatedAt,"credentialIssuedAt":summary.credentialIssuedAt,
                             "expiresAt":summary.expiresAt,"saved":false]))
    }
    private static func locatorMap(_ locator:AxisV2CredentialLocator)->[String:Any]{
        ["scope":scope(locator.scope),"actorId":locator.actorId,"fingerprint":locator.fingerprint,
         "actorCreatedAt":locator.actorCreatedAt,"credentialIssuedAt":locator.credentialIssuedAt,"slot":locator.slot,
         "generation":locator.generation as Any? ?? NSNull(),"saved":true]
    }
    func save(_ input:AxisV2EnrollmentChannelSchema.Save)throws->[String:Any]{
        guard !disposed else{throw AxisV2ChannelFailure.closed}
        if let saved,saved.handle==input.handle{return try saveRenewed(input,current:saved)}
        guard let value=active,value.handle==input.handle else{throw AxisV2ChannelFailure.staleHandle}
        guard value.flight==nil else{throw AxisV2ChannelFailure.busy}
        guard value.stage == .verified,let summary=value.summary else{throw AxisV2ChannelFailure.staleHandle}
        guard canStart() else{detach(value);throw AxisV2ChannelFailure.foregroundRequired}
        guard input.confirmed else{throw AxisV2ChannelFailure.saveDenied}
        defer{detach(value)}
        do{
            if let device=value.device{
                guard let intent=value.initialIntent else{throw AxisV2ChannelFailure.selectionUnconfirmed}
                try device.selection.verifyInitial(intent)
            }
            let locator=try value.coordinator.save(confirmed:input.confirmed)
            // Confirmed only after BOTH exact vault and selector readback.
            if let device=value.device {
                do{
                    let selection=try AxisV2SelectedLocator(locator:locator,name:summary.name)
                    guard let intent=value.initialIntent else{throw AxisV2ChannelFailure.selectionUnconfirmed}
                    try device.selection.publishInitial(selection,intent:intent)
                    guard try device.selection.load()==selection else{throw AxisV2ChannelFailure.selectionUnconfirmed}
                }catch{throw AxisV2ChannelFailure.selectionUnconfirmed}
            }
            return Self.locatorMap(locator)
        }catch{throw AxisV2ChannelFailure.redact(error)}
    }
    private func selectedMap(_ current:SavedActive,status:String)->[String:Any]{
        let l=current.selected.locator
        return ["handle":current.handle,"scope":Self.scope(l.scope),"actorId":l.actorId,"actorCreatedAt":l.actorCreatedAt,
                "credentialIssuedAt":l.credentialIssuedAt,"expiresAt":current.selected.expiresAt,
                "generation":l.generation as Any? ?? NSNull(),"status":status]
    }
    func prepareReconnect()throws->[String:Any]{
        guard !disposed else{throw AxisV2ChannelFailure.closed}
        guard active==nil,saved==nil,maintenance==nil else{throw AxisV2ChannelFailure.busy}
        guard canStart() else{throw AxisV2ChannelFailure.foregroundRequired}
        guard let deviceFactory else{throw AxisV2ChannelFailure.storageProfileUnavailable}
        let device:AxisV2DeviceDependencies,selected:AxisV2SelectedLocator
        do{
            device=try deviceFactory()
            guard let found=try device.selection.load() else{throw AxisV2ChannelFailure.selectionAbsent}
            selected=found
        }catch{throw AxisV2ChannelFailure.redact(error)}
        let at=device.clock()
        guard at>=selected.locator.credentialIssuedAt,at<=9_007_199_254_740_991,canStart()
        else{throw AxisV2ChannelFailure.reconnectDenied}
        let current=SavedActive(handle:UUID().uuidString.lowercased(),device:device,selected:selected,stage:.prepared)
        saved=current
        return selectedMap(current,status:at>=selected.expiresAt ? "renewal_required":"ready")
    }
    func reconnect(_ input:AxisV2EnrollmentChannelSchema.Reconnect,completion:@escaping Completion){
        guard !disposed else{completion(.failure(.closed));return}
        guard var value=saved,value.handle==input.handle else{completion(.failure(.staleHandle));return}
        guard value.flight==nil else{completion(.failure(.busy));return}
        guard value.stage == .prepared else{completion(.failure(.staleHandle));return}
        guard canStart() else{detachSaved(value);completion(.failure(.foregroundRequired));return}
        guard value.device.clock()<value.selected.expiresAt else{completion(.failure(.renewalRequired));return}
        let epoch=UUID()
        value.stage = .reconnecting;value.flight=Flight(id:epoch,callback:completion,task:nil);saved=value
        let device=value.device,selection=value.selected
        let task=Task{[weak self] in
            do{
                guard let self,self.beginSaved(handle:input.handle,epoch:epoch) else{return}
                guard try device.selection.load()==selection else{throw AxisV2ChannelFailure.selectionConflict}
                let summary=try await device.verify(selection,input.timeout)
                self.finishedReconnect(handle:input.handle,epoch:epoch,summary:summary)
            }catch{self?.finishSavedFailure(handle:input.handle,epoch:epoch,error:.redact(error))}
        }
        saved?.flight?.task=task
    }
    private func finishedReconnect(handle:String,epoch:UUID,summary:AxisV2ReconnectSummary){
        guard var value=saved,value.handle==handle,let flight=value.flight,flight.id==epoch else{return}
        do{
            guard canStart(),!Task.isCancelled,summary.selected==value.selected,try value.device.selection.load()==value.selected
            else{throw AxisV2ChannelFailure.reconnectDenied}
            value.stage = .verified;value.flight=nil;saved=value
            var map=selectedMap(value,status:"verified");map["name"]=summary.name;map["saved"]=true
            flight.callback(.success(map))
        }catch{finishSavedFailure(handle:handle,epoch:epoch,error:.redact(error))}
    }
    func workbench(_ input:AxisV2EnrollmentChannelSchema.Workbench,completion:@escaping Completion){
        guard !disposed else{completion(.failure(.closed));return}
        guard var value=saved,value.handle==input.handle else{completion(.failure(.staleHandle));return}
        guard value.flight==nil else{completion(.failure(.busy));return}
        guard value.stage == .verified else{completion(.failure(.staleHandle));return}
        guard canStart() else{detachSaved(value);completion(.failure(.foregroundRequired));return}
        guard value.device.clock()<value.selected.expiresAt else{detachSaved(value);completion(.failure(.renewalRequired));return}
        guard let read=value.device.readWorkbench else{completion(.failure(.unavailable));return}
        if case .history(let s,let before,_)=input.request{
            guard value.workbenchSession==s,value.nextBeforeSeq==before else{completion(.failure(.invalidInput));return}
        }
        let epoch=UUID(),selection=value.selected,device=value.device,minSeq=value.lastSequence,minTime=value.lastServerTime,gen=value.observedGeneration
        value.stage = .readingWorkbench;value.flight=Flight(id:epoch,callback:completion,task:nil);saved=value
        let task=Task{[weak self] in
            do{
                guard let self,self.beginSaved(handle:input.handle,epoch:epoch) else{return}
                guard try device.selection.load()==selection else{throw AxisV2ChannelFailure.selectionConflict}
                let result=try await read(selection,input.request,minSeq,minTime,gen,input.timeout)
                self.finishedWorkbench(handle:input.handle,epoch:epoch,request:input.request,result:result)
            }catch{self?.finishSavedFailure(handle:input.handle,epoch:epoch,error:.redact(error))}
        }
        saved?.flight?.task=task
    }
    private func finishedWorkbench(handle:String,epoch:UUID,request:AxisV2WorkbenchRead,result:AxisV2WorkbenchReadResult){
        guard var value=saved,value.handle==handle,let flight=value.flight,flight.id==epoch else{return}
        do{
            guard canStart(),!Task.isCancelled,result.selected==value.selected,try value.device.selection.load()==value.selected,
                value.device.clock()<value.selected.expiresAt,result.sequence>=value.lastSequence,result.serverTime>=value.lastServerTime,
                value.observedGeneration==nil || result.observedGeneration==value.observedGeneration else{throw AxisV2ChannelFailure.staleState}
            value.stage = .verified;value.flight=nil;value.lastSequence=result.sequence;value.lastServerTime=result.serverTime
            value.observedGeneration=result.observedGeneration;value.workbenchSession=result.selectedSession;value.nextBeforeSeq=result.nextBeforeSeq;saved=value
            let field:String
            switch request{case .state:field="state";case .history:field="history"}
            let l=value.selected.locator
            flight.callback(.success(["handle":handle,"scope":Self.scope(l.scope),"actorId":l.actorId,
                "generation":l.generation as Any? ?? NSNull(),field:result.body]))
        }catch{finishSavedFailure(handle:handle,epoch:epoch,error:.redact(error))}
    }
    func renew(_ input:AxisV2EnrollmentChannelSchema.Renew,completion:@escaping Completion){
        guard !disposed else{completion(.failure(.closed));return}
        guard var value=saved,value.handle==input.handle else{completion(.failure(.staleHandle));return}
        guard value.flight==nil else{completion(.failure(.busy));return}
        guard value.stage == .prepared || value.stage == .verified else{completion(.failure(.staleHandle));return}
        guard canStart() else{detachSaved(value);completion(.failure(.foregroundRequired));return}
        guard input.confirmed else{detachSaved(value);completion(.failure(.consentDenied));return}
        let epoch=UUID()
        value.stage = .renewing;value.flight=Flight(id:epoch,callback:completion,task:nil);saved=value
        let device=value.device,selection=value.selected
        let task=Task{[weak self] in
            do{
                guard let self,self.beginSaved(handle:input.handle,epoch:epoch) else{return}
                guard try device.selection.load()==selection else{throw AxisV2ChannelFailure.selectionConflict}
                let receipt=try await device.renew(selection,input.timeout)
                self.finishedRenew(handle:input.handle,epoch:epoch,receipt:receipt)
            }catch{self?.finishSavedFailure(handle:input.handle,epoch:epoch,error:.redact(error))}
        }
        saved?.flight?.task=task
    }
    private func finishedRenew(handle:String,epoch:UUID,receipt:AxisRenewalVerifiedReceipt){
        guard var value=saved,value.handle==handle,let flight=value.flight,flight.id==epoch else{return}
        do{
            guard canStart(),!Task.isCancelled,receipt.selection.locator==value.selected.locator,
                  try value.device.selection.load()==value.selected else{throw AxisV2ChannelFailure.receiptUnverified}
            value.stage = .renewed;value.flight=nil;value.receipt=receipt;saved=value
            let l=value.selected.locator
            flight.callback(.success(["handle":handle,"scope":Self.scope(l.scope),"actorId":l.actorId,"name":receipt.name,
                "actorCreatedAt":l.actorCreatedAt,"credentialIssuedAt":receipt.issuedAt,"expiresAt":receipt.expiresAt,
                "generation":receipt.generation,"saved":false,"status":"renewed_unstored"]))
        }catch{finishSavedFailure(handle:handle,epoch:epoch,error:.receiptUnverified)}
    }
    private func saveRenewed(_ input:AxisV2EnrollmentChannelSchema.Save,current:SavedActive)throws->[String:Any]{
        guard current.flight==nil else{throw AxisV2ChannelFailure.busy}
        guard current.stage == .renewed,let receipt=current.receipt else{throw AxisV2ChannelFailure.staleHandle}
        guard canStart() else{detachSaved(current);throw AxisV2ChannelFailure.foregroundRequired}
        guard input.confirmed else{throw AxisV2ChannelFailure.saveDenied}
        defer{detachSaved(current)}
        guard try current.device.selection.load()==current.selected else{throw AxisV2ChannelFailure.selectionConflict}
        let locator:AxisV2CredentialLocator
        do{locator=try current.device.saveRenewed(receipt)}
        catch{
            if let e=error as? AxisV2CredentialFailure,
               [.malformed,.scopeDenied,.actorDenied,.proofDenied,.keyUnavailable,.keyMismatch,.expired,.consentDenied,.priorDenied,
                .staleSelection,.capacity,.absent].contains(e){throw AxisV2ChannelFailure.saveDenied}
            throw AxisV2ChannelFailure.saveUnconfirmed
        }
        do{
            let next=try AxisV2SelectedLocator(locator:locator,name:receipt.name)
            guard next.isSuccessor(of:current.selected) else{throw AxisV2ChannelFailure.selectionConflict}
            try current.device.selection.publish(next,expected:current.selected)
            guard try current.device.selection.load()==next else{throw AxisV2ChannelFailure.selectionUnconfirmed}
        }catch{throw AxisV2ChannelFailure.selectionUnconfirmed}
        return Self.locatorMap(locator)
    }
    private func maintenanceDevice()throws->AxisV2GenerationMaintenance{
        guard !disposed else{throw AxisV2ChannelFailure.closed}
        guard active==nil,saved==nil,maintenance==nil else{throw AxisV2ChannelFailure.busy}
        guard canStart() else{throw AxisV2ChannelFailure.foregroundRequired}
        guard let deviceFactory,let coordinator=try deviceFactory().maintenance else{throw AxisV2ChannelFailure.storageProfileUnavailable}
        return coordinator
    }
    private static func maintenanceSelection(_ selection:AxisV2SelectedLocator,handle:String,status:String)->[String:Any]{
        let l=selection.locator
        return ["handle":handle,"scope":scope(l.scope),"actorId":l.actorId,"name":selection.name,"actorCreatedAt":l.actorCreatedAt,
                "credentialIssuedAt":l.credentialIssuedAt,"expiresAt":selection.expiresAt,"generation":l.generation as Any? ?? NSNull(),"status":status]
    }
    private func beginMaintenance(_ handle:String,_ epoch:UUID)->Bool{
        guard maintenance?.handle==handle,maintenance?.flight?.id==epoch else{return false}
        guard canStart(),!Task.isCancelled else{failMaintenance(handle,epoch,error:.foregroundRequired);return false}
        return true
    }
    private func failMaintenance(_ handle:String,_ epoch:UUID,error:AxisV2ChannelFailure){
        guard let current=maintenance,current.handle==handle,let f=current.flight,f.id==epoch else{return}
        maintenance=nil;f.callback(.failure(error))
    }
    private func detachMaintenance(_ current:MaintenanceActive){
        maintenance=nil;current.flight?.task?.cancel()
        let error:AxisV2ChannelFailure=current.stage == .cleaning ? .deleteUnknown:(current.stage == .recovering ? .selectionUnconfirmed:.cancelled)
        current.flight?.callback(.failure(error))
    }
    func maintenanceList(completion:@escaping Completion){
        let c:AxisV2GenerationMaintenance
        do{c=try maintenanceDevice()}catch{completion(.failure(.redact(error)));return}
        let handle=UUID().uuidString.lowercased(),epoch=UUID()
        maintenance=MaintenanceActive(handle:handle,coordinator:c,stage:.listing,flight:Flight(id:epoch,callback:completion,task:nil))
        let task=Task{[weak self] in
            do{
                guard let self,self.beginMaintenance(handle,epoch) else{return}
                let inventory=try await c.inventory()
                self.finishedMaintenanceList(handle,epoch,inventory:inventory)
            }catch{self?.failMaintenance(handle,epoch,error:.redact(error))}
        }
        maintenance?.flight?.task=task
    }
    private func finishedMaintenanceList(_ handle:String,_ epoch:UUID,inventory:AxisV2CleanupInventory){
        guard var current=maintenance,current.handle==handle,let f=current.flight,f.id==epoch else{return}
        guard canStart(),!Task.isCancelled else{failMaintenance(handle,epoch,error:.foregroundRequired);return}
        let l=inventory.current
        current.stage = .listed;current.inventory=inventory;current.flight=nil;maintenance=current
        f.callback(.success(["handle":handle,"scope":Self.scope(l.scope),"actorId":l.actorId,"currentGeneration":l.generation as Any? ?? NSNull(),
            "storedCount":inventory.storedCount,"freeSlots":inventory.freeSlots,
            "obsolete":inventory.obsolete.map{["generation":$0.generation,"credentialIssuedAt":$0.credentialIssuedAt]},"status":"listed"]))
    }
    func maintenancePlan(_ input:AxisV2EnrollmentChannelSchema.MaintenancePlan,completion:@escaping Completion){
        guard !disposed else{completion(.failure(.closed));return}
        guard var current=maintenance,current.handle==input.handle else{completion(.failure(.staleHandle));return}
        guard current.flight==nil else{completion(.failure(.busy));return}
        guard current.stage == .listed,let list=current.inventory,
              let choice=list.obsolete.first(where:{$0.generation==input.generation}) else{completion(.failure(.cleanupDenied));return}
        guard canStart() else{detachMaintenance(current);completion(.failure(.foregroundRequired));return}
        let epoch=UUID(),c=current.coordinator
        current.stage = .planning;current.flight=Flight(id:epoch,callback:completion,task:nil);maintenance=current
        let task=Task{[weak self] in
            do{
                guard let self,self.beginMaintenance(input.handle,epoch) else{return}
                let plan=try await c.prepareCleanup(targetGeneration:input.generation,expectedCurrent:list.current)
                guard plan.current==list.current,plan.generation==choice.generation,plan.credentialIssuedAt==choice.credentialIssuedAt,
                      plan.remainingStored==list.storedCount-1
                else{throw AxisV2ChannelFailure.cleanupDenied}
                self.finishedMaintenancePlan(input.handle,epoch,plan:plan)
            }catch{self?.failMaintenance(input.handle,epoch,error:.redact(error))}
        }
        maintenance?.flight?.task=task
    }
    private func finishedMaintenancePlan(_ handle:String,_ epoch:UUID,plan:AxisV2CredentialVault.CleanupPlan){
        guard var current=maintenance,current.handle==handle,let f=current.flight,f.id==epoch else{return}
        guard canStart(),!Task.isCancelled,let gen=plan.current.generation else{failMaintenance(handle,epoch,error:.cleanupDenied);return}
        current.stage = .cleanupReady;current.cleanupPlan=plan;current.flight=nil;maintenance=current
        f.callback(.success(["handle":handle,"scope":Self.scope(plan.current.scope),"actorId":plan.current.actorId,"currentGeneration":gen,
            "targetGeneration":plan.generation,"targetIssuedAt":plan.credentialIssuedAt,"freeSlotsAfter":AxisV2CredentialVault.capacity-plan.remainingStored,
            "status":"cleanup_ready"]))
    }
    func maintenanceConfirm(_ input:AxisV2EnrollmentChannelSchema.MaintenanceConfirm,completion:@escaping Completion){
        guard !disposed else{completion(.failure(.closed));return}
        guard var current=maintenance,current.handle==input.handle else{completion(.failure(.staleHandle));return}
        guard current.flight==nil else{completion(.failure(.busy));return}
        guard current.stage == .cleanupReady,let plan=current.cleanupPlan else{completion(.failure(.staleHandle));return}
        guard canStart() else{detachMaintenance(current);completion(.failure(.foregroundRequired));return}
        guard input.confirmed else{detachMaintenance(current);completion(.failure(.consentDenied));return}
        let epoch=UUID(),c=current.coordinator
        current.stage = .cleaning;current.flight=Flight(id:epoch,callback:completion,task:nil);maintenance=current
        let task=Task{[weak self] in
            do{
                guard let self,self.beginMaintenance(input.handle,epoch) else{return}
                let result=try await c.cleanup(plan,confirmed:true)
                self.finishedMaintenanceCleanup(input.handle,epoch,plan:plan,result:result)
            }catch{self?.failMaintenance(input.handle,epoch,error:.redact(error))}
        }
        maintenance?.flight?.task=task
    }
    private func finishedMaintenanceCleanup(_ handle:String,_ epoch:UUID,plan:AxisV2CredentialVault.CleanupPlan,result:AxisV2CleanupResult){
        guard let current=maintenance,current.handle==handle,let f=current.flight,f.id==epoch else{return}
        guard canStart(),!Task.isCancelled,let gen=plan.current.generation else{failMaintenance(handle,epoch,error:.deleteUnknown);return}
        let outcome:String,free:Int
        switch result{case .deleted(let n):outcome="deleted";free=n;case .alreadyAbsent(let n):outcome="already_absent";free=n}
        guard free==AxisV2CredentialVault.capacity-plan.remainingStored else{failMaintenance(handle,epoch,error:.deleteUnknown);return}
        maintenance=nil
        f.callback(.success(["handle":handle,"scope":Self.scope(plan.current.scope),"actorId":plan.current.actorId,"currentGeneration":gen,
            "targetGeneration":plan.generation,"result":outcome,"freeSlots":free,"status":"cleanup_verified"]))
    }
    func recoveryPreview(completion:@escaping Completion){
        let c:AxisV2GenerationMaintenance
        do{c=try maintenanceDevice()}catch{completion(.failure(.redact(error)));return}
        let handle=UUID().uuidString.lowercased(),epoch=UUID()
        maintenance=MaintenanceActive(handle:handle,coordinator:c,stage:.recoveryPreparing,flight:Flight(id:epoch,callback:completion,task:nil))
        let task=Task{[weak self] in
            do{
                guard let self,self.beginMaintenance(handle,epoch) else{return}
                let plan=try await c.prepareRecovery()
                self.finishedRecoveryPreview(handle,epoch,plan:plan)
            }catch{self?.failMaintenance(handle,epoch,error:.redact(error))}
        }
        maintenance?.flight?.task=task
    }
    private func finishedRecoveryPreview(_ handle:String,_ epoch:UUID,plan:AxisV2GenerationMaintenance.RecoveryPlan){
        guard var current=maintenance,current.handle==handle,let f=current.flight,f.id==epoch else{return}
        guard canStart(),!Task.isCancelled else{failMaintenance(handle,epoch,error:.foregroundRequired);return}
        current.stage = .recoveryReady;current.recoveryPlan=plan;current.flight=nil;maintenance=current
        f.callback(.success(Self.maintenanceSelection(plan.candidate,handle:handle,status:"recovery_ready")))
    }
    func recoveryConfirm(_ input:AxisV2EnrollmentChannelSchema.MaintenanceConfirm,completion:@escaping Completion){
        guard !disposed else{completion(.failure(.closed));return}
        guard var current=maintenance,current.handle==input.handle else{completion(.failure(.staleHandle));return}
        guard current.flight==nil else{completion(.failure(.busy));return}
        guard current.stage == .recoveryReady,let plan=current.recoveryPlan else{completion(.failure(.staleHandle));return}
        guard canStart() else{detachMaintenance(current);completion(.failure(.foregroundRequired));return}
        guard input.confirmed else{detachMaintenance(current);completion(.failure(.consentDenied));return}
        let epoch=UUID(),c=current.coordinator
        current.stage = .recovering;current.flight=Flight(id:epoch,callback:completion,task:nil);maintenance=current
        let task=Task{[weak self] in
            do{
                guard let self,self.beginMaintenance(input.handle,epoch) else{return}
                let selected=try await c.recover(plan,confirmed:true)
                guard selected==plan.candidate else{throw AxisV2ChannelFailure.selectionUnconfirmed}
                self.finishedRecovery(input.handle,epoch,selected:selected)
            }catch{self?.failMaintenance(input.handle,epoch,error:.redact(error))}
        }
        maintenance?.flight?.task=task
    }
    private func finishedRecovery(_ handle:String,_ epoch:UUID,selected:AxisV2SelectedLocator){
        guard let current=maintenance,current.handle==handle,let f=current.flight,f.id==epoch else{return}
        guard canStart(),!Task.isCancelled else{failMaintenance(handle,epoch,error:.selectionUnconfirmed);return}
        maintenance=nil
        var map=Self.maintenanceSelection(selected,handle:handle,status:"recovered");map["saved"]=true
        f.callback(.success(map))
    }
    func close(_ handle:String)throws{
        guard !disposed else{throw AxisV2ChannelFailure.closed}
        if let value=saved,value.handle==handle{detachSaved(value);return}
        if let current=maintenance,current.handle==handle{detachMaintenance(current);return}
        guard let value=active,value.handle==handle else{throw AxisV2ChannelFailure.staleHandle}
        detach(value)
    }
    func cancelActive(){if let value=active{detach(value)};if let value=saved{detachSaved(value)};if let current=maintenance{detachMaintenance(current)}}
    func shutdown(){disposed=true;cancelActive()}
    private func beginSaved(handle:String,epoch:UUID)->Bool{
        guard saved?.handle==handle,saved?.flight?.id==epoch else{return false}
        guard canStart() else{finishSavedFailure(handle:handle,epoch:epoch,error:.foregroundRequired);return false}
        return true
    }
    private func finishSavedFailure(handle:String,epoch:UUID,error:AxisV2ChannelFailure){
        guard let value=saved,value.handle==handle,let f=value.flight,f.id==epoch else{return}
        saved=nil;f.callback(.failure(error))
    }
    private func detachSaved(_ value:SavedActive){
        saved=nil;value.flight?.task?.cancel()
        value.flight?.callback(.failure(value.stage == .renewing ? .outcomeUnknown:.cancelled))
    }
    // Check again when the asynchronously scheduled task actually starts.
    // A transition after the Flutter handler returned but before the task ran
    // cannot initiate public TLS, proof creation or enrollment.
    private func beginExecution(handle:String,epoch:UUID)->Bool{
        guard active?.handle==handle,active?.flight?.id==epoch else{return false}
        guard canStart() else{finishFailure(handle:handle,epoch:epoch,error:.foregroundRequired);return false}
        return true
    }
    private func finishFailure(handle:String,epoch:UUID,error:AxisV2ChannelFailure){
        guard let value=active,value.handle==handle,let f=value.flight,f.id==epoch else{return}
        // Finish exactly once. Detach before cleanup; late completions cannot
        // access a subsequent handle. Preserve coordinator unknown semantics.
        active=nil;Task{await value.coordinator.close()};f.callback(.failure(error))
    }
    private func detach(_ value:Active){
        active=nil
        value.flight?.task?.cancel()
        Task{await value.coordinator.close()}
        // If enrollment is in flight, conservatively report unknown rather
        // than claim no dispatch. Never trigger automatic retry.
        value.flight?.callback(.failure(value.stage == .enrolling ? .outcomeUnknown : .cancelled))
    }
}

#if !AXIS_ENROLLMENT_V2_CHANNEL_TEST
@MainActor final class AxisRemoteEnrollmentV2Channel{
    private let channel:FlutterMethodChannel
    private let session:AxisV2EnrollmentChannelSession
    private let lifecycle:AxisV2EnrollmentLifecycleGate
    private var observers:[NSObjectProtocol]=[]

    init(messenger:FlutterBinaryMessenger){
        channel=FlutterMethodChannel(name:"axis/remote-enrollment-v2",binaryMessenger:messenger)
        let gate=AxisV2EnrollmentLifecycleGate(active:{UIApplication.shared.applicationState == .active},
                                                protectedData:{UIApplication.shared.isProtectedDataAvailable})
        lifecycle=gate
        // Factory is lazy; registration performs no profile check, Keychain
        // read, protected data probe, native key generation or network I/O.
        session=AxisV2EnrollmentChannelSession(factory:{invitation,name in
            let group=try Self.productGroup()
            let clock={Int64(Date().timeIntervalSince1970*1000)}
            // Also close the proof/storage gate if foreground is lost while
            // a confirmed operation is awaiting a native response.
            let available={gate.canStart()}
            let keys:AxisSecureInstallationKeyStorage
            let vault:AxisV2CredentialVault
            do{
                keys=try AxisSecureInstallationKeyStorage(appPrivateAccessGroup:group,protectedDataAvailable:available)
                vault=try AxisV2CredentialVault(appPrivateAccessGroup:group,protectedDataAvailable:available,keyStore:keys,clock:clock)
            }catch{throw AxisV2ChannelFailure.storageProfileUnavailable}
            let signer=AxisInstallationProofSigner(store:keys,clock:clock)
            return AxisV2EnrollmentCoordinator(invitation:invitation,name:name,signer:signer,vault:vault)
        },canStart:{gate.canStart()},deviceFactory:{
            let group=try Self.productGroup(),available={gate.canStart()},clock={Int64(Date().timeIntervalSince1970*1000)}
            let keys=try AxisSecureInstallationKeyStorage(appPrivateAccessGroup:group,protectedDataAvailable:available)
            let vault=try AxisV2CredentialVault(appPrivateAccessGroup:group,protectedDataAvailable:available,keyStore:keys,clock:clock)
            let selection=AxisV2SelectionFileStore(available:available)
            let maintenance:AxisV2GenerationMaintenance? = (try? Self.maintenanceGroup())==group ?
                AxisV2GenerationMaintenance(store:selection,vault:vault,clock:clock):nil
            return AxisV2DeviceDependencies(selection:selection,clock:clock,
                verify:{selected,timeout in
                    try await AxisV2ReconnectCoordinator(selected:selected,vault:vault,available:available).verify(timeout:timeout)
                },renew:{selected,timeout in
                    try await AxisRemoteCredentialRenewal(locator:selected.locator,vault:vault,keyStore:keys,foreground:available)
                        .renew(confirmed:true,timeout:timeout)
                },saveRenewed:{receipt in
                    try vault.saveRenewed(receipt,consent:AxisV2RenewalStorageConsent(receipt:receipt,confirmed:true))
                },readWorkbench:{selected,request,minSeq,minTime,generation,timeout in
                    try await AxisV2WorkbenchReadCoordinator(selected:selected,selection:AxisV2SelectionFileStore(available:available),vault:vault,available:available)
                        .read(request,minimumSequence:minSeq,minimumServerTime:minTime,expectedGeneration:generation,timeout:timeout)
                },maintenance:maintenance)
        })
        channel.setMethodCallHandler{[weak self] call,reply in
            DispatchQueue.main.async{
                guard let self else{reply(Self.error(.closed));return}
                self.handle(call,reply:reply)
            }
        }
        // Do not use willResignActive: ordinary OS permission prompts can
        // temporarily inactivate the app. Actual background/lock cancels.
        for event in [UIApplication.didEnterBackgroundNotification,UIApplication.didBecomeActiveNotification,
                      UIApplication.protectedDataWillBecomeUnavailableNotification,UIApplication.protectedDataDidBecomeAvailableNotification]{
            // NotificationCenter delivers on .main here. Invalidate on that
            // queue *synchronously*, not through a new Task that could run
            // after a later foreground transition and close a new handle.
            observers.append(NotificationCenter.default.addObserver(forName:event,object:nil,queue:.main){[weak self] note in
                MainActor.assumeIsolated{
                    guard let self else{return}
                    switch note.name{
                    case UIApplication.didEnterBackgroundNotification:
                        self.lifecycle.didEnterBackground();self.session.cancelActive()
                    case UIApplication.protectedDataWillBecomeUnavailableNotification:
                        self.lifecycle.willLock();self.session.cancelActive()
                    case UIApplication.didBecomeActiveNotification:self.lifecycle.didBecomeActive()
                    case UIApplication.protectedDataDidBecomeAvailableNotification:self.lifecycle.didUnlock()
                    default:break
                    }
                }
            })
        }
    }
    func dispose(){
        channel.setMethodCallHandler(nil);session.shutdown()
        for observer in observers{NotificationCenter.default.removeObserver(observer)};observers=[]
    }
    private static func productGroup()throws->String{
        try AxisV2EnrollmentBuildConfiguration.productGroup(flag:Bundle.main.object(forInfoDictionaryKey:"AxisV2ProductConnectionEnabled"),
                 group:Bundle.main.object(forInfoDictionaryKey:"AxisV2KeychainAccessGroup"),bundleID:Bundle.main.bundleIdentifier)
    }
    private static func maintenanceGroup()throws->String{
        try AxisV2EnrollmentBuildConfiguration.maintenanceGroup(
            productFlag:Bundle.main.object(forInfoDictionaryKey:"AxisV2ProductConnectionEnabled"),
            maintenanceFlag:Bundle.main.object(forInfoDictionaryKey:"AxisV2CredentialMaintenanceEnabled"),
            group:Bundle.main.object(forInfoDictionaryKey:"AxisV2KeychainAccessGroup"),bundleID:Bundle.main.bundleIdentifier)
    }
    private static func error(_ value:AxisV2ChannelFailure)->FlutterError{FlutterError(code:value.rawValue,message:nil,details:nil)}
    private func handle(_ call:FlutterMethodCall,reply:@escaping FlutterResult){
        let complete:AxisV2EnrollmentChannelSession.Completion={result in
            switch result{case .success(let body):reply(body);case .failure(let error):reply(Self.error(error))}
        }
        do{
            switch call.method{
            case "availability":
                try AxisV2EnrollmentChannelSchema.empty(call.arguments)
                reply(["enabled":(try? Self.productGroup()) != nil])
            case "maintenanceAvailability":
                try AxisV2EnrollmentChannelSchema.empty(call.arguments)
                reply(["enabled":(try? Self.maintenanceGroup()) != nil])
            case "maintenanceList":
                try AxisV2EnrollmentChannelSchema.empty(call.arguments)
                session.maintenanceList(completion:complete)
            case "maintenancePlan":session.maintenancePlan(try AxisV2EnrollmentChannelSchema.maintenancePlan(call.arguments),completion:complete)
            case "maintenanceConfirm":session.maintenanceConfirm(try AxisV2EnrollmentChannelSchema.maintenanceConfirm(call.arguments),completion:complete)
            case "recoveryPreview":
                try AxisV2EnrollmentChannelSchema.empty(call.arguments)
                session.recoveryPreview(completion:complete)
            case "recoveryConfirm":session.recoveryConfirm(try AxisV2EnrollmentChannelSchema.maintenanceConfirm(call.arguments),completion:complete)
            case "prepareReconnect":
                try AxisV2EnrollmentChannelSchema.empty(call.arguments)
                reply(try session.prepareReconnect())
            case "reconnect":session.reconnect(try AxisV2EnrollmentChannelSchema.reconnect(call.arguments),completion:complete)
            case "renew":session.renew(try AxisV2EnrollmentChannelSchema.renew(call.arguments),completion:complete)
            case "workbenchState":session.workbench(try AxisV2EnrollmentChannelSchema.workbenchState(call.arguments),completion:complete)
            case "workbenchHistory":session.workbench(try AxisV2EnrollmentChannelSchema.workbenchHistory(call.arguments),completion:complete)
            case "prepare":session.prepare(try AxisV2EnrollmentChannelSchema.prepare(call.arguments),completion:complete)
            case "confirm":session.confirm(try AxisV2EnrollmentChannelSchema.confirm(call.arguments),completion:complete)
            case "save":reply(try session.save(AxisV2EnrollmentChannelSchema.save(call.arguments)))
            case "close":try session.close(AxisV2EnrollmentChannelSchema.close(call.arguments));reply(nil)
            default:reply(FlutterMethodNotImplemented)
            }
        }catch{reply(Self.error(.redact(error)))}
    }
}
#endif
