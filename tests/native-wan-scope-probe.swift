import Foundation
@main struct Probe {
    static func main() {
        do {
            let bytes=FileHandle.standardInput.readDataToEndOfFile()
            guard let raw=try JSONSerialization.jsonObject(with:bytes) as? [String:Any],let cases=raw["cases"] as? [[String:Any]] else{exit(2)}
            let results:[Any]=cases.map{c in
                do{
                    guard let policyRaw=c["policy"],let scopeRaw=c["scope"],let op=c["operation"] as? String,let now=c["now"] as? Int64 else{return "denied"}
                    let policy=try AxisWANProvisioningPolicy(policyRaw)
                    switch op {
                    case "scope":return try AxisWANSyntheticScope(scopeRaw,policy:policy).expectedDNS
                    case "device":
                        guard let d=c["raw"] else{return "denied"};let s=try AxisWANSyntheticScope(scopeRaw,policy:policy),b=try s.deviceTranscript(d,now:now)
                        return [b.base64EncodedString(),AxisWANSyntheticScope.digest(b)]
                    case "outer":
                        guard let d=c["raw"],let k=c["key"] else{return "denied"};let b=try AxisWANSyntheticScope.relayTranscript(d,policy:policy,now:now)
                        return [b.base64EncodedString(),try AxisWANSyntheticScope.relayMAC(b,key:k)]
                    case "certificate":
                        guard let raw=c["der"] as? String,let der=Data(base64Encoded:raw) else{return false}
                        let s=try AxisWANSyntheticScope(scopeRaw,policy:policy)
                        return AxisWANSyntheticCertificate.allows(der,scope:s,now:Date(timeIntervalSince1970:Double(now)/1000))
                    default:return "denied"
                    }
                }catch{return "denied"}
            }
            let output=try JSONSerialization.data(withJSONObject:results);FileHandle.standardOutput.write(output)
        }catch{exit(2)}
    }
}
