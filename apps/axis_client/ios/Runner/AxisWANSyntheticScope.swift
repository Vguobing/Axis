// Independent pure WAN v1 candidate; NOT in Runner target/channel. No socket,
// DNS lookup, Keychain, provisioning or production LAN parser change.
import Foundation
import CoreFoundation
import CryptoKit
import Security

private enum WANFailure: Error { case denied }
private func wanRequire(_ value: Bool) throws { if !value { throw WANFailure.denied } }
private typealias WANJSON = [String: Any]
private func wanFields(_ raw: Any, _ keys: Set<String>) throws -> WANJSON {
    guard let d=raw as? WANJSON, Set(d.keys)==keys else { throw WANFailure.denied }; return d
}
private func wanMatch(_ raw: Any?, _ pattern: String) -> Bool {
    guard let s=raw as? String, s.utf8.allSatisfy({$0<128}), let re=try? NSRegularExpression(pattern:pattern) else{return false}
    let full=NSRange(s.startIndex...,in:s);return re.firstMatch(in:s,range:full)?.range==full
}
private func wanHex(_ raw: Any?) -> Bool { wanMatch(raw,"[0-9a-f]{64}") }
private func wanRoute(_ raw: Any?) -> Bool { wanMatch(raw,"[0-9a-f]{32}") && raw as? String != String(repeating:"0",count:32) }
private func wanDNS(_ raw: Any?) -> Bool {
    guard let s=raw as? String,s.utf8.count<=253,s.contains(".") else{return false}
    let labels=s.split(separator:".",omittingEmptySubsequences:false).map(String.init)
    return labels.allSatisfy{!$0.isEmpty && $0.utf8.count<=63 && !$0.hasPrefix("xn--") && wanMatch($0,"[a-z0-9](?:[a-z0-9-]*[a-z0-9])?")} && wanMatch(labels.last,"[a-z]{2,63}") && !["local","localhost","onion"].contains(labels.last ?? "")
}
private func wanInt(_ raw: Any?) -> Int64? {
    guard let n=raw as? NSNumber,CFGetTypeID(n) != CFBooleanGetTypeID(),["c","s","i","l","q","C","S","I","L","Q"].contains(String(cString:n.objCType)) else{return nil}
    let v=n.int64Value;guard v>0,v<=9007199254740991,NSNumber(value:v)==n else{return nil};return v
}
private func wanEP(_ host:String)->String { "https://\(host):443" }
private func wanTime(_ raw:WANJSON,now:Int64,max:Int64)throws -> (Int64,Int64) {
    guard now>0,now<=9007199254740991,let i=wanInt(raw["issuedAt"]),let e=wanInt(raw["expiresAt"]),i<=now,now<e,e-i<=max else{throw WANFailure.denied};return(i,e)
}
private func wanBytes(_ values:[Any])throws->Data { try JSONSerialization.data(withJSONObject:values,options:[.withoutEscapingSlashes]) }
private func wanSHA(_ data:Data)->String { SHA256.hash(data:data).map{String(format:"%02x",$0)}.joined() }
struct AxisWANProvisioningPolicy {
    let routeDomain:String,controlHost:String,outerTlsFingerprint:String
    init(_ raw:Any)throws {
        let p=try wanFields(raw,["routeDomain","controlHost","outerTlsFingerprint"])
        guard let domain=p["routeDomain"] as? String,let control=p["controlHost"] as? String,let pin=p["outerTlsFingerprint"] as? String,
              wanDNS(domain),wanDNS(control),domain != control,!control.hasSuffix("."+domain),wanHex(pin),domain.utf8.count+33<=253 else{throw WANFailure.denied}
        routeDomain=domain;controlHost=control;outerTlsFingerprint=pin
    }
}
struct AxisWANSyntheticScope {
    let routeId:String,endpoint:String,innerTlsFingerprint:String,runtimeId:String,journalId:String,expectedDNS:String
    init(_ raw:Any,policy:AxisWANProvisioningPolicy)throws {
        let s=try wanFields(raw,["v","routeId","endpoint","innerTlsFingerprint","runtimeId","journalId"])
        guard wanInt(s["v"])==1,let route=s["routeId"] as? String,wanRoute(route),let ep=s["endpoint"] as? String,
              let pin=s["innerTlsFingerprint"] as? String,let runtime=s["runtimeId"] as? String,let journal=s["journalId"] as? String,
              [pin,runtime,journal].allSatisfy({wanHex($0)}),pin != policy.outerTlsFingerprint else{throw WANFailure.denied}
        let host=route+"."+policy.routeDomain
        guard wanDNS(host),ep.utf8.elementsEqual(wanEP(host).utf8) else{throw WANFailure.denied}
        routeId=route;endpoint=ep;innerTlsFingerprint=pin;runtimeId=runtime;journalId=journal;expectedDNS=host
    }
    func deviceTranscript(_ raw:Any,now:Int64)throws->Data {
        let d=try wanFields(raw,["actorId","installationFingerprint","intent","nonce","issuedAt","expiresAt"])
        guard let a=d["actorId"] as? String,wanMatch(a,"remote-[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}"),
              let f=d["installationFingerprint"] as? String,wanHex(f),let intent=d["intent"] as? String,["authenticate","renew"].contains(intent),
              let nonce=d["nonce"] as? String,wanHex(nonce) else{throw WANFailure.denied}
        let (i,e)=try wanTime(d,now:now,max:60000)
        return try wanBytes(["axis/wan-device-proof/v1",1,routeId,endpoint,innerTlsFingerprint,runtimeId,journalId,a,f,intent,nonce,i,e])
    }
    // Test-only cross-language vector. Device must NOT receive relay host key.
    static func relayTranscript(_ raw:Any,policy:AxisWANProvisioningPolicy,now:Int64)throws->Data {
        let d=try wanFields(raw,["routeId","controlEndpoint","registrationId","nonce","issuedAt","expiresAt"])
        guard let route=d["routeId"] as? String,wanRoute(route),let ep=d["controlEndpoint"] as? String,ep.utf8.elementsEqual(wanEP(policy.controlHost).utf8),
              let reg=d["registrationId"] as? String,wanHex(reg),let nonce=d["nonce"] as? String,wanHex(nonce) else{throw WANFailure.denied}
        let (i,e)=try wanTime(d,now:now,max:30000)
        return try wanBytes(["axis/wan-relay-registration/v1",1,route,ep,policy.outerTlsFingerprint,reg,nonce,i,e])
    }
    static func digest(_ bytes:Data)->String {wanSHA(bytes)}
    static func relayMAC(_ bytes:Data,key:Any)throws->String {
        guard let s=key as? String,wanHex(s) else{throw WANFailure.denied}
        let ascii=Array(s.utf8);var raw=[UInt8]();for i in stride(from:0,to:ascii.count,by:2){guard let byte=UInt8(String(decoding:ascii[i..<i+2],as:UTF8.self),radix:16) else{throw WANFailure.denied};raw.append(byte)}
        return HMAC<SHA256>.authenticationCode(for:bytes,using:SymmetricKey(data:raw)).map{String(format:"%02x",$0)}.joined()
    }
}

// Bounded DER structure verification, independent of legacy IP parser. Exact
// one DNS SAN only (no additional GeneralName, including a second equal DNS),
// explicit CA:false, serverAuth only, validity, canonical lengths/OIDs.
// Then local explicit SecTrust and exact SHA256; no global trust changes or
// network fetch. This is not a live TLS peer/handshake or client integration.
enum AxisWANSyntheticCertificate {
    private struct Leaf {
        let tag:UInt8,bytes:ArraySlice<UInt8>
        var reader:Reader {Reader(data:bytes,offset:bytes.startIndex)}
        func isBytes(_ b:[UInt8])->Bool {bytes.elementsEqual(b)}
    }
    private struct Reader {
        let data:ArraySlice<UInt8>;var offset:Int
        var done:Bool{offset==data.endIndex};var peek:UInt8?{done ? nil:data[offset]}
        mutating func byte()throws->UInt8{guard offset<data.endIndex else{throw WANFailure.denied};defer{offset+=1};return data[offset]}
        mutating func read(_ expected:UInt8?=nil)throws->Leaf{
            let tag=try byte();try wanRequire(tag&0x1f != 0x1f && (expected==nil||tag==expected))
            var length=Int(try byte());if length>=128{let n=length&0x7f;try wanRequire((1...3).contains(n));length=Int(try byte());try wanRequire(length>0);for _ in 1..<n{length=(length<<8)|Int(try byte())};try wanRequire(length>=128)}
            try wanRequire(length<=data.endIndex-offset);let result=Leaf(tag:tag,bytes:data[offset..<offset+length]);offset+=length;return result
        }
        func end()throws{try wanRequire(done)}
    }
    private static func date(_ v:Leaf)throws->Date {
        let b=Array(v.bytes),short=v.tag==0x17
        try wanRequire((short&&b.count==13 || v.tag==0x18&&b.count==15) && b.last==90 && b.dropLast().allSatisfy{(48...57).contains($0)})
        let digits=short ? 2:4
        func n(_ i:Int,_ c:Int)->Int{b[i..<i+c].reduce(0){$0*10+Int($1-48)}}
        let y=n(0,digits),year=short ? (y>=50 ? 1900+y:2000+y):y
        try wanRequire(short||year>=2050||year<1950)
        let m=n(digits,2),d=n(digits+2,2),h=n(digits+4,2),min=n(digits+6,2),sec=n(digits+8,2)
        var cal=Calendar(identifier:.gregorian);cal.timeZone=TimeZone(secondsFromGMT:0)!
        guard let result=cal.date(from:DateComponents(year:year,month:m,day:d,hour:h,minute:min,second:sec)) else{throw WANFailure.denied}
        let c=cal.dateComponents([.year,.month,.day,.hour,.minute,.second],from:result)
        try wanRequire(c.year==year&&c.month==m&&c.day==d&&c.hour==h&&c.minute==min&&c.second==sec);return result
    }
    private static func oidOK(_ v:Leaf)->Bool{guard !v.bytes.isEmpty else{return false};var beginning=true;for b in v.bytes{if beginning&&b==128{return false};beginning=b&128==0};return beginning}
    static func allows(_ der:Data,scope:AxisWANSyntheticScope,now:Date=Date())->Bool {
        do{
            try wanRequire(!der.isEmpty&&der.count<=64*1024&&wanDNS(scope.expectedDNS))
            let actual=wanSHA(der),expected=scope.innerTlsFingerprint
            try wanRequire(actual.count==expected.count&&zip(actual.utf8,expected.utf8).reduce(UInt8(0)){$0|($1.0^$1.1)}==0)
            let bytes=Array(der);var root=Reader(data:bytes[...],offset:0),cert=try root.read(0x30).reader;try root.end()
            var tbs=try cert.read(0x30).reader;_ = try cert.read(0x30);_ = try cert.read(0x03);try cert.end()
            var version=try tbs.read(0xa0).reader;try wanRequire(try version.read(0x02).isBytes([2]));try version.end()
            _ = try tbs.read(0x02);_ = try tbs.read(0x30);_ = try tbs.read(0x30)
            var validity=try tbs.read(0x30).reader;let start=try date(validity.read()),end=try date(validity.read());try validity.end();try wanRequire(start<=now&&now<end&&start<end)
            _ = try tbs.read(0x30);_ = try tbs.read(0x30)
            // Unique IDs not needed in this leaf profile; fail closed.
            var wrapped=try tbs.read(0xa3).reader;try tbs.end();var exts=try wrapped.read(0x30).reader;try wrapped.end()
            var seen=Set<Data>(),san=false,eku=false,basic=false
            while !exts.done {
                var ext=try exts.read(0x30).reader;let oid=try ext.read(0x06);try wanRequire(oidOK(oid)&&seen.insert(Data(oid.bytes)).inserted)
                if ext.peek==0x01{try wanRequire(try ext.read(0x01).isBytes([0xff]))}
                var value=try ext.read(0x04).reader;try ext.end()
                if oid.isBytes([0x55,0x1d,0x11]) {
                    var names=try value.read(0x30).reader;try value.end();let name=try names.read(0x82);try names.end()
                    try wanRequire(name.bytes.elementsEqual(scope.expectedDNS.utf8));san=true
                }else if oid.isBytes([0x55,0x1d,0x25]){
                    var usages=try value.read(0x30).reader;try value.end();let usage=try usages.read(0x06);try usages.end();try wanRequire(usage.isBytes([0x2b,0x06,0x01,0x05,0x05,0x07,0x03,0x01]));eku=true
                }else if oid.isBytes([0x55,0x1d,0x13]){
                    // BasicConstraints CA FALSE defaults omitted: empty sequence.
                    let b=try value.read(0x30).reader;try value.end();try b.end();basic=true
                }
            }
            try wanRequire(san&&eku&&basic)
            guard let leaf=SecCertificateCreateWithData(nil,der as CFData) else{return false}
            var trust:SecTrust?;guard SecTrustCreateWithCertificates(leaf,SecPolicyCreateSSL(true,scope.expectedDNS as CFString),&trust)==errSecSuccess,let trust else{return false}
            guard SecTrustSetNetworkFetchAllowed(trust,false)==errSecSuccess,SecTrustSetVerifyDate(trust,now as CFDate)==errSecSuccess,
                  SecTrustSetAnchorCertificates(trust,[leaf] as CFArray)==errSecSuccess,SecTrustSetAnchorCertificatesOnly(trust,true)==errSecSuccess else{return false}
            _ = SecTrustSetExceptions(trust,nil)
            return SecTrustEvaluateWithError(trust,nil)
        }catch{return false}
    }
}
