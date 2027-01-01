// Isolated v2 bearer vault. Do not register with Runner or method channels yet.
// No v1 service/account access, update, deletion, implicit migration or fallback.
// Fixed eight immutable slots per runtime/journal/actor (across endpoint moves).
// Selection metadata is NOT authorization: restore only supplies a candidate to
// a fresh pinned v2 state/actor validation; the host is authoritative.
import Foundation
import CoreFoundation
import Security

enum AxisV2CredentialFailure: String, Error, Equatable {
    case malformed, scopeDenied, actorDenied, proofDenied, keyUnavailable, keyMismatch
    case expired, consentDenied, priorDenied, conflict, staleSelection, capacity
    case unavailable, addUnknown, readbackFailed, absent
}
private func v2Match(_ pattern: String,_ value: String) -> Bool {
    let full=NSRange(value.startIndex...,in:value)
    guard let r=try? NSRegularExpression(pattern:pattern),let m=r.firstMatch(in:value,range:full) else{return false}
    return m.range==full
}
private func v2Actor(_ value:String) -> Bool {v2Match("remote-[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}",value)}
private func v2Fingerprint(_ value:String) -> Bool {v2Match("[0-9a-f]{64}",value)}
private func v2Bearer(_ value:String) -> Bool {
    guard v2Match("[A-Za-z0-9_-]{43}",value),let b=Data(base64Encoded:value.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")+"="),b.count==32 else{return false}
    return axisEnrollmentBase64URL(b)==value
}
private let v2Lifetime:Int64=86_400_000
private let v2MaxIssued:Int64=9_007_199_254_740_991-v2Lifetime

struct AxisV2CredentialRecord: Equatable, Sendable {
    static let maxBytes=1024
    let scope:AxisPinnedRemoteScope
    let actorId:String
    let fingerprint:String
    let actorCreatedAt:Int64
    let credentialIssuedAt:Int64
    let expiresAt:Int64
    let bearer:String
    // Legacy V2 records have no trustworthy generation; never infer one.
    let generation:Int64?
    // All callers in this native module are trusted. No raw map/record from
    // Dart, QR, UserDefaults, or unverified HTTP may call the storage API.
    fileprivate init(scope:AxisPinnedRemoteScope,actorId:String,fingerprint:String,actorCreatedAt:Int64,credentialIssuedAt:Int64,expiresAt:Int64,bearer:String,generation:Int64?=nil) throws {
        guard v2Actor(actorId),v2Fingerprint(fingerprint),v2Bearer(bearer),
              (0...v2MaxIssued).contains(actorCreatedAt),(actorCreatedAt...v2MaxIssued).contains(credentialIssuedAt),
              expiresAt==credentialIssuedAt+v2Lifetime,generation.map({(1...9_007_199_254_740_991).contains($0)}) ?? true
        else{throw AxisV2CredentialFailure.malformed}
        // Persisted records must be real private-LAN scopes, not test loopback.
        do {_ = try AxisPinnedRemoteScope(endpoint:scope.endpoint,tlsFingerprint:scope.tlsFingerprint,runtimeId:scope.runtimeId,journalId:scope.journalId)}
        catch{throw AxisV2CredentialFailure.scopeDenied}
        self.scope=scope;self.actorId=actorId;self.fingerprint=fingerprint;self.actorCreatedAt=actorCreatedAt
        self.credentialIssuedAt=credentialIssuedAt;self.expiresAt=expiresAt;self.bearer=bearer;self.generation=generation
    }
    fileprivate func live(at now:Int64) throws {
        guard (0...9_007_199_254_740_991).contains(now),credentialIssuedAt<=now,now<expiresAt else{throw AxisV2CredentialFailure.expired}
    }
    // Canonical all-ASCII bounded fixed-field encoding; no duplicate JSON keys,
    // arbitrary user/model labels, ambiguous numbers or generic object decoder.
    fileprivate func encode() -> Data {
        // Preserve byte-for-byte legacy V2. The new tagged encoding appends
        // actual authenticated generation; old clients fail closed rather
        // than silently interpret it as an older credential.
        var fields=[generation==nil ? "axis/remote-credential/v2":"axis/remote-credential/v2-generation-v1",
                    scope.endpoint,scope.tlsFingerprint,scope.runtimeId,scope.journalId,actorId,fingerprint,
                    String(actorCreatedAt),String(credentialIssuedAt),String(expiresAt),bearer]
        if let generation{fields.append(String(generation))}
        return Data(fields.joined(separator:"\n").utf8)
    }
    fileprivate static func decode(_ data:Data) throws -> Self {
        guard (1...maxBytes).contains(data.count),data.allSatisfy({$0==10 || (32...126).contains($0)}),
              let text=String(data:data,encoding:.utf8) else{throw AxisV2CredentialFailure.malformed}
        let fields=text.components(separatedBy:"\n")
        let legacy=fields.count==11 && fields[0]=="axis/remote-credential/v2"
        let generated=fields.count==12 && fields[0]=="axis/remote-credential/v2-generation-v1"
        guard legacy || generated else{throw AxisV2CredentialFailure.malformed}
        func integer(_ i:Int) throws -> Int64 {
            guard let n=Int64(fields[i]),String(n)==fields[i] else{throw AxisV2CredentialFailure.malformed};return n
        }
        let scope:AxisPinnedRemoteScope
        do{scope=try AxisPinnedRemoteScope(endpoint:fields[1],tlsFingerprint:fields[2],runtimeId:fields[3],journalId:fields[4])}
        catch{throw AxisV2CredentialFailure.scopeDenied}
        let record=try Self(scope:scope,actorId:fields[5],fingerprint:fields[6],actorCreatedAt:integer(7),credentialIssuedAt:integer(8),expiresAt:integer(9),bearer:fields[10],generation:generated ? integer(11):nil)
        guard record.encode()==data else{throw AxisV2CredentialFailure.malformed};return record
    }
}

// This immutable locator contains private host/actor selection metadata, but
// no bearer, proof or private key material. Its hash
// address is only a bounded Keychain lookup; never accept it as host identity.
struct AxisV2CredentialLocator: Equatable, Sendable {
    let scope:AxisPinnedRemoteScope
    let actorId:String
    let fingerprint:String
    let actorCreatedAt:Int64
    let credentialIssuedAt:Int64
    let slot:Int
    let generation:Int64?
    init(scope:AxisPinnedRemoteScope,actorId:String,fingerprint:String,actorCreatedAt:Int64,credentialIssuedAt:Int64,slot:Int,generation:Int64?=nil) throws {
        guard v2Actor(actorId),v2Fingerprint(fingerprint),(0...v2MaxIssued).contains(actorCreatedAt),
              (actorCreatedAt...v2MaxIssued).contains(credentialIssuedAt),(0..<AxisV2CredentialVault.capacity).contains(slot),
              generation.map({(1...9_007_199_254_740_991).contains($0)}) ?? true
        else{throw AxisV2CredentialFailure.malformed}
        self.scope=scope;self.actorId=actorId;self.fingerprint=fingerprint;self.actorCreatedAt=actorCreatedAt
        self.credentialIssuedAt=credentialIssuedAt;self.slot=slot;self.generation=generation
    }
    fileprivate init(_ record:AxisV2CredentialRecord,slot:Int) throws {
        try self.init(scope:record.scope,actorId:record.actorId,fingerprint:record.fingerprint,actorCreatedAt:record.actorCreatedAt,credentialIssuedAt:record.credentialIssuedAt,slot:slot,generation:record.generation)
    }
    fileprivate func matches(_ record:AxisV2CredentialRecord) -> Bool {
        scope==record.scope && actorId==record.actorId && fingerprint==record.fingerprint && actorCreatedAt==record.actorCreatedAt && credentialIssuedAt==record.credentialIssuedAt && generation==record.generation
    }
}

// Exact existing local selection only: no old bearer is exposed to the
// renewal protocol. Expiry does not prove remote grant or authentication.
// No generation is invented for pre-renewal V2 records.
struct AxisV2RenewalSelection: Equatable, Sendable {
    let locator:AxisV2CredentialLocator
    let expiresAt:Int64
    let previousBearerDigest:String
    fileprivate init(locator:AxisV2CredentialLocator,record:AxisV2CredentialRecord) {
        self.locator=locator;self.expiresAt=record.expiresAt
        self.previousBearerDigest=axisEnrollmentSHA256(Data(record.bearer.utf8))
    }
}

// Trusted v2 authenticated GET /api/state result, after complete pinned native
// session validation. The current wire's device is {id,name,role}, not full
// issuance metadata. Caller must construct this only from its verified scope,
// exact bearer used for this GET and validated response (not receipt echo).
// This struct is NOT itself proof that a transport request occurred.
struct AxisV2VerifiedActorState: Sendable {
    let scope:AxisPinnedRemoteScope
    let actorId:String
    let name:String
    let serverTime:Int64
    fileprivate let bearerDigest:String
    init(verifiedScope:AxisPinnedRemoteScope,requestedBearer:String,device:[String:Any],serverTime:Int64) throws {
        guard v2Bearer(requestedBearer),Set(device.keys)==["id","name","role"],
              let actor=device["id"] as? String,v2Actor(actor),let name=device["name"] as? String,
              device["role"] as? String=="approver",(0...9_007_199_254_740_991).contains(serverTime) else{throw AxisV2CredentialFailure.actorDenied}
        do{try AxisEnrollmentTranscript.validateName(name)}catch{throw AxisV2CredentialFailure.actorDenied}
        self.scope=verifiedScope;self.actorId=actor;self.name=name;self.serverTime=serverTime
        self.bearerDigest=axisEnrollmentSHA256(Data(requestedBearer.utf8))
    }
}

// Binds the exact native enrollment proof, pinned 201 receipt and subsequently
// authenticated actor state to one candidate. Construction is data validation,
// not substitute for the trusted native caller's actual network/session gates.
struct AxisV2CredentialEvidence: Sendable {
    fileprivate let record:AxisV2CredentialRecord
    fileprivate let mode:AxisEnrollmentMode
    fileprivate let legacyBound:Bool
    fileprivate let verifiedServerTime:Int64
    init(receipt:AxisNativeEnrollmentReceipt,proof:AxisEnrollmentV2Proof,state:AxisV2VerifiedActorState,
         legacy:AxisLegacyEnrollmentAuthorization?=nil) throws {
        let invite=proof.invitation
        guard receipt.scope==invite.scope,state.scope==receipt.scope else{throw AxisV2CredentialFailure.scopeDenied}
        guard receipt.actorId==state.actorId,Data(receipt.name.utf8)==Data(state.name.utf8),Data(receipt.name.utf8)==Data(proof.name.utf8),
              state.bearerDigest==axisEnrollmentSHA256(Data(receipt.bearer.utf8)),
              (0...v2MaxIssued).contains(receipt.createdAt),(receipt.createdAt...v2MaxIssued).contains(receipt.credentialIssuedAt),
              receipt.credentialIssuedAt<=state.serverTime,state.serverTime<receipt.expiresAt,
              receipt.credentialIssuedAt<invite.expiresAt,invite.expiresAt-receipt.credentialIssuedAt<=AxisEnrollmentV2Invitation.ttl,
              invite.mode == .enroll ? receipt.createdAt==receipt.credentialIssuedAt : receipt.actorId==invite.target else{throw AxisV2CredentialFailure.actorDenied}
        let fingerprint:String
        do{try AxisEnrollmentTranscript.verify(invitation:invite,publicKey:proof.publicKey,name:proof.name,signature:proof.signature)
            fingerprint=try AxisEnrollmentTranscript.fingerprint(proof.publicKey)}catch{throw AxisV2CredentialFailure.proofDenied}
        if invite.mode == .bindLegacy {
            guard let legacy,legacy.matches(invite,now:receipt.credentialIssuedAt),legacy.createdAt==receipt.createdAt,legacy.bearer != receipt.bearer
            else{throw AxisV2CredentialFailure.priorDenied}
        }else if legacy != nil{throw AxisV2CredentialFailure.priorDenied}
        self.record=try AxisV2CredentialRecord(scope:receipt.scope,actorId:receipt.actorId,fingerprint:fingerprint,actorCreatedAt:receipt.createdAt,
                                               credentialIssuedAt:receipt.credentialIssuedAt,expiresAt:receipt.expiresAt,bearer:receipt.bearer)
        self.mode=invite.mode;self.legacyBound=legacy != nil;self.verifiedServerTime=state.serverTime
    }
}

// One immutable explicit user storage consent binds the exact verified record
// (including bearer) and prior selected slot, never a broad remember=true flag.
// Future native UI constructs only after the user chooses to remember this
// specific authorization/rotation; do not expose digest or bearer in UI/logs.
struct AxisV2CredentialStorageConsent: Sendable {
    fileprivate let recordDigest:String
    fileprivate let mode:AxisEnrollmentMode
    fileprivate let previous:AxisV2CredentialLocator?
    init(evidence:AxisV2CredentialEvidence,confirmed:Bool,previous:AxisV2CredentialLocator?=nil) throws {
        guard confirmed else{throw AxisV2CredentialFailure.consentDenied}
        self.recordDigest=axisEnrollmentSHA256(evidence.record.encode());self.mode=evidence.mode;self.previous=previous
    }
    fileprivate func matches(_ evidence:AxisV2CredentialEvidence)->Bool{mode==evidence.mode && recordDigest==axisEnrollmentSHA256(evidence.record.encode())}
}

// Separate explicit consent for the exact selected previous locator and
// actual attested generation. No broad remember flag or timestamp-only CAS.
struct AxisV2RenewalStorageConsent:Sendable {
    fileprivate let selection:AxisV2RenewalSelection
    fileprivate let recordDigest:String
    fileprivate let verifiedAt:Int64
    init(receipt:AxisRenewalVerifiedReceipt,confirmed:Bool)throws{
        guard confirmed else{throw AxisV2CredentialFailure.consentDenied}
        let record=try Self.record(receipt)
        selection=receipt.selection;recordDigest=axisEnrollmentSHA256(record.encode());verifiedAt=receipt.verifiedAt
    }
    fileprivate static func record(_ receipt:AxisRenewalVerifiedReceipt)throws->AxisV2CredentialRecord{
        let l=receipt.selection.locator
        return try AxisV2CredentialRecord(scope:l.scope,actorId:l.actorId,fingerprint:l.fingerprint,actorCreatedAt:l.actorCreatedAt,
             credentialIssuedAt:receipt.issuedAt,expiresAt:receipt.expiresAt,bearer:receipt.bearer,generation:receipt.generation)
    }
    fileprivate func matches(receipt:AxisRenewalVerifiedReceipt,record:AxisV2CredentialRecord)->Bool{
        selection==receipt.selection && verifiedAt==receipt.verifiedAt && recordDigest==axisEnrollmentSHA256(record.encode())
    }
}

final class AxisV2CredentialVault {
    static let service="org.axis.remote-bearer-generations.v2"
    static let capacity=8
    private static let marker=Data("axis/local-bearer-generation/v2".utf8)
    private let slots:AxisDeviceOnlySlotIO
    private let keyStore:any AxisInstallationKeyStorage
    private let clock:()->Int64
    private let lock=NSLock()
    private var lastTime:Int64 = -1
    private var clockFaulted=false
    convenience init(appPrivateAccessGroup:String,protectedDataAvailable:@escaping ()->Bool,keyStore:any AxisInstallationKeyStorage,clock:@escaping ()->Int64) throws {
        let slots=try AxisDeviceOnlySlotIO(service:Self.service,marker:Self.marker,maxBytes:AxisV2CredentialRecord.maxBytes,accessGroup:appPrivateAccessGroup){
            guard protectedDataAvailable() else{throw AxisSecureInstallationFailure.locked}
        }
        self.init(slots:slots,keyStore:keyStore,clock:clock)
    }
    convenience init(appPrivateAccessGroup:String,protectedDataAvailable:@escaping ()->Bool,keyStore:any AxisInstallationKeyStorage,clock:@escaping ()->Int64,items:any AxisInstallationItemAPI) throws {
        let slots=try AxisDeviceOnlySlotIO(service:Self.service,marker:Self.marker,maxBytes:AxisV2CredentialRecord.maxBytes,accessGroup:appPrivateAccessGroup,items:items){
            guard protectedDataAvailable() else{throw AxisSecureInstallationFailure.locked}
        }
        self.init(slots:slots,keyStore:keyStore,clock:clock)
    }
    private init(slots:AxisDeviceOnlySlotIO,keyStore:any AxisInstallationKeyStorage,clock:@escaping ()->Int64){self.slots=slots;self.keyStore=keyStore;self.clock=clock}
    private func now() throws -> Int64 {
        let t=clock();guard !clockFaulted,(0...9_007_199_254_740_991).contains(t),t>=lastTime else{clockFaulted=true;throw AxisV2CredentialFailure.expired}
        lastTime=t;return t
    }
    static func account(scope:AxisPinnedRemoteScope,actorId:String,slot:Int)->String {
        axisEnrollmentSHA256(Data("axis/v2-bearer-slot\n\(scope.runtimeId)\n\(scope.journalId)\n\(actorId)\n\(slot)".utf8))
    }
    private func fresh(_ evidence:AxisV2CredentialEvidence)throws {
        let t=try now();try evidence.record.live(at:t)
        // A verified receipt/actor snapshot is short-lived evidence, not a
        // permanent license to write a bearer after the host may have rotated.
        guard evidence.verifiedServerTime<=t,t-evidence.verifiedServerTime<=30_000 else{throw AxisV2CredentialFailure.expired}
    }
    private func verifyKey(_ record:AxisV2CredentialRecord) throws {
        let namespace=AxisInstallationJournal(scope:record.scope)
        let result:AxisInstallationKeyLookup
        do{result=try keyStore.read(namespace)}catch{throw AxisV2CredentialFailure.keyUnavailable}
        guard case .present(let stored)=result,stored.namespace==namespace,stored.signer.protection == .secureEnclaveThisDeviceOnly else{throw AxisV2CredentialFailure.keyUnavailable}
        let fingerprint:String
        do{fingerprint=try AxisEnrollmentTranscript.fingerprint(axisEnrollmentBase64URL(stored.signer.publicKeyX963()))}catch{throw AxisV2CredentialFailure.keyUnavailable}
        guard fingerprint==record.fingerprint else{throw AxisV2CredentialFailure.keyMismatch}
    }
    private struct Entry:Equatable {
        let index:Int
        let slot:AxisDeviceOnlySlotIO.Slot
        let record:AxisV2CredentialRecord
        func locator()throws->AxisV2CredentialLocator{try AxisV2CredentialLocator(record,slot:index)}
    }
    private func history(_ scope:AxisPinnedRemoteScope,_ actor:String)throws->[Entry] {
        var records=[Entry]()
        for index in 0..<Self.capacity {
            guard let slot=try slots.consistentSlot(Self.account(scope:scope,actorId:actor,slot:index)) else{continue}
            let record=try AxisV2CredentialRecord.decode(slot.data)
            guard record.scope.runtimeId==scope.runtimeId,record.scope.journalId==scope.journalId,record.actorId==actor else{throw AxisV2CredentialFailure.scopeDenied}
            records.append(Entry(index:index,slot:slot,record:record))
        }
        // Old records cannot be assigned a generation. Keep their existing
        // strict timestamp order, then order authenticated records by actual
        // generation. Mixed histories require nondecreasing issuance time;
        // equal timestamps are allowed only where a known generation orders
        // the new record, never between two legacy records.
        let old=records.filter{$0.record.generation==nil}.sorted{$0.record.credentialIssuedAt<$1.record.credentialIssuedAt}
        let known=records.filter{$0.record.generation != nil}.sorted{$0.record.generation!<$1.record.generation!}
        let sorted=old+known
        if let first=sorted.first {
            guard sorted.allSatisfy({$0.record.fingerprint==first.record.fingerprint && $0.record.actorCreatedAt==first.record.actorCreatedAt}),
                  Set(old.map{$0.record.credentialIssuedAt}).count==old.count,
                  Set(known.compactMap{$0.record.generation}).count==known.count,
                  Set(sorted.map{$0.record.bearer}).count==sorted.count,
                  zip(sorted,sorted.dropFirst()).allSatisfy({$0.record.credentialIssuedAt<=$1.record.credentialIssuedAt})
            else{throw AxisV2CredentialFailure.conflict}
        }
        return sorted
    }
    private func consistentHistory(_ scope:AxisPinnedRemoteScope,_ actor:String)throws->[Entry] {
        let a=try history(scope,actor),b=try history(scope,actor)
        guard a==b else{throw AxisV2CredentialFailure.conflict};return a
    }
    // Loading a local candidate never proves the remote actor is still live.
    // No selecting newest automatically or fallback to older/v1. The explicitly
    // chosen locator must match the latest locally retained actor generation;
    // caller then checks current v2 capability, pin, scope and actor state.
    func loadSelected(_ selected:AxisV2CredentialLocator)throws->AxisV2CredentialRecord {
        lock.lock();defer{lock.unlock()}
        let values=try consistentHistory(selected.scope,selected.actorId)
        guard let item=values.first(where:{$0.index==selected.slot}) else{throw AxisV2CredentialFailure.absent}
        guard selected.matches(item.record),values.last==item else{throw AxisV2CredentialFailure.staleSelection}
        try item.record.live(at:now());try verifyKey(item.record)
        guard try consistentHistory(selected.scope,selected.actorId)==values else{throw AxisV2CredentialFailure.conflict}
        try verifyKey(item.record);try item.record.live(at:now());return item.record
    }
    // Explicit foreground renewal may check the expired selected record
    // without treating it as live. Require a positively known empty slot,
    // exact latest selection and the same existing durable hardware key.
    // No writes, deletions, fallback, new key, or token export here.
    func checkRenewalSelection(_ selected:AxisV2CredentialLocator)throws->AxisV2RenewalSelection {
        lock.lock();defer{lock.unlock()}
        let values=try consistentHistory(selected.scope,selected.actorId)
        guard let item=values.first(where:{$0.index==selected.slot}) else{throw AxisV2CredentialFailure.absent}
        guard selected.matches(item.record),values.last==item else{throw AxisV2CredentialFailure.staleSelection}
        guard values.count<Self.capacity else{throw AxisV2CredentialFailure.capacity}
        guard item.record.credentialIssuedAt<=(try now()) else{throw AxisV2CredentialFailure.expired}
        try verifyKey(item.record)
        guard try consistentHistory(selected.scope,selected.actorId)==values else{throw AxisV2CredentialFailure.conflict}
        try verifyKey(item.record)
        return AxisV2RenewalSelection(locator:selected,record:item.record)
    }
    // Bounded add-only upgrades. The service's eight fixed unique account
    // slots cap storage even across concurrent processes. Keychain offers no
    // compare-and-swap on secret data; we do not pretend an all-slot scan is
    // transactional. Races/uncertain add/readback stop, never replace or retry.
    func save(_ evidence:AxisV2CredentialEvidence,consent:AxisV2CredentialStorageConsent)throws->AxisV2CredentialLocator {
        lock.lock();defer{lock.unlock()}
        guard consent.matches(evidence) else{throw AxisV2CredentialFailure.consentDenied}
        let record=evidence.record
        try fresh(evidence);try verifyKey(record)
        let before=try consistentHistory(record.scope,record.actorId)
        if let same=before.first(where:{$0.record==record}) {
            guard before.last==same else{throw AxisV2CredentialFailure.staleSelection}
            // Exact-record idempotency only; even a prior uncertain save may
            // be acknowledged by a fresh explicit consent without rewriting.
            guard try consistentHistory(record.scope,record.actorId)==before else{throw AxisV2CredentialFailure.conflict}
            try verifyKey(record);try fresh(evidence);return try same.locator()
        }
        if let previous=before.last {
            guard previous.record.generation==nil,evidence.mode == .rotate,let selected=consent.previous,selected.slot==previous.index,selected.matches(previous.record),
                  previous.record.fingerprint==record.fingerprint,previous.record.actorCreatedAt==record.actorCreatedAt,
                  previous.record.credentialIssuedAt<record.credentialIssuedAt,previous.record.bearer != record.bearer
            else{throw AxisV2CredentialFailure.priorDenied}
        }else{
            guard consent.previous==nil,evidence.mode != .bindLegacy || evidence.legacyBound else{throw AxisV2CredentialFailure.priorDenied}
        }
        guard let index=(0..<Self.capacity).first(where:{i in !before.contains(where:{$0.index==i})}) else{throw AxisV2CredentialFailure.capacity}
        guard try consistentHistory(record.scope,record.actorId)==before else{throw AxisV2CredentialFailure.conflict}
        try verifyKey(record);try fresh(evidence)
        let tag=Self.account(scope:record.scope,actorId:record.actorId,slot:index)
        let result=try slots.add(tag,data:record.encode())
        guard result != errSecDuplicateItem else{throw AxisV2CredentialFailure.conflict}
        guard result==errSecSuccess else{throw AxisV2CredentialFailure.addUnknown}
        do {
            let after=try consistentHistory(record.scope,record.actorId)
            guard let saved=after.last,saved.index==index,saved.record==record,saved.slot.data==record.encode(),
                  after.filter({$0.index != index})==before else{throw AxisV2CredentialFailure.readbackFailed}
            try verifyKey(record)
            guard try consistentHistory(record.scope,record.actorId)==after else{throw AxisV2CredentialFailure.readbackFailed}
            try fresh(evidence);return try saved.locator()
        }catch{throw AxisV2CredentialFailure.readbackFailed}
    }
    // Explicit add-only renewed generation after independent authenticated
    // status verification. Reopens via exact returned generation locator;
    // caller must persist/re-read that selection and freshly authenticate on
    // host before treating it as connected. No local selection writes here,
    // no cleanup, no automatic retry or generation inference.
    func saveRenewed(_ receipt:AxisRenewalVerifiedReceipt,consent:AxisV2RenewalStorageConsent)throws->AxisV2CredentialLocator {
        lock.lock();defer{lock.unlock()}
        let record=try AxisV2RenewalStorageConsent.record(receipt),selected=receipt.selection.locator
        guard consent.matches(receipt:receipt,record:record) else{throw AxisV2CredentialFailure.consentDenied}
        func fresh()throws{
            let t=try now();try record.live(at:t)
            guard receipt.issuedAt<=receipt.verifiedAt,receipt.verifiedAt<=t,t-receipt.verifiedAt<=30_000
            else{throw AxisV2CredentialFailure.expired}
        }
        try fresh();try verifyKey(record)
        let before=try consistentHistory(record.scope,record.actorId)
        guard let previous=before.last,selected.slot==previous.index,selected.matches(previous.record),
              receipt.selection.expiresAt==previous.record.expiresAt,
              receipt.selection.previousBearerDigest==axisEnrollmentSHA256(Data(previous.record.bearer.utf8)),
              previous.record.bearer != record.bearer,
              previous.record.credentialIssuedAt<=record.credentialIssuedAt,
              let generation=record.generation,generation>(previous.record.generation ?? 0)
        else{throw AxisV2CredentialFailure.staleSelection}
        guard let index=(0..<Self.capacity).first(where:{i in !before.contains(where:{$0.index==i})}) else{throw AxisV2CredentialFailure.capacity}
        guard try consistentHistory(record.scope,record.actorId)==before else{throw AxisV2CredentialFailure.conflict}
        try verifyKey(record);try fresh()
        // Consume immediately before first potentially dispatched add. The
        // same receipt cannot retry if Keychain returns uncertainty.
        guard receipt.takeSaveDispatch() else{throw AxisV2CredentialFailure.addUnknown}
        let tag=Self.account(scope:record.scope,actorId:record.actorId,slot:index)
        let result=try slots.add(tag,data:record.encode())
        guard result != errSecDuplicateItem else{throw AxisV2CredentialFailure.conflict}
        guard result==errSecSuccess else{throw AxisV2CredentialFailure.addUnknown}
        do{
            let after=try consistentHistory(record.scope,record.actorId)
            guard let saved=after.last,saved.index==index,saved.record==record,saved.slot.data==record.encode(),
                  after.filter({$0.index != index})==before else{throw AxisV2CredentialFailure.readbackFailed}
            try verifyKey(record)
            guard try consistentHistory(record.scope,record.actorId)==after else{throw AxisV2CredentialFailure.readbackFailed}
            try fresh();return try saved.locator()
        }catch{throw AxisV2CredentialFailure.readbackFailed}
    }

}
