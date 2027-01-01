// Real private temporary filesystem, fake file protection only. No actual
// app container, real Keychain, network, or device. Child _exit tests process
// death at exact stages, not a claim of power-loss durability.
import Foundation
import Darwin
private enum TestFailure:Error{case failed}
private func check(_ value:Bool,_ label:String)throws{guard value else{print("FAIL: \(label)");throw TestFailure.failed}}
private func deny(_ expected:AxisV2SelectionFailure,_ action:()throws->Void)throws{
    do{try action()}catch let e as AxisV2SelectionFailure{try check(e==expected,"\(expected) != \(e)");return};throw TestFailure.failed
}
private func value(_ gen:Int64?=nil,actor:String="remote-12345678-1111-4111-8111-123456789abc",name:String="Synthetic 手机")throws->AxisV2SelectedLocator{
    let scope=try AxisPinnedRemoteScope(endpoint:"https://192.168.1.9:8789",tlsFingerprint:String(repeating:"a",count:64),
         runtimeId:String(repeating:"b",count:64),journalId:String(repeating:"c",count:64))
    let locator=try AxisV2CredentialLocator(scope:scope,actorId:actor,fingerprint:String(repeating:"d",count:64),
         actorCreatedAt:1_800_000_000_000,credentialIssuedAt:1_800_000_000_000,slot:gen==nil ? 0:1,generation:gen)
    return try AxisV2SelectedLocator(locator:locator,name:name)
}
private func intent(_ suffix:String="1",name:String="Synthetic 手机")throws->AxisV2InitialIntent{
    let scope=try value().locator.scope
    let invitation=try AxisEnrollmentV2Invitation(["v":2,"endpoint":scope.endpoint,"tlsFingerprint":scope.tlsFingerprint,
        "runtimeId":scope.runtimeId,"journalId":scope.journalId,"mode":"enroll","target":NSNull(),
        "code":axisEnrollmentBase64URL(Data(repeating:9,count:32)),"expiresAt":Int64(1_800_000_300_000)])
    return try AxisV2InitialIntent(handle:"00000000-0000-4000-8000-00000000000"+suffix,invitation:invitation,name:name)
}
private func initialForFixture(_ store:AxisV2SelectionFileStore)throws {
    let pending=try intent()
    try store.beginInitial(pending);try store.verifyInitial(pending);try store.publishInitial(value(),intent:pending)
}
@main private struct Tests{
    static func main()throws{
        let args=CommandLine.arguments
        if args.count==4,args[1]=="child"{
            let dir=URL(fileURLWithPath:args[2],isDirectory:true),phase=args[3]
            let store=AxisV2SelectionFileStore(testDirectory:dir,crashHook:{point in
                if point==phase || "initial"+point==phase{_exit(71)}
            })
            if phase=="initialFence"{try store.beginInitial(intent());_exit(71)}
            if phase.hasPrefix("initial"){
                try store.beginInitial(intent())
                try store.publishInitial(value(),intent:intent())
            }else{try store.publish(value(2),expected:value())}
            _exit(72)
        }
        let root=URL(fileURLWithPath:NSTemporaryDirectory(),isDirectory:true).appendingPathComponent("axis-selection-test-"+UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer{try? FileManager.default.removeItem(at:root)}
        func directory(_ leaf:String)->URL{root.appendingPathComponent(leaf,isDirectory:true)}
        let first=try value(),next=try value(2),store=AxisV2SelectionFileStore(testDirectory:directory("main"))
        try check(try store.load()==nil,"explicit initial absent")
        let pending=try intent()
        try store.beginInitial(pending)
        try deny(.unknown){_ = try store.load()}
        try deny(.unknown){try store.beginInitial(intent("2"))}
        try deny(.unknown){try store.verifyInitial(intent("2"))}
        try deny(.conflict){try store.publishInitial(value(name:"Other"),intent:pending)}
        let marker=try Data(contentsOf:directory("main").appendingPathComponent("enrollment.pending"))
        try check(marker==pending.encode() && !String(decoding:marker,as:UTF8.self).contains(axisEnrollmentBase64URL(Data(repeating:9,count:32))),"no invitation code in marker")
        try store.verifyInitial(pending)
        try store.publishInitial(first,intent:pending)
        try check(!FileManager.default.fileExists(atPath:directory("main").appendingPathComponent("enrollment.pending").path),"exact marker cleared only after verified pointer")
        let reopened=AxisV2SelectionFileStore(testDirectory:directory("main"))
        try check(try reopened.load()==first,"fresh instance reads exact selector")
        try deny(.conflict){try reopened.publish(next,expected:nil)}
        try deny(.conflict){try reopened.publish(value(2,actor:"remote-22345678-1111-4111-8111-123456789abc"),expected:first)}
        try deny(.conflict){try reopened.publish(value(2),expected:value(name:"Other"))}
        try reopened.publish(next,expected:first)
        try check(try store.load()==next,"generation same millisecond update")
        try deny(.conflict){try reopened.publish(first,expected:next)}
        try deny(.conflict){try reopened.publish(next,expected:first)}
        let raw=try Data(contentsOf:directory("main").appendingPathComponent("selected.v1"))
        try check(raw==next.encode() && !String(decoding:raw,as:UTF8.self).contains("bearer"),"bounded metadata-only canonical bytes")
        try check(try AxisV2SelectedLocator.decode(first.encode())==first,"legacy unknown generation remains nil")
        try deny(.invalid){_ = try AxisV2SelectedLocator.decode(Data((String(decoding:raw,as:UTF8.self)+"\nsecret").utf8))}
        try deny(.invalid){_ = try AxisV2SelectedLocator.decode(Data(String(decoding:raw,as:UTF8.self).replacingOccurrences(of:"\n2\n",with:"\n02\n").utf8))}
        print("PASS: selector canonical format, absence/exact CAS, generation ordering, reopen and no secret fields")
        // Exact prior guard + cooperative process lock. No arbitrary
        // symlink, unsafe permissions or failed protection accepted.
        let lock=open(directory("main").path,O_RDONLY|O_DIRECTORY|O_CLOEXEC)
        try check(lock>=0 && flock(lock,LOCK_EX|LOCK_NB)==0,"fixture lock acquired")
        try deny(.conflict){_ = try reopened.load()}
        _=flock(lock,LOCK_UN);_ = close(lock)
        let selected=directory("main").appendingPathComponent("selected.v1")
        try check(chmod(selected.path,0o644)==0,"fixture unsafe mode")
        try deny(.storage){_ = try reopened.load()}
        try check(chmod(selected.path,0o600)==0,"fixture restore mode")
        let link=directory("main").appendingPathComponent("other")
        try check(Darwin.link(selected.path,link.path)==0,"fixture hardlink")
        try deny(.storage){_ = try reopened.load()}
        try check(unlink(link.path)==0,"fixture unlink")
        let symbolic=directory("symbolic")
        try FileManager.default.createSymbolicLink(at:symbolic,withDestinationURL:directory("main"))
        try deny(.storage){_ = try AxisV2SelectionFileStore(testDirectory:symbolic).load()}
        var unlocked=false
        let locked=AxisV2SelectionFileStore(testDirectory:directory("locked"),available:{unlocked})
        try deny(.storage){_ = try locked.load()}
        try check(!FileManager.default.fileExists(atPath:directory("locked").path),"no locked I/O")
        unlocked=true
        let failedProtection=AxisV2SelectionFileStore(testDirectory:directory("protect"),protect:{_ in throw TestFailure.failed})
        try deny(.storage){_ = try failedProtection.load()}
        print("PASS: private inode/mode/nlink, symlink, cross-process lock, locked/protection failure close")
        // Child process death before and after rename. Before: strand stage
        // => unknown, old pointer remains untouched (no automatic recovery).
        // After: new pointer can be read on process restart.
        for phase in ["beforeRename","afterRename"]{
            let dir=directory(phase),initial=AxisV2SelectionFileStore(testDirectory:dir)
            try initialForFixture(initial)
            let child=Process();child.executableURL=URL(fileURLWithPath:args[0]);child.arguments=["child",dir.path,phase]
            try child.run();child.waitUntilExit()
            try check(child.terminationStatus==71,"fixture child crash at \(phase)")
            let fresh=AxisV2SelectionFileStore(testDirectory:dir)
            if phase=="beforeRename"{
                try deny(.unknown){_ = try fresh.load()}
                try deny(.unknown){try fresh.publish(next,expected:first)}
                try check(try Data(contentsOf:dir.appendingPathComponent("selected.v1"))==first.encode(),"old scope untouched")
            }else{try check(try fresh.load()==next,"new committed selector after reopen")}
        }
        print("PASS: real child _exit before/after atomic rename; unknown stage blocks replay, committed pointer restores")
        for phase in ["initialFence","initialbeforeRename","initialafterRename"]{
            let dir=directory(phase)
            let child=Process();child.executableURL=URL(fileURLWithPath:args[0]);child.arguments=["child",dir.path,phase]
            try child.run();child.waitUntilExit()
            try check(child.terminationStatus==71,"initial child crash \(phase)")
            let fresh=AxisV2SelectionFileStore(testDirectory:dir)
            try deny(.unknown){_ = try fresh.load()}
            try deny(.unknown){try fresh.beginInitial(intent("2"))}
            try check(FileManager.default.fileExists(atPath:dir.appendingPathComponent("enrollment.pending").path),"unknown initial fence retained")
        }
        print("PASS: initial intent survives process death before host dispatch and before/after selector rename; no new actor retry")
    }
}
