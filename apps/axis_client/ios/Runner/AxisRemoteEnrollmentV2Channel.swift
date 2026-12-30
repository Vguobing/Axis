// Native V2 enrollment-only app bridge. Registration is inert. No existing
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

    static func redact(_ error:Error)->Self{
        if let e=error as? Self{return e}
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
}

// Only trusted signed bundle metadata can enable native production storage.
// Do not accept group, team, or provisioning information from Flutter or
// infer an entitlement by querying existing Keychain records. This checks
// app-private spelling, not actual entitlement/hardware availability.
enum AxisV2EnrollmentBuildConfiguration{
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

@MainActor final class AxisV2EnrollmentChannelSession{
    typealias Completion=(Result<[String:Any]?,AxisV2ChannelFailure>)->Void
    typealias Factory=(AxisEnrollmentV2Invitation,String)throws->AxisV2EnrollmentCoordinator
    private enum Stage{case preparing,prepared,enrolling,verified}
    private struct Flight{let id:UUID;let callback:Completion;var task:Task<Void,Never>?}
    private struct Active{
        let handle:String,request:AxisV2EnrollmentChannelSchema.Prepare,coordinator:AxisV2EnrollmentCoordinator
        var stage:Stage
        var flight:Flight?
        var verifiedScope:AxisPinnedRemoteScope?
    }
    private let factory:Factory
    private let canStart:()->Bool
    private var active:Active?
    private var disposed=false
    init(factory:@escaping Factory,canStart:@escaping ()->Bool){self.factory=factory;self.canStart=canStart}

    private static func scope(_ v:AxisPinnedRemoteScope)->[String:Any]{
        ["endpoint":v.endpoint,"tlsFingerprint":v.tlsFingerprint,"runtimeId":v.runtimeId,"journalId":v.journalId]
    }
    func prepare(_ input:AxisV2EnrollmentChannelSchema.Prepare,completion:@escaping Completion){
        guard !disposed else{completion(.failure(.closed));return}
        guard active==nil else{completion(.failure(.busy));return}
        guard canStart() else{completion(.failure(.foregroundRequired));return}
        let coordinator:AxisV2EnrollmentCoordinator
        do{coordinator=try factory(input.invitation,input.name)}
        catch{completion(.failure(.redact(error)));return}
        let handle=UUID().uuidString.lowercased(),epoch=UUID()
        active=Active(handle:handle,request:input,coordinator:coordinator,stage:.preparing,flight:Flight(id:epoch,callback:completion,task:nil))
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
        let approval:AxisEnrollmentApproval
        do{approval=try AxisEnrollmentApproval(invitation:value.request.invitation,name:value.request.name,verifiedScope:scope,
                                                confirmed:input.confirmed,permitNewKey:input.permitNewKey)}
        catch{detach(value);completion(.failure(.consentDenied));return}
        let epoch=UUID();value.stage = .enrolling;value.flight=Flight(id:epoch,callback:completion,task:nil);active=value
        let coordinator=value.coordinator
        let task=Task{[weak self,coordinator] in
            do{
                try Task.checkCancellation()
                guard self?.beginExecution(handle:input.handle,epoch:epoch)==true else{return}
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
        value.stage = .verified;value.flight=nil;active=value
        f.callback(.success(["handle":handle,"scope":Self.scope(summary.scope),"actorId":summary.actorId,"name":summary.name,
                             "actorCreatedAt":summary.actorCreatedAt,"credentialIssuedAt":summary.credentialIssuedAt,
                             "expiresAt":summary.expiresAt,"saved":false]))
    }
    func save(_ input:AxisV2EnrollmentChannelSchema.Save)throws->[String:Any]{
        guard !disposed else{throw AxisV2ChannelFailure.closed}
        guard let value=active,value.handle==input.handle else{throw AxisV2ChannelFailure.staleHandle}
        guard value.flight==nil else{throw AxisV2ChannelFailure.busy}
        guard value.stage == .verified else{throw AxisV2ChannelFailure.staleHandle}
        guard canStart() else{detach(value);throw AxisV2ChannelFailure.foregroundRequired}
        guard input.confirmed else{throw AxisV2ChannelFailure.saveDenied}
        defer{detach(value)}
        do{
            let locator=try value.coordinator.save(confirmed:input.confirmed)
            // Locator is selection metadata only. Do not include key/bearer.
            return ["scope":Self.scope(locator.scope),"actorId":locator.actorId,"fingerprint":locator.fingerprint,
                    "actorCreatedAt":locator.actorCreatedAt,"credentialIssuedAt":locator.credentialIssuedAt,"slot":locator.slot,"saved":true]
        }catch{throw AxisV2ChannelFailure.redact(error)}
    }
    func close(_ handle:String)throws{
        guard !disposed else{throw AxisV2ChannelFailure.closed}
        guard let value=active,value.handle==handle else{throw AxisV2ChannelFailure.staleHandle}
        detach(value)
    }
    func cancelActive(){if let value=active{detach(value)}}
    func shutdown(){disposed=true;cancelActive()}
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
            let group=try AxisV2EnrollmentBuildConfiguration.privateGroup(
                Bundle.main.object(forInfoDictionaryKey:"AxisV2KeychainAccessGroup"),bundleID:Bundle.main.bundleIdentifier)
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
        },canStart:{gate.canStart()})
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
    private static func error(_ value:AxisV2ChannelFailure)->FlutterError{FlutterError(code:value.rawValue,message:nil,details:nil)}
    private func handle(_ call:FlutterMethodCall,reply:@escaping FlutterResult){
        let complete:AxisV2EnrollmentChannelSession.Completion={result in
            switch result{case .success(let body):reply(body);case .failure(let error):reply(Self.error(error))}
        }
        do{
            switch call.method{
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
