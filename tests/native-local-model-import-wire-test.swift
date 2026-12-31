import Foundation
import CryptoKit
import Darwin

private enum Failure: Error { case failed }
private var checks = 0
private func require(_ value: Bool,_ name: String) throws {
    checks += 1
    if !value { print("FAIL " + name); throw Failure.failed }
}
private func expect(_ error: AxisLocalModelImportWireError,_ name: String,_ op: () throws -> Void) throws {
    do { try op(); try require(false,name) }
    catch let value as AxisLocalModelImportWireError { try require(value == error,name) }
}
private func hex(_ character: String) -> String { String(repeating:character,count:64) }
private func canonical(_ values: [Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject:values,options:[.withoutEscapingSlashes])
}
private func mutate(_ raw: Data,_ index: Int,_ value: Any,reDigest: Bool = true) throws -> Data {
    var a = try JSONSerialization.jsonObject(with:raw) as! [Any]
    a[index] = value
    if reDigest {
        a.removeLast()
        a.append(SHA256.hash(data:try canonical(a)).map{ String(format:"%02x",$0) }.joined())
    }
    return try canonical(a)
}
private func lease(_ scope: AxisLocalModelImportScope,_ tag: String,_ nonceTag: String) throws -> AxisLocalModelImportLease {
    try AxisLocalModelImportLease(scope:scope,intent:hex(tag),nonce:hex(nonceTag),issuedAtMs:1000,expiresAtMs:2000)
}
private func fixture(_ root: URL,_ name: String,good: Bool = true) throws -> URL {
    let url = root.appendingPathComponent(name)
    var bytes = Data(repeating:0,count:32)
    if good { bytes.replaceSubrange(0..<8,with:[0x47,0x47,0x55,0x46,3,0,0,0]) }
    try bytes.write(to:url,options:.withoutOverwriting)
    try require(Darwin.chmod(url.path,0o600) == 0,"fixture mode")
    return url
}

@main struct Test {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else { throw Failure.failed }
        let root = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        var rootStat = stat()
        try require(lstat(root.path,&rootStat) == 0 && (rootStat.st_mode&S_IFMT) == S_IFDIR &&
            (rootStat.st_mode&0o777) == 0o700 && rootStat.st_uid == getuid(),"owned private synthetic root")
        let scope = try AxisLocalModelImportScope(actor:"host-admin",journalId:hex("a"),runtimeId:hex("b"),
            instanceId:hex("c"),registryId:hex("d"))
        let other = try AxisLocalModelImportScope(actor:"host-admin",journalId:hex("a"),runtimeId:hex("b"),
            instanceId:hex("e"),registryId:hex("d"))
        let first = try lease(scope,"1","2")
        let raw = try first.encode()
        try require(try AxisLocalModelImportLease.decode(raw) == first,"lease round trip")
        try expect(.invalidWire,"wrong actor"){ _ = try AxisLocalModelImportScope(actor:"guest",journalId:hex("a"),runtimeId:hex("b"),instanceId:hex("c"),registryId:hex("d")) }
        try expect(.invalidWire,"same intent nonce"){ _ = try lease(scope,"1","1") }
        try expect(.invalidWire,"bad TTL"){ _ = try AxisLocalModelImportLease(scope:scope,intent:hex("1"),nonce:hex("2"),issuedAtMs:1,expiresAtMs:120_002) }
        try expect(.scopeMismatch,"changed scope"){ try first.check(scope:other,nowMs:1500) }
        try expect(.expired,"not yet issued"){ try first.check(scope:scope,nowMs:999) }
        try expect(.expired,"expired at boundary"){ try first.check(scope:scope,nowMs:2000) }
        for (index,value) in [
            (0,"wrong-schema" as Any),(1,"execute-model" as Any),(2,"guest" as Any),
            (3,"bad-journal" as Any),(4,"bad-runtime" as Any),(5,"bad-instance" as Any),(6,"bad-registry" as Any),
            (7,"bad-intent" as Any),(8,"bad-nonce" as Any),(9,true as Any),(10,1000 as Any),
        ] {
            try expect(.invalidWire,"malformed lease field"){ _ = try AxisLocalModelImportLease.decode(mutate(raw,index,value)) }
        }
        try expect(.invalidWire,"digest alteration"){ _ = try AxisLocalModelImportLease.decode(mutate(raw,11,hex("f"),reDigest:false)) }
        var extra = try JSONSerialization.jsonObject(with:raw) as! [Any]
        extra.append("extra")
        try expect(.invalidWire,"extra field"){ _ = try AxisLocalModelImportLease.decode(canonical(extra)) }
        try expect(.invalidWire,"noncanonical whitespace"){ _ = try AxisLocalModelImportLease.decode(Data([32])+raw) }
        try expect(.invalidWire,"oversized data"){ _ = try AxisLocalModelImportLease.decode(Data(repeating:65,count:4097)) }
        try expect(.peerNotVerified,"production gate refuses valid lease"){ _ = try AxisLocalModelImportWireSession.beginProduction(lease:first,expectedScope:scope,nowMs:1500) }

        let ledger = AxisLocalModelImportWireSession.SyntheticReplayLedger()
        let initial = try AxisLocalModelImportWireSession.beginSynthetic(lease:first,expectedScope:scope,nowMs:1500,ledger:ledger)
        try require(initial.evidenceLabel == "synthetic_wire_validated_not_authorized","synthetic label")
        try expect(.syntheticOnly,"synthetic session cannot authorize picker"){ _ = try initial.authorizedFileIntent() }
        try expect(.replay,"lease replay"){ _ = try AxisLocalModelImportWireSession.beginSynthetic(lease:first,expectedScope:scope,nowMs:1500,ledger:ledger) }
        try expect(.replay,"same intent new nonce"){ _ = try AxisLocalModelImportWireSession.beginSynthetic(lease:lease(scope,"1","3"),expectedScope:scope,nowMs:1500,ledger:ledger) }
        try expect(.replay,"same nonce new intent"){ _ = try AxisLocalModelImportWireSession.beginSynthetic(lease:lease(scope,"3","2"),expectedScope:scope,nowMs:1500,ledger:ledger) }

        let source = try fixture(root,"tiny.gguf")
        let secondSource = try fixture(root,"same-bytes-other-inode.gguf")
        let invalidSource = try fixture(root,"invalid.gguf",good:false)
        let sourceBytes = try Data(contentsOf:source)
        let fd = Darwin.open(source.path,O_RDONLY|O_CLOEXEC|O_NOFOLLOW)
        let otherFD = Darwin.open(secondSource.path,O_RDONLY|O_CLOEXEC|O_NOFOLLOW)
        let invalidFD = Darwin.open(invalidSource.path,O_RDONLY|O_CLOEXEC|O_NOFOLLOW)
        let rwFD = Darwin.open(source.path,O_RDWR|O_CLOEXEC|O_NOFOLLOW)
        let noCloexecFD = Darwin.open(source.path,O_RDONLY|O_NOFOLLOW)
        defer { for f in [fd,otherFD,invalidFD,rwFD,noCloexecFD] where f >= 0 { Darwin.close(f) } }
        try require([fd,otherFD,invalidFD,rwFD,noCloexecFD].allSatisfy{$0 >= 0},"owned fixture descriptors")
        let metadata = try AxisLocalModelImportFDMetadata.inspectReadOnlyFD(fd)
        try require(metadata.sizeBytes == 32 && metadata.owner == UInt64(getuid()),"exact live identity")
        try expect(.fdMismatch,"writeable descriptor"){ _ = try AxisLocalModelImportFDMetadata.inspectReadOnlyFD(rwFD) }
        try expect(.fdMismatch,"missing CLOEXEC"){ _ = try AxisLocalModelImportFDMetadata.inspectReadOnlyFD(noCloexecFD) }
        try expect(.fdMismatch,"receiver bad header"){ _ = try AxisLocalModelImportFDMetadata.inspectReadOnlyFD(invalidFD) }
        let offer = try AxisLocalModelImportOffer(lease:first,metadata:metadata)
        let offerRaw = try offer.encode()
        try require(try AxisLocalModelImportOffer.decode(offerRaw,lease:first) == offer,"offer exact round trip")
        try require(!String(decoding:offerRaw,as:UTF8.self).contains(source.path),"wire contains no source path")
        try expect(.fdMismatch,"equal bytes not same inode"){ try offer.verifyReceivedFD(otherFD,lease:first,expectedScope:scope,nowMs:1500) }
        try expect(.invalidWire,"noncanonical inode decimal"){ _ = try AxisLocalModelImportOffer.decode(mutate(offerRaw,6,"01"),lease:first) }
        try expect(.invalidWire,"different lease offer"){ _ = try AxisLocalModelImportOffer.decode(offerRaw,lease:lease(scope,"3","4")) }
        let largeInode = try AxisLocalModelImportFDMetadata(device:metadata.device,inode:UInt64.max,owner:metadata.owner,
            mode:metadata.mode,links:1,sizeBytes:32,mtimeSec:metadata.mtimeSec,mtimeNsec:metadata.mtimeNsec,
            ctimeSec:metadata.ctimeSec,ctimeNsec:metadata.ctimeNsec)
        let largeOffer = try AxisLocalModelImportOffer(lease:first,metadata:largeInode)
        try require(try AxisLocalModelImportOffer.decode(largeOffer.encode(),lease:first).metadata.inode == UInt64.max,
            "decimal inode never coerced to float")

        let receipt = try AxisLocalModelImportReceipt(profileId:hex("f"),descriptorDigest:hex("a"),weightDigest:hex("b"),sizeBytes:32)
        let accepted = try AxisLocalModelImportResponse(lease:first,offer:offer,state:.accepted)
        let committed = try AxisLocalModelImportResponse(lease:first,offer:offer,state:.committed,receipt:receipt)
        try require(try AxisLocalModelImportResponse.decode(committed.encode(),lease:first,offer:offer) == committed,"receipt wire round trip")
        try expect(.invalidWire,"accepted with receipt"){ _ = try AxisLocalModelImportResponse(lease:first,offer:offer,state:.accepted,receipt:receipt) }
        try expect(.invalidWire,"committed without receipt"){ _ = try AxisLocalModelImportResponse(lease:first,offer:offer,state:.committed) }
        try expect(.invalidWire,"unknown status word"){ _ = try AxisLocalModelImportResponse.decode(mutate(accepted.encode(),6,"success"),lease:first,offer:offer) }
        try expect(.invalidWire,"wrong receipt size"){
            let wrong = try AxisLocalModelImportReceipt(profileId:hex("f"),descriptorDigest:hex("a"),weightDigest:hex("b"),sizeBytes:33)
            _ = try AxisLocalModelImportResponse(lease:first,offer:offer,state:.committed,receipt:wrong)
        }
        try initial.observeOffer(offerRaw,receivedFD:fd,expectedScope:scope,nowMs:1500)
        try require(try initial.observeResponse(accepted.encode(),expectedScope:scope,nowMs:1501) == .accepted,"accepted phase")
        try initial.recheckReceivedFD(fd,expectedScope:scope,nowMs:1502)
        try require(try initial.observeResponse(committed.encode(),expectedScope:scope,nowMs:1503) == .committed,"synthetic committed phase")
        try expect(.wrongPhase,"terminal replay denied"){ _ = try initial.observeResponse(committed.encode(),expectedScope:scope,nowMs:1504) }

        func scenario(_ i: String,_ n: String) throws -> (AxisLocalModelImportLease,AxisLocalModelImportWireSession,AxisLocalModelImportOffer) {
            let l = try lease(scope,i,n)
            return (l,try AxisLocalModelImportWireSession.beginSynthetic(lease:l,expectedScope:scope,nowMs:1500,ledger:ledger),
                try AxisLocalModelImportOffer(lease:l,metadata:metadata))
        }
        do {
            let (l,s,o) = try scenario("3","4")
            try expect(.scopeMismatch,"scope change fences"){ try s.observeOffer(o.encode(),receivedFD:fd,expectedScope:other,nowMs:1500) }
            try expect(.wrongPhase,"cannot heal scope"){ try s.observeOffer(o.encode(),receivedFD:fd,expectedScope:scope,nowMs:1500) }
            try expect(.replay,"fenced lease cannot reopen"){ _ = try AxisLocalModelImportWireSession.beginSynthetic(lease:l,expectedScope:scope,nowMs:1500,ledger:ledger) }
        }
        do {
            let (_,s,o) = try scenario("5","6")
            try expect(.expired,"lease expired while offering"){ try s.observeOffer(o.encode(),receivedFD:fd,expectedScope:scope,nowMs:2000) }
            try expect(.wrongPhase,"expired lease remains fenced"){ try s.observeOffer(o.encode(),receivedFD:fd,expectedScope:scope,nowMs:1500) }
        }
        do {
            let (l,s,o) = try scenario("7","8")
            try s.observeOffer(o.encode(),receivedFD:fd,expectedScope:scope,nowMs:1500)
            let a = try AxisLocalModelImportResponse(lease:l,offer:o,state:.accepted)
            let c = try AxisLocalModelImportResponse(lease:l,offer:o,state:.committed,receipt:receipt)
            _ = try s.observeResponse(a.encode(),expectedScope:scope,nowMs:1501)
            try expect(.wrongPhase,"commit without independent postcheck"){ _ = try s.observeResponse(c.encode(),expectedScope:scope,nowMs:1502) }
            try expect(.wrongPhase,"missing postcheck cannot be repaired"){ try s.recheckReceivedFD(fd,expectedScope:scope,nowMs:1503) }
        }
        do {
            let (l,s,o) = try scenario("9","0")
            try s.observeOffer(o.encode(),receivedFD:fd,expectedScope:scope,nowMs:1500)
            _ = try s.observeResponse(AxisLocalModelImportResponse(lease:l,offer:o,state:.accepted).encode(),expectedScope:scope,nowMs:1501)
            try s.recheckReceivedFD(fd,expectedScope:scope,nowMs:1502)
            try s.observeCancel(AxisLocalModelImportCancel(lease:l).encode(),expectedScope:scope,nowMs:1503)
            try require(try s.observeResponse(AxisLocalModelImportResponse(lease:l,offer:o,state:.committed,receipt:receipt).encode(),
                expectedScope:scope,nowMs:1504) == .committed,"accepted copy commit races cancel")
        }
        do {
            let (l,s,_) = try scenario("a","b")
            let cancel = try AxisLocalModelImportCancel(lease:l)
            try require(try AxisLocalModelImportCancel.decode(cancel.encode(),lease:l) == cancel,"cancel round trip")
            try s.observeCancel(cancel.encode(),expectedScope:scope,nowMs:1500)
            try require(try s.observeResponse(AxisLocalModelImportResponse(lease:l,offer:nil,state:.cancelled).encode(),
                expectedScope:scope,nowMs:1501) == .cancelled,"cancel before offer")
            try expect(.wrongPhase,"cancel replay blocked"){ try s.observeCancel(cancel.encode(),expectedScope:scope,nowMs:1502) }
        }
        do {
            let (l,s,o) = try scenario("c","d")
            try s.observeOffer(o.encode(),receivedFD:fd,expectedScope:scope,nowMs:1500)
            try require(try s.observeResponse(AxisLocalModelImportResponse(lease:l,offer:o,state:.unknown).encode(),
                expectedScope:scope,nowMs:1501) == .unknown,"unknown terminal")
            try expect(.wrongPhase,"unknown never permits offer replay"){ try s.observeOffer(o.encode(),receivedFD:fd,expectedScope:scope,nowMs:1502) }
        }
        do {
            let (_,s,o) = try scenario("e","f")
            let wrong = try mutate(o.encode(),6,String(metadata.inode + 1))
            try expect(.fdMismatch,"tampered identity rejected even with recomputed digest"){
                try s.observeOffer(wrong,receivedFD:fd,expectedScope:scope,nowMs:1500)
            }
            try expect(.wrongPhase,"tampered offer fences subsequent attempt"){
                try s.observeOffer(o.encode(),receivedFD:fd,expectedScope:scope,nowMs:1501)
            }
        }
        // Duplicate offer, duplicate acceptance and backwards time each
        // permanently fence an independent synthetic session.
        do {
            let l=try lease(scope,"1","3")
            let s=try AxisLocalModelImportWireSession.beginSynthetic(lease:l,expectedScope:scope,nowMs:1500,ledger:.init())
            let o=try AxisLocalModelImportOffer(lease:l,metadata:metadata)
            try s.observeOffer(o.encode(),receivedFD:fd,expectedScope:scope,nowMs:1501)
            try expect(.wrongPhase,"duplicate offer fences"){ try s.observeOffer(o.encode(),receivedFD:fd,expectedScope:scope,nowMs:1502) }
            try expect(.wrongPhase,"duplicate cannot continue"){ _=try s.observeResponse(AxisLocalModelImportResponse(lease:l,offer:o,state:.accepted).encode(),expectedScope:scope,nowMs:1503) }
        }
        do {
            let l=try lease(scope,"2","3")
            let s=try AxisLocalModelImportWireSession.beginSynthetic(lease:l,expectedScope:scope,nowMs:1500,ledger:.init())
            let o=try AxisLocalModelImportOffer(lease:l,metadata:metadata)
            let a=try AxisLocalModelImportResponse(lease:l,offer:o,state:.accepted)
            try s.observeOffer(o.encode(),receivedFD:fd,expectedScope:scope,nowMs:1501)
            _=try s.observeResponse(a.encode(),expectedScope:scope,nowMs:1502)
            try expect(.wrongPhase,"duplicate acceptance fences"){ _=try s.observeResponse(a.encode(),expectedScope:scope,nowMs:1503) }
            try expect(.wrongPhase,"duplicate cannot postcheck"){ try s.recheckReceivedFD(fd,expectedScope:scope,nowMs:1504) }
        }
        do {
            let l=try lease(scope,"3","5")
            let s=try AxisLocalModelImportWireSession.beginSynthetic(lease:l,expectedScope:scope,nowMs:1500,ledger:.init())
            let o=try AxisLocalModelImportOffer(lease:l,metadata:metadata)
            try s.observeOffer(o.encode(),receivedFD:fd,expectedScope:scope,nowMs:1502)
            try expect(.expired,"clock rollback fences"){ _=try s.observeResponse(AxisLocalModelImportResponse(lease:l,offer:o,state:.accepted).encode(),expectedScope:scope,nowMs:1501) }
            try expect(.wrongPhase,"clock rollback cannot heal"){ _=try s.observeResponse(AxisLocalModelImportResponse(lease:l,offer:o,state:.accepted).encode(),expectedScope:scope,nowMs:1503) }
        }

        // Separate ledger for in-place source mutation between reads.
        do {
            let mutable = try fixture(root,"mutated.gguf")
            let readFD=Darwin.open(mutable.path,O_RDONLY|O_CLOEXEC|O_NOFOLLOW)
            defer { Darwin.close(readFD) }
            let l=try lease(scope,"a","c")
            let s=try AxisLocalModelImportWireSession.beginSynthetic(lease:l,expectedScope:scope,nowMs:1500,ledger:.init())
            let o=try AxisLocalModelImportOffer(lease:l,metadata:.inspectReadOnlyFD(readFD))
            try s.observeOffer(o.encode(),receivedFD:readFD,expectedScope:scope,nowMs:1500)
            _ = try s.observeResponse(AxisLocalModelImportResponse(lease:l,offer:o,state:.accepted).encode(),expectedScope:scope,nowMs:1501)
            let writeFD=Darwin.open(mutable.path,O_WRONLY|O_APPEND|O_NOFOLLOW)
            try require(writeFD >= 0,"mutable fixture write fd")
            var byte:UInt8=1
            let count=Darwin.write(writeFD,&byte,1);Darwin.close(writeFD)
            try require(count == 1,"mutation fixture only")
            try expect(.fdMismatch,"receiver identity changed during transfer"){ try s.recheckReceivedFD(readFD,expectedScope:scope,nowMs:1502) }
            try expect(.wrongPhase,"changed descriptor cannot commit"){
                _ = try s.observeResponse(AxisLocalModelImportResponse(lease:l,offer:o,state:.committed,receipt:receipt).encode(),
                    expectedScope:scope,nowMs:1503)
            }
        }
        try require(try Data(contentsOf:source) == sourceBytes,"source unchanged")
        print("PASS synthetic local model import wire checks=\(checks), peer_authorized=false, actual_imports=0")
    }
}
