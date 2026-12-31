import Foundation
import Darwin

private enum TestFailure: Error { case failed }
private func require(_ ok: Bool, _ stage: String) throws {
    if !ok { print("FAIL " + stage); throw TestFailure.failed }
}
private func expect(_ reason: AxisLocalModelFileGrantError, _ stage: String, _ operation: () throws -> Void) throws {
    do { try operation(); try require(false, stage) }
    catch let e as AxisLocalModelFileGrantError { try require(e == reason, stage) }
}
private func expectAny(_ reasons: [AxisLocalModelFileGrantError], _ stage: String, _ operation: () throws -> Void) throws {
    do { try operation(); try require(false, stage) }
    catch let e as AxisLocalModelFileGrantError { try require(reasons.contains(e), stage) }
}

private final class Clock {
    var wall: Int64 = 1_000_000
    var monotonic: UInt64 = 3_000_000
}
private final class Scope {
    var begins = 0
    var ends = 0
    var allow = true
    func start() -> Bool { begins += 1; return allow }
    func stop() { ends += 1 }
}
private let key = String(repeating:"a",count:64)
private let other = String(repeating:"b",count:64)
private func intent(_ clock: Clock) throws -> AxisLocalModelFileIntent {
    try AxisLocalModelFileIntent(id:key,issuedAtMs:clock.wall,expiresAtMs:clock.wall+20_000)
}
private func open(_ url: URL, scope: Scope, clock: Clock, lease: AxisLocalModelFileIntent? = nil) throws -> AxisLocalModelFileGrant {
    let current: AxisLocalModelFileIntent
    if let lease = lease { current = lease } else { current = try intent(clock) }
    return try AxisLocalModelFileGrant.fixtureSelectedURL(url,intent:current,
        wallClock:{ clock.wall },monotonicClock:{ clock.monotonic },
        startScope:{ scope.start() },stopScope:{ scope.stop() })
}
private func fixture(_ root: URL, _ name: String, length: Int = 32, version: UInt8 = 3) throws -> URL {
    let url = root.appendingPathComponent(name)
    var bytes = Data(repeating:0,count:max(length,8))
    bytes.replaceSubrange(0..<8,with:[0x47,0x47,0x55,0x46,version,0,0,0])
    try bytes.write(to:url,options:.withoutOverwriting)
    try require(Darwin.chmod(url.path,0o600)==0,"fixture permissions")
    return url
}

@main struct Test {
    static func main() throws {
        // Standalone executable receives only its own newly created private
        // temporary fixture root from the script, not a user-selected file.
        guard CommandLine.arguments.count == 2 else { throw TestFailure.failed }
        let root=URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        var st=stat()
        try require(lstat(root.path,&st)==0&&(st.st_mode&S_IFMT)==S_IFDIR&&(st.st_mode&0o777)==0o700&&st.st_uid==getuid(),"fixture root")
        let original = try fixture(root,"fixture-private-label.gguf")
        let originalBytes = try Data(contentsOf:original)

        // Exact opaque intent shape/deadline, permission scope balance, no
        // selected URL/name/path/bookmark in safe display response.
        try expect(.invalidIntent,"bad intent"){ _=try AxisLocalModelFileIntent(id:"not-an-id",issuedAtMs:1,expiresAtMs:2) }
        try expect(.invalidIntent,"oversized lease"){ _=try AxisLocalModelFileIntent(id:key,issuedAtMs:1,expiresAtMs:120_002) }
        do {
            let scope=Scope(),clock=Clock()
            let grant=try open(original,scope:scope,clock:clock)
            let metadata=grant.presentation.safeResponse
            try require(Set(metadata.keys)==Set(["label","sizeBytes","status"]) &&
                        metadata["label"] as? String=="GGUF" &&
                        metadata["sizeBytes"] as? Int64==32 &&
                        metadata["status"] as? String=="header_checked_only","bounded display projection")
            var borrowed:Int32 = -1
            let count=try grant.withReadOnlyDescriptor(intentID:key) { fd in
                borrowed=fd
                try require((fcntl(fd,F_GETFL)&O_ACCMODE)==O_RDONLY && (fcntl(fd,F_GETFD)&FD_CLOEXEC) != 0,"fd flags")
                var data=Data(count:32)
                let n=data.withUnsafeMutableBytes{ pread(fd,$0.baseAddress,32,0) }
                try require(n==32 && data==originalBytes,"exact descriptor bytes")
                try require(scope.begins==1&&scope.ends==0,"scope held during borrow")
                try expect(.alreadyUsed,"nested duplicate claim"){ _=try grant.withReadOnlyDescriptor(intentID:key){_ in 0} }
                return n
            }
            try require(count==32&&scope.ends==1,"scope closure once")
            try require(fcntl(borrowed,F_GETFD)==(-1)&&errno==EBADF,"borrowed descriptor closed")
            try expect(.alreadyUsed,"duplicate claim"){ _=try grant.withReadOnlyDescriptor(intentID:key){_ in 0} }
            grant.cancel()
            try require(scope.ends==1,"post success revoke idempotent")
        }

        // Scope unavailable / malformed URL / expired lease opens no file.
        do {
            let scope=Scope(),clock=Clock();scope.allow=false
            try expect(.scopeUnavailable,"scope failure"){ _=try open(original,scope:scope,clock:clock) }
            try require(scope.begins==1&&scope.ends==0,"unacquired scope not released")
            let untouched=Scope()
            try expect(.invalidSelection,"non-file URL"){ _=try open(URL(string:"https://invalid.example/model.gguf")!,scope:untouched,clock:clock) }
            try require(untouched.begins==0,"URL rejected before scope")
            let expired=try intent(clock);clock.wall=expired.expiresAtMs
            try expect(.expired,"expired before selection"){ _=try open(original,scope:untouched,clock:clock,lease:expired) }
            try require(untouched.begins==0,"expired rejected before scope")
        }

        // File type, final symlink, hard link, FIFO, unsafe mode, invalid
        // format, short/oversized sparse files. Every acquired scope releases.
        let invalid=try fixture(root,"bad-version.gguf",version:1)
        let short=try fixture(root,"short.gguf",length:12)
        let magic=try fixture(root,"bad-magic.gguf")
        try Data(repeating:0,count:32).write(to:magic)
        let symlink=root.appendingPathComponent("alias.gguf")
        try require(symlink.path.withCString { dst in original.path.withCString { Darwin.symlink($0,dst) } }==0,"symlink fixture")
        let hardSource=try fixture(root,"hard-original.gguf")
        let hard=root.appendingPathComponent("hard-link.gguf")
        try require(link(hardSource.path,hard.path)==0,"hardlink fixture")
        let fifo=root.appendingPathComponent("fifo.gguf")
        try require(mkfifo(fifo.path,0o600)==0,"FIFO fixture")
        let directory=root.appendingPathComponent("folder.gguf",isDirectory:false)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false)
        let writable=try fixture(root,"world-writable.gguf")
        try require(chmod(writable.path,0o622)==0,"unsafe mode fixture")
        let oversized=try fixture(root,"oversized.gguf")
        // Sparse logical size only: do not allocate model weights.
        let bigfd=Darwin.open(oversized.path,O_WRONLY|O_NOFOLLOW)
        try require(bigfd>=0,"oversized fixture fd")
        let truncateResult=ftruncate(bigfd,off_t(AxisLocalModelFileGrant.maxSize+1));Darwin.close(bigfd)
        try require(truncateResult==0,"oversized sparse fixture")
        for (label,url,error) in [
            ("unsupported version",invalid,AxisLocalModelFileGrantError.format),
            ("short file",short,.size),("bad magic",magic,.format),
            ("symlink",symlink,.identity),("hardlink",hard,.identity),
            ("FIFO",fifo,.identity),("directory",directory,.identity),
            ("writable",writable,.identity),("oversized",oversized,.size),
        ] {
            let scope=Scope(),clock=Clock()
            try expect(error,label){ _=try open(url,scope:scope,clock:clock) }
            try require(scope.begins==1&&scope.ends==1,"failed acquisition scope releases")
        }

        // Lease is bound to exact intent, not just age; cancellation before
        // and during a lend releases exactly once. Clock rollback cannot
        // extend the monotonic deadline. Expiry during transfer fails closed.
        do {
            let scope=Scope(),clock=Clock(),grant=try open(original,scope:scope,clock:clock)
            try expect(.invalidIntent,"wrong intent revokes"){ _=try grant.withReadOnlyDescriptor(intentID:other){_ in 0} }
            try expect(.cancelled,"wrong intent no replay"){ _=try grant.withReadOnlyDescriptor(intentID:key){_ in 0} }
            try require(scope.ends==1,"wrong intent release")
        }
        do {
            let scope=Scope(),clock=Clock(),grant=try open(original,scope:scope,clock:clock)
            grant.cancel();grant.cancel()
            try expect(.cancelled,"cancel before lend"){ _=try grant.withReadOnlyDescriptor(intentID:key){_ in 0} }
            try require(scope.ends==1,"cancel releases once")
        }
        do {
            let scope=Scope(),clock=Clock(),grant=try open(original,scope:scope,clock:clock)
            try expect(.cancelled,"cancel while lending"){
                _=try grant.withReadOnlyDescriptor(intentID:key){fd in
                    grant.cancel()
                    try require(fcntl(fd,F_GETFD)>=0&&scope.ends==0,"active borrow not force closed")
                    return 0
                }
            }
            try require(scope.ends==1,"cancel unwind releases")
        }
        do {
            let scope=Scope(),clock=Clock(),grant=try open(original,scope:scope,clock:clock)
            clock.monotonic+=20_000_000_000
            // Wall clock deliberately not advanced.
            try expect(.expired,"monotonic expiry"){ _=try grant.withReadOnlyDescriptor(intentID:key){_ in 0} }
            try require(scope.ends==1,"expired releases")
        }
        do {
            let scope=Scope(),clock=Clock(),grant=try open(original,scope:scope,clock:clock)
            try expect(.expired,"expiry while lending"){
                _=try grant.withReadOnlyDescriptor(intentID:key){_ in clock.wall += 20_000;return 0}
            }
            try require(scope.ends==1,"expiry unwind releases")
        }

        // An unused production-style lease releases its actual held fd and
        // OS-scope callback automatically at its monotonic deadline, even
        // if no borrower later invokes it. Only fake scope callbacks are used.
        do {
            let now = Int64(Date().timeIntervalSince1970 * 1_000)
            let short = try AxisLocalModelFileIntent(id:key,issuedAtMs:now,expiresAtMs:now+250)
            let signal = DispatchSemaphore(value:0)
            let grant = try AxisLocalModelFileGrant.fixtureSelectedURL(original,intent:short,
                wallClock:{ Int64(Date().timeIntervalSince1970 * 1_000) },
                monotonicClock:{ DispatchTime.now().uptimeNanoseconds },
                startScope:{ true },stopScope:{ signal.signal() },autoExpire:true)
            try require(signal.wait(timeout:.now()+3) == .success,"idle expiry releases scope without borrow")
            try expect(.expired,"idle expiry rejects borrow"){ _=try grant.withReadOnlyDescriptor(intentID:key){_ in 0} }
            grant.cancel()
            try require(signal.wait(timeout:.now()+0.05) == .timedOut,"idle expiry release only once")
        }

        // File replaced before lend, source mutation during lend, transfer
        // errors, and deinit all fail closed without pretending an import.
        do {
            let source=try fixture(root,"replace.gguf")
            let scope=Scope(),clock=Clock(),grant=try open(source,scope:scope,clock:clock)
            try FileManager.default.moveItem(at:source,to:root.appendingPathComponent("old-replace.gguf"))
            _=try fixture(root,"replace.gguf")
            var invoked=false
            try expect(.changed,"replacement before borrow"){
                _=try grant.withReadOnlyDescriptor(intentID:key){_ in invoked=true;return 0}
            }
            try require(!invoked&&scope.ends==1,"replaced never lent")
        }
        do {
            let source=try fixture(root,"changed.gguf")
            let scope=Scope(),clock=Clock(),grant=try open(source,scope:scope,clock:clock)
            try expect(.changed,"source changed during borrow"){
                _=try grant.withReadOnlyDescriptor(intentID:key){_ in
                    let fd=Darwin.open(source.path,O_WRONLY|O_APPEND|O_NOFOLLOW)
                    try require(fd>=0,"mutation fixture fd")
                    var b:UInt8=9
                    let n=Darwin.write(fd,&b,1);Darwin.close(fd)
                    try require(n==1,"mutation fixture append")
                    return 0
                }
            }
            try require(scope.ends==1,"changed scope release")
        }
        do {
            let scope=Scope(),clock=Clock(),grant=try open(original,scope:scope,clock:clock)
            try expect(.transferFailed,"transfer error bounded"){ _=try grant.withReadOnlyDescriptor(intentID:key){_ in throw TestFailure.failed } as Int }
            try require(scope.ends==1,"transfer error release")
        }
        do {
            let scope=Scope(),clock=Clock()
            var grant:AxisLocalModelFileGrant?=try open(original,scope:scope,clock:clock)
            try require(grant != nil,"grant exists")
            grant=nil
            try require(scope.ends==1,"deinit release")
        }
        try require(try Data(contentsOf:original)==originalBytes,"original remains unchanged")
        print("PASS synthetic native GGUF grant: intent, scope, FD, types, size, expiry, cancel, change, one-use")
    }
}
