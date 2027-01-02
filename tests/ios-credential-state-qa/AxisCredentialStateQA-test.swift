import Foundation
import Security
import CoreFoundation
import Darwin
private enum Failure:Error{case failed}
private func check(_ value:Bool,_ label:String)throws{guard value else{print("FAIL: \(label)");throw Failure.failed}}
@main private struct Tests{
    static func main()throws{
        let ready=AxisCredentialReadinessQA.Snapshot(sceneForeground:true,appActive:true,protectedData:true,hardwareAvailable:true,bundleID:AxisCredentialReadinessQA.bundleID,accessGroup:"FAKETEAM01."+AxisCredentialReadinessQA.bundleID)
        var reads=0
        let reader=AxisCredentialStateQA.Reader(markers:{reads+=1;return [.absent,.present,.unknown]},slot:{id in reads+=1;return id == .installationKey ? .present:.absent})
        let denied=AxisCredentialStateQA.inspect(readiness:{ready},confirmed:false,reader:reader)
        try check(denied==nil && reads==0,"declined consent zero I/O")
        let blocked=AxisCredentialReadinessQA.Snapshot(sceneForeground:true,appActive:true,protectedData:false,hardwareAvailable:true,bundleID:AxisCredentialReadinessQA.bundleID,accessGroup:"FAKETEAM01."+AxisCredentialReadinessQA.bundleID)
        try check(AxisCredentialStateQA.inspect(readiness:{blocked},confirmed:true,reader:reader)==nil && reads==0,"blocked readiness zero I/O")
        let result=AxisCredentialStateQA.inspect(readiness:{ready},confirmed:true,reader:reader)
        try check(result?.markers == [.absent,.present,.unknown] && result?.installationKey == .present && result?.bearerSlots == Array(repeating:.absent,count:8),"fixed coarse status only")
        try check(reads==20,"exact two passes of three markers and nine exact slots")
        var calls=0
        let interrupted=AxisCredentialStateQA.Reader(markers:{calls+=1;return [.absent,.absent,.absent]},slot:{_ in calls+=1;return .absent})
        let loss=AxisCredentialStateQA.inspect(readiness:{calls==0 ? ready:blocked},confirmed:true,reader:interrupted)
        try check(loss==nil && calls==1,"readiness loss stops subsequent I/O and withholds result")
        var rounds=0
        let unstable=AxisCredentialStateQA.Reader(markers:{rounds+=1;return rounds==1 ? [.absent,.absent,.absent]:[.present,.absent,.absent]},slot:{_ in .absent})
        try check(AxisCredentialStateQA.inspect(readiness:{ready},confirmed:true,reader:unstable)?.markers == [.unknown,.unknown,.unknown],"moving state never interpreted as prior phase")
        let slots=AxisCredentialStateQA.Slot.all
        try check(slots.count==9 && Set(slots.map{$0.account}).count==9 && slots.allSatisfy{$0.account.utf8.count==64},"fixed unique exact synthetic account tags")
        let slot=AxisCredentialStateQA.Slot.installationKey,group="FAKETEAM01."+AxisCredentialReadinessQA.bundleID
        let q=AxisCredentialStateMetadata.query(slot,group:group)
        try check(Set(q.keys)==[kSecClass,kSecAttrService,kSecAttrAccount,kSecAttrAccessGroup,kSecAttrSynchronizable,kSecReturnAttributes,kSecMatchLimit].map{$0 as String}.reduce(into:Set<String>()){$0.insert($1)},"exact metadata-only query keys")
        try check(q[kSecAttrAccount as String] as? String==slot.account && q[kSecAttrAccessGroup as String] as? String==group && q[kSecReturnAttributes as String] as? Bool==true,"exact attribute-only selectors")
        var row:[String:Any]=[kSecAttrService as String:slot.service,kSecAttrAccount as String:slot.account,
            kSecAttrAccessGroup as String:group,kSecAttrAccessible as String:kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrGeneric as String:slot.marker,kSecAttrSynchronizable as String:kCFBooleanFalse as Any]
        func classify(_ code:OSStatus,_ value:Any?)->AxisCredentialStateQA.Status{AxisCredentialStateMetadata.classify(code,value,slot:slot,group:group)}
        try check(classify(errSecSuccess,[row]) == .present,"one exact local metadata row")
        try check(classify(errSecItemNotFound,nil) == .absent,"actual exact absence")
        for code in [errSecInteractionNotAllowed,errSecAuthFailed,errSecMissingEntitlement,errSecParam]{try check(classify(code,nil) == .unknown,"errors never absence")}
        try check(classify(errSecSuccess,[row,row]) == .unknown && classify(errSecSuccess,[]) == .unknown,"duplicate/empty success unknown")
        for key in [kSecValueData,kSecValueRef,kSecValuePersistentRef]{
            row[key as String]=Data([1]);try check(classify(errSecSuccess,[row]) == .unknown,"secret/ref result rejected");row.removeValue(forKey:key as String)
        }
        row[kSecAttrSynchronizable as String]=NSNumber(value:0)
        try check(classify(errSecSuccess,[row]) == .unknown,"ambiguous sync numeric not promoted")
        let root=URL(fileURLWithPath:NSTemporaryDirectory()).appendingPathComponent("axis-state-marker-test-"+UUID().uuidString)
        let fm=FileManager.default;try fm.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer{try? fm.removeItem(at:root)}
        let lib=root.appendingPathComponent("Library"),app=lib.appendingPathComponent("Application Support"),markerDir=app.appendingPathComponent("Axis-Remote-Selection-v1")
        func markers()->[AxisCredentialStateQA.Status]{AxisCredentialStateMarkers.syntheticDirectory(root.path,ready:{true})}
        try check(markers()==[.absent,.absent,.absent] && !fm.fileExists(atPath:lib.path),"missing path observed without mkdir")
        try fm.createDirectory(at:markerDir,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let selected=markerDir.appendingPathComponent("selected.v1")
        try Data([1]).write(to:selected);try check(chmod(selected.path,0o600)==0,"fixture marker mode")
        try check(markers()==[.present,.absent,.absent],"metadata only present")
        let symlink=markerDir.appendingPathComponent("selected.pending")
        try fm.createSymbolicLink(at:symlink,withDestinationURL:selected)
        try check(markers()==[.present,.unknown,.absent],"symlink leaf not followed")
        try check(AxisCredentialStateMarkers.syntheticDirectory(root.path,ready:{false})==[.unknown,.unknown,.unknown],"unready no observations")
        let old=app.appendingPathComponent("other");try fm.moveItem(at:markerDir,to:old)
        try fm.createSymbolicLink(at:markerDir,withDestinationURL:old)
        try check(markers()==[.unknown,.unknown,.unknown],"directory symlink not followed")
        print("PASS: explicit consent/readiness, bounded two-pass observation, unstable and interrupted fail closed")
        print("PASS: exact metadata-only slot query; error, duplicate, secret/ref and ambiguous sync results unknown")
        print("PASS: temporary fixture marker metadata, absent path unchanged, symlink leaves/directories denied")
    }
}
