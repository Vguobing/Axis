import Foundation
import Security
import CryptoKit

private enum Failure:Error{case failed}
private func check(_ value:Bool,_ label:String)throws{guard value else{print("FAIL: \(label)");throw Failure.failed}}
private func deny(_ op:()throws->Void)throws{do{try op()}catch{return};throw Failure.failed}
private final class Key:AxisInstallationSigningKey{
    let protection=AxisInstallationKeyProtection.secureEnclaveThisDeviceOnly
    let key=P256.Signing.PrivateKey()
    func publicKeyX963()throws->Data{key.publicKey.x963Representation}
    func signSHA256P1363(_ transcript:Data)throws->Data{try key.signature(for:transcript).rawRepresentation}
}
private final class Keys:AxisInstallationKeyStorage{
    let creationProtection=AxisInstallationKeyProtection.secureEnclaveThisDeviceOnly
    var key:Key?,creates=0,reads=0
    func read(_ namespace:AxisInstallationJournal)throws->AxisInstallationKeyLookup{
        reads+=1;guard let key else{return .absent};return .present(.init(namespace:namespace,signer:key))
    }
    func createIfAbsent(_ namespace:AxisInstallationJournal)throws->AxisInstallationKeyCreation{
        guard key==nil else{return .alreadyPresent};let k=Key();key=k;creates+=1;return .created(publicKeyX963:try k.publicKeyX963())
    }
}
private final class Items:AxisInstallationItemAPI{
    var rows=[String:[String:Any]](),adds=0,reads=0
    func copy(_ q:[String:Any])->(OSStatus,Any?){
        reads+=1
        guard q[kSecAttrAccessGroup as String] as? String == "FAKETEAM01."+AxisCredentialPersistenceQA.bundleID,
              let tag=q[kSecAttrAccount as String] as? String,var row=rows[tag] else{return(errSecItemNotFound,nil)}
        if q[kSecMatchLimit as String] as? String==kSecMatchLimitAll as String{
            if q[kSecAttrSynchronizable as String] as? Bool==true{return(errSecItemNotFound,nil)}
            row.removeValue(forKey:kSecValueData as String);row.removeValue(forKey:kSecValuePersistentRef as String);return(errSecSuccess,[row])
        };return(errSecSuccess,row)
    }
    func add(_ q:[String:Any])->OSStatus{
        guard q[kSecAttrAccessGroup as String] as? String == "FAKETEAM01."+AxisCredentialPersistenceQA.bundleID,
              let tag=q[kSecAttrAccount as String] as? String,rows[tag]==nil else{return errSecParam}
        adds+=1;var row=q;row[kSecAttrSynchronizable as String]=false;row[kSecValuePersistentRef as String]=Data(UUID().uuidString.utf8);rows[tag]=row;return errSecSuccess
    }
}
@main private struct Tests{
    static func main()throws{
        let group="FAKETEAM01."+AxisCredentialPersistenceQA.bundleID
        try check(try AxisCredentialPersistenceQA.checkedGroup(bundleID:AxisCredentialPersistenceQA.bundleID,group:group)==group,"exact private identity")
        try deny{_ = try AxisCredentialPersistenceQA.checkedGroup(bundleID:"com.axis.local.axisClient",group:group)}
        try deny{_ = try AxisCredentialPersistenceQA.checkedGroup(bundleID:AxisCredentialPersistenceQA.bundleID,group:"FAKETEAM01.com.axis.local.axisClient")}
        for bad in ["", "$(AXIS_QA_ACCESS_GROUP)","123."+AxisCredentialPersistenceQA.bundleID,
                    "FAKETEAM01.extra."+AxisCredentialPersistenceQA.bundleID,"FAKETEAM01."+AxisCredentialPersistenceQA.bundleID+".other"]{
            try deny{_ = try AxisCredentialPersistenceQA.checkedGroup(bundleID:AxisCredentialPersistenceQA.bundleID,group:bad)}
        }
        let keys=Keys(),items=Items(),root=URL(fileURLWithPath:NSTemporaryDirectory()).appendingPathComponent("axis-credential-persistence-qa-"+UUID().uuidString)
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700]);defer{try? FileManager.default.removeItem(at:root)}
        func instance(_ leaf:String="selector")throws->AxisCredentialPersistenceQA{
            .init(keys:keys,selection:AxisV2SelectionFileStore(testDirectory:root.appendingPathComponent(leaf)),vault:{clock in
                try AxisV2CredentialVault(appPrivateAccessGroup:group,protectedDataAvailable:{true},keyStore:keys,clock:clock,items:items)
            })
        }
        let noSelection=try instance("verify-first")
        try deny{try noSelection.verify()}
        try deny{try noSelection.verify()}
        try deny{try noSelection.create()}
        try check(keys.creates==0 && items.adds==0,"failed Verify disallows all subsequent operations in the same process phase")
        let first=try instance()
        try first.create()
        try deny{try first.verify()}
        try deny{try first.create()}
        try check(keys.creates==1 && items.adds==1,"one append-only create")
        let fresh=try instance()
        try fresh.verify()
        let readCounts=(keys.reads,items.reads)
        try deny{try fresh.verify()}
        try deny{try fresh.create()}
        try check((keys.reads,items.reads)==readCounts,"repeated successful Verify and Create do not touch storage")
        try check(keys.creates==1 && items.adds==1,"fresh instance verifies exact identity and 24h without mutation")
        let absent=try instance("missing")
        try deny{try absent.verify()}
        try deny{try absent.create()}
        try check(keys.creates==1 && items.adds==1,"existing key never repairs missing selector")
        keys.key=Key()
        let bad=try instance()
        try deny{try bad.verify()}
        let badReads=(keys.reads,items.reads)
        try deny{try bad.verify()}
        try deny{try bad.create()}
        try check((keys.reads,items.reads)==badReads,"wrong-key Verify cannot repeat or create")
        try check(keys.creates==1 && items.adds==1,"substitution cannot mutate")
        print("PASS: synthetic cold-instance identity/storage, expiry boundary, fail-closed, no replay")
    }
}
