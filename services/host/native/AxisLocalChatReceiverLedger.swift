// Independent native local-chat preview authority. Current executable path
// is synthetic test-only; no production factory, XPC, Node, model or user DB.
// Private files detect ordinary replacement, not a hostile process of same UID.
import Foundation
import CryptoKit
import SQLite3
import Darwin

enum AxisLocalChatLedgerError: Error, Equatable {
    case unavailable, invalid, scope, storage, capacity, state, duplicate, stale
}

private let chatLedgerSource = "synthetic_native_chat_receiver"
private let chatScopeKind = "axis/native-local-chat-receiver/synthetic/v1"
private let chatProfile = "light-fixed-chat-v1"
private let chatModel = "qwen2.5-coder:0.5b-instruct-q4_k_m"
private let chatModelDigest = "1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32"
private let chatModelBytes = "491400064"
private let chatActor = "preview-local-owner"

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
    else { throw AxisLocalChatLedgerError.invalid }
    var nonspace = false
    for scalar in s.unicodeScalars {
        let c = scalar.value
        if (c < 32 && c != 9 && c != 10 && c != 13) ||
            (127...159).contains(c) || (0x202a...0x202e).contains(c) ||
            (0x2066...0x2069).contains(c) || c == 0xfeff ||
            (prompt && (c == 13 || c == 0x061c || c == 0x200b || c == 0x200e ||
                        c == 0x200f || (0x2060...0x206f).contains(c))) {
            throw AxisLocalChatLedgerError.invalid
        }
        let space = c == 9 || c == 10 || c == 13 || c == 32 || c == 0xa0 || c == 0x1680 ||
            (0x2000...0x200a).contains(c) || c == 0x2028 || c == 0x2029 ||
            c == 0x202f || c == 0x205f || c == 0x3000
        if !space { nonspace = true }
    }
    guard nonspace else { throw AxisLocalChatLedgerError.invalid }
    return s
}

struct AxisNativeChatScope: Equatable {
    let runtime: String, journal: String, project: String, session: String, manifest: String
    fileprivate init(runtime: String, journal: String, project: String, session: String, manifest: String) throws {
        let ids = [runtime,journal,project,session]
        guard ids.allSatisfy(chatHex), Set(ids).count == ids.count, chatHex(manifest) else { throw AxisLocalChatLedgerError.scope }
        self.runtime=runtime; self.journal=journal; self.project=project; self.session=session; self.manifest=manifest
    }
    fileprivate var values: [String] { [runtime,journal,project,session,manifest] }
}
struct AxisNativeChatBinding: Equatable {
    let scope: AxisNativeChatScope, instance: String, request: String, approval: String, inputDigest: String
    fileprivate init(scope: AxisNativeChatScope, instance: String, request: String, approval: String, inputDigest: String) throws {
        guard [instance,request,approval,inputDigest].allSatisfy(chatHex), request != approval else { throw AxisLocalChatLedgerError.scope }
        self.scope=scope; self.instance=instance; self.request=request; self.approval=approval; self.inputDigest=inputDigest
    }
    var digest: String { chatHash(canonical) }
    fileprivate var canonical: String {
        ([chatScopeKind]+scope.values+[chatActor,"llama-cpp-local",chatProfile,chatModel,chatModelDigest,
           chatModelBytes,instance,request,approval,inputDigest]).joined(separator:"\n")
    }
}
enum AxisNativeChatDecision { case approve, reject }
enum AxisNativeChatState: String {
    case prepared, claimed, dispatchCommitted="dispatch_committed", completed, unknown, notDispatched="not_dispatched"
    fileprivate var terminal: Bool { self == .completed || self == .unknown || self == .notDispatched }
}
final class AxisNativeChatClaimTicket {
    let binding: AxisNativeChatBinding, nonce: String
    fileprivate init(binding: AxisNativeChatBinding, nonce: String) { self.binding=binding; self.nonce=nonce }
}
struct AxisNativeChatDispatch {
    let binding: AxisNativeChatBinding, nonce: String, prompt: Data
    fileprivate init(binding: AxisNativeChatBinding, nonce: String, prompt: Data) { self.binding=binding; self.nonce=nonce; self.prompt=prompt }
}
struct AxisNativeChatSyntheticResult {
    enum End: String { case eog, length }
    let bindingDigest: String, nonce: String, end: End, generated: Int, output: Data, outputUTF16: Int, outputDigest: String
}
struct AxisNativeChatMessage: Equatable { let role: String, text: String }
struct AxisNativeChatSnapshot: Equatable {
    let source: String, state: AxisNativeChatState, reason: String
    let user: AxisNativeChatMessage?, assistant: AxisNativeChatMessage?
    let terminalEvent: Int64?, outputDigest: String?
}

private struct ChatFileID: Equatable {
    let dev: dev_t, ino: ino_t
    var value: String { "\(dev):\(ino)" }
}
private func chatFileID(_ s: stat, directory: Bool) throws -> ChatFileID {
    guard s.st_uid == getuid(), (s.st_mode & S_IFMT) == (directory ? S_IFDIR : S_IFREG),
          s.st_mode & 0o777 == (directory ? 0o700 : 0o600), directory || s.st_nlink == 1
    else { throw AxisLocalChatLedgerError.storage }
    return ChatFileID(dev: s.st_dev, ino: s.st_ino)
}
private func chatFileID(_ fd: Int32, directory: Bool) throws -> ChatFileID {
    var s=stat(); guard fstat(fd,&s)==0 else { throw AxisLocalChatLedgerError.storage }
    return try chatFileID(s,directory:directory)
}
private func chatFileID(_ path: String, directory: Bool) throws -> ChatFileID {
    var s=stat(); guard lstat(path,&s)==0 else { throw AxisLocalChatLedgerError.storage }
    return try chatFileID(s,directory:directory)
}
private final class ChatDirectory {
    let path: String, fd: Int32, lockFD: Int32, fileFD: Int32
    let dirID: ChatFileID, lockID: ChatFileID, fileID: ChatFileID
    var dbPath: String { path + "/chat.sqlite" }
    init(_ supplied: String, create: Bool, fixturePrefix: String = "/private/tmp/axis-native-local-chat-ledger.") throws {
        // This synthetic-only constructor intentionally cannot point at an
        // existing production DB, even with a correct schema.
        guard supplied.hasPrefix(fixturePrefix),
              supplied.dropFirst(fixturePrefix.count).count == 6,
              supplied.dropFirst(fixturePrefix.count).utf8.allSatisfy({
                  (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0)
              }),
              let canonical=realpath(supplied,nil)
        else { throw AxisLocalChatLedgerError.scope }
        defer { free(canonical) }
        guard String(cString:canonical)==supplied else { throw AxisLocalChatLedgerError.scope }
        path=supplied
        let d=open(supplied,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard d>=0 else { throw AxisLocalChatLedgerError.storage }
        var l:Int32 = -1, f:Int32 = -1
        do {
            let dir=try chatFileID(d,directory:true)
            let createFlags:Int32 = create ? O_CREAT|O_EXCL : 0
            l=openat(d,"owner.lock",O_RDWR|O_NOFOLLOW|O_CLOEXEC|createFlags,0o600)
            guard l>=0 else { throw AxisLocalChatLedgerError.storage }
            let lock=try chatFileID(l,directory:false)
            guard flock(l,LOCK_EX|LOCK_NB)==0 else { throw AxisLocalChatLedgerError.state }
            let names=try Set(FileManager.default.contentsOfDirectory(atPath:supplied))
            guard create ? names == ["owner.lock"] : (names == ["owner.lock","chat.sqlite"] || names == ["owner.lock","chat.sqlite","chat.sqlite-journal"]) else { throw AxisLocalChatLedgerError.storage }
            if !create && names.contains("chat.sqlite-journal") {
                _=try chatFileID(supplied+"/chat.sqlite-journal",directory:false)
            }
            f=openat(d,"chat.sqlite",O_RDWR|O_NOFOLLOW|O_CLOEXEC|createFlags,0o600)
            guard f>=0 else { throw AxisLocalChatLedgerError.storage }
            let file=try chatFileID(f,directory:false)
            guard dir == (try chatFileID(supplied,directory:true)),
                  lock == (try chatFileID(supplied+"/owner.lock",directory:false)),
                  file == (try chatFileID(supplied+"/chat.sqlite",directory:false)),
                  !create || fsync(d)==0 else { throw AxisLocalChatLedgerError.storage }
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
        else { throw AxisLocalChatLedgerError.storage }
    }
}

private typealias ChatRow = [String?]
private let chatTransient=unsafeBitCast(-1,to:sqlite3_destructor_type.self)
private final class ChatSQL {
    let db: OpaquePointer
    init(_ path:String) throws {
        var p:OpaquePointer?
        guard sqlite3_open_v2(path,&p,SQLITE_OPEN_READWRITE|SQLITE_OPEN_FULLMUTEX,nil)==SQLITE_OK,let p
        else { if let p { sqlite3_close(p) }; throw AxisLocalChatLedgerError.storage }
        db=p
    }
    deinit { sqlite3_close_v2(db) }
    func exec(_ text:String) throws {
        guard sqlite3_exec(db,text,nil,nil,nil)==SQLITE_OK else { throw AxisLocalChatLedgerError.storage }
    }
    func rows(_ text:String,_ vals:[String?]=[]) throws -> [ChatRow] {
        var s:OpaquePointer?
        guard sqlite3_prepare_v2(db,text,-1,&s,nil)==SQLITE_OK,let s else { throw AxisLocalChatLedgerError.storage }
        defer { sqlite3_finalize(s) }
        guard sqlite3_bind_parameter_count(s)==Int32(vals.count) else { throw AxisLocalChatLedgerError.storage }
        for (i,v) in vals.enumerated() {
            let rc=v.map { sqlite3_bind_text(s,Int32(i+1),$0,-1,chatTransient) } ?? sqlite3_bind_null(s,Int32(i+1))
            guard rc==SQLITE_OK else { throw AxisLocalChatLedgerError.storage }
        }
        var result=[ChatRow]()
        while true {
            let rc=sqlite3_step(s)
            if rc==SQLITE_DONE { return result }
            guard rc==SQLITE_ROW,result.count<2048 else { throw AxisLocalChatLedgerError.storage }
            var row=ChatRow()
            for i in 0..<sqlite3_column_count(s) {
                switch sqlite3_column_type(s,i) {
                case SQLITE_NULL: row.append(nil)
                case SQLITE_INTEGER: row.append(String(sqlite3_column_int64(s,i)))
                case SQLITE_TEXT:
                    guard let p=sqlite3_column_text(s,i),sqlite3_column_bytes(s,i)<=8192,
                          let v=String(bytes:UnsafeBufferPointer(start:p,count:Int(sqlite3_column_bytes(s,i))),encoding:.utf8),
                          !v.utf8.contains(0) else { throw AxisLocalChatLedgerError.storage }
                    row.append(v)
                default:throw AxisLocalChatLedgerError.storage
                }
            }
            result.append(row)
        }
    }
    func change(_ text:String,_ vals:[String?]=[]) throws {
        _=try rows(text,vals)
        guard sqlite3_changes(db)==1 else { throw AxisLocalChatLedgerError.storage }
    }
}
private let chatSchema = [
    "CREATE TABLE meta(kind TEXT PRIMARY KEY,source TEXT NOT NULL,runtime TEXT NOT NULL,journal TEXT NOT NULL,project TEXT NOT NULL,session TEXT NOT NULL,manifest TEXT NOT NULL,dir_id TEXT NOT NULL,file_id TEXT NOT NULL) STRICT",
    "CREATE TABLE requests(request TEXT PRIMARY KEY,approval TEXT NOT NULL UNIQUE,instance TEXT NOT NULL,binding TEXT NOT NULL,input_sha TEXT NOT NULL,decision TEXT NOT NULL CHECK(decision IN('approve','reject')),nonce TEXT UNIQUE,state TEXT NOT NULL CHECK(state IN('prepared','claimed','dispatch_committed','completed','unknown','not_dispatched')),reason TEXT NOT NULL) STRICT",
    "CREATE TABLE messages(seq INTEGER PRIMARY KEY,request TEXT NOT NULL REFERENCES requests(request),role TEXT NOT NULL CHECK(role IN('user','assistant')),body TEXT NOT NULL,UNIQUE(request,role)) STRICT",
    "CREATE TABLE events(seq INTEGER PRIMARY KEY,request TEXT NOT NULL REFERENCES requests(request),kind TEXT NOT NULL,source TEXT NOT NULL,UNIQUE(request,kind)) STRICT",
    "CREATE TABLE receipts(request TEXT PRIMARY KEY REFERENCES requests(request),state TEXT NOT NULL CHECK(state IN('completed','unknown','not_dispatched')),nonce TEXT,event_seq INTEGER NOT NULL UNIQUE REFERENCES events(seq),message_seq INTEGER UNIQUE REFERENCES messages(seq),end TEXT,generated INTEGER,output_digest TEXT,CHECK((state='completed' AND nonce IS NOT NULL AND message_seq IS NOT NULL AND end IN('eog','length') AND generated BETWEEN 1 AND 128 AND output_digest IS NOT NULL) OR (state!='completed' AND message_seq IS NULL AND end IS NULL AND generated IS NULL AND output_digest IS NULL))) STRICT"
]

/// All fixture entry points are compile-time test-gated. Production entry has
/// no path argument and does not construct a DB. No evidence can be relabeled
/// because the source and namespace are fixed for this whole implementation.
final class AxisLocalChatReceiverLedger {
    let scope: AxisNativeChatScope, instance: String
    static func openProduction() throws -> AxisLocalChatReceiverLedger { throw AxisLocalChatLedgerError.unavailable }
    #if AXIS_LOCAL_CHAT_RECEIVER_LEDGER_TEST
    static func syntheticFixture(directory:String, create:Bool, manifest:String) throws -> AxisLocalChatReceiverLedger {
        try AxisLocalChatReceiverLedger(directory:directory,create:create,manifest:manifest)
    }
    #endif
    #if AXIS_LOCAL_CHAT_XPC_SIGNED_FIXTURE
    // Only this independently built fixture can create a fresh directory in
    // its own native temporary container. No caller-supplied path, application
    // support store, existing user journal, model or production activation.
    static func createSignedXPCFixture(manifest:String) throws -> AxisLocalChatReceiverLedger {
        #if AXIS_LOCAL_CHAT_XPC_FIXTURE_TEST
        guard let folder=ProcessInfo.processInfo.environment["AXIS_TEST_FIXTURE_ROOT"],
              folder.hasPrefix("/private/tmp/axis-native-signed-xpc-build."),folder.hasSuffix("/storage") else { throw AxisLocalChatLedgerError.scope }
        #else
        // Only a verified signed, sandboxed receiver may reach this code.
        // Refuse a launch without its own exact app-private container; do not
        // fall back to the user's home, TMPDIR, /tmp, or an arbitrary path.
        let home=NSHomeDirectory()
        guard home.hasSuffix("/Library/Containers/com.axis.local.chatXPCQA.receiver/Data") else { throw AxisLocalChatLedgerError.scope }
        let folder=home+"/tmp"
        #endif
        guard let base=realpath(folder,nil) else { throw AxisLocalChatLedgerError.storage }
        defer { free(base) }
        let canonical=String(cString:base)
        #if !AXIS_LOCAL_CHAT_XPC_FIXTURE_TEST
        guard canonical==folder else { throw AxisLocalChatLedgerError.scope }
        #endif
        let prefix=canonical+"/axis-native-signed-chat-fixture."
        var name=Array((prefix+"XXXXXX").utf8CString)
        guard let made=mkdtemp(&name) else { throw AxisLocalChatLedgerError.storage }
        return try AxisLocalChatReceiverLedger(directory:String(cString:made),create:true,manifest:manifest,fixturePrefix:prefix)
    }
    #endif
    private let directory: ChatDirectory, sql: ChatSQL
    private let lock=NSLock()
    private var active=[ObjectIdentifier:AxisNativeChatClaimTicket]()
    private var burnAttempts=Set<ObjectIdentifier>()
    private init(directory path:String,create:Bool,manifest:String,fixturePrefix:String = "/private/tmp/axis-native-local-chat-ledger.") throws {
        guard chatHex(manifest) else { throw AxisLocalChatLedgerError.scope }
        let root=try ChatDirectory(path,create:create,fixturePrefix:fixturePrefix), db=try ChatSQL(root.dbPath)
        directory=root; sql=db; instance=chatID()
        try root.check()
        try db.exec("PRAGMA foreign_keys=ON; PRAGMA trusted_schema=OFF; PRAGMA synchronous=FULL; PRAGMA journal_mode=DELETE; PRAGMA temp_store=MEMORY")
        guard try db.rows("PRAGMA foreign_keys")==[["1"]],
              try db.rows("PRAGMA synchronous")==[["2"]],
              try db.rows("PRAGMA journal_mode")==[["delete"]]
        else { throw AxisLocalChatLedgerError.storage }
        if create {
            let newScope=try AxisNativeChatScope(runtime:chatID(),journal:chatID(),project:chatID(),session:chatID(),manifest:manifest)
            scope=newScope
            try db.exec("BEGIN IMMEDIATE")
            do {
                for s in chatSchema { try db.exec(s) }
                try db.change("INSERT INTO meta VALUES(?,?,?,?,?,?,?,?,?)",[chatScopeKind,chatLedgerSource]+newScope.values+[root.dirID.value,root.fileID.value])
                try db.exec("COMMIT")
                guard fsync(root.fd)==0 else { throw AxisLocalChatLedgerError.storage }
            } catch { try? db.exec("ROLLBACK"); throw error }
        } else {
            let schema=try db.rows("SELECT sql FROM sqlite_master WHERE sql IS NOT NULL")
            guard schema.count==chatSchema.count,Set(schema.compactMap{$0.first ?? nil})==Set(chatSchema),
                  try db.rows("PRAGMA foreign_key_check").isEmpty,
                  try db.rows("PRAGMA integrity_check")==[["ok"]]
            else { throw AxisLocalChatLedgerError.storage }
            let m=try db.rows("SELECT * FROM meta")
            guard m.count==1,m[0].count==9,m[0][0]==chatScopeKind,m[0][1]==chatLedgerSource,
                  m[0][6]==manifest,m[0][7]==root.dirID.value,m[0][8]==root.fileID.value,
                  let r=m[0][2],let j=m[0][3],let p=m[0][4],let s=m[0][5] else { throw AxisLocalChatLedgerError.scope }
            scope=try AxisNativeChatScope(runtime:r,journal:j,project:p,session:s,manifest:manifest)
            try transaction {
                for row in try db.rows("SELECT request,state,nonce FROM requests WHERE state IN('prepared','claimed','dispatch_committed')") {
                    guard let request=row[0],let raw=row[1],let state=AxisNativeChatState(rawValue:raw) else { throw AxisLocalChatLedgerError.storage }
                    try terminal(request,from:state,to:state == .dispatchCommitted ? .unknown : .notDispatched,
                                 reason:"reopened",nonce:row[2],result:nil)
                }
            }
        }
    }
    private func transaction<T>(_ body:() throws -> T) throws -> T {
        lock.lock();defer { lock.unlock() }
        try directory.check()
        try sql.exec("BEGIN IMMEDIATE")
        do {
            let current=try sql.rows("SELECT * FROM meta")
            guard current==[[chatScopeKind,chatLedgerSource]+scope.values+[directory.dirID.value,directory.fileID.value]] else { throw AxisLocalChatLedgerError.scope }
            let value=try body()
            try directory.check()
            try sql.exec("COMMIT")
            return value
        } catch { try? sql.exec("ROLLBACK"); throw error }
    }
    func prepare(_ prompt:Data) throws -> AxisNativeChatBinding {
        _=try chatText(prompt,prompt:true)
        return try AxisNativeChatBinding(scope:scope,instance:instance,request:chatID(),approval:chatID(),inputDigest:chatHash(prompt))
    }
    private func check(_ b:AxisNativeChatBinding, current:Bool=true) throws {
        guard b.scope==scope, !current || b.instance==instance else { throw AxisLocalChatLedgerError.scope }
    }
    private func record(_ b:AxisNativeChatBinding) throws -> ChatRow {
        try check(b,current:false)
        let rows=try sql.rows("SELECT approval,instance,binding,input_sha,decision,nonce,state,reason FROM requests WHERE request=?",[b.request])
        guard rows.count==1,rows[0][0]==b.approval,rows[0][1]==b.instance,rows[0][2]==b.digest,rows[0][3]==b.inputDigest else { throw AxisLocalChatLedgerError.scope }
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
    func decide(_ b:AxisNativeChatBinding,_ decision:AxisNativeChatDecision,prompt:Data) throws -> AxisNativeChatSnapshot {
        try check(b)
        let text=try chatText(prompt,prompt:true)
        guard chatHash(prompt)==b.inputDigest else { throw AxisLocalChatLedgerError.scope }
        return try transaction {
            guard try sql.rows("SELECT request FROM requests WHERE request=? OR approval=?",[b.request,b.approval]).isEmpty else { throw AxisLocalChatLedgerError.duplicate }
            guard let count=try sql.rows("SELECT count(*) FROM requests").first?.first ?? nil,let n=Int(count),n<128,
                  try sql.rows("SELECT request FROM requests WHERE state IN('prepared','claimed','dispatch_committed')").isEmpty else { throw AxisLocalChatLedgerError.capacity }
            try sql.change("INSERT INTO requests VALUES(?,?,?,?,?,?,NULL,'prepared','explicit_fixture_decision')",[b.request,b.approval,b.instance,b.digest,b.inputDigest,decision == .approve ? "approve" : "reject"])
            if decision == .approve { _=try message(b.request,"user",text);_=try event(b.request,"approved") }
            else { try terminal(b.request,from:.prepared,to:.notDispatched,reason:"rejected",nonce:nil,result:nil) }
            return try snapshotInTransaction(b)
        }
    }
    func claim(_ b:AxisNativeChatBinding) throws -> AxisNativeChatClaimTicket {
        try check(b)
        return try transaction {
            let row=try record(b)
            guard row[4]=="approve",row[5]==nil,row[6]==AxisNativeChatState.prepared.rawValue else { throw AxisLocalChatLedgerError.state }
            let ticket=AxisNativeChatClaimTicket(binding:b,nonce:chatID())
            try sql.change("UPDATE requests SET nonce=?, state='claimed',reason='claimed' WHERE request=? AND state='prepared'",[ticket.nonce,b.request])
            _=try event(b.request,"claimed")
            // If COMMIT fails this object is unreachable to callers; SQL and
            // identity checks also prevent a subsequent dispatch.
            active[ObjectIdentifier(ticket)]=ticket
            return ticket
        }
    }
    func burnRun(_ ticket:AxisNativeChatClaimTicket) throws -> AxisNativeChatDispatch {
        try check(ticket.binding)
        return try transaction {
            let b=ticket.binding,row=try record(b)
            let owner=ObjectIdentifier(ticket)
            guard active[owner]===ticket,row[5]==ticket.nonce,row[6]=="claimed",!burnAttempts.contains(owner) else { throw AxisLocalChatLedgerError.stale }
            // No second attempt at issuing the dispatch even if persistence
            // fails. Caller sees no grant; cancellation/reopen reconciles.
            burnAttempts.insert(owner)
            guard let prompt=(try sql.rows("SELECT body FROM messages WHERE request=? AND role='user'",[b.request])).first?.first ?? nil,
                  chatHash(prompt)==b.inputDigest else { throw AxisLocalChatLedgerError.storage }
            _=try chatText(Data(prompt.utf8),prompt:true)
            try sql.change("UPDATE requests SET state='dispatch_committed',reason='burned' WHERE request=? AND state='claimed' AND nonce=?",[b.request,ticket.nonce])
            _=try event(b.request,"dispatch_committed")
            return AxisNativeChatDispatch(binding:b,nonce:ticket.nonce,prompt:Data(prompt.utf8))
        }
    }
    func settleSynthetic(_ ticket:AxisNativeChatClaimTicket,_ result:AxisNativeChatSyntheticResult) throws -> AxisNativeChatSnapshot {
        try check(ticket.binding)
        return try transaction {
            let b=ticket.binding,row=try record(b)
            guard active[ObjectIdentifier(ticket)]===ticket,row[5]==ticket.nonce,row[6]=="dispatch_committed",
                  result.bindingDigest==b.digest,result.nonce==ticket.nonce else { throw AxisLocalChatLedgerError.stale }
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
                         reason:valid ? "synthetic_result" : "receipt_unconfirmed",nonce:ticket.nonce,result:valid ? result : nil)
            return try snapshotInTransaction(b)
        }
    }
    func cancel(_ b:AxisNativeChatBinding) throws -> AxisNativeChatSnapshot {
        try check(b)
        return try transaction {
            let row=try record(b)
            guard let raw=row[6],let state=AxisNativeChatState(rawValue:raw) else { throw AxisLocalChatLedgerError.storage }
            if !state.terminal {
                try terminal(b.request,from:state,to:state == .dispatchCommitted ? .unknown : .notDispatched,reason:"cancelled",nonce:row[5],result:nil)
                for (id,ticket) in active where ticket.binding==b { burnAttempts.remove(id) }
                active=active.filter { $0.value.binding != b }
            }
            return try snapshotInTransaction(b)
        }
    }
    private func terminal(_ request:String,from:AxisNativeChatState,to:AxisNativeChatState,reason:String,nonce:String?,result:AxisNativeChatSyntheticResult?) throws {
        guard !from.terminal,to.terminal,(to == .completed)==(result != nil) else { throw AxisLocalChatLedgerError.state }
        try sql.change("UPDATE requests SET state=?,reason=? WHERE request=? AND state=?",[to.rawValue,reason,request,from.rawValue])
        var msg:String?=nil
        if let result { msg=try message(request,"assistant",chatText(result.output,prompt:false)) }
        let ev=try event(request,"terminal")
        try sql.change("INSERT INTO receipts VALUES(?,?,?,?,?,?,?,?)",[request,to.rawValue,nonce,ev,msg,result?.end.rawValue,result.map{String($0.generated)},result?.outputDigest])
    }
    func snapshot(_ b:AxisNativeChatBinding) throws -> AxisNativeChatSnapshot {
        try transaction { try snapshotInTransaction(b) }
    }
    private func snapshotInTransaction(_ b:AxisNativeChatBinding) throws -> AxisNativeChatSnapshot {
        let r=try record(b)
        guard let raw=r[6],let state=AxisNativeChatState(rawValue:raw),let reason=r[7] else { throw AxisLocalChatLedgerError.storage }
        let messages=try sql.rows("SELECT seq,role,body FROM messages WHERE request=?", [b.request])
        let u=messages.first{$0[1]=="user"}, a=messages.first{$0[1]=="assistant"}
        guard messages.count==(u==nil ? 0 : 1)+(a==nil ? 0 : 1),(u != nil)==(r[4]=="approve"),
              u==nil || u?[2].map({chatHash($0)})==b.inputDigest else { throw AxisLocalChatLedgerError.storage }
        if let text=u?[2] { _=try chatText(Data(text.utf8),prompt:true) }
        let hasNonce=r[5] != nil, dispatched=state == .dispatchCommitted || state == .completed || state == .unknown
        guard r[5] == nil || chatHex(r[5]!),
              state != .prepared || !hasNonce, state != .claimed || hasNonce,
              !dispatched || hasNonce, r[4] != "reject" || (state == .notDispatched && !hasNonce)
        else { throw AxisLocalChatLedgerError.storage }
        var expectedKinds=Set<String>()
        if u != nil { expectedKinds.insert("approved") }
        if hasNonce { expectedKinds.insert("claimed") }
        if dispatched { expectedKinds.insert("dispatch_committed") }
        if state.terminal { expectedKinds.insert("terminal") }
        let events=try sql.rows("SELECT seq,kind,source FROM events WHERE request=?",[b.request])
        guard events.allSatisfy({$0[2]==chatLedgerSource}),events.count==expectedKinds.count,
              Set(events.compactMap{$0[1]})==expectedKinds else { throw AxisLocalChatLedgerError.storage }
        let receipts=try sql.rows("SELECT state,nonce,event_seq,message_seq,end,generated,output_digest FROM receipts WHERE request=?",[b.request])
        guard receipts.count==(state.terminal ? 1:0) else { throw AxisLocalChatLedgerError.storage }
        let q=receipts.first
        if let q {
            guard q[0]==state.rawValue,q[1]==r[5],events.contains(where:{$0[0]==q[2]&&$0[1]=="terminal"}) else { throw AxisLocalChatLedgerError.storage }
        }
        if state == .completed {
            guard let q,let a,let body=a[2],q[3]==a[0],q[6]==chatHash(body),
                  let generated=q[5].flatMap(Int.init),generated>0,
                  q[4]=="eog" ? generated<128 : q[4]=="length" && generated==128 else { throw AxisLocalChatLedgerError.storage }
            _=try chatText(Data(body.utf8),prompt:false)
        } else { guard a==nil else { throw AxisLocalChatLedgerError.storage } }
        return AxisNativeChatSnapshot(source:chatLedgerSource,state:state,reason:reason,user:u?[2].map{AxisNativeChatMessage(role:"user",text:$0)},
          assistant:a?[2].map{AxisNativeChatMessage(role:"assistant",text:$0)},terminalEvent:q?[2].flatMap(Int64.init),outputDigest:q?[6])
    }
    #if AXIS_LOCAL_CHAT_RECEIVER_LEDGER_TEST
    func fixtureBindings() throws -> [AxisNativeChatBinding] {
        try transaction {
            try sql.rows("SELECT request,approval,instance,input_sha FROM requests ORDER BY rowid").map { r in
                guard let req=r[0],let approval=r[1],let inst=r[2],let sha=r[3] else { throw AxisLocalChatLedgerError.storage }
                return try AxisNativeChatBinding(scope:scope,instance:inst,request:req,approval:approval,inputDigest:sha)
            }
        }
    }
    func fixtureFailApprovedEvent(_ enabled:Bool) throws {
        try transaction {
            try sql.exec(enabled ? "CREATE TEMP TRIGGER fixture_fail_approved BEFORE INSERT ON events WHEN NEW.kind='approved' BEGIN SELECT RAISE(ABORT,'synthetic approval failure'); END" : "DROP TRIGGER fixture_fail_approved")
        }
    }
    func fixtureFailDispatchEvent(_ enabled:Bool) throws {
        try transaction {
            try sql.exec(enabled ? "CREATE TEMP TRIGGER fixture_fail_dispatch BEFORE INSERT ON events WHEN NEW.kind='dispatch_committed' BEGIN SELECT RAISE(ABORT,'synthetic dispatch failure'); END" : "DROP TRIGGER fixture_fail_dispatch")
        }
    }
    func fixtureFailTerminalLink(_ enabled:Bool) throws {
        try transaction {
            try sql.exec(enabled ? "CREATE TEMP TRIGGER fixture_fail_receipt BEFORE INSERT ON receipts BEGIN SELECT RAISE(ABORT,'synthetic receipt failure'); END" : "DROP TRIGGER fixture_fail_receipt")
        }
    }
    #endif
}
