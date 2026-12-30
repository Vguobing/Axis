// Isolated fixture envelope only. Not a production IPC service, entitlement,
// listener, app registration or native input. Canonical arrays contain ASCII
// metadata only; raw provider key or OS key reference is never serialized.
import Foundation
import CryptoKit
import CoreFoundation

private enum AxisBindingIPCFailure:Error{case denied}
private let requestProtocol="axis/provider-native-fixture/request/v1"
private let responseProtocol="axis/provider-native-fixture/response/v1"
private let uuid="[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}"
private func match(_ pattern:String,_ s:String)->Bool{
    let range=NSRange(s.startIndex...,in:s)
    guard let r=try? NSRegularExpression(pattern:pattern) else{return false}
    return r.firstMatch(in:s,range:range)?.range==range
}
private func hex(_ bytes:some Sequence<UInt8>)->String{bytes.map{String(format:"%02x",$0)}.joined()}
private func unhex(_ s:String)throws->Data{
    guard match("[a-f0-9]{64}",s) else{throw AxisBindingIPCFailure.denied}
    let bytes=Array(s.utf8)
    func nibble(_ b:UInt8)->UInt8{b<=57 ? b-48:b-87}
    return Data(stride(from:0,to:64,by:2).map{nibble(bytes[$0])*16+nibble(bytes[$0+1])})
}
private func canonical(_ value:[Any])throws->Data{
    try JSONSerialization.data(withJSONObject:value,options:[.withoutEscapingSlashes])
}
private func string(_ a:[Any],_ i:Int)throws->String{
    guard let s=a[i] as? String,s.utf8.allSatisfy({(32...126).contains($0)}) else{throw AxisBindingIPCFailure.denied}
    return s
}
private func integer(_ a:[Any],_ i:Int)throws->Int64{
    guard let n=a[i] as? NSNumber,CFGetTypeID(n) != CFBooleanGetTypeID(),
          let int=Int64(n.stringValue),String(int)==n.stringValue,(1...9_007_199_254_740_991).contains(int)
    else{throw AxisBindingIPCFailure.denied}
    return int
}
struct AxisDeepSeekBindingIPCRequest{
    static let maxBytes=8192
    let attempt:AxisDeepSeekProvisioningAttempt
    let instanceId:String,port:Int64,intentId:String,nonce:String,issuedAt:Int64,deadline:Int64
    private let digest:String,key:SymmetricKey
    static func parse(_ wire:Data,now:Int64)throws->Self{
        guard !wire.isEmpty,wire.count<=maxBytes,wire.allSatisfy({$0==10||(32...126).contains($0)}),
              let text=String(data:wire,encoding:.utf8) else{throw AxisBindingIPCFailure.denied}
        let lines=text.components(separatedBy:"\n")
        guard lines.count==3,lines[2].isEmpty else{throw AxisBindingIPCFailure.denied}
        let key=SymmetricKey(data:try unhex(lines[0])),raw=Data(lines[1].utf8)
        guard let envelope=try JSONSerialization.jsonObject(with:raw) as? [Any],envelope.count==2,
              let p=envelope[0] as? [Any],p.count==17,let signature=envelope[1] as? String,
              try canonical(envelope)==raw else{throw AxisBindingIPCFailure.denied}
        let body=try canonical(p),sig=try unhex(signature)
        guard HMAC<SHA256>.isValidAuthenticationCode(sig,authenticating:body,using:key) else{throw AxisBindingIPCFailure.denied}
        let runtime=try string(p,1),instance=try string(p,2),port=try integer(p,3),journal=try string(p,4),
            owner=try string(p,5),provider=try string(p,6),account=try string(p,7),attemptId=try string(p,8),
            epoch=try integer(p,9),attemptExpiry=try integer(p,10),authExpiry=try integer(p,11),
            intent=try string(p,12),nonce=try string(p,13),issued=try integer(p,14),deadline=try integer(p,15)
        let maxTime:Int64=8_640_000_000_000_000-35_000
        guard try string(p,0)==requestProtocol,try string(p,16)=="complete-binding",
              match("[a-f0-9]{64}",runtime),match("[a-f0-9]{64}",instance),match("[a-f0-9]{64}",journal),
              (1024...65535).contains(port),owner=="host-admin",provider=="deepseek",match("account-"+uuid,account),
              match(uuid,attemptId),match(uuid,intent),match("[a-f0-9]{64}",nonce),
              (1...maxTime).contains(now),(1...maxTime).contains(issued),(1...maxTime).contains(deadline),
              (1...maxTime).contains(attemptExpiry),(1...maxTime).contains(authExpiry),
              issued<=now+5000,now<deadline,deadline>issued,deadline-issued<=15000,
              attemptExpiry>now,attemptExpiry-now<=300000,deadline<=attemptExpiry,deadline<=authExpiry
        else{throw AxisBindingIPCFailure.denied}
        let attempt=try AxisDeepSeekProvisioningAttempt(attemptId:attemptId,accountRef:account,ownerId:owner,
            runtimeId:runtime,journalId:journal,credentialEpoch:epoch,attemptExpiresAt:attemptExpiry,authorizationExpiresAt:authExpiry)
        return Self(attempt:attempt,instanceId:instance,port:port,intentId:intent,nonce:nonce,issuedAt:issued,
            deadline:deadline,digest:hex(SHA256.hash(data:body)),key:key)
    }
    func valid(now:Int64)->Bool{now>=issuedAt-5000&&now<deadline&&now<attempt.attemptExpiresAt&&now<attempt.authorizationExpiresAt}
    func reply(_ result:AxisDeepSeekNativeCredentialMetadata,now:Int64)throws->Data{
        guard valid(now:now),result.attempt==attempt else{throw AxisBindingIPCFailure.denied}
        let value=[responseProtocol,digest,nonce,"verified",result.credentialRef]
        let tag=hex(HMAC<SHA256>.authenticationCode(for:try canonical(value),using:key))
        return try canonical([value,tag])+Data([10])
    }
}
