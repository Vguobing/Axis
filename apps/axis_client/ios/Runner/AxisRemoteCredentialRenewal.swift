// Native, one-shot renewal protocol (ADR0011). Not registered in any Flutter
// channel; no production caller until explicit selection persistence and
// full recovery exist. This returns verified evidence only,
// never "connected" or "saved", and never touches real storage by itself.
import Foundation
import CryptoKit
import CoreFoundation
import Security

enum AxisRenewalFailure:String,Error,Equatable {
    case stateDenied, consentDenied, notForeground, preflightDenied, selectionDenied
    case clockDenied, proofDenied, challengeDenied, outcomeUnknown, receiptUnverified
}

private enum AxisRenewalWire {
    static let scopeKeys:Set<String> = ["endpoint","tlsFingerprint","runtimeId","journalId"]
    static let startKeys:Set<String> = scopeKeys.union(["v","actor","keyFingerprint","clientNonce","clientExpiresAt"])
    static let challengeKeys:Set<String> = scopeKeys.union(["v","actor","keyFingerprint","clientNonce","hostNonce","grantEpoch","currentGeneration","listenerEpoch","expiresAt"])
    static let max:Int64 = 9_007_199_254_740_991
    static let ttl:Int64 = 60_000
    static func integer(_ value:Any?)->Int64? {
        guard let v=value as? NSNumber, CFGetTypeID(v) != CFBooleanGetTypeID(),
              ["c","s","i","l","q","C","S","I","L","Q"].contains(String(cString:v.objCType)),
              (0...max).contains(v.int64Value) else{return nil}
        return v.int64Value
    }
    static func nonce(_ text:Any?)->String? {
        guard let text=text as? String,text.utf8.count==43,
              text.utf8.allSatisfy({(48...57).contains($0)||(65...90).contains($0)||(97...122).contains($0)||[45,95].contains($0)}),
              let raw=Data(base64Encoded:text.replacingOccurrences(of:"-",with:"+").replacingOccurrences(of:"_",with:"/")+"="),
              raw.count==32,axisEnrollmentBase64URL(raw)==text else{return nil}
        return text
    }
    static func scope(_ scope:AxisPinnedRemoteScope)->[String:Any]{
        ["endpoint":scope.endpoint,"tlsFingerprint":scope.tlsFingerprint,"runtimeId":scope.runtimeId,"journalId":scope.journalId]
    }
    static func matchingScope(_ map:[String:Any],_ scope:AxisPinnedRemoteScope)->Bool {
        map["endpoint"] as? String==scope.endpoint && map["tlsFingerprint"] as? String==scope.tlsFingerprint &&
        map["runtimeId"] as? String==scope.runtimeId && map["journalId"] as? String==scope.journalId
    }
    static func encode(_ map:[String:Any])throws->Data {try JSONSerialization.data(withJSONObject:map,options:[.sortedKeys])}
    static func randomNonce()throws->String{
        var bytes=[UInt8](repeating:0,count:32)
        let status=bytes.withUnsafeMutableBytes{SecRandomCopyBytes(kSecRandomDefault,32,$0.baseAddress!)}
        guard status==errSecSuccess else{throw AxisRenewalFailure.proofDenied}
        return axisEnrollmentBase64URL(Data(bytes))
    }
}

// Canonical transcript bytes; callers must validate the typed start/challenge
// before signing. Kept separate to test fixed cross-language golden vectors.
enum AxisRenewalTranscript {
    static func start(scope:AxisPinnedRemoteScope,actor:String,fingerprint:String,nonce:String,expiresAt:Int64)->Data {
        Data(["axis/remote-credential-renewal-start/v1",actor,fingerprint,scope.endpoint,scope.tlsFingerprint,
              scope.runtimeId,scope.journalId,nonce,String(expiresAt)].joined(separator:"\n").utf8)
    }
    static func finish(scope:AxisPinnedRemoteScope,actor:String,fingerprint:String,clientNonce:String,hostNonce:String,
                       grant:Int64,generation:Int64,listener:String,expiresAt:Int64)->Data {
        Data(["axis/remote-credential-renewal-finish/v1",actor,fingerprint,scope.endpoint,scope.tlsFingerprint,
              scope.runtimeId,scope.journalId,clientNonce,axisEnrollmentSHA256(Data(hostNonce.utf8)),String(grant),
              String(generation),listener,String(expiresAt)].joined(separator:"\n").utf8)
    }
}

struct AxisRenewalStart:Sendable {
    let selection:AxisV2RenewalSelection
    let clientNonce:String
    let clientExpiresAt:Int64
    private var locator:AxisV2CredentialLocator{selection.locator}
    init(selection:AxisV2RenewalSelection,clientNonce:String,clientExpiresAt:Int64,now:Int64)throws{
        guard AxisRenewalWire.nonce(clientNonce) != nil,
              (0...AxisRenewalWire.max-AxisRenewalWire.ttl).contains(now),
              clientExpiresAt>now,clientExpiresAt-now<=AxisRenewalWire.ttl else{throw AxisRenewalFailure.clockDenied}
        self.selection=selection;self.clientNonce=clientNonce;self.clientExpiresAt=clientExpiresAt
    }
    var map:[String:Any] {
        var m=AxisRenewalWire.scope(locator.scope)
        m["v"]=1;m["actor"]=locator.actorId;m["keyFingerprint"]=locator.fingerprint
        m["clientNonce"]=clientNonce;m["clientExpiresAt"]=clientExpiresAt
        return m
    }
    var transcript:Data {
        AxisRenewalTranscript.start(scope:locator.scope,actor:locator.actorId,fingerprint:locator.fingerprint,nonce:clientNonce,expiresAt:clientExpiresAt)
    }
}

struct AxisRenewalChallenge:Sendable {
    let start:AxisRenewalStart
    let hostNonce:String,listenerEpoch:String
    let grantEpoch:Int64,currentGeneration:Int64,expiresAt:Int64
    init(_ raw:Data,start:AxisRenewalStart,now:Int64)throws {
        let m=try AxisEnrollmentJSON.decode(raw),l=start.selection.locator
        guard Set(m.keys)==AxisRenewalWire.challengeKeys,AxisRenewalWire.integer(m["v"])==1,
              AxisRenewalWire.matchingScope(m,l.scope),m["actor"] as? String==l.actorId,
              m["keyFingerprint"] as? String==l.fingerprint,m["clientNonce"] as? String==start.clientNonce,
              let host=AxisRenewalWire.nonce(m["hostNonce"]),let listener=AxisRenewalWire.nonce(m["listenerEpoch"]),
              let grant=AxisRenewalWire.integer(m["grantEpoch"]),grant>0,
              let generation=AxisRenewalWire.integer(m["currentGeneration"]),generation>0,generation<AxisRenewalWire.max,
              generation>=(l.generation ?? 1),
              let expiry=AxisRenewalWire.integer(m["expiresAt"]),now>=0,now<start.clientExpiresAt,
              expiry>now,expiry-now<=AxisRenewalWire.ttl else{throw AxisRenewalFailure.challengeDenied}
        self.start=start;hostNonce=host;listenerEpoch=listener;grantEpoch=grant;currentGeneration=generation;expiresAt=expiry
    }
    var map:[String:Any] {
        var m=start.map;m.removeValue(forKey:"clientExpiresAt")
        m["hostNonce"]=hostNonce;m["listenerEpoch"]=listenerEpoch;m["grantEpoch"]=grantEpoch
        m["currentGeneration"]=currentGeneration;m["expiresAt"]=expiresAt
        return m
    }
    var transcript:Data {
        let l=start.selection.locator
        return AxisRenewalTranscript.finish(scope:l.scope,actor:l.actorId,fingerprint:l.fingerprint,clientNonce:start.clientNonce,
                  hostNonce:hostNonce,grant:grantEpoch,generation:currentGeneration,listener:listenerEpoch,expiresAt:expiresAt)
    }
}

fileprivate struct AxisRenewalReceiptCandidate:Sendable {
    let selection:AxisV2RenewalSelection
    let name:String
    let generation:Int64
    let issuedAt:Int64
    let expiresAt:Int64
    // Kept in native code only for the future generation-aware vault. Never
    // log or return to Dart. No storage or connected state is implied.
    let bearer:String
    fileprivate init(_ raw:Data,challenge:AxisRenewalChallenge,now:Int64)throws{
        let m=try AxisEnrollmentJSON.decode(raw),selection=challenge.start.selection,l=selection.locator
        guard Set(m.keys)==["v","device","token","credentialIssuedAt","generation"],AxisRenewalWire.integer(m["v"])==1,
              let device=m["device"] as? [String:Any],Set(device.keys)==["id","name","role","createdAt","expiresAt","revokedAt"],
              device["id"] as? String==l.actorId,device["role"] as? String=="approver",device["revokedAt"] is NSNull,
              let name=device["name"] as? String,AxisRenewalWire.integer(device["createdAt"])==l.actorCreatedAt,
              let generation=AxisRenewalWire.integer(m["generation"]),generation==challenge.currentGeneration+1,
              let issued=AxisRenewalWire.integer(m["credentialIssuedAt"]),issued>=l.credentialIssuedAt,issued<=now,
              issued<challenge.expiresAt,challenge.expiresAt-issued<=AxisRenewalWire.ttl,issued<=AxisRenewalWire.max-86_400_000,
              let expires=AxisRenewalWire.integer(device["expiresAt"]),expires==issued+86_400_000,expires>now,
              let bearer=AxisRenewalWire.nonce(m["token"]),
              axisEnrollmentSHA256(Data(bearer.utf8)) != selection.previousBearerDigest else{throw AxisRenewalFailure.receiptUnverified}
        try AxisEnrollmentTranscript.validateName(name)
        self.selection=selection;self.name=name;self.generation=generation;issuedAt=issued;expiresAt=expires;self.bearer=bearer
    }
    fileprivate func checkStatus(_ raw:Data,now:Int64)throws {
        let m=try AxisEnrollmentJSON.decode(raw)
        guard Set(m.keys)==["v","actor","credentialIssuedAt","expiresAt","generation"],
              AxisRenewalWire.integer(m["v"])==1,m["actor"] as? String==selection.locator.actorId,
              AxisRenewalWire.integer(m["credentialIssuedAt"])==issuedAt,
              AxisRenewalWire.integer(m["expiresAt"])==expiresAt,
              AxisRenewalWire.integer(m["generation"])==generation,issuedAt<=now,now<expiresAt else{throw AxisRenewalFailure.receiptUnverified}
    }
}

// Cannot be constructed by Flutter or from an unchecked host receipt. This
// type is issued only after the independent status GET and final scope/key
// checks below. Evidence is short-lived, not a standing connection.
struct AxisRenewalVerifiedReceipt:Sendable {
    // Copies of one verified receipt share a single save dispatch latch.
    // This prevents retrying an uncertain Keychain add even if no record
    // appears afterwards. A fresh host verification is required.
    private final class SaveLatch:@unchecked Sendable {
        private let lock=NSLock()
        private var consumed=false
        func take()->Bool{lock.lock();defer{lock.unlock()};guard !consumed else{return false};consumed=true;return true}
    }
    private let saveLatch=SaveLatch()
    func takeSaveDispatch()->Bool{saveLatch.take()}
    let selection:AxisV2RenewalSelection
    let name:String
    let generation:Int64
    let issuedAt:Int64
    let expiresAt:Int64
    let bearer:String
    let verifiedAt:Int64
    fileprivate init(candidate:AxisRenewalReceiptCandidate,verifiedAt:Int64) {
        selection=candidate.selection;name=candidate.name;generation=candidate.generation;issuedAt=candidate.issuedAt
        expiresAt=candidate.expiresAt;bearer=candidate.bearer;self.verifiedAt=verifiedAt
    }
}

@MainActor final class AxisRemoteCredentialRenewal {
    private enum Phase {case idle,running,terminal}
    private var phase=Phase.idle
    private let locator:AxisV2CredentialLocator
    private let vault:AxisV2CredentialVault
    private let keyStore:any AxisInstallationKeyStorage
    private let transport:any AxisNativeEnrollmentRequesting
    private let foreground:()->Bool,clock:()->Int64,uptime:()->TimeInterval
    private let nonce:()throws->String
    private var lastTime:Int64 = -1
    private var lastUptime:TimeInterval = -1

    // This is deliberately not reachable through the current application.
    // Only a trusted native caller may construct the exact selected locator.
    convenience init(locator:AxisV2CredentialLocator,vault:AxisV2CredentialVault,keyStore:any AxisInstallationKeyStorage,foreground:@escaping ()->Bool){
        self.init(locator:locator,vault:vault,keyStore:keyStore,
                  transport:AxisPinnedRemoteTransport(scope:locator.scope,lane:.credentialRenewalV1),foreground:foreground,
                  clock:{Int64(Date().timeIntervalSince1970*1000)},uptime:{ProcessInfo.processInfo.systemUptime},nonce:AxisRenewalWire.randomNonce)
    }
    init(locator:AxisV2CredentialLocator,vault:AxisV2CredentialVault,keyStore:any AxisInstallationKeyStorage,
         transport:any AxisNativeEnrollmentRequesting,foreground:@escaping ()->Bool,clock:@escaping ()->Int64,
         uptime:@escaping ()->TimeInterval,nonce:@escaping ()throws->String){
        self.locator=locator;self.vault=vault;self.keyStore=keyStore;self.transport=transport
        self.foreground=foreground;self.clock=clock;self.uptime=uptime;self.nonce=nonce
    }
    func close(){phase = .terminal;transport.close()}
    private func now()throws->Int64 {
        guard phase == .running,!Task.isCancelled,foreground() else{throw AxisRenewalFailure.notForeground}
        let t=clock()
        guard (0...AxisRenewalWire.max-AxisRenewalWire.ttl).contains(t),t>=lastTime else{throw AxisRenewalFailure.clockDenied}
        lastTime=t;return t
    }
    private func monotonic()throws->TimeInterval{
        let t=uptime()
        guard t.isFinite,t>=0,t>=lastUptime else{throw AxisRenewalFailure.clockDenied}
        lastUptime=t;return t
    }
    private func remain(_ deadline:TimeInterval)throws->TimeInterval{
        _=try now();let t=deadline-(try monotonic())
        guard t>0,t<=30 else{throw AxisRenewalFailure.clockDenied}
        return t
    }
    private func request(_ method:String,_ path:String,body:Data?=nil,bearer:String?=nil,deadline:TimeInterval)async throws->AxisPinnedRemoteResponse{
        let r=try await transport.request(method:method,path:path,body:body,bearer:bearer,timeout:remain(deadline))
        _=try remain(deadline)
        return r
    }
    private func preflight(_ deadline:TimeInterval)async throws{
        let h=try await request("GET","/api/health",deadline:deadline),hm=try AxisEnrollmentJSON.decode(h.body)
        guard h.status==200,Set(hm.keys)==["ok","transport","capabilities"],
              let ok=hm["ok"] as? NSNumber,CFGetTypeID(ok)==CFBooleanGetTypeID(),ok.boolValue,
              hm["transport"] as? String=="synthetic-remote-tls-v2",
              hm["capabilities"] as? [String]==["history-v1","enrollment-v2","credential-renewal-v1"] else{throw AxisRenewalFailure.preflightDenied}
        let i=try await request("GET","/api/remote/identity",deadline:deadline),im=try AxisEnrollmentJSON.decode(i.body)
        guard i.status==200,Set(im.keys)==["runtimeId","journalId","tlsFingerprint"],
              im["runtimeId"] as? String==locator.scope.runtimeId,im["journalId"] as? String==locator.scope.journalId,
              im["tlsFingerprint"] as? String==locator.scope.tlsFingerprint else{throw AxisRenewalFailure.preflightDenied}
    }
    private func selected()throws->AxisV2RenewalSelection{
        _=try now()
        do{return try vault.checkRenewalSelection(locator)}catch{throw AxisRenewalFailure.selectionDenied}
    }
    private func readKey()throws->(any AxisInstallationSigningKey,Data){
        _=try now()
        let namespace=AxisInstallationJournal(scope:locator.scope)
        guard case .present(let item)=try keyStore.read(namespace),item.namespace==namespace,
              item.signer.protection == .secureEnclaveThisDeviceOnly else{throw AxisRenewalFailure.proofDenied}
        let raw=try item.signer.publicKeyX963()
        guard try AxisEnrollmentTranscript.fingerprint(axisEnrollmentBase64URL(raw))==locator.fingerprint else{throw AxisRenewalFailure.proofDenied}
        return(item.signer,raw)
    }
    private func sign(_ transcript:Data)throws->String{
        do{
            let (key,raw)=try readKey()
            let bytes=try key.signSHA256P1363(transcript)
            let publicKey=try P256.Signing.PublicKey(x963Representation:raw)
            let signature=try P256.Signing.ECDSASignature(rawRepresentation:bytes)
            guard bytes.count==64,publicKey.isValidSignature(signature,for:transcript),
                  try key.publicKeyX963()==raw,try readKey().1==raw else{throw AxisRenewalFailure.proofDenied}
            _=try now()
            return axisEnrollmentBase64URL(bytes)
        }catch{throw AxisRenewalFailure.proofDenied}
    }
    // Caller must consciously authorize this exact locator in foreground.
    // No retry or automatic replacement at any failure; challenge/finish
    // sends are each attempted once. Once finish is attempted, failures
    // remain unknown; successful receipt plus independent GET is mandatory.
    func renew(confirmed:Bool,timeout:TimeInterval=20)async throws->AxisRenewalVerifiedReceipt{
        guard phase == .idle else{throw AxisRenewalFailure.stateDenied}
        phase = .running
        defer{close()}
        guard confirmed else{throw AxisRenewalFailure.consentDenied}
        guard timeout.isFinite,timeout>0,timeout<=30 else{throw AxisRenewalFailure.clockDenied}
        let deadline=try monotonic()+timeout
        _=try remain(deadline)
        // No access to key/vault until the pinned capability/identity exists.
        do{try await preflight(deadline)}catch{throw AxisRenewalFailure.preflightDenied}
        let selection=try selected(),at=try now()
        let start=try AxisRenewalStart(selection:selection,clientNonce:nonce(),clientExpiresAt:at+AxisRenewalWire.ttl,now:at)
        var startMap=start.map;startMap["signature"]=try sign(start.transcript)
        guard try now()<start.clientExpiresAt else{throw AxisRenewalFailure.clockDenied}
        let challenge:AxisRenewalChallenge
        do{
            let response=try await request("POST","/api/remote/renewal/challenge-v1",body:AxisRenewalWire.encode(startMap),deadline:deadline)
            guard response.status==200 else{throw AxisRenewalFailure.challengeDenied}
            challenge=try AxisRenewalChallenge(response.body,start:start,now:now())
        }catch{throw AxisRenewalFailure.challengeDenied}
        guard try selected()==selection else{throw AxisRenewalFailure.selectionDenied}
        var finishMap=challenge.map;finishMap["signature"]=try sign(challenge.transcript)
        guard try selected()==selection,try now()<challenge.expiresAt else{throw AxisRenewalFailure.selectionDenied}
        let response:AxisPinnedRemoteResponse
        do{
            response=try await request("POST","/api/remote/renewal/complete-v1",body:AxisRenewalWire.encode(finishMap),deadline:deadline)
            guard response.status==201 else{throw AxisRenewalFailure.outcomeUnknown}
        }catch{throw AxisRenewalFailure.outcomeUnknown}
        do{
            let receipt=try AxisRenewalReceiptCandidate(response.body,challenge:challenge,now:now())
            let verified=try await request("GET","/api/remote/credential-v1",bearer:receipt.bearer,deadline:deadline)
            guard verified.status==200 else{throw AxisRenewalFailure.receiptUnverified}
            let verifiedAt=try now()
            try receipt.checkStatus(verified.body,now:verifiedAt)
            try await preflight(deadline)
            guard try selected()==selection else{throw AxisRenewalFailure.receiptUnverified}
            _=try readKey()
            guard try now()<receipt.expiresAt else{throw AxisRenewalFailure.receiptUnverified}
            return AxisRenewalVerifiedReceipt(candidate:receipt,verifiedAt:verifiedAt)
        }catch{throw AxisRenewalFailure.receiptUnverified}
    }
}
