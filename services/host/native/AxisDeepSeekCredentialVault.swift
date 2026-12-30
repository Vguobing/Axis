// Isolated macOS native DeepSeek vault. No registration, product UI, actual
// Keychain use during tests, provider calls, CLI/env discovery, update/delete,
// or fallback service/access group. The future secure native UI supplies a
// new manually entered key directly; IPC receives only opaque metadata.
// Provider keys are not proven balance-only; Axis policy restricts use.
import Foundation
import CoreFoundation
import CryptoKit
import Security
import LocalAuthentication

enum AxisDeepSeekVaultFailure:String,Error,Equatable {
    case profileUnavailable,invalidBinding,consentDenied,attemptDenied,expired,closed
    case invalidKey,storageUnavailable,conflict,addUnconfirmed,readbackUnconfirmed,authorizationDenied,capacity
}
private let vaultUUID="[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}"
private let vaultMaxTime:Int64=8_640_000_000_000_000
private func vaultExact(_ pattern:String,_ value:String)->Bool{
    let r=NSRange(value.startIndex...,in:value)
    return (try? NSRegularExpression(pattern:pattern))?.firstMatch(in:value,range:r)?.range==r
}
private func vaultKey(_ value:String)->Bool{(1...512).contains(value.utf8.count)&&value.utf8.allSatisfy{(33...126).contains($0)}}
private func vaultHash(_ value:Data)->String{SHA256.hash(data:value).map{String(format:"%02x",$0)}.joined()}

struct AxisDeepSeekProvisioningAttempt:Equatable,Sendable{
    let attemptId:String,accountRef:String,ownerId:String,runtimeId:String,journalId:String
    let credentialEpoch:Int64,attemptExpiresAt:Int64,authorizationExpiresAt:Int64
    // Construct only from trusted authenticated registry pending attempt +
    // explicit locally selected authorization expiry, never renderer claims.
    init(attemptId:String,accountRef:String,ownerId:String,runtimeId:String,journalId:String,credentialEpoch:Int64,
         attemptExpiresAt:Int64,authorizationExpiresAt:Int64)throws{
        guard vaultExact(vaultUUID,attemptId),vaultExact("account-"+vaultUUID,accountRef),
              vaultExact("[A-Za-z0-9_-]{1,128}",ownerId),vaultExact("[a-f0-9]{64}",runtimeId),
              vaultExact("[a-f0-9]{64}",journalId),(1...9_007_199_254_740_991).contains(credentialEpoch),
              (0...vaultMaxTime).contains(attemptExpiresAt),(0...vaultMaxTime).contains(authorizationExpiresAt)
        else{throw AxisDeepSeekVaultFailure.invalidBinding}
        self.attemptId=attemptId;self.accountRef=accountRef;self.ownerId=ownerId;self.runtimeId=runtimeId;self.journalId=journalId
        self.credentialEpoch=credentialEpoch;self.attemptExpiresAt=attemptExpiresAt;self.authorizationExpiresAt=authorizationExpiresAt
    }
}
struct AxisDeepSeekNativeCredentialMetadata:Equatable,Sendable{
    let attempt:AxisDeepSeekProvisioningAttempt
    let credentialRef:String
    // Trusted registry-to-native reconstruction on explicit read; this is
    // metadata only, never proof or authority by itself.
    init(attempt:AxisDeepSeekProvisioningAttempt,credentialRef:String)throws{
        guard vaultExact("nativecred-"+vaultUUID,credentialRef) else{throw AxisDeepSeekVaultFailure.invalidBinding}
        self.attempt=attempt;self.credentialRef=credentialRef
    }
    var binding:AxisDeepSeekBalanceBinding{
        get throws{try AxisDeepSeekBalanceBinding(accountRef:attempt.accountRef,runtimeId:attempt.runtimeId,
            credentialRef:credentialRef,credentialEpoch:attempt.credentialEpoch,expiresAt:attempt.authorizationExpiresAt)}
    }
    // Exactly matches provider_account_registry.verifyNativeBinding evidence.
    // No key, hash of key, item tag, group, or persistent Keychain reference.
    var registryEvidence:[String:Any]{
        ["attemptId":attempt.attemptId,"accountRef":attempt.accountRef,"ownerId":attempt.ownerId,"provider":"deepseek",
         "runtimeId":attempt.runtimeId,"journalId":attempt.journalId,"credentialEpoch":attempt.credentialEpoch,
         "credentialRef":credentialRef,"expiresAt":attempt.authorizationExpiresAt]
    }
}
struct AxisDeepSeekCredentialConsent:Sendable{
    fileprivate let metadata:AxisDeepSeekNativeCredentialMetadata
    fileprivate let keyDigest:String
    fileprivate let receiptId:UUID
    // Trusted native confirmation UI only, never serialized. The exact typed
    // key is bound without exposing or persisting the digest.
    fileprivate init(metadata:AxisDeepSeekNativeCredentialMetadata,key:String)throws{
        guard vaultKey(key) else{throw AxisDeepSeekVaultFailure.invalidKey}
        self.metadata=metadata;self.keyDigest=vaultHash(Data(key.utf8));self.receiptId=UUID()
    }
}
private struct AxisDeepSeekVaultRecord:Equatable{
    static let maxBytes=2048
    let metadata:AxisDeepSeekNativeCredentialMetadata,key:String
    func encode()->Data{
        let a=metadata.attempt
        return Data(["axis/provider/deepseek/native-credential/v1",a.attemptId,a.accountRef,a.ownerId,a.runtimeId,a.journalId,
                     String(a.credentialEpoch),String(a.attemptExpiresAt),String(a.authorizationExpiresAt),metadata.credentialRef,key].joined(separator:"\n").utf8)
    }
    static func decode(_ data:Data)throws->Self{
        guard (1...maxBytes).contains(data.count),data.allSatisfy({$0==10||(32...126).contains($0)}),
              let text=String(data:data,encoding:.utf8) else{throw AxisDeepSeekVaultFailure.storageUnavailable}
        let fields=text.components(separatedBy:"\n")
        guard fields.count==11,fields[0]=="axis/provider/deepseek/native-credential/v1",vaultKey(fields[10])
        else{throw AxisDeepSeekVaultFailure.storageUnavailable}
        func integer(_ n:Int)throws->Int64{
            guard let value=Int64(fields[n]),String(value)==fields[n] else{throw AxisDeepSeekVaultFailure.storageUnavailable}
            return value
        }
        let attempt=try AxisDeepSeekProvisioningAttempt(attemptId:fields[1],accountRef:fields[2],ownerId:fields[3],runtimeId:fields[4],
            journalId:fields[5],credentialEpoch:integer(6),attemptExpiresAt:integer(7),authorizationExpiresAt:integer(8))
        let metadata=try AxisDeepSeekNativeCredentialMetadata(attempt:attempt,credentialRef:fields[9])
        let record=Self(metadata:metadata,key:fields[10])
        guard record.encode()==data else{throw AxisDeepSeekVaultFailure.storageUnavailable}
        return record
    }
}

// Only dedicated signed app-private Data Protection Keychain access group.
// Missing trusted configuration means no vault object, query, or fallback.
struct AxisDeepSeekVaultProfile:Sendable{
    let accessGroup:String
    init(trustedAppPrivateGroup:String?,bundleIdentifier:String?)throws{
        guard let group=trustedAppPrivateGroup,let bundle=bundleIdentifier,!bundle.isEmpty,
              group.utf8.count<=255,group.hasSuffix("."+bundle)
        else{throw AxisDeepSeekVaultFailure.profileUnavailable}
        let prefix=String(group.dropLast(bundle.count+1))
        guard vaultExact("[A-Z0-9]{10}",prefix),group==prefix+"."+bundle,
              vaultExact("[A-Za-z0-9.-]{1,255}",group) else{throw AxisDeepSeekVaultFailure.profileUnavailable}
        accessGroup=group
    }
}
protocol AxisDeepSeekVaultItems:Sendable{
    func copy(_ query:[String:Any])->(OSStatus,Any?)
    func add(_ attributes:[String:Any])->OSStatus
}
private struct AxisDeepSeekSystemVaultItems:AxisDeepSeekVaultItems{
    func copy(_ query:[String:Any])->(OSStatus,Any?){
        var result:CFTypeRef?;let status=SecItemCopyMatching(query as CFDictionary,&result);return(status,result)
    }
    func add(_ attributes:[String:Any])->OSStatus{SecItemAdd(attributes as CFDictionary,nil)}
}
final class AxisDeepSeekCredentialVault:AxisDeepSeekBalanceKeyResolver,@unchecked Sendable{
    static let service="org.axis.private.provider.deepseek.credential.v1"
    private let profile:AxisDeepSeekVaultProfile
    private let runtimeId:String,journalId:String
    private let items:any AxisDeepSeekVaultItems
    private let pendingPolicy:@Sendable (AxisDeepSeekNativeCredentialMetadata)->Bool
    private let currentPolicy:@Sendable (AxisDeepSeekBalanceBinding)->AxisDeepSeekNativeCredentialMetadata?
    private let clock:@Sendable ()->Int64
    private let lock=NSLock()
    private var prepared:[String:AxisDeepSeekNativeCredentialMetadata]=[:],verified:[String:AxisDeepSeekNativeCredentialMetadata]=[:]
    private var currentConsents:[String:UUID]=[:]
    private var spent=Set<String>(),invalidated=Set<AxisDeepSeekBalanceBindingKey>()
    private var last:Int64 = -1,faulted=false,closed=false
    private struct AxisDeepSeekBalanceBindingKey:Hashable{
        let accountRef:String,credentialRef:String,runtimeId:String,credentialEpoch:Int64
        init(_ b:AxisDeepSeekBalanceBinding){accountRef=b.accountRef;credentialRef=b.credentialRef;runtimeId=b.runtimeId;credentialEpoch=b.credentialEpoch}
    }

    // Future trusted host helper: explicit signed config; no generic fallback.
    // This initializer is not invoked by any app, route or startup code.
    convenience init(trustedAppPrivateGroup:String?,bundleIdentifier:String?,runtimeId:String,journalId:String,
         pendingPolicy:@escaping @Sendable (AxisDeepSeekNativeCredentialMetadata)->Bool,
         currentPolicy:@escaping @Sendable (AxisDeepSeekBalanceBinding)->AxisDeepSeekNativeCredentialMetadata?)throws{
        let profile=try AxisDeepSeekVaultProfile(trustedAppPrivateGroup:trustedAppPrivateGroup,bundleIdentifier:bundleIdentifier)
        try self.init(profile:profile,runtimeId:runtimeId,journalId:journalId,items:AxisDeepSeekSystemVaultItems(),
            pendingPolicy:pendingPolicy,currentPolicy:currentPolicy,clock:{Int64(Date().timeIntervalSince1970*1000)})
    }
    // Trusted fixture injection. No I/O or policy lookup in constructor.
    init(profile:AxisDeepSeekVaultProfile,runtimeId:String,journalId:String,items:any AxisDeepSeekVaultItems,
         pendingPolicy:@escaping @Sendable (AxisDeepSeekNativeCredentialMetadata)->Bool,
         currentPolicy:@escaping @Sendable (AxisDeepSeekBalanceBinding)->AxisDeepSeekNativeCredentialMetadata?,
         clock:@escaping @Sendable ()->Int64)throws{
        guard vaultExact("[a-f0-9]{64}",runtimeId),vaultExact("[a-f0-9]{64}",journalId) else{throw AxisDeepSeekVaultFailure.invalidBinding}
        self.profile=profile;self.runtimeId=runtimeId;self.journalId=journalId;self.items=items
        self.pendingPolicy=pendingPolicy;self.currentPolicy=currentPolicy;self.clock=clock
    }
    private func now()throws->Int64{
        guard !closed else{throw AxisDeepSeekVaultFailure.closed}
        let t=clock()
        guard !faulted,(0...vaultMaxTime).contains(t),t>=last else{faulted=true;throw AxisDeepSeekVaultFailure.expired}
        last=t;return t
    }
    private func scope(_ m:AxisDeepSeekNativeCredentialMetadata)throws{
        guard m.attempt.runtimeId==runtimeId,m.attempt.journalId==journalId else{throw AxisDeepSeekVaultFailure.invalidBinding}
    }
    private func pending(_ m:AxisDeepSeekNativeCredentialMetadata)throws{
        try scope(m)
        let t=try now(),a=m.attempt
        guard t<a.attemptExpiresAt,a.attemptExpiresAt-t<=300_000,t<a.authorizationExpiresAt else{throw AxisDeepSeekVaultFailure.expired}
        guard !invalidated.contains(AxisDeepSeekBalanceBindingKey(try m.binding)),pendingPolicy(m) else{throw AxisDeepSeekVaultFailure.attemptDenied}
    }
    // New opaque reference is allocated locally before secure native
    // confirmation. No storage lookup/secret is involved here.
    func prepare(_ attempt:AxisDeepSeekProvisioningAttempt)throws->AxisDeepSeekNativeCredentialMetadata{
        lock.lock();defer{lock.unlock()}
        let metadata=try AxisDeepSeekNativeCredentialMetadata(attempt:attempt,credentialRef:"nativecred-"+UUID().uuidString.lowercased())
        guard prepared.count+spent.count<128,!prepared.values.contains(where:{$0.attempt.attemptId==attempt.attemptId}),
              !spent.contains(attempt.attemptId) else{throw AxisDeepSeekVaultFailure.capacity}
        try pending(metadata);prepared[metadata.credentialRef]=metadata;return metadata
    }
    func confirm(_ metadata:AxisDeepSeekNativeCredentialMetadata,manuallyEnteredKey:String,confirmed:Bool)throws->AxisDeepSeekCredentialConsent{
        lock.lock();defer{lock.unlock()}
        guard prepared[metadata.credentialRef]==metadata else{throw AxisDeepSeekVaultFailure.consentDenied}
        // A new confirmation dialog resolves the preceding consent even if
        // the user declines or changes the key. Never accept an older answer.
        currentConsents.removeValue(forKey:metadata.credentialRef)
        guard confirmed else{throw AxisDeepSeekVaultFailure.consentDenied}
        do{try pending(metadata)}catch{forgetAttempt(metadata);throw error}
        let consent=try AxisDeepSeekCredentialConsent(metadata:metadata,key:manuallyEnteredKey)
        currentConsents[metadata.credentialRef]=consent.receiptId
        return consent
    }
    private func tag(_ m:AxisDeepSeekNativeCredentialMetadata)->String{
        // One durable slot per host-issued random attempt, not per ephemeral
        // UI-generated reference. A restart after uncertain add cannot create
        // a second key item for that attempt. Exact ref is checked in data.
        vaultHash(Data(["axis/deepseek/provider-vault/v1",m.attempt.runtimeId,m.attempt.journalId,m.attempt.attemptId].joined(separator:"\n").utf8))
    }
    private func base(_ m:AxisDeepSeekNativeCredentialMetadata)->[String:Any]{
        [kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:Self.service,
         kSecAttrAccount as String:tag(m),kSecAttrAccessGroup as String:profile.accessGroup,
         kSecUseDataProtectionKeychain as String:true]
    }
    private func noInteraction()->LAContext{let c=LAContext();c.interactionNotAllowed=true;return c}
    private func syncFalse(_ value:Any?)->Bool{
        guard let n=value as? NSNumber else{return false}
        if CFGetTypeID(n)==CFBooleanGetTypeID(){return !n.boolValue}
        return ["c","s","i","l","q","C","S","I","L","Q"].contains(String(cString:n.objCType))&&n.int64Value==0
    }
    private func attributes(_ r:[String:Any],_ m:AxisDeepSeekNativeCredentialMetadata)throws{
        guard r[kSecClass as String] as? String==kSecClassGenericPassword as String,
              r[kSecAttrService as String] as? String==Self.service,
              r[kSecAttrAccount as String] as? String==tag(m),r[kSecAttrAccessGroup as String] as? String==profile.accessGroup,
              r[kSecAttrAccessible as String] as? String==kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String,
              syncFalse(r[kSecAttrSynchronizable as String])
        else{throw AxisDeepSeekVaultFailure.storageUnavailable}
    }
    private struct ReadRecord:Equatable{let record:AxisDeepSeekVaultRecord;let persistent:Data}
    private func oneRead(_ m:AxisDeepSeekNativeCredentialMetadata)throws->ReadRecord{
        // Exact item identity only. No listing of service, group, CLI or other
        // keys. Match any synchronizable state to detect duplicate/mismatched
        // metadata; the actual data lookup must be the same non-sync item.
        var q=base(m);q[kSecAttrSynchronizable as String]=kSecAttrSynchronizableAny
        q[kSecMatchLimit as String]=kSecMatchLimitAll;q[kSecReturnAttributes as String]=true
        q[kSecUseAuthenticationContext as String]=noInteraction()
        let (status,raw)=items.copy(q)
        guard status==errSecSuccess,let rows=raw as? [[String:Any]],rows.count==1,
              rows[0][kSecValueData as String]==nil else{throw AxisDeepSeekVaultFailure.storageUnavailable}
        try attributes(rows[0],m)
        var one=base(m);one[kSecAttrSynchronizable as String]=false
        one[kSecMatchLimit as String]=kSecMatchLimitOne;one[kSecReturnAttributes as String]=true
        one[kSecReturnData as String]=true;one[kSecReturnPersistentRef as String]=true
        one[kSecUseAuthenticationContext as String]=noInteraction()
        let (s,v)=items.copy(one)
        guard s==errSecSuccess,let r=v as? [String:Any],
              let data=r[kSecValueData as String] as? Data,(1...AxisDeepSeekVaultRecord.maxBytes).contains(data.count),
              let persistent=r[kSecValuePersistentRef as String] as? Data,(1...4096).contains(persistent.count)
        else{throw AxisDeepSeekVaultFailure.storageUnavailable}
        try attributes(r,m)
        let record=try AxisDeepSeekVaultRecord.decode(data)
        guard record.metadata==m else{throw AxisDeepSeekVaultFailure.storageUnavailable}
        return ReadRecord(record:record,persistent:persistent)
    }
    private func stableRead(_ m:AxisDeepSeekNativeCredentialMetadata)throws->ReadRecord{
        let a=try oneRead(m),b=try oneRead(m)
        guard a==b else{throw AxisDeepSeekVaultFailure.conflict}
        return b
    }
    // Atomic add only. Any submitted add/uncertain return/readback failure
    // consumes the local attempt. Never retry, overwrite or delete a secret.
    func provision(_ metadata:AxisDeepSeekNativeCredentialMetadata,manuallyEnteredKey:String,consent:AxisDeepSeekCredentialConsent)throws->AxisDeepSeekNativeCredentialMetadata{
        lock.lock();defer{lock.unlock()}
        guard prepared[metadata.credentialRef]==metadata,consent.metadata==metadata,
              currentConsents[metadata.credentialRef]==consent.receiptId,vaultKey(manuallyEnteredKey),consent.keyDigest==vaultHash(Data(manuallyEnteredKey.utf8))
        else{throw AxisDeepSeekVaultFailure.consentDenied}
        do{try pending(metadata)}catch{forgetAttempt(metadata);throw error}
        // Consumed before add; no automatic replacement/retry even when OS
        // error cannot determine whether the item exists.
        forgetAttempt(metadata)
        let record=AxisDeepSeekVaultRecord(metadata:metadata,key:manuallyEnteredKey)
        var attributes=base(metadata)
        attributes[kSecAttrAccessible as String]=kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        attributes[kSecAttrSynchronizable as String]=false
        attributes[kSecValueData as String]=record.encode()
        attributes[kSecUseAuthenticationContext as String]=noInteraction()
        let status=items.add(attributes)
        guard status==errSecSuccess else{throw AxisDeepSeekVaultFailure.addUnconfirmed}
        do{
            try pending(metadata)
            let saved=try stableRead(metadata)
            guard saved.record==record else{throw AxisDeepSeekVaultFailure.readbackUnconfirmed}
            try pending(metadata)
        }catch{throw AxisDeepSeekVaultFailure.readbackUnconfirmed}
        verified[metadata.credentialRef]=metadata
        return metadata
    }
    // Trusted registry binding callback: metadata only, from known successfully
    // provisioned current attempt + exact persisted readback. Lost process/add
    // needs separate explicit reconciliation (not auto-binding a guessed ref).
    func verifyNativeBinding(_ metadata:AxisDeepSeekNativeCredentialMetadata)throws->AxisDeepSeekNativeCredentialMetadata{
        lock.lock();defer{lock.unlock()}
        guard verified[metadata.credentialRef]==metadata else{throw AxisDeepSeekVaultFailure.attemptDenied}
        do{try pending(metadata);_ = try stableRead(metadata);try pending(metadata);return metadata}
        catch{forgetAttempt(metadata);throw error}
    }
    // Cancellation before add creates nothing. After known/unknown add the
    // reference is never silently reused or removed; explicit reconciliation
    // or cleanup of the orphan belongs to a later reviewed workflow.
    private func forgetAttempt(_ metadata:AxisDeepSeekNativeCredentialMetadata){
        prepared.removeValue(forKey:metadata.credentialRef);verified.removeValue(forKey:metadata.credentialRef)
        currentConsents.removeValue(forKey:metadata.credentialRef);spent.insert(metadata.attempt.attemptId)
    }
    func cancel(_ metadata:AxisDeepSeekNativeCredentialMetadata){
        lock.lock();defer{lock.unlock()}
        if prepared[metadata.credentialRef]==metadata || verified[metadata.credentialRef]==metadata{forgetAttempt(metadata)}
    }
    // Called by trusted host only after durable local disable/revoke/reauth
    // commits. No physical key deletion or lookup. A future bridge must also
    // cancel the in-flight broker Task and not publish any late data.
    func invalidate(_ binding:AxisDeepSeekBalanceBinding)throws{
        lock.lock();defer{lock.unlock()}
        guard binding.runtimeId==runtimeId else{throw AxisDeepSeekVaultFailure.invalidBinding}
        let key=AxisDeepSeekBalanceBindingKey(binding)
        guard invalidated.contains(key)||invalidated.count<256 else{closed=true;throw AxisDeepSeekVaultFailure.capacity}
        invalidated.insert(key)
    }
    private func current(_ binding:AxisDeepSeekBalanceBinding)throws->AxisDeepSeekNativeCredentialMetadata{
        let t=try now()
        guard binding.runtimeId==runtimeId,t<binding.expiresAt,!invalidated.contains(AxisDeepSeekBalanceBindingKey(binding)),
              let m=currentPolicy(binding),m.attempt.runtimeId==runtimeId,m.attempt.journalId==journalId,
              try m.binding==binding else{throw AxisDeepSeekVaultFailure.authorizationDenied}
        return m
    }
    // This protocol method is used ONLY by the private native HTTPS broker.
    // Caller never sees a raw key through public/metadata/Flutter contracts.
    func resolveExplicitlyGrantedBalanceKey(_ binding:AxisDeepSeekBalanceBinding)throws->String{
        lock.lock();defer{lock.unlock()}
        let metadata=try current(binding),saved=try stableRead(metadata)
        guard try current(binding)==metadata else{throw AxisDeepSeekVaultFailure.authorizationDenied}
        return saved.record.key
    }
    func close(){lock.lock();closed=true;prepared.removeAll();verified.removeAll();currentConsents.removeAll();lock.unlock()}
}
