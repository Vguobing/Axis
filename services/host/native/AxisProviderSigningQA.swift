// Dedicated synthetic signing QA only. No production account/group, provider,
// host, Flutter, or actual SecItem implementation in this module.
import Foundation
import CoreFoundation
import CryptoKit
import Darwin
import Security

private let qaUUID="[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}"
private func qaMatch(_ p:String,_ s:String)->Bool{
    let r=NSRange(s.startIndex...,in:s)
    return (try? NSRegularExpression(pattern:p))?.firstMatch(in:s,range:r)?.range==r
}
private func qaHash(_ d:Data)->String{SHA256.hash(data:d).map{String(format:"%02x",$0)}.joined()}
enum AxisProviderSigningQAError:Error{case denied,storage,invalid}
struct AxisProviderSigningQAScope:Equatable{
    static let candidatePrefix="com.axis.qa.providerSigning."
    static func isCandidateBundle(_ bundle:String)->Bool{
        bundle.hasPrefix(candidatePrefix) && qaMatch(qaUUID,String(bundle.dropFirst(candidatePrefix.count)))
    }
    static let service="com.axis.local.provider-signing-qa.v1"
    let group:String,identity:String
    // Native candidate derives all inputs from self signing metadata. Fake
    // test scope does not confer actual system authority.
    init(bundle:String,team:String,codeHash:Data,uid:UInt32)throws{
        guard Self.isCandidateBundle(bundle),qaMatch("[A-Z0-9]{10}",team),[20,32].contains(codeHash.count) else{throw AxisProviderSigningQAError.denied}
        group=team+"."+bundle
        identity=qaHash(Data(("axis/provider-signing-qa/v1\n"+group+"\n"+String(uid)+"\n"+qaHash(codeHash)).utf8))
    }
}
enum AxisProviderSigningQAStage:String{case addClaimed,added,duplicate,readProved,deleteClaimed,deleteReported,cleaned}
enum AxisProviderSigningQAAction:String{case add,readAfterRelaunch,delete,verifyAbsent}
enum AxisProviderSigningQAVerdict:String{case denied,unknown,addReported,duplicate,readProved,deleteReported,cleaned}
// Observation only: no marker identity, data, account, digest, OSStatus or
// variable string is eligible for either the UI or unified log.
enum AxisProviderSigningQATerminal:String{case duplicate,cleaned}
enum AxisProviderSigningQANext:Equatable{
    case consent(AxisProviderSigningQAAction),storedTerminal(AxisProviderSigningQATerminal),unavailable
}
enum AxisProviderSigningQAReceipt:Equatable{
    case awaitingConsent(AxisProviderSigningQAAction),notConfirmed(AxisProviderSigningQAAction)
    case result(AxisProviderSigningQAAction,AxisProviderSigningQAVerdict)
    case storedTerminal(AxisProviderSigningQATerminal),unavailable
    var text:String{
        switch self{
        case .awaitingConsent(let action):return "stage="+action.rawValue+" observation=awaitingConsent"
        case .notConfirmed(let action):return "stage="+action.rawValue+" observation=notConfirmed"
        case .result(let action,let verdict):
            let compatible:Bool
            switch (action,verdict){
            case (_,.denied),(_,.unknown),(.add,.addReported),(.add,.duplicate),
                 (.readAfterRelaunch,.readProved),(.delete,.deleteReported),(.verifyAbsent,.cleaned):compatible=true
            default:compatible=false
            }
            return "stage="+action.rawValue+" verdict="+(compatible ? verdict.rawValue:AxisProviderSigningQAVerdict.unknown.rawValue)
        case .storedTerminal(let terminal):return "observation=storedTerminal stage="+terminal.rawValue
        case .unavailable:return "observation=unavailable verdict=unknown"
        }
    }
}
struct AxisProviderSigningQAMarker:Equatable{
    let scopeIdentity:String,directoryIdentity:String,account:String,digest:String,addRun:String
    let stage:AxisProviderSigningQAStage
    fileprivate init(scopeIdentity:String,directoryIdentity:String,account:String,digest:String,addRun:String,stage:AxisProviderSigningQAStage)throws{
        guard [scopeIdentity,directoryIdentity,digest].allSatisfy({qaMatch("[a-f0-9]{64}",$0)}),
              qaMatch(qaUUID,account),qaMatch(qaUUID,addRun) else{throw AxisProviderSigningQAError.invalid}
        self.scopeIdentity=scopeIdentity;self.directoryIdentity=directoryIdentity;self.account=account
        self.digest=digest;self.addRun=addRun;self.stage=stage
    }
    fileprivate var encoded:Data{Data(["axis/provider-signing-qa-marker/v1",scopeIdentity,directoryIdentity,account,digest,addRun,stage.rawValue,""].joined(separator:"\n").utf8)}
    fileprivate init(_ bytes:Data)throws{
        guard (1...512).contains(bytes.count),let text=String(data:bytes,encoding:.utf8) else{throw AxisProviderSigningQAError.invalid}
        let a=text.components(separatedBy:"\n")
        guard a.count==8,a[0]=="axis/provider-signing-qa-marker/v1",a[7].isEmpty,let stage=AxisProviderSigningQAStage(rawValue:a[6]) else{throw AxisProviderSigningQAError.invalid}
        try self.init(scopeIdentity:a[1],directoryIdentity:a[2],account:a[3],digest:a[4],addRun:a[5],stage:stage)
        guard self.encoded==bytes else{throw AxisProviderSigningQAError.invalid}
    }
    fileprivate func advanced(_ stage:AxisProviderSigningQAStage)throws->Self{
        try Self(scopeIdentity:scopeIdentity,directoryIdentity:directoryIdentity,account:account,digest:digest,addRun:addRun,stage:stage)
    }
}

// Dedicated private directory. New tests may only use an absent directory;
// existing directory missing a marker is unknown, not a new-test request.
// flock on the opened directory serializes compliant processes. Same-UID
// malicious filesystem tampering or rollback is not proven absent.
final class AxisProviderSigningQAMarkerStore{
    enum Mode{case create,open}
    private let fd:Int32
    private let scope:AxisProviderSigningQAScope
    private let directoryIdentity:String
    private var marker:AxisProviderSigningQAMarker?
    private let name="marker-v1"
    init(path:String,mode:Mode,scope:AxisProviderSigningQAScope)throws{
        guard path.hasPrefix("/"),path.utf8.count<4096 else{throw AxisProviderSigningQAError.storage}
        // Foundation sometimes normalizes an existing /private/var path to
        // /var. Compare physical path components and descriptor path instead.
        let parts=path.split(separator:"/",omittingEmptySubsequences:false)
        guard parts.count>=3,parts.first=="",parts.dropFirst().allSatisfy({!$0.isEmpty && $0 != "." && $0 != ".."}),
              let slash=path.lastIndex(of:"/") else{throw AxisProviderSigningQAError.storage}
        let parentPath=String(path[..<slash])
        guard let parent=Darwin.realpath(parentPath,nil) else{throw AxisProviderSigningQAError.storage}
        defer{free(parent)}
        guard String(cString:parent)==parentPath else{throw AxisProviderSigningQAError.storage}
        if mode == .create{
            guard Darwin.mkdir(path,0o700)==0 else{throw AxisProviderSigningQAError.storage}
            let p=Darwin.open(parentPath,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
            guard p>=0 else{throw AxisProviderSigningQAError.storage}
            defer{_ = Darwin.close(p)}
            guard fsync(p)==0 else{throw AxisProviderSigningQAError.storage}
        }
        let d=Darwin.open(path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard d>=0 else{throw AxisProviderSigningQAError.storage}
        var success=false
        defer{if !success{_ = Darwin.close(d)}}
        var st=stat()
        guard fstat(d,&st)==0,(st.st_mode&S_IFMT)==S_IFDIR,(st.st_mode&0o777)==0o700,
              st.st_uid==geteuid(),flock(d,LOCK_EX|LOCK_NB)==0 else{throw AxisProviderSigningQAError.storage}
        var actual=[CChar](repeating:0,count:Int(PATH_MAX))
        guard fcntl(d,F_GETPATH,&actual)==0,
              actual.withUnsafeBufferPointer({String(cString:$0.baseAddress!)})==path else{throw AxisProviderSigningQAError.storage}
        let identity=qaHash(Data(("axis/provider-signing-qa-dir/v1\n"+String(st.st_dev)+"\n"+String(st.st_ino)).utf8))
        let existing:AxisProviderSigningQAMarker?
        if mode == .open{
            let value=try Self.load(d,"marker-v1")
            guard value.scopeIdentity==scope.identity,value.directoryIdentity==identity else{throw AxisProviderSigningQAError.denied}
            existing=value
        }else{
            var exists=stat()
            guard fstatat(d,"marker-v1",&exists,AT_SYMLINK_NOFOLLOW) != 0,errno==ENOENT else{throw AxisProviderSigningQAError.storage}
            existing=nil
        }
        self.fd=d;self.scope=scope;self.directoryIdentity=identity;self.marker=existing
        success=true
    }
    deinit{_ = Darwin.close(fd)}
    var current:AxisProviderSigningQAMarker?{marker}
    fileprivate var authoritativeScope:AxisProviderSigningQAScope{scope}
    private static func load(_ fd:Int32,_ name:String)throws->AxisProviderSigningQAMarker{
        let f=openat(fd,name,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
        guard f>=0 else{throw AxisProviderSigningQAError.storage}
        defer{_ = Darwin.close(f)}
        var st=stat()
        guard fstat(f,&st)==0,(st.st_mode&S_IFMT)==S_IFREG,(st.st_mode&0o777)==0o600,
              st.st_uid==geteuid(),st.st_nlink==1,(1...512).contains(st.st_size) else{throw AxisProviderSigningQAError.storage}
        var bytes=[UInt8](repeating:0,count:513),offset=0
        while offset<bytes.count{
            let n=bytes.withUnsafeMutableBytes{Darwin.read(f,$0.baseAddress!.advanced(by:offset),$0.count-offset)}
            if n<0{if errno==EINTR{continue};throw AxisProviderSigningQAError.storage}
            if n==0{break};offset+=n
        }
        guard offset==st.st_size,offset<=512 else{throw AxisProviderSigningQAError.storage}
        return try AxisProviderSigningQAMarker(Data(bytes.prefix(offset)))
    }
    // Persist before dispatch. The inode and the previous exact marker must
    // still match under lock; a failed durable commit cannot authorize I/O.
    private func persist(_ next:AxisProviderSigningQAMarker)throws{
        if let marker{
            guard try Self.load(fd,name)==marker else{throw AxisProviderSigningQAError.storage}
        }else{
            var exists=stat()
            guard fstatat(fd,name,&exists,AT_SYMLINK_NOFOLLOW) != 0,errno==ENOENT else{throw AxisProviderSigningQAError.storage}
        }
        let temporary="pending-"+UUID().uuidString.lowercased()
        let f=openat(fd,temporary,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0o600)
        guard f>=0 else{throw AxisProviderSigningQAError.storage}
        defer{_ = Darwin.close(f);_ = unlinkat(fd,temporary,0)}
        let bytes=next.encoded
        var offset=0
        while offset<bytes.count{
            let n=bytes.withUnsafeBytes{Darwin.write(f,$0.baseAddress!.advanced(by:offset),$0.count-offset)}
            if n<0{if errno==EINTR{continue};throw AxisProviderSigningQAError.storage}
            guard n>0 else{throw AxisProviderSigningQAError.storage};offset+=n
        }
        guard fsync(f)==0 else{throw AxisProviderSigningQAError.storage}
        if marker==nil{
            // Atomic no-replace initial publication. This link is our own
            // freshly created inode only; remove original before fsync.
            guard linkat(fd,temporary,fd,name,0)==0,unlinkat(fd,temporary,0)==0 else{throw AxisProviderSigningQAError.storage}
        }else{
            guard renameat(fd,temporary,fd,name)==0 else{throw AxisProviderSigningQAError.storage}
        }
        guard fsync(fd)==0,try Self.load(fd,name)==next else{throw AxisProviderSigningQAError.storage}
        marker=next
    }
    fileprivate func begin(account:String,digest:String,run:String)throws->AxisProviderSigningQAMarker{
        guard marker==nil else{throw AxisProviderSigningQAError.denied}
        let next=try AxisProviderSigningQAMarker(scopeIdentity:scope.identity,directoryIdentity:directoryIdentity,
            account:account,digest:digest,addRun:run,stage:.addClaimed)
        try persist(next);return next
    }
    fileprivate func advance(_ stage:AxisProviderSigningQAStage)throws{
        guard let marker else{throw AxisProviderSigningQAError.denied}
        try persist(marker.advanced(stage))
    }
}
struct AxisProviderSigningQASelector{
    // All fields originate from the marker and exact self-derived QA scope;
    // no command line, renderer, group override or account selection.
    let scope:AxisProviderSigningQAScope,account:String
    fileprivate init(scope:AxisProviderSigningQAScope,account:String){self.scope=scope;self.account=account}
    var query:[String:Any]{
        [kSecClass as String:kSecClassGenericPassword,kSecUseDataProtectionKeychain as String:true,
         kSecAttrAccessGroup as String:scope.group,kSecAttrService as String:AxisProviderSigningQAScope.service,
         kSecAttrAccount as String:account,kSecAttrSynchronizable as String:false]
    }
    func attributes(_ data:Data)->[String:Any]{
        var q=query;q[kSecValueData as String]=data
        q[kSecAttrAccessible as String]=kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return q
    }
    var readQuery:[String:Any]{
        var q=query;q[kSecMatchLimit as String]=kSecMatchLimitOne;q[kSecReturnAttributes as String]=true;q[kSecReturnData as String]=true
        return q
    }
    func matches(_ raw:Any?,digest:String)->Bool{
        guard let m=raw as? [String:Any],
              m[kSecAttrAccessGroup as String] as? String==scope.group,
              m[kSecAttrService as String] as? String==AxisProviderSigningQAScope.service,
              m[kSecAttrAccount as String] as? String==account,
              m[kSecAttrAccessible as String] as? String==kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String,
              let sync=m[kSecAttrSynchronizable as String] as? NSNumber,CFGetTypeID(sync)==CFBooleanGetTypeID(),!sync.boolValue,
              let data=m[kSecValueData as String] as? Data,data.count==32 else{return false}
        return qaHash(data)==digest
    }
}
protocol AxisProviderSigningQAItems{
    func add(_ attributes:[String:Any])->OSStatus
    func copy(_ query:[String:Any])->(OSStatus,Any?)
    func delete(_ query:[String:Any])->OSStatus
}
final class AxisProviderSigningQA{
    private let scope:AxisProviderSigningQAScope,store:AxisProviderSigningQAMarkerStore,items:any AxisProviderSigningQAItems,run:String
    private var used=false
    init(scope:AxisProviderSigningQAScope,store:AxisProviderSigningQAMarkerStore,items:any AxisProviderSigningQAItems,run:String)throws{
        guard qaMatch(qaUUID,run),store.authoritativeScope==scope,store.current==nil || store.current?.scopeIdentity==scope.identity else{throw AxisProviderSigningQAError.denied}
        self.scope=scope;self.store=store;self.items=items;self.run=run
    }
    var nextStep:AxisProviderSigningQANext{
        // A consumed process cannot advertise an action it must deny. A
        // fresh process can observe a stored terminal stage, but must not
        // present that observation as a new system Keychain result.
        guard !used else{return .unavailable}
        switch store.current?.stage{
        case nil:return .consent(.add)
        case .addClaimed,.added:return store.current?.addRun==run ? .unavailable:.consent(.readAfterRelaunch)
        case .readProved:return .consent(.delete)
        case .deleteClaimed,.deleteReported:return .consent(.verifyAbsent)
        case .duplicate:return .storedTerminal(.duplicate)
        case .cleaned:return .storedTerminal(.cleaned)
        }
    }
    var action:AxisProviderSigningQAAction?{
        guard case .consent(let action)=nextStep else{return nil}
        return action
    }
    // One invocation per fresh process object. Actual AppKit approval is
    // obtained only in the separately macro-gated candidate. No durable
    // consent or authority is read from marker; it stores recovery only.
    func perform(_ requested:AxisProviderSigningQAAction,confirmed:Bool,syntheticData:Data?=nil)->AxisProviderSigningQAVerdict{
        guard !used,confirmed,action==requested else{return .denied}
        used=true
        do{
            if requested == .add{
                guard let data=syntheticData,data.count==32 else{return .denied}
                let marker=try store.begin(account:UUID().uuidString.lowercased(),digest:qaHash(data),run:run)
                let target=AxisProviderSigningQASelector(scope:scope,account:marker.account)
                let status=items.add(target.attributes(data))
                if status==errSecDuplicateItem{try store.advance(.duplicate);return .duplicate}
                guard status==errSecSuccess else{return .unknown}
                try store.advance(.added);return .addReported
            }
            guard syntheticData==nil,let marker=store.current else{return .denied}
            let target=AxisProviderSigningQASelector(scope:scope,account:marker.account)
            switch requested{
            case .add:return .denied
            case .readAfterRelaunch:
                let (status,raw)=items.copy(target.readQuery)
                guard status==errSecSuccess,target.matches(raw,digest:marker.digest) else{return .unknown}
                try store.advance(.readProved);return .readProved
            case .delete:
                // Fresh exact read before destructive cleanup; no deletion
                // from a prior receipt alone. Persist burn before OS delete.
                let (status,raw)=items.copy(target.readQuery)
                guard status==errSecSuccess,target.matches(raw,digest:marker.digest) else{return .unknown}
                try store.advance(.deleteClaimed)
                guard items.delete(target.query)==errSecSuccess else{return .unknown}
                try store.advance(.deleteReported);return .deleteReported
            case .verifyAbsent:
                let (status,raw)=items.copy(target.readQuery)
                guard status==errSecItemNotFound,raw==nil else{return .unknown}
                try store.advance(.cleaned);return .cleaned
            }
        }catch{return .unknown}
    }
}
