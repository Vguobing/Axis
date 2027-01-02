import Foundation
import Security
import Darwin

private func expect(_ value:@autoclosure ()->Bool,_ label:String){precondition(value(),label)}
private func expectThrow(_ label:String,_ body:()throws->Void){
    do{try body();preconditionFailure(label)}catch{}
}
private let r1="11111111-1111-4111-8111-111111111111",r2="22222222-2222-4222-8222-222222222222"
private let r3="33333333-3333-4333-8333-333333333333",r4="44444444-4444-4444-8444-444444444444"
private let candidateA="com.axis.qa.providerSigning.11111111-1111-4111-8111-111111111111"
private let candidateB="com.axis.qa.providerSigning.22222222-2222-4222-8222-222222222222"
private let bytes=Data("SYNTHETIC-DUMMY-32-BYTES-TEST!!!".utf8)
private func scope(_ fill:UInt8=1)throws->AxisProviderSigningQAScope{
    try AxisProviderSigningQAScope(bundle:candidateA,team:"FAKETEAM01",codeHash:Data(repeating:fill,count:20),uid:getuid())
}
private final class Fake:AxisProviderSigningQAItems{
    var item:[String:Any]?,adds=0,reads=0,deletes=0
    var addResult:OSStatus=errSecSuccess,deleteResult:OSStatus=errSecSuccess
    var afterAdd:(()->Void)?,onRead:(()->Void)?,onDelete:(()->Void)?
    var pretendAddStored=false,pretendDeleteRemoved=false
    private func check(_ q:[String:Any],extra:Set<String>){
        let base:Set<String>=[kSecClass as String,kSecUseDataProtectionKeychain as String,kSecAttrAccessGroup as String,
            kSecAttrService as String,kSecAttrAccount as String,kSecAttrSynchronizable as String]
        expect(Set(q.keys)==base.union(extra),"exact fields")
        expect(q[kSecClass as String] as? String==kSecClassGenericPassword as String,"class")
        expect(q[kSecUseDataProtectionKeychain as String] as? Bool==true,"DP")
        expect(q[kSecAttrAccessGroup as String] as? String=="FAKETEAM01."+candidateA,"distinct QA group")
        expect(q[kSecAttrService as String] as? String==AxisProviderSigningQAScope.service,"exact distinct service")
        expect(q[kSecAttrSynchronizable as String] as? Bool==false,"non sync")
        expect(UUID(uuidString:q[kSecAttrAccount as String] as? String ?? "") != nil,"unique account")
        if let item{expect(q[kSecAttrAccount as String] as? String==item[kSecAttrAccount as String] as? String,"same item")}
    }
    func add(_ q:[String:Any])->OSStatus{
        check(q,extra:[kSecAttrAccessible as String,kSecValueData as String]);adds+=1
        expect(q[kSecAttrAccessible as String] as? String==kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String,"device only")
        expect(q[kSecValueData as String] as? Data==bytes,"dummy bytes")
        if addResult==errSecSuccess||pretendAddStored{item=q}
        afterAdd?();return addResult
    }
    func copy(_ q:[String:Any])->(OSStatus,Any?){
        check(q,extra:[kSecMatchLimit as String,kSecReturnAttributes as String,kSecReturnData as String]);reads+=1
        expect(q[kSecMatchLimit as String] as? String==kSecMatchLimitOne as String,"one exact")
        expect(q[kSecReturnAttributes as String] as? Bool==true&&q[kSecReturnData as String] as? Bool==true,"readback")
        onRead?()
        return item==nil ? (errSecItemNotFound,nil):(errSecSuccess,item)
    }
    func delete(_ q:[String:Any])->OSStatus{
        check(q,extra:[]);deletes+=1
        if deleteResult==errSecSuccess||pretendDeleteRemoved{item=nil}
        onDelete?();return deleteResult
    }
}
private func stage(_ path:String,_ mode:AxisProviderSigningQAMarkerStore.Mode,_ fake:Fake,_ run:String,
                   _ body:(AxisProviderSigningQA,AxisProviderSigningQAMarkerStore)throws->Void)throws{
    let s=try scope(),store=try AxisProviderSigningQAMarkerStore(path:path,mode:mode,scope:s)
    let qa=try AxisProviderSigningQA(scope:s,store:store,items:fake,run:run)
    try body(qa,store)
}
@main struct Test{
    static func main()throws{
        let a=try scope()
        let b=try AxisProviderSigningQAScope(bundle:candidateB,team:"FAKETEAM01",codeHash:Data(repeating:1,count:20),uid:getuid())
        expect(a.group=="FAKETEAM01."+candidateA && b.group=="FAKETEAM01."+candidateB && a.identity != b.identity,"new candidate exact isolated group")
        for invalid in ["com.axis.local.providerSigningQA","com.axis.local.axisClient","com.axis.qa.providerSigning.unconfigured",candidateA.uppercased(),candidateA+".other","com.axis.qa.providerSigning.11111111-1111-1111-8111-111111111111"] {
            expectThrow("not a fresh canonical candidate") {
                _=try AxisProviderSigningQAScope(bundle:invalid,team:"FAKETEAM01",codeHash:Data(repeating:1,count:20),uid:getuid())
            }
        }
        expect(bytes.count==32,"exact test bytes")
        // A formatter must not accidentally label a nonmatching result as
        // proof (e.g. a stored terminal/cleaned on the add operation).
        expect(AxisProviderSigningQAReceipt.result(.add,.cleaned).text ==
               "stage=add verdict=unknown","misattributed receipt must not claim proof")
        expect(AxisProviderSigningQAReceipt.awaitingConsent(.delete).text ==
               "stage=delete observation=awaitingConsent","fixed pending status")
        expect(AxisProviderSigningQAReceipt.notConfirmed(.delete).text ==
               "stage=delete observation=notConfirmed","fixed no-consent status")
        expect(AxisProviderSigningQAReceipt.result(.readAfterRelaunch,.unknown).text ==
               "stage=readAfterRelaunch verdict=unknown","unknown is explicit")
        expect(AxisProviderSigningQAReceipt.storedTerminal(.cleaned).text ==
               "observation=storedTerminal stage=cleaned","stored observation not fresh proof")
        expect(AxisProviderSigningQAReceipt.unavailable.text ==
               "observation=unavailable verdict=unknown","unavailable not success")
        let actions:[AxisProviderSigningQAAction]=[.add,.readAfterRelaunch,.delete,.verifyAbsent]
        let verdicts:[AxisProviderSigningQAVerdict]=[.denied,.unknown,.addReported,.duplicate,.readProved,.deleteReported,.cleaned]
        let validProofs=["add/addReported","add/duplicate","readAfterRelaunch/readProved","delete/deleteReported","verifyAbsent/cleaned"]
        for action in actions{
            for verdict in verdicts{
                let valid=verdict == .denied || verdict == .unknown || validProofs.contains(action.rawValue+"/"+verdict.rawValue)
                expect(AxisProviderSigningQAReceipt.result(action,verdict).text ==
                       "stage="+action.rawValue+" verdict="+(valid ? verdict.rawValue:"unknown"),"fixed action/verdict matrix")
            }
        }
        print("PASS: fixed diagnostic receipt vocabulary, 28 action/verdict combinations and conservative attribution")
        let args=CommandLine.arguments
        if args.count==3,args[1]=="--crash-after-add-dispatch"{
            let fake=Fake()
            fake.afterAdd={Darwin._exit(71)}
            try stage(args[2],.create,fake,r1){q,_ in _=q.perform(.add,confirmed:true,syntheticData:bytes)}
            Darwin._exit(72)
        }
        if args.count==3,args[1]=="--crash-after-delete-dispatch"{
            let fake=Fake()
            try stage(args[2],.open,fake,r3){q,s in
                guard let marker=s.current else{Darwin._exit(74)}
                fake.item=[kSecAttrAccessGroup as String:"FAKETEAM01."+candidateA,
                           kSecAttrService as String:AxisProviderSigningQAScope.service,kSecAttrAccount as String:marker.account,
                           kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                           kSecAttrSynchronizable as String:false,kSecValueData as String:bytes]
                fake.onDelete={Darwin._exit(73)}
                _=q.perform(.delete,confirmed:true)
            }
            Darwin._exit(74)
        }
        let raw=try FileManager.default.url(for:.itemReplacementDirectory,in:.userDomainMask,
            appropriateFor:URL(fileURLWithPath:NSTemporaryDirectory()),create:true)
        defer{try? FileManager.default.removeItem(at:raw)}
        guard let rp=Darwin.realpath(raw.path,nil) else{throw AxisProviderSigningQAError.storage}
        let root=String(cString:rp);free(rp)
        func path(_ leaf:String)->String{root+"/"+leaf}
        let live=path("live"),fake=Fake()
        try stage(live,.create,fake,r1){q,s in
            expect(q.action == .add&&q.nextStep == .consent(.add),"initial")
            expect(q.perform(.add,confirmed:false,syntheticData:bytes) == .denied,"no approval")
            expect(fake.adds==0&&s.current==nil&&q.nextStep == .consent(.add),"no add or marker")
            fake.afterAdd={expect(s.current?.stage == .addClaimed,"durable pre-add claim")}
            expect(q.perform(.add,confirmed:true,syntheticData:bytes) == .addReported,"add")
            fake.afterAdd=nil
            expect(q.perform(.add,confirmed:true,syntheticData:bytes) == .denied,"one shot")
            expect(q.action==nil&&q.nextStep == .unavailable&&fake.adds==1,"same run no read")
            let marker=try Data(contentsOf:URL(fileURLWithPath:live+"/marker-v1"))
            expect(marker.range(of:bytes)==nil,"marker no dummy data")
            expectThrow("concurrent open must fail"){_=try AxisProviderSigningQAMarkerStore(path:live,mode:.open,scope:scope())}
        }
        try stage(live,.open,fake,r1){q,_ in
            expect(q.action==nil&&q.nextStep == .unavailable&&q.perform(.readAfterRelaunch,confirmed:true) == .denied,"same run not relaunch")
        }
        try stage(live,.open,fake,r2){q,s in
            expect(q.action == .readAfterRelaunch&&q.nextStep == .consent(.readAfterRelaunch),"after reopen")
            expect(q.perform(.readAfterRelaunch,confirmed:true) == .readProved,"read receipt")
            expect(s.current?.stage == .readProved,"read persisted")
            expect(q.action==nil&&q.nextStep == .unavailable,"consumed QA stage must not advertise another action")
            expect(q.perform(.delete,confirmed:true) == .denied&&fake.deletes==0,"no second stage")
        }
        try stage(live,.open,fake,r3){q,s in
            fake.onDelete={expect(s.current?.stage == .deleteClaimed,"durable pre-delete claim")}
            expect(q.perform(.delete,confirmed:true) == .deleteReported,"delete")
            fake.onDelete=nil
            expect(fake.deletes==1&&s.current?.stage == .deleteReported,"delete once")
        }
        try stage(live,.open,fake,r4){q,s in
            expect(q.perform(.verifyAbsent,confirmed:true) == .cleaned,"read not found")
            expect(s.current?.stage == .cleaned&&q.action==nil&&fake.deletes==1,"no second delete")
        }
        let terminalCounters=(fake.adds,fake.reads,fake.deletes)
        try stage(live,.open,fake,r1){q,_ in
            expect(q.nextStep == .storedTerminal(.cleaned)&&q.action==nil,"terminal cleaned observation")
            expect(q.perform(.verifyAbsent,confirmed:true) == .denied,"terminal never re-read")
            expect((fake.adds,fake.reads,fake.deletes)==terminalCounters,"terminal observation no item access")
        }
        print("PASS: exact fake add, different-run durable read, delete burn, terminal not-found and no other selector")

        let unknown=path("unknown"),u=Fake()
        u.addResult=errSecInteractionNotAllowed;u.pretendAddStored=true
        try stage(unknown,.create,u,r1){q,s in
            expect(q.perform(.add,confirmed:true,syntheticData:bytes) == .unknown,"add unknown")
            expect(s.current?.stage == .addClaimed,"unknown burn")
        }
        try stage(unknown,.open,u,r2){q,_ in
            expect(q.perform(.add,confirmed:true,syntheticData:bytes) == .denied,"never readd")
            let saved=u.item
            u.item?[kSecAttrAccessible as String]=kSecAttrAccessibleAfterFirstUnlock
            expect(q.perform(.readAfterRelaunch,confirmed:true) == .unknown,"wrong accessibility")
            u.item=saved
            expect(u.deletes==0,"no delete")
        }
        try stage(unknown,.open,u,r3){q,_ in expect(q.perform(.readAfterRelaunch,confirmed:true) == .readProved,"explicit read reconciliation")}
        u.deleteResult=errSecInteractionNotAllowed;u.pretendDeleteRemoved=true
        try stage(unknown,.open,u,r4){q,s in
            expect(q.perform(.delete,confirmed:true) == .unknown&&s.current?.stage == .deleteClaimed,"delete unknown burn")
        }
        try stage(unknown,.open,u,r1){q,s in
            expect(q.perform(.delete,confirmed:true) == .denied,"never delete twice")
            expect(q.perform(.verifyAbsent,confirmed:true) == .cleaned&&s.current?.stage == .cleaned,"read-only reconciliation")
            expect(u.adds==1&&u.deletes==1,"no automatic repeats")
        }
        print("PASS: unknown add/delete preserved, incorrect readback denies cleanup, explicit exact recovery")

        let duplicate=path("duplicate"),d=Fake();d.addResult=errSecDuplicateItem
        try stage(duplicate,.create,d,r1){q,_ in expect(q.perform(.add,confirmed:true,syntheticData:bytes) == .duplicate,"duplicate")}
        try stage(duplicate,.open,d,r2){q,_ in
            expect(q.nextStep == .storedTerminal(.duplicate)&&q.action==nil,"terminal duplicate observation")
            expect(q.perform(.delete,confirmed:true) == .denied,"never delete duplicate")
        }
        expect(d.adds==1&&d.reads==0&&d.deletes==0,"duplicate no effects")
        print("PASS: duplicate item has no automatic lookup or cleanup")

        let crash=path("crash")
        let child=Process();child.executableURL=URL(fileURLWithPath:args[0])
        child.arguments=["--crash-after-add-dispatch",crash];try child.run();child.waitUntilExit()
        expect(child.terminationStatus==71,"actual fixture child interrupted after dispatch")
        let c=Fake()
        try stage(crash,.open,c,r2){q,s in
            expect(s.current?.stage == .addClaimed,"claim survived actual child")
            expect(q.perform(.add,confirmed:true,syntheticData:bytes) == .denied,"never resume dispatch")
            expect(q.perform(.readAfterRelaunch,confirmed:true) == .unknown,"absence isn't confirmed add")
        }
        expect(c.adds==0&&c.deletes==0,"no duplicate effects")
        print("PASS: actual child exit after add dispatch; exact restart remains unknown")

        let deleted=path("delete-crash"),dc=Fake()
        try stage(deleted,.create,dc,r1){q,_ in expect(q.perform(.add,confirmed:true,syntheticData:bytes) == .addReported,"prepare")}
        try stage(deleted,.open,dc,r2){q,_ in expect(q.perform(.readAfterRelaunch,confirmed:true) == .readProved,"prepare read")}
        let deleteChild=Process();deleteChild.executableURL=URL(fileURLWithPath:args[0])
        deleteChild.arguments=["--crash-after-delete-dispatch",deleted];try deleteChild.run();deleteChild.waitUntilExit()
        expect(deleteChild.terminationStatus==73,"actual fixture child interrupted after delete dispatch")
        let after=Fake()
        try stage(deleted,.open,after,r4){q,s in
            expect(s.current?.stage == .deleteClaimed,"delete claim survived child")
            expect(q.perform(.delete,confirmed:true) == .denied,"no repeated delete")
            expect(q.perform(.verifyAbsent,confirmed:true) == .cleaned,"exact not found after prior claim")
            expect(after.deletes==0&&after.reads==1,"read only")
        }
        print("PASS: actual child exit after delete dispatch; no replay and separate exact not-found")
        let tampered=path("tamper"),t=Fake()
        try stage(tampered,.create,t,r1){q,_ in
            try Data("unexpected".utf8).write(to:URL(fileURLWithPath:tampered+"/marker-v1"))
            chmod(tampered+"/marker-v1",0o600)
            expect(q.perform(.add,confirmed:true,syntheticData:bytes) == .unknown&&t.adds==0,"unexpected marker denies pre-dispatch")
        }
        print("PASS: unexpected preexisting marker refuses add before side effect")

        expectThrow("foreign candidate scope"){_=try AxisProviderSigningQAMarkerStore(path:live,mode:.open,scope:scope(2))}
        expectThrow("other candidate must never reopen old marker"){_=try AxisProviderSigningQAMarkerStore(path:live,mode:.open,scope:b)}
        let copied=path("copied")
        try FileManager.default.copyItem(atPath:live,toPath:copied)
        expectThrow("copied marker directory identity"){_=try AxisProviderSigningQAMarkerStore(path:copied,mode:.open,scope:scope())}
        try FileManager.default.removeItem(atPath:copied+"/marker-v1")
        expectThrow("missing marker cannot create"){_=try AxisProviderSigningQAMarkerStore(path:copied,mode:.create,scope:scope())}
        expectThrow("missing marker read fails"){_=try AxisProviderSigningQAMarkerStore(path:copied,mode:.open,scope:scope())}
        try Data("unrelated".utf8).write(to:URL(fileURLWithPath:copied+"/marker-v1"))
        chmod(copied+"/marker-v1",0o600)
        expectThrow("malformed marker no keychain"){_=try AxisProviderSigningQAMarkerStore(path:copied,mode:.open,scope:scope())}
        let linked=path("linked");try FileManager.default.createSymbolicLink(atPath:linked,withDestinationPath:live)
        expectThrow("symlink directory denial"){_=try AxisProviderSigningQAMarkerStore(path:linked,mode:.open,scope:scope())}
        expectThrow("wrong team syntax"){_=try AxisProviderSigningQAScope(bundle:candidateA,team:"bad",codeHash:Data(repeating:0,count:20),uid:getuid())}
        print("PASS: foreign identity, copied/missing/corrupt marker, symlink and concurrent process deny")
    }
}
