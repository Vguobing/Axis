// Mac-local foreground account authority. No Node, Flutter, host journal,
// provider network, Keychain I/O or production activation. The only persistent
// credential field is a private opaque native identifier, never raw key data.
import Foundation
import CryptoKit
import SQLite3
import Darwin

enum AxisLocalProviderError:String,Error,Equatable{
    case unavailable,invalid,storage,scopeDenied,clockDenied,consentDenied,intentConsumed,attemptConsumed,stateDenied,attemptDenied,capacity,nativeEvidenceDenied
}
private let localMaxInt:Int64=9_007_199_254_740_991,localMaxTime:Int64=8_640_000_000_000_000
private let localUUID="[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}"
private func localMatch(_ p:String,_ x:String)->Bool{
    let r=NSRange(x.startIndex...,in:x);return (try? NSRegularExpression(pattern:p))?.firstMatch(in:x,range:r)?.range==r
}
private func localTime(_ n:Int64)->Bool{(0...localMaxTime).contains(n)}
private func localEpoch(_ n:Int64)->Bool{(1...localMaxInt).contains(n)}
private func localID()->String{UUID().uuidString.lowercased()}
private func localHex()->String{(localID()+localID()).replacingOccurrences(of:"-",with:"")}
private func localHash(_ x:String)->String{SHA256.hash(data:Data(x.utf8)).map{String(format:"%02x",$0)}.joined()}
private func localNow()->Int64{Int64(Date().timeIntervalSince1970*1000)}

/// Native signing facts are supplied by a separately vetted native factory,
/// never by Flutter/Node. This pure gate does not access Keychain or signing
/// identity itself. Current ad-hoc/Debug app cannot pass.
struct AxisLocalProviderSigningFacts:Sendable{
    let featureEnabled:Bool,validSignature:Bool,hardenedRuntime:Bool,debugAttachAllowed:Bool,profileAuthorizesGroup:Bool
    let teamId:String?,bundleId:String?,applicationId:String?,privateGroup:String?
}
struct AxisLocalProviderOwner:Equatable,Sendable{
    let teamId:String,bundleId:String,privateGroup:String,uid:UInt32
    init(_ f:AxisLocalProviderSigningFacts)throws{
        guard f.featureEnabled,f.validSignature,f.hardenedRuntime,!f.debugAttachAllowed,f.profileAuthorizesGroup,
              let team=f.teamId,let bundle=f.bundleId,let group=f.privateGroup,
              localMatch("[A-Z0-9]{10}",team),localMatch("[A-Za-z0-9.-]{1,200}",bundle),
              f.applicationId==team+"."+bundle,group==team+"."+bundle
        else{throw AxisLocalProviderError.unavailable}
        teamId=team;bundleId=bundle;privateGroup=group;uid=getuid()
    }
    var ownerId:String{"mac-local-"+String(uid)}
}
struct AxisLocalProviderScope:Equatable,Sendable{
    static let kind="mac-local-provider-registry-v1"
    let installationId:String,registryId:String,owner:AxisLocalProviderOwner
    fileprivate init(installationId:String,registryId:String,owner:AxisLocalProviderOwner)throws{
        guard localMatch("[a-f0-9]{64}",installationId),localMatch("[a-f0-9]{64}",registryId),installationId != registryId
        else{throw AxisLocalProviderError.scopeDenied}
        self.installationId=installationId;self.registryId=registryId;self.owner=owner
    }
    // Explicit private compatibility namespace adapter ONLY. These derived
    // digests are not a Node runtime/journal identity; never expose them in
    // a local public DTO, host route, enrollment proof or UI.
    var privateVaultNamespace:(installDigest:String,registryDigest:String){
        (localHash("axis/native-local-provider/install/v1\n"+installationId),localHash("axis/native-local-provider/registry/v1\n"+registryId))
    }
}
enum AxisLocalProviderAction:String,CaseIterable,Sendable{case begin,bind,cancel,reauthorize,disable,revoke}
struct AxisLocalProviderIntent:Equatable,Sendable{
    let action:AxisLocalProviderAction,intentId:String,accountRef:String?,credentialEpoch:Int64?,attemptId:String?,authorizationExpiresAt:Int64?
    init(action:AxisLocalProviderAction,intentId:String,accountRef:String?=nil,credentialEpoch:Int64?=nil,attemptId:String?=nil,authorizationExpiresAt:Int64?=nil)throws{
        guard localMatch(localUUID,intentId) else{throw AxisLocalProviderError.invalid}
        if action == .begin{guard accountRef==nil,credentialEpoch==nil,attemptId==nil,authorizationExpiresAt==nil else{throw AxisLocalProviderError.invalid}}
        else{
            guard let accountRef,localMatch("account-"+localUUID,accountRef),let credentialEpoch,localEpoch(credentialEpoch) else{throw AxisLocalProviderError.invalid}
            if action == .bind || action == .cancel{guard let attemptId,localMatch(localUUID,attemptId) else{throw AxisLocalProviderError.invalid}}
            else{guard attemptId==nil else{throw AxisLocalProviderError.invalid}}
            if action == .bind{guard let authorizationExpiresAt,localTime(authorizationExpiresAt) else{throw AxisLocalProviderError.invalid}}
            else{guard authorizationExpiresAt==nil else{throw AxisLocalProviderError.invalid}}
        }
        self.action=action;self.intentId=intentId;self.accountRef=accountRef;self.credentialEpoch=credentialEpoch;self.attemptId=attemptId;self.authorizationExpiresAt=authorizationExpiresAt
    }
    fileprivate var canonical:String{["axis/native-local-provider-intent/v1",action.rawValue,intentId,accountRef ?? "",
        credentialEpoch.map(String.init) ?? "",attemptId ?? "",authorizationExpiresAt.map(String.init) ?? ""].joined(separator:"\n")}
    fileprivate init(canonical:String)throws{
        let a=canonical.components(separatedBy:"\n")
        guard a.count==7,a[0]=="axis/native-local-provider-intent/v1",let action=AxisLocalProviderAction(rawValue:a[1])
        else{throw AxisLocalProviderError.storage}
        try self.init(action:action,intentId:a[2],accountRef:a[3].isEmpty ? nil:a[3],credentialEpoch:Int64(a[4]),
                      attemptId:a[5].isEmpty ? nil:a[5],authorizationExpiresAt:Int64(a[6]))
        guard self.canonical==canonical else{throw AxisLocalProviderError.storage}
    }
}
struct AxisLocalProviderReceipt:Equatable,Sendable{
    enum Kind:String,Sendable{case attempt,account}
    let kind:Kind,accountRef:String,credentialEpoch:Int64,state:String,createdAt:Int64,terminalTime:Int64
    let attemptId:String?,mode:String?
    fileprivate var canonical:String{[kind.rawValue,accountRef,String(credentialEpoch),state,String(createdAt),String(terminalTime),attemptId ?? "",mode ?? ""].joined(separator:"\n")}
    fileprivate init(kind:Kind,accountRef:String,credentialEpoch:Int64,state:String,createdAt:Int64,terminalTime:Int64,attemptId:String?=nil,mode:String?=nil)throws{
        guard localMatch("account-"+localUUID,accountRef),localEpoch(credentialEpoch),localTime(createdAt),localTime(terminalTime),terminalTime>=createdAt
        else{throw AxisLocalProviderError.storage}
        if kind == .attempt{
            guard let attemptId,localMatch(localUUID,attemptId),let mode,["add","reauthorize"].contains(mode),
                  ["pending","cancelled"].contains(state),terminalTime-createdAt==300_000 else{throw AxisLocalProviderError.storage}
        }else{guard attemptId==nil,mode==nil,["enabled","disabled","revoked"].contains(state) else{throw AxisLocalProviderError.storage}}
        self.kind=kind;self.accountRef=accountRef;self.credentialEpoch=credentialEpoch;self.state=state;self.createdAt=createdAt;self.terminalTime=terminalTime;self.attemptId=attemptId;self.mode=mode
    }
    fileprivate init(canonical:String)throws{
        let a=canonical.components(separatedBy:"\n")
        guard a.count==8,let kind=Kind(rawValue:a[0]),let epoch=Int64(a[2]),let created=Int64(a[4]),let terminal=Int64(a[5])
        else{throw AxisLocalProviderError.storage}
        try self.init(kind:kind,accountRef:a[1],credentialEpoch:epoch,state:a[3],createdAt:created,terminalTime:terminal,
            attemptId:a[6].isEmpty ? nil:a[6],mode:a[7].isEmpty ? nil:a[7])
        guard self.canonical==canonical else{throw AxisLocalProviderError.storage}
    }
    fileprivate func validate(_ i:AxisLocalProviderIntent,committedAt:Int64)throws{
        if let account=i.accountRef,account != accountRef{throw AxisLocalProviderError.storage}
        switch i.action{
        case .begin:
            guard kind == .attempt,state=="pending",mode=="add",credentialEpoch==1,createdAt==committedAt else{throw AxisLocalProviderError.storage}
        case .reauthorize:
            guard kind == .attempt,state=="pending",mode=="reauthorize",credentialEpoch==(i.credentialEpoch ?? 0)+1,createdAt==committedAt else{throw AxisLocalProviderError.storage}
        case .cancel:
            guard kind == .attempt,state=="cancelled",credentialEpoch==i.credentialEpoch,attemptId==i.attemptId,createdAt<=committedAt else{throw AxisLocalProviderError.storage}
        case .bind,.disable,.revoke:
            let expected=i.action == .bind ? "enabled":i.action == .disable ? "disabled":"revoked"
            guard kind == .account,state==expected,credentialEpoch==i.credentialEpoch,terminalTime==committedAt,
                  i.action != .bind || committedAt<(i.authorizationExpiresAt ?? 0) else{throw AxisLocalProviderError.storage}
        }
    }
}
enum AxisLocalProviderRecovery:Equatable,Sendable{
    case unknown,confirmed(AxisLocalProviderReceipt,committedAt:Int64),rejected(rejectedAt:Int64)
}
struct AxisLocalProviderAccount:Equatable,Sendable{
    let accountRef:String,state:String,credentialEpoch:Int64,createdAt:Int64,updatedAt:Int64,authorization:String
}
final class AxisLocalProviderClaimTicket:@unchecked Sendable{
    let intent:AxisLocalProviderIntent
    fileprivate init(_ intent:AxisLocalProviderIntent){self.intent=intent}
}
private enum LocalSQLValue:Equatable{case text(String),int(Int64),null}
private typealias LocalRow=[LocalSQLValue]
private let localTransient=unsafeBitCast(-1,to:sqlite3_destructor_type.self)
private final class LocalSQL{
    let db:OpaquePointer
    private var closed=false
    init(_ path:String)throws{
        var out:OpaquePointer?
        guard sqlite3_open_v2(path,&out,SQLITE_OPEN_READWRITE|SQLITE_OPEN_FULLMUTEX,nil)==SQLITE_OK,let out
        else{if let out{sqlite3_close(out)};throw AxisLocalProviderError.storage}
        db=out;sqlite3_busy_timeout(db,0)
    }
    deinit{close()}
    func close(){if !closed{closed=true;sqlite3_close_v2(db)}}
    func exec(_ text:String)throws{
        guard !closed,sqlite3_exec(db,text,nil,nil,nil)==SQLITE_OK else{throw AxisLocalProviderError.storage}
    }
    func rows(_ sql:String,_ values:[LocalSQLValue]=[])throws->[LocalRow]{
        var stmt:OpaquePointer?
        guard !closed,sqlite3_prepare_v2(db,sql,-1,&stmt,nil)==SQLITE_OK,let stmt else{throw AxisLocalProviderError.storage}
        defer{sqlite3_finalize(stmt)}
        guard sqlite3_bind_parameter_count(stmt)==Int32(values.count) else{throw AxisLocalProviderError.storage}
        for (i,v) in values.enumerated(){
            let n=Int32(i+1),rc:Int32
            switch v{case .text(let s):rc=sqlite3_bind_text(stmt,n,s,-1,localTransient)
            case .int(let v):rc=sqlite3_bind_int64(stmt,n,v)
            case .null:rc=sqlite3_bind_null(stmt,n)}
            guard rc==SQLITE_OK else{throw AxisLocalProviderError.storage}
        }
        var rows=[LocalRow]()
        while true{
            let step=sqlite3_step(stmt);if step==SQLITE_DONE{return rows}
            guard step==SQLITE_ROW,rows.count<2048 else{throw AxisLocalProviderError.storage}
            var row=LocalRow()
            for i in 0..<sqlite3_column_count(stmt){
                switch sqlite3_column_type(stmt,i){
                case SQLITE_INTEGER:row.append(.int(sqlite3_column_int64(stmt,i)))
                case SQLITE_TEXT:
                    guard let p=sqlite3_column_text(stmt,i),sqlite3_column_bytes(stmt,i)<=4096 else{throw AxisLocalProviderError.storage}
                    let n=Int(sqlite3_column_bytes(stmt,i)),b=UnsafeBufferPointer(start:p,count:n)
                    guard let s=String(bytes:b,encoding:.utf8),!s.utf8.contains(0) else{throw AxisLocalProviderError.storage}
                    row.append(.text(s))
                case SQLITE_NULL:row.append(.null)
                default:throw AxisLocalProviderError.storage
                }
            }
            rows.append(row)
        }
    }
    func change(_ sql:String,_ values:[LocalSQLValue])throws{
        _=try rows(sql,values)
        guard sqlite3_changes(db)==1 else{throw AxisLocalProviderError.storage}
    }
}
private func str(_ v:LocalSQLValue)throws->String{guard case .text(let s)=v else{throw AxisLocalProviderError.storage};return s}
private func num(_ v:LocalSQLValue)throws->Int64{guard case .int(let n)=v else{throw AxisLocalProviderError.storage};return n}
private struct LocalFileIdentity:Equatable{
    let device:dev_t,inode:ino_t
    func text()->String{"\(device):\(inode)"}
}
private func fileIdentity(_ p:String,directory:Bool)throws->LocalFileIdentity{
    var s=stat()
    guard lstat(p,&s)==0,s.st_uid==getuid(),(s.st_mode&S_IFMT)==(directory ? S_IFDIR:S_IFREG),
          (s.st_mode&0o777)==(directory ? 0o700:0o600),directory || s.st_nlink==1,
          URL(fileURLWithPath:p).resolvingSymlinksInPath().path==p else{throw AxisLocalProviderError.storage}
    return LocalFileIdentity(device:s.st_dev,inode:s.st_ino)
}
private func syncFile(_ p:String)throws{
    let fd=open(p,O_RDONLY|O_NOFOLLOW);guard fd>=0 else{throw AxisLocalProviderError.storage}
    defer{Darwin.close(fd)};guard fsync(fd)==0 else{throw AxisLocalProviderError.storage}
}
private func readMarker(_ p:String)throws->Data{
    let fd=open(p,O_RDONLY|O_NOFOLLOW);guard fd>=0 else{throw AxisLocalProviderError.storage}
    defer{Darwin.close(fd)}
    var s=stat()
    guard fstat(fd,&s)==0,s.st_uid==getuid(),(s.st_mode&S_IFMT)==S_IFREG,(s.st_mode&0o777)==0o600,s.st_nlink==1,
          (1...1024).contains(s.st_size) else{throw AxisLocalProviderError.storage}
    var data=Data(),bytes=[UInt8](repeating:0,count:1025)
    while true{
        let n=bytes.withUnsafeMutableBytes{Darwin.read(fd,$0.baseAddress,$0.count)}
        guard n>=0 else{throw AxisLocalProviderError.storage}
        if n==0{break}
        guard data.count+n<=1024 else{throw AxisLocalProviderError.storage}
        data.append(contentsOf:bytes.prefix(n))
    }
    guard data.count==Int(s.st_size) else{throw AxisLocalProviderError.storage}
    return data
}
private func createExclusive(_ p:String,_ data:Data=Data())throws{
    let fd=open(p,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW,0o600);guard fd>=0 else{throw AxisLocalProviderError.storage}
    defer{Darwin.close(fd)}
    try data.withUnsafeBytes{bytes in
        var offset=0
        while offset<bytes.count{
            guard let base=bytes.baseAddress else{throw AxisLocalProviderError.storage}
            let wrote=Darwin.write(fd,base.advanced(by:offset),bytes.count-offset)
            guard wrote>0 else{throw AxisLocalProviderError.storage};offset+=wrote
        }
    }
    guard fsync(fd)==0 else{throw AxisLocalProviderError.storage}
}
private let localSchemas:[String:String]=[
    "meta":"CREATE TABLE meta(singleton INTEGER PRIMARY KEY CHECK(singleton=1),version INTEGER NOT NULL CHECK(version=1),installation TEXT NOT NULL,registry TEXT NOT NULL,owner TEXT NOT NULL,team TEXT NOT NULL,bundle TEXT NOT NULL,last_seen INTEGER NOT NULL,clock_fault INTEGER NOT NULL CHECK(clock_fault IN(0,1))) STRICT",
    "accounts":"CREATE TABLE accounts(account_ref TEXT PRIMARY KEY,state TEXT NOT NULL CHECK(state IN('enabled','disabled','reauthorizing','revoked')),epoch INTEGER NOT NULL CHECK(epoch>0),created INTEGER NOT NULL,updated INTEGER NOT NULL) STRICT",
    "attempts":"CREATE TABLE attempts(attempt_id TEXT PRIMARY KEY,account_ref TEXT NOT NULL,mode TEXT NOT NULL CHECK(mode IN('add','reauthorize')),epoch INTEGER NOT NULL CHECK(epoch>0),state TEXT NOT NULL CHECK(state IN('pending','completed','cancelled')),created INTEGER NOT NULL,expires INTEGER NOT NULL) STRICT",
    "bindings":"CREATE TABLE bindings(account_ref TEXT NOT NULL REFERENCES accounts(account_ref),epoch INTEGER NOT NULL CHECK(epoch>0),native_ref TEXT NOT NULL UNIQUE,attempt_id TEXT NOT NULL UNIQUE REFERENCES attempts(attempt_id),expires INTEGER NOT NULL,PRIMARY KEY(account_ref,epoch)) STRICT",
    "claims":"CREATE TABLE claims(intent_id TEXT PRIMARY KEY,binding TEXT NOT NULL,digest TEXT NOT NULL,state TEXT NOT NULL CHECK(state IN('claimed','committed','rejected')),claimed_at INTEGER NOT NULL,terminal_at INTEGER,receipt TEXT) STRICT",
    "applied":"CREATE TABLE applied(intent_id TEXT PRIMARY KEY REFERENCES claims(intent_id),committed_at INTEGER NOT NULL) STRICT",
    "native_burn":"CREATE TABLE native_burn(attempt_id TEXT PRIMARY KEY REFERENCES attempts(attempt_id),intent_id TEXT NOT NULL UNIQUE REFERENCES claims(intent_id),account_ref TEXT NOT NULL,epoch INTEGER NOT NULL CHECK(epoch>0)) STRICT",
    "refresh":"CREATE TABLE refresh(intent_id TEXT PRIMARY KEY,account_ref TEXT NOT NULL REFERENCES accounts(account_ref),epoch INTEGER NOT NULL CHECK(epoch>0),issued_at INTEGER NOT NULL) STRICT"
]

/// Dedicated actual native SQLite registry. Serialize through lock so native
/// policy can be called by detached vault/broker work. Never calls user UI or
/// vault while holding the lock. Caller supplies explicit trusted owner.
final class AxisNativeLocalProviderLedger:@unchecked Sendable{
    enum Mode{case create,open}
    let scope:AxisLocalProviderScope
    private let sql:LocalSQL,dir:String,marker:String,file:String,dirID:LocalFileIdentity,fileID:LocalFileIdentity,markerID:LocalFileIdentity
    private let clock:@Sendable ()->Int64
    private let lock=NSLock()
    private var closed=false,poisoned=false
    private var tickets=[ObjectIdentifier:AxisLocalProviderClaimTicket](),dispatchAttempted=Set<ObjectIdentifier>(),authorized=Set<ObjectIdentifier>()
    init(directory:String,mode:Mode,owner:AxisLocalProviderOwner,clock:@escaping @Sendable ()->Int64={Int64(Date().timeIntervalSince1970*1000)})throws{
        dir=directory;marker=directory+"/scope-v1";file=directory+"/accounts.sqlite";self.clock=clock
        dirID=try fileIdentity(directory,directory:true)
        switch mode{
        case .create:
            guard try FileManager.default.contentsOfDirectory(atPath:directory).isEmpty else{throw AxisLocalProviderError.scopeDenied}
            scope=try AxisLocalProviderScope(installationId:localHex(),registryId:localHex(),owner:owner)
            try createExclusive(file);fileID=try fileIdentity(file,directory:false)
            let db=try LocalSQL(file);sql=db
            try db.exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA foreign_keys=ON")
            let at=clock();guard localTime(at) else{throw AxisLocalProviderError.clockDenied}
            try db.exec("BEGIN IMMEDIATE")
            do{
                for (name,s) in localSchemas.sorted(by:{$0.key<$1.key}) where name != "bindings" && name != "applied" && name != "native_burn" && name != "refresh"{try db.exec(s)}
                for name in ["bindings","applied","native_burn","refresh"]{try db.exec(localSchemas[name]!)}
                try db.change("INSERT INTO meta VALUES(1,1,?,?,?,?,?,?,0)",[.text(scope.installationId),.text(scope.registryId),.text(owner.ownerId),.text(owner.teamId),.text(owner.bundleId),.int(at)])
                try db.exec("COMMIT")
            }catch{try? db.exec("ROLLBACK");throw error}
            let text=[AxisLocalProviderScope.kind,scope.installationId,scope.registryId,owner.ownerId,owner.teamId,owner.bundleId,dirID.text(),fileID.text()].joined(separator:"\n")
            try createExclusive(marker,Data(text.utf8));markerID=try fileIdentity(marker,directory:false)
            try syncFile(directory)
        case .open:
            markerID=try fileIdentity(marker,directory:false);fileID=try fileIdentity(file,directory:false)
            let data=try readMarker(marker);guard let text=String(data:data,encoding:.utf8) else{throw AxisLocalProviderError.storage}
            let v=text.components(separatedBy:"\n")
            guard v.count==8,v[0]==AxisLocalProviderScope.kind,v[3]==owner.ownerId,v[4]==owner.teamId,v[5]==owner.bundleId,
                  v[6]==dirID.text(),v[7]==fileID.text() else{throw AxisLocalProviderError.scopeDenied}
            scope=try AxisLocalProviderScope(installationId:v[1],registryId:v[2],owner:owner)
            let db=try LocalSQL(file);sql=db
            guard try db.rows("PRAGMA journal_mode")==[[.text("wal")]] else{throw AxisLocalProviderError.storage}
            try db.exec("PRAGMA synchronous=FULL; PRAGMA foreign_keys=ON")
        }
        try fixed();try schema();_ = try meta()
    }
    func close(){lock.lock();closed=true;tickets.removeAll();dispatchAttempted.removeAll();authorized.removeAll();sql.close();lock.unlock()}
    private func fixed()throws{
        guard !closed,!poisoned,try fileIdentity(dir,directory:true)==dirID,try fileIdentity(file,directory:false)==fileID,try fileIdentity(marker,directory:false)==markerID,
              try sql.rows("PRAGMA journal_mode")==[[.text("wal")]],try sql.rows("PRAGMA synchronous")==[[.int(2)]],try sql.rows("PRAGMA foreign_keys")==[[.int(1)]]
        else{throw AxisLocalProviderError.storage}
        let names=try FileManager.default.contentsOfDirectory(atPath:dir)
        guard names.allSatisfy({["scope-v1","accounts.sqlite","accounts.sqlite-wal","accounts.sqlite-shm","accounts.sqlite-journal"].contains($0)}) else{throw AxisLocalProviderError.storage}
        for n in names{_ = try fileIdentity(dir+"/"+n,directory:false)}
        let expected=[AxisLocalProviderScope.kind,scope.installationId,scope.registryId,scope.owner.ownerId,scope.owner.teamId,scope.owner.bundleId,dirID.text(),fileID.text()].joined(separator:"\n")
        guard try readMarker(marker)==Data(expected.utf8) else{throw AxisLocalProviderError.scopeDenied}
    }
    private func schema()throws{
        let rows=try sql.rows("SELECT name,type,sql FROM sqlite_schema WHERE name NOT LIKE 'sqlite_%' ORDER BY name")
        guard rows.count==localSchemas.count else{throw AxisLocalProviderError.storage}
        for r in rows{
            guard r.count==3,try str(r[1])=="table",let e=localSchemas[try str(r[0])],try str(r[2])==e else{throw AxisLocalProviderError.storage}
        }
    }
    private func meta()throws->(Int64,Bool){
        let r=try sql.rows("SELECT version,installation,registry,owner,team,bundle,last_seen,clock_fault FROM meta")
        guard r.count==1,r[0].count==8,r[0][0] == .int(1),r[0][1] == .text(scope.installationId),r[0][2] == .text(scope.registryId),
              r[0][3] == .text(scope.owner.ownerId),r[0][4] == .text(scope.owner.teamId),r[0][5] == .text(scope.owner.bundleId),
              try localTime(num(r[0][6])),[LocalSQLValue.int(0),.int(1)].contains(r[0][7]) else{throw AxisLocalProviderError.scopeDenied}
        return (try num(r[0][6]),r[0][7] == .int(1))
    }
    private func transact<T>(write:Bool,_ body:(Int64)throws->T)throws->T{
        lock.lock();defer{lock.unlock()}
        do{try fixed()}catch{poisoned=true;throw error}
        try sql.exec(write ? "BEGIN IMMEDIATE":"BEGIN")
        var begun=true
        do{
            try fixed();try schema()
            let (last,fault)=try meta(),now=clock()
            if fault || !localTime(now) || now<last{
                if write{try sql.change("UPDATE meta SET clock_fault=1 WHERE singleton=1",[]);try sql.exec("COMMIT");begun=false}
                throw AxisLocalProviderError.clockDenied
            }
            if write{try sql.change("UPDATE meta SET last_seen=? WHERE singleton=1",[.int(now)])}
            let value=try body(now)
            try fixed();try sql.exec("COMMIT");begun=false;return value
        }catch{
            if begun{do{try sql.exec("ROLLBACK")}catch{poisoned=true}}
            if let e=error as? AxisLocalProviderError,e == .storage || e == .scopeDenied{poisoned=true}
            throw error
        }
    }
    private func digest(_ i:AxisLocalProviderIntent)->String{localHash([AxisLocalProviderScope.kind,scope.installationId,scope.registryId,scope.owner.ownerId,i.canonical].joined(separator:"\n"))}
    private func count(_ table:String)throws->Int64{try num(sql.rows("SELECT count(*) FROM "+table)[0][0])}
    private func attempt(_ id:String)throws->(String,String,Int64,String,Int64,Int64)?{
        let r=try sql.rows("SELECT account_ref,mode,epoch,state,created,expires FROM attempts WHERE attempt_id=?",[.text(id)])
        guard let a=r.first else{return nil};guard r.count==1,a.count==6 else{throw AxisLocalProviderError.storage}
        let value=(try str(a[0]),try str(a[1]),try num(a[2]),try str(a[3]),try num(a[4]),try num(a[5]))
        guard localMatch("account-"+localUUID,value.0),["add","reauthorize"].contains(value.1),localEpoch(value.2),
              ["pending","completed","cancelled"].contains(value.3),localTime(value.4),localTime(value.5),value.5-value.4==300_000 else{throw AxisLocalProviderError.storage}
        return value
    }
    private func currentAccount(_ id:String)throws->(String,Int64,Int64,Int64)?{
        let r=try sql.rows("SELECT state,epoch,created,updated FROM accounts WHERE account_ref=?",[.text(id)])
        guard let a=r.first else{return nil};guard r.count==1 else{throw AxisLocalProviderError.storage}
        let v=(try str(a[0]),try num(a[1]),try num(a[2]),try num(a[3]))
        guard ["enabled","disabled","reauthorizing","revoked"].contains(v.0),localEpoch(v.1),localTime(v.2),localTime(v.3),v.3>=v.2 else{throw AxisLocalProviderError.storage}
        return v
    }
    private func nativeAttempt(_ i:AxisLocalProviderIntent,_ now:Int64)throws->AxisDeepSeekProvisioningAttempt{
        guard let id=i.attemptId,let a=try attempt(id),a.0==i.accountRef,a.2==i.credentialEpoch,a.3=="pending",a.5>now,
              let auth=i.authorizationExpiresAt,auth>now else{throw AxisLocalProviderError.attemptDenied}
        let ns=scope.privateVaultNamespace
        return try AxisDeepSeekProvisioningAttempt(attemptId:id,accountRef:a.0,ownerId:scope.owner.ownerId,runtimeId:ns.installDigest,
             journalId:ns.registryDigest,credentialEpoch:a.2,attemptExpiresAt:a.5,authorizationExpiresAt:auth)
    }
    func claim(_ i:AxisLocalProviderIntent,confirmed:Bool)throws->AxisLocalProviderClaimTicket{
        guard confirmed else{throw AxisLocalProviderError.consentDenied}
        // Generate identity before transaction; ticket is retained only after
        // a durable claim COMMIT while holding the registry's separate lock.
        let ticket=AxisLocalProviderClaimTicket(i)
        try transact(write:true){now in
            guard try count("claims")<512,try sql.rows("SELECT 1 FROM claims WHERE intent_id=?",[.text(i.intentId)]).isEmpty,
                  try sql.rows("SELECT 1 FROM refresh WHERE intent_id=?",[.text(i.intentId)]).isEmpty else{throw AxisLocalProviderError.intentConsumed}
            if i.action == .bind{
                _ = try nativeAttempt(i,now)
                guard try sql.rows("SELECT 1 FROM native_burn WHERE attempt_id=?",[.text(i.attemptId!)]).isEmpty else{throw AxisLocalProviderError.attemptConsumed}
            }
            try sql.change("INSERT INTO claims VALUES(?,?,?,'claimed',?,NULL,NULL)",[.text(i.intentId),.text(i.canonical),.text(digest(i)),.int(now)])
            if i.action == .bind{try sql.change("INSERT INTO native_burn VALUES(?,?,?,?)",[.text(i.attemptId!),.text(i.intentId),.text(i.accountRef!),.int(i.credentialEpoch!)])}
        }
        lock.lock();defer{lock.unlock()}
        guard !closed,!poisoned else{throw AxisLocalProviderError.unavailable}
        tickets[ObjectIdentifier(ticket)]=ticket;return ticket
    }
    private func claimRow(_ i:AxisLocalProviderIntent)throws->(String,Int64,LocalSQLValue,LocalSQLValue)?{
        let rows=try sql.rows("SELECT binding,digest,state,claimed_at,terminal_at,receipt FROM claims WHERE intent_id=?",[.text(i.intentId)])
        guard let r=rows.first else{return nil};guard rows.count==1 else{throw AxisLocalProviderError.storage}
        let saved=try AxisLocalProviderIntent(canonical:str(r[0]))
        guard try str(r[1])==digest(saved),saved.intentId==i.intentId else{throw AxisLocalProviderError.storage}
        guard saved==i else{return nil}
        let state=try str(r[2]),at=try num(r[3])
        guard ["claimed","committed","rejected"].contains(state),localTime(at) else{throw AxisLocalProviderError.storage}
        let applied=try sql.rows("SELECT committed_at FROM applied WHERE intent_id=?",[.text(i.intentId)])
        if state=="committed"{
            let t=try num(r[4]);guard t>=at,localTime(t),applied==[[.int(t)]] else{throw AxisLocalProviderError.storage}
            let receipt=try AxisLocalProviderReceipt(canonical:str(r[5]));try receipt.validate(i,committedAt:t)
            // Immutable domain anchors only; today's mutable state never
            // becomes proof of an earlier operation or exposes native_ref.
            if receipt.kind == .attempt{
                guard let id=receipt.attemptId,let a=try attempt(id),a.0==receipt.accountRef,a.1==receipt.mode,a.2==receipt.credentialEpoch,
                      a.4==receipt.createdAt,a.5==receipt.terminalTime,
                      i.action != .cancel || a.3=="cancelled" else{throw AxisLocalProviderError.storage}
            }else{
                guard let a=try currentAccount(receipt.accountRef),a.1>=receipt.credentialEpoch,a.2==receipt.createdAt,a.3>=receipt.terminalTime else{throw AxisLocalProviderError.storage}
                if i.action == .bind{
                    guard let id=i.attemptId,let b=try attempt(id),b.0==receipt.accountRef,b.2==receipt.credentialEpoch,b.3=="completed",
                          try sql.rows("SELECT 1 FROM bindings WHERE account_ref=? AND epoch=?",[.text(receipt.accountRef),.int(receipt.credentialEpoch)])==[[.int(1)]]
                    else{throw AxisLocalProviderError.storage}
                }
            }
        }else if state=="rejected"{
            let t=try num(r[4]);guard t>=at,localTime(t),r[5] == .null,applied.isEmpty,i.action != .bind else{throw AxisLocalProviderError.storage}
        }else{guard r[4] == .null,r[5] == .null,applied.isEmpty else{throw AxisLocalProviderError.storage}}
        let burn=try sql.rows("SELECT attempt_id,account_ref,epoch FROM native_burn WHERE intent_id=?",[.text(i.intentId)])
        if i.action == .bind{guard burn==[[.text(i.attemptId!),.text(i.accountRef!),.int(i.credentialEpoch!)]] else{throw AxisLocalProviderError.storage}}
        else{guard burn.isEmpty else{throw AxisLocalProviderError.storage}}
        return(state,at,r[4],r[5])
    }
    func lookup(_ i:AxisLocalProviderIntent)throws->AxisLocalProviderRecovery{
        try transact(write:false){_ in
            guard let r=try claimRow(i) else{return .unknown}
            if r.0=="committed"{return try .confirmed(AxisLocalProviderReceipt(canonical:str(r.3)),committedAt:num(r.2))}
            if r.0=="rejected"{return try .rejected(rejectedAt:num(r.2))}
            return .unknown
        }
    }
    func pending()throws->[AxisLocalProviderIntent]{
        try transact(write:false){_ in
            let all=try sql.rows("SELECT binding FROM claims WHERE state='claimed' ORDER BY intent_id")
            return try all.map{r in let i=try AxisLocalProviderIntent(canonical:str(r[0]));guard try claimRow(i)?.0=="claimed" else{throw AxisLocalProviderError.storage};return i}
        }
    }
    func authorizeNativeDispatch(_ ticket:AxisLocalProviderClaimTicket,confirmed:Bool)throws->AxisDeepSeekProvisioningAttempt{
        let id=ObjectIdentifier(ticket)
        lock.lock()
        guard !closed,tickets[id]===ticket,ticket.intent.action == .bind,!dispatchAttempted.contains(id) else{lock.unlock();throw AxisLocalProviderError.intentConsumed}
        dispatchAttempted.insert(id);lock.unlock()
        let a=try transact(write:true){now in
            guard tickets[id]===ticket,confirmed else{throw AxisLocalProviderError.consentDenied}
            guard try claimRow(ticket.intent)?.0=="claimed" else{throw AxisLocalProviderError.intentConsumed}
            return try nativeAttempt(ticket.intent,now)
        }
        lock.lock();defer{lock.unlock()};guard !closed,tickets[id]===ticket else{throw AxisLocalProviderError.unavailable}
        authorized.insert(id);return a
    }
    // Drop only this ephemeral authority; durable claim/burn remains unknown.
    func abandon(_ ticket:AxisLocalProviderClaimTicket){
        lock.lock();defer{lock.unlock()};let id=ObjectIdentifier(ticket)
        if tickets[id]===ticket{tickets.removeValue(forKey:id);authorized.remove(id);dispatchAttempted.remove(id)}
    }
    func permitsPending(_ metadata:AxisDeepSeekNativeCredentialMetadata)->Bool{
        (try? transact(write:false){now in
            try tickets.contains{(id,ticket) in
                guard authorized.contains(id),ticket.intent.action == .bind,ticket.intent.attemptId==metadata.attempt.attemptId,
                      try claimRow(ticket.intent)?.0=="claimed" else{return false}
                return try nativeAttempt(ticket.intent,now)==metadata.attempt
            }
        })==true
    }
    private func newAttempt(account:String,mode:String,epoch:Int64,at:Int64)throws->AxisLocalProviderReceipt{
        guard try count("attempts")<128,at<=localMaxTime-300_000 else{throw AxisLocalProviderError.capacity}
        let id=localID(),expires=at+300_000
        try sql.change("INSERT INTO attempts VALUES(?,?,?,?,'pending',?,?)",[.text(id),.text(account),.text(mode),.int(epoch),.int(at),.int(expires)])
        return try AxisLocalProviderReceipt(kind:.attempt,accountRef:account,credentialEpoch:epoch,state:"pending",createdAt:at,terminalTime:expires,attemptId:id,mode:mode)
    }
    private func apply(_ i:AxisLocalProviderIntent,_ now:Int64,_ evidence:AxisDeepSeekNativeCredentialMetadata?)throws->AxisLocalProviderReceipt{
        switch i.action{
        case .begin:
            guard try count("accounts")+num(sql.rows("SELECT count(*) FROM attempts WHERE mode='add' AND state='pending'")[0][0])<64 else{throw AxisLocalProviderError.capacity}
            return try newAttempt(account:"account-"+localID(),mode:"add",epoch:1,at:now)
        case .reauthorize:
            guard let id=i.accountRef,let a=try currentAccount(id),a.1==i.credentialEpoch,["enabled","disabled"].contains(a.0),a.1<localMaxInt else{throw AxisLocalProviderError.stateDenied}
            try sql.change("UPDATE accounts SET state='reauthorizing',updated=? WHERE account_ref=?",[.int(now),.text(id)])
            return try newAttempt(account:id,mode:"reauthorize",epoch:a.1+1,at:now)
        case .cancel:
            guard let id=i.attemptId,let a=try attempt(id),a.0==i.accountRef,a.2==i.credentialEpoch,a.3=="pending" else{throw AxisLocalProviderError.attemptDenied}
            if a.1=="reauthorize"{
                guard let r=try currentAccount(a.0),r.0=="reauthorizing",r.1+1==a.2 else{throw AxisLocalProviderError.stateDenied}
                try sql.change("UPDATE accounts SET state='disabled',updated=? WHERE account_ref=?",[.int(now),.text(a.0)])
            }
            try sql.change("UPDATE attempts SET state='cancelled' WHERE attempt_id=?",[.text(id)])
            return try AxisLocalProviderReceipt(kind:.attempt,accountRef:a.0,credentialEpoch:a.2,state:"cancelled",createdAt:a.4,terminalTime:a.5,attemptId:id,mode:a.1)
        case .disable,.revoke:
            guard let id=i.accountRef,let a=try currentAccount(id),a.1==i.credentialEpoch,a.0 != "revoked",
                  !(i.action == .disable && a.0=="disabled") else{throw AxisLocalProviderError.stateDenied}
            let state=i.action == .disable ? "disabled":"revoked"
            _=try sql.rows("UPDATE attempts SET state='cancelled' WHERE account_ref=? AND state='pending'",[.text(id)])
            try sql.change("UPDATE accounts SET state=?,updated=? WHERE account_ref=?",[.text(state),.int(now),.text(id)])
            return try AxisLocalProviderReceipt(kind:.account,accountRef:id,credentialEpoch:a.1,state:state,createdAt:a.2,terminalTime:now)
        case .bind:
            guard let e=evidence,try nativeAttempt(i,now)==e.attempt,let a=try attempt(i.attemptId!),
                  localMatch("nativecred-"+localUUID,e.credentialRef),
                  try sql.rows("SELECT 1 FROM bindings WHERE native_ref=?",[.text(e.credentialRef)]).isEmpty
            else{throw AxisLocalProviderError.nativeEvidenceDenied}
            let created:Int64
            if a.1=="add"{
                guard try currentAccount(a.0)==nil,try count("accounts")<64 else{throw AxisLocalProviderError.stateDenied}
                try sql.change("INSERT INTO accounts VALUES(?,'enabled',1,?,?)",[.text(a.0),.int(now),.int(now)]);created=now
            }else{
                guard let r=try currentAccount(a.0),r.0=="reauthorizing",r.1+1==a.2 else{throw AxisLocalProviderError.stateDenied}
                try sql.change("UPDATE accounts SET state='enabled',epoch=?,updated=? WHERE account_ref=?",[.int(a.2),.int(now),.text(a.0)]);created=r.2
            }
            try sql.change("INSERT INTO bindings VALUES(?,?,?,?,?)",[.text(a.0),.int(a.2),.text(e.credentialRef),.text(i.attemptId!),.int(e.attempt.authorizationExpiresAt)])
            try sql.change("UPDATE attempts SET state='completed' WHERE attempt_id=?",[.text(i.attemptId!)])
            return try AxisLocalProviderReceipt(kind:.account,accountRef:a.0,credentialEpoch:a.2,state:"enabled",createdAt:created,terminalTime:now)
        }
    }
    func execute(_ ticket:AxisLocalProviderClaimTicket,confirmed:Bool,evidence:AxisDeepSeekNativeCredentialMetadata?=nil)throws->AxisLocalProviderReceipt{
        enum Outcome{case success(AxisLocalProviderReceipt),denial(AxisLocalProviderError)}
        let id=ObjectIdentifier(ticket),i=ticket.intent
        lock.lock()
        guard !closed,tickets.removeValue(forKey:id)===ticket else{lock.unlock();throw AxisLocalProviderError.intentConsumed}
        let was=authorized.remove(id) != nil;dispatchAttempted.remove(id);lock.unlock()
        let outcome:Outcome=try transact(write:true){now in
            guard confirmed else{throw AxisLocalProviderError.consentDenied}
            guard try claimRow(i)?.0=="claimed" else{throw AxisLocalProviderError.intentConsumed}
            guard i.action == .bind ? was && evidence != nil:evidence==nil else{throw AxisLocalProviderError.nativeEvidenceDenied}
            try sql.exec("SAVEPOINT operation")
            do{
                let r=try apply(i,now,evidence);try r.validate(i,committedAt:now)
                try sql.change("INSERT INTO applied VALUES(?,?)",[.text(i.intentId),.int(now)])
                try sql.change("UPDATE claims SET state='committed',terminal_at=?,receipt=? WHERE intent_id=? AND state='claimed'",[.int(now),.text(r.canonical),.text(i.intentId)])
                try sql.exec("RELEASE operation");return .success(r)
            }catch{
                try sql.exec("ROLLBACK TO operation");try sql.exec("RELEASE operation")
                if i.action != .bind,let e=error as? AxisLocalProviderError,[.stateDenied,.attemptDenied,.capacity].contains(e){
                    try sql.change("UPDATE claims SET state='rejected',terminal_at=? WHERE intent_id=? AND state='claimed'",[.int(now),.text(i.intentId)])
                    return .denial(e)
                }
                throw error
            }
        }
        switch outcome{case .success(let r):return r;case .denial(let e):throw e}
    }
    func list()throws->[AxisLocalProviderAccount]{
        try transact(write:false){now in
            let rows=try sql.rows("SELECT account_ref,state,epoch,created,updated FROM accounts ORDER BY created,account_ref")
            return try rows.map{r in
                let id=try str(r[0]),state=try str(r[1]),epoch=try num(r[2]),created=try num(r[3]),updated=try num(r[4])
                guard localMatch("account-"+localUUID,id),localEpoch(epoch),localTime(created),localTime(updated),updated>=created,
                      ["enabled","disabled","reauthorizing","revoked"].contains(state) else{throw AxisLocalProviderError.storage}
                let b=try sql.rows("SELECT expires FROM bindings WHERE account_ref=? AND epoch=?",[.text(id),.int(epoch)])
                guard b.count==1,let exp=try b.first.map({try num($0[0])}),localTime(exp) else{throw AxisLocalProviderError.storage}
                return AxisLocalProviderAccount(accountRef:id,state:state,credentialEpoch:epoch,createdAt:created,updatedAt:updated,
                    authorization:state != "enabled" ? "not_authorized":exp<=now ? "expired":"configured_not_verified")
            }
        }
    }
    private func currentMetadata(_ account:String,_ epoch:Int64,_ now:Int64)throws->AxisDeepSeekNativeCredentialMetadata?{
        guard localMatch("account-"+localUUID,account),localEpoch(epoch),let a=try currentAccount(account),a.0=="enabled",a.1==epoch else{return nil}
        let rows=try sql.rows("SELECT native_ref,attempt_id,expires FROM bindings WHERE account_ref=? AND epoch=?",[.text(account),.int(epoch)])
        guard rows.count==1 else{throw AxisLocalProviderError.storage}
        let r=rows[0],ref=try str(r[0]),aid=try str(r[1]),expires=try num(r[2])
        guard expires>now else{return nil}
        guard let attempt=try attempt(aid),attempt.0==account,attempt.2==epoch,attempt.3=="completed" else{throw AxisLocalProviderError.storage}
        let ns=scope.privateVaultNamespace
        let p=try AxisDeepSeekProvisioningAttempt(attemptId:aid,accountRef:account,ownerId:scope.owner.ownerId,runtimeId:ns.installDigest,
            journalId:ns.registryDigest,credentialEpoch:epoch,attemptExpiresAt:attempt.5,authorizationExpiresAt:expires)
        return try AxisDeepSeekNativeCredentialMetadata(attempt:p,credentialRef:ref)
    }
    // Private native broker policy only, not public DTO/recovery/channel.
    func currentNativeBinding(_ binding:AxisDeepSeekBalanceBinding)->AxisDeepSeekNativeCredentialMetadata?{
        try? transact(write:false){now in
            guard let m=try currentMetadata(binding.accountRef,binding.credentialEpoch,now),try m.binding==binding else{return nil}
            return m
        }
    }
    // Claim+consume a one-use read grant durably BEFORE any native broker call.
    // No amounts, raw provider output or ref in the refresh intent table.
    func consumeRefresh(accountRef:String,credentialEpoch:Int64,intentId:String,confirmed:Bool)throws->AxisDeepSeekNativeCredentialMetadata{
        guard confirmed,localMatch(localUUID,intentId) else{throw AxisLocalProviderError.consentDenied}
        return try transact(write:true){now in
            guard try count("refresh")<512,try sql.rows("SELECT 1 FROM refresh WHERE intent_id=?",[.text(intentId)]).isEmpty,
                  try sql.rows("SELECT 1 FROM claims WHERE intent_id=?",[.text(intentId)]).isEmpty else{throw AxisLocalProviderError.intentConsumed}
            guard let m=try currentMetadata(accountRef,credentialEpoch,now) else{throw AxisLocalProviderError.stateDenied}
            try sql.change("INSERT INTO refresh VALUES(?,?,?,?)",[.text(intentId),.text(accountRef),.int(credentialEpoch),.int(now)]);return m
        }
    }
}
