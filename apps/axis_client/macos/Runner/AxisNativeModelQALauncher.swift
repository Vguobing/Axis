// Standalone opt-in QA launch boundary. Not registered with Flutter, not
// enabled in the installed app. No shell, arbitrary executable/model path,
// prompt, credential, production helper, or actual model invocation here.
import AppKit
import Foundation
import CryptoKit
import Security
import Darwin

enum AxisNativeQALaunchOutcome: String {
    case unavailable, invalid, cancelled, expired, scopeChanged, alreadyUsed
    case launchRequested, launchUnknown
}
private enum AxisNativeQAError: Error { case invalid, root, tree, hash, signature, entitlements, plist }
private func qaHex(_ s: String) -> Bool {
    s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
}
private func qaUUID(_ s: String) -> Bool {
    guard s.utf8.count == 36, let u = UUID(uuidString: s) else { return false }
    let chars = Array(s.utf8)
    return u.uuidString.lowercased() == s && chars[14] == 52 && [56,57,97,98].contains(chars[19])
}
private func qaSHA(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
private func qaExact(_ d: [String: Any], _ keys: [String]) -> Bool { Set(d.keys) == Set(keys) }
private func qaInt(_ v: Any?) -> Int64? {
    guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
          !CFNumberIsFloatType(n) else { return nil }
    return n.int64Value
}
private func qaResolved(_ p:String)->String? {
    guard let resolved=Darwin.realpath(p,nil) else{return nil}
    defer{free(resolved)}
    return String(cString:resolved)
}
private func qaCanonical(_ p: String) -> Bool { qaResolved(p)==p }
private func qaStat(_ path: String) throws -> stat {
    var s = stat()
    guard lstat(path, &s) == 0, qaCanonical(path), s.st_uid == getuid(),
          (s.st_mode & 0o022) == 0, s.st_ino > 0 else { throw AxisNativeQAError.invalid }
    return s
}
private func qaIdentity(_ s: stat) -> String {
    [String(s.st_dev),String(s.st_ino),String(s.st_mode),String(s.st_uid),String(s.st_nlink),
     String(s.st_size),String(s.st_mtimespec.tv_sec),String(s.st_mtimespec.tv_nsec),
     String(s.st_ctimespec.tv_sec),String(s.st_ctimespec.tv_nsec),String(s.st_birthtimespec.tv_sec),
     String(s.st_birthtimespec.tv_nsec)].joined(separator: ":")
}
private func qaHashFile(_ path: String) throws -> (String, String) {
    let s = try qaStat(path), before = qaIdentity(s)
    guard (s.st_mode & S_IFMT) == S_IFREG, s.st_nlink == 1, s.st_size > 0, s.st_size <= 64*1024*1024
    else { throw AxisNativeQAError.invalid }
    let fd = open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
    guard fd >= 0 else { throw AxisNativeQAError.invalid }
    defer { Darwin.close(fd) }
    var opened = stat()
    guard fstat(fd, &opened) == 0, qaIdentity(opened) == before else { throw AxisNativeQAError.invalid }
    var hash = SHA256(), offset = 0, buffer = [UInt8](repeating: 0, count: 256*1024)
    while offset < Int(s.st_size) {
        let want = min(buffer.count, Int(s.st_size)-offset)
        let count = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, want, off_t(offset)) }
        guard count > 0 && count <= want else { throw AxisNativeQAError.invalid }
        hash.update(data: Data(buffer.prefix(count))); offset += count
    }
    guard fstat(fd, &opened) == 0, qaIdentity(opened) == before,
          try qaIdentity(qaStat(path)) == before else { throw AxisNativeQAError.invalid }
    return (hash.finalize().map { String(format: "%02x", $0) }.joined(), before)
}

private func qaReadSmall(_ path: String) throws -> Data {
    let before=try qaStat(path)
    guard (before.st_mode&S_IFMT)==S_IFREG,before.st_nlink==1,before.st_size>0,before.st_size<=65536
    else{throw AxisNativeQAError.invalid}
    let fd=open(path,O_RDONLY|O_NOFOLLOW|O_NONBLOCK)
    guard fd>=0 else{throw AxisNativeQAError.invalid};defer{Darwin.close(fd)}
    var actual=stat(),bytes=[UInt8](repeating:0,count:Int(before.st_size)),offset=0
    guard fstat(fd,&actual)==0,qaIdentity(actual)==qaIdentity(before) else{throw AxisNativeQAError.invalid}
    while offset<bytes.count{
        let want=bytes.count-offset
        let n=bytes.withUnsafeMutableBytes{pread(fd,$0.baseAddress!.advanced(by:offset),want,off_t(offset))}
        guard n>0,n<=want else{throw AxisNativeQAError.invalid};offset+=n
    }
    guard fstat(fd,&actual)==0,qaIdentity(actual)==qaIdentity(before),
          try qaIdentity(qaStat(path))==qaIdentity(before) else{throw AxisNativeQAError.invalid}
    return Data(bytes)
}

struct AxisNativeQAManifest {
    static let leaves = [
        "Contents/Frameworks/libggml-base.1.dylib","Contents/Frameworks/libggml.1.dylib",
        "Contents/Frameworks/libllama.1.dylib","Contents/Frameworks/libomp.dylib",
        "Contents/Info.plist","Contents/MacOS/AxisLocalModelQA",
        "Contents/Resources/CPU/libggml-cpu-apple_m1.so","Contents/_CodeSignature/CodeResources"
    ]
    private static let directories = ["","Contents","Contents/Frameworks","Contents/MacOS",
        "Contents/Resources","Contents/Resources/CPU","Contents/_CodeSignature"]
    let root: String
    let bundleID: String
    let digest: String
    let files: [String: String]
    var appURL: URL { URL(fileURLWithPath: root + "/AxisLocalModelQA.app", isDirectory: true) }
    init(root: String, bundleID: String, digest: String, files: [String: String]) throws {
        let prefix = "/private/tmp/axis-local-model-qa."
        let suffix = String(root.dropFirst(prefix.count))
        let bundlePrefix = "com.axis.qa.localmodel.light-fixed."
        guard root.hasPrefix(prefix),suffix.utf8.count == 6,
              suffix.utf8.allSatisfy({ (48...57).contains($0)||(65...90).contains($0)||(97...122).contains($0) }),
              bundleID.hasPrefix(bundlePrefix),qaUUID(String(bundleID.dropFirst(bundlePrefix.count))),
              qaHex(digest),Set(files.keys) == Set(Self.leaves),files.values.allSatisfy(qaHex)
        else { throw AxisNativeQAError.invalid }
        let encoded = try JSONSerialization.data(withJSONObject: ["axis-native-qa-manifest-v1",bundleID,
            Self.leaves.map { [$0,files[$0]!] }],options:[.withoutEscapingSlashes])
        guard qaSHA(encoded) == digest else { throw AxisNativeQAError.invalid }
        self.root=root;self.bundleID=bundleID;self.digest=digest;self.files=files
    }
    // Native identity is independently captured/rechecked in this process.
    // Does not claim protection from actively hostile same-user mutation.
    func verify() throws -> [String: String] {
        let rootStat:stat;do{rootStat=try qaStat(root)}catch{throw AxisNativeQAError.root}
        guard (rootStat.st_mode & S_IFMT) == S_IFDIR, (rootStat.st_mode & 0o777) == 0o700
        else { throw AxisNativeQAError.root }
        let app = appURL.path
        func tree() throws -> [String: String] {
            var entries: [String:String] = [:], leaves = Set<String>(), dirs = Set<String>()
            func walk(_ rel: String) throws {
                let path = rel.isEmpty ? app : app + "/" + rel
                let s = try qaStat(path)
                guard entries.count < 16 else { throw AxisNativeQAError.invalid }
                entries[rel] = qaIdentity(s)
                if (s.st_mode & S_IFMT) == S_IFDIR {
                    dirs.insert(rel)
                    for name in try FileManager.default.contentsOfDirectory(atPath: path).sorted() {
                        guard !name.isEmpty, name != ".", name != "..",name.utf8.allSatisfy({
                            (48...57).contains($0)||(65...90).contains($0)||(97...122).contains($0)||[45,46,95].contains($0)
                        }) else { throw AxisNativeQAError.invalid }
                        try walk(rel.isEmpty ? name : rel + "/" + name)
                    }
                } else if (s.st_mode & S_IFMT) == S_IFREG { leaves.insert(rel) }
                else { throw AxisNativeQAError.invalid }
            }
            try walk("")
            guard leaves == Set(Self.leaves), dirs == Set(Self.directories) else { throw AxisNativeQAError.invalid }
            return entries
        }
        let initial:[String:String];do{initial=try tree()}catch{throw AxisNativeQAError.tree}
        for leaf in Self.leaves {
            let (actual, identity) = try qaHashFile(app + "/" + leaf)
            guard actual == files[leaf],initial[leaf] == identity else { throw AxisNativeQAError.hash }
        }
        var staticCode: SecStaticCode?
        let flags = SecCSFlags(rawValue: kSecCSCheckNestedCode | kSecCSStrictValidate | kSecCSCheckAllArchitectures)
        guard SecStaticCodeCreateWithPath(appURL as CFURL, [], &staticCode) == errSecSuccess,
              let code = staticCode, SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess
        else { throw AxisNativeQAError.signature }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue:kSecCSSigningInformation), &info) == errSecSuccess,
              let values = info as? [String:Any],values[kSecCodeInfoIdentifier as String] as? String == bundleID,
              let ent = values[kSecCodeInfoEntitlementsDict as String] as? [String:Any],
              qaExact(ent,["com.apple.security.app-sandbox","com.apple.security.files.user-selected.read-only"]),
              ent.values.allSatisfy({ value in
                  guard let n=value as? NSNumber else { return false }
                  return CFGetTypeID(n)==CFBooleanGetTypeID() && n.boolValue
              })
        else { throw AxisNativeQAError.entitlements }
        let plistData = try qaReadSmall(app + "/Contents/Info.plist")
        guard qaSHA(plistData)==files["Contents/Info.plist"],let plist = try PropertyListSerialization.propertyList(from: plistData,options:[],format:nil) as? [String:Any],
              plist["CFBundleIdentifier"] as? String == bundleID,
              plist["CFBundleExecutable"] as? String == "AxisLocalModelQA",
              plist["AxisQAReceiptProtocol"] as? String == "container-model-v1",
              plist["AxisQAProfile"] as? String == "light-fixed",
              try tree() == initial,try qaIdentity(qaStat(root)) == qaIdentity(rootStat)
        else { throw AxisNativeQAError.plist }
        var result=initial;result["<root>"]=qaIdentity(rootStat);return result
    }
}

struct AxisNativeQAScope: Equatable {
    static let model = "qwen2.5-coder:0.5b-instruct-q4_k_m"
    static let modelDigest = "1d9614638d18024d0fbb36575a15f1302a3adf044df10345688ec4f6e1c4ff32"
    static let promptDigest = qaSHA(Data("Return only the integer: 17 + 25 = ?".utf8))
    static let keys = ["journalId","runtimeId","instanceId","actorId","projectId","sessionId","requestId","approvalId",
        "engineId","modelId","modelDigest","modelBytes","inputDigest","manifestDigest"]
    let strings: [String:String]
    init(_ raw: [String:Any]) throws {
        guard qaExact(raw,Self.keys),qaInt(raw["modelBytes"]) == 491400064 else { throw AxisNativeQAError.invalid }
        var s: [String:String]=[:]
        for k in Self.keys where k != "modelBytes" {
            guard let v=raw[k] as? String else { throw AxisNativeQAError.invalid };s[k]=v
        }
        guard ["journalId","runtimeId","instanceId","requestId","approvalId","manifestDigest"].allSatisfy({qaHex(s[$0]!) }),
              s["actorId"] == "host-admin",qaUUID(s["projectId"]!),qaUUID(s["sessionId"]!),
              s["engineId"] == "llama-cpp-local",s["modelId"] == Self.model,
              s["modelDigest"] == Self.modelDigest,s["inputDigest"] == Self.promptDigest
        else { throw AxisNativeQAError.invalid }
        strings=s
    }
}
private struct AxisNativeQATicket {
    let scope: AxisNativeQAScope
    let args: [String]
    let expires: Int64
    let socketIdentity: String
    init(raw: [String:Any], manifest: AxisNativeQAManifest, expected: AxisNativeQAScope, now: Int64) throws {
        guard qaExact(raw,["bundleId","manifestDigest","args","scope","expiresAt"]),
          raw["bundleId"] as? String == manifest.bundleID,raw["manifestDigest"] as? String == manifest.digest,
          expected.strings["manifestDigest"] == manifest.digest,
          let r=raw["scope"] as? [String:Any], let a=raw["args"] as? [String],a.count==6,
          let expiry=qaInt(raw["expiresAt"]),now>0,now<=Int64.max-120000,expiry>now,expiry<=now+120000,
          try AxisNativeQAScope(r)==expected,qaHex(a[5])
        else { throw AxisNativeQAError.invalid }
        for p in a.prefix(4) {
            guard !p.isEmpty,p.utf8.count<=5,p.utf8.allSatisfy({(48...57).contains($0)}),
                  let n=Int(p),n>=1024,n<=65535,String(n)==p else { throw AxisNativeQAError.invalid }
        }
        socketIdentity=try Self.socket(a[4]);scope=expected;args=a;expires=expiry
    }
    static func socket(_ path: String) throws -> String {
        let prefix="/private/tmp/axis-offline-probe.",suffix="/proxy.sock"
        guard path.hasPrefix(prefix),path.hasSuffix(suffix),path.utf8.count == prefix.utf8.count+6+suffix.utf8.count
        else { throw AxisNativeQAError.invalid }
        let mid=path.dropFirst(prefix.count).dropLast(suffix.count)
        guard mid.utf8.allSatisfy({(48...57).contains($0)||(65...90).contains($0)||(97...122).contains($0)}) else { throw AxisNativeQAError.invalid }
        let root=String(path.dropLast(suffix.count)),ds=try qaStat(root),ss=try qaStat(path)
        guard (ds.st_mode&S_IFMT)==S_IFDIR,(ds.st_mode&0o777)==0o700,(ss.st_mode&S_IFMT)==S_IFSOCK
        else { throw AxisNativeQAError.invalid }
        // Private parent and non-group-writable socket are both required.
        return qaIdentity(ds)+"|"+qaIdentity(ss)
    }
}

@MainActor
final class AxisNativeModelQALauncher {
    typealias Opener = (URL,[String],@escaping (Bool)->Void)->Void
    private let enabled: Bool
    private let manifest: AxisNativeQAManifest?
    private let confirm: ()->Bool
    private let opener: Opener
    private let now: ()->Int64
    private let monotonic: ()->TimeInterval
    private var usedRequests=Set<String>(),usedApprovals=Set<String>(),usedNonces=Set<String>(),pending: UUID?
    private var finishPending: ((AxisNativeQALaunchOutcome)->Void)?
    init(enabled: Bool=false,manifest: AxisNativeQAManifest?=nil,
         confirm: (() -> Bool)?=nil,opener: Opener?=nil,
         now: @escaping ()->Int64={Int64(Date().timeIntervalSince1970*1000)},
         monotonic: @escaping ()->TimeInterval={ProcessInfo.processInfo.systemUptime}) {
        self.enabled=enabled;self.manifest=manifest;self.now=now;self.monotonic=monotonic
        self.confirm=confirm ?? {
            let alert=NSAlert()
            alert.messageText="运行一次本地模型验证？"
            alert.informativeText="仅打开已验证的独立本地模型测试程序。稍后你仍须选择固定模型文件并明确点击运行。不会自动重试或切换云模型。"
            alert.addButton(withTitle:"打开测试程序");alert.addButton(withTitle:"取消")
            return alert.runModal() == .alertFirstButtonReturn
        }
        self.opener=opener ?? { url,args,done in
            let config=NSWorkspace.OpenConfiguration()
            config.activates=true;config.arguments=args
            config.allowsRunningApplicationSubstitution=false;config.createsNewApplicationInstance=true
            NSWorkspace.shared.openApplication(at:url,configuration:config){ running,error in
                let matches=error==nil && running?.bundleURL.flatMap({qaResolved($0.path)})==url.path && qaCanonical(url.path) &&
                    running?.bundleIdentifier == manifest?.bundleID && running?.bundleIdentifier != nil
                DispatchQueue.main.async { done(matches) }
            }
        }
    }
    static func preflight(raw:[String:Any],manifest:AxisNativeQAManifest,expected:AxisNativeQAScope,now:Int64)->Bool {
        (try? AxisNativeQATicket(raw:raw,manifest:manifest,expected:expected,now:now)) != nil
    }
    // Invoked only by a future verified desktop user-gesture handler.
    // Current scope must be revalidated by that trusted caller, not supplied
    // as a boolean from HTTP/Flutter. Ticket can't authorise itself.
    func launch(raw: [String:Any],expected: AxisNativeQAScope,isCurrent: @escaping ()->Bool,
                completion: @escaping (AxisNativeQALaunchOutcome)->Void) {
        guard enabled,let manifest=manifest else { completion(.unavailable);return }
        guard pending==nil else { completion(.alreadyUsed);return }
        let start=now(),uptime=monotonic()
        let t:AxisNativeQATicket,identity:[String:String]
        do{t=try AxisNativeQATicket(raw:raw,manifest:manifest,expected:expected,now:start);identity=try manifest.verify()}
        catch{completion(.invalid);return}
        let request=expected.strings["requestId"]!,approval=expected.strings["approvalId"]!,nonce=t.args[5]
        guard usedRequests.count<64,!usedRequests.contains(request),!usedApprovals.contains(approval),!usedNonces.contains(nonce) else { completion(.alreadyUsed);return }
        guard isCurrent() else { completion(.scopeChanged);return }
        // Host ticket was already consumed. Reserve this local attempt even
        // on cancellation; never replay with a different nonce.
        usedRequests.insert(request);usedApprovals.insert(approval);usedNonces.insert(nonce)
        let operation=UUID();pending=operation
        func finish(_ result: AxisNativeQALaunchOutcome){
            guard pending==operation else{return};pending=nil;finishPending=nil;completion(result)
        }
        finishPending=finish
        func fresh() -> Bool {
            let wall=now(),mono=monotonic()
            return wall>=start&&wall<t.expires&&mono>=uptime&&mono-uptime<Double(t.expires-start)/1000
        }
        guard fresh() else {finish(.expired);return}
        guard confirm() else {finish(.cancelled);return}
        guard pending==operation else{return}
        guard fresh() else {finish(.expired);return}
        guard isCurrent() else {finish(.scopeChanged);return}
        do {
            guard try manifest.verify()==identity,try AxisNativeQATicket.socket(t.args[4])==t.socketIdentity
            else{finish(.invalid);return}
        }catch{finish(.invalid);return}
        guard fresh() else {finish(.expired);return}
        guard isCurrent() else {finish(.scopeChanged);return}
        // Native opener is called once only, with the trusted fixed URL and
        // exact six probe args; a callback is launch evidence, not inference.
        DispatchQueue.main.asyncAfter(deadline:.now()+10) { [weak self] in
            guard self?.pending==operation else{return};finish(.launchUnknown)
        }
        opener(manifest.appURL,t.args){ [weak self] ok in
            guard self?.pending==operation else{return}
            finish(ok&&fresh()&&isCurrent() ? .launchRequested : .launchUnknown)
        }
    }
    func cancelPending(){finishPending?(.launchUnknown)}
}
