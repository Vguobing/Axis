// Standalone synthetic tests: only fake native opener/confirmation. Never
// execute the signed stub, actual helper, model, or any app UI.
import Foundation
import CryptoKit
import Darwin

@main struct NativeModelQALauncherTest {
    @MainActor static func main() throws {
        precondition(AxisNativeQAChannelConfig.load(bundle:.main)==nil)
        let argv=CommandLine.arguments
        precondition(argv.count==7)
        let root=argv[1],socket=argv[2]
        let config=try JSONSerialization.jsonObject(with:Data(contentsOf:URL(fileURLWithPath:root+"/test-manifest.json"))) as! [String:Any]
        let manifest=try AxisNativeQAManifest(root:root,bundleID:config["bundleId"] as! String,digest:config["manifestDigest"] as! String,files:config["files"] as! [String:String])
        let before:[String:String];do{before=try manifest.verify()}catch{fatalError("manifest verification failed: \(error)")};precondition(!before.isEmpty)
        let a=String(repeating:"a",count:64),b=String(repeating:"b",count:64)
        let c=String(repeating:"c",count:64),d=String(repeating:"d",count:64)
        let scope:[String:Any]=["journalId":a,"runtimeId":b,"instanceId":c,
            "actorId":"host-admin","projectId":"aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa",
            "sessionId":"bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb","requestId":d,"approvalId":a,
            "engineId":"llama-cpp-local","modelId":AxisNativeQAScope.model,
            "modelDigest":AxisNativeQAScope.modelDigest,"modelBytes":491400064,
            "inputDigest":AxisNativeQAScope.promptDigest,"manifestDigest":manifest.digest]
        let expected:AxisNativeQAScope;do{expected=try AxisNativeQAScope(scope)}catch{fatalError("scope validation failed")}
        var wall:Int64=1_800_000_000_000,mono:Double=100,opens=0,confirms=0
        let dedicated=Bundle(url:URL(fileURLWithPath:argv[3]))!
        let ordinary=Bundle(url:URL(fileURLWithPath:argv[4]))!
        let wrongRoot=Bundle(url:URL(fileURLWithPath:argv[5]))!
        let availability=Bundle(url:URL(fileURLWithPath:argv[6]))!
        precondition(AxisNativeQAChannelConfig.load(bundle:dedicated)?.scope==expected)
        precondition(AxisNativeQAFixtureSelection.signedFixtureScope(bundle:dedicated)?.scope==expected)
        precondition(AxisNativeQAChannelConfig.load(bundle:ordinary)==nil)
        precondition(AxisNativeQAFixtureSelection.signedFixtureScope(bundle:ordinary)==nil)
        precondition(AxisNativeQAChannelConfig.load(bundle:wrongRoot)?.scope==expected)
        precondition(AxisNativeQAFixtureSelection.signedFixtureScope(bundle:wrongRoot)==nil)
        let availabilityConfig=AxisNativeQAChannelConfig.load(bundle:availability)!
        precondition(availabilityConfig.mode == .availabilityOnly && !availabilityConfig.permits("launch"))
        precondition(availabilityConfig.publicAvailabilityProfile?.keys.count==3)
        precondition(AxisNativeQAChannelConfig.load(bundle:dedicated)?.publicAvailabilityProfile==nil)
        precondition(AxisNativeQAFixtureSelection.signedDescriptor(bundle:availability)?.scope==expected)
        precondition(AxisNativeQAFixtureSelection.signedFixtureScope(bundle:availability)?.scope==expected)
        // Availability-only descriptor can be read without parent metadata;
        // actual post-selection physical validation remains fail-closed.
        let availabilityDescriptor=AxisNativeQAFixtureSelection.signedDescriptor(bundle:availability)!
        try FileManager.default.removeItem(atPath:availabilityDescriptor.root)
        precondition(AxisNativeQAFixtureSelection.signedDescriptor(bundle:availability)==availabilityDescriptor)
        precondition(AxisNativeQAFixtureSelection.signedFixtureScope(bundle:availability)==nil)
        let dedicatedPlist=URL(fileURLWithPath:argv[3]+"/Contents/Info.plist")
        let originalProfile=try Data(contentsOf:dedicatedPlist)
        var modifiedProfile=originalProfile;modifiedProfile.append(10)
        try modifiedProfile.write(to:dedicatedPlist)
        precondition(AxisNativeQAChannelConfig.load(bundle:dedicated)==nil)
        try originalProfile.write(to:dedicatedPlist)
        // Pure authorization lifecycle (no picker, credential, network).
        var proofWall=wall,proofMono=mono,proofCalls:[AxisNativeQAProofPhase]=[],released=0
        var callbacks:[(Bool)->Void]=[],results:[Bool]=[]
        let auth=AxisNativeQAAuthorization(ttl:5,now:{proofWall},monotonic:{proofMono})
        let fake=AxisNativeQAAuthorization.Credential(verify:{s,p,phase,reply in
            precondition(s==expected&&p==8788);proofCalls.append(phase);callbacks.append(reply)
        },invalidate:{released+=1})
        auth.verify(scope:expected,port:8788,phase:.availability){results.append($0)}
        precondition(results==[false]&&proofCalls.isEmpty)
        let stale=auth.beginSelection()!;precondition(auth.beginSelection()==nil)
        auth.invalidate();precondition(!auth.selectionCurrent(stale))
        precondition(!auth.install(selection:stale,scope:expected,port:8788,credential:fake)&&released==1)
        let selection=auth.beginSelection()!
        precondition(auth.selectionCurrent(selection)&&auth.install(selection:selection,scope:expected,port:8788,credential:fake))
        auth.expire(stale);precondition(auth.hasAuthorization(scope:expected,port:8788))
        auth.verify(scope:expected,port:8789,phase:.availability){results.append($0)}
        precondition(results==[false,false]&&proofCalls.isEmpty)
        auth.verify(scope:expected,port:8788,phase:.availability){results.append($0)}
        precondition(proofCalls==[.availability])
        auth.verify(scope:expected,port:8788,phase:.launch){results.append($0)}
        precondition(results.last==false&&proofCalls==[.availability]) // single flight
        callbacks[0](true);precondition(results.last==true)
        auth.verify(scope:expected,port:8788,phase:.launch){results.append($0)}
        precondition(proofCalls==[.availability,.launch])
        let count=results.count;callbacks[0](true);precondition(results.count==count) // old duplicate
        auth.invalidate();precondition(results.last==false&&released==2)
        let cancelledCount=results.count;callbacks[1](true);precondition(results.count==cancelledCount)
        precondition(!auth.hasAuthorization(scope:expected,port:8788))
        let expiring=auth.beginSelection()!
        precondition(auth.install(selection:expiring,scope:expected,port:8788,credential:fake))
        proofMono+=6;precondition(!auth.hasAuthorization(scope:expected,port:8788)&&released==3)
        let rollback=auth.beginSelection()!
        precondition(auth.install(selection:rollback,scope:expected,port:8788,credential:fake))
        proofWall+=2000;precondition(auth.hasAuthorization(scope:expected,port:8788));proofWall-=1000;precondition(!auth.hasAuthorization(scope:expected,port:8788)&&released==4)
        let revoked=auth.beginSelection()!
        precondition(auth.install(selection:revoked,scope:expected,port:8788,credential:fake))
        auth.verify(scope:expected,port:8788,phase:.launch){results.append($0)}
        callbacks.last?(false);precondition(results.last==false&&released==5 && !auth.hasAuthorization(scope:expected,port:8788))
        let nonce=String(repeating:"e",count:64)
        let args=["1024","65535","23456","34567",socket,nonce]
        var ticket:[String:Any]=["bundleId":manifest.bundleID,"manifestDigest":manifest.digest,
            "args":args,"scope":scope,"expiresAt":wall+120000]
        var outcome:AxisNativeQALaunchOutcome?
        let disabled=AxisNativeModelQALauncher(manifest:manifest,confirm:{preconditionFailure("disabled confirmation")},opener:{_,_,_ in preconditionFailure("disabled opener")})
        disabled.launch(raw:ticket,expected:expected,isCurrent:{true}){outcome=$0}
        precondition(outcome == .unavailable)
        let launcher=AxisNativeModelQALauncher(enabled:true,manifest:manifest,confirm:{confirms+=1;return true},opener:{url,received,done in
            opens+=1;precondition(url==manifest.appURL);precondition(received==args);done(true)
        },now:{wall},monotonic:{mono})
        launcher.launch(raw:ticket,expected:expected,isCurrent:{true}){outcome=$0}
        precondition(outcome == .launchRequested && opens==1 && confirms==1)
        launcher.launch(raw:ticket,expected:expected,isCurrent:{true}){outcome=$0}
        precondition(outcome == .alreadyUsed && opens==1)
        // Different nonce cannot revive same request.
        var second=ticket;second["args"]=[args[0],args[1],args[2],args[3],socket,b]
        launcher.launch(raw:second,expected:expected,isCurrent:{true}){outcome=$0}
        precondition(outcome == .alreadyUsed && opens==1)
        var differentRequest=scope;differentRequest["requestId"]=String(repeating:"f",count:64)
        let differentExpected=try AxisNativeQAScope(differentRequest)
        second["scope"]=differentRequest
        launcher.launch(raw:second,expected:differentExpected,isCurrent:{true}){outcome=$0}
        precondition(outcome == .alreadyUsed && opens==1)
        let denied=AxisNativeModelQALauncher(enabled:true,manifest:manifest,confirm:{false},opener:{_,_,_ in preconditionFailure("denied opener")},now:{wall},monotonic:{mono})
        denied.launch(raw:ticket,expected:expected,isCurrent:{true}){outcome=$0}
        precondition(outcome == .cancelled)
        denied.launch(raw:ticket,expected:expected,isCurrent:{true}){outcome=$0}
        precondition(outcome == .alreadyUsed)
        for key in ["journalId","runtimeId","instanceId","projectId","sessionId","requestId","approvalId","modelDigest","inputDigest","manifestDigest"] {
            var mutated=scope;mutated[key]=String(repeating:"f",count:64);var raw=ticket;raw["scope"]=mutated
            let candidate=AxisNativeModelQALauncher(enabled:true,manifest:manifest,confirm:{preconditionFailure("bad scope")},opener:{_,_,_ in preconditionFailure("bad scope")},now:{wall},monotonic:{mono})
            candidate.launch(raw:raw,expected:expected,isCurrent:{true}){outcome=$0}
            precondition(outcome == .invalid)
        }
        let malformed=AxisNativeModelQALauncher(enabled:true,manifest:manifest,confirm:{preconditionFailure("malformed")},opener:{_,_,_ in preconditionFailure("malformed")},now:{wall},monotonic:{mono})
        for bad in [
            [args[0],args[1],args[2],args[3],"/private/tmp/axis-native-supervised-AbCd12/probe.sock",nonce],
            ["01024",args[1],args[2],args[3],socket,nonce],
            [args[0],args[1],args[2],args[3],socket,nonce+"\n"],
            args+["--prompt","arbitrary"]
        ] {
            var raw=ticket;raw["args"]=bad
            malformed.launch(raw:raw,expected:expected,isCurrent:{true}){outcome=$0};precondition(outcome == .invalid)
        }
        for extra in ["app","path","prompt","modelPath","url"] {
            var raw=ticket;raw[extra]="/arbitrary"
            malformed.launch(raw:raw,expected:expected,isCurrent:{true}){outcome=$0};precondition(outcome == .invalid)
        }
        var raw=ticket;raw["expiresAt"]=wall+120001
        malformed.launch(raw:raw,expected:expected,isCurrent:{true}){outcome=$0};precondition(outcome == .invalid)
        let expiration=AxisNativeModelQALauncher(enabled:true,manifest:manifest,confirm:{wall+=120001;mono+=121;return true},opener:{_,_,_ in preconditionFailure("expired")},now:{wall},monotonic:{mono})
        expiration.launch(raw:ticket,expected:expected,isCurrent:{true}){outcome=$0};precondition(outcome == .expired)
        wall=1_800_000_000_000;mono=100;ticket["expiresAt"]=wall+120000
        var current=true
        let revoke=AxisNativeModelQALauncher(enabled:true,manifest:manifest,confirm:{current=false;return true},opener:{_,_,_ in preconditionFailure("revoked")},now:{wall},monotonic:{mono})
        revoke.launch(raw:ticket,expected:expected,isCurrent:{current}){outcome=$0};precondition(outcome == .scopeChanged)
        current=true
        var callback:((Bool)->Void)?
        let delayed=AxisNativeModelQALauncher(enabled:true,manifest:manifest,confirm:{true},opener:{_,_,done in callback=done},now:{wall},monotonic:{mono})
        delayed.launch(raw:ticket,expected:expected,isCurrent:{current}){outcome=$0}
        delayed.cancelPending();precondition(outcome == .launchUnknown);callback?(true);precondition(outcome == .launchUnknown)
        let late=AxisNativeModelQALauncher(enabled:true,manifest:manifest,confirm:{true},opener:{_,_,done in callback=done},now:{wall},monotonic:{mono})
        late.launch(raw:ticket,expected:expected,isCurrent:{current}){outcome=$0}
        current=false;callback?(true);precondition(outcome == .launchUnknown);current=true
        let changedSocket=AxisNativeModelQALauncher(enabled:true,manifest:manifest,confirm:{
            precondition(chmod(socket,0o666)==0);return true
        },opener:{_,_,_ in preconditionFailure("replaced socket")},now:{wall},monotonic:{mono})
        changedSocket.launch(raw:ticket,expected:expected,isCurrent:{true}){outcome=$0};precondition(outcome == .invalid)
        precondition(chmod(socket,0o600)==0)
        let plist=URL(fileURLWithPath:manifest.appURL.path+"/Contents/Info.plist")
        let original=try Data(contentsOf:plist)
        let altered=AxisNativeModelQALauncher(enabled:true,manifest:manifest,confirm:{
            try! Data("mutated synthetic fixture".utf8).write(to:plist);return true
        },opener:{_,_,_ in preconditionFailure("tampered")},now:{wall},monotonic:{mono})
        altered.launch(raw:ticket,expected:expected,isCurrent:{true}){outcome=$0}
        precondition(outcome == .invalid)
        try original.write(to:plist)
        print("PASS (standalone native manifest/signature, exact ticket/scope, one explicit fake opener, cancellation/revocation/expiry/tampering; NO APP/MODEL)")
    }
}
