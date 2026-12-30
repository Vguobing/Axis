import Foundation
import CoreFoundation

import CryptoKit
#if !AXIS_BUILD_INFO_TEST
#if os(macOS)
import FlutterMacOS
#elseif os(iOS)
import Flutter
#endif
#endif

// Runtime metadata is read from the installed bundle, never the working tree.
enum AxisBuildInfo {
    static func exact(_ value: String, _ pattern: String) -> Bool {
        let range = NSRange(value.startIndex..., in: value)
        return (try? NSRegularExpression(pattern: pattern))?.firstMatch(in: value, range: range)?.range == range
    }
    static func record(_ info: [String: Any], platform: String) -> [String: Any] {
        var result: [String: Any] = ["platform": platform, "channel": "local-development"]
        if let name = info["CFBundleShortVersionString"] as? String, exact(name, "[0-9]{1,9}\\.[0-9]{1,9}\\.[0-9]{1,9}") { result["version"] = name }
        if let build = info["CFBundleVersion"] as? String, exact(build, "[1-9][0-9]{0,8}") { result["build"] = build }
        // Optional provenance only when sealed into the actual bundle. Never
        // infer it from a branch/tag, a live file, or source checkout HEAD.
        if let revision = info["AxisSourceRevision"] as? String, exact(revision, "[0-9a-f]{40}") { result["revision"] = revision }
        if let channel = info["AxisBuildChannel"] as? String, ["local-development", "preview", "stable"].contains(channel) { result["channel"] = channel }
        return result
    }
    static var current: [String: Any] {
        #if os(macOS)
        return record(Bundle.main.infoDictionary ?? [:], platform: "macos")
        #else
        return record(Bundle.main.infoDictionary ?? [:], platform: "ios")
        #endif
    }
}

// Offline validator ONLY. No publisher trust key/configuration ships in this
// source, no URL is contacted, and no package is downloaded or installed.
struct AxisUpdateTrust {
    let key: Curve25519.Signing.PublicKey
    let signer: String
    let origin: String // exact lower-case HTTPS host, approved by publisher
    let platform: String
    let architecture: String
    let channel: String
}
enum AxisUpdateManifestError: Error { case denied }
struct AxisUpdateManifest {
    let sequence: Int64
    let buildNumber: Int64
    let displayVersion: String
    let artifactURL: URL
    let artifactSHA256: String
    let artifactSize: Int64
    let sourceRevision: String
    let minimumOS, notesZh, notesEn: String
    static func osVersion(_ value: Any?) -> [Int]? {
        guard let text=value as? String,AxisBuildInfo.exact(text,"(0|[1-9][0-9]{0,3})\\.(0|[1-9][0-9]{0,3})(\\.(0|[1-9][0-9]{0,3}))?") else{return nil}
        var parts=text.split(separator:".").compactMap{Int($0)}
        if parts.count==2 {parts.append(0)}
        return parts.count==3 ? parts:nil
    }
    static func notes(_ value: Any?) -> String? {
        guard let text=value as? String,!text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty,text.utf8.count<=4000,text.unicodeScalars.count<=1500 else{return nil}
        guard text.unicodeScalars.allSatisfy({s in let n=s.value;return n==10 || (n>=32 && !(127...159).contains(n) && !(0x202A...0x202E).contains(n) && !(0x2060...0x206F).contains(n) && ![0x061C,0x200E,0x200F,0xFEFF].contains(n))}) else{return nil}
        return text
    }
    static func integer(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              ["c","s","i","l","q","C","S","I","L","Q"].contains(String(cString: number.objCType)),
              (1...9_007_199_254_740_991).contains(number.int64Value) else { return nil }
        return number.int64Value
    }
    static func verify(_ bytes: Data, signature: Data, trust: AxisUpdateTrust, now: Int64, installedSequence: Int64, installedBuild: Int64) throws -> Self {
        let denied = AxisUpdateManifestError.denied
        guard installedSequence>0,installedSequence<=999_999_999,installedSequence==installedBuild,bytes.count > 0, bytes.count <= 16_384, signature.count == 64,
              trust.key.isValidSignature(signature, for: bytes),
              let value = try JSONSerialization.jsonObject(with: bytes) as? [String: Any],
              Set(value.keys) == ["version","sequence","displayVersion","platform","architecture","channel","buildName","buildNumber","sourceRevision","artifactId","url","size","sha256","issuedAt","expiresAt","signerIdentity","minOS","notesZh","notesEn"],
              try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys,.withoutEscapingSlashes]) == bytes,
              integer(value["version"]) == 1,
              let sequence = integer(value["sequence"]), let build = integer(value["buildNumber"]), sequence <= 999_999_999, build == sequence, sequence >= installedSequence, build >= installedBuild, (sequence == installedSequence) == (build == installedBuild),
              let label=value["displayVersion"] as? String, label == String(format:"v0.0.%04lld",sequence),
              value["buildName"] as? String == "0.0.\(sequence)",
              value["platform"] as? String == trust.platform, ["macos","ios"].contains(trust.platform),
              value["architecture"] as? String == trust.architecture,
              value["channel"] as? String == trust.channel, ["preview","stable"].contains(trust.channel),
              value["signerIdentity"] as? String == trust.signer,
              let issued=integer(value["issuedAt"]), let expiry=integer(value["expiresAt"]), issued<=now, now<expiry, expiry-issued<=7*86400000,
              let revision=value["sourceRevision"] as? String, AxisBuildInfo.exact(revision,"[0-9a-f]{40}"),
              let hash=value["sha256"] as? String, AxisBuildInfo.exact(hash,"[0-9a-f]{64}"),
              let size=integer(value["size"]),size<=4*1024*1024*1024,
              let minOS=value["minOS"] as? String,osVersion(minOS) != nil,let zh=notes(value["notesZh"]),let en=notes(value["notesEn"]),
              let artifact=value["artifactId"] as? String,AxisBuildInfo.exact(artifact,"[A-Za-z0-9_.-]{1,128}"),artifact != ".",artifact != "..",
              let raw=value["url"] as? String,raw.count<=1024,
              let components=URLComponents(string:raw),components.scheme=="https",components.host==trust.origin,components.port==nil,components.user==nil,components.password==nil,components.query==nil,components.fragment==nil,
              components.percentEncodedPath=="/releases/\(artifact)",let url=components.url,url.absoluteString==raw
        else { throw denied }
        return Self(sequence:sequence,buildNumber:build,displayVersion:label,artifactURL:url,artifactSHA256:hash,artifactSize:size,sourceRevision:revision,minimumOS:minOS,notesZh:zh,notesEn:en)
    }
    func hasUpdate(installedSequence: Int64, installedBuild: Int64) -> Bool { sequence > installedSequence && buildNumber > installedBuild }
    // Only safe presentation fields cross the UI boundary; verified artifact
    // URL/hash remain native, and no download or installation is available.
    static func check(_ bytes: Data, signature: Data, trust: AxisUpdateTrust, now: Int64, installedSequence: Int64, installedBuild: Int64, currentOS: String, installedRevision: String? = nil) -> [String:Any] {
        do {
            guard installedSequence>0,installedBuild>0,let current=osVersion(currentOS) else{return ["state":"unknown"]}
            let manifest=try verify(bytes,signature:signature,trust:trust,now:now,installedSequence:installedSequence,installedBuild:installedBuild)
            guard let minimum=osVersion(manifest.minimumOS) else{return ["state":"unknown"]}
            let compatible = !current.lexicographicallyPrecedes(minimum)
            let newer=manifest.hasUpdate(installedSequence:installedSequence,installedBuild:installedBuild)
            // Matching numbers do not prove this installed build is the signed
            // release. A local candidate/unknown source must remain unknown.
            if !newer && installedRevision != manifest.sourceRevision {return ["state":"unknown"]}
            let status = !compatible ? "unsupported" : newer ? "newer" : "current"
            return ["state":status,"version":manifest.displayVersion,"build":String(manifest.buildNumber),"minOS":manifest.minimumOS,"notesZh":manifest.notesZh,"notesEn":manifest.notesEn]
        } catch {return ["state":"unknown"]}
    }
}

#if !AXIS_BUILD_INFO_TEST
final class AxisBuildInfoChannel {
    private let channel: FlutterMethodChannel
    init(messenger: FlutterBinaryMessenger) {
        channel=FlutterMethodChannel(name:"axis/build-info",binaryMessenger:messenger)
        channel.setMethodCallHandler { call,reply in
            guard call.arguments == nil || call.arguments is NSNull else { reply(FlutterError(code:"invalid_input",message:nil,details:nil));return }
            switch call.method {
            case "get": reply(AxisBuildInfo.current)
            case "checkUpdate": reply(["state":"unconfigured"])
            default: reply(FlutterMethodNotImplemented)
            }
        }
    }
    func dispose(){channel.setMethodCallHandler(nil)}
}
#endif
