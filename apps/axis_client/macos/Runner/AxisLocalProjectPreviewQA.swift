// Independent QA-only publisher authority. Never accepts the normal product
// bundle, an Info-only flag, a user path or a renderer-provided authority.
#if AXIS_LOCAL_PROJECT_PREVIEW_QA || AXIS_LOCAL_PROJECT_PREVIEW_QA_TEST
import Foundation
import CoreFoundation
import Security
import CryptoKit
import Darwin

enum AxisLocalPreviewQA {
    static let identifier = AxisLocalPreviewQAPublisher.bundleIdentifier
    private static let identifierPrefix = "com.axis.qa.localProjectPreview."
    private static var configuredIdentity: Bool {
        identifier.hasPrefix(identifierPrefix) && uuid(String(identifier.dropFirst(identifierPrefix.count)))
    }
    static let domain = "axis/native-local-file-preview-qa/v1"
    static let name = "axis-local-preview-qa-public-manifest"
    static let maxBytes = 2048
    static let purpose = "synthetic-read-only-powerbox"
    static let fixtureName = "README.md"
    static let fixtureText = "Axis synthetic preview\nOnly this fixture file is intended for the test.\n"
    static let fixtureBytes = Data(fixtureText.utf8)
    static let fixtureDigest = SHA256.hash(data:fixtureBytes).map{String(format:"%02x",$0)}.joined()
    static func matchesFixtureText(_ text:String)->Bool {
        let bytes=Data(text.utf8)
        return bytes==fixtureBytes && SHA256.hash(data:bytes).map{String(format:"%02x",$0)}.joined()==fixtureDigest
    }
    static func timeParts(_ value:String) -> (UInt64,UInt64)? {
        let parts=value.split(separator:".",omittingEmptySubsequences:false)
        guard parts.count==2,let sec=decimal(String(parts[0])),sec>0,
              let nano=decimal(String(parts[1])),nano<1_000_000_000 else{return nil}
        return(sec,nano)
    }
    static func hex(_ value: String, _ size: Int) -> Bool {
        value.utf8.count == size && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    static func uuid(_ value: String) -> Bool {
        guard value.utf8.count == 36, UUID(uuidString:value)?.uuidString.lowercased() == value else {return false}
        let a = Array(value); return a[14] == "4" && "89ab".contains(a[19])
    }
    static func decimal(_ value: String) -> UInt64? {
        guard let n = UInt64(value), String(n) == value else { return nil }; return n
    }
    static func rootPath(_ value: String) -> Bool {
        let prefix = "/private/tmp/axis-local-preview-qa-"
        guard value.hasPrefix(prefix), value.hasSuffix("/project") else {return false}
        return uuid(String(value.dropFirst(prefix.count).dropLast("/project".count)))
    }
    struct Scope: Equatable {
        let runtime, instance, journal: String
        let port: Int
        let project, session: String
        var dto: [String:Any] { ["runtimeId":runtime,"instanceId":instance,"journalId":journal,"port":port,"projectId":project,"sessionId":session] }
        static func parse(_ raw: Any?) -> Self? {
            guard let d = raw as? [String:Any], Set(d.keys) == ["runtimeId","instanceId","journalId","port","projectId","sessionId"],
                  let r=d["runtimeId"] as? String, let i=d["instanceId"] as? String, let j=d["journalId"] as? String,
                  let p=d["port"] as? NSNumber, CFGetTypeID(p)==CFNumberGetTypeID(), !CFNumberIsFloatType(p),
                  p.compare(NSNumber(value:p.intValue)) == .orderedSame,
                  let project=d["projectId"] as? String, let session=d["sessionId"] as? String,
                  hex(r,64),hex(i,64),hex(j,64),(1024...65535).contains(p.intValue),uuid(project),uuid(session) else{return nil}
            return Scope(runtime:r,instance:i,journal:j,port:p.intValue,project:project,session:session)
        }
    }
    struct Manifest {
        let team, cdhash, revision, digest: String
        let scope: Scope
        let root: String
        let device, inode, birthday, birthNanos, expiry: UInt64
        let fileDevice,fileInode,fileBirth,fileBirthNanos,fileSize,fileMtime,fileMtimeNanos,fileCtime,fileCtimeNanos:UInt64
        var requirement: String { "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\" and cdhash H\"\(cdhash)\"" }
        func matchesRoot(_ path: String, _ info: stat) -> Bool {
            root == path && (info.st_mode&0o777)==0o700 && UInt64(exactly:info.st_dev) == device && UInt64(exactly:info.st_ino) == inode &&
            UInt64(exactly:info.st_birthtimespec.tv_sec) == birthday && UInt64(exactly:info.st_birthtimespec.tv_nsec) == birthNanos
        }
        func matchesFile(_ name:String,_ info:stat)->Bool {
            name==fixtureName && (info.st_mode&S_IFMT)==S_IFREG && (info.st_mode&0o777)==0o600 &&
            info.st_uid==getuid() && info.st_nlink==1 && UInt64(exactly:info.st_dev)==fileDevice &&
            UInt64(exactly:info.st_ino)==fileInode && UInt64(exactly:info.st_size)==fileSize &&
            UInt64(exactly:info.st_birthtimespec.tv_sec)==fileBirth && UInt64(exactly:info.st_birthtimespec.tv_nsec)==fileBirthNanos &&
            UInt64(exactly:info.st_mtimespec.tv_sec)==fileMtime && UInt64(exactly:info.st_mtimespec.tv_nsec)==fileMtimeNanos &&
            UInt64(exactly:info.st_ctimespec.tv_sec)==fileCtime && UInt64(exactly:info.st_ctimespec.tv_nsec)==fileCtimeNanos
        }
    }
    // Pure parser: canonical ASCII LF lines, exact ordering/count, no JSON
    // duplicates or alternate encodings. Signature covers every byte.
    static func parse(_ bytes: Data, key: Data, now: UInt64) -> Manifest? {
        guard configuredIdentity,bytes.count > 64, bytes.count <= maxBytes, key.count == 32, key.contains(where:{$0 != 0}),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation:key) else{return nil}
        let payload = bytes.dropLast(64), signature = bytes.suffix(64)
        guard publicKey.isValidSignature(signature,for:payload),
              payload.allSatisfy({$0 == 10 || (32...126).contains($0)}),
              let text=String(data:payload,encoding:.ascii),text.hasSuffix("\n") else{return nil}
        let f=text.dropLast().split(separator:"\n",omittingEmptySubsequences:false).map(String.init)
        guard f.count==25, f[0]==domain, f[1]==identifier, f[2]==purpose,
              f[3].utf8.count==10,f[3].utf8.allSatisfy({(65...90).contains($0)||(48...57).contains($0)}),
              hex(f[4],40),hex(f[5],40),hex(f[6],64),hex(f[7],64),hex(f[8],64),
              let port=decimal(f[9]),(1024...65535).contains(port),uuid(f[10]),uuid(f[11]),rootPath(f[12]),
              let dev=decimal(f[13]),dev>0,let ino=decimal(f[14]),ino>0,
              let born=decimal(f[15].components(separatedBy:".").first ?? ""),born>0,
              let nanos=decimal(f[15].components(separatedBy:".").last ?? ""),nanos<1_000_000_000,
              f[15]=="\(born).\(nanos)",let expiry=decimal(f[16]),expiry>now,expiry-now<=3600,
              f[17]==fixtureName,let fileDev=decimal(f[18]),fileDev==dev,let fileIno=decimal(f[19]),fileIno>0,
              let fileBorn=timeParts(f[20]),let fileSize=decimal(f[21]),fileSize==fixtureText.utf8.count,
              let fileMtime=timeParts(f[22]),let fileCtime=timeParts(f[23]),f[24]==fixtureDigest else{return nil}
        return Manifest(team:f[3],cdhash:f[4],revision:f[5],digest:SHA256.hash(data:payload).map{String(format:"%02x",$0)}.joined(),scope:Scope(runtime:f[6],instance:f[7],journal:f[8],port:Int(port),project:f[10],session:f[11]),root:f[12],device:dev,inode:ino,birthday:born,birthNanos:nanos,expiry:expiry,fileDevice:fileDev,fileInode:fileIno,fileBirth:fileBorn.0,fileBirthNanos:fileBorn.1,fileSize:fileSize,fileMtime:fileMtime.0,fileMtimeNanos:fileMtime.1,fileCtime:fileCtime.0,fileCtimeNanos:fileCtime.1)
    }
    static func bytes(_ value:String) -> Data? {
        guard value.utf8.count <= maxBytes*2, value.utf8.count > 128, value.count%2==0,
              hex(value,value.utf8.count) else{return nil}
        var result=Data();var i=value.startIndex
        while i < value.endIndex {let end=value.index(i,offsetBy:2);guard let n=UInt8(value[i..<end],radix:16) else{return nil};result.append(n);i=end}
        return result
    }
    private static func now() -> UInt64 { UInt64(max(0,Date().timeIntervalSince1970)) }
    private static var publicKey: Data? {
        let s=AxisLocalPreviewQAPublisher.publicKeyHex
        guard hex(s,64) else{return nil}
        var result=Data();var i=s.startIndex
        while i < s.endIndex {let end=s.index(i,offsetBy:2);guard let n=UInt8(s[i..<end],radix:16) else{return nil};result.append(n);i=end}
        return result.contains(where:{$0 != 0}) ? result : nil
    }
    private static func coarseBundle() -> Bool {
        guard configuredIdentity,Bundle.main.bundleIdentifier==identifier,
              let revision=Bundle.main.object(forInfoDictionaryKey:"AxisSourceRevision") as? String,hex(revision,40) else{return false}
        return AxisLocalPreviewAvailability.exactBoolean(Bundle.main.object(forInfoDictionaryKey:"AxisLocalProjectPreviewQAEnabled"))==true
    }
    private static func selfValid(_ m:Manifest) -> Bool {
        guard coarseBundle(), Bundle.main.object(forInfoDictionaryKey:"AxisSourceRevision") as? String==m.revision,
              AxisLocalPreviewAvailability.exactBoolean(Bundle.main.object(forInfoDictionaryKey:"AxisLocalProjectPreviewQAEnabled"))==true,
              let task=SecTaskCreateFromSelf(nil) else{return false}
        var code:SecCode?, staticCode:SecStaticCode?, requirement:SecRequirement?, info:CFDictionary?
        guard SecRequirementCreateWithString(m.requirement as CFString,[],&requirement)==errSecSuccess,let requirement,
              SecCodeCopySelf([],&code)==errSecSuccess,let code,SecCodeCheckValidity(code,[],requirement)==errSecSuccess,
              SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL,[],&staticCode)==errSecSuccess,let staticCode,
              SecStaticCodeCheckValidity(staticCode,SecCSFlags(rawValue:kSecCSStrictValidate|kSecCSCheckNestedCode|kSecCSCheckAllArchitectures),requirement)==errSecSuccess,
              SecCodeCopySigningInformation(staticCode,SecCSFlags(rawValue:kSecCSSigningInformation),&info)==errSecSuccess,
              let d=info as? [String:Any],let flags=d[kSecCodeInfoFlags as String] as? NSNumber,
              SecCodeSignatureFlags(rawValue:flags.uint32Value).contains(.runtime),
              let ent=d[kSecCodeInfoEntitlementsDict as String] as? [String:Any],
              ent["com.apple.security.files.bookmarks.app-scope"]==nil else{return false}
        return AxisLocalPreviewAvailability.allowedEntitlements(ent,team:m.team,bundle:identifier) {
            SecTaskCopyValueForEntitlement(task,$0 as CFString,nil)
        }
    }
    private static func ownDirectory() -> Int32? {
        let path=NSHomeDirectory()
        guard coarseBundle(),let home=getpwuid(getuid())?.pointee.pw_dir else{return nil}
        let expected=String(cString:home)+"/Library/Containers/\(identifier)/Data"
        guard path==expected,let resolved=realpath(path,nil) else{return nil}
        defer{free(resolved)}
        guard String(cString:resolved)==path else{return nil}
        let fd=open(path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW_ANY|O_CLOEXEC)
        guard fd>=0 else{return nil}
        var a=stat(),b=stat()
        guard fstat(fd,&a)==0,lstat(path,&b)==0,a.st_dev==b.st_dev,a.st_ino==b.st_ino,a.st_uid==getuid(),(a.st_mode&S_IFMT)==S_IFDIR,(a.st_mode&0o022)==0 else{close(fd);return nil}
        return fd
    }
    private static func stValid(_ s:stat,_ size:Int)->Bool {
        (s.st_mode&S_IFMT)==S_IFREG && s.st_uid==getuid() && s.st_nlink==1 && (s.st_mode&0o777)==0o600 && s.st_size==size
    }
    private static func read(_ dir:Int32)->Data? {
        let fd=openat(dir,name,O_RDONLY|O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC);guard fd>=0 else{return nil};defer{close(fd)}
        var a=stat(),b=stat(),c=stat()
        guard fstat(fd,&a)==0,a.st_size>64,a.st_size<=maxBytes,stValid(a,Int(a.st_size)) else{return nil}
        var data=Data(count:Int(a.st_size)),at=0
        data.withUnsafeMutableBytes { p in while at<p.count {let n=Darwin.read(fd,p.baseAddress!.advanced(by:at),p.count-at);if n<=0{break};at+=n} }
        var extra:UInt8=0
        guard at==data.count,Darwin.read(fd,&extra,1)==0,fstat(fd,&b)==0,fstatat(dir,name,&c,AT_SYMLINK_NOFOLLOW)==0,
              stValid(b,at),stValid(c,at),a.st_ino==b.st_ino,a.st_ino==c.st_ino,a.st_dev==b.st_dev,a.st_dev==c.st_dev,
              a.st_mtimespec.tv_sec==b.st_mtimespec.tv_sec,a.st_mtimespec.tv_nsec==b.st_mtimespec.tv_nsec,
              a.st_mtimespec.tv_sec==c.st_mtimespec.tv_sec,a.st_mtimespec.tv_nsec==c.st_mtimespec.tv_nsec else{return nil}
        return data
    }
    static func current()->Manifest? {
        guard coarseBundle(),let key=publicKey,let dir=ownDirectory() else{return nil};defer{close(dir)}
        guard let data=read(dir),let m=parse(data,key:key,now:now()),selfValid(m) else{return nil}
        return m
    }
    // Public signed bytes only; atomic exclusive publish. No overwrite or
    // user-provided path. Normal GUI startup cannot provision implicitly.
    static func provisionIfRequested()->Int32? {
        let args=CommandLine.arguments
        guard args.contains("--provision-local-preview-qa-manifest") else{return nil}
        guard args.count==3,args[1]=="--provision-local-preview-qa-manifest",
              let data=bytes(args[2]),let key=publicKey,let m=parse(data,key:key,now:now()),selfValid(m),
              let dir=ownDirectory() else{return 77}
        defer{close(dir)}
        var existing=stat()
        guard fstatat(dir,name,&existing,AT_SYMLINK_NOFOLLOW) != 0,errno==ENOENT else{return 77}
        let stage=".axis-local-preview-qa-"+UUID().uuidString.lowercased()
        let fd=openat(dir,stage,O_WRONLY|O_CREAT|O_EXCL|O_NOFOLLOW|O_CLOEXEC,0o600)
        guard fd>=0 else{return 77}
        var published=false
        defer{close(fd);if !published{unlinkat(dir,stage,0)}}
        var at=0;data.withUnsafeBytes{p in while at<p.count{let n=Darwin.write(fd,p.baseAddress!.advanced(by:at),p.count-at);if n<=0{break};at+=n}}
        var st=stat()
        guard at==data.count,fchmod(fd,0o600)==0,fstat(fd,&st)==0,stValid(st,at),fsync(fd)==0,
              renameatx_np(dir,stage,dir,name,UInt32(RENAME_EXCL))==0 else{return 77}
        published=true
        guard fsync(dir)==0,read(dir)==data else{return 78}
        return 0
    }
}
#endif
