// XPC service-owned adapter. Only the independently built signed-fixture
// service links this file. Its C caller admits OS-authenticated XPC events;
// this layer never infers provenance from a caller's file, PID, or data.
#if AXIS_LOCAL_CHAT_XPC_SIGNED_FIXTURE
import Foundation
import CryptoKit

private let fixturePrompt=Data("Axis isolated XPC fixture".utf8)
private let fixtureOutput=Data("Synthetic XPC ledger receipt".utf8)
private func hex(_ data:Data)->String{SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined()}
private final class FixtureLease {
    let ledger:AxisLocalChatReceiverLedger,binding:AxisNativeChatBinding,ticket:AxisNativeChatClaimTicket
    var finished=false
    init(manifest:String)throws{
        ledger=try AxisLocalChatReceiverLedger.createSignedXPCFixture(manifest:manifest)
        binding=try ledger.prepare(fixturePrompt)
        // Fixed, wholly synthetic input. Connecting to this separately
        // authorized fixture is never approval of a real user's prompt.
        _=try ledger.decide(binding,.approve,prompt:fixturePrompt)
        ticket=try ledger.claim(binding)
    }
    func cancel(){if !finished{_=try? ledger.cancel(binding);finished=true}}
}
private func string(_ p:UnsafePointer<CChar>?)->String?{
    guard let p,strnlen(p,65)==64 else{return nil};return String(validatingUTF8:p)
}
private func copy(_ s:String,_ p:UnsafeMutablePointer<CChar>){
    for (i,b) in s.utf8.enumerated(){p[i]=CChar(bitPattern:b)};p[s.utf8.count]=0
}
@_cdecl("axis_fixture_ledger_begin")
func axisFixtureLedgerBegin(_ manifest:UnsafePointer<CChar>?,_ nonce:UnsafeMutablePointer<CChar>?,
   _ binding:UnsafeMutablePointer<CChar>?,_ input:UnsafeMutablePointer<CChar>?) -> UnsafeMutableRawPointer? {
    guard let manifest=string(manifest),let nonce,let binding,let input,
          let lease=try? FixtureLease(manifest:manifest) else{return nil}
    copy(lease.ticket.nonce,nonce);copy(lease.binding.digest,binding);copy(lease.binding.inputDigest,input)
    return Unmanaged.passRetained(lease).toOpaque()
}
@_cdecl("axis_fixture_ledger_burn")
func axisFixtureLedgerBurn(_ raw:UnsafeMutableRawPointer?,_ output:UnsafeMutablePointer<UInt8>?,_ capacity:Int)->Int {
    guard let raw,let output,capacity>=fixturePrompt.count else{return 0}
    let lease=Unmanaged<FixtureLease>.fromOpaque(raw).takeUnretainedValue()
    guard !lease.finished,let dispatch=try? lease.ledger.burnRun(lease.ticket),dispatch.prompt==fixturePrompt else{return 0}
    dispatch.prompt.copyBytes(to:output,count:dispatch.prompt.count);return dispatch.prompt.count
}
@_cdecl("axis_fixture_ledger_settle")
func axisFixtureLedgerSettle(_ raw:UnsafeMutableRawPointer?,_ bytes:UnsafePointer<UInt8>?,_ count:Int,
    _ digest:UnsafePointer<CChar>?,_ generated:Int,_ units:Int,_ end:Int32)->Int32 {
    guard let raw,let bytes,count==fixtureOutput.count,let digest=string(digest),generated==1,
          units==fixtureOutput.count,end==1 else{return 0}
    let lease=Unmanaged<FixtureLease>.fromOpaque(raw).takeUnretainedValue(),output=Data(bytes:bytes,count:count)
    guard !lease.finished,output==fixtureOutput,digest==hex(output) else{return 0}
    let result=AxisNativeChatSyntheticResult(bindingDigest:lease.binding.digest,nonce:lease.ticket.nonce,end:.eog,
       generated:generated,output:output,outputUTF16:units,outputDigest:digest)
    guard let done=try? lease.ledger.settleSynthetic(lease.ticket,result),done.state == .completed,
      let read=try? lease.ledger.snapshot(lease.binding),done==read,read.source=="synthetic_native_chat_receiver",
      read.assistant?.text==String(data:fixtureOutput,encoding:.utf8),read.outputDigest==digest,
      read.terminalEvent != nil else{return 0}
    lease.finished=true;return 1
}
@_cdecl("axis_fixture_ledger_close")
func axisFixtureLedgerClose(_ raw:UnsafeMutableRawPointer?){
    guard let raw else{return};let lease=Unmanaged<FixtureLease>.fromOpaque(raw).takeRetainedValue();lease.cancel()
}
#endif
