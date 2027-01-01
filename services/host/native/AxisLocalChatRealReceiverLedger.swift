// Independent real-preview native authority; linked only inside the new
// signed receiver. No test entry, external DB path, Node or existing user DB.
// The receiver's actual XPC event handler owns the only live admission.
import Foundation
import CryptoKit
import SQLite3
import Darwin

enum AxisRealChatLedgerError: Error, Equatable {
    case unavailable, invalid, scope, storage, capacity, state, duplicate, stale
}

private let chatLedgerSource = "real_native_light_guided_resource_preview_receiver"
private let chatScopeKind = "axis/native-local-chat-receiver/real-guided-resource-preview/v1"
private let chatProfile = "light-fixed-chat-v1"
private let chatModel = "qwen2.5-coder:0.5b-instruct-q4_k_m"
private let chatModelDigest = "1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32"
private let chatModelBytes = "491400064"
private let chatActor = "preview-local-owner"
@_silgen_name("axis_real_receiver_guard")
private func receiverGuard(_ admission:UnsafeRawPointer?,_ manifest:UnsafePointer<CChar>,_ phase:Int32)->Int32
private func admitted(_ admission:UnsafeRawPointer?,_ manifest:String,_ phase:Int32)->Bool {
    guard let admission else{return false};return manifest.withCString{receiverGuard(admission,$0,phase)==1}
}

private func chatID() -> String {
    (UUID().uuidString + UUID().uuidString).lowercased().replacingOccurrences(of: "-", with: "")
}
private func chatHex(_ value: String) -> Bool {
    value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
}
private func chatHash(_ bytes: Data) -> String {
    SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
}
private func chatHash(_ value: String) -> String { chatHash(Data(value.utf8)) }
// Mirrors the local C contract, with stricter invisible-direction rejection
// for the human input confirmation screen. Verify byte roundtrip, not
// String's Unicode equivalence, and reject reserved model marker spellings.
private func chatText(_ bytes: Data, prompt: Bool) throws -> String {
    let maxBytes = prompt ? 1024 : 8192, maxUnits = prompt ? 512 : 2000
    guard !bytes.isEmpty, bytes.count <= maxBytes,
          let s = String(data: bytes, encoding: .utf8), Data(s.utf8) == bytes,
          s.utf16.count <= maxUnits, !s.contains("<|"), !s.contains("|>")
    else { throw AxisRealChatLedgerError.invalid }
    var nonspace = false
    for scalar in s.unicodeScalars {
        let c = scalar.value
        if (c < 32 && c != 9 && c != 10 && c != 13) ||
            (127...159).contains(c) || (0x202a...0x202e).contains(c) ||
            (0x2066...0x2069).contains(c) || c == 0xfeff ||
            (prompt && (c == 13 || c == 0x061c || c == 0x200b || c == 0x200e ||
                        c == 0x200f || (0x2060...0x206f).contains(c))) {
            throw AxisRealChatLedgerError.invalid
        }
        let space = c == 9 || c == 10 || c == 13 || c == 32 || c == 0xa0 || c == 0x1680 ||
            (0x2000...0x200a).contains(c) || c == 0x2028 || c == 0x2029 ||
            c == 0x202f || c == 0x205f || c == 0x3000
        if !space { nonspace = true }
    }
    guard nonspace else { throw AxisRealChatLedgerError.invalid }
    return s
}

struct AxisRealChatScope: Equatable {
    let runtime: String, journal: String, project: String, session: String, manifest: String
    fileprivate init(runtime: String, journal: String, project: String, session: String, manifest: String) throws {
        let ids = [runtime,journal,project,session]
        guard ids.allSatisfy(chatHex), Set(ids).count == ids.count, chatHex(manifest) else { throw AxisRealChatLedgerError.scope }
        self.runtime=runtime; self.journal=journal; self.project=project; self.session=session; self.manifest=manifest
    }
    fileprivate var values: [String] { [runtime,journal,project,session,manifest] }
}
struct AxisRealChatBinding: Equatable {
    let scope: AxisRealChatScope, instance: String, request: String, approval: String, inputDigest: String
    fileprivate init(scope: AxisRealChatScope, instance: String, request: String, approval: String, inputDigest: String) throws {
        guard [instance,request,approval,inputDigest].allSatisfy(chatHex), request != approval else { throw AxisRealChatLedgerError.scope }
        self.scope=scope; self.instance=instance; self.request=request; self.approval=approval; self.inputDigest=inputDigest
    }
    var digest: String { chatHash(canonical) }
    fileprivate var canonical: String {
        ([chatScopeKind]+scope.values+[chatActor,"llama-cpp-local",chatProfile,chatModel,chatModelDigest,
           chatModelBytes,instance,request,approval,inputDigest]).joined(separator:"\n")
    }
}
enum AxisRealChatDecision { case approve, reject }
enum AxisRealChatState: String {
    case prepared, claimed, dispatchCommitted="dispatch_committed", completed, unknown, notDispatched="not_dispatched"
    fileprivate var terminal: Bool { self == .completed || self == .unknown || self == .notDispatched }
}
final class AxisRealChatClaimTicket {
    let binding: AxisRealChatBinding, nonce: String
    fileprivate init(binding: AxisRealChatBinding, nonce: String) { self.binding=binding; self.nonce=nonce }
}
struct AxisRealChatDispatch {
    let binding: AxisRealChatBinding, nonce: String, prompt: Data
    fileprivate init(binding: AxisRealChatBinding, nonce: String, prompt: Data) { self.binding=binding; self.nonce=nonce; self.prompt=prompt }
}
struct AxisRealChatResult {
    enum End: String { case eog, length }
    let bindingDigest: String, nonce: String, end: End, generated: Int, output: Data, outputUTF16: Int, outputDigest: String
}
struct AxisRealChatMessage: Equatable { let role: String, text: String }
struct AxisRealChatSnapshot: Equatable {
    let source: String, state: AxisRealChatState, reason: String
    let user: AxisRealChatMessage?, assistant: AxisRealChatMessage?
    let terminalEvent: Int64?, outputDigest: String?
}

private struct ChatFileID: Equatable {
    let dev: dev_t, ino: ino_t
    var value: String { "\(dev):\(ino)" }
}
private func chatFileID(_ s: stat, directory: Bool) throws -> ChatFileID {
    guard s.st_uid == getuid(), (s.st_mode & S_IFMT) == (directory ? S_IFDIR : S_IFREG),
          s.st_mode & 0o777 == (directory ? 0o700 : 0o600), directory || s.st_nlink == 1
    else { throw AxisRealChatLedgerError.storage }
    return ChatFileID(dev: s.st_dev, ino: s.st_ino)
}
private func chatFileID(_ fd: Int32, directory: Bool) throws -> ChatFileID {
    var s=stat(); guard fstat(fd,&s)==0 else { throw AxisRealChatLedgerError.storage }
    return try chatFileID(s,directory:directory)
}
private func chatFileID(_ path: String, directory: Bool) throws -> ChatFileID {
    var s=stat(); guard lstat(path,&s)==0 else { throw AxisRealChatLedgerError.storage }
    return try chatFileID(s,directory:directory)
}
private final class ChatDirectory {
    let path: String, fd: Int32, lockFD: Int32, fileFD: Int32
    let dirID: ChatFileID, lockID: ChatFileID, fileID: ChatFileID
    var dbPath: String { path + "/chat.sqlite" }
    init(_ supplied:String, create:Bool) throws {
        // Fixed exact real-preview receiver container only; never a fixture,
        // temp parent or caller-selected user path.
        guard supplied.hasSuffix("/Library/Containers/com.axis.local.chatRealPreview.guided.resource.receiver/Data/axis-real-guided-resource-chat-single-v1"),
              let canonical=realpath(supplied,nil) else{throw AxisRealChatLedgerError.scope}
        defer { free(canonical) }
        guard String(cString:canonical)==supplied else { throw AxisRealChatLedgerError.scope }
        path=supplied
        let d=open(supplied,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard d>=0 else { throw AxisRealChatLedgerError.storage }
        var l:Int32 = -1, f:Int32 = -1
        do {
            let dir=try chatFileID(d,directory:true)
            let createFlags:Int32 = create ? O_CREAT|O_EXCL : 0
            l=openat(d,"owner.lock",O_RDWR|O_NOFOLLOW|O_CLOEXEC|createFlags,0o600)
            guard l>=0 else { throw AxisRealChatLedgerError.storage }
            let lock=try chatFileID(l,directory:false)
            guard flock(l,LOCK_EX|LOCK_NB)==0 else { throw AxisRealChatLedgerError.state }
            let names=try Set(FileManager.default.contentsOfDirectory(atPath:supplied))
            guard create ? names == ["owner.lock"] : (names == ["owner.lock","chat.sqlite"] || names == ["owner.lock","chat.sqlite","chat.sqlite-journal"]) else { throw AxisRealChatLedgerError.storage }
            if !create && names.contains("chat.sqlite-journal") {
                _=try chatFileID(supplied+"/chat.sqlite-journal",directory:false)
            }
            f=openat(d,"chat.sqlite",O_RDWR|O_NOFOLLOW|O_CLOEXEC|createFlags,0o600)
            guard f>=0 else { throw AxisRealChatLedgerError.storage }
            let file=try chatFileID(f,directory:false)
            guard dir == (try chatFileID(supplied,directory:true)),
                  lock == (try chatFileID(supplied+"/owner.lock",directory:false)),
                  file == (try chatFileID(supplied+"/chat.sqlite",directory:false)),
                  !create || fsync(d)==0 else { throw AxisRealChatLedgerError.storage }
            fd=d; lockFD=l; fileFD=f; dirID=dir;lockID=lock;fileID=file
        } catch {
            if f>=0 { Darwin.close(f) }; if l>=0 { Darwin.close(l) }; Darwin.close(d); throw error
        }
    }
    deinit { Darwin.close(fileFD); Darwin.close(lockFD); Darwin.close(fd) }
    func check() throws {
        guard dirID == (try chatFileID(fd,directory:true)), dirID == (try chatFileID(path,directory:true)),
              lockID == (try chatFileID(lockFD,directory:false)), lockID == (try chatFileID(path+"/owner.lock",directory:false)),
              fileID == (try chatFileID(fileFD,directory:false)), fileID == (try chatFileID(dbPath,directory:false))
        else { throw AxisRealChatLedgerError.storage }
    }
}

private typealias ChatRow = [String?]
private let chatTransient=unsafeBitCast(-1,to:sqlite3_destructor_type.self)
private final class ChatSQL {
    let db: OpaquePointer
    init(_ path:String) throws {
        var p:OpaquePointer?
        guard sqlite3_open_v2(path,&p,SQLITE_OPEN_READWRITE|SQLITE_OPEN_FULLMUTEX,nil)==SQLITE_OK,let p
        else { if let p { sqlite3_close(p) }; throw AxisRealChatLedgerError.storage }
        db=p
    }
    deinit { sqlite3_close_v2(db) }
    func exec(_ text:String) throws {
        guard sqlite3_exec(db,text,nil,nil,nil)==SQLITE_OK else { throw AxisRealChatLedgerError.storage }
    }
    func rows(_ text:String,_ vals:[String?]=[]) throws -> [ChatRow] {
        var s:OpaquePointer?
        guard sqlite3_prepare_v2(db,text,-1,&s,nil)==SQLITE_OK,let s else { throw AxisRealChatLedgerError.storage }
        defer { sqlite3_finalize(s) }
        guard sqlite3_bind_parameter_count(s)==Int32(vals.count) else { throw AxisRealChatLedgerError.storage }
        for (i,v) in vals.enumerated() {
            let rc=v.map { sqlite3_bind_text(s,Int32(i+1),$0,-1,chatTransient) } ?? sqlite3_bind_null(s,Int32(i+1))
            guard rc==SQLITE_OK else { throw AxisRealChatLedgerError.storage }
        }
        var result=[ChatRow]()
        while true {
            let rc=sqlite3_step(s)
            if rc==SQLITE_DONE { return result }
            guard rc==SQLITE_ROW,result.count<2048 else { throw AxisRealChatLedgerError.storage }
            var row=ChatRow()
            for i in 0..<sqlite3_column_count(s) {
                switch sqlite3_column_type(s,i) {
                case SQLITE_NULL: row.append(nil)
                case SQLITE_INTEGER: row.append(String(sqlite3_column_int64(s,i)))
                case SQLITE_TEXT:
                    guard let p=sqlite3_column_text(s,i),sqlite3_column_bytes(s,i)<=8192,
                          let v=String(bytes:UnsafeBufferPointer(start:p,count:Int(sqlite3_column_bytes(s,i))),encoding:.utf8),
                          !v.utf8.contains(0) else { throw AxisRealChatLedgerError.storage }
                    row.append(v)
                default:throw AxisRealChatLedgerError.storage
                }
            }
            result.append(row)
        }
    }
    func change(_ text:String,_ vals:[String?]=[]) throws {
        _=try rows(text,vals)
        guard sqlite3_changes(db)==1 else { throw AxisRealChatLedgerError.storage }
    }
}
private let chatSchema = [
    "CREATE TABLE meta(kind TEXT PRIMARY KEY,source TEXT NOT NULL,runtime TEXT NOT NULL,journal TEXT NOT NULL,project TEXT NOT NULL,session TEXT NOT NULL,manifest TEXT NOT NULL,dir_id TEXT NOT NULL,file_id TEXT NOT NULL) STRICT",
    "CREATE TABLE requests(request TEXT PRIMARY KEY,approval TEXT NOT NULL UNIQUE,instance TEXT NOT NULL,binding TEXT NOT NULL,input_sha TEXT NOT NULL,decision TEXT NOT NULL CHECK(decision IN('approve','reject')),nonce TEXT UNIQUE,state TEXT NOT NULL CHECK(state IN('prepared','claimed','dispatch_committed','completed','unknown','not_dispatched')),reason TEXT NOT NULL) STRICT",
    "CREATE TABLE messages(seq INTEGER PRIMARY KEY,request TEXT NOT NULL REFERENCES requests(request),role TEXT NOT NULL CHECK(role IN('user','assistant')),body TEXT NOT NULL,UNIQUE(request,role)) STRICT",
    "CREATE TABLE events(seq INTEGER PRIMARY KEY,request TEXT NOT NULL REFERENCES requests(request),kind TEXT NOT NULL,source TEXT NOT NULL,UNIQUE(request,kind)) STRICT",
    "CREATE TABLE receipts(request TEXT PRIMARY KEY REFERENCES requests(request),state TEXT NOT NULL CHECK(state IN('completed','unknown','not_dispatched')),nonce TEXT,event_seq INTEGER NOT NULL UNIQUE REFERENCES events(seq),message_seq INTEGER UNIQUE REFERENCES messages(seq),end TEXT,generated INTEGER,output_digest TEXT,CHECK((state='completed' AND nonce IS NOT NULL AND message_seq IS NOT NULL AND end IN('eog','length') AND generated BETWEEN 1 AND 128 AND output_digest IS NOT NULL) OR (state!='completed' AND message_seq IS NULL AND end IS NULL AND generated IS NULL AND output_digest IS NULL))) STRICT"
]

/// One independently signed preview session, never a general product factory.
/// Existing storage is recovery-only; it is not a second execution opportunity.
private final class AxisLocalChatRealReceiverLedger {
    let scope:AxisRealChatScope, instance:String
    static func openTrusted(_ admission:UnsafeRawPointer,manifest:String)throws->AxisLocalChatRealReceiverLedger {
        guard chatHex(manifest),admitted(admission,manifest,1) else{throw AxisRealChatLedgerError.unavailable}
        let home=NSHomeDirectory()
        guard home.hasSuffix("/Library/Containers/com.axis.local.chatRealPreview.guided.resource.receiver/Data"),let actual=realpath(home,nil) else{throw AxisRealChatLedgerError.scope}
        defer{free(actual)};guard String(cString:actual)==home else{throw AxisRealChatLedgerError.scope}
        let parent=open(home,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard parent>=0 else{throw AxisRealChatLedgerError.storage};defer{Darwin.close(parent)}
        var opened=stat(),onPath=stat()
        guard fstat(parent,&opened)==0,lstat(home,&onPath)==0,opened.st_dev==onPath.st_dev,opened.st_ino==onPath.st_ino,opened.st_uid==getuid() else{throw AxisRealChatLedgerError.scope}
        let folder=home+"/axis-real-guided-resource-chat-single-v1"
        let created=mkdirat(parent,"axis-real-guided-resource-chat-single-v1",0o700)==0
        if !created && errno != EEXIST {throw AxisRealChatLedgerError.storage}
        if created && fsync(parent) != 0 {throw AxisRealChatLedgerError.storage}
        let ledger=try AxisLocalChatRealReceiverLedger(directory:folder,create:created,manifest:manifest)
        // Recover a previously burned dispatch as unknown, but never issue
        // another ticket in this one-shot preview identity / persistent DB.
        guard created else{throw AxisRealChatLedgerError.duplicate}
        return ledger
    }
    private let directory: ChatDirectory, sql: ChatSQL
    private let lock=NSLock()
    private var active=[ObjectIdentifier:AxisRealChatClaimTicket]()
    private var burnAttempts=Set<ObjectIdentifier>()
    private init(directory path:String,create:Bool,manifest:String) throws {
        guard chatHex(manifest) else { throw AxisRealChatLedgerError.scope }
        let root=try ChatDirectory(path,create:create), db=try ChatSQL(root.dbPath)
        directory=root; sql=db; instance=chatID()
        try root.check()
        try db.exec("PRAGMA foreign_keys=ON; PRAGMA trusted_schema=OFF; PRAGMA synchronous=FULL; PRAGMA journal_mode=DELETE; PRAGMA temp_store=MEMORY")
        guard try db.rows("PRAGMA foreign_keys")==[["1"]],
              try db.rows("PRAGMA synchronous")==[["2"]],
              try db.rows("PRAGMA journal_mode")==[["delete"]]
        else { throw AxisRealChatLedgerError.storage }
        if create {
            let newScope=try AxisRealChatScope(runtime:chatID(),journal:chatID(),project:chatID(),session:chatID(),manifest:manifest)
            scope=newScope
            try db.exec("BEGIN IMMEDIATE")
            do {
                for s in chatSchema { try db.exec(s) }
                try db.change("INSERT INTO meta VALUES(?,?,?,?,?,?,?,?,?)",[chatScopeKind,chatLedgerSource]+newScope.values+[root.dirID.value,root.fileID.value])
                try db.exec("COMMIT")
                guard fsync(root.fd)==0 else { throw AxisRealChatLedgerError.storage }
            } catch { try? db.exec("ROLLBACK"); throw error }
        } else {
            let schema=try db.rows("SELECT sql FROM sqlite_master WHERE sql IS NOT NULL")
            guard schema.count==chatSchema.count,Set(schema.compactMap{$0.first ?? nil})==Set(chatSchema),
                  try db.rows("PRAGMA foreign_key_check").isEmpty,
                  try db.rows("PRAGMA integrity_check")==[["ok"]]
            else { throw AxisRealChatLedgerError.storage }
            let m=try db.rows("SELECT * FROM meta")
            guard m.count==1,m[0].count==9,m[0][0]==chatScopeKind,m[0][1]==chatLedgerSource,
                  m[0][6]==manifest,m[0][7]==root.dirID.value,m[0][8]==root.fileID.value,
                  let r=m[0][2],let j=m[0][3],let p=m[0][4],let s=m[0][5] else { throw AxisRealChatLedgerError.scope }
            scope=try AxisRealChatScope(runtime:r,journal:j,project:p,session:s,manifest:manifest)
            try transaction {
                for row in try db.rows("SELECT request,state,nonce FROM requests WHERE state IN('prepared','claimed','dispatch_committed')") {
                    guard let request=row[0],let raw=row[1],let state=AxisRealChatState(rawValue:raw) else { throw AxisRealChatLedgerError.storage }
                    try terminal(request,from:state,to:state == .dispatchCommitted ? .unknown : .notDispatched,
                                 reason:"reopened",nonce:row[2],result:nil)
                }
            }
        }
    }
    private func transaction<T>(authority:(() throws -> Void)?=nil,_ body:() throws -> T) throws -> T {
        lock.lock();defer { lock.unlock() }
        try authority?()
        try directory.check()
        try sql.exec("BEGIN IMMEDIATE")
        do {
            let current=try sql.rows("SELECT * FROM meta")
            guard current==[[chatScopeKind,chatLedgerSource]+scope.values+[directory.dirID.value,directory.fileID.value]] else { throw AxisRealChatLedgerError.scope }
            let value=try body()
            try authority?()
            try directory.check()
            try authority?()
            try sql.exec("COMMIT")
            return value
        } catch { try? sql.exec("ROLLBACK"); throw error }
    }
    func prepare(_ prompt:Data) throws -> AxisRealChatBinding {
        _=try chatText(prompt,prompt:true)
        return try AxisRealChatBinding(scope:scope,instance:instance,request:chatID(),approval:chatID(),inputDigest:chatHash(prompt))
    }
    private func check(_ b:AxisRealChatBinding, current:Bool=true) throws {
        guard b.scope==scope, !current || b.instance==instance else { throw AxisRealChatLedgerError.scope }
    }
    private func record(_ b:AxisRealChatBinding) throws -> ChatRow {
        try check(b,current:false)
        let rows=try sql.rows("SELECT approval,instance,binding,input_sha,decision,nonce,state,reason FROM requests WHERE request=?",[b.request])
        guard rows.count==1,rows[0][0]==b.approval,rows[0][1]==b.instance,rows[0][2]==b.digest,rows[0][3]==b.inputDigest else { throw AxisRealChatLedgerError.scope }
        return rows[0]
    }
    private func event(_ req:String,_ kind:String) throws -> String {
        try sql.change("INSERT INTO events(request,kind,source) VALUES(?,?,?)",[req,kind,chatLedgerSource])
        return String(sqlite3_last_insert_rowid(sql.db))
    }
    private func message(_ req:String,_ role:String,_ text:String) throws -> String {
        try sql.change("INSERT INTO messages(request,role,body) VALUES(?,?,?)",[req,role,text])
        return String(sqlite3_last_insert_rowid(sql.db))
    }
    func decide(_ b:AxisRealChatBinding,_ decision:AxisRealChatDecision,prompt:Data,authority:@escaping ()throws->Void) throws -> AxisRealChatSnapshot {
        try check(b)
        let text=try chatText(prompt,prompt:true)
        guard chatHash(prompt)==b.inputDigest else { throw AxisRealChatLedgerError.scope }
        return try transaction(authority:authority) {
            guard try sql.rows("SELECT request FROM requests WHERE request=? OR approval=?",[b.request,b.approval]).isEmpty else { throw AxisRealChatLedgerError.duplicate }
            guard let count=try sql.rows("SELECT count(*) FROM requests").first?.first ?? nil,let n=Int(count),n<128,
                  try sql.rows("SELECT request FROM requests WHERE state IN('prepared','claimed','dispatch_committed')").isEmpty else { throw AxisRealChatLedgerError.capacity }
            try sql.change("INSERT INTO requests VALUES(?,?,?,?,?,?,NULL,'prepared','explicit_native_owner_decision')",[b.request,b.approval,b.instance,b.digest,b.inputDigest,decision == .approve ? "approve" : "reject"])
            if decision == .approve { _=try message(b.request,"user",text);_=try event(b.request,"approved") }
            else { try terminal(b.request,from:.prepared,to:.notDispatched,reason:"rejected",nonce:nil,result:nil) }
            return try snapshotInTransaction(b)
        }
    }
    func claim(_ b:AxisRealChatBinding,authority:@escaping ()throws->Void) throws -> AxisRealChatClaimTicket {
        try check(b)
        return try transaction(authority:authority) {
            let row=try record(b)
            guard row[4]=="approve",row[5]==nil,row[6]==AxisRealChatState.prepared.rawValue else { throw AxisRealChatLedgerError.state }
            let ticket=AxisRealChatClaimTicket(binding:b,nonce:chatID())
            try sql.change("UPDATE requests SET nonce=?, state='claimed',reason='claimed' WHERE request=? AND state='prepared'",[ticket.nonce,b.request])
            _=try event(b.request,"claimed")
            // If COMMIT fails this object is unreachable to callers; SQL and
            // identity checks also prevent a subsequent dispatch.
            active[ObjectIdentifier(ticket)]=ticket
            return ticket
        }
    }
    func burnRun(_ ticket:AxisRealChatClaimTicket,authority:@escaping ()throws->Void) throws -> AxisRealChatDispatch {
        try check(ticket.binding)
        return try transaction(authority:authority) {
            let b=ticket.binding,row=try record(b)
            let owner=ObjectIdentifier(ticket)
            guard active[owner]===ticket,row[5]==ticket.nonce,row[6]=="claimed",!burnAttempts.contains(owner) else { throw AxisRealChatLedgerError.stale }
            // No second attempt at issuing the dispatch even if persistence
            // fails. Caller sees no grant; cancellation/reopen reconciles.
            burnAttempts.insert(owner)
            guard let prompt=(try sql.rows("SELECT body FROM messages WHERE request=? AND role='user'",[b.request])).first?.first ?? nil,
                  chatHash(prompt)==b.inputDigest else { throw AxisRealChatLedgerError.storage }
            _=try chatText(Data(prompt.utf8),prompt:true)
            try sql.change("UPDATE requests SET state='dispatch_committed',reason='burned' WHERE request=? AND state='claimed' AND nonce=?",[b.request,ticket.nonce])
            _=try event(b.request,"dispatch_committed")
            return AxisRealChatDispatch(binding:b,nonce:ticket.nonce,prompt:Data(prompt.utf8))
        }
    }
    func settleVerified(_ ticket:AxisRealChatClaimTicket,_ result:AxisRealChatResult,authority:@escaping ()throws->Void) throws -> AxisRealChatSnapshot {
        try check(ticket.binding)
        return try transaction(authority:authority) {
            let b=ticket.binding,row=try record(b)
            guard active[ObjectIdentifier(ticket)]===ticket,row[5]==ticket.nonce,row[6]=="dispatch_committed",
                  result.bindingDigest==b.digest,result.nonce==ticket.nonce else { throw AxisRealChatLedgerError.stale }
            let valid=(try? chatText(result.output,prompt:false)) != nil && result.generated>0 &&
                (result.end == .eog ? result.generated<128 : result.generated==128) &&
                result.outputUTF16 == (String(data:result.output,encoding:.utf8)?.utf16.count ?? -1) &&
                chatHash(result.output)==result.outputDigest
            // Consume before attempting durable terminal publication. If the
            // transaction is uncertain, no replacement result may be chosen;
            // recovery/cancel finishes the burned dispatch as unknown.
            active.removeValue(forKey:ObjectIdentifier(ticket))
            burnAttempts.remove(ObjectIdentifier(ticket))
            try terminal(b.request,from:.dispatchCommitted,to:valid ? .completed : .unknown,
                         reason:valid ? "native_light_result" : "receipt_unconfirmed",nonce:ticket.nonce,result:valid ? result : nil)
            return try snapshotInTransaction(b)
        }
    }
    func cancel(_ b:AxisRealChatBinding) throws -> AxisRealChatSnapshot {
        try check(b)
        return try transaction {
            let row=try record(b)
            guard let raw=row[6],let state=AxisRealChatState(rawValue:raw) else { throw AxisRealChatLedgerError.storage }
            if !state.terminal {
                try terminal(b.request,from:state,to:state == .dispatchCommitted ? .unknown : .notDispatched,reason:"cancelled",nonce:row[5],result:nil)
                for (id,ticket) in active where ticket.binding==b { burnAttempts.remove(id) }
                active=active.filter { $0.value.binding != b }
            }
            return try snapshotInTransaction(b)
        }
    }
    private func terminal(_ request:String,from:AxisRealChatState,to:AxisRealChatState,reason:String,nonce:String?,result:AxisRealChatResult?) throws {
        guard !from.terminal,to.terminal,(to == .completed)==(result != nil) else { throw AxisRealChatLedgerError.state }
        try sql.change("UPDATE requests SET state=?,reason=? WHERE request=? AND state=?",[to.rawValue,reason,request,from.rawValue])
        var msg:String?=nil
        if let result { msg=try message(request,"assistant",chatText(result.output,prompt:false)) }
        let ev=try event(request,"terminal")
        try sql.change("INSERT INTO receipts VALUES(?,?,?,?,?,?,?,?)",[request,to.rawValue,nonce,ev,msg,result?.end.rawValue,result.map{String($0.generated)},result?.outputDigest])
    }
    func snapshot(_ b:AxisRealChatBinding) throws -> AxisRealChatSnapshot {
        try transaction { try snapshotInTransaction(b) }
    }
    private func snapshotInTransaction(_ b:AxisRealChatBinding) throws -> AxisRealChatSnapshot {
        let r=try record(b)
        guard let raw=r[6],let state=AxisRealChatState(rawValue:raw),let reason=r[7] else { throw AxisRealChatLedgerError.storage }
        let messages=try sql.rows("SELECT seq,role,body FROM messages WHERE request=?", [b.request])
        let u=messages.first{$0[1]=="user"}, a=messages.first{$0[1]=="assistant"}
        guard messages.count==(u==nil ? 0 : 1)+(a==nil ? 0 : 1),(u != nil)==(r[4]=="approve"),
              u==nil || u?[2].map({chatHash($0)})==b.inputDigest else { throw AxisRealChatLedgerError.storage }
        if let text=u?[2] { _=try chatText(Data(text.utf8),prompt:true) }
        let hasNonce=r[5] != nil, dispatched=state == .dispatchCommitted || state == .completed || state == .unknown
        guard r[5] == nil || chatHex(r[5]!),
              state != .prepared || !hasNonce, state != .claimed || hasNonce,
              !dispatched || hasNonce, r[4] != "reject" || (state == .notDispatched && !hasNonce)
        else { throw AxisRealChatLedgerError.storage }
        var expectedKinds=Set<String>()
        if u != nil { expectedKinds.insert("approved") }
        if hasNonce { expectedKinds.insert("claimed") }
        if dispatched { expectedKinds.insert("dispatch_committed") }
        if state.terminal { expectedKinds.insert("terminal") }
        let events=try sql.rows("SELECT seq,kind,source FROM events WHERE request=?",[b.request])
        guard events.allSatisfy({$0[2]==chatLedgerSource}),events.count==expectedKinds.count,
              Set(events.compactMap{$0[1]})==expectedKinds else { throw AxisRealChatLedgerError.storage }
        let receipts=try sql.rows("SELECT state,nonce,event_seq,message_seq,end,generated,output_digest FROM receipts WHERE request=?",[b.request])
        guard receipts.count==(state.terminal ? 1:0) else { throw AxisRealChatLedgerError.storage }
        let q=receipts.first
        if let q {
            guard q[0]==state.rawValue,q[1]==r[5],events.contains(where:{$0[0]==q[2]&&$0[1]=="terminal"}) else { throw AxisRealChatLedgerError.storage }
        }
        if state == .completed {
            guard let q,let a,let body=a[2],q[3]==a[0],q[6]==chatHash(body),
                  let generated=q[5].flatMap(Int.init),generated>0,
                  q[4]=="eog" ? generated<128 : q[4]=="length" && generated==128 else { throw AxisRealChatLedgerError.storage }
            _=try chatText(Data(body.utf8),prompt:false)
        } else { guard a==nil else { throw AxisRealChatLedgerError.storage } }
        return AxisRealChatSnapshot(source:chatLedgerSource,state:state,reason:reason,user:u?[2].map{AxisRealChatMessage(role:"user",text:$0)},
          assistant:a?[2].map{AxisRealChatMessage(role:"assistant",text:$0)},terminalEvent:q?[2].flatMap(Int64.init),outputDigest:q?[6])
    }
}

private final class RealLease {
    let admission:UnsafeRawPointer, manifest:String, ledger:AxisLocalChatRealReceiverLedger
    let binding:AxisRealChatBinding,ticket:AxisRealChatClaimTicket
    var finished=false
    init(admission:UnsafeRawPointer,manifest:String,prompt:Data)throws {
        self.admission=admission;self.manifest=manifest
        guard admitted(admission,manifest,1) else{throw AxisRealChatLedgerError.unavailable}
        ledger=try AxisLocalChatRealReceiverLedger.openTrusted(admission,manifest:manifest)
        binding=try ledger.prepare(prompt)
        let gate={guard admitted(admission,manifest,1) else{throw AxisRealChatLedgerError.unavailable}}
        _=try ledger.decide(binding,.approve,prompt:prompt,authority:gate)
        ticket=try ledger.claim(binding,authority:gate)
    }
    func cancel(){if !finished{_=try? ledger.cancel(binding);finished=true}}
}
private func exactHex(_ p:UnsafePointer<CChar>?)->String?{
    guard let p,strnlen(p,65)==64,let text=String(validatingUTF8:p),chatHex(text) else{return nil};return text
}
private func copyHex(_ s:String,_ p:UnsafeMutablePointer<CChar>){for (i,b) in s.utf8.enumerated(){p[i]=CChar(bitPattern:b)};p[s.utf8.count]=0}
@_cdecl("axis_real_ledger_begin")
func axisRealLedgerBegin(_ admission:UnsafeRawPointer?,_ manifest:UnsafePointer<CChar>?,_ prompt:UnsafePointer<UInt8>?,_ length:Int,
    _ nonce:UnsafeMutablePointer<CChar>?,_ binding:UnsafeMutablePointer<CChar>?,_ input:UnsafeMutablePointer<CChar>?)->UnsafeMutableRawPointer? {
    guard let admission,let manifest=exactHex(manifest),admitted(admission,manifest,1),let prompt,length>0,length<=1024,let nonce,let binding,let input,
          let lease=try? RealLease(admission:admission,manifest:manifest,prompt:Data(bytes:prompt,count:length)) else{return nil}
    copyHex(lease.ticket.nonce,nonce);copyHex(lease.binding.digest,binding);copyHex(lease.binding.inputDigest,input)
    return Unmanaged.passRetained(lease).toOpaque()
}
@_cdecl("axis_real_ledger_burn")
func axisRealLedgerBurn(_ admission:UnsafeRawPointer?,_ manifestRaw:UnsafePointer<CChar>?,_ raw:UnsafeMutableRawPointer?,_ output:UnsafeMutablePointer<UInt8>?,_ capacity:Int)->Int {
    guard let admission,let manifest=exactHex(manifestRaw),admitted(admission,manifest,2),let raw,let output,capacity>=1024 else{return 0}
    let lease=Unmanaged<RealLease>.fromOpaque(raw).takeUnretainedValue()
    guard !lease.finished,lease.admission==admission,lease.manifest==manifest,let dispatch=try? lease.ledger.burnRun(lease.ticket,authority:{guard admitted(admission,manifest,2) else{throw AxisRealChatLedgerError.unavailable}}),dispatch.prompt.count<=capacity else{return 0}
    dispatch.prompt.copyBytes(to:output,count:dispatch.prompt.count);return dispatch.prompt.count
}
@_cdecl("axis_real_ledger_settle")
func axisRealLedgerSettle(_ admission:UnsafeRawPointer?,_ manifestRaw:UnsafePointer<CChar>?,_ raw:UnsafeMutableRawPointer?,_ bytes:UnsafePointer<UInt8>?,_ count:Int,_ digest:UnsafePointer<CChar>?,_ generated:Int,_ units:Int,_ end:Int32)->Int32 {
    guard let admission,let manifest=exactHex(manifestRaw),admitted(admission,manifest,3),let raw,let bytes,count>0,count<=8192,let digest=exactHex(digest),generated>0,generated<=128,units>0,units<=2000,end==1||end==2 else{return 0}
    let lease=Unmanaged<RealLease>.fromOpaque(raw).takeUnretainedValue(),output=Data(bytes:bytes,count:count)
    guard !lease.finished,lease.admission==admission,lease.manifest==manifest,chatHash(output)==digest else{return 0}
    let result=AxisRealChatResult(bindingDigest:lease.binding.digest,nonce:lease.ticket.nonce,end:end==1 ? .eog:.length,generated:generated,output:output,outputUTF16:units,outputDigest:digest)
    guard let done=try? lease.ledger.settleVerified(lease.ticket,result,authority:{guard admitted(admission,manifest,3) else{throw AxisRealChatLedgerError.unavailable}}),done.state == .completed,
      let read=try? lease.ledger.snapshot(lease.binding),done==read,read.source==chatLedgerSource,
      let body=read.assistant?.text,Data(body.utf8)==output,read.outputDigest==digest,read.terminalEvent != nil else{return 0}
    lease.finished=true;return 1
}
@_cdecl("axis_real_ledger_close")
func axisRealLedgerClose(_ admission:UnsafeRawPointer?,_ manifestRaw:UnsafePointer<CChar>?,_ raw:UnsafeMutableRawPointer?){
    guard let admission,let manifest=exactHex(manifestRaw),admitted(admission,manifest,4),let raw else{return}
    let handle=Unmanaged<RealLease>.fromOpaque(raw),lease=handle.takeUnretainedValue()
    guard lease.admission==admission,lease.manifest==manifest else{return}
    let owned=handle.takeRetainedValue();owned.cancel()
}
