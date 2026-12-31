import Foundation
import CryptoKit

@main
struct PortableHostResolverTests {
    static let team = "TEST000001"
    static let revision = String(repeating:"a",count:40)
    static let version = "0.0.129"
    static let nodeBytes = Data("synthetic bytes, never executable".utf8)
    static func sha(_ bytes:Data) -> String {
        SHA256.hash(data:bytes).map{String(format:"%02x",$0)}.joined()
    }
    static func fail(_ block:() throws -> Void) {
        do { try block(); fatalError("Unexpected acceptance") } catch {}
    }
    static func store(_ root: URL, _ relative: String, _ bytes: Data) throws {
        let target = root.appendingPathComponent(relative)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(),withIntermediateDirectories:true,
            attributes:[.posixPermissions:0o700])
        try bytes.write(to:target)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:target.path)
    }
    static func canonicalClosure() -> Data {
        // Deliberately construct the exact independent Python stage key/order
        // canonical format rather than using the resolver's JSON serializer.
        let rows = AxisPortableHostResolver.syntheticModuleNames.map { name -> String in
            let bytes=Data(("// synthetic "+name+"\n").utf8)
            return "{\"length\":\(bytes.count),\"path\":\"Contents/Resources/host/\(name)\",\"sha256\":\"\(sha(bytes))\"}"
        }
        return Data(("{\"architecture\":\"arm64\",\"files\":["+rows.joined(separator:",")+"],\"format\":\"axis-host-source-closure-v1\",\"hostVersion\":\""+version+"\",\"minOS\":\"13.5\",\"sourceRevision\":\""+revision+"\"}\n").utf8)
    }
    static func manifest(closure: Data, replace: [String:String] = [:]) -> Data {
        let values = [
            "axis-portable-host-v1","portable-release","macos","arm64","13.5",
            AxisPortableHostManifest.appID,AxisPortableHostManifest.serviceID,team,revision,version,"129","24.24.0",
            AxisPortableHostManifest.executable,sha(nodeBytes),String(nodeBytes.count),
            AxisPortableHostManifest.entry,sha(closure),AxisPortableHostManifest.runtimeSuffix
        ]
        return Data(zip(AxisPortableHostManifest.fields,values).map{"\($0)=\(replace[$0] ?? $1)"}.joined(separator:"\n").appending("\n").utf8)
    }
    static func bind(_ root: URL, _ closure: Data, _ key: Curve25519.Signing.PrivateKey, replace: [String:String] = [:]) throws {
        let bytes = manifest(closure:closure,replace:replace)
        try store(root,"Contents/Resources/source-closure.json",closure)
        try store(root,"Contents/Resources/AxisPortableHost.manifest",bytes)
        try store(root,"Contents/Resources/AxisPortableHost.manifest.sig",key.signature(for:bytes))
    }
    static func main() throws {
        do { _ = try AxisPortableHostResolver.openProduction(); fatalError("production unexpectedly opened") }
        catch AxisPortableHostResolverError.unavailable {}
        let root=FileManager.default.temporaryDirectory.appendingPathComponent("axis-resolver-fixture-"+UUID().uuidString)
            .resolvingSymlinksInPath().standardizedFileURL
        try FileManager.default.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? FileManager.default.removeItem(at:root) }
        let key=Curve25519.Signing.PrivateKey(), closure=canonicalClosure()
        try store(root,AxisPortableHostManifest.executable,nodeBytes)
        for name in AxisPortableHostResolver.syntheticModuleNames {
            try store(root,"Contents/Resources/host/"+name,Data(("// synthetic "+name+"\n").utf8))
        }
        try bind(root,closure,key)
        func validate(_ publisher:Data=key.publicKey.rawRepresentation,_ expectedTeam:String=team) throws {
            try AxisPortableHostResolver.syntheticValidate(helper:root,publisherKey:publisher,team:expectedTeam)
        }
        try validate()
        fail{try validate(Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)}
        fail{try validate(key.publicKey.rawRepresentation,"TEST000002")}
        let manifestPath="Contents/Resources/AxisPortableHost.manifest"
        var tampered=manifest(closure:closure);tampered[tampered.startIndex+3]^=1
        try store(root,manifestPath,tampered);fail{try validate()}
        try bind(root,closure,key,replace:["minimum-os":"12.0"]);fail{try validate()}
        try bind(root,closure,key,replace:["node-version":"24.24.1"]);fail{try validate()}
        try bind(root,closure,key,replace:["source":String(repeating:"b",count:40)]);fail{try validate()}
        try bind(root,closure,key)
        var different=nodeBytes;different[different.startIndex]^=1
        try store(root,AxisPortableHostManifest.executable,different);fail{try validate()}
        try store(root,AxisPortableHostManifest.executable,nodeBytes)
        let noncanonical=Data(" ".utf8)+closure
        try bind(root,noncanonical,key);fail{try validate()}
        let duplicate=Data(String(decoding:closure,as:UTF8.self).replacingOccurrences(of:"{\"architecture\":\"arm64\",",with:"{\"architecture\":\"arm64\",\"architecture\":\"arm64\",").utf8)
        try bind(root,duplicate,key);fail{try validate()}
        try bind(root,closure,key)
        let name=AxisPortableHostResolver.syntheticModuleNames[0]
        let modulePath="Contents/Resources/host/"+name
        let original=Data(("// synthetic "+name+"\n").utf8)
        try store(root,modulePath,Data(repeating:0,count:original.count));fail{try validate()}
        try store(root,modulePath,original)
        let extra=root.appendingPathComponent("Contents/Resources/host/extra.mjs")
        try store(root,"Contents/Resources/host/extra.mjs",Data("synthetic".utf8));fail{try validate()}
        try FileManager.default.removeItem(at:extra)
        let target=root.appendingPathComponent(modulePath)
        try FileManager.default.removeItem(at:target)
        try FileManager.default.createSymbolicLink(at:target,withDestinationURL:root.appendingPathComponent(AxisPortableHostManifest.executable))
        fail{try validate()}
        try FileManager.default.removeItem(at:target);try store(root,modulePath,original)
        let alias=root.appendingPathComponent("synthetic-hardlink")
        try FileManager.default.linkItem(at:target,to:alias);fail{try validate()}
        try FileManager.default.removeItem(at:alias)
        try validate()
        let fixed=try AxisPortableHostResolver.syntheticRuntimeLocation(home:"/Users/fixture")
        precondition(fixed.path=="/Users/fixture/Library/Application Support/com.axis.local.hostHelper/runtime")
        for invalid in ["/","relative","/Users/../fixture","/Users/fixture\0bad"] {
            fail{_ = try AxisPortableHostResolver.syntheticRuntimeLocation(home:invalid)}
        }
        print("portable resolver synthetic: valid signed bytes + exact closure, 17 rejection cases, runtime suffix only, production hard closed")
    }
}
