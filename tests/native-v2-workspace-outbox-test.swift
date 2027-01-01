// Native V2 metadata-only outbox. Actual private disposable files and child
// process crashes/competition; fake protection/status and no live network,
// Keychain, user content, database, model or write channel.
import Foundation
import Darwin
private enum TestFailure:Error{case failed}
private func check(_ condition:Bool,_ label:String)throws{guard condition else{print("FAIL: \(label)");throw TestFailure.failed}}
private func deny(_ expected:AxisV2WorkspaceOutboxFailure,_ f:()throws->Void)throws{
    do{try f()}catch let e as AxisV2WorkspaceOutboxFailure{try check(e==expected,"expected \(expected), got \(e)");return};throw TestFailure.failed
}
private func rejected(_ f:()throws->Void)throws{do{try f()}catch{return};throw TestFailure.failed}
private let at:Int64=1_800_000_000_000,actor="remote-12345678-1111-4111-8111-123456789abc",otherActor="remote-22345678-1111-4111-8111-123456789abc"
private let messageID="00000000-0000-4000-8000-000000000001",replyID="00000000-0000-4000-8000-000000000002"
private let text="\u{feff}  synthetic-fixture-message-DO-NOT-PERSIST 😀 \u{2028} x  ",project="project-one",session="session-one"
private func key(_ n:String)->String{String(repeating:n,count:48)}
private func scope(_ pin:String="a",journal:String="c",endpoint:String="https://192.168.1.9:8789")throws->AxisPinnedRemoteScope{
    try AxisPinnedRemoteScope(endpoint:endpoint,tlsFingerprint:String(repeating:pin,count:64),runtimeId:String(repeating:"b",count:64),
        journalId:String(repeating:journal,count:64))
}
private func selected(_ gen:Int64?=1,scope s:AxisPinnedRemoteScope?=nil,actor a:String=actor,fingerprint:String="d",issued:Int64=at)throws->AxisV2CredentialLocator{
    try AxisV2CredentialLocator(scope:s ?? scope(),actorId:a,fingerprint:String(repeating:fingerprint,count:64),actorCreatedAt:at,
        credentialIssuedAt:issued,slot:0,generation:gen)
}
private func response(_ fields:[String:Any],code:Int=200)throws->AxisPinnedRemoteResponse{
    AxisPinnedRemoteResponse(status:code,body:try JSONSerialization.data(withJSONObject:fields))
}
private func grant(_ gen:Int64=1,id:String=key("1"),actor a:String=actor,scope s:AxisPinnedRemoteScope?=nil,
                   fingerprint:String="d",project p:String=project,session t:String=session,issued:Int64=at,now:Int64=at+10,
                   localGen:Int64??=nil,override:[String:Any]=[:])throws->AxisV2WorkspaceGrant{
    let locator=try selected(localGen ?? gen,scope:s,actor:a,fingerprint:fingerprint,issued:issued)
    var fields:[String:Any]=["v":2,"grantId":id,"actor":a,"projectId":p,"sessionId":t,"generation":gen,"expiresAt":issued+86_400_000,
                           "credentialIssuedAt":issued,"credentialExpiresAt":issued+86_400_000]
    for (k,v) in override{fields[k]=v}
    return try AxisV2WorkspaceGrant(pinnedResponse:response(fields),verifiedScope:locator.scope,selected:locator,now:now)
}
private func committed(_ o:AxisV2WorkspaceOrigin,override:[String:Any]=[:])throws->AxisPinnedRemoteResponse{
    var result:[String:Any]=["sessionId":o.sessionId,"messageId":messageID,"replyId":replyID,
        "originGeneration":o.originGeneration,"originGrantId":o.originGrantId,"requestId":o.requestId,"digest":o.digest]
    for (k,v) in override{result[k]=v}
    return try response(["state":"committed","result":result])
}
private func makeStore(_ directory:URL,_ n:String,clock:@escaping ()->Int64={at+10},hook:((String)->Void)?=nil,
                       available:@escaping ()->Bool={true}) -> AxisV2WorkspaceOutboxStore{
    AxisV2WorkspaceOutboxStore(testDirectory:directory,available:available,clock:clock,keyFactory:{key(n)},faultHook:hook)
}
private func send(_ store:AxisV2WorkspaceOutboxStore,_ g:AxisV2WorkspaceGrant,_ b:AxisV2WorkspaceBody)throws->AxisV2WorkspaceOrigin{
    let permit=try store.reserve(grant:g,body:b,confirmed:true);_ = try permit.take(current:g);return permit.origin
}
private func lookup(_ store:AxisV2WorkspaceOutboxStore,_ g:AxisV2WorkspaceGrant,_ r:AxisPinnedRemoteResponse)throws->AxisV2WorkspaceLookupOutcome{
    let attempt=try store.prepareLookup(grant:g,confirmed:true)
    _=try attempt.take(current:g);return try attempt.accept(current:g,verifiedScope:g.scope,response:r)
}
private func child(_ args:[String])throws{
    let dir=URL(fileURLWithPath:args[2],isDirectory:true),mode=args[3],n=args[4],g=try grant(),body=try AxisV2WorkspaceBody(text)
    let store=makeStore(dir,n,hook:{point in if point==mode{_exit(71)}})
    do{
        let permit=try store.reserve(grant:g,body:body,confirmed:true)
        if mode=="compete"{_ = try permit.take(current:g);_exit(0)}
        if mode=="hold"{
            let signal=URL(fileURLWithPath:args[5])
            try Data("reserved".utf8).write(to:signal.appendingPathExtension("ready"))
            for _ in 0..<500{
                if FileManager.default.fileExists(atPath:signal.appendingPathExtension("release").path){
                    do{_ = try permit.take(current:g);_exit(74)}catch AxisV2WorkspaceOutboxFailure.conflict{_exit(0)}
                };usleep(10_000)
            };_exit(75)
        }
        _=try permit.take(current:g)
        if mode.hasPrefix("committed"){_ = try lookup(store,g,committed(permit.origin))}
        _exit(72)
    }catch AxisV2WorkspaceOutboxFailure.pending{_exit(10)}
    catch AxisV2WorkspaceOutboxFailure.busy{_exit(11)}
}
@main private struct Tests {
    static func main()throws{
        let args=CommandLine.arguments
        if args.count>=5,args[1]=="child"{try child(args);return}
        let golden=try JSONSerialization.jsonObject(with:Data(contentsOf:URL(fileURLWithPath:"tests/remote_workspace_outbox_digest_vectors.json"))) as! [[String:Any]]
        try check(golden.count==6,"shared vector count")
        for v in golden{
            let scalars=try (v["codePoints"] as! [String]).map{raw->Unicode.Scalar in
                guard let n=UInt32(raw,radix:16),let s=Unicode.Scalar(n) else{throw TestFailure.failed};return s
            }
            let text=String(String.UnicodeScalarView(scalars)),b=try AxisV2WorkspaceBody(text)
            try check(b.digest==v["digest"] as? String,"Swift Node vector digest")
            // UTF8 exact input accepted, not canonical-equivalent comparison.
            try check(try AxisV2WorkspaceBody(utf8:Data(text.utf8)).digest==b.digest,"raw input UTF8 parity")
        }
        try check(try AxisV2WorkspaceBody("é").digest != AxisV2WorkspaceBody("e\u{301}").digest,"no Unicode normalization")
        _=try AxisV2WorkspaceBody(String(repeating:"😀",count:1000))
        try deny(.invalid){_ = try AxisV2WorkspaceBody(String(repeating:"😀",count:1000)+"a")}
        for bad in ["","\t \u{feff}\u{3000}","a\u{0}","\u{b}a","a\u{c}","a\u{7f}"]{try deny(.invalid){_ = try AxisV2WorkspaceBody(bad)}}
        try deny(.invalid){_ = try AxisV2WorkspaceBody(utf8:Data([0xed,0xa0,0x80]))}
        print("PASS: six shared Node JS trim/JSON UTF8 digests, UTF16 length, Unicode and control boundaries")
        let g=try grant(),b=try AxisV2WorkspaceBody(text)
        for wrong:[String:Any] in [["generation":true],["generation":2],["actor":otherActor],["expiresAt":at+9],["credentialIssuedAt":at+1],
                                   ["credentialExpiresAt":at+86_400_001],["projectId":"a/b"],["grantId":"BAD"],["unrecognized":1]]{
            try rejected{_ = try grant(override:wrong)}
        }
        // A host status number does not establish a durable local generation.
        try deny(.unverified){_ = try grant(1,localGen:.some(nil))}
        try deny(.unverified){_ = try grant(2,localGen:.some(nil))}
        try deny(.unverified){_ = try grant(1,localGen:.some(2))}
        try deny(.unverified){_ = try grant(2,localGen:.some(1))}
        try check(try grant(2,localGen:.some(2)).generation==2,"known exact generation accepted")
        let s=try selected()
        try rejected{_ = try AxisV2WorkspaceGrant(pinnedResponse:response(["v":2]),verifiedScope:s.scope,selected:s,now:at+10)}
        print("PASS: strict pinned status grammar, exact current actor/scope/key/generation and expiry")
        let root=URL(fileURLWithPath:NSTemporaryDirectory(),isDirectory:true).appendingPathComponent("axis-v2-outbox-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer{try? FileManager.default.removeItem(at:root)}
        func dir(_ label:String)->URL{root.appendingPathComponent(label,isDirectory:true)}
        var unlocked=false
        let locked=makeStore(dir("locked"),"a",available:{unlocked})
        try deny(.consentDenied){_ = try locked.reserve(grant:g,body:b,confirmed:false)}
        try deny(.denied){_ = try locked.reserve(grant:g,body:b,confirmed:true)}
        try check(!FileManager.default.fileExists(atPath:dir("locked").path),"decline/locked no storage")
        unlocked=true
        let normal=makeStore(dir("normal"),"a")
        let permit=try normal.reserve(grant:g,body:b,confirmed:true),origin=permit.origin
        try check(origin.requestId==key("a") && origin.originGrantId==g.grantId && origin.originGeneration==1 && origin.digest==b.digest,"origin exact")
        let reopened=makeStore(dir("normal"),"b")
        try deny(.pending){_ = try reopened.reserve(grant:g,body:b,confirmed:true)}
        try check(try reopened.pendingMetadata()==origin,"reopen pending metadata only")
        let req=try permit.take(current:g),wire=try AxisEnrollmentJSON.decode(req.body)
        try check(req.path=="/api/remote/workspace-message-v2" && req.method=="POST" && req.journalId==g.scope.journalId,"wire route and journal")
        try check(Set(wire.keys)==["v","grantId","projectId","sessionId","expectedGeneration","requestId","digest","body"],"wire exact fields")
        try check(wire["grantId"] as? String==g.grantId && wire["digest"] as? String==b.digest,"wire grant and digest")
        let normalized="synthetic-fixture-message-DO-NOT-PERSIST 😀 \u{2028} x"
        try check(Data((wire["body"] as! String).utf8)==Data(normalized.utf8) &&
                  (try AxisV2WorkspaceBody(wire["body"] as! String)).digest==b.digest,"wire exact JS-trimmed body")
        try deny(.used){_ = try permit.take(current:g)}
        let file=dir("normal").appendingPathComponent(origin.requestId+".v2")
        let bytes=try Data(contentsOf:file),literal=String(decoding:bytes,as:UTF8.self)
        try check(literal.contains("\nburned\n") && !literal.contains("DO-NOT-PERSIST") && !literal.contains("bearer"),
                  "durable burned metadata before handing body to transport")
        for (status,want) in [("unknown",AxisV2WorkspaceLookupOutcome.unknown),("not_recorded",.notRecorded),("conflict",.conflict)]{
            try check(try lookup(reopened,g,response(["state":status]))==want,"noncommitted exact state")
            try check(try reopened.pendingMetadata()==origin,"unknown stays frozen")
            try deny(.pending){_ = try reopened.reserve(grant:g,body:b,confirmed:true)}
        }
        print("PASS: exclusive reserve + durable send burn, exact host body, no persisted text, unknown/not-recorded/conflict never replay")
        // Read-only recovery after explicit regrant of same actor, key,
        // scope and target. No V1 fallback or original grant substitution.
        let new=try grant(2,id:key("2"),issued:at+1,now:at+10)
        for bad in [try grant(2,id:key("2"),actor:otherActor,issued:at+1),try grant(2,id:key("2"),scope:scope("9"),issued:at+1),
                    try grant(2,id:key("2"),fingerprint:"e",issued:at+1),try grant(2,id:key("2"),project:"other",issued:at+1),
                    try grant(2,id:key("2"),session:"other",issued:at+1)]{
            try deny(.denied){_ = try reopened.prepareLookup(grant:bad,confirmed:true)}
        }
        let attempt=try reopened.prepareLookup(grant:new,confirmed:true)
        let lookupReq=try attempt.take(current:new),lookupBody=try AxisEnrollmentJSON.decode(lookupReq.body)
        try check(lookupReq.path=="/api/remote/workspace-message-lookup-v2" && Set(lookupBody.keys)==["v","grantId","projectId","sessionId","expectedGeneration","originGrantId","originGeneration","requestId","digest"] &&
              lookupBody["grantId"] as? String==new.grantId && lookupBody["originGrantId"] as? String==origin.originGrantId &&
              lookupBody["expectedGeneration"] as? Int64==2 && lookupBody["originGeneration"] as? Int64==1 &&
              lookupBody["digest"] as? String==origin.digest,"regrant lookup exact old origin/current grant")
        try deny(.used){_ = try attempt.take(current:new)}
        try deny(.unverified){_ = try attempt.accept(current:new,verifiedScope:try scope("9"),response:committed(origin))}
        try deny(.used){_ = try attempt.accept(current:new,verifiedScope:new.scope,response:committed(origin))}
        for bad:[String:Any] in [["originGrantId":new.grantId],["originGeneration":2],["originGeneration":true],["requestId":key("c")],
                                  ["digest":String(repeating:"0",count:64)],["sessionId":"other"],["replyId":messageID],["messageId":"invalid"],["extra":true]]{
            try deny(.unverified){_ = try lookup(reopened,new,committed(origin,override:bad))}
        }
        try check(try reopened.pendingMetadata()==origin,"forged receipts never clear")
        let duplicate=try committed(origin)
        let raw=String(decoding:duplicate.body,as:UTF8.self)
        let duplicateJSON=raw.replacingOccurrences(of:"{",with:"{\"state\":\"committed\",",range:raw.startIndex..<raw.index(after:raw.startIndex))
        try rejected{_ = try lookup(reopened,new,AxisPinnedRemoteResponse(status:200,body:Data(duplicateJSON.utf8)))}
        let exact=try lookup(reopened,new,committed(origin))
        if case .committed(let r)=exact{try check(r.origin==origin && r.messageId==messageID && r.replyId==replyID,"exact result")}else{throw TestFailure.failed}
        try check(try reopened.pendingMetadata()==nil,"only exact committed frees pending")
        let tombstone=String(decoding:try Data(contentsOf:file),as:UTF8.self)
        try check(tombstone.contains("\ncommitted\n") && tombstone.contains(messageID) && !tombstone.contains("DO-NOT-PERSIST"),"retained metadata tombstone")
        try deny(.conflict){_ = try normal.reserve(grant:new,body:b,confirmed:true)}
        let next=try reopened.reserve(grant:new,body:b,confirmed:true);next.cancel()
        try deny(.used){_ = try next.take(current:new)}
        try check(try reopened.pendingMetadata()?.requestId==key("b"),"new explicitly reserved intent remains unknown if cancelled")
        // The second intent cannot be falsely cleared by reusing first
        // message/reply IDs, even with an otherwise exact new-origin map.
        try deny(.conflict){_ = try lookup(reopened,new,committed(next.origin))}
        try check(try reopened.pendingMetadata()==next.origin,"duplicate host receipt IDs never clear new key")
        print("PASS: exact actor/key/scope/target regrant read-only recovery, malformed/mismatched receipt deny, committed tombstone and no key reuse")
        var now=at+10
        let expiryStore=makeStore(dir("expiry"),"a",clock:{now}),expiryPermit=try expiryStore.reserve(grant:g,body:b,confirmed:true)
        now=at+30_011
        try deny(.denied){_ = try expiryPermit.take(current:g)}
        try deny(.used){_ = try expiryPermit.take(current:g)}
        try check(try expiryStore.pendingMetadata()==expiryPermit.origin,"expired permit preserves unknown")
        try deny(.denied){_ = try expiryStore.prepareLookup(grant:g,confirmed:true)}
        let refreshed=try grant(now:now)
        let expiryLookup=try expiryStore.prepareLookup(grant:refreshed,confirmed:true);_ = try expiryLookup.take(current:refreshed)
        now+=30_001
        try deny(.unverified){_ = try expiryLookup.accept(current:refreshed,verifiedScope:refreshed.scope,response:committed(expiryPermit.origin))}
        try check(try expiryStore.pendingMetadata()==expiryPermit.origin,"expired response evidence cannot clear")
        let sameGenerationRegrant=try grant(1,id:key("9"),now:now)
        let regrantResult=try lookup(expiryStore,sameGenerationRegrant,committed(expiryPermit.origin))
        if case .committed=regrantResult{}else{throw TestFailure.failed}
        print("PASS: expired status/permit/lookup cannot dispatch or release; fresh explicit same-generation regrant lookup can confirm")
        let observed=makeStore(dir("observation"),"d"),prior=try observed.reserve(grant:g,body:b,confirmed:true)
        let observer=makeStore(dir("observation"),"e"),observation=try observer.prepareLookup(grant:g,confirmed:true)
        _=try observation.take(current:g)
        try deny(.conflict){_ = try prior.take(current:g)}
        try check(try observation.accept(current:g,verifiedScope:g.scope,response:response(["state":"not_recorded"])) == .notRecorded,"read-only not recorded")
        try deny(.pending){_ = try observer.reserve(grant:g,body:b,confirmed:true)}
        print("PASS: explicit recovery locally burns reserved key, invalidates even still-held original volatile permit")
        let damaged=makeStore(dir("damaged"),"f");let damagedOrigin=try damaged.reserve(grant:g,body:b,confirmed:true).origin
        let damagedFile=dir("damaged").appendingPathComponent(damagedOrigin.requestId+".v2")
        try check(chmod(damagedFile.path,0o644)==0,"fixture unsafe permissions")
        try deny(.storageUnknown){_ = try damaged.pendingMetadata()}
        try check(chmod(damagedFile.path,0o600)==0,"restore fixture mode")
        let alias=dir("damaged").appendingPathComponent("alias")
        try check(Darwin.link(damagedFile.path,alias.path)==0,"fixture hardlink")
        try deny(.storageUnknown){_ = try damaged.pendingMetadata()}
        try check(unlink(alias.path)==0,"fixture alias cleanup")
        let symlink=dir("symlink");try FileManager.default.createSymbolicLink(at:symlink,withDestinationURL:dir("damaged"))
        try deny(.storageUnknown){_ = try makeStore(symlink,"e").pendingMetadata()}
        try FileManager.default.removeItem(at:dir("damaged").appendingPathComponent("axis-v2.format"))
        try deny(.storageUnknown){_ = try damaged.pendingMetadata()}
        try check(FileManager.default.fileExists(atPath:damagedFile.path),"missing marker does not silently recreate")
        print("PASS: private inode/mode/hardlink/symlink/missing format marker fail closed")
        let capDir=dir("capacity"),capacityStore=makeStore(capDir,"f");_ = try capacityStore.pendingMetadata()
        // Populate exactly the maximum synthetic canonical metadata records,
        // no business text or real host data. Each key/receipt ID is unique.
        let template=tombstone.components(separatedBy:"\n")
        try check(template.count==20,"tombstone fixture width")
        for i in 1...AxisV2WorkspaceOutboxStore.capacity{
            var lines=template
            lines[16]=String(format:"%048llx",UInt64(i))
            lines[18]="00000000-0000-4000-8000-"+String(format:"%012llx",UInt64(i))
            lines[19]="00000000-0000-4000-8000-"+String(format:"%012llx",UInt64(i+AxisV2WorkspaceOutboxStore.capacity))
            let location=capDir.appendingPathComponent(lines[16]+".v2")
            try Data(lines.joined(separator:"\n").utf8).write(to:location)
            try check(chmod(location.path,0o600)==0,"fixture record mode")
        }
        try check(try capacityStore.pendingMetadata()==nil,"1000 known tombstones no pending")
        try deny(.full){_ = try capacityStore.reserve(grant:g,body:b,confirmed:true)}
        try check(try FileManager.default.contentsOfDirectory(atPath:capDir.path).count==AxisV2WorkspaceOutboxStore.capacity+1,
                  "capacity fail closed, no prune")
        print("PASS: retained 1000-key capacity fails closed without auto pruning")
        func process(_ directory:URL,_ mode:String,_ n:String,signal:URL?=nil)throws->Process{
            let p=Process();p.executableURL=URL(fileURLWithPath:args[0])
            p.arguments=["child",directory.path,mode,n]+(signal.map{[$0.path]} ?? [])
            try p.run();return p
        }
        let competeDir=dir("compete"),compete=makeStore(competeDir,"a")
        _=try compete.pendingMetadata() // initialize format before competitors.
        let p1=try process(competeDir,"compete","1"),p2=try process(competeDir,"compete","2")
        p1.waitUntilExit();p2.waitUntilExit()
        let outcomes=[p1.terminationStatus,p2.terminationStatus].sorted()
        try check(outcomes[0]==0 && [10,11].contains(outcomes[1]),"only one cross-process dispatch")
        guard let competed=try compete.pendingMetadata() else{throw TestFailure.failed}
        try check([key("1"),key("2")].contains(competed.requestId),"exact winner preserved")
        let heldDir=dir("held"),held=makeStore(heldDir,"a"),signal=root.appendingPathComponent("hold-signal")
        _=try held.pendingMetadata()
        let holding=try process(heldDir,"hold","3",signal:signal)
        var ready=false
        for _ in 0..<500{if FileManager.default.fileExists(atPath:signal.appendingPathExtension("ready").path){ready=true;break};usleep(10_000)}
        try check(ready,"child reserved")
        let heldLookup=try held.prepareLookup(grant:g,confirmed:true)
        _=try heldLookup.take(current:g)
        _=try heldLookup.accept(current:g,verifiedScope:g.scope,response:response(["state":"not_recorded"]))
        try Data("release".utf8).write(to:signal.appendingPathExtension("release"))
        holding.waitUntilExit();try check(holding.terminationStatus==0,"cross-process lookup defeats original unused permit")
        print("PASS: actual competing child processes one dispatch; other process recovery invalidates volatile permit")
        for mode in ["reservedBeforeRename","reservedAfterRename","burnedBeforeRename","burnedAfterRename","committedBeforeRename","committedAfterRename"]{
            let d=dir(mode),parent=makeStore(d,"4")
            _=try parent.pendingMetadata()
            let p=try process(d,mode,"4");p.waitUntilExit()
            try check(p.terminationStatus==71,"actual child crash \(mode)")
            if mode.hasSuffix("BeforeRename"){
                try deny(.storageUnknown){_ = try parent.pendingMetadata()}
                try deny(.storageUnknown){_ = try parent.reserve(grant:g,body:b,confirmed:true)}
                try check(FileManager.default.fileExists(atPath:d.appendingPathComponent("axis-v2.pending").path),"unknown stage retained")
            }else if mode=="committedAfterRename"{
                try check(try parent.pendingMetadata()==nil,"committed tombstone after process death")
                try deny(.conflict){_ = try parent.reserve(grant:g,body:b,confirmed:true)}
            }else{
                guard let unknown=try parent.pendingMetadata() else{throw TestFailure.failed}
                try deny(.pending){_ = try parent.reserve(grant:g,body:b,confirmed:true)}
                try check(try lookup(parent,new,response(["state":"not_recorded"])) == .notRecorded,"reopen read-only lookup, absent not retry")
                try check(try parent.pendingMetadata()==unknown,"pending after reopen retained")
            }
        }
        print("PASS: actual process death before/after reserve, burn, committed rename; unknown stage/key blocks replay")
    }
}
