import Foundation
import CryptoKit
import Security
import Darwin

@main struct QAManifestTest {
    static func check(_ value: @autoclosure () -> Bool) { if !value(){fatalError("synthetic QA manifest assertion")} }
    static func main() {
        check(AxisLocalPreviewQA.matchesFixtureText(AxisLocalPreviewQA.fixtureText))
        check(!AxisLocalPreviewQA.matchesFixtureText(AxisLocalPreviewQA.fixtureText+" "))
        let key=Curve25519.Signing.PrivateKey(),pub=key.publicKey.rawRepresentation
        let runtime=String(repeating:"a",count:64),instance=String(repeating:"b",count:64),journal=String(repeating:"c",count:64)
        let project="12345678-1234-4123-8123-123456789012",session="abcdefab-abcd-4abc-8abc-abcdefabcdef"
        let root="/private/tmp/axis-local-preview-qa-12345678-1234-4123-8123-123456789012/project"
        let fixed=[AxisLocalPreviewQA.domain,AxisLocalPreviewQA.identifier,AxisLocalPreviewQA.purpose,"ABCDEFGHIJ",String(repeating:"d",count:40),String(repeating:"e",count:40),runtime,instance,journal,"12345",project,session,root,"1","2","3.4","2000",AxisLocalPreviewQA.fixtureName,"1","5","3.4",String(AxisLocalPreviewQA.fixtureText.utf8.count),"3.4","3.4",AxisLocalPreviewQA.fixtureDigest]
        func signed(_ lines:[String])->Data {
            let data=Data((lines.joined(separator:"\n")+"\n").utf8)
            return data + (try! key.signature(for:data))
        }
        let bytes=signed(fixed)
        let m=AxisLocalPreviewQA.parse(bytes,key:pub,now:1000)
        check(m != nil);check(m!.scope.project==project);check(m!.root==root)
        var requirement:SecRequirement?
        check(SecRequirementCreateWithString(m!.requirement as CFString,[],&requirement)==errSecSuccess && requirement != nil)
        check(AxisLocalPreviewQA.Scope.parse(m!.scope.dto)==m!.scope)
        check(AxisLocalPreviewQA.parse(bytes,key:Data(repeating:0,count:32),now:1000)==nil)
        check(AxisLocalPreviewQA.parse(bytes,key:Curve25519.Signing.PrivateKey().publicKey.rawRepresentation,now:1000)==nil)
        check(AxisLocalPreviewQA.parse(bytes,key:pub,now:2000)==nil)
        // A correctly signed manifest for a different candidate, even with
        // the same QA prefix, may not provision this compiled identity.
        let qaPrefix="com.axis.qa.localProjectPreview."
        guard AxisLocalPreviewQA.identifier.hasPrefix(qaPrefix),
              AxisLocalPreviewQA.uuid(String(AxisLocalPreviewQA.identifier.dropFirst(qaPrefix.count))) else {
            print("FAIL: compiled QA identity uses the already-consumed fixed bundle identifier")
            exit(1)
        }
        var otherID=fixed;otherID[1]="com.axis.qa.localProjectPreview.abcdefab-abcd-4abc-8abc-abcdefabcdef"
        check(AxisLocalPreviewQA.parse(signed(otherID),key:pub,now:1000)==nil)
        var oldID=fixed;oldID[1]="com.axis.qa.localProjectPreview.20270101.v1"
        check(AxisLocalPreviewQA.parse(signed(oldID),key:pub,now:1000)==nil)
        var tampered=bytes;tampered[0] ^= 1
        check(AxisLocalPreviewQA.parse(tampered,key:pub,now:1000)==nil)
        for (index,value) in [(0,"other"),(1,"com.axis.local.axisClient"),(2,"real"),(3,"wrong"),(4,"wrong"),(6,"wrong"),(9,"80"),(10,"axis-demo"),(12,"/Users/real/project"),(15,"03.4"),(16,"999999"),(17,"other.txt"),(24,String(repeating:"a",count:64))] {
            var bad=fixed;bad[index]=value
            check(AxisLocalPreviewQA.parse(signed(bad),key:pub,now:1000)==nil)
        }
        check(AxisLocalPreviewQA.Scope.parse(m!.scope.dto.merging(["path":root]){_,new in new})==nil)
        check(AxisLocalPreviewQA.bytes("abcd")==nil)
        // Actual isolated root with exactly the known synthetic member. No
        // general user folder, publisher provisioning, or picker is invoked.
        let base=URL(fileURLWithPath:"/private/tmp/axis-local-preview-qa-"+UUID().uuidString.lowercased(),isDirectory:true)
        let fixture=base.appendingPathComponent("project",isDirectory:true)
        let fm=FileManager.default
        try! fm.createDirectory(at:base,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer{try? fm.removeItem(at:base)}
        try! fm.createDirectory(at:fixture,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        let file=fixture.appendingPathComponent(AxisLocalPreviewQA.fixtureName)
        try! Data(AxisLocalPreviewQA.fixtureText.utf8).write(to:file)
        check(chmod(file.path,0o600)==0)
        var rs=stat(),fs=stat()
        check(lstat(fixture.path,&rs)==0 && lstat(file.path,&fs)==0)
        func stamp(_ t:timespec)->String{"\(t.tv_sec).\(t.tv_nsec)"}
        var actual=fixed
        actual[12]=fixture.path;actual[13]=String(rs.st_dev);actual[14]=String(rs.st_ino);actual[15]=stamp(rs.st_birthtimespec)
        actual[18]=String(fs.st_dev);actual[19]=String(fs.st_ino);actual[20]=stamp(fs.st_birthtimespec);actual[21]=String(fs.st_size);actual[22]=stamp(fs.st_mtimespec);actual[23]=stamp(fs.st_ctimespec)
        let manifest=AxisLocalPreviewQA.parse(signed(actual),key:pub,now:1000)!
        let lease=try! AxisLocalPreviewLease(selectedURL:fixture)
        let listing=try! lease.qaListing(manifest)
        check(listing.rows.count==1 && listing.rows[0].name==AxisLocalPreviewQA.fixtureName)
        check(try! lease.qaRead(listing.rows[0],manifest)==AxisLocalPreviewQA.fixtureText)
        let extra=fixture.appendingPathComponent(".unexpected")
        try! Data("synthetic extra".utf8).write(to:extra)
        do{_ = try lease.qaListing(manifest);fatalError("extra member accepted")}catch{}
        check(!lease.isActive)
        try! fm.removeItem(at:extra)
        let changed=try! AxisLocalPreviewLease(selectedURL:fixture)
        let row=try! changed.qaListing(manifest).rows[0]
        try! Data(repeating:65,count:AxisLocalPreviewQA.fixtureText.utf8.count).write(to:file)
        do{_ = try changed.qaRead(row,manifest);fatalError("changed fixture accepted")}catch{}
        check(!changed.isActive)
        print("PASS: synthetic publisher canonical manifest, scope, expiry, key and signature rejection")
    }
}
