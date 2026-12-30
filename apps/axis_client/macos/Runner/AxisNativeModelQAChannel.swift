// Explicitly dormant native channel. No trusted native verifier is wired
// by the current product; never read the user's existing token/bookmark.
import AppKit
import Foundation
import Security
#if !AXIS_NATIVE_QA_CHANNEL_TEST
import FlutterMacOS
#endif

struct AxisNativeQAChannelConfig {
    let manifest: AxisNativeQAManifest
    let scope: AxisNativeQAScope
    let port: Int
    static func load(bundle: Bundle) -> Self? {
        // Dedicated signed QA product only; production Info.plist does not
        // contain these keys. No config/path/identity from renderer.
        guard bundle.bundleIdentifier=="com.axis.local.nativeModelQAClient",
              let gate=bundle.object(forInfoDictionaryKey:"AxisNativeModelQATestEnabled") as? NSNumber,
              CFGetTypeID(gate)==CFBooleanGetTypeID(),gate.boolValue,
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
        var code:SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundle.bundleURL as CFURL,[],&code)==errSecSuccess,let code=code,
              SecStaticCodeCheckValidity(code,SecCSFlags(rawValue:kSecCSStrictValidate|kSecCSCheckNestedCode),nil)==errSecSuccess
        else{return nil}
        return Self(manifest:manifest,scope:scope,port:portNumber.intValue)
    }
}

#if !AXIS_NATIVE_QA_CHANNEL_TEST
@MainActor
final class AxisNativeModelQAChannel {
    // Future native-only verifier must independently prove the signed pinned
    // disposable host scope with its separately authorized fixture credential.
    // It is never supplied by Dart/Flutter, a boolean HTTP response or a
    // remembered real user token. Current Main registers nil => unavailable.
    typealias TrustedVerifier = (AxisNativeQAScope,Int,@escaping(Bool)->Void)->Void
    private weak var window:NSWindow?
    private let channel:FlutterMethodChannel
    private let verifier:TrustedVerifier?
    private var generation=0,active=false,consent=false
    private var pendingResult:FlutterResult?
    private var observers:[NSObjectProtocol]=[]
    private var launcher:AxisNativeModelQALauncher?
    init(window:NSWindow,messenger:FlutterBinaryMessenger,trustedVerifier:TrustedVerifier?=nil){
        self.window=window;self.verifier=trustedVerifier
        channel=FlutterMethodChannel(name:"axis/native-model-qa",binaryMessenger:messenger)
        channel.setMethodCallHandler{[weak self] call,result in
            DispatchQueue.main.async{ self?.handle(call,result) ?? result(["state":"unavailable"]) }
        }
        for name in [NSApplication.didResignActiveNotification,NSWindow.willCloseNotification]{
            let object:Any?=name==NSWindow.willCloseNotification ? window : NSApp
            observers.append(NotificationCenter.default.addObserver(forName:name,object:object,queue:.main){[weak self] _ in
                // Notification is delivered on main queue by registration.
                MainActor.assumeIsolated {self?.invalidate()}
            })
        }
    }
    func invalidate(){
        generation+=1;consent=false;active=false
        let reply=pendingResult;pendingResult=nil
        launcher?.cancelPending();reply?(["state":"launchUnknown"])
    }
    private func handle(_ call: FlutterMethodCall,_ result:@escaping FlutterResult){
        if call.method=="cancel"{ guard call.arguments==nil else{result(["state":"invalid"]);return}
            invalidate();result(["state":"cancelled"]);return }
        guard ["availability","launch"].contains(call.method) else{result(FlutterMethodNotImplemented);return}
        // Absent independently trusted native verifier is a hard gate;
        // do not even load config/manifest or touch any credential.
        guard let verifier=verifier,let config=AxisNativeQAChannelConfig.load(bundle:.main),
              let window=window,window.isVisible,NSApp.isActive
        else{result(["state":"unavailable"]);return}
        guard !active,let args=call.arguments as? [String:Any] else{result(["state":"invalid"]);return}
        let isLaunch=call.method=="launch",keys:Set<String>=isLaunch ? ["scope","port","ticket"]:["scope","port"]
        guard Set(args.keys)==keys,let rawScope=args["scope"] as? [String:Any],
              let scope=try? AxisNativeQAScope(rawScope),scope==config.scope,
              let port=args["port"] as? NSNumber,CFGetTypeID(port)==CFNumberGetTypeID(),!CFNumberIsFloatType(port),port.intValue==config.port,
              !isLaunch||args["ticket"] is [String:Any] else{result(["state":"invalid"]);return}
        generation+=1;active=true;pendingResult=result;let epoch=generation
        func current()->Bool{active&&generation==epoch&&window.isVisible&&NSApp.isActive}
        func finish(_ state:String){
            guard current() else{return};active=false;consent=false
            let reply=pendingResult;pendingResult=nil;reply?(["state":state])
        }
        // Native-owned verifier is asynchronous and may fail/return late.
        DispatchQueue.main.asyncAfter(deadline:.now()+20){[weak self] in
            guard let self=self,self.generation==epoch,self.active else{return};self.invalidate()
        }
        var firstProofSeen=false
        verifier(scope,config.port){[weak self] ok in
            DispatchQueue.main.async{
                guard let self=self,current(),!firstProofSeen else{return};firstProofSeen=true
                guard ok,(try? config.manifest.verify()) != nil else{finish("unavailable");return}
                if !isLaunch{finish("available");return}
                // Confirm exactly once from native UI, not supplied by
                // renderer and not inferred from a host approval.
                let alert=NSAlert();alert.messageText="打开本地模型验证程序？"
                alert.informativeText="只打开固定的独立测试程序；之后仍需选择已核验模型文件并明确点击运行。"
                alert.addButton(withTitle:"打开");alert.addButton(withTitle:"取消")
                guard alert.runModal() == .alertFirstButtonReturn else{finish("cancelled");return}
                guard current() else{return}
                // Reproof after explicit human confirmation; no cached
                // renderer authority across an asynchronous native step.
                var secondProofSeen=false
                verifier(scope,config.port){[weak self] proved in
                    DispatchQueue.main.async{
                        guard let self=self,current(),!secondProofSeen else{return};secondProofSeen=true
                        guard proved,let ticket=args["ticket"] as? [String:Any] else{finish("scopeChanged");return}
                        self.consent=true
                        if self.launcher==nil{
                            self.launcher=AxisNativeModelQALauncher(enabled:true,manifest:config.manifest,confirm:{[weak self] in
                                guard let self=self,self.consent else{return false};self.consent=false;return true
                            })
                        }
                        self.launcher?.launch(raw:ticket,expected:scope,isCurrent:current){outcome in finish(outcome.rawValue)}
                    }
                }
            }
        }
    }
    deinit{for o in observers{NotificationCenter.default.removeObserver(o)}}
}
#endif
