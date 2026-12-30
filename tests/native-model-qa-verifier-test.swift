// Native fixture verifier CLI tests. Reads ONLY the test-created exact
// private token file; no actual user credential, UI, model or provider.
import Foundation

@main struct NativeModelQAVerifierTest {
    @MainActor static func main() throws {
        precondition(AxisNativeQAFixtureSelection.signedFixtureScope(bundle:.main)==nil)
        let args=CommandLine.arguments;precondition(args.count==3)
        let root=args[1],mode=args[2]
        let input=FileHandle.standardInput.readDataToEndOfFile()
        precondition(input.count<=4096)
        let cfg=try JSONSerialization.jsonObject(with:input) as! [String:Any]
        let scope=try AxisNativeQAScope(cfg["scope"] as! [String:Any]),port=cfg["port"] as! Int
        let c:AxisNativeQAFixtureCredentialScope;do{c=try AxisNativeQAFixtureCredentialScope(root:root,scope:scope,port:port)}catch{fatalError("fixture root rejected")}
        if mode=="token-rejected"{
            precondition((try? c.readSelectedFixtureToken(c.expectedFile))==nil)
            print("PASS (native synthetic fixture proof mode token-rejected; NO MODEL/APP)")
            return
        }
        var released=0
        let v:AxisNativeQAFixtureVerifier;do{v=try AxisNativeQAFixtureVerifier(selected:c.expectedFile,credentialScope:c,timeout:mode=="timeout" ? 0.2 : 3,releaseSelectedScope:{released+=1})}catch{fatalError("synthetic token rejected")}
        var wrong=scope.strings.reduce(into:[String:Any]()){$0[$1.key]=$1.value};wrong["modelBytes"]=491400064
        wrong["sessionId"]="ffffffff-ffff-4fff-8fff-ffffffffffff"
        let wrongScope=try AxisNativeQAScope(wrong)
        precondition(!v.verify(scope:wrongScope,port:port,phase:.availability))
        precondition(!v.verify(scope:scope,port:port==65535 ? port-1 : port+1,phase:.availability))
        precondition((try? c.readSelectedFixtureToken(URL(fileURLWithPath:root+"/wrong-token")))==nil)
        if mode=="availability" {
            precondition(v.verify(scope:scope,port:port,phase:.availability),v.lastTestStage)
            precondition(!v.verify(scope:scope,port:port,phase:.launch))
        }else if mode=="launch"{
            precondition(v.verify(scope:scope,port:port,phase:.launch),v.lastTestStage)
        }else if mode=="cancel"{
            let done=DispatchSemaphore(value:0)
            DispatchQueue.global().async {
                precondition(!v.verify(scope:scope,port:port,phase:.availability));done.signal()
            }
            Thread.sleep(forTimeInterval:0.15);v.invalidate()
            precondition(done.wait(timeout:.now()+2) == .success)
        }else{
            precondition(!v.verify(scope:scope,port:port,phase:.availability))
        }
        v.invalidate();v.invalidate();precondition(released==1 && !v.verify(scope:scope,port:port,phase:.availability))
        print("PASS (native synthetic fixture proof mode \(mode); NO MODEL/APP)")
    }
}
