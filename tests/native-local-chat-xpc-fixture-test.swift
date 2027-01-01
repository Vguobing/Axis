import Foundation
import CryptoKit
import Darwin
import SQLite3
private enum Failed:Error{case check;case line(UInt)}
private func check(_ ok:@autoclosure () throws->Bool,line:UInt=#line)throws{guard try ok() else{throw Failed.line(line)}}
private func hash(_ bytes:Data)->String{SHA256.hash(data:bytes).map{String(format:"%02x",$0)}.joined()}
private func query(_ path:String,_ sql:String)throws->String{
    var db:OpaquePointer?,s:OpaquePointer?
    guard sqlite3_open_v2(path,&db,SQLITE_OPEN_READONLY,nil)==SQLITE_OK,let db else{throw Failed.check};defer{sqlite3_close(db)}
    guard sqlite3_prepare_v2(db,sql,-1,&s,nil)==SQLITE_OK,let s else{throw Failed.check};defer{sqlite3_finalize(s)}
    guard sqlite3_step(s)==SQLITE_ROW,let value=sqlite3_column_text(s,0) else{throw Failed.check}
    return String(cString:value)
}
@main private struct Verify {
    static func main() throws {
        // Exact ephemeral Ed25519 verifier; generated fixture-only key never
        // saved, used for an Apple code signature, or returned/logged.
        let p=Data("axis/native-local-chat-xpc-fixture/v1\nTEST\n".utf8),key=Curve25519.Signing.PrivateKey()
        let sig=try key.signature(for:p),pub=key.publicKey.rawRepresentation
        var digest=[CChar](repeating:0,count:65)
        func verify(_ data:Data,_ signature:Data,_ publicKey:Data)->Int32{
            data.withUnsafeBytes{d in signature.withUnsafeBytes{s in publicKey.withUnsafeBytes{k in
                axisFixtureManifestVerify(d.bindMemory(to:UInt8.self).baseAddress,data.count,s.bindMemory(to:UInt8.self).baseAddress,k.bindMemory(to:UInt8.self).baseAddress,&digest)
            }}}
        }
        try check(verify(p,sig,pub)==1)
        try check(String(cString:digest)==hash(p))
        try check(verify(p+Data([0x78]),sig,pub)==0)
        try check(verify(p,sig,Data(repeating:0,count:32))==0)
        try check(verify(p,sig,Curve25519.Signing.PrivateKey().publicKey.rawRepresentation)==0)
        print("PASS: real detached Ed25519 fixture manifest verifier, wrong key/content and default zero rejected")
        // Direct adapter test uses *fake XPC authority*: actual native SQLite,
        // no claim of peer provenance or inference. Run only in own temporary
        // sandbox test directory supplied by the script and clean it on exit.
        guard let root=ProcessInfo.processInfo.environment["AXIS_TEST_FIXTURE_ROOT"],let temp=realpath(root,nil) else{throw Failed.check}
        defer{free(temp)};try check(String(cString:temp)==root)
        let manifest=String(repeating:"a",count:64),payload=Data("Axis isolated XPC fixture".utf8),result=Data("Synthetic XPC ledger receipt".utf8)
        var nonce=[CChar](repeating:0,count:65),binding=nonce,input=nonce
        guard let lease=manifest.withCString({axisFixtureLedgerBegin($0,&nonce,&binding,&input)}) else{throw Failed.check}
        defer { axisFixtureLedgerClose(lease) }
        var prompt=[UInt8](repeating:0,count:1024)
        try check(axisFixtureLedgerBurn(lease,&prompt,prompt.count)==payload.count)
        try check(Data(prompt.prefix(payload.count))==payload)
        try check(String(cString:input)==hash(payload))
        try check(axisFixtureLedgerBurn(lease,&prompt,prompt.count)==0)
        func settle(_ data:Data,_ digest:String,_ count:Int=1)->Int32{
            data.withUnsafeBytes{b in digest.withCString{d in axisFixtureLedgerSettle(lease,b.bindMemory(to:UInt8.self).baseAddress,data.count,d,count,data.count,1)}}
        }
        try check(settle(result,String(repeating:"0",count:64))==0)
        try check(settle(result,hash(result))==1)
        try check(settle(result,hash(result))==0)
        let dirs=try FileManager.default.contentsOfDirectory(atPath:root).filter{$0.hasPrefix("axis-native-signed-chat-fixture.")}
        try check(dirs.count==1)
        let db=root+"/"+dirs[0]+"/chat.sqlite"
        try check(query(db,"SELECT source FROM meta")=="synthetic_native_chat_receiver")
        try check(query(db,"SELECT COUNT(*) FROM requests WHERE state='completed'")=="1")
        try check(query(db,"SELECT COUNT(*) FROM messages")=="2")
        try check(query(db,"SELECT COUNT(*) FROM receipts")=="1")
        try check(query(db,"SELECT COUNT(*) FROM events WHERE kind='dispatch_committed'")=="1")
        print("PASS: actual service adapter owns single SQLite ledger, one burn and one durable terminal, invalid/replay denied")
    }
}
