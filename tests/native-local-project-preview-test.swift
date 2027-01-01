import Foundation
import Darwin
import Security

func require(_ condition: @autoclosure () -> Bool) {
    if !condition() { fatalError("synthetic preview assertion") }
}
func rejects(_ body: () throws -> Void) {
    do { try body(); fatalError("synthetic rejection missing") } catch {}
}
@main struct PreviewTest {
    static func main() throws {
        var pattern = Array("/private/tmp/axis-preview-test.XXXXXX".utf8CString)
        guard let ptr = mkdtemp(&pattern) else { fatalError("temporary fixture") }
        let base = URL(fileURLWithPath: String(cString: ptr), isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("project", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes:[.posixPermissions:0o700])
        func write(_ name: String, _ data: Data) throws { try data.write(to: root.appendingPathComponent(name)) }
        try write("README.md", Data("hello\nsynthetic".utf8))
        try write("empty.txt", Data())
        try write("binary.txt", Data([0,255]))
        try write("oversize.md", Data(repeating: 65, count:AxisLocalPreviewLease.maxBytes+1))
        try write("opaque.bin", Data("not shown".utf8))
        try write(".hidden.md", Data("hidden".utf8))
        let folder = root.appendingPathComponent("nested",isDirectory:true)
        try fm.createDirectory(at:folder,withIntermediateDirectories:false)
        try Data("nested".utf8).write(to:folder.appendingPathComponent("hidden-by-scope.md"))
        let outside = base.appendingPathComponent("outside.md")
        try Data("outside".utf8).write(to:outside)
        require(symlink(outside.path,root.appendingPathComponent("symlink.md").path)==0)
        require(link(outside.path,root.appendingPathComponent("hardlink.md").path)==0)
        require(mkfifo(root.appendingPathComponent("fifo.md").path,0o600)==0)
        let lease = try AxisLocalPreviewLease(selectedURL:root)
        let list = try lease.listing()
        func row(_ name: String) -> AxisLocalPreviewRow { list.rows.first{$0.name==name}! }
        require(!list.limited)
        require(try! lease.read(row("README.md")) == "hello\nsynthetic")
        require(try! lease.read(row("empty.txt")) == "")
        require(row("nested").folder && !row("nested").readable)
        require(!row("opaque.bin").readable && !row("oversize.md").readable && !row("hardlink.md").readable)
        require(!list.rows.contains{$0.name==".hidden.md" || $0.name=="symlink.md" || $0.name=="fifo.md" || $0.name=="hidden-by-scope.md"})
        rejects { _ = try lease.read(row("hardlink.md")) }
        rejects { _ = try lease.read(row("oversize.md")) }
        rejects { _ = try lease.read(row("binary.txt")) }
        rejects { _ = try lease.read(row("nested")) }
        try write("README.md", Data("replacement".utf8))
        rejects { _ = try lease.read(row("README.md")) }
        let rootLink = base.appendingPathComponent("root-alias")
        require(symlink(root.path,rootLink.path)==0)
        rejects { _ = try AxisLocalPreviewLease(selectedURL: rootLink) }
        let moved = base.appendingPathComponent("old-project")
        try fm.moveItem(at:root,to:moved)
        try fm.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        rejects { _ = try lease.listing() }
        rejects { _ = try lease.read(row("empty.txt")) }
        let replacement = base.appendingPathComponent("replacement-project")
        try fm.moveItem(at:root,to:replacement)
        try fm.moveItem(at:moved,to:root)
        rejects { _ = try lease.listing() }
        try fm.moveItem(at:root,to:moved)
        try fm.moveItem(at:replacement,to:root)
        let newLease = try AxisLocalPreviewLease(selectedURL:root)
        for n in 0...110 { try write("file-\(n).txt",Data("x".utf8)) }
        let capped = try newLease.listing()
        require(capped.rows.count == AxisLocalPreviewLease.maxRows && capped.limited)
        newLease.revoke()
        rejects { _ = try newLease.listing() }
        rejects { _ = try newLease.read(capped.rows[0]) }
        _ = try AxisLocalPreviewCommand.parse("choose",["english":false])
        _ = try AxisLocalPreviewCommand.parse("show",["handle":UUID().uuidString.lowercased()])
        rejects { _ = try AxisLocalPreviewCommand.parse("choose",["english":false,"path":"/synthetic"]) }
        rejects { _ = try AxisLocalPreviewCommand.parse("choose",["english":1]) }
        rejects { _ = try AxisLocalPreviewCommand.parse("show",["handle":"../synthetic"]) }
        rejects { _ = try AxisLocalPreviewCommand.parse("show",["handle":UUID().uuidString.lowercased(),"file":"README.md"]) }
        rejects { _ = try AxisLocalPreviewCommand.parse("read",["path":"/synthetic"]) }
        let product = AxisLocalPreviewAvailability.identifier
        let team = "ABCDEFGHIJ"
        let allow: (String)->Any? = { _ in true }
        require(AxisLocalPreviewAvailability.requirement(configuration:false,team:team,bundle:product,entitlement:allow)==nil)
        require(AxisLocalPreviewAvailability.requirement(configuration:true,team:nil,bundle:product,entitlement:allow)==nil)
        require(AxisLocalPreviewAvailability.requirement(configuration:true,team:"invalid",bundle:product,entitlement:allow)==nil)
        require(AxisLocalPreviewAvailability.requirement(configuration:true,team:team,bundle:"com.axis.qa.unrelated",entitlement:allow)==nil)
        require(AxisLocalPreviewAvailability.requirement(configuration:1,team:team,bundle:product,entitlement:allow)==nil)
        require(AxisLocalPreviewAvailability.requirement(configuration:true,team:team,bundle:product,entitlement:{_ in false})==nil)
        let requirement = AxisLocalPreviewAvailability.requirement(configuration:true,team:team,bundle:product,entitlement:allow)
        require(requirement == "anchor apple generic and identifier \"com.axis.local.axisClient\" and certificate leaf[subject.OU] = \"ABCDEFGHIJ\"")
        var parsed: SecRequirement?
        require(SecRequirementCreateWithString(requirement! as CFString, [], &parsed) == errSecSuccess && parsed != nil)
        print("PASS: actual temporary directory preview, bounded text and native command rejections")
    }
}
