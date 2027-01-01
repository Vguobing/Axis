// App-private metadata-only selector. No bearer, invitation, key material or
// remote authority. One pointer, exact compare-and-publish, file+dir fsync,
// readback and cooperative cross-process lock. A stranded stage is unknown;
// don't delete it or pick a different credential automatically.
import Foundation
import Darwin

enum AxisV2SelectionFailure:String,Error,Equatable {
    case absent, conflict, invalid, storage, unknown
}

struct AxisV2SelectedLocator:Equatable,Sendable {
    let locator:AxisV2CredentialLocator
    let name:String
    static let maxBytes=1024
    init(locator:AxisV2CredentialLocator,name:String)throws{
        try AxisEnrollmentTranscript.validateName(name)
        self.locator=locator;self.name=name
    }
    static func ==(lhs:Self,rhs:Self)->Bool{lhs.locator==rhs.locator && Data(lhs.name.utf8)==Data(rhs.name.utf8)}
    var expiresAt:Int64{locator.credentialIssuedAt+86_400_000}
    func encode()->Data{
        let l=locator,s=l.scope
        return Data(["axis/remote-selection/v1",s.endpoint,s.tlsFingerprint,s.runtimeId,s.journalId,l.actorId,l.fingerprint,
                     String(l.actorCreatedAt),String(l.credentialIssuedAt),String(l.slot),l.generation.map(String.init) ?? "-",name].joined(separator:"\n").utf8)
    }
    static func decode(_ raw:Data)throws->Self{
        guard (1...maxBytes).contains(raw.count),let text=String(data:raw,encoding:.utf8),Data(text.utf8)==raw else{throw AxisV2SelectionFailure.invalid}
        let f=text.components(separatedBy:"\n")
        guard f.count==12,f[0]=="axis/remote-selection/v1" else{throw AxisV2SelectionFailure.invalid}
        func number(_ i:Int)throws->Int64{
            guard let n=Int64(f[i]),String(n)==f[i] else{throw AxisV2SelectionFailure.invalid};return n
        }
        do{
            let s=try AxisPinnedRemoteScope(endpoint:f[1],tlsFingerprint:f[2],runtimeId:f[3],journalId:f[4])
            let slot=try number(9)
            guard (0..<Int64(AxisV2CredentialVault.capacity)).contains(slot) else{throw AxisV2SelectionFailure.invalid}
            let l=try AxisV2CredentialLocator(scope:s,actorId:f[5],fingerprint:f[6],actorCreatedAt:number(7),
                   credentialIssuedAt:number(8),slot:Int(slot),generation:f[10]=="-" ? nil:number(10))
            let value=try Self(locator:l,name:f[11])
            guard value.encode()==raw else{throw AxisV2SelectionFailure.invalid}
            return value
        }catch{throw AxisV2SelectionFailure.invalid}
    }
    func isSuccessor(of prior:Self)->Bool{
        let a=locator,b=prior.locator
        return a.scope==b.scope && a.actorId==b.actorId && a.fingerprint==b.fingerprint && a.actorCreatedAt==b.actorCreatedAt &&
               a.slot != b.slot && a.credentialIssuedAt>=b.credentialIssuedAt &&
               (a.generation ?? 0)>(b.generation ?? 0)
    }
}

// Persist before the first possibly dispatched enrollment POST. No code,
// key, token or actor guessed: only scope, exact local handle, invitation and
// display-name digests and expiry. A crash leaves an unknown attempt fence.
struct AxisV2InitialIntent:Equatable,Sendable {
    let handle:String,scope:AxisPinnedRemoteScope,challengeDigest:String,nameDigest:String
    let expiresAt:Int64
    static let maxBytes=768
    init(handle:String,invitation:AxisEnrollmentV2Invitation,name:String)throws{
        guard invitation.mode == .enroll else{throw AxisV2SelectionFailure.invalid}
        try AxisEnrollmentTranscript.validateName(name)
        try self.init(handle:handle,scope:invitation.scope,challengeDigest:invitation.challengeHash,
                      nameDigest:axisEnrollmentSHA256(Data(name.utf8)),expiresAt:invitation.expiresAt)
    }
    private init(handle:String,scope:AxisPinnedRemoteScope,challengeDigest:String,nameDigest:String,expiresAt:Int64)throws{
        func hex(_ s:String)->Bool{s.utf8.count==64 && s.utf8.allSatisfy{(48...57).contains($0)||(97...102).contains($0)}}
        guard let id=UUID(uuidString:handle),id.uuidString.lowercased()==handle,
              hex(challengeDigest),hex(nameDigest),(1...AxisEnrollmentV2Invitation.maxTime).contains(expiresAt)
        else{throw AxisV2SelectionFailure.invalid}
        self.handle=handle;self.scope=scope;self.challengeDigest=challengeDigest;self.nameDigest=nameDigest;self.expiresAt=expiresAt
    }
    func encode()->Data{
        Data(["axis/remote-initial-intent/v1",handle,scope.endpoint,scope.tlsFingerprint,scope.runtimeId,scope.journalId,
              challengeDigest,nameDigest,String(expiresAt)].joined(separator:"\n").utf8)
    }
    static func decode(_ raw:Data)throws->Self{
        guard (1...maxBytes).contains(raw.count),let text=String(data:raw,encoding:.utf8),Data(text.utf8)==raw else{throw AxisV2SelectionFailure.invalid}
        let f=text.components(separatedBy:"\n")
        guard f.count==9,f[0]=="axis/remote-initial-intent/v1",let expiry=Int64(f[8]),String(expiry)==f[8]
        else{throw AxisV2SelectionFailure.invalid}
        let scope=try AxisPinnedRemoteScope(endpoint:f[2],tlsFingerprint:f[3],runtimeId:f[4],journalId:f[5])
        let intent=try Self(handle:f[1],scope:scope,challengeDigest:f[6],nameDigest:f[7],expiresAt:expiry)
        guard intent.encode()==raw else{throw AxisV2SelectionFailure.invalid}
        return intent
    }
    func matches(_ selected:AxisV2SelectedLocator)->Bool{
        let l=selected.locator
        return l.scope==scope && l.generation==nil && l.actorCreatedAt==l.credentialIssuedAt &&
               l.credentialIssuedAt<expiresAt && expiresAt-l.credentialIssuedAt<=300_000 &&
               axisEnrollmentSHA256(Data(selected.name.utf8))==nameDigest
    }
}

protocol AxisV2SelectionStoring:AnyObject {
    func load()throws->AxisV2SelectedLocator?
    func beginInitial(_ intent:AxisV2InitialIntent)throws
    func verifyInitial(_ intent:AxisV2InitialIntent)throws
    func publishInitial(_ next:AxisV2SelectedLocator,intent:AxisV2InitialIntent)throws
    // Actual authenticated newer generation only; initial publication needs
    // its exact durable dispatch fence. No unrestricted replacement.
    func publish(_ next:AxisV2SelectedLocator,expected:AxisV2SelectedLocator?)throws
}

final class AxisV2SelectionFileStore:AxisV2SelectionStoring {
    private static let selected="selected.v1",stage="selected.pending",enrollment="enrollment.pending"
    private let directory:URL,available:()->Bool
    private let protect:(URL)throws->Void,verify:(URL)throws->Void
    private let crashHook:((String)->Void)?
    convenience init(available:@escaping ()->Bool){
        // No I/O here. The channel creates this lazily only on explicit action.
        let base=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
        self.init(directory:base.appendingPathComponent("Axis-Remote-Selection-v1",isDirectory:true),available:available,
                  protect:Self.applyProtection,verify:Self.checkProtection,crashHook:nil)
    }
#if AXIS_V2_SELECTION_TEST
    convenience init(testDirectory:URL,available:@escaping ()->Bool={true},
                     protect:@escaping (URL)throws->Void={_ in},verify:@escaping (URL)throws->Void={_ in},
                     crashHook:((String)->Void)?=nil){
        self.init(directory:testDirectory,available:available,protect:protect,verify:verify,crashHook:crashHook)
    }
#endif
    private init(directory:URL,available:@escaping ()->Bool,protect:@escaping (URL)throws->Void,verify:@escaping (URL)throws->Void,
                 crashHook:((String)->Void)?){
        self.directory=directory;self.available=available;self.protect=protect;self.verify=verify;self.crashHook=crashHook
    }
    private static func applyProtection(_ url:URL)throws{
        try FileManager.default.setAttributes([.protectionKey:FileProtectionType.complete],ofItemAtPath:url.path)
        var copy=url,resources=URLResourceValues();resources.isExcludedFromBackup=true
        try copy.setResourceValues(resources);try checkProtection(url)
    }
    private static func checkProtection(_ url:URL)throws{
        let attrs=try FileManager.default.attributesOfItem(atPath:url.path)
        guard attrs[.protectionKey] as? FileProtectionType == .complete,
              try URL(fileURLWithPath:url.path).resourceValues(forKeys:[.isExcludedFromBackupKey]).isExcludedFromBackup==true
        else{throw AxisV2SelectionFailure.storage}
    }
    private func ready()throws{guard available() else{throw AxisV2SelectionFailure.storage}}
    private func descriptorPath(_ fd:Int32)throws->String{
        var bytes=[CChar](repeating:0,count:Int(MAXPATHLEN))
        guard fcntl(fd,F_GETPATH,&bytes)==0 else{throw AxisV2SelectionFailure.storage}
        return String(cString:bytes)
    }
    private func statFD(_ fd:Int32,type:mode_t,permissions:mode_t,oneLink:Bool)throws->stat{
        var a=stat()
        guard fstat(fd,&a)==0,(a.st_mode&S_IFMT)==type,(a.st_mode&0o777)==permissions,a.st_uid==geteuid(),
              !oneLink || a.st_nlink==1 else{throw AxisV2SelectionFailure.storage}
        return a
    }
    private func same(_ a:stat,_ b:stat)->Bool{
        a.st_dev==b.st_dev && a.st_ino==b.st_ino && a.st_size==b.st_size &&
        a.st_mtimespec.tv_sec==b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec==b.st_mtimespec.tv_nsec
    }
    private func pathMatches(_ fd:Int32,_ dir:Int32,_ leaf:String,_ initial:stat)throws{
        var current=stat()
        guard fstatat(dir,leaf,&current,AT_SYMLINK_NOFOLLOW)==0,same(initial,current),try same(initial,statFD(fd,type:S_IFREG,permissions:0o600,oneLink:true))
        else{throw AxisV2SelectionFailure.conflict}
    }
    private func withDirectory<T>(_ body:(Int32,URL)throws->T)throws->T{
        try ready()
        let parent=directory.deletingLastPathComponent()
        if !FileManager.default.fileExists(atPath:parent.path){
            try FileManager.default.createDirectory(at:parent,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
            let grand=parent.deletingLastPathComponent()
            let fd=open(grand.path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
            guard fd>=0 else{throw AxisV2SelectionFailure.storage};defer{_ = close(fd)}
            guard fsync(fd)==0 else{throw AxisV2SelectionFailure.storage}
        }
        guard let resolved=realpath(parent.path,nil) else{throw AxisV2SelectionFailure.storage}
        defer{free(resolved)}
        let parentPath=String(cString:resolved),p=open(parentPath,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard p>=0 else{throw AxisV2SelectionFailure.storage};defer{_ = close(p)}
        var parentStat=stat()
        guard fstat(p,&parentStat)==0,parentStat.st_uid==geteuid(),(parentStat.st_mode&S_IFMT)==S_IFDIR else{throw AxisV2SelectionFailure.storage}
        let leaf=directory.lastPathComponent
        let created=mkdirat(p,leaf,0o700)==0
        guard created || errno==EEXIST else{throw AxisV2SelectionFailure.storage}
        let d=openat(p,leaf,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC)
        guard d>=0 else{throw AxisV2SelectionFailure.storage};defer{_ = close(d)}
        _=try statFD(d,type:S_IFDIR,permissions:0o700,oneLink:false)
        guard flock(d,LOCK_EX|LOCK_NB)==0 else{throw AxisV2SelectionFailure.conflict}
        defer{_ = flock(d,LOCK_UN)}
        try ready()
        let actual=URL(fileURLWithPath:parentPath,isDirectory:true).appendingPathComponent(leaf,isDirectory:true)
        guard try descriptorPath(d)==actual.path else{throw AxisV2SelectionFailure.storage}
        if created{try protect(actual);guard fsync(d)==0,fsync(p)==0 else{throw AxisV2SelectionFailure.storage}}
        try verify(actual)
        let result=try body(d,actual)
        try ready()
        guard try descriptorPath(d)==actual.path else{throw AxisV2SelectionFailure.conflict}
        return result
    }
    private func noStage(_ dir:Int32)throws{
        var st=stat()
        if fstatat(dir,Self.stage,&st,AT_SYMLINK_NOFOLLOW)==0{throw AxisV2SelectionFailure.unknown}
        guard errno==ENOENT else{throw AxisV2SelectionFailure.storage}
    }
    private func readFile(_ dir:Int32,_ directory:URL,_ leaf:String,maxBytes:Int)throws->Data?{
        try ready()
        let fd=openat(dir,leaf,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC)
        if fd<0{if errno==ENOENT{return nil};throw AxisV2SelectionFailure.storage}
        defer{_ = close(fd)}
        let st=try statFD(fd,type:S_IFREG,permissions:0o600,oneLink:true)
        guard (1...off_t(maxBytes)).contains(st.st_size) else{throw AxisV2SelectionFailure.invalid}
        let url=directory.appendingPathComponent(leaf)
        guard try descriptorPath(fd)==url.path else{throw AxisV2SelectionFailure.conflict}
        try verify(url)
        var data=Data(count:Int(st.st_size)),offset=0
        try data.withUnsafeMutableBytes{buffer in
            while offset<buffer.count{
                let n=Darwin.read(fd,buffer.baseAddress!.advanced(by:offset),buffer.count-offset)
                if n<0 && errno==EINTR{continue}
                guard n>0 else{throw AxisV2SelectionFailure.storage};offset+=n
            }
        }
        try ready();try pathMatches(fd,dir,leaf,st);try verify(url)
        return data
    }
    private func intent(_ d:Int32,_ u:URL)throws->AxisV2InitialIntent?{
        guard let data=try readFile(d,u,Self.enrollment,maxBytes:AxisV2InitialIntent.maxBytes) else{return nil}
        return try AxisV2InitialIntent.decode(data)
    }
    private func noIntent(_ d:Int32,_ u:URL)throws{
        // Any existing fence (including malformed) is an unresolved initial
        // operation, never absence. Don't expose contents or clear it.
        var st=stat()
        if fstatat(d,Self.enrollment,&st,AT_SYMLINK_NOFOLLOW)==0{throw AxisV2SelectionFailure.unknown}
        guard errno==ENOENT else{throw AxisV2SelectionFailure.storage}
    }
    private func read(_ dir:Int32,_ directory:URL,allowOwnStage:Bool=false,allowOwnIntent:Bool=false)throws->AxisV2SelectedLocator?{
        try ready();if !allowOwnStage{try noStage(dir)};if !allowOwnIntent{try noIntent(dir,directory)}
        let data=try readFile(dir,directory,Self.selected,maxBytes:AxisV2SelectedLocator.maxBytes)
        if !allowOwnStage{try noStage(dir)};if !allowOwnIntent{try noIntent(dir,directory)}
        guard let data else{return nil};return try AxisV2SelectedLocator.decode(data)
    }
    func load()throws->AxisV2SelectedLocator?{
        do{return try withDirectory{try read($0,$1)}}catch let e as AxisV2SelectionFailure{throw e}catch{throw AxisV2SelectionFailure.storage}
    }
    func beginInitial(_ pending:AxisV2InitialIntent)throws{
        let data=pending.encode()
        guard try AxisV2InitialIntent.decode(data)==pending else{throw AxisV2SelectionFailure.invalid}
        var created=false
        do{
            try withDirectory{d,u in
                guard try read(d,u)==nil else{throw AxisV2SelectionFailure.conflict}
                try ready()
                let fd=openat(d,Self.enrollment,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0o600)
                guard fd>=0 else{throw AxisV2SelectionFailure.storage}
                created=true;defer{_ = close(fd)}
                let url=u.appendingPathComponent(Self.enrollment)
                _=try statFD(fd,type:S_IFREG,permissions:0o600,oneLink:true)
                guard try descriptorPath(fd)==url.path else{throw AxisV2SelectionFailure.conflict}
                try protect(url)
                try data.withUnsafeBytes{b in
                    var offset=0
                    while offset<b.count{
                        let n=Darwin.write(fd,b.baseAddress!.advanced(by:offset),b.count-offset)
                        if n<0 && errno==EINTR{continue};guard n>0 else{throw AxisV2SelectionFailure.storage};offset+=n
                    }
                }
                guard fsync(fd)==0,fsync(d)==0,try intent(d,u)==pending else{throw AxisV2SelectionFailure.unknown}
                try ready()
            }
        }catch{
            if created{throw AxisV2SelectionFailure.unknown}
            if let e=error as? AxisV2SelectionFailure{throw e};throw AxisV2SelectionFailure.storage
        }
    }
    func verifyInitial(_ pending:AxisV2InitialIntent)throws{
        do{
            try withDirectory{d,u in
                guard try intent(d,u)==pending,try read(d,u,allowOwnIntent:true)==nil else{throw AxisV2SelectionFailure.unknown}
            }
        }catch{throw AxisV2SelectionFailure.unknown}
    }
    func publishInitial(_ next:AxisV2SelectedLocator,intent pending:AxisV2InitialIntent)throws{
        guard pending.matches(next) else{throw AxisV2SelectionFailure.conflict}
        try publishExact(next,expected:nil,pending:pending)
    }
    func publish(_ next:AxisV2SelectedLocator,expected:AxisV2SelectedLocator?)throws{
        guard let expected,next.isSuccessor(of:expected) else{throw AxisV2SelectionFailure.conflict}
        try publishExact(next,expected:expected,pending:nil)
    }
    private func publishExact(_ next:AxisV2SelectedLocator,expected:AxisV2SelectedLocator?,pending:AxisV2InitialIntent?)throws{

        let data=next.encode()
        guard try AxisV2SelectedLocator.decode(data)==next else{throw AxisV2SelectionFailure.invalid}
        var staged=false
        do{
            try withDirectory{d,url in
                if let pending{guard try intent(d,url)==pending else{throw AxisV2SelectionFailure.unknown}}
                guard try read(d,url,allowOwnIntent:pending != nil)==expected else{throw AxisV2SelectionFailure.conflict}
                try ready()
                let fd=openat(d,Self.stage,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0o600)
                guard fd>=0 else{throw AxisV2SelectionFailure.storage}
                staged=true
                defer{_ = close(fd)}
                _=try statFD(fd,type:S_IFREG,permissions:0o600,oneLink:true)
                let temp=url.appendingPathComponent(Self.stage)
                guard try descriptorPath(fd)==temp.path else{throw AxisV2SelectionFailure.conflict}
                try protect(temp)
                try data.withUnsafeBytes{b in
                    var offset=0
                    while offset<b.count{
                        let n=Darwin.write(fd,b.baseAddress!.advanced(by:offset),b.count-offset)
                        if n<0 && errno==EINTR{continue};guard n>0 else{throw AxisV2SelectionFailure.storage};offset+=n
                    }
                }
                try ready()
                let written=try statFD(fd,type:S_IFREG,permissions:0o600,oneLink:true)
                guard written.st_size==off_t(data.count),fsync(fd)==0,fsync(d)==0 else{throw AxisV2SelectionFailure.storage}
                try pathMatches(fd,d,Self.stage,written);try verify(temp)
                crashHook?("beforeRename");try ready()
                if let pending{guard try intent(d,url)==pending else{throw AxisV2SelectionFailure.unknown}}
                guard try read(d,url,allowOwnStage:true,allowOwnIntent:pending != nil)==expected else{throw AxisV2SelectionFailure.unknown}
                try pathMatches(fd,d,Self.stage,written);try verify(temp)
                // Exact prior was read in the same directory lock. A
                // compliant writer cannot race. For initial publication use
                // exclusive rename; update never selects an unrelated actor.
                let code=expected==nil ? renameatx_np(d,Self.stage,d,Self.selected,UInt32(RENAME_EXCL)) : renameat(d,Self.stage,d,Self.selected)
                guard code==0 else{throw AxisV2SelectionFailure.unknown}
                crashHook?("afterRename")
                guard fsync(d)==0,try read(d,url,allowOwnIntent:pending != nil)==next else{throw AxisV2SelectionFailure.unknown}
                if let pending{
                    // Clear only this exact confirmed marker, after BOTH
                    // selected pointer and vault save supplied by caller.
                    // Native store lock is cooperative, not adversarial CAS.
                    guard try intent(d,url)==pending,unlinkat(d,Self.enrollment,0)==0,fsync(d)==0,
                          try read(d,url)==next else{throw AxisV2SelectionFailure.unknown}
                }
                try ready()
            }
        }catch{
            // Never erase a possibly committed selector or stranded stage,
            // or try publication again from the same receipt.
            if staged{throw AxisV2SelectionFailure.unknown}
            if let e=error as? AxisV2SelectionFailure{throw e}
            throw AxisV2SelectionFailure.storage
        }
    }
}
