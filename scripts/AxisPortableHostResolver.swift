import Foundation
import CryptoKit
import Security
import Darwin
import CoreFoundation

// Shared signed portable host resolver. A future GUI and helper compile this
// same file. It never launches a process, opens a token/DB, creates a runtime,
// migrates data or accepts a caller pathname/trust override in production.
enum AxisPortableHostResolverError: Error, Equatable {
    case unavailable, unsupportedOS, invalidBundle, untrustedManifest
    case unsafeArtifact, artifactMismatch, runtimeLocationUnavailable
}
struct AxisPortableResolvedHost {
    let helperURL: URL
    let nodeURL: URL
    let entryURL: URL
    let runtimeURL: URL
    let port: Int
    let version: String
    fileprivate init(helperURL: URL, nodeURL: URL, entryURL: URL, runtimeURL: URL, version: String) {
        self.helperURL = helperURL; self.nodeURL = nodeURL; self.entryURL = entryURL
        self.runtimeURL = runtimeURL; self.port = 8788; self.version = version
    }
}

enum AxisPortableHostResolver {
    private struct PublisherTrust {
        let team: String
        let publisherKey: Data
    }
    // Owner-selected, independently provisioned release trust is not available.
    // Never derive trust from a manifest, build environment or caller.
    private static let releaseTrust: PublisherTrust? = nil
    private static let manifestPath = "Contents/Resources/AxisPortableHost.manifest"
    private static let signaturePath = "Contents/Resources/AxisPortableHost.manifest.sig"
    private static let closurePath = "Contents/Resources/source-closure.json"
    private static let hostDir = "Contents/Resources/host"
    private static let moduleNames = [
        "directory_project_admin.mjs", "directory_project_registry.mjs", "host-manager.mjs",
        "lifecycle.mjs", "local_model_inventory.mjs", "local_model_inventory_admin.mjs",
        "native_model_qa_admin.mjs", "provider_account_admin.mjs", "remote_certificate.mjs",
        "remote_control.mjs", "remote_device_identity_contract.mjs", "remote_device_identity_registry.mjs",
        "remote_device_list_v2.mjs", "remote_listener.mjs", "remote_pairing.mjs", "remote_store_bridge.mjs",
        "remote_store_bridge_v2.mjs", "remote_transport.mjs", "remote_workspace_guard_schema.mjs",
        "server.mjs", "store.mjs", "workbench.mjs"
    ]
    private static let maxModuleBytes = 1024 * 1024
    private static func isHex(_ value: String, count: Int) -> Bool {
        value.utf8.count == count && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
    private static func teamValid(_ value: String) -> Bool {
        value.utf8.count == 10 && value.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) }
    }
    private static func sha(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    private static func equalStat(_ a: stat, _ b: stat) -> Bool {
        a.st_dev == b.st_dev && a.st_ino == b.st_ino && a.st_size == b.st_size &&
        a.st_uid == b.st_uid && a.st_nlink == b.st_nlink && a.st_mode == b.st_mode &&
        a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec &&
        a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec && a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec
    }
    private static func info(_ url: URL) throws -> stat {
        var result = stat()
        guard url.isFileURL, url.path.withCString({ Darwin.lstat($0, &result) }) == 0 else {
            throw AxisPortableHostResolverError.unsafeArtifact
        }
        return result
    }
    private static func isDirectory(_ s: stat) -> Bool { s.st_mode & S_IFMT == S_IFDIR }
    private static func isRegular(_ s: stat) -> Bool { s.st_mode & S_IFMT == S_IFREG && s.st_nlink == 1 }

    // Resolve only a hard-coded bundle relative path. No following symlinks
    // inside this path, no device/volume crossings or mutable shared files.
    private static func fixed(_ root: URL, _ relative: String, directory: Bool = false) throws -> URL {
        let canonical = root.standardizedFileURL
        guard canonical.path == root.path, canonical.resolvingSymlinksInPath().path == root.path else {
            throw AxisPortableHostResolverError.unsafeArtifact
        }
        let base = try info(root)
        guard isDirectory(base), base.st_mode & 0o022 == 0 else { throw AxisPortableHostResolverError.unsafeArtifact }
        let parts = relative.split(separator: "/", omittingEmptySubsequences: false)
        guard !parts.isEmpty && parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            throw AxisPortableHostResolverError.unsafeArtifact
        }
        var current = root
        for (i, part) in parts.enumerated() {
            current = current.appendingPathComponent(String(part), isDirectory: i < parts.count-1 || directory)
            let st = try info(current)
            guard st.st_dev == base.st_dev, st.st_mode & 0o022 == 0 else { throw AxisPortableHostResolverError.unsafeArtifact }
            if i < parts.count-1 || directory {
                guard isDirectory(st) else { throw AxisPortableHostResolverError.unsafeArtifact }
            } else {
                guard isRegular(st) else { throw AxisPortableHostResolverError.unsafeArtifact }
            }
        }
        return current
    }
    private static func readArtifact(_ root: URL, _ relative: String, maxBytes: Int, keep: Bool) throws -> (Int, String, Data) {
        let file = try fixed(root, relative)
        let before = try info(file)
        guard before.st_size > 0, before.st_size <= Int64(maxBytes) else { throw AxisPortableHostResolverError.unsafeArtifact }
        let fd = file.path.withCString { Darwin.open($0, O_RDONLY | O_NOFOLLOW | O_NONBLOCK) }
        guard fd >= 0 else { throw AxisPortableHostResolverError.unsafeArtifact }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var opened = stat()
        guard Darwin.fstat(fd, &opened) == 0, equalStat(before, opened) else { throw AxisPortableHostResolverError.unsafeArtifact }
        var hasher = SHA256(), stored = Data(), count = 0
        while let bytes = try handle.read(upToCount: 1024 * 1024), !bytes.isEmpty {
            count += bytes.count
            guard count <= maxBytes else { throw AxisPortableHostResolverError.unsafeArtifact }
            hasher.update(data: bytes)
            if keep { stored.append(bytes) }
        }
        var after = stat()
        guard count == Int(before.st_size), Darwin.fstat(fd, &after) == 0,
              equalStat(opened, after), equalStat(after, try info(try fixed(root, relative))) else {
            throw AxisPortableHostResolverError.unsafeArtifact
        }
        return (count, hasher.finalize().map { String(format: "%02x", $0) }.joined(), stored)
    }
    private static func exactKeys(_ object: [String: Any], _ keys: [String]) -> Bool {
        Set(object.keys) == Set(keys) && object.count == keys.count
    }
    private static func positiveInt(_ value: Any?, max: Int) -> Int? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
              n.int64Value > 0, n.int64Value <= Int64(max),
              n.stringValue == String(n.int64Value) else { return nil }
        return Int(n.int64Value)
    }
    private static func verifiedManifest(_ bytes: Data, signature: Data, trust: PublisherTrust) throws -> AxisPortableHostManifest {
        guard teamValid(trust.team), trust.publisherKey.count == 32, signature.count == 64,
              bytes.count <= 4096, let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: trust.publisherKey),
              publicKey.isValidSignature(signature, for: bytes) else { throw AxisPortableHostResolverError.untrustedManifest }
        let parsed = try AxisPortableHostManifest.parseUntrustedCanonical(bytes)
        guard parsed.values[7] == trust.team, parsed.values[11] == "24.24.0" else {
            throw AxisPortableHostResolverError.untrustedManifest
        }
        return parsed
    }
    private static func verifyClosure(_ raw: Data, manifest: AxisPortableHostManifest, helper: URL) throws {
        guard raw.count <= 128*1024, sha(raw) == manifest.values[16],
              let object = try JSONSerialization.jsonObject(with: raw) as? [String:Any],
              exactKeys(object, ["format","sourceRevision","hostVersion","architecture","minOS","files"]),
              object["format"] as? String == "axis-host-source-closure-v1",
              object["sourceRevision"] as? String == manifest.values[8],
              object["hostVersion"] as? String == manifest.values[9],
              object["architecture"] as? String == "arm64", object["minOS"] as? String == "13.5",
              let records = object["files"] as? [[String:Any]], records.count == moduleNames.count else {
            throw AxisPortableHostResolverError.artifactMismatch
        }
        // Re-encoding canonical ASCII JSON catches duplicated keys, alternate
        // number syntax, whitespace and unexpected serialization.
        var canonical = try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])
        canonical.append(10)
        guard canonical == raw else { throw AxisPortableHostResolverError.artifactMismatch }
        let dir = try fixed(helper, hostDir, directory: true)
        guard try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted() == moduleNames else {
            throw AxisPortableHostResolverError.artifactMismatch
        }
        var total = 0
        for (name, row) in zip(moduleNames, records) {
            guard exactKeys(row, ["path","length","sha256"]), row["path"] as? String == hostDir + "/" + name,
                  let length = positiveInt(row["length"], max: maxModuleBytes),
                  let hash = row["sha256"] as? String, isHex(hash, count:64) else {
                throw AxisPortableHostResolverError.artifactMismatch
            }
            total += length
            guard total <= 8*1024*1024 else { throw AxisPortableHostResolverError.artifactMismatch }
            let actual = try readArtifact(helper, hostDir + "/" + name, maxBytes: length, keep: false)
            guard actual.0 == length, actual.1 == hash else { throw AxisPortableHostResolverError.artifactMismatch }
        }
    }
    private static func verifyArtifactBinding(helper: URL, trust: PublisherTrust) throws -> AxisPortableHostManifest {
        let manifestBytes = try readArtifact(helper, manifestPath, maxBytes:4096, keep:true).2
        let signature = try readArtifact(helper, signaturePath, maxBytes:64, keep:true).2
        let verified = try verifiedManifest(manifestBytes, signature: signature, trust: trust)
        let actualNode = try readArtifact(helper, AxisPortableHostManifest.executable, maxBytes:Int(verified.nodeLength), keep:false)
        guard actualNode.0 == Int(verified.nodeLength), actualNode.1 == verified.values[13] else {
            throw AxisPortableHostResolverError.artifactMismatch
        }
        let closure = try readArtifact(helper, closurePath, maxBytes:128*1024, keep:true).2
        try verifyClosure(closure, manifest: verified, helper: helper)
        return verified
    }

    private static func checkSeal(_ url: URL, identifier: String, team: String, nested: Bool) throws {
        guard teamValid(team) else { throw AxisPortableHostResolverError.invalidBundle }
        var code: SecStaticCode?, requirement: SecRequirement?
        let text = "anchor apple generic and identifier \""+identifier+"\" and certificate leaf[subject.OU] = \""+team+"\""
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | (nested ? kSecCSCheckNestedCode : 0))
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess,
              let code = code,
              SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess,
              let requirement = requirement,
              SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else {
            throw AxisPortableHostResolverError.invalidBundle
        }
    }
    private static func bundleMetadata(_ bundle: Bundle, expectedID: String, manifest: AxisPortableHostManifest) throws -> String {
        guard bundle.bundleIdentifier == expectedID,
              bundle.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String == manifest.values[9],
              bundle.object(forInfoDictionaryKey:"CFBundleVersion") as? String == manifest.values[10],
              bundle.object(forInfoDictionaryKey:"AxisSourceRevision") as? String == manifest.values[8],
              bundle.object(forInfoDictionaryKey:"LSMinimumSystemVersion") as? String == AxisPortableHostManifest.minimumHostOS,
              bundle.object(forInfoDictionaryKey:"AxisNodePath") == nil,
              bundle.object(forInfoDictionaryKey:"AxisRuntimePath") == nil,
              let channel = bundle.object(forInfoDictionaryKey:"AxisBuildChannel") as? String,
              ["preview","stable"].contains(channel) else { throw AxisPortableHostResolverError.invalidBundle }
        if let port = bundle.object(forInfoDictionaryKey:"AxisPort") {
            guard positiveInt(port,max:65535) == 8788 else { throw AxisPortableHostResolverError.invalidBundle }
        }
        return channel
    }
    private static func runtimeLocation(home: String) throws -> URL {
        guard home.hasPrefix("/"), home != "/", !home.contains("\0"),
              URL(fileURLWithPath:home,isDirectory:true).standardizedFileURL.path == home else {
            throw AxisPortableHostResolverError.runtimeLocationUnavailable
        }
        return URL(fileURLWithPath:home,isDirectory:true)
            .appendingPathComponent(AxisPortableHostManifest.runtimeSuffix,isDirectory:true)
    }
    // Use the uid's account home rather than the sandbox's container HOME.
    // This calculates a fixed location only; never stat/create/open that path.
    private static func ownerHome() throws -> String {
        let suggested = sysconf(_SC_GETPW_R_SIZE_MAX)
        let capacity = suggested > 0 ? suggested : 16384
        guard capacity >= 1024, capacity <= 1024*1024 else { throw AxisPortableHostResolverError.runtimeLocationUnavailable }
        var storage = [CChar](repeating:0,count:capacity), entry = passwd(), result: UnsafeMutablePointer<passwd>?
        let uid = getuid()
        // The passwd pointers refer into the supplied storage and must not
        // escape its lifetime. Copy the home string inside the closure.
        return try storage.withUnsafeMutableBufferPointer { buffer in
            let status = getpwuid_r(uid,&entry,buffer.baseAddress!,capacity,&result)
            guard status == 0, result != nil, entry.pw_uid == uid, let ptr = entry.pw_dir else {
                throw AxisPortableHostResolverError.runtimeLocationUnavailable
            }
            return String(cString:ptr)
        }
    }
    static func openProduction() throws -> AxisPortableResolvedHost {
        // Mandatory first gate: no trust means no bundle, filesystem or home
        // access, no fallback to an older helper or explicit caller path.
        guard let trust = releaseTrust else { throw AxisPortableHostResolverError.unavailable }
#if arch(arm64)
        guard ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion:13,minorVersion:5,patchVersion:0)) else {
            throw AxisPortableHostResolverError.unsupportedOS
        }
#else
        throw AxisPortableHostResolverError.unsupportedOS
#endif
        let current = Bundle.main.bundleURL.standardizedFileURL
        let app: URL
        if Bundle.main.bundleIdentifier == AxisPortableHostManifest.appID { app = current }
        else if Bundle.main.bundleIdentifier == AxisPortableHostManifest.serviceID {
            app = current.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            guard current.path == app.appendingPathComponent("Contents/Helpers/AxisHost.app").path else {
                throw AxisPortableHostResolverError.invalidBundle
            }
        } else { throw AxisPortableHostResolverError.invalidBundle }
        let helper = try fixed(app,"Contents/Helpers/AxisHost.app",directory:true)
        try checkSeal(app,identifier:AxisPortableHostManifest.appID,team:trust.team,nested:true)
        try checkSeal(helper,identifier:AxisPortableHostManifest.serviceID,team:trust.team,nested:true)
        let node = try fixed(helper,AxisPortableHostManifest.executable)
        guard try info(node).st_mode & 0o111 != 0 else { throw AxisPortableHostResolverError.invalidBundle }
        try checkSeal(node,identifier:"node",team:trust.team,nested:false)
        let manifest = try verifyArtifactBinding(helper:helper,trust:trust)
        guard let outer = Bundle(url:app), let inner = Bundle(url:helper),
              try bundleMetadata(outer,expectedID:AxisPortableHostManifest.appID,manifest:manifest) ==
              bundleMetadata(inner,expectedID:AxisPortableHostManifest.serviceID,manifest:manifest) else {
            throw AxisPortableHostResolverError.invalidBundle
        }
        // Revalidate OS seals after reading the fully bound resource closure.
        try checkSeal(app,identifier:AxisPortableHostManifest.appID,team:trust.team,nested:true)
        try checkSeal(helper,identifier:AxisPortableHostManifest.serviceID,team:trust.team,nested:true)
        let entry = try fixed(helper,AxisPortableHostManifest.entry)
        return AxisPortableResolvedHost(helperURL:helper,nodeURL:node,entryURL:entry,
            runtimeURL:try runtimeLocation(home:ownerHome()),version:manifest.values[9])
    }

#if AXIS_PORTABLE_HOST_RESOLVER_TEST
    // Explicit synthetic fixture lane with no production config, no OS seal
    // bypass in the real factory, no launch and no persistent runtime access.
    static func syntheticValidate(helper: URL, publisherKey: Data, team: String) throws {
        _ = try verifyArtifactBinding(helper:helper,trust:PublisherTrust(team:team,publisherKey:publisherKey))
    }
    static func syntheticRuntimeLocation(home: String) throws -> URL { try runtimeLocation(home:home) }
    static var syntheticModuleNames: [String] { moduleNames }
#endif
}
