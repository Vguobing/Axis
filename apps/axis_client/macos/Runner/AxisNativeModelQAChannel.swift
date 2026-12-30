// Ordinary signed product stays dormant. Only a separately signed exact
// dedicated fixture profile can explicitly select its temporary read-only
// token; never read the user's existing token/bookmark.
import AppKit
import Foundation
import Security
#if !AXIS_NATIVE_QA_CHANNEL_TEST
import FlutterMacOS
#endif

enum AxisNativeQAProfileMode:String {case launch,availabilityOnly="availability-only"}
struct AxisNativeQAChannelConfig {
    let mode:AxisNativeQAProfileMode
    let manifest: AxisNativeQAManifest
    let scope: AxisNativeQAScope
    let port: Int
    static func load(bundle: Bundle) -> Self? {
        // Dedicated signed QA product only; production Info.plist does not
        // contain these keys. No config/path/identity from renderer.
        guard bundle.bundleIdentifier=="com.axis.local.nativeModelQAClient",
              let gate=bundle.object(forInfoDictionaryKey:"AxisNativeModelQATestEnabled") as? NSNumber,
              CFGetTypeID(gate)==CFBooleanGetTypeID(),gate.boolValue,
              let modeValue=bundle.object(forInfoDictionaryKey:"AxisNativeModelQATestMode") as? String,let mode=AxisNativeQAProfileMode(rawValue:modeValue),
              let raw=bundle.object(forInfoDictionaryKey:"AxisNativeModelQATestManifest") as? [String:Any],
              Set(raw.keys)==Set(["root","bundleId","manifestDigest","files"]),
              let root=raw["root"] as? String,let bundleId=raw["bundleId"] as? String,
              let digest=raw["manifestDigest"] as? String,let files=raw["files"] as? [String:String],
              let scopeRaw=bundle.object(forInfoDictionaryKey:"AxisNativeModelQATestScope") as? [String:Any],
              let portNumber=bundle.object(forInfoDictionaryKey:"AxisNativeModelQATestPort") as? NSNumber,
              CFGetTypeID(portNumber)==CFNumberGetTypeID(),!CFNumberIsFloatType(portNumber),
              (1024...65535).contains(portNumber.intValue),
              let manifest=try? AxisNativeQAManifest(root:root,bundleID:bundleId,digest:digest,files:files),
              let scope=try? AxisNativeQAScope(scopeRaw),scope.strings["manifestDigest"]==manifest.digest
        else{return nil}
        var code:SecStaticCode?;var info:CFDictionary?
        guard SecStaticCodeCreateWithPath(bundle.bundleURL as CFURL,[],&code)==errSecSuccess,let code=code,
              SecStaticCodeCheckValidity(code,SecCSFlags(rawValue:kSecCSStrictValidate|kSecCSCheckNestedCode|kSecCSCheckAllArchitectures),nil)==errSecSuccess,
              SecCodeCopySigningInformation(code,SecCSFlags(rawValue:kSecCSSigningInformation),&info)==errSecSuccess,
              let signing=info as? [String:Any],signing[kSecCodeInfoIdentifier as String] as? String==bundle.bundleIdentifier
        else{return nil}
        return Self(mode:mode,manifest:manifest,scope:scope,port:portNumber.intValue)
    }
    var publicAvailabilityProfile:[String:Any]?{
        guard mode == .availabilityOnly else{return nil}
        var values:[String:Any]=scope.strings;values["modelBytes"]=491400064
        return ["state":"profile","scope":values,"port":port]
    }
    func permits(_ method:String)->Bool{mode == .launch || method != "launch"}
}

// Native-owned, testable ephemeral selection/proof lease. It cannot read
// credentials or perform network I/O by itself. Only explicit selection can
// install a verifier; no availability call creates a lease.
@MainActor
final class AxisNativeQAAuthorization {
    typealias TrustedVerifier = (AxisNativeQAScope,Int,AxisNativeQAProofPhase,@escaping(Bool)->Void)->Void
    struct Credential {
        let verify:TrustedVerifier
        let invalidate:()->Void
    }
    private struct Slot {
        let id:UUID
        let scope:AxisNativeQAScope
        let port:Int
        let wall:Int64
        let mono:TimeInterval
        let credential:Credential
    }
    private var selecting:UUID?,slot:Slot?,checking=false,proofID:UUID?
    private var pendingProof:((Bool)->Void)?
    private var lastWall:Int64=0,lastMono:TimeInterval=0
    private let now:()->Int64
    private let monotonic:()->TimeInterval
    private let ttl:TimeInterval
    init(ttl:TimeInterval=300,now:@escaping()->Int64={Int64(Date().timeIntervalSince1970*1000)},
         monotonic:@escaping()->TimeInterval={ProcessInfo.processInfo.systemUptime}){
        self.ttl=min(300,max(1,ttl));self.now=now;self.monotonic=monotonic
    }
    private func fresh(_ s:Slot)->Bool{
        let w=now(),m=monotonic()
        guard w>=s.wall,m>=s.mono,w>=lastWall,m>=lastMono,Double(w-s.wall)<ttl*1000,m-s.mono<ttl else{return false}
        lastWall=w;lastMono=m;return true
    }
    func hasAuthorization(scope:AxisNativeQAScope,port:Int)->Bool{
        guard let s=slot else{return false}
        guard fresh(s) else{invalidate();return false}
        return s.scope==scope&&s.port==port
    }
    func beginSelection()->UUID?{
        if let s=slot {if fresh(s){return nil};invalidate()}
        guard selecting==nil,!checking else{return nil}
        let id=UUID();selecting=id;return id
    }
    func selectionCurrent(_ id:UUID)->Bool{selecting==id}
    func install(selection id:UUID,scope:AxisNativeQAScope,port:Int,credential:Credential)->Bool{
        guard selecting==id,slot==nil else{credential.invalidate();return false}
        selecting=nil;lastWall=now();lastMono=monotonic();slot=Slot(id:id,scope:scope,port:port,wall:lastWall,mono:lastMono,credential:credential);return true
    }
    func cancelSelection(_ id:UUID){if selecting==id{selecting=nil}}
    func expire(_ id:UUID){if slot?.id==id{invalidate()}}
    func verify(scope:AxisNativeQAScope,port:Int,phase:AxisNativeQAProofPhase,completion:@escaping(Bool)->Void){
        guard hasAuthorization(scope:scope,port:port),!checking,let s=slot else{completion(false);return}
        checking=true;pendingProof=completion
        let proof=UUID();proofID=proof
        s.credential.verify(scope,port,phase){[weak self] ok in
            guard let self=self,let active=self.slot,active.id==s.id,self.checking,self.proofID==proof else{return}
            let reply=self.pendingProof;self.pendingProof=nil;self.checking=false;self.proofID=nil
            let valid=ok&&self.fresh(active)
            if !valid {self.invalidate()}
            reply?(valid)
        }
    }
    func invalidate(){
        let old=slot,reply=pendingProof
        selecting=nil;slot=nil;checking=false;pendingProof=nil;proofID=nil
        old?.credential.invalidate();reply?(false)
    }
}

#if !AXIS_NATIVE_QA_CHANNEL_TEST
@MainActor
final class AxisNativeModelQAChannel {
    private weak var window:NSWindow?
    private let channel:FlutterMethodChannel
    private let authorization=AxisNativeQAAuthorization()
    private var generation=0,active=false,consent=false
    private var pendingResult:FlutterResult?
    private var observers:[NSObjectProtocol]=[]
    private var launcher:AxisNativeModelQALauncher?
    init(window:NSWindow,messenger:FlutterBinaryMessenger){
        self.window=window
        channel=FlutterMethodChannel(name:"axis/native-model-qa",binaryMessenger:messenger)
        channel.setMethodCallHandler{[weak self] call,result in
            DispatchQueue.main.async{ self?.handle(call,result) ?? result(["state":"unavailable"]) }
        }
        for name in [NSApplication.didResignActiveNotification,NSWindow.willCloseNotification]{
            let object:Any?=name==NSWindow.willCloseNotification ? window : NSApp
            observers.append(NotificationCenter.default.addObserver(forName:name,object:object,queue:.main){[weak self] _ in
                MainActor.assumeIsolated {self?.invalidate()}
            })
        }
    }
    func invalidate(){
        generation+=1;consent=false;active=false
        let reply=pendingResult;pendingResult=nil
        authorization.invalidate();launcher?.cancelPending();reply?(["state":"launchUnknown"])
    }
    private func handle(_ call: FlutterMethodCall,_ result:@escaping FlutterResult){
        if call.method=="cancel"{ guard call.arguments==nil else{result(["state":"invalid"]);return}
            invalidate();result(["state":"cancelled"]);return }
        guard ["profile","authorizeFixture","availability","launch"].contains(call.method) else{result(FlutterMethodNotImplemented);return}
        // Standard signed bundle ID and ordinary Info.plist never pass.
        // No actual token, remembered bookmark, manifest or host contact
        // is touched in the ordinary product.
        guard let config=AxisNativeQAChannelConfig.load(bundle:.main),
              AxisNativeQAFixtureSelection.signedDescriptor(bundle:.main) != nil,
              let window=window,window.isVisible,NSApp.isActive
        else{result(["state":"unavailable"]);return}
        if call.method=="profile"{
            guard call.arguments==nil,let profile=config.publicAvailabilityProfile else{result(["state":"unavailable"]);return}
            result(profile);return
        }
        // Availability-only signed profile has no native launcher authority,
        // even if the renderer supplies a valid or forged ticket.
        guard config.permits(call.method) else{result(["state":"unavailable"]);return}
        guard !active,let args=call.arguments as? [String:Any] else{result(["state":"invalid"]);return}
        let isLaunch=call.method=="launch",isAuthorize=call.method=="authorizeFixture"
        let keys:Set<String>=isLaunch ? ["scope","port","ticket"]:["scope","port"]
        guard Set(args.keys)==keys,let rawScope=args["scope"] as? [String:Any],
              let scope=try? AxisNativeQAScope(rawScope),scope==config.scope,
              let port=args["port"] as? NSNumber,CFGetTypeID(port)==CFNumberGetTypeID(),!CFNumberIsFloatType(port),port.intValue==config.port,
              !isLaunch||args["ticket"] is [String:Any] else{result(["state":"invalid"]);return}
        // Availability never selects/reads anything or contacts a host
        // before the explicit separate authorizeFixture user action.
        if !isAuthorize && !authorization.hasAuthorization(scope:scope,port:config.port){
            result(["state":"unavailable"]);return
        }
        generation+=1;active=true;pendingResult=result;let epoch=generation
        func current()->Bool{active&&generation==epoch&&window.isVisible&&NSApp.isActive}
        func finish(_ state:String){
            guard current() else{return};active=false;consent=false
            let reply=pendingResult;pendingResult=nil;reply?(["state":state])
        }
        // Selection may take up to 120s; ordinary proof+confirm at most 20s.
        DispatchQueue.main.asyncAfter(deadline:.now()+(isAuthorize ? 120:20)){[weak self] in
            guard let self=self,self.generation==epoch,self.active else{return};self.invalidate()
        }
        if isAuthorize{
            guard config.mode == .availabilityOnly || (try? config.manifest.verify()) != nil else{finish("unavailable");return}
            guard let lease=authorization.beginSelection() else{finish("unavailable");return}
            // This is the only path that opens a native selection dialog.
            // Exact signed fixture config + explicit native file choice.
            AxisNativeQAFixtureSelection.selectExplicitly(bundle:.main,window:window,isCurrent:{
                current()&&self.authorization.selectionCurrent(lease)
            }){[weak self] verifier in
                guard let self=self,current() else{verifier?.invalidate();return}
                guard let verifier=verifier else{self.authorization.cancelSelection(lease);finish("cancelled");return}
                let credential=AxisNativeQAAuthorization.Credential(verify:{s,p,phase,done in
                    verifier.verifyAsync(scope:s,port:p,phase:phase,completion:done)
                },invalidate:{verifier.invalidate()})
                guard self.authorization.install(selection:lease,scope:scope,port:config.port,credential:credential) else{finish("unavailable");return}
                DispatchQueue.main.asyncAfter(deadline:.now()+300){[weak self] in self?.authorization.expire(lease)}
                self.authorization.verify(scope:scope,port:config.port,phase:.availability){ok in
                    guard current() else{return};finish(ok ? "available":"unavailable")
                }
            }
            return
        }
        let phase:AxisNativeQAProofPhase=isLaunch ? .launch:.availability
        authorization.verify(scope:scope,port:config.port,phase:phase){[weak self] ok in
            guard let self=self,current() else{return}
            guard ok,config.mode == .availabilityOnly || (try? config.manifest.verify()) != nil else{self.authorization.invalidate();finish("unavailable");return}
            if !isLaunch{finish("available");return}
            guard let ticket=args["ticket"] as? [String:Any],
                  AxisNativeModelQALauncher.preflight(raw:ticket,manifest:config.manifest,expected:scope,now:Int64(Date().timeIntervalSince1970*1000))
            else{self.authorization.invalidate();finish("invalid");return}
            let alert=NSAlert();alert.messageText="打开本地模型验证程序？"
            alert.informativeText="只打开固定的独立测试程序；之后仍需选择已核验模型文件并明确点击运行。"
            alert.addButton(withTitle:"打开");alert.addButton(withTitle:"取消")
            guard alert.runModal() == .alertFirstButtonReturn else{self.authorization.invalidate();finish("cancelled");return}
            guard current() else{return}
            // Independent fresh launch-phase proof after native consent.
            self.authorization.verify(scope:scope,port:config.port,phase:.launch){[weak self] proved in
                guard let self=self,current() else{return}
                guard proved else{finish("scopeChanged");return}
                self.consent=true
                if self.launcher==nil{
                    self.launcher=AxisNativeModelQALauncher(enabled:true,manifest:config.manifest,confirm:{[weak self] in
                        guard let self=self,self.consent else{return false};self.consent=false;return true
                    })
                }
                self.launcher?.launch(raw:ticket,expected:scope,isCurrent:{
                    current()&&self.authorization.hasAuthorization(scope:scope,port:config.port)
                }){ outcome in
                    self.authorization.invalidate();finish(outcome.rawValue)
                }
            }
        }
    }
    deinit{for o in observers{NotificationCenter.default.removeObserver(o)}}
}
#endif
