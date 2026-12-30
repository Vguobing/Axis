import Foundation
import SQLite3
import Darwin

private enum Failure:Error{case failed}
private func check(_ x:Bool)throws{if !x{throw Failure.failed}}
private func deny(_ e:AxisLocalProviderError,_ body:()throws->Void)throws{
    do{try body()}catch let actual as AxisLocalProviderError{try check(actual==e);return};throw Failure.failed
}
private let at:Int64=1_800_000_000_000
private final class Clock:@unchecked Sendable{
    private let lock=NSLock();private var value=at
    func now()->Int64{lock.lock();defer{lock.unlock()};return value}
    func advance(_ n:Int64){lock.lock();value+=n;lock.unlock()}
}
private func facts(enabled:Bool=true,valid:Bool=true,debug:Bool=false,profile:Bool=true)->AxisLocalProviderSigningFacts{
    AxisLocalProviderSigningFacts(featureEnabled:enabled,validSignature:valid,hardenedRuntime:true,debugAttachAllowed:debug,profileAuthorizesGroup:profile,
        teamId:"FAKETEAM01",bundleId:"org.axis.native.local.fixture",applicationId:"FAKETEAM01.org.axis.native.local.fixture",privateGroup:"FAKETEAM01.org.axis.native.local.fixture")
}
private func intent(_ action:AxisLocalProviderAction,_ receipt:AxisLocalProviderReceipt?=nil,expiry:Int64?=nil,id:String=UUID().uuidString.lowercased())throws->AxisLocalProviderIntent{
    try AxisLocalProviderIntent(action:action,intentId:id,accountRef:receipt?.accountRef,credentialEpoch:receipt?.credentialEpoch,
        attemptId:[.bind,.cancel].contains(action) ? receipt?.attemptId:nil,authorizationExpiresAt:expiry)
}
private func apply(_ ledger:AxisNativeLocalProviderLedger,_ i:AxisLocalProviderIntent)throws->AxisLocalProviderReceipt{
    try ledger.execute(ledger.claim(i,confirmed:true),confirmed:true)
}
private func bind(_ ledger:AxisNativeLocalProviderLedger,_ receipt:AxisLocalProviderReceipt,now:Int64=at)throws->(AxisLocalProviderIntent,AxisLocalProviderReceipt,AxisDeepSeekNativeCredentialMetadata){
    let i=try intent(.bind,receipt,expiry:now+600_000),t=try ledger.claim(i,confirmed:true),a=try ledger.authorizeNativeDispatch(t,confirmed:true)
    let m=try AxisDeepSeekNativeCredentialMetadata(attempt:a,credentialRef:"nativecred-"+UUID().uuidString.lowercased())
    try check(ledger.permitsPending(m));let r=try ledger.execute(t,confirmed:true,evidence:m)
    try check(!ledger.permitsPending(m));return(i,r,m)
}
private func query(_ file:String,_ sql:String)throws->[String]{
    var db:OpaquePointer?;guard sqlite3_open_v2(file,&db,SQLITE_OPEN_READONLY,nil)==SQLITE_OK,let db else{throw Failure.failed}
    defer{sqlite3_close(db)};var stmt:OpaquePointer?
    guard sqlite3_prepare_v2(db,sql,-1,&stmt,nil)==SQLITE_OK,let stmt else{throw Failure.failed}
    defer{sqlite3_finalize(stmt)};var rows=[String]()
    while true{
        let rc=sqlite3_step(stmt);if rc==SQLITE_DONE{return rows}
        guard rc==SQLITE_ROW,let p=sqlite3_column_text(stmt,0) else{throw Failure.failed};rows.append(String(cString:p))
    }
}
private func fixtureSQL(_ file:String,_ command:String)throws{
    var db:OpaquePointer?;guard sqlite3_open_v2(file,&db,SQLITE_OPEN_READWRITE,nil)==SQLITE_OK,let db else{throw Failure.failed}
    defer{sqlite3_close(db)};guard sqlite3_exec(db,command,nil,nil,nil)==SQLITE_OK else{throw Failure.failed}
}
@main private struct Tests{
    static func main()throws{
        let owner=try AxisLocalProviderOwner(facts())
        if CommandLine.arguments.count==4,CommandLine.arguments[1]=="--claim"{
            let l=try AxisNativeLocalProviderLedger(directory:CommandLine.arguments[2],mode:.open,owner:owner,clock:{at})
            let i=try intent(.begin,id:CommandLine.arguments[3]);_ = try l.claim(i,confirmed:true)
            exit(0) // actual process loss after durable claim
        }
        if CommandLine.arguments.count==6,CommandLine.arguments[1]=="--native-claim"{
            let l=try AxisNativeLocalProviderLedger(directory:CommandLine.arguments[2],mode:.open,owner:owner,clock:{at})
            let i=try AxisLocalProviderIntent(action:.bind,intentId:CommandLine.arguments[3],accountRef:CommandLine.arguments[4],credentialEpoch:1,attemptId:CommandLine.arguments[5],authorizationExpiresAt:at+600000)
            let t=try l.claim(i,confirmed:true);_ = try l.authorizeNativeDispatch(t,confirmed:true);exit(0)
        }
        try deny(.unavailable){_ = try AxisLocalProviderOwner(facts(enabled:false))}
        try deny(.unavailable){_ = try AxisLocalProviderOwner(facts(valid:false))}
        try deny(.unavailable){_ = try AxisLocalProviderOwner(facts(debug:true))}
        try deny(.unavailable){_ = try AxisLocalProviderOwner(facts(profile:false))}
        let dir=FileManager.default.temporaryDirectory.appendingPathComponent("axis-native-local-ledger-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer{try? FileManager.default.removeItem(at:dir)}
        let path=dir.resolvingSymlinksInPath().path,clock=Clock()
        var l=try AxisNativeLocalProviderLedger(directory:path,mode:.create,owner:owner,clock:{clock.now()})
        let scope=l.scope;try check(scope.installationId != scope.registryId)
        let ns=scope.privateVaultNamespace;try check(ns.installDigest != scope.installationId && ns.registryDigest != scope.registryId)
        let i=try intent(.begin);try check(try l.lookup(i) == .unknown)
        let t=try l.claim(i,confirmed:true);try check(try l.list().isEmpty && l.lookup(i) == .unknown)
        let before=try query(path+"/accounts.sqlite","SELECT last_seen FROM meta")
        clock.advance(1000);try check(try l.lookup(i) == .unknown)
        try check(try query(path+"/accounts.sqlite","SELECT last_seen FROM meta")==before)
        let other=try AxisNativeLocalProviderLedger(directory:path,mode:.open,owner:owner,clock:{clock.now()})
        try deny(.intentConsumed){_ = try other.execute(t,confirmed:true)}
        try deny(.intentConsumed){_ = try other.claim(i,confirmed:true)};other.close()
        let a=try l.execute(t,confirmed:true);try check(try l.lookup(i) == .confirmed(a,committedAt:at+1000))
        try deny(.intentConsumed){_ = try l.execute(t,confirmed:true)}
        l.close();l=try AxisNativeLocalProviderLedger(directory:path,mode:.open,owner:owner,clock:{clock.now()})
        try check(l.scope==scope);try check(try l.lookup(i) == .confirmed(a,committedAt:at+1000))
        print("PASS: signed-eligibility fail closed, explicit native registry scope, read-only lookup, exact durable claim and restart receipt")
        let (bi,b,metadata)=try bind(l,a,now:clock.now())
        try check(try l.list().first?.authorization=="configured_not_verified")
        let history=try l.lookup(bi);try check(history == .confirmed(b,committedAt:clock.now()))
        let re=try apply(l,intent(.reauthorize,b));try check(re.credentialEpoch==2)
        try check(l.currentNativeBinding(try metadata.binding)==nil)
        let (ri,r,newMetadata)=try bind(l,re,now:clock.now())
        try check(r.credentialEpoch==2 && r.accountRef==b.accountRef)
        let refresh=UUID().uuidString.lowercased()
        try check(try l.consumeRefresh(accountRef:r.accountRef,credentialEpoch:r.credentialEpoch,intentId:refresh,confirmed:true)==newMetadata)
        try deny(.intentConsumed){_ = try l.consumeRefresh(accountRef:r.accountRef,credentialEpoch:r.credentialEpoch,intentId:refresh,confirmed:true)}
        try deny(.stateDenied){_ = try l.consumeRefresh(accountRef:b.accountRef,credentialEpoch:1,intentId:UUID().uuidString.lowercased(),confirmed:true)}
        _=try apply(l,intent(.revoke,r));try check(l.currentNativeBinding(try newMetadata.binding)==nil)
        try check(try l.lookup(bi)==history && l.lookup(ri) == .confirmed(r,committedAt:clock.now()))
        let reject=try intent(.disable,r),claim=try l.claim(reject,confirmed:true)
        try deny(.stateDenied){_ = try l.execute(claim,confirmed:true)}
        try check(try l.lookup(reject) == .rejected(rejectedAt:clock.now()))
        let raw=try query(path+"/accounts.sqlite","SELECT binding||COALESCE(receipt,'') FROM claims")
        try check(raw.allSatisfy{!$0.contains("nativecred-")})
        print("PASS: exact private bind, reauthorize epoch, one-shot refresh, revoked old generation, historical receipts and narrow local rejection")
        let second=try apply(l,intent(.begin)),pending=try intent(.bind,second,expiry:clock.now()+600000)
        let ct=try l.claim(pending,confirmed:true),attempt=try l.authorizeNativeDispatch(ct,confirmed:true)
        let m=try AxisDeepSeekNativeCredentialMetadata(attempt:attempt,credentialRef:"nativecred-"+UUID().uuidString.lowercased())
        try check(l.permitsPending(m));l.close()
        l=try AxisNativeLocalProviderLedger(directory:path,mode:.open,owner:owner,clock:{clock.now()})
        try check(try l.lookup(pending) == .unknown && l.pending().contains(pending))
        try deny(.intentConsumed){_ = try l.execute(ct,confirmed:true,evidence:m)}
        try deny(.attemptConsumed){_ = try l.claim(intent(.bind,second,expiry:clock.now()+600_000),confirmed:true)}
        _=try apply(l,intent(.cancel,second))
        try check(try l.lookup(pending) == .unknown)
        let third=try apply(l,intent(.begin)),late=try intent(.bind,third,expiry:clock.now()+600_000)
        let lt=try l.claim(late,confirmed:true),la=try l.authorizeNativeDispatch(lt,confirmed:true)
        let lm=try AxisDeepSeekNativeCredentialMetadata(attempt:la,credentialRef:"nativecred-"+UUID().uuidString.lowercased())
        _=try apply(l,intent(.cancel,third));try check(!l.permitsPending(lm))
        try deny(.attemptDenied){_ = try l.execute(lt,confirmed:true,evidence:lm)}
        try check(try l.lookup(late) == .unknown)
        print("PASS: durable attempt burn, restart refuses ticket replay, late cancellation never confirms, unknown stays unknown")
        // Actual cross-process claim and immediate exit with no domain write.
        let childDir=dir.appendingPathComponent("child")
        // Keep child's fixture directory separate; original ledger will not
        // reopen with unexpected entries, so close before creating it.
        l.close()
        try FileManager.default.createDirectory(at:childDir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        let cp=childDir.resolvingSymlinksInPath().path
        let childLedger=try AxisNativeLocalProviderLedger(directory:cp,mode:.create,owner:owner,clock:{at})
        let childAttempt=try apply(childLedger,intent(.begin));childLedger.close()
        let childIntent=try intent(.begin),process=Process()
        process.executableURL=URL(fileURLWithPath:CommandLine.arguments[0]);process.arguments=["--claim",cp,childIntent.intentId]
        process.standardOutput=FileHandle.nullDevice;process.standardError=FileHandle.nullDevice
        try process.run();process.waitUntilExit();try check(process.terminationStatus==0)
        let reopen=try AxisNativeLocalProviderLedger(directory:cp,mode:.open,owner:owner,clock:{at})
        try check(try reopen.lookup(childIntent) == .unknown && reopen.list().isEmpty)
        try deny(.intentConsumed){_ = try reopen.claim(childIntent,confirmed:true)};reopen.close()
        print("PASS: actual child process exits after committed local intent claim; reopen never replays")
        let childBind=try intent(.bind,childAttempt,expiry:at+600000),nativeProcess=Process()
        nativeProcess.executableURL=URL(fileURLWithPath:CommandLine.arguments[0]);nativeProcess.arguments=["--native-claim",cp,childBind.intentId,childAttempt.accountRef,childAttempt.attemptId!]
        nativeProcess.standardOutput=FileHandle.nullDevice;nativeProcess.standardError=FileHandle.nullDevice
        try nativeProcess.run();nativeProcess.waitUntilExit();try check(nativeProcess.terminationStatus==0)
        let nativeReopen=try AxisNativeLocalProviderLedger(directory:cp,mode:.open,owner:owner,clock:{at})
        try check(try nativeReopen.lookup(childBind) == .unknown);try deny(.attemptConsumed){_ = try nativeReopen.claim(intent(.bind,childAttempt,expiry:at+600000),confirmed:true)}
        nativeReopen.close()
        print("PASS: actual child process commits native attempt burn and dispatch grant then exits; new intent cannot relaunch")
        // Exact existing private scope and DB witness, no repair/replacement.
        let db=cp+"/accounts.sqlite",saved=cp+"/saved.sqlite"
        try FileManager.default.moveItem(atPath:db,toPath:saved)
        do{_ = try AxisNativeLocalProviderLedger(directory:cp,mode:.open,owner:owner,clock:{at});throw Failure.failed}catch AxisLocalProviderError.storage{}
        try check(!FileManager.default.fileExists(atPath:db))
        try FileManager.default.copyItem(atPath:saved,toPath:db)
        do{_ = try AxisNativeLocalProviderLedger(directory:cp,mode:.open,owner:owner,clock:{at});throw Failure.failed}catch AxisLocalProviderError.scopeDenied{}
        try FileManager.default.removeItem(atPath:db);try FileManager.default.moveItem(atPath:saved,toPath:db)
        let outsider=try AxisLocalProviderOwner(AxisLocalProviderSigningFacts(featureEnabled:true,validSignature:true,hardenedRuntime:true,debugAttachAllowed:false,profileAuthorizesGroup:true,
            teamId:"FAKETEAM02",bundleId:"org.axis.native.local.fixture",applicationId:"FAKETEAM02.org.axis.native.local.fixture",privateGroup:"FAKETEAM02.org.axis.native.local.fixture"))
        try deny(.scopeDenied){_ = try AxisNativeLocalProviderLedger(directory:cp,mode:.open,owner:outsider,clock:{at})}
        try fixtureSQL(db,"PRAGMA journal_mode=DELETE")
        try deny(.storage){_ = try AxisNativeLocalProviderLedger(directory:cp,mode:.open,owner:owner,clock:{at})}
        try check(try query(db,"PRAGMA journal_mode")==["delete"])
        try fixtureSQL(db,"PRAGMA journal_mode=WAL")
        let faultClock=Clock(),fault=try AxisNativeLocalProviderLedger(directory:cp,mode:.open,owner:owner,clock:{faultClock.now()})
        let durableBefore=try query(db,"SELECT last_seen FROM meta")
        faultClock.advance(-1);try deny(.clockDenied){_ = try fault.lookup(childBind)}
        try check(try query(db,"SELECT last_seen FROM meta")==durableBefore)
        try deny(.clockDenied){_ = try fault.claim(intent(.begin),confirmed:true)};fault.close()
        faultClock.advance(10000)
        let faultReopen=try AxisNativeLocalProviderLedger(directory:cp,mode:.open,owner:owner,clock:{faultClock.now()})
        try deny(.clockDenied){_ = try faultReopen.lookup(childBind)};faultReopen.close()
        // Corrupt non-clock fixture separately; malformed receipt cannot be
        // filled from current account/attempt state.
        let corruptDir=dir.appendingPathComponent("corrupt")
        try FileManager.default.createDirectory(at:corruptDir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        let corruptPath=corruptDir.resolvingSymlinksInPath().path
        let corrupt=try AxisNativeLocalProviderLedger(directory:corruptPath,mode:.create,owner:owner,clock:{at}),ci=try intent(.begin)
        _=try apply(corrupt,ci);corrupt.close()
        try fixtureSQL(corruptPath+"/accounts.sqlite","UPDATE claims SET receipt=receipt||'nativecred-corrupt'")
        let invalid=try AxisNativeLocalProviderLedger(directory:corruptPath,mode:.open,owner:owner,clock:{at})
        try deny(.storage){_ = try invalid.lookup(ci)};invalid.close()
        print("PASS: missing/replaced DB, foreign owner, weak durability and corrupt receipts deny; clock rollback read-only then persistent fault")
    }
}
