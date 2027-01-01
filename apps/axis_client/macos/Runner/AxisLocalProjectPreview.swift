// One-time, native-only PowerBox folder preview. No registration, bookmark,
// engine, network, host API, file writes, path arguments or content callbacks.
import Cocoa
import CoreFoundation
import Security
import Darwin
#if !AXIS_LOCAL_PROJECT_PREVIEW_TEST
import FlutterMacOS
#endif

enum AxisLocalPreviewFailure: Error { case denied, changed, unreadable, limited }

private func previewSameObject(_ a: stat, _ b: stat) -> Bool {
    a.st_dev == b.st_dev && a.st_ino == b.st_ino &&
    a.st_birthtimespec.tv_sec == b.st_birthtimespec.tv_sec &&
    a.st_birthtimespec.tv_nsec == b.st_birthtimespec.tv_nsec
}
private func previewSameFile(_ a: stat, _ b: stat) -> Bool {
    previewSameObject(a, b) && a.st_mode == b.st_mode && a.st_uid == b.st_uid &&
    a.st_nlink == b.st_nlink && a.st_size == b.st_size && a.st_flags == b.st_flags &&
    a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec &&
    a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec && a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec
}

private func previewHidden(_ value: stat) -> Bool { (value.st_flags & UInt32(UF_HIDDEN)) != 0 }
private func previewForbiddenScalar(_ value: Unicode.Scalar, allowWhitespace: Bool = false) -> Bool {
    let n = value.value
    if allowWhitespace && [9,10,13].contains(n) { return false }
    return n < 32 || (127...159).contains(n) || value.properties.generalCategory == .format
}

enum AxisLocalPreviewTransition: Equatable {
    case proceed, ignoreLate, revoke
    static func decide(stamp: UInt64, generation: UInt64, authority: Bool) -> Self {
        guard stamp == generation else { return .ignoreLate }
        return authority ? .proceed : .revoke
    }
}

struct AxisLocalPreviewRow {
    let name: String
    let folder: Bool
    let readable: Bool
    fileprivate let evidence: stat
}
struct AxisLocalPreviewListing {
    let rows: [AxisLocalPreviewRow]
    let limited: Bool
}

/// FD is retained for the native-only preview lifetime. Revocation takes
/// effect immediately at every boundary; an already executing OS syscall
/// may finish before the worker releases its last reference.
final class AxisLocalPreviewLease: @unchecked Sendable {
    static let maxRows = 100, maxScanned = 512, maxBytes = 64 * 1024
    let displayPath: String
    private let fd: Int32
    private let root: stat
    private let url: URL
    private let scoped: Bool
    private let lock = NSLock()
    private var revoked = false
    private let expires = ProcessInfo.processInfo.systemUptime + 300

    init(selectedURL: URL) throws {
        let path = selectedURL.path
        let realHome = getpwuid(getuid()).flatMap { $0.pointee.pw_dir }.map { String(cString: $0) }
        guard selectedURL.isFileURL, (selectedURL.host ?? "") == "" || selectedURL.host == "localhost",
              selectedURL.user == nil, selectedURL.password == nil, selectedURL.query == nil, selectedURL.fragment == nil,
              path.hasPrefix("/"), path != "/", path != "/Users", path != NSHomeDirectory(), path != realHome,
              path.utf8.count <= 4096, !path.unicodeScalars.contains(where: { previewForbiddenScalar($0) }),
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { throw AxisLocalPreviewFailure.denied }
        let scoped = selectedURL.startAccessingSecurityScopedResource()
        do {
            var before = stat()
            guard lstat(path, &before) == 0, (before.st_mode & S_IFMT) == S_IFDIR else { throw AxisLocalPreviewFailure.denied }
            let opened = try Self.openRoot(path)
            do {
                var info = stat(), after = stat(), mount = statfs()
                guard fstat(opened, &info) == 0, lstat(path, &after) == 0,
                      previewSameObject(before, info), previewSameObject(info, after),
                      fstatfs(opened, &mount) == 0,
                      (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid(),
                      (info.st_mode & 0o022) == 0, !previewHidden(info),
                      (mount.f_flags & UInt32(MNT_LOCAL)) != 0 else { throw AxisLocalPreviewFailure.denied }
                self.fd = opened; self.root = info
                self.url = selectedURL; self.scoped = scoped; self.displayPath = path
            } catch { Darwin.close(opened); throw error }
        } catch {
            if scoped { selectedURL.stopAccessingSecurityScopedResource() }
            throw error
        }
    }
    deinit {
        Darwin.close(fd)
        if scoped { url.stopAccessingSecurityScopedResource() }
    }
    #if AXIS_LOCAL_PROJECT_PREVIEW_QA || AXIS_LOCAL_PROJECT_PREVIEW_QA_TEST
    func matchesQA(_ m: AxisLocalPreviewQA.Manifest) -> Bool { m.matchesRoot(displayPath,root) }
    private func qaMembers(_ m:AxisLocalPreviewQA.Manifest) throws {
        try validateRoot()
        guard matchesQA(m) else{throw AxisLocalPreviewFailure.changed}
        let scan=openat(fd,".",O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK)
        guard scan>=0 else{throw AxisLocalPreviewFailure.changed}
        guard let stream=fdopendir(scan) else{close(scan);throw AxisLocalPreviewFailure.changed}
        defer{closedir(stream)}
        var names=Set<String>()
        while true {
            guard current() else{throw AxisLocalPreviewFailure.changed};errno=0
            guard let entry=readdir(stream) else{if errno != 0{throw AxisLocalPreviewFailure.changed};break}
            let name=withUnsafePointer(to:&entry.pointee.d_name){$0.withMemoryRebound(to:CChar.self,capacity:Int(MAXNAMLEN)+1){String(validatingUTF8:$0)}}
            guard let name,[".","..",AxisLocalPreviewQA.fixtureName].contains(name),names.insert(name).inserted else{throw AxisLocalPreviewFailure.changed}
        }
        guard names==Set([".","..",AxisLocalPreviewQA.fixtureName]) else{throw AxisLocalPreviewFailure.changed}
        var member=stat()
        guard fstatat(fd,AxisLocalPreviewQA.fixtureName,&member,AT_SYMLINK_NOFOLLOW)==0,
              m.matchesFile(AxisLocalPreviewQA.fixtureName,member),!previewHidden(member) else{throw AxisLocalPreviewFailure.changed}
        try validateRoot()
    }
    func qaListing(_ m:AxisLocalPreviewQA.Manifest) throws -> AxisLocalPreviewListing {
        do {
            // Raw member scans before AND after the generic bounded listing.
            // This explicitly rejects extras including otherwise-hidden rows.
            try qaMembers(m)
            let result=try listing()
            guard !result.limited,result.rows.count==1,let row=result.rows.first,row.readable,
                  m.matchesFile(row.name,row.evidence) else{throw AxisLocalPreviewFailure.changed}
            try qaMembers(m)
            return result
        } catch {revoke();throw AxisLocalPreviewFailure.changed}
    }
    func qaRead(_ row:AxisLocalPreviewRow,_ m:AxisLocalPreviewQA.Manifest)throws->String {
        do {
            guard let actual=try qaListing(m).rows.first,previewSameFile(row.evidence,actual.evidence),row.name==actual.name else{throw AxisLocalPreviewFailure.changed}
            let text=try read(actual)
            // Swift string equality allows Unicode canonical equivalence.
            // Verify literal UTF-8 bytes AND actual SHA against the fixed fixture.
            guard AxisLocalPreviewQA.matchesFixtureText(text),
                  let after=try qaListing(m).rows.first,previewSameFile(actual.evidence,after.evidence) else{throw AxisLocalPreviewFailure.changed}
            return text
        } catch {revoke();throw AxisLocalPreviewFailure.changed}
    }
    #endif
    func revoke() { lock.lock(); revoked = true; lock.unlock() }
    var isActive: Bool { current() }
    private func current() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return !revoked && ProcessInfo.processInfo.systemUptime < expires
    }
    private static func openRoot(_ path: String) throws -> Int32 {
        // Darwin's O_NOFOLLOW_ANY rejects symbolic links at any component.
        // No fallback to realpath or the weaker final-component O_NOFOLLOW.
        let result = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard result >= 0 else { throw AxisLocalPreviewFailure.denied }
        return result
    }
    private func validateRoot() throws {
        do {
            guard current() else { throw AxisLocalPreviewFailure.changed }
            let check = try Self.openRoot(displayPath)
            defer { Darwin.close(check) }
            var a = stat(), b = stat()
            guard fstat(check, &a) == 0, fstat(fd, &b) == 0,
                  previewSameObject(root, a), previewSameObject(root, b),
                  (a.st_mode & S_IFMT) == S_IFDIR, a.st_uid == getuid(), (a.st_mode & 0o022) == 0,
                  a.st_flags == root.st_flags, b.st_flags == root.st_flags, !previewHidden(a),
                  current() else { throw AxisLocalPreviewFailure.changed }
        } catch {
            // A renamed/replaced root does not regain this grant if it comes back.
            revoke()
            throw AxisLocalPreviewFailure.changed
        }
    }
    private static func safeName(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." && !value.hasPrefix(".") &&
        value.utf8.count <= 255 && !value.contains("/") && !value.contains("\\") &&
        !value.unicodeScalars.contains { previewForbiddenScalar($0) }
    }
    private static func textName(_ value: String) -> Bool {
        let name = value.lowercased()
        if ["readme", "license", "makefile"].contains(name) { return true }
        let suffix = (name as NSString).pathExtension
        return ["txt","md","json","yaml","yml","toml","swift","dart","js","ts","mjs",
                "c","h","py","rs","go","css","html","xml","csv"].contains(suffix)
    }
    func listing() throws -> AxisLocalPreviewListing {
        try validateRoot()
        // Open a separate descriptor relative to the authorized FD; dup would
        // share a directory stream offset with the original across refreshes.
        let streamFD = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard streamFD >= 0 else { throw AxisLocalPreviewFailure.unreadable }
        guard let stream = fdopendir(streamFD) else { Darwin.close(streamFD); throw AxisLocalPreviewFailure.unreadable }
        defer { closedir(stream) }
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        var rows: [AxisLocalPreviewRow] = [], scanned = 0, limited = false
        while true {
            guard current() else { throw AxisLocalPreviewFailure.changed }
            if scanned >= Self.maxScanned || rows.count >= Self.maxRows || ProcessInfo.processInfo.systemUptime >= deadline {
                limited = true; break
            }
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 { throw AxisLocalPreviewFailure.unreadable }; break
            }
            scanned += 1
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(validatingUTF8: $0) }
            }
            guard let name, Self.safeName(name) else { continue }
            var info = stat()
            guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_dev == root.st_dev, !previewHidden(info) else { continue }
            let kind = info.st_mode & S_IFMT
            guard kind == S_IFDIR || kind == S_IFREG else { continue }
            let folder = kind == S_IFDIR
            let readable = !folder && info.st_uid == getuid() && info.st_nlink == 1 && (info.st_mode & 0o022) == 0 &&
                info.st_size >= 0 && info.st_size <= Self.maxBytes && Self.textName(name)
            rows.append(AxisLocalPreviewRow(name: name, folder: folder, readable: readable, evidence: info))
        }
        try validateRoot()
        rows.sort { $0.folder != $1.folder ? $0.folder : $0.name < $1.name }
        return AxisLocalPreviewListing(rows: rows, limited: limited)
    }
    func read(_ row: AxisLocalPreviewRow) throws -> String {
        do { return try readCurrent(row) }
        catch AxisLocalPreviewFailure.changed {
            revoke()
            throw AxisLocalPreviewFailure.changed
        }
    }
    private func readCurrent(_ row: AxisLocalPreviewRow) throws -> String {
        try validateRoot()
        guard row.readable, !row.folder, Self.safeName(row.name), Self.textName(row.name) else { throw AxisLocalPreviewFailure.denied }
        var entry = stat()
        guard fstatat(fd, row.name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
              previewSameFile(entry, row.evidence), !previewHidden(entry) else { throw AxisLocalPreviewFailure.changed }
        let file = openat(fd, row.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { throw AxisLocalPreviewFailure.changed }
        defer { Darwin.close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_dev == root.st_dev, info.st_nlink == 1, info.st_uid == getuid(), (info.st_mode & 0o022) == 0,
              info.st_size >= 0, info.st_size <= Self.maxBytes, !previewHidden(info), previewSameFile(entry, info) else { throw AxisLocalPreviewFailure.changed }
        let size = Int(info.st_size)
        var data = Data(count: size), offset = 0, failed = false
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        data.withUnsafeMutableBytes { buffer in
            while offset < size {
                if !current() || ProcessInfo.processInfo.systemUptime >= deadline { failed = true; break }
                let n = Darwin.read(file, buffer.baseAddress!.advanced(by: offset), size - offset)
                if n <= 0 { failed = true; break }; offset += n
            }
        }
        var extra: UInt8 = 0, after = stat(), currentEntry = stat()
        guard current(), !failed, offset == size, Darwin.read(file, &extra, 1) == 0,
              fstat(file, &after) == 0, fstatat(fd, row.name, &currentEntry, AT_SYMLINK_NOFOLLOW) == 0,
              previewSameFile(info, after), previewSameFile(after, currentEntry) else { throw AxisLocalPreviewFailure.changed }
        try validateRoot()
        guard let text = String(data: data, encoding: .utf8),
              !text.unicodeScalars.contains(where: { previewForbiddenScalar($0, allowWhitespace: true) })
        else { throw AxisLocalPreviewFailure.unreadable }
        return text
    }
}

enum AxisLocalPreviewCommand {
    case availability, choose(english: Bool), show(String), cancelAll
    static func validHandle(_ value: String) -> Bool {
        value.count == 36 && UUID(uuidString: value)?.uuidString.lowercased() == value
    }
    static func parse(_ method: String, _ raw: Any?) throws -> Self {
        switch method {
        case "availability": guard raw == nil else { throw AxisLocalPreviewFailure.denied }; return .availability
        case "cancelAll": guard raw == nil else { throw AxisLocalPreviewFailure.denied }; return .cancelAll
        case "choose":
            guard let args = raw as? [String:Any], Set(args.keys) == ["english"],
                  let value = args["english"] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { throw AxisLocalPreviewFailure.denied }
            return .choose(english: value.boolValue)
        case "show":
            guard let args = raw as? [String:Any], Set(args.keys) == ["handle"],
                  let handle = args["handle"] as? String, validHandle(handle) else { throw AxisLocalPreviewFailure.denied }
            return .show(handle)
        default: throw AxisLocalPreviewFailure.denied
        }
    }
}

// Normal product only; no alternate/QA identifier in this source channel.
// Development builds remain closed unless an independently reviewed,
/// Apple-issued Team signature and the signed explicit policy both match.
enum AxisLocalPreviewAvailability {
    static let identifier = "com.axis.local.axisClient"
    // No approved publisher or exact binary anchor exists for this source.
    // These are independent release-policy pins, not values read from Info.plist.
    static let approvedPublisherTeam: String? = nil
    static let approvedPublisherCDHash: String? = nil
    static let sandbox = "com.apple.security.app-sandbox"
    static let readOnly = "com.apple.security.files.user-selected.read-only"
    static let optionalBooleanKeys = [
        "com.apple.security.files.bookmarks.app-scope",
        "com.apple.security.network.client"
    ]
    static let falseOnlyKeys = ["get-task-allow", "com.apple.security.get-task-allow"]
    static func exactBoolean(_ value: Any?) -> Bool? {
        guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
        return n.boolValue
    }
    static func requirement(configuration: Any?, team: Any?, bundle: String?,
                            approvedTeam: String?, approvedCDHash: String?) -> String? {
        guard bundle == identifier, exactBoolean(configuration) == true,
              let approvedTeam, approvedTeam.utf8.count == 10,
              approvedTeam.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) }),
              let team = team as? String, team == approvedTeam,
              let hash = approvedCDHash, hash.utf8.count == 40,
              hash.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(approvedTeam)\" and cdhash H\"\(hash)\""
    }
    // Fail closed on *all* unreviewed entitlements including broad file access,
    // automation and temporary exceptions, even when required bits also match.
    static func allowedEntitlements(_ signed: [String:Any], team: String, bundle: String = identifier,
                                    task: (String) -> Any?) -> Bool {
        for key in [sandbox,readOnly] {
            guard exactBoolean(signed[key]) == true, exactBoolean(task(key)) == true else { return false }
        }
        for key in optionalBooleanKeys {
            guard (signed[key] == nil && task(key) == nil) ||
                (exactBoolean(signed[key]) != nil && exactBoolean(signed[key]) == exactBoolean(task(key))) else { return false }
        }
        for key in [
            "com.apple.security.files.user-selected.read-write",
            "com.apple.security.files.downloads.read-write",
            "com.apple.security.files.downloads.read-only",
            "com.apple.security.files.all.read-write",
            "com.apple.security.automation.apple-events",
            "com.apple.security.network.server"
        ] {
            guard signed[key] == nil, task(key) == nil else { return false }
        }
        for key in falseOnlyKeys {
            guard (signed[key] == nil || exactBoolean(signed[key]) == false),
                  (task(key) == nil || exactBoolean(task(key)) == false) else { return false }
        }
        for (key,value) in signed {
            switch key {
            case sandbox,readOnly: continue
            case "com.apple.developer.team-identifier":
                guard value as? String == team, task(key) as? String == team else { return false }
            case "application-identifier","com.apple.application-identifier":
                guard value as? String == "\(team).\(bundle)", task(key) as? String == "\(team).\(bundle)" else { return false }
            default:
                guard optionalBooleanKeys.contains(key) || falseOnlyKeys.contains(key) else { return false }
            }
        }
        return true
    }
}

#if !AXIS_LOCAL_PROJECT_PREVIEW_TEST
@MainActor
final class AxisLocalProjectPreviewChannel: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private weak var window: NSWindow?
    private let channel: FlutterMethodChannel
    private var picker: NSOpenPanel?, sheet: NSPanel?, lease: AxisLocalPreviewLease?
    private var handle: String?, generation: UInt64 = 0
    #if AXIS_LOCAL_PROJECT_PREVIEW_QA
    private var qaManifestDigest: String?
    #endif
    private var english = false
    private var rows: [AxisLocalPreviewRow] = []
    private var table: NSTableView?, output: NSTextView?, status: NSTextField?, openButton: NSButton?
    private var operation = false
    private var showReply: FlutterResult?
    private var expiry: DispatchWorkItem?
    private var observers: [NSObjectProtocol] = []
    private func tr(_ zh: String, _ en: String) -> String { english ? en : zh }

    init(window: NSWindow, messenger: FlutterBinaryMessenger) {
        self.window = window
        channel = FlutterMethodChannel(name: "axis/local-project-preview-v1", binaryMessenger: messenger)
        super.init()
        channel.setMethodCallHandler { [weak self] call, reply in
            DispatchQueue.main.async { self?.receive(call, reply) ?? reply(FlutterError(code: "unavailable", message: nil, details: nil)) }
        }
        for (name, object) in [
            (NSApplication.willResignActiveNotification, NSApp as AnyObject),
            (NSWindow.willCloseNotification, window as AnyObject),
            (NSWindow.didMiniaturizeNotification, window as AnyObject)
        ] {
            observers.append(NotificationCenter.default.addObserver(forName:name, object:object, queue:.main) { [weak self] _ in
                MainActor.assumeIsolated { self?.finish("changed") }
            })
        }
    }
    deinit {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        expiry?.cancel()
        lease?.revoke()
        channel.setMethodCallHandler(nil)
    }
    private static func available() -> Bool {
        #if AXIS_LOCAL_PROJECT_PREVIEW_QA
        return AxisLocalPreviewQA.current() != nil
        #else
        guard let team = AxisLocalPreviewAvailability.approvedPublisherTeam,
              let task = SecTaskCreateFromSelf(nil),
              let check = AxisLocalPreviewAvailability.requirement(
                configuration: Bundle.main.object(forInfoDictionaryKey: "AxisLocalProjectPreviewEnabled"),
                team: Bundle.main.object(forInfoDictionaryKey: "AxisLocalProjectPreviewTeamIdentifier"),
                bundle: Bundle.main.bundleIdentifier,
                approvedTeam: team, approvedCDHash: AxisLocalPreviewAvailability.approvedPublisherCDHash
              ) else { return false }
        var code: SecCode?, requirement: SecRequirement?, staticCode: SecStaticCode?, info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(check as CFString, [], &requirement) == errSecSuccess,
              let requirement, SecCodeCheckValidity(code, [], requirement) == errSecSuccess,
              SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &staticCode) == errSecSuccess,
              let staticCode,
              SecStaticCodeCheckValidity(staticCode, SecCSFlags(rawValue:kSecCSStrictValidate | kSecCSCheckAllArchitectures), requirement) == errSecSuccess,
              SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue:kSecCSSigningInformation), &info) == errSecSuccess,
              let signed = info as? [String:Any],
              let entitlements = signed[kSecCodeInfoEntitlementsDict as String] as? [String:Any] else { return false }
        return AxisLocalPreviewAvailability.allowedEntitlements(entitlements, team:team) {
            SecTaskCopyValueForEntitlement(task, $0 as CFString, nil)
        }
        #endif
    }
    private func current(_ stamp: UInt64) -> Bool {
        #if AXIS_LOCAL_PROJECT_PREVIEW_QA
        guard let m=AxisLocalPreviewQA.current(),qaManifestDigest==m.digest,
              lease.map({$0.matchesQA(m)}) ?? true else{return false}
        #endif
        return generation == stamp && Self.available() && window?.isVisible == true &&
            window?.isMiniaturized == false && NSApp.isActive && (lease?.isActive ?? true)
    }
    // A stale worker never touches a newer sheet. A failure for the current
    // generation must revoke immediately, not await the five-minute expiry.
    private func requireCurrent(_ stamp: UInt64) -> Bool {
        switch AxisLocalPreviewTransition.decide(stamp:stamp,generation:generation,authority:current(stamp)) {
        case .proceed: return true
        case .ignoreLate: return false
        case .revoke: finish("changed"); return false
        }
    }
    private func finish(_ outcome: String) {
        generation &+= 1
        #if AXIS_LOCAL_PROJECT_PREVIEW_QA
        qaManifestDigest=nil
        #endif
        expiry?.cancel(); expiry = nil
        lease?.revoke(); lease = nil; handle = nil; operation = false; rows = []
        if let picker { self.picker = nil; picker.cancel(nil) }
        if let sheet { self.sheet = nil; if window?.attachedSheet === sheet { window?.endSheet(sheet) }; sheet.orderOut(nil) }
        output?.string = ""; table = nil; output = nil; status = nil; openButton = nil
        let reply = showReply; showReply = nil; reply?(["state": outcome])
    }
    private func receive(_ call: FlutterMethodCall, _ reply: @escaping FlutterResult) {
        do {
            #if AXIS_LOCAL_PROJECT_PREVIEW_QA
            if call.method == "qaScope", call.arguments == nil {
                reply(AxisLocalPreviewQA.current()?.scope.dto); return
            }
            let command: AxisLocalPreviewCommand
            if call.method == "choose" {
                guard let args=call.arguments as? [String:Any],Set(args.keys)==["english","qaScope"],
                      let m=AxisLocalPreviewQA.current(),AxisLocalPreviewQA.Scope.parse(args["qaScope"])==m.scope
                else { throw AxisLocalPreviewFailure.denied }
                command=try AxisLocalPreviewCommand.parse("choose",["english":args["english"] ?? NSNull()])
            } else { command=try AxisLocalPreviewCommand.parse(call.method,call.arguments) }
            #else
            let command=try AxisLocalPreviewCommand.parse(call.method,call.arguments)
            #endif
            switch command {
            case .availability: reply(["available": Self.available()])
            case .cancelAll: finish("changed"); reply(nil)
            case .choose(let english):
                guard Self.available(), let window, window.isVisible, NSApp.isActive,
                      window.attachedSheet == nil, picker == nil, sheet == nil, lease == nil else { throw AxisLocalPreviewFailure.denied }
                #if AXIS_LOCAL_PROJECT_PREVIEW_QA
                guard let m=AxisLocalPreviewQA.current(),
                      let args=call.arguments as? [String:Any],AxisLocalPreviewQA.Scope.parse(args["qaScope"])==m.scope else{throw AxisLocalPreviewFailure.denied}
                qaManifestDigest=m.digest
                #endif
                self.english = english
                generation &+= 1; let stamp = generation
                let panel = NSOpenPanel(); picker = panel
                panel.canChooseDirectories = true; panel.canChooseFiles = false
                panel.allowsMultipleSelection = false; panel.resolvesAliases = false
                #if AXIS_LOCAL_PROJECT_PREVIEW_QA
                if let qa=AxisLocalPreviewQA.current() {
                    panel.directoryURL=URL(fileURLWithPath:qa.root,isDirectory:true).deletingLastPathComponent()
                }
                #endif
                panel.prompt = tr("仅本次选择", "Choose once")
                #if AXIS_LOCAL_PROJECT_PREVIEW_QA
                panel.message = tr("请选择独立验证目录中的 project 文件夹；只读取合成文件。", "Choose the project folder in the isolated QA directory; synthetic files only.")
                #else
                panel.message = tr("选择目录，仅在本机预览第一层文件。不会绑定项目、上传或记住授权。", "Choose a folder for a local, one-level preview. No project binding, upload or remembered access.")
                #endif
                panel.beginSheetModal(for: window) { [weak self] response in
                    guard let self else { reply(nil); return }
                    guard self.generation == stamp else { reply(nil); return }
                    self.picker = nil
                    guard self.requireCurrent(stamp) else { reply(nil); return }
                    guard response == .OK, panel.urls.count == 1, let url = panel.url else { reply(nil); return }
                    do {
                        #if AXIS_LOCAL_PROJECT_PREVIEW_QA
                        guard let qa=AxisLocalPreviewQA.current(),url.path==qa.root else { throw AxisLocalPreviewFailure.denied }
                        #endif
                        let lease = try AxisLocalPreviewLease(selectedURL: url)
                        #if AXIS_LOCAL_PROJECT_PREVIEW_QA
                        guard lease.matchesQA(qa) else {lease.revoke();throw AxisLocalPreviewFailure.denied}
                        #endif
                        let id = UUID().uuidString.lowercased()
                        self.lease = lease; self.handle = id
                        let expiry = DispatchWorkItem { [weak self] in self?.finish("changed") }
                        self.expiry = expiry; DispatchQueue.main.asyncAfter(deadline: .now() + 300, execute: expiry)
                        reply(["handle": id])
                    } catch { self.finish("failed"); reply(FlutterError(code: "unavailable", message: nil, details: nil)) }
                }
            case .show(let id):
                guard requireCurrent(generation), let window, window.attachedSheet == nil,
                      handle == id, let lease, sheet == nil, showReply == nil else { throw AxisLocalPreviewFailure.denied }
                showReply = reply
                buildSheet(window, lease)
                loadListing(lease)
            }
        } catch { finish("failed"); reply(FlutterError(code: "unavailable", message: nil, details: nil)) }
    }
    private func verify(_ stamp: UInt64, completion: @escaping (Bool) -> Void) {
        guard requireCurrent(stamp), let id = handle else { completion(false); return }
        var done = false
        func settle(_ ok: Bool) { guard !done else { return }; done = true; completion(ok && requireCurrent(stamp) && handle == id) }
        channel.invokeMethod("verifyCurrent", arguments: ["handle":id]) { value in
            DispatchQueue.main.async {
                let ok = value as? NSNumber
                settle(ok.map { CFGetTypeID($0) == CFBooleanGetTypeID() && $0.boolValue } ?? false)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now()+8) { settle(false) }
    }
    private func loadListing(_ lease: AxisLocalPreviewLease) {
        let stamp = generation; operation = true
        status?.stringValue = tr("正在核对并读取目录…", "Verifying and listing folder…")
        verify(stamp) { [weak self] ok in
            guard let self, self.requireCurrent(stamp), ok else { if self?.generation == stamp { self?.finish("changed") }; return }
            DispatchQueue.global(qos: .userInitiated).async {
                #if AXIS_LOCAL_PROJECT_PREVIEW_QA
                let result = Result {
                    guard let m=AxisLocalPreviewQA.current() else{throw AxisLocalPreviewFailure.changed}
                    return try lease.qaListing(m)
                }
                #else
                let result = Result { try lease.listing() }
                #endif
                DispatchQueue.main.async {
                    guard self.requireCurrent(stamp) else { return }
                    self.verify(stamp) { ok in
                        guard self.requireCurrent(stamp), ok else { if self.generation == stamp { self.finish("changed") }; return }
                        self.operation = false
                        switch result {
                        case .success(let listing):
                            self.rows = listing.rows; self.table?.reloadData()
                            self.status?.stringValue = listing.rows.isEmpty
                                ? self.tr("没有符合条件的可见文件。", "No eligible visible entries.")
                                : self.tr("已列出 \(listing.rows.count) 项，仅第一层。", "Listed \(listing.rows.count) entries, first level only.")
                            if listing.limited { self.status?.stringValue += self.tr(" 已达到读取上限，列表不完整。", " Limit reached; listing is incomplete.") }
                        case .failure: self.finish("changed")
                        }
                    }
                }
            }
        }
    }
    @objc private func openSelected() {
        guard requireCurrent(generation), !operation, let lease, let selected = table?.selectedRow, rows.indices.contains(selected), rows[selected].readable else { return }
        let row = rows[selected], stamp = generation; operation = true; openButton?.isEnabled = false; table?.isEnabled = false; output?.string = ""
        status?.stringValue = tr("正在核对并读取所选文本…", "Verifying and reading the selected text…")
        verify(stamp) { [weak self] ok in
            guard let self, self.requireCurrent(stamp), ok else { if self?.generation == stamp { self?.finish("changed") }; return }
            DispatchQueue.global(qos: .userInitiated).async {
                #if AXIS_LOCAL_PROJECT_PREVIEW_QA
                let result = Result {
                    guard let m=AxisLocalPreviewQA.current() else{throw AxisLocalPreviewFailure.changed}
                    return try lease.qaRead(row,m)
                }
                #else
                let result = Result { try lease.read(row) }
                #endif
                DispatchQueue.main.async {
                    guard self.requireCurrent(stamp) else { return }
                    self.verify(stamp) { ok in
                        guard self.requireCurrent(stamp), ok else { if self.generation == stamp { self.finish("changed") }; return }
                        self.operation = false; self.table?.isEnabled = true
                        guard self.table?.selectedRow == selected else { self.updateOpen(); return }
                        switch result {
                        case .success(let text): self.output?.string = text
                            self.status?.stringValue = self.tr("已核实的只读快照 · \(row.name)", "Verified read-only snapshot · \(row.name)")
                        case .failure(let error):
                            if case AxisLocalPreviewFailure.changed = error { self.finish("changed"); return }
                            self.status?.stringValue = self.tr("文件不可读或不是受支持文本；没有显示内容。", "File unreadable or not supported text; no content shown.")
                        }
                        self.updateOpen()
                    }
                }
            }
        }
    }
    @objc private func closePreview() { finish("closed") }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let entry = rows[row]
        let text = tableColumn?.identifier.rawValue == "name" ? entry.name :
            entry.folder ? tr("目录（不展开）","Folder (not expanded)") :
            entry.readable ? tr("可预览文本","Text preview") : tr("未支持","Not supported")
        let label = NSTextField(labelWithString: text); label.lineBreakMode = .byTruncatingMiddle
        label.toolTip = text; return label
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        output?.string = ""
        if !operation { status?.stringValue = tr("选择支持的文本，再点查看。", "Choose a supported text file, then View.") }
        updateOpen()
    }
    private func updateOpen() {
        let selected = table?.selectedRow ?? -1
        openButton?.isEnabled = !operation && rows.indices.contains(selected) && rows[selected].readable
    }
    private func buildSheet(_ window: NSWindow, _ lease: AxisLocalPreviewLease) {
        let panel = NSPanel(contentRect: NSRect(x:0,y:0,width:620,height:470), styleMask:[.titled], backing:.buffered, defer:false)
        panel.title = tr("本机文件预览 · 只读","Local file preview · Read-only")
        sheet = panel
        let content = NSView(); panel.contentView = content
        let title = NSTextField(labelWithString: tr("本机文件预览","Local file preview")); title.font = .systemFont(ofSize:20,weight:.semibold)
        let path = NSTextField(wrappingLabelWithString: lease.displayPath); path.font = .systemFont(ofSize:12); path.isSelectable = true; path.maximumNumberOfLines = 2; path.toolTip = lease.displayPath
        let note = NSTextField(wrappingLabelWithString: tr("仅本次、仅第一层。内容不会发送给模型、主机或手机，不会绑定项目。","This visit, first level only. Content never leaves this window for the model, host or phone; no project binding."))
        note.textColor = .secondaryLabelColor
        let status = NSTextField(wrappingLabelWithString: ""); self.status = status
        let table = NSTableView(); self.table = table; table.dataSource = self; table.delegate = self
        table.allowsMultipleSelection = false; table.rowHeight = 24; table.usesAlternatingRowBackgroundColors = true
        let name = NSTableColumn(identifier:NSUserInterfaceItemIdentifier("name")); name.title = tr("名称","Name"); name.width=340
        let kind = NSTableColumn(identifier:NSUserInterfaceItemIdentifier("kind")); kind.title = tr("类型","Kind"); kind.width=180
        table.addTableColumn(name); table.addTableColumn(kind)
        let list = NSScrollView(); list.documentView = table; list.hasVerticalScroller = true; list.borderType = .bezelBorder
        let output = NSTextView(frame: NSRect(x:0,y:0,width:500,height:120)); self.output = output
        output.isEditable = false; output.isSelectable = true; output.isRichText = false; output.importsGraphics = false
        output.isAutomaticLinkDetectionEnabled = false; output.font = .monospacedSystemFont(ofSize:12,weight:.regular)
        output.textContainer?.widthTracksTextView = true; output.isVerticallyResizable = true; output.autoresizingMask = [.width]
        let preview = NSScrollView(); preview.documentView = output; preview.hasVerticalScroller = true; preview.borderType = .bezelBorder
        let open = NSButton(title:tr("查看所选文本","View selected text"),target:self,action:#selector(openSelected)); open.isEnabled=false; self.openButton=open
        let close = NSButton(title:tr("关闭并撤销授权","Close & revoke"),target:self,action:#selector(closePreview)); close.keyEquivalent = "\u{1b}"
        let buttons = NSStackView(views:[open,close]); buttons.orientation = .horizontal; buttons.spacing=8
        let stack = NSStackView(views:[title,path,note,status,list,preview,buttons]); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing=8
        stack.translatesAutoresizingMaskIntoConstraints=false; content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo:content.leadingAnchor,constant:18),stack.trailingAnchor.constraint(equalTo:content.trailingAnchor,constant:-18),
            stack.topAnchor.constraint(equalTo:content.topAnchor,constant:16),stack.bottomAnchor.constraint(equalTo:content.bottomAnchor,constant:-16),
            path.widthAnchor.constraint(equalTo:stack.widthAnchor),note.widthAnchor.constraint(equalTo:stack.widthAnchor),status.widthAnchor.constraint(equalTo:stack.widthAnchor),
            list.widthAnchor.constraint(equalTo:stack.widthAnchor),list.heightAnchor.constraint(equalToConstant:140),
            preview.widthAnchor.constraint(equalTo:stack.widthAnchor),preview.heightAnchor.constraint(greaterThanOrEqualToConstant:95)
        ])
        window.beginSheet(panel) { [weak self] _ in if self?.sheet === panel { self?.finish("closed") } }
        panel.makeFirstResponder(table)
    }
}
#endif
