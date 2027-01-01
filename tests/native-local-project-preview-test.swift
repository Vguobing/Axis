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
        try write("c1.txt", Data("bad\u{0085}".utf8))
        try write("bidi.txt", Data("bad\u{202e}".utf8))
        try write("invisible.txt", Data("bad\u{200d}".utf8))
        try write("mac-hidden.md", Data("hidden".utf8))
        require(chflags(root.appendingPathComponent("mac-hidden.md").path,UInt32(UF_HIDDEN))==0)
        try write("flag-switch.txt", Data("initial text".utf8))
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
        require(!list.rows.contains{$0.name==".hidden.md" || $0.name=="symlink.md" || $0.name=="fifo.md" || $0.name=="hidden-by-scope.md" || $0.name=="mac-hidden.md"})
        rejects { _ = try lease.read(row("hardlink.md")) }
        rejects { _ = try lease.read(row("oversize.md")) }
        rejects { _ = try lease.read(row("binary.txt")) }
        rejects { _ = try lease.read(row("c1.txt")) }
        rejects { _ = try lease.read(row("bidi.txt")) }
        rejects { _ = try lease.read(row("invisible.txt")) }
        require(lease.isActive)
        let flagLease = try AxisLocalPreviewLease(selectedURL:root)
        let flagRow = try flagLease.listing().rows.first{$0.name=="flag-switch.txt"}!
        require(chflags(root.appendingPathComponent("flag-switch.txt").path,UInt32(UF_HIDDEN))==0)
        rejects { _ = try flagLease.read(flagRow) }
        require(!flagLease.isActive)
        require(chflags(root.appendingPathComponent("flag-switch.txt").path,0)==0)
        rejects { _ = try flagLease.listing() }
        rejects { _ = try lease.read(row("nested")) }
        try write("README.md", Data("replacement".utf8))
        rejects { _ = try lease.read(row("README.md")) }
        require(!lease.isActive)
        rejects { _ = try lease.read(row("empty.txt")) }
        let rootLease = try AxisLocalPreviewLease(selectedURL:root)
        let rootEmpty = try rootLease.listing().rows.first{$0.name=="empty.txt"}!
        let rootLink = base.appendingPathComponent("root-alias")
        require(symlink(root.path,rootLink.path)==0)
        rejects { _ = try AxisLocalPreviewLease(selectedURL: rootLink) }
        let moved = base.appendingPathComponent("old-project")
        try fm.moveItem(at:root,to:moved)
        try fm.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        rejects { _ = try rootLease.listing() }
        rejects { _ = try rootLease.read(rootEmpty) }
        let replacement = base.appendingPathComponent("replacement-project")
        try fm.moveItem(at:root,to:replacement)
        try fm.moveItem(at:moved,to:root)
        rejects { _ = try rootLease.listing() }
        try fm.moveItem(at:root,to:moved)
        try fm.moveItem(at:replacement,to:root)
        require(chflags(root.path,UInt32(UF_HIDDEN))==0)
        rejects { _ = try AxisLocalPreviewLease(selectedURL:root) }
        require(chflags(root.path,0)==0)
        let hiddenRootLease = try AxisLocalPreviewLease(selectedURL:root)
        require(chflags(root.path,UInt32(UF_HIDDEN))==0)
        rejects { _ = try hiddenRootLease.listing() }
        require(!hiddenRootLease.isActive)
        require(chflags(root.path,0)==0)
        rejects { _ = try hiddenRootLease.listing() }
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
        let team = "ABCDEFGHIJ", hash = String(repeating:"a",count:40)
        func req(_ configuration: Any?, _ infoTeam: Any?, _ bundle: String? = product, _ approved: String? = team, _ approvedHash: String? = hash) -> String? {
            AxisLocalPreviewAvailability.requirement(configuration:configuration, team:infoTeam, bundle:bundle, approvedTeam:approved, approvedCDHash:approvedHash)
        }
        require(AxisLocalPreviewAvailability.approvedPublisherTeam == nil && AxisLocalPreviewAvailability.approvedPublisherCDHash == nil)
        require(req(false,team)==nil)
        require(req(true,nil)==nil)
        require(req(true,"invalid")==nil)
        require(req(true,"ZZZZZZZZZZ")==nil)
        require(req(true,team,"com.axis.qa.unrelated")==nil)
        require(req(true,team,product,nil)==nil)
        require(req(true,team,product,team,nil)==nil)
        require(req(1,team)==nil)
        let requirement = req(true,team)
        require(requirement == "anchor apple generic and identifier \"com.axis.local.axisClient\" and certificate leaf[subject.OU] = \"ABCDEFGHIJ\" and cdhash H\"\(hash)\"")
        var parsed: SecRequirement?
        require(SecRequirementCreateWithString(requirement! as CFString, [], &parsed) == errSecSuccess && parsed != nil)
        let baseEnt:[String:Any] = [AxisLocalPreviewAvailability.sandbox:true, AxisLocalPreviewAvailability.readOnly:true,
                                  "com.apple.security.network.client":true]
        func ent(_ changes: [String:Any] = [:], taskChanges: [String:Any] = [:]) -> Bool {
            let signed = baseEnt.merging(changes){_,new in new}
            let runtime = signed.merging(taskChanges){_,new in new}
            return AxisLocalPreviewAvailability.allowedEntitlements(signed,team:team,task:{runtime[$0]})
        }
        require(ent())
        require(!ent(["com.apple.security.get-task-allow":true]))
        require(!ent(["get-task-allow":true]))
        require(!ent(["com.apple.security.files.user-selected.read-write":true]))
        require(!ent(["com.apple.security.temporary-exception.files.absolute-path.read-only":["/"]]))
        require(!ent(["com.apple.security.network.server":true]))
        require(!ent(taskChanges:["com.apple.security.files.user-selected.read-write":true]))
        require(!ent(taskChanges:[AxisLocalPreviewAvailability.readOnly:false]))
        require(!ent(["com.apple.developer.team-identifier":"ZZZZZZZZZZ"]))
        require(AxisLocalPreviewTransition.decide(stamp:1,generation:1,authority:true) == .proceed)
        require(AxisLocalPreviewTransition.decide(stamp:1,generation:2,authority:false) == .ignoreLate)
        require(AxisLocalPreviewTransition.decide(stamp:2,generation:2,authority:false) == .revoke)
        print("PASS: actual temporary directory preview, bounded text and native command rejections")
    }
}
