import Foundation
import CryptoKit
import Darwin

private let manifest = String(repeating:"a",count:64)
private let prompt = Data("Synthetic fixture: hello 世界".utf8)
private let output = Data("Synthetic only: 好的🙂".utf8)
private func digest(_ bytes:Data)->String { SHA256.hash(data:bytes).map{String(format:"%02x",$0)}.joined() }
private enum TestFailure:Error { case failed }
private func require(_ condition:@autoclosure () throws -> Bool,_ explanation:String)throws{
    guard try condition() else { fputs("FAIL: "+explanation+"\n",stderr);throw TestFailure.failed }
}
private func denied(_ action:() throws -> Void)throws{
    do { try action(); throw TestFailure.failed }
    catch is AxisLocalChatLedgerError {}
}
private func fixtureDir() throws -> String {
    var path=Array("/private/tmp/axis-native-local-chat-ledger.XXXXXX".utf8CString)
    guard let result=mkdtemp(&path) else {throw TestFailure.failed}
    return String(cString:result)
}
private func result(_ ticket:AxisNativeChatClaimTicket,output:Data=output,end:AxisNativeChatSyntheticResult.End = .eog,
                    count:Int=2,units:Int?=nil,sha:String?=nil,nonce:String?=nil)->AxisNativeChatSyntheticResult {
    AxisNativeChatSyntheticResult(bindingDigest:ticket.binding.digest,nonce:nonce ?? ticket.nonce,end:end,generated:count,
       output:output,outputUTF16:units ?? (String(data:output,encoding:.utf8)?.utf16.count ?? 0),outputDigest:sha ?? digest(output))
}
private func dispatch(_ db:AxisLocalChatReceiverLedger,prompt:Data=prompt)throws->AxisNativeChatClaimTicket {
    let b=try db.prepare(prompt)
    let approved=try db.decide(b,.approve,prompt:prompt)
    try require(approved.source=="synthetic_native_chat_receiver" && approved.state == .prepared,"synthetic approval only")
    try require(approved.user?.text==String(data:prompt,encoding:.utf8) && approved.assistant==nil,"user exact")
    let ticket=try db.claim(b)
    let run=try db.burnRun(ticket)
    try require(run.prompt==prompt && run.nonce==ticket.nonce && run.binding==b,"exact burned dispatch")
    try denied{_=try db.burnRun(ticket)}
    try denied{_=try db.claim(b)}
    return ticket
}
@main private struct AxisChatReceiverLedgerTest {
    static func main() {
        do { try run() }
        catch { fputs("FAIL native chat ledger fixture: \(error)\n",stderr); exit(1) }
    }
    static func run() throws {
        let args=CommandLine.arguments
        if args.count==4 && args[1]=="--child" {
            let db=try AxisLocalChatReceiverLedger.syntheticFixture(directory:args[2],create:false,manifest:manifest)
            let b=try db.prepare(prompt)
            _=try db.decide(b,.approve,prompt:prompt)
            if args[3] != "prepared" {
                let ticket=try db.claim(b)
                if args[3]=="dispatch" { _=try db.burnRun(ticket) }
            }
            // Real abrupt process exit; no destructor or close path. The
            // parent opens the same SQLite file after the kernel releases lock.
            _exit(42)
        }
        try denied{_=try AxisLocalChatReceiverLedger.openProduction()}
        let path=try fixtureDir()
        defer{try? FileManager.default.removeItem(atPath:path)}
        var db:AxisLocalChatReceiverLedger?=try AxisLocalChatReceiverLedger.syntheticFixture(directory:path,create:true,manifest:manifest)
        try denied{_=try AxisLocalChatReceiverLedger.syntheticFixture(directory:path,create:false,manifest:manifest)}
        try denied{_=try AxisLocalChatReceiverLedger.syntheticFixture(directory:"/private/tmp",create:false,manifest:manifest)}
        let d=db!
        // Foreign scope and exact input digest both must fail.
        let path2=try fixtureDir();defer{try? FileManager.default.removeItem(atPath:path2)}
        let other=try AxisLocalChatReceiverLedger.syntheticFixture(directory:path2,create:true,manifest:manifest)
        let foreign=try other.prepare(prompt)
        try denied{_=try d.decide(foreign,.approve,prompt:prompt)}
        let b=try d.prepare(prompt)
        try denied{_=try d.decide(b,.approve,prompt:Data("different".utf8))}
        let rejected=try d.decide(b,.reject,prompt:prompt)
        try require(rejected.user==nil && rejected.assistant==nil && rejected.state == .notDispatched && rejected.terminalEvent != nil,"reject no prompt")
        try denied{_=try d.claim(b)}
        try denied{_=try d.decide(b,.approve,prompt:prompt)}
        print("PASS scope, private lock, disabled production, digest, reject/no body")
        let ticket=try dispatch(d)
        try denied{_=try d.settleSynthetic(ticket,result(ticket,nonce:String(repeating:"f",count:64)))}
        let done=try d.settleSynthetic(ticket,result(ticket))
        try require(done.state == .completed && done.assistant?.text==String(data:output,encoding:.utf8) && done.outputDigest==digest(output) && done.terminalEvent != nil,"atomic completed")
        try require(try d.snapshot(ticket.binding)==done,"stable atomic receipt")
        try denied{_=try d.settleSynthetic(ticket,result(ticket))}
        let length=try dispatch(d)
        try require(try d.settleSynthetic(length,result(length,end:.length,count:128)).state == .completed,"length terminal")
        print("PASS one-use claim/burn, exact frozen prompt, EOG/length, late deny")
        for kind in ["utf8","utf16","sha","eog","length","marker","oversize"] {
            let t=try dispatch(d)
            let invalid:AxisNativeChatSyntheticResult
            switch kind {
            case "utf8": invalid=result(t,output:Data([0xc0,0x80]))
            case "utf16": invalid=result(t,units:1)
            case "sha": invalid=result(t,sha:String(repeating:"0",count:64))
            case "eog": invalid=result(t,count:128)
            case "length": invalid=result(t,end:.length,count:127)
            case "marker":invalid=result(t,output:Data("<|assistant|>".utf8))
            default:invalid=result(t,output:Data(repeating:65,count:8193))
            }
            let unknown=try d.settleSynthetic(t,invalid)
            try require(unknown.state == .unknown && unknown.assistant==nil && unknown.outputDigest==nil,"bad receipt has no body "+kind)
            try denied{_=try d.burnRun(t)}
            try denied{_=try d.settleSynthetic(t,result(t))}
        }
        for data in [Data(),Data([0xff]),Data("evil\u{202e}".utf8),Data("x<|".utf8)] {try denied{_=try d.prepare(data)}}
        print("PASS malformed/oversize/marker/input/UTF16/hash terminal unknown")
        let prepRollback=try d.prepare(prompt)
        try d.fixtureFailApprovedEvent(true)
        try denied{_=try d.decide(prepRollback,.approve,prompt:prompt)}
        try denied{_=try d.snapshot(prepRollback)}
        try d.fixtureFailApprovedEvent(false)
        try require(try d.decide(prepRollback,.approve,prompt:prompt).state == .prepared,"explicit retry after definite precommit rollback")
        let noGrant=try d.claim(prepRollback)
        try d.fixtureFailDispatchEvent(true)
        try denied{_=try d.burnRun(noGrant)}
        try d.fixtureFailDispatchEvent(false)
        try require(try d.snapshot(prepRollback).state == .claimed,"failed dispatch atomic rollback")
        try denied{_=try d.burnRun(noGrant)}
        try require(try d.cancel(prepRollback).state == .notDispatched,"no grant escaped failed transaction")
        let rollback=try dispatch(d)
        try d.fixtureFailTerminalLink(true)
        try denied{_=try d.settleSynthetic(rollback,result(rollback))}
        let after=try d.snapshot(rollback.binding)
        try require(after.state == .dispatchCommitted && after.assistant==nil && after.terminalEvent==nil && after.outputDigest==nil,"terminal transaction rollback no ghost")
        try d.fixtureFailTerminalLink(false)
        try denied{_=try d.settleSynthetic(rollback,result(rollback))}
        try require(try d.cancel(rollback.binding).state == .unknown,"burned failure cancel unknown")
        print("PASS terminal rollback, no retry, unknown")
        // Keep the first ledger alive; reopen/crash exercises independently
        // created exact fixture directories and real process interruption.
        db=nil
        for phase in ["prepared","claimed","dispatch"] {
            let crashPath=try fixtureDir()
            defer{try? FileManager.default.removeItem(atPath:crashPath)}
            do { _=try AxisLocalChatReceiverLedger.syntheticFixture(directory:crashPath,create:true,manifest:manifest) }
            let child=Process()
            child.executableURL=URL(fileURLWithPath:args[0]).standardizedFileURL
            child.arguments=["--child",crashPath,phase]
            try child.run()
            child.waitUntilExit()
            try require(child.terminationReason == .exit && child.terminationStatus==42,"actual interrupted child")
            let reopened=try AxisLocalChatReceiverLedger.syntheticFixture(directory:crashPath,create:false,manifest:manifest)
            let bindings=try reopened.fixtureBindings()
            try require(bindings.count==1 && bindings[0].instance != reopened.instance,"historic instance")
            let recovered=try reopened.snapshot(bindings[0])
            try require(recovered.state == (phase=="dispatch" ? .unknown:.notDispatched) && recovered.user != nil && recovered.assistant==nil && recovered.terminalEvent != nil,"reopened terminal "+phase)
            try denied{_=try reopened.claim(bindings[0])}
            try denied{_=try reopened.decide(bindings[0],.approve,prompt:prompt)}
        }
        let durablePath=try fixtureDir()
        defer{try? FileManager.default.removeItem(atPath:durablePath)}
        let terminalBinding:AxisNativeChatBinding, terminalSnapshot:AxisNativeChatSnapshot
        do {
            let first=try AxisLocalChatReceiverLedger.syntheticFixture(directory:durablePath,create:true,manifest:manifest)
            let t=try dispatch(first)
            terminalBinding=t.binding
            terminalSnapshot=try first.settleSynthetic(t,result(t))
        }
        try denied{_=try AxisLocalChatReceiverLedger.syntheticFixture(directory:durablePath,create:false,manifest:String(repeating:"b",count:64))}
        let durable=try AxisLocalChatReceiverLedger.syntheticFixture(directory:durablePath,create:false,manifest:manifest)
        try require(try durable.snapshot(terminalBinding)==terminalSnapshot,"committed assistant/event/receipt survive actual reopen")
        try denied{_=try durable.claim(terminalBinding)}
        print("PASS 3 actual child interruption/reopen outcomes and durable completed receipt, no replay")
        print("ALL native chat ledger synthetic fixture tests passed (5 groups)")
    }
}
