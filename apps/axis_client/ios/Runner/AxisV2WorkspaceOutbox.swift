// Internal V2 workspace-message local durability contract. NOT registered
// with Runner, Flutter, the V1 outbox, or any write transport. The caller
// must eventually provide independently verified pinned V2 status/response
// and an explicit foreground send; no bearer or body is persisted.
import Foundation
import CoreFoundation
import CryptoKit
import Security
import Darwin

enum AxisV2WorkspaceOutboxFailure:String,Error,Equatable {
    case invalid, denied, expired, consentDenied, pending, conflict, full, busy, storageUnknown, used, unverified
}

private enum AxisV2WorkspaceValues {
    static let max:Int64=9_007_199_254_740_991
    static let ttl:Int64=86_400_000
    static func hex(_ s:String,_ n:Int)->Bool{
        s.utf8.count==n && s.utf8.allSatisfy{(48...57).contains($0)||(97...102).contains($0)}
    }
    static func id(_ s:String)->Bool{
        (1...128).contains(s.utf8.count) && s.utf8.allSatisfy{(48...57).contains($0)||(65...90).contains($0)||(97...122).contains($0)||$0==45}
    }
    static func uuid(_ s:String)->Bool{
        guard let u=UUID(uuidString:s),u.uuidString.lowercased()==s else{return false}
        let chars=Array(s.utf8)
        return chars.count==36 && chars[14]==52 && [56,57,97,98].contains(chars[19])
    }
    static func actor(_ s:String)->Bool{s.hasPrefix("remote-") && uuid(String(s.dropFirst(7)))}
    static func integer(_ value:Any?)->Int64?{
        guard let n=value as? NSNumber,CFGetTypeID(n) != CFBooleanGetTypeID(),
              ["c","s","i","l","q","C","S","I","L","Q"].contains(String(cString:n.objCType)),
              (0...max).contains(n.int64Value) else{return nil};return n.int64Value
    }
    static func secureKey()throws->String{
        var bytes=[UInt8](repeating:0,count:24)
        guard bytes.withUnsafeMutableBytes({SecRandomCopyBytes(kSecRandomDefault,24,$0.baseAddress!)})==errSecSuccess
        else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
        return bytes.map{String(format:"%02x",$0)}.joined()
    }
    static func decode(_ data:Data)throws->[String:Any]{
        do{return try AxisEnrollmentJSON.decode(data)}catch{throw AxisV2WorkspaceOutboxFailure.invalid}
    }
}

/// Exact Node String.trim / JSON.stringify(string) for valid Unicode, not
/// Foundation's CharacterSet.whitespacesAndNewlines or JSON slash escaping.
/// Length and forbidden controls apply to ORIGINAL UTF16 units before trim.
struct AxisV2WorkspaceBody {
    let digest:String
    fileprivate let normalizedJSON:Data
    private static func jsWhitespace(_ u:Unicode.Scalar)->Bool{
        switch u.value{
        case 9...13,32,0x00a0,0x1680,0x2000...0x200a,0x2028,0x2029,0x202f,0x205f,0x3000,0xfeff:return true
        default:return false
        }
    }
    init(utf8:Data)throws{
        // Strict input byte validation, including malformed Unicode and
        // ill-formed surrogate encoded as UTF8 (never silently repair).
        guard utf8.count<=8_000 else{throw AxisV2WorkspaceOutboxFailure.invalid}
        // String(data:encoding:) strips a BOM. Swift's UTF8 decoder preserves
        // it; strict roundtrip rejects any repaired invalid byte sequence.
        let s=String(decoding:utf8,as:UTF8.self)
        guard Data(s.utf8)==utf8 else{throw AxisV2WorkspaceOutboxFailure.invalid}
        try self.init(s)
    }
    init(_ s:String)throws{
        guard s.utf16.count<=2000,s.unicodeScalars.allSatisfy({u in
            switch u.value{case 0...8,11,12,14...31,127:return false;default:return true}
        }) else{throw AxisV2WorkspaceOutboxFailure.invalid}
        let chars=Array(s.unicodeScalars)
        var start=0,end=chars.count
        while start<end,Self.jsWhitespace(chars[start]){start+=1}
        while end>start,Self.jsWhitespace(chars[end-1]){end-=1}
        guard start<end else{throw AxisV2WorkspaceOutboxFailure.invalid}
        // No canonical Unicode normalization. JSON.stringify does not escape
        // slash, U+2028/U+2029, or valid non-BMP Unicode.
        var bytes=Data([34])
        for u in chars[start..<end]{
            switch u.value{
            case 34:bytes.append(contentsOf:[92,34])
            case 92:bytes.append(contentsOf:[92,92])
            case 9:bytes.append(contentsOf:[92,116])
            case 10:bytes.append(contentsOf:[92,110])
            case 13:bytes.append(contentsOf:[92,114])
            default:bytes.append(contentsOf:String(u).utf8)
            }
        }
        bytes.append(34)
        normalizedJSON=bytes;digest=axisEnrollmentSHA256(bytes)
    }
}

// The status itself contains no scope/key; trusted native caller must
// supply the actual pinned scope and selected durable installation record.
// This parser is data validation, not a proof of network/Keychain access.
struct AxisV2WorkspaceGrant:Equatable,Sendable {
    let scope:AxisPinnedRemoteScope,actor:String,keyFingerprint:String,grantId:String,projectId:String,sessionId:String
    let generation:Int64,expiresAt:Int64,credentialIssuedAt:Int64,credentialExpiresAt:Int64,observedAt:Int64
    init(pinnedResponse:AxisPinnedRemoteResponse,verifiedScope:AxisPinnedRemoteScope,selected:AxisV2CredentialLocator,now:Int64)throws{
        let m=try AxisV2WorkspaceValues.decode(pinnedResponse.body)
        let int=AxisV2WorkspaceValues.integer
        guard pinnedResponse.status==200,Set(m.keys)==["v","grantId","actor","projectId","sessionId","generation","expiresAt","credentialIssuedAt","credentialExpiresAt"],
              int(m["v"])==2,let grant=m["grantId"] as? String,AxisV2WorkspaceValues.hex(grant,48),
              let actor=m["actor"] as? String,AxisV2WorkspaceValues.actor(actor),actor==selected.actorId,
              selected.scope==verifiedScope,AxisV2WorkspaceValues.hex(selected.fingerprint,64),
              let project=m["projectId"] as? String,AxisV2WorkspaceValues.id(project),
              let session=m["sessionId"] as? String,AxisV2WorkspaceValues.id(session),
              // The selected durable locator must already bind this generation.
              // Observing a host number cannot upgrade an unknown legacy locator.
              let gen=int(m["generation"]),gen>0,let selectedGen=selected.generation,selectedGen==gen,
              let issued=int(m["credentialIssuedAt"]),issued==selected.credentialIssuedAt,
              issued<=AxisV2WorkspaceValues.max-AxisV2WorkspaceValues.ttl,
              let credentialExpiry=int(m["credentialExpiresAt"]),credentialExpiry==issued+AxisV2WorkspaceValues.ttl,
              let expiry=int(m["expiresAt"]),issued<=now,now<expiry,expiry<=credentialExpiry
        else{throw AxisV2WorkspaceOutboxFailure.unverified}
        scope=verifiedScope;self.actor=actor;keyFingerprint=selected.fingerprint;grantId=grant;projectId=project;sessionId=session
        generation=gen;expiresAt=expiry;credentialIssuedAt=issued;credentialExpiresAt=credentialExpiry;observedAt=now
    }
    func live(at now:Int64)->Bool{observedAt<=now && now-observedAt<=30_000 && now<expiresAt}
    fileprivate func sameLineage(_ origin:AxisV2WorkspaceOrigin)->Bool{
        scope==origin.scope && actor==origin.actor && keyFingerprint==origin.keyFingerprint &&
        projectId==origin.projectId && sessionId==origin.sessionId
    }
    fileprivate func canLookup(_ origin:AxisV2WorkspaceOrigin,at now:Int64)->Bool{
        live(at:now) && now>=origin.createdAt && sameLineage(origin) && generation>=origin.originGeneration &&
        credentialIssuedAt>=origin.credentialIssuedAt &&
        (generation != origin.originGeneration || credentialIssuedAt==origin.credentialIssuedAt)
    }
    fileprivate func canDispatch(_ origin:AxisV2WorkspaceOrigin,at now:Int64)->Bool{
        canLookup(origin,at:now) && originGrantMatches(origin)
    }
    private func originGrantMatches(_ origin:AxisV2WorkspaceOrigin)->Bool{
        grantId==origin.originGrantId && generation==origin.originGeneration && credentialIssuedAt==origin.credentialIssuedAt &&
        credentialExpiresAt==origin.credentialExpiresAt && expiresAt==origin.originGrantExpiresAt
    }
}

struct AxisV2WorkspaceOrigin:Equatable,Sendable {
    let scope:AxisPinnedRemoteScope,actor:String,keyFingerprint:String,originGrantId:String,projectId:String,sessionId:String
    let originGeneration:Int64,credentialIssuedAt:Int64,credentialExpiresAt:Int64,originGrantExpiresAt:Int64,createdAt:Int64
    let requestId:String,digest:String
    fileprivate init(grant:AxisV2WorkspaceGrant,requestId:String,digest:String,now:Int64)throws{
        guard grant.live(at:now) else{throw AxisV2WorkspaceOutboxFailure.expired}
        try self.init(scope:grant.scope,actor:grant.actor,keyFingerprint:grant.keyFingerprint,originGrantId:grant.grantId,projectId:grant.projectId,
                     sessionId:grant.sessionId,originGeneration:grant.generation,credentialIssuedAt:grant.credentialIssuedAt,
                     credentialExpiresAt:grant.credentialExpiresAt,originGrantExpiresAt:grant.expiresAt,createdAt:now,requestId:requestId,digest:digest)
    }
    private init(scope:AxisPinnedRemoteScope,actor:String,keyFingerprint:String,originGrantId:String,projectId:String,sessionId:String,
                 originGeneration:Int64,credentialIssuedAt:Int64,credentialExpiresAt:Int64,originGrantExpiresAt:Int64,createdAt:Int64,
                 requestId:String,digest:String)throws{
        // Production persistent storage refuses test loopback scope.
        _=try AxisPinnedRemoteScope(endpoint:scope.endpoint,tlsFingerprint:scope.tlsFingerprint,runtimeId:scope.runtimeId,journalId:scope.journalId)
        guard AxisV2WorkspaceValues.actor(actor),AxisV2WorkspaceValues.hex(keyFingerprint,64),AxisV2WorkspaceValues.hex(originGrantId,48),
              AxisV2WorkspaceValues.id(projectId),AxisV2WorkspaceValues.id(sessionId),(1...AxisV2WorkspaceValues.max).contains(originGeneration),
              (0...AxisV2WorkspaceValues.max-AxisV2WorkspaceValues.ttl).contains(credentialIssuedAt),
              credentialExpiresAt==credentialIssuedAt+AxisV2WorkspaceValues.ttl,credentialIssuedAt<=createdAt,createdAt<originGrantExpiresAt,
              originGrantExpiresAt<=credentialExpiresAt,AxisV2WorkspaceValues.hex(requestId,48),AxisV2WorkspaceValues.hex(digest,64)
        else{throw AxisV2WorkspaceOutboxFailure.invalid}
        self.scope=scope;self.actor=actor;self.keyFingerprint=keyFingerprint;self.originGrantId=originGrantId;self.projectId=projectId;self.sessionId=sessionId
        self.originGeneration=originGeneration;self.credentialIssuedAt=credentialIssuedAt;self.credentialExpiresAt=credentialExpiresAt
        self.originGrantExpiresAt=originGrantExpiresAt;self.createdAt=createdAt;self.requestId=requestId;self.digest=digest
    }
    fileprivate var fields:[String]{
        [scope.endpoint,scope.tlsFingerprint,scope.runtimeId,scope.journalId,actor,keyFingerprint,originGrantId,projectId,sessionId,
         String(originGeneration),String(credentialIssuedAt),String(credentialExpiresAt),String(originGrantExpiresAt),String(createdAt),requestId,digest]
    }
    fileprivate static func decode(_ fields:[String])throws->Self{
        guard fields.count==16 else{throw AxisV2WorkspaceOutboxFailure.invalid}
        func number(_ i:Int)throws->Int64{
            guard let n=Int64(fields[i]),String(n)==fields[i] else{throw AxisV2WorkspaceOutboxFailure.invalid};return n
        }
        let s=try AxisPinnedRemoteScope(endpoint:fields[0],tlsFingerprint:fields[1],runtimeId:fields[2],journalId:fields[3])
        return try Self(scope:s,actor:fields[4],keyFingerprint:fields[5],originGrantId:fields[6],projectId:fields[7],sessionId:fields[8],
             originGeneration:number(9),credentialIssuedAt:number(10),credentialExpiresAt:number(11),originGrantExpiresAt:number(12),
             createdAt:number(13),requestId:fields[14],digest:fields[15])
    }
}

struct AxisV2WorkspaceReceipt:Equatable,Sendable {
    let origin:AxisV2WorkspaceOrigin
    let messageId:String,replyId:String
    fileprivate init(origin:AxisV2WorkspaceOrigin,messageId:String,replyId:String)throws{
        guard AxisV2WorkspaceValues.uuid(messageId),AxisV2WorkspaceValues.uuid(replyId),messageId != replyId
        else{throw AxisV2WorkspaceOutboxFailure.unverified}
        self.origin=origin;self.messageId=messageId;self.replyId=replyId
    }
}
enum AxisV2WorkspaceLookupOutcome:Equatable,Sendable {
    case committed(AxisV2WorkspaceReceipt),unknown,notRecorded,conflict
}
private struct AxisV2WorkspaceRecord:Equatable {
    static let maxBytes=1024
    enum Phase:String{case reserved,burned,committed}
    let origin:AxisV2WorkspaceOrigin,phase:Phase,receipt:AxisV2WorkspaceReceipt?
    func encode()->Data{
        var parts=["axis/workspace-message-outbox/v2",phase.rawValue]+origin.fields
        if let receipt{parts += [receipt.messageId,receipt.replyId]}
        return Data(parts.joined(separator:"\n").utf8)
    }
    static func decode(_ bytes:Data)throws->Self{
        guard (1...maxBytes).contains(bytes.count),bytes.allSatisfy({$0==10 || (32...126).contains($0)}),
              let text=String(data:bytes,encoding:.utf8) else{throw AxisV2WorkspaceOutboxFailure.invalid}
        let f=text.components(separatedBy:"\n")
        guard (f.count==18 || f.count==20),f[0]=="axis/workspace-message-outbox/v2",let phase=Phase(rawValue:f[1]),
              phase == .committed ? f.count==20 : f.count==18 else{throw AxisV2WorkspaceOutboxFailure.invalid}
        let origin=try AxisV2WorkspaceOrigin.decode(Array(f[2..<18]))
        let receipt=phase == .committed ? try AxisV2WorkspaceReceipt(origin:origin,messageId:f[18],replyId:f[19]):nil
        let record=Self(origin:origin,phase:phase,receipt:receipt)
        guard record.encode()==bytes else{throw AxisV2WorkspaceOutboxFailure.invalid};return record
    }
    var fileName:String{origin.requestId+".v2"}
}

// A request description, NOT a transport. No bearer supplied or exported.
struct AxisV2WorkspaceWireRequest {
    let method:String,path:String,journalId:String,body:Data
}

// Only reserve() issues this permit. One attempt, volatile canonical text,
// no reconstruction on reopen. Even a failed take consumes it.
final class AxisV2WorkspaceSendPermit {
    let origin:AxisV2WorkspaceOrigin
    private var message:AxisV2WorkspaceBody?
    private let store:AxisV2WorkspaceOutboxStore,grant:AxisV2WorkspaceGrant
    private let lock=NSLock()
    fileprivate init(origin:AxisV2WorkspaceOrigin,body:AxisV2WorkspaceBody,store:AxisV2WorkspaceOutboxStore,grant:AxisV2WorkspaceGrant){
        self.origin=origin;message=body;self.store=store;self.grant=grant
    }
    func take(current:AxisV2WorkspaceGrant)throws->AxisV2WorkspaceWireRequest{
        lock.lock();defer{lock.unlock()}
        guard let message else{throw AxisV2WorkspaceOutboxFailure.used}
        self.message=nil
        guard current==grant,current.canDispatch(origin,at:store.now()),message.digest==origin.digest else{throw AxisV2WorkspaceOutboxFailure.denied}
        try store.burnForDispatch(origin)
        guard current.canDispatch(origin,at:store.now()) else{throw AxisV2WorkspaceOutboxFailure.expired}
        let fields:[String:Any]=["v":2,"grantId":origin.originGrantId,"projectId":origin.projectId,"sessionId":origin.sessionId,
            "expectedGeneration":origin.originGeneration,"requestId":origin.requestId,"digest":origin.digest]
        // The host stores JS-trimmed text. Use the exact already-digested
        // canonical JSON string as the wire body, not Foundation's string
        // encoding (which may drop leading BOMs or rewrite JSON escapes).
        var json=try JSONSerialization.data(withJSONObject:fields,options:[.sortedKeys,.withoutEscapingSlashes])
        guard json.last==125 else{throw AxisV2WorkspaceOutboxFailure.invalid}
        json.removeLast();json.append(contentsOf:",\"body\":".utf8);json.append(message.normalizedJSON);json.append(125)
        return AxisV2WorkspaceWireRequest(method:"POST",path:"/api/remote/workspace-message-v2",journalId:origin.scope.journalId,body:json)
    }
    func cancel(){lock.lock();message=nil;lock.unlock()} // Pending fence remains unknown.
}

// Explicit one-shot read-only lookup attempt. A fresh explicitly approved
// observation may be created later; it never returns a send capability.
final class AxisV2WorkspaceLookupAttempt {
    let origin:AxisV2WorkspaceOrigin
    private let grant:AxisV2WorkspaceGrant,store:AxisV2WorkspaceOutboxStore
    private enum State{case prepared,sent,terminal}
    private var state=State.prepared
    private let lock=NSLock()
    fileprivate init(origin:AxisV2WorkspaceOrigin,grant:AxisV2WorkspaceGrant,store:AxisV2WorkspaceOutboxStore){
        self.origin=origin;self.grant=grant;self.store=store
    }
    func take(current:AxisV2WorkspaceGrant)throws->AxisV2WorkspaceWireRequest{
        lock.lock();defer{lock.unlock()}
        guard state == .prepared else{throw AxisV2WorkspaceOutboxFailure.used}
        state = .terminal
        guard current==grant,current.canLookup(origin,at:store.now()) else{throw AxisV2WorkspaceOutboxFailure.denied}
        try store.requirePending(origin)
        let fields:[String:Any]=["v":2,"grantId":current.grantId,"projectId":origin.projectId,"sessionId":origin.sessionId,
            "expectedGeneration":current.generation,"originGrantId":origin.originGrantId,"originGeneration":origin.originGeneration,
            "requestId":origin.requestId,"digest":origin.digest]
        let request=AxisV2WorkspaceWireRequest(method:"POST",path:"/api/remote/workspace-message-lookup-v2",journalId:origin.scope.journalId,
            body:try JSONSerialization.data(withJSONObject:fields,options:[.sortedKeys,.withoutEscapingSlashes]))
        state = .sent;return request
    }
    // Trust boundary: only the future native pinned transport may provide a
    // response for this exact taken lookup. No Flutter/raw receipt channel.
    // Direct send acknowledgement does not release the fence.
    func accept(current:AxisV2WorkspaceGrant,verifiedScope:AxisPinnedRemoteScope,response:AxisPinnedRemoteResponse)throws->AxisV2WorkspaceLookupOutcome{
        lock.lock();defer{lock.unlock()}
        guard state == .sent else{throw AxisV2WorkspaceOutboxFailure.used};state = .terminal
        guard current==grant,current.canLookup(origin,at:store.now()),verifiedScope==origin.scope,response.status==200
        else{throw AxisV2WorkspaceOutboxFailure.unverified}
        let m=try AxisV2WorkspaceValues.decode(response.body)
        if Set(m.keys)==["state"],let status=m["state"] as? String{
            try store.requirePending(origin)
            switch status{
            case "unknown":return .unknown
            case "not_recorded":return .notRecorded
            case "conflict":return .conflict
            default:throw AxisV2WorkspaceOutboxFailure.unverified
            }
        }
        guard Set(m.keys)==["state","result"],m["state"] as? String=="committed",
              let r=m["result"] as? [String:Any],Set(r.keys)==["sessionId","messageId","replyId","originGeneration","originGrantId","requestId","digest"],
              r["sessionId"] as? String==origin.sessionId,
              AxisV2WorkspaceValues.integer(r["originGeneration"])==origin.originGeneration,
              r["originGrantId"] as? String==origin.originGrantId,r["requestId"] as? String==origin.requestId,r["digest"] as? String==origin.digest,
              let message=r["messageId"] as? String,let reply=r["replyId"] as? String
        else{throw AxisV2WorkspaceOutboxFailure.unverified}
        let receipt=try AxisV2WorkspaceReceipt(origin:origin,messageId:message,replyId:reply)
        try store.commit(receipt)
        return .committed(receipt)
    }
    func cancel(){lock.lock();state = .terminal;lock.unlock()}
}

// Separate app-private metadata domain. Immutable per-key records; an exact
// committed tombstone replaces only its own pending record. One globally
// pending intent across this app, bounded retained keys, no prune/remove,
// replay, text storage, token storage or migration from V1.
final class AxisV2WorkspaceOutboxStore {
    static let capacity=1000
    private static let markerName="axis-v2.format",stageName="axis-v2.pending",marker=Data("axis/workspace-message-outbox/v2".utf8)
    private let directory:URL,available:()->Bool,clock:()->Int64
    private let protect:(URL)throws->Void,verify:(URL)throws->Void,keyFactory:()throws->String
    private let faultHook:((String)->Void)?
    convenience init(available:@escaping ()->Bool,clock:@escaping ()->Int64={Int64(Date().timeIntervalSince1970*1000)}){
        let parent=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
        self.init(directory:parent.appendingPathComponent("Axis-Remote-Workspace-Outbox-v2",isDirectory:true),available:available,clock:clock,
                  protect:Self.applyProtection,verify:Self.checkProtection,keyFactory:AxisV2WorkspaceValues.secureKey,faultHook:nil)
    }
#if AXIS_V2_WORKSPACE_OUTBOX_TEST
    convenience init(testDirectory:URL,available:@escaping ()->Bool={true},clock:@escaping ()->Int64,
                     protect:@escaping (URL)throws->Void={_ in},verify:@escaping (URL)throws->Void={_ in},
                     keyFactory:@escaping ()throws->String, faultHook:((String)->Void)?=nil){
        self.init(directory:testDirectory,available:available,clock:clock,protect:protect,verify:verify,keyFactory:keyFactory,faultHook:faultHook)
    }
#endif
    private init(directory:URL,available:@escaping ()->Bool,clock:@escaping ()->Int64,protect:@escaping (URL)throws->Void,
                 verify:@escaping (URL)throws->Void,keyFactory:@escaping ()throws->String,faultHook:((String)->Void)?){
        self.directory=directory;self.available=available;self.clock=clock;self.protect=protect;self.verify=verify;self.keyFactory=keyFactory;self.faultHook=faultHook
    }
    fileprivate func now()->Int64{clock()}
    private static func applyProtection(_ url:URL)throws{
        try FileManager.default.setAttributes([.protectionKey:FileProtectionType.complete],ofItemAtPath:url.path)
        var copy=url,attrs=URLResourceValues();attrs.isExcludedFromBackup=true;try copy.setResourceValues(attrs);try checkProtection(url)
    }
    private static func checkProtection(_ url:URL)throws{
        let attrs=try FileManager.default.attributesOfItem(atPath:url.path)
        guard attrs[.protectionKey] as? FileProtectionType == .complete,
              try URL(fileURLWithPath:url.path).resourceValues(forKeys:[.isExcludedFromBackupKey]).isExcludedFromBackup==true
        else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
    }
    private func ready()throws{guard available() else{throw AxisV2WorkspaceOutboxFailure.denied}}
    private func path(_ fd:Int32)throws->String{
        var b=[CChar](repeating:0,count:Int(MAXPATHLEN))
        guard fcntl(fd,F_GETPATH,&b)==0 else{throw AxisV2WorkspaceOutboxFailure.storageUnknown};return String(cString:b)
    }
    private func stamp(_ fd:Int32,type:mode_t,permissions:mode_t,nlink:Bool)throws->stat{
        var s=stat()
        guard fstat(fd,&s)==0,s.st_uid==geteuid(),(s.st_mode&S_IFMT)==type,(s.st_mode&0o777)==permissions,
              !nlink || s.st_nlink==1 else{throw AxisV2WorkspaceOutboxFailure.storageUnknown};return s
    }
    private func same(_ a:stat,_ b:stat)->Bool{
        a.st_dev==b.st_dev && a.st_ino==b.st_ino && a.st_size==b.st_size &&
        a.st_mtimespec.tv_sec==b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec==b.st_mtimespec.tv_nsec
    }
    private func match(_ fd:Int32,_ dir:Int32,_ name:String,_ original:stat)throws{
        var named=stat()
        guard fstatat(dir,name,&named,AT_SYMLINK_NOFOLLOW)==0,same(original,named),
              try same(original,stamp(fd,type:S_IFREG,permissions:0o600,nlink:true))
        else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
    }
    private func withDirectory<T>(_ body:(Int32,URL)throws->T)throws->T{
        do{
            try ready()
            let parent=directory.deletingLastPathComponent()
            if !FileManager.default.fileExists(atPath:parent.path){
                try FileManager.default.createDirectory(at:parent,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
                let grand=parent.deletingLastPathComponent(),g=open(grand.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
                guard g>=0 else{throw AxisV2WorkspaceOutboxFailure.storageUnknown};defer{_ = close(g)}
                guard fsync(g)==0 else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
            }
            guard let resolved=realpath(parent.path,nil) else{throw AxisV2WorkspaceOutboxFailure.storageUnknown};defer{free(resolved)}
            let base=String(cString:resolved),p=open(base,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
            guard p>=0 else{throw AxisV2WorkspaceOutboxFailure.storageUnknown};defer{_ = close(p)}
            var ps=stat();guard fstat(p,&ps)==0,(ps.st_mode&S_IFMT)==S_IFDIR,ps.st_uid==geteuid() else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
            let leaf=directory.lastPathComponent,created=mkdirat(p,leaf,0o700)==0
            guard created || errno==EEXIST else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
            let d=openat(p,leaf,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
            guard d>=0 else{throw AxisV2WorkspaceOutboxFailure.storageUnknown};defer{_ = close(d)}
            let ds=try stamp(d,type:S_IFDIR,permissions:0o700,nlink:false)
            guard flock(d,LOCK_EX|LOCK_NB)==0 else{throw AxisV2WorkspaceOutboxFailure.busy};defer{_ = flock(d,LOCK_UN)}
            let u=URL(fileURLWithPath:base,isDirectory:true).appendingPathComponent(leaf,isDirectory:true)
            func checkDir()throws{
                try ready();var named=stat()
                guard try path(d)==u.path,fstatat(p,leaf,&named,AT_SYMLINK_NOFOLLOW)==0,named.st_dev==ds.st_dev,named.st_ino==ds.st_ino
                else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
                _=try stamp(d,type:S_IFDIR,permissions:0o700,nlink:false);try verify(u)
            }
            if created{
                try protect(u);try checkDir()
                guard try names(d).isEmpty else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
                try createRaw(d,u,Self.markerName,Self.marker)
                guard fsync(d)==0,fsync(p)==0 else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
            }
            try checkDir()
            guard try read(d,u,Self.markerName,max:64)==Self.marker else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
            let result=try body(d,u)
            try checkDir()
            return result
        }catch let e as AxisV2WorkspaceOutboxFailure{throw e}catch{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
    }
    private func names(_ d:Int32)throws->[String]{
        let copy=openat(d,".",O_RDONLY|O_DIRECTORY|O_CLOEXEC)
        guard copy>=0 else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
        guard let stream=fdopendir(copy) else{_ = close(copy);throw AxisV2WorkspaceOutboxFailure.storageUnknown}
        defer{_ = closedir(stream)}
        var names=[String]()
        while true{
            errno=0;guard let row=readdir(stream) else{guard errno==0 else{throw AxisV2WorkspaceOutboxFailure.storageUnknown};break}
            let name=withUnsafePointer(to:&row.pointee.d_name){$0.withMemoryRebound(to:CChar.self,capacity:Int(MAXNAMLEN)+1){String(validatingUTF8:$0)}}
            guard let name else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
            if name=="." || name==".."{continue}
            names.append(name);guard names.count<=Self.capacity+1 else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
        }
        return names
    }
    private func read(_ d:Int32,_ u:URL,_ name:String,max:Int)throws->Data{
        try ready()
        let fd=openat(d,name,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
        guard fd>=0 else{throw AxisV2WorkspaceOutboxFailure.storageUnknown};defer{_ = close(fd)}
        let s=try stamp(fd,type:S_IFREG,permissions:0o600,nlink:true),url=u.appendingPathComponent(name)
        guard (1...off_t(max)).contains(s.st_size),try path(fd)==url.path else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
        try verify(url)
        var data=Data(count:Int(s.st_size)),offset=0
        try data.withUnsafeMutableBytes{b in
            while offset<b.count{
                let n=Darwin.read(fd,b.baseAddress!.advanced(by:offset),b.count-offset)
                if n<0 && errno==EINTR{continue};guard n>0 else{throw AxisV2WorkspaceOutboxFailure.storageUnknown};offset+=n
            }
        }
        try ready();try match(fd,d,name,s);try verify(url)
        return data
    }
    // Create only a new exact inode. Never delete an ambiguous stage on
    // failure; an orphaned stage blocks dispatch after a process restart.
    private func createRaw(_ d:Int32,_ u:URL,_ name:String,_ bytes:Data)throws{
        try ready()
        let fd=openat(d,name,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0o600)
        guard fd>=0 else{throw AxisV2WorkspaceOutboxFailure.storageUnknown};defer{_ = close(fd)}
        _=try stamp(fd,type:S_IFREG,permissions:0o600,nlink:true)
        let url=u.appendingPathComponent(name)
        guard try path(fd)==url.path else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
        try protect(url);try verify(url);try ready()
        try bytes.withUnsafeBytes{b in
            var offset=0
            while offset<b.count{
                let n=Darwin.write(fd,b.baseAddress!.advanced(by:offset),b.count-offset)
                if n<0 && errno==EINTR{continue};guard n>0 else{throw AxisV2WorkspaceOutboxFailure.storageUnknown};offset+=n
            }
        }
        let st=try stamp(fd,type:S_IFREG,permissions:0o600,nlink:true)
        guard st.st_size==off_t(bytes.count),fsync(fd)==0,fsync(d)==0 else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
        try match(fd,d,name,st)
        guard try read(d,u,name,max:AxisV2WorkspaceRecord.maxBytes)==bytes else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
    }
    private func scan(_ d:Int32,_ u:URL)throws->[String:AxisV2WorkspaceRecord]{
        var found=[String:AxisV2WorkspaceRecord](),marker=false,pending=0
        var receiptIDs=Set<String>()
        for name in try names(d){
            if name==Self.markerName{guard !marker,try read(d,u,name,max:64)==Self.marker else{throw AxisV2WorkspaceOutboxFailure.storageUnknown};marker=true;continue}
            guard name.hasSuffix(".v2") else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
            let key=String(name.dropLast(3))
            guard AxisV2WorkspaceValues.hex(key,48),found[key]==nil,found.count<Self.capacity else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
            let data=try read(d,u,name,max:AxisV2WorkspaceRecord.maxBytes)
            guard let record=try? AxisV2WorkspaceRecord.decode(data),record.fileName==name else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
            if let receipt=record.receipt{
                let namespace=record.origin.scope.runtimeId+":"+record.origin.scope.journalId+":"
                guard receiptIDs.insert(namespace+receipt.messageId).inserted,receiptIDs.insert(namespace+receipt.replyId).inserted
                else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
            }else{pending+=1;guard pending<=1 else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}}
            found[key]=record
        }
        guard marker else{throw AxisV2WorkspaceOutboxFailure.storageUnknown};return found
    }
    private func publish(_ record:AxisV2WorkspaceRecord,expected:AxisV2WorkspaceRecord?,_ d:Int32,_ u:URL)throws{
        let bytes=record.encode()
        guard try AxisV2WorkspaceRecord.decode(bytes)==record else{throw AxisV2WorkspaceOutboxFailure.invalid}
        try createRaw(d,u,Self.stageName,bytes)
        faultHook?(record.phase.rawValue+"BeforeRename")
        try ready()
        if let expected{
            guard try read(d,u,record.fileName,max:AxisV2WorkspaceRecord.maxBytes)==expected.encode() else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
        }
        guard try read(d,u,Self.stageName,max:AxisV2WorkspaceRecord.maxBytes)==bytes else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
        let code=expected==nil ? renameatx_np(d,Self.stageName,d,record.fileName,UInt32(RENAME_EXCL)) : renameat(d,Self.stageName,d,record.fileName)
        guard code==0 else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
        faultHook?(record.phase.rawValue+"AfterRename")
        guard fsync(d)==0,try read(d,u,record.fileName,max:AxisV2WorkspaceRecord.maxBytes)==bytes else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
        try ready()
    }
    func pendingMetadata()throws->AxisV2WorkspaceOrigin?{
        try withDirectory{d,u in try scan(d,u).values.first(where:{$0.receipt==nil})?.origin}
    }
    func reserve(grant:AxisV2WorkspaceGrant,body:AxisV2WorkspaceBody,confirmed:Bool)throws->AxisV2WorkspaceSendPermit{
        guard confirmed else{throw AxisV2WorkspaceOutboxFailure.consentDenied}
        let origin=try withDirectory{d,u in
            let found=try scan(d,u)
            guard !found.values.contains(where:{$0.receipt==nil}) else{throw AxisV2WorkspaceOutboxFailure.pending}
            guard found.count<Self.capacity else{throw AxisV2WorkspaceOutboxFailure.full}
            let key=try keyFactory()
            guard found[key]==nil else{throw AxisV2WorkspaceOutboxFailure.conflict}
            let origin=try AxisV2WorkspaceOrigin(grant:grant,requestId:key,digest:body.digest,now:now())
            let record=AxisV2WorkspaceRecord(origin:origin,phase:.reserved,receipt:nil)
            try publish(record,expected:nil,d,u)
            guard try scan(d,u)[key]==record else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
            return origin
        }
        // No permit if any lock/write/fsync/readback failed. Reopening can
        // only recover metadata for a later explicit lookup, never a send.
        return AxisV2WorkspaceSendPermit(origin:origin,body:body,store:self,grant:grant)
    }
    // Burn the local exact key in a second durable publication immediately
    // before a send body can leave this contract. Even an in-memory permit
    // cannot race a recovery observation that already burned the key.
    fileprivate func burnForDispatch(_ origin:AxisV2WorkspaceOrigin)throws{
        try withDirectory{d,u in
            guard let previous=try scan(d,u)[origin.requestId],previous.origin==origin,previous.phase == .reserved
            else{throw AxisV2WorkspaceOutboxFailure.conflict}
            let burned=AxisV2WorkspaceRecord(origin:origin,phase:.burned,receipt:nil)
            try publish(burned,expected:previous,d,u)
            guard try scan(d,u)[origin.requestId]==burned else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
        }
    }
    fileprivate func requirePending(_ origin:AxisV2WorkspaceOrigin)throws{
        try withDirectory{d,u in
            guard let record=try scan(d,u)[origin.requestId],record.origin==origin,record.phase == .burned
            else{throw AxisV2WorkspaceOutboxFailure.conflict}
        }
    }
    func prepareLookup(grant:AxisV2WorkspaceGrant,confirmed:Bool)throws->AxisV2WorkspaceLookupAttempt{
        guard confirmed else{throw AxisV2WorkspaceOutboxFailure.consentDenied}
        let origin=try withDirectory{d,u in
            guard let pending=try scan(d,u).values.first(where:{$0.receipt==nil}),grant.canLookup(pending.origin,at:now())
            else{throw AxisV2WorkspaceOutboxFailure.denied}
            // Read-only on host. Locally, irrevocably disable any outstanding
            // original volatile permit before permitting this observation.
            if pending.phase == .reserved{
                let burned=AxisV2WorkspaceRecord(origin:pending.origin,phase:.burned,receipt:nil)
                try publish(burned,expected:pending,d,u)
                guard try scan(d,u)[pending.origin.requestId]==burned else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
            }
            guard grant.canLookup(pending.origin,at:now()) else{throw AxisV2WorkspaceOutboxFailure.expired}
            return pending.origin
        }
        return AxisV2WorkspaceLookupAttempt(origin:origin,grant:grant,store:self)
    }
    fileprivate func commit(_ receipt:AxisV2WorkspaceReceipt)throws{
        try withDirectory{d,u in
            let origin=receipt.origin
            let records=try scan(d,u)
            guard let previous=records[origin.requestId],previous.origin==origin,previous.phase == .burned else{throw AxisV2WorkspaceOutboxFailure.conflict}
            // Host message IDs are unique within the authoritative journal.
            // An inconsistent duplicate receipt must not clear this key.
            guard !records.values.contains(where:{old in
                guard let other=old.receipt,old.origin.scope.runtimeId==origin.scope.runtimeId,old.origin.scope.journalId==origin.scope.journalId else{return false}
                return [other.messageId,other.replyId].contains(receipt.messageId) || [other.messageId,other.replyId].contains(receipt.replyId)
            }) else{throw AxisV2WorkspaceOutboxFailure.conflict}
            let record=AxisV2WorkspaceRecord(origin:origin,phase:.committed,receipt:receipt)
            try publish(record,expected:previous,d,u)
            guard try scan(d,u)[origin.requestId]==record else{throw AxisV2WorkspaceOutboxFailure.storageUnknown}
        }
    }
}
