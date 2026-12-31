import Foundation
import Darwin

// Shared, read-only metadata classifier for the fixed portable runtime path.
// It is not initialization, migration, approval, SQLite validation, or an
// ownership proof. The existing host-manager HMAC + its single SQLite lock
// remains the authority; even a bound marker is only a hint until the future
// Node same-lock token/runtime/journal/schema checks independently succeed.
enum AxisPortableRuntimeGuardState: String, Equatable {
    case unavailable, unsupportedOS
    case newInstallationConsentRequired
    case unknownExisting, preparedNeedsRecovery, unsafeExisting
    case boundMetadataOnly
}

enum AxisPortableRuntimeGuard {
    private static let parentName = "com.axis.local.hostHelper"
    private static let markerName = "portable-runtime-v1.json"
    private static let format = "axis-portable-runtime-v1"
    private static let required = ["admin-token","axis.sqlite",".host-lock.sqlite"]
    private static let optional = ["axis.sqlite-wal","axis.sqlite-shm","axis.sqlite-journal",
        ".host-lock.sqlite-journal",".host-lock.sqlite-wal",".host-lock.sqlite-shm"]
    private enum Rejected: Error { case unsafe, unknown }
    private struct Marker {
        let state: String
    }
    private static func need(_ ok: Bool, _ error: Rejected = .unsafe) throws {
        guard ok else { throw error }
    }
    private static func hex(_ s: String) -> Bool {
        s.utf8.count == 64 && s.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private static func info(_ url: URL) throws -> stat? {
        var value = stat()
        guard url.isFileURL else { throw Rejected.unsafe }
        if url.path.withCString({ Darwin.lstat($0,&value) }) == 0 { return value }
        if errno == ENOENT { return nil }
        throw Rejected.unsafe
    }
    private static func existing(_ url: URL) throws -> stat {
        guard let value = try info(url) else { throw Rejected.unknown }
        return value
    }
    private static func same(_ a: stat, _ b: stat) -> Bool {
        a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_uid == b.st_uid &&
        a.st_nlink == b.st_nlink && a.st_mode == b.st_mode && a.st_size == b.st_size &&
        a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec &&
        a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec && a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec
    }
    private static func directory(_ s: stat, uid: uid_t, device: dev_t? = nil, strict: Bool) throws {
        try need(s.st_mode & S_IFMT == S_IFDIR && s.st_uid == uid && (device == nil || s.st_dev == device))
        try need(strict ? (s.st_mode & 0o777 == 0o700) : (s.st_mode & 0o022 == 0))
    }
    private static func privateFile(_ s: stat, uid: uid_t, device: dev_t) throws {
        try need(s.st_mode & S_IFMT == S_IFREG && s.st_nlink == 1 && s.st_uid == uid &&
                 s.st_dev == device && s.st_mode & 0o777 == 0o600)
    }
    private static func names(_ url: URL, snapshot: stat) throws -> [String] {
        let values = try FileManager.default.contentsOfDirectory(atPath:url.path)
        try need(values.count <= 256)
        try need(same(snapshot,try existing(url)))
        return values.sorted()
    }
    private static func readMarker(_ url: URL, uid: uid_t, device: dev_t) throws -> Data {
        let before = try existing(url)
        try privateFile(before,uid:uid,device:device)
        try need(before.st_size > 0 && before.st_size <= 4096)
        let fd = url.path.withCString { Darwin.open($0,O_RDONLY|O_NOFOLLOW|O_NONBLOCK) }
        try need(fd >= 0)
        let handle = FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer { try? handle.close() }
        var opened = stat(), after = stat()
        try need(Darwin.fstat(fd,&opened) == 0 && same(before,opened))
        let bytes = try handle.read(upToCount:4097) ?? Data()
        try need(bytes.count == Int(before.st_size))
        try need(Darwin.fstat(fd,&after) == 0 && same(opened,after))
        try need(same(after,try existing(url)))
        return bytes
    }
    private static func parseMarker(_ bytes: Data, uid: uid_t, parent: stat, runtime: stat) throws -> Marker {
        guard bytes.count <= 4096,
              let object = try JSONSerialization.jsonObject(with:bytes) as? [String:Any],
              Set(object.keys) == ["format","installationId","ownerUid","appId","helperId","state",
                                   "parentDevice","parentInode","runtimeDevice","runtimeInode","runtimeId","journalId"],
              object["format"] as? String == format,
              object["ownerUid"] as? String == String(uid),
              object["appId"] as? String == AxisPortableHostManifest.appID,
              object["helperId"] as? String == AxisPortableHostManifest.serviceID,
              object["parentDevice"] as? String == String(parent.st_dev),
              object["parentInode"] as? String == String(parent.st_ino),
              object["runtimeDevice"] as? String == String(runtime.st_dev),
              object["runtimeInode"] as? String == String(runtime.st_ino),
              let installation = object["installationId"] as? String, hex(installation),
              let state = object["state"] as? String else { throw Rejected.unknown }
        var canonical = try JSONSerialization.data(withJSONObject:object,options:[.sortedKeys,.withoutEscapingSlashes])
        canonical.append(10)
        try need(canonical == bytes,.unknown)
        if state == "prepared" {
            try need(object["runtimeId"] is NSNull && object["journalId"] is NSNull,.unknown)
        } else if state == "bound" {
            guard let runtimeId = object["runtimeId"] as? String, hex(runtimeId),
                  let journalId = object["journalId"] as? String, hex(journalId) else { throw Rejected.unknown }
        } else { throw Rejected.unknown }
        return Marker(state:state)
    }
    private static func remoteDirectory(_ url: URL, uid: uid_t, device: dev_t) throws {
        let root = try existing(url)
        try directory(root,uid:uid,device:device,strict:true)
        let expected = ["certificate.pem":8192,"key.pem":4096,"manifest.json":512]
        try need(try names(url,snapshot:root) == expected.keys.sorted(),.unknown)
        for (name,maximum) in expected {
            let file = try existing(url.appendingPathComponent(name))
            try privateFile(file,uid:uid,device:device)
            try need(file.st_size > 0 && file.st_size <= Int64(maximum))
        }
    }
    private static func knownBackup(_ name: String) -> Bool {
        // Explicit existing enrollment-v2 backup naming only, not a generic
        // old-schema migration or a wildcard on arbitrary user files.
        let prefix = "axis.pre-enrollment-v2-"
        guard name.hasPrefix(prefix), name.hasSuffix(".sqlite") else { return false }
        let middle = String(name.dropFirst(prefix.count).dropLast(".sqlite".count))
        return middle.utf8.count == 32 && middle.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private static func runtimeNames(_ url: URL, snapshot: stat, uid: uid_t, prepared: Bool) throws -> [String] {
        let found = try names(url,snapshot:snapshot)
        for name in found {
            let file = url.appendingPathComponent(name)
            if name == "remote-tls-v1" && !prepared {
                try remoteDirectory(file,uid:uid,device:snapshot.st_dev)
                continue
            }
            guard required.contains(name) || optional.contains(name) || (!prepared && knownBackup(name)) else {
                throw Rejected.unknown
            }
            let s = try existing(file)
            try privateFile(s,uid:uid,device:snapshot.st_dev)
            // Nothing reads a token or SQLite bytes here; the bound metadata
            // case only checks presence, safe files and plausible sizes.
            if name == "admin-token" { try need(s.st_size >= 43 && s.st_size <= 128,.unknown) }
            if name == "axis.sqlite" && !prepared { try need(s.st_size >= 512,.unknown) }
        }
        try need(same(snapshot,try existing(url)))
        return found
    }
    // Read-only private classifier. Its only production caller has an
    // unforgeable resolver result; test macro invokes only owned fixtures.
    private static func classify(_ runtime: URL, uid: uid_t) -> AxisPortableRuntimeGuardState {
        do {
            try need(runtime.isFileURL && runtime.path == runtime.standardizedFileURL.path)
            let appParent = runtime.deletingLastPathComponent()
            let support = appParent.deletingLastPathComponent()
            let library = support.deletingLastPathComponent()
            let home = library.deletingLastPathComponent()
            try need(runtime.lastPathComponent == "runtime" && appParent.lastPathComponent == parentName &&
                     support.lastPathComponent == "Application Support" && library.lastPathComponent == "Library" &&
                     home.path != "/" && home.resolvingSymlinksInPath().path == home.path)
            let owner = try existing(home)
            try directory(owner,uid:uid,strict:false)
            let l = try existing(library), s = try existing(support)
            try directory(l,uid:uid,device:owner.st_dev,strict:false)
            try directory(s,uid:uid,device:owner.st_dev,strict:false)
            // Absence is only a consent-required status, never mkdir/chmod.
            guard let p = try info(appParent) else {
                try need(same(owner,try existing(home)) && same(l,try existing(library)) && same(s,try existing(support)))
                return .newInstallationConsentRequired
            }
            try directory(p,uid:uid,device:s.st_dev,strict:true)
            let parentNames = try names(appParent,snapshot:p)
            guard parentNames == [markerName,"runtime"].sorted() else { return .unknownExisting }
            let r = try existing(runtime)
            try directory(r,uid:uid,device:p.st_dev,strict:true)
            let markerURL = appParent.appendingPathComponent(markerName)
            let marker = try parseMarker(try readMarker(markerURL,uid:uid,device:p.st_dev),uid:uid,parent:p,runtime:r)
            let found = try runtimeNames(runtime,snapshot:r,uid:uid,prepared:marker.state=="prepared")
            try need(same(p,try existing(appParent)) && same(r,try existing(runtime)) &&
                     same(s,try existing(support)) && same(l,try existing(library)) && same(owner,try existing(home)))
            // Neither an initialized marker nor partial bytes can auto-resume.
            if marker.state == "prepared" { return .preparedNeedsRecovery }
            guard required.allSatisfy({ found.contains($0) }) else { return .unknownExisting }
            return .boundMetadataOnly
        } catch Rejected.unknown { return .unknownExisting }
        catch Rejected.unsafe { return .unsafeExisting }
        catch { return .unknownExisting }
    }

    static func inspectProduction() -> AxisPortableRuntimeGuardState {
        // Real resolver is the first gate. Its production publisher trust is
        // nil today; no runtime/home inspection occurs in that build. This
        // method has no caller path, uid, marker, flag or trust parameter.
        do {
            let resolved = try AxisPortableHostResolver.openProduction()
            return classify(resolved.runtimeURL,uid:getuid())
        } catch AxisPortableHostResolverError.unsupportedOS { return .unsupportedOS }
        catch { return .unavailable }
    }

#if AXIS_PORTABLE_RUNTIME_GUARD_TEST
    enum SyntheticScenario: CaseIterable {
        case absent, emptyParent, oldWithoutMarker, preparedEmpty, preparedPartial, boundComplete
        case missingToken, missingDB, missingLock, wrongUID, wrongApp, wrongRuntimeBinding, markerReplay
        case malformedMarker, duplicateMarkerKey, nonCanonicalMarker, preparedWithBoundIdentity
        case unknownFile, unsafeTokenMode, tokenHardlink, markerSymlink, markerHardlink, runtimeSymlink
        case unsafeParentMode, supportSymlink, wrongSuffix, remoteComplete, remoteIncomplete
    }
    private static func writeFixture(_ url:URL,_ bytes:Data,mode:Int=0o600) throws {
        try bytes.write(to:url)
        try FileManager.default.setAttributes([.posixPermissions:mode],ofItemAtPath:url.path)
    }
    private static func makeFixtureDir(_ url:URL) throws {
        try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
    }
    // Always owns the entire private temp fixture root. No root/path/uid
    // supplied by tests; no fixture mode, marker or result can authorize the
    // real resolver. Cleanup is checked before returning.
    static func syntheticClassify(_ scenario: SyntheticScenario) throws -> AxisPortableRuntimeGuardState {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("axis-portable-runtime-fixture-"+UUID().uuidString)
            .resolvingSymlinksInPath().standardizedFileURL
        try makeFixtureDir(root)
        func cleanup() throws {
            try fm.removeItem(at:root)
            try need(try info(root) == nil)
        }
        do {
            let home = root.appendingPathComponent("home"), library = home.appendingPathComponent("Library")
            let support = library.appendingPathComponent("Application Support")
            try makeFixtureDir(home); try makeFixtureDir(library)
            if scenario == .supportSymlink {
                try makeFixtureDir(root.appendingPathComponent("other-support"))
                try fm.createSymbolicLink(at:support,withDestinationURL:root.appendingPathComponent("other-support"))
            } else { try makeFixtureDir(support) }
            let parent = support.appendingPathComponent(parentName), runtime = parent.appendingPathComponent("runtime")
            if scenario == .absent || scenario == .supportSymlink || scenario == .wrongSuffix {
                let result = classify(scenario == .wrongSuffix ? parent.appendingPathComponent("wrong") : runtime,uid:getuid())
                try cleanup();return result
            }
            try makeFixtureDir(parent)
            if scenario == .unsafeParentMode { try fm.setAttributes([.posixPermissions:0o755],ofItemAtPath:parent.path) }
            if scenario == .emptyParent || scenario == .unsafeParentMode {
                let result = classify(runtime,uid:getuid());try cleanup();return result
            }
            if scenario == .runtimeSymlink {
                try makeFixtureDir(root.appendingPathComponent("other-runtime"))
                try fm.createSymbolicLink(at:runtime,withDestinationURL:root.appendingPathComponent("other-runtime"))
            } else { try makeFixtureDir(runtime) }
            let prepared = [.preparedEmpty,.preparedPartial,.preparedWithBoundIdentity].contains(scenario)
            if !prepared && scenario != .runtimeSymlink || scenario == .preparedPartial {
                if scenario != .missingToken {
                    try writeFixture(runtime.appendingPathComponent("admin-token"),Data(repeating:65,count:44),
                                     mode:scenario == .unsafeTokenMode ? 0o644 : 0o600)
                }
                if !prepared && scenario != .missingDB {
                    try writeFixture(runtime.appendingPathComponent("axis.sqlite"),Data(repeating:0,count:512))
                }
                if !prepared && scenario != .missingLock {
                    try writeFixture(runtime.appendingPathComponent(".host-lock.sqlite"),Data())
                }
            }
            if scenario == .unknownFile { try writeFixture(runtime.appendingPathComponent("unknown"),Data("synthetic".utf8)) }
            if scenario == .tokenHardlink {
                try fm.linkItem(at:runtime.appendingPathComponent("admin-token"),to:root.appendingPathComponent("token-link"))
            }
            if scenario == .remoteComplete || scenario == .remoteIncomplete {
                let remote = runtime.appendingPathComponent("remote-tls-v1");try makeFixtureDir(remote)
                try writeFixture(remote.appendingPathComponent("key.pem"),Data("fixture".utf8))
                try writeFixture(remote.appendingPathComponent("certificate.pem"),Data("fixture".utf8))
                if scenario == .remoteComplete { try writeFixture(remote.appendingPathComponent("manifest.json"),Data("fixture".utf8)) }
            }
            if scenario == .oldWithoutMarker {
                let result=classify(runtime,uid:getuid());try cleanup();return result
            }
            let p=try existing(parent), r=try existing(runtime)
            var replay = r
            if scenario == .markerReplay {
                let other=root.appendingPathComponent("other-marker-runtime")
                try makeFixtureDir(other);replay=try existing(other)
            }
            var object:[String:Any]=[
                "format":format,"installationId":String(repeating:"a",count:64),
                "ownerUid":scenario == .wrongUID ? String(UInt64(getuid())+1):String(getuid()),
                "appId":scenario == .wrongApp ? "wrong":AxisPortableHostManifest.appID,
                "helperId":AxisPortableHostManifest.serviceID,"state":prepared ? "prepared":"bound",
                "parentDevice":String(p.st_dev),"parentInode":String(p.st_ino),
                "runtimeDevice":String(replay.st_dev),
                "runtimeInode":scenario == .wrongRuntimeBinding ? "0":String(replay.st_ino),
                "runtimeId":prepared && scenario != .preparedWithBoundIdentity ? NSNull():String(repeating:"b",count:64),
                "journalId":prepared && scenario != .preparedWithBoundIdentity ? NSNull():String(repeating:"c",count:64)
            ]
            if scenario == .malformedMarker { object["installationId"]="wrong" }
            var bytes=try JSONSerialization.data(withJSONObject:object,options:[.sortedKeys,.withoutEscapingSlashes]);bytes.append(10)
            if scenario == .duplicateMarkerKey {
                bytes=Data(String(decoding:bytes,as:UTF8.self).replacingOccurrences(of:"{\"appId\":",with:"{\"appId\":\"duplicate\",\"appId\":").utf8)
            }
            if scenario == .nonCanonicalMarker { bytes=Data(" ".utf8)+bytes }
            let marker=parent.appendingPathComponent(markerName)
            if scenario == .markerSymlink {
                let other=root.appendingPathComponent("marker-target");try writeFixture(other,bytes)
                try fm.createSymbolicLink(at:marker,withDestinationURL:other)
            } else { try writeFixture(marker,bytes) }
            if scenario == .markerHardlink { try fm.linkItem(at:marker,to:root.appendingPathComponent("marker-link")) }
            let result=classify(runtime,uid:getuid())
            try cleanup();return result
        } catch { try? cleanup();throw error }
    }
#endif
}
