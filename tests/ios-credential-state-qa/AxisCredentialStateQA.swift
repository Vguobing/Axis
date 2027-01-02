// Independent synthetic-domain state classification only. No authorization,
// recovery or historical-phase inference. The reader contract observes fixed
// current metadata and may return UNKNOWN. It cannot return secret bytes.
import Foundation
import CryptoKit
enum AxisCredentialStateQA{
    enum Status:Equatable{case absent,present,unknown}
    static let runtime=String(repeating:"d",count:64),journal=String(repeating:"e",count:64)
    static let actor="remote-2a67161b-4b1d-4a27-8fee-15ddfe389feb"
    enum Slot:Int,CaseIterable{
        case installationKey = -1,bearer0=0,bearer1,bearer2,bearer3,bearer4,bearer5,bearer6,bearer7
        static let all=Self.allCases
        var account:String{
            let line=self == .installationKey ?
                "axis/installation-key-slot/v2\n\(runtime)\n\(journal)" :
                "axis/v2-bearer-slot\n\(runtime)\n\(journal)\n\(actor)\n\(rawValue)"
            return SHA256.hash(data:Data(line.utf8)).map{String(format:"%02x",$0)}.joined()
        }
        var service:String{
            self == .installationKey ? "org.axis.remote-installation-enclave.v2":"org.axis.remote-bearer-generations.v2"
        }
        var marker:Data{
            Data((self == .installationKey ? "axis/enclave-opaque/v2\n":"axis/local-bearer-generation/v2").utf8)
        }
    }
    struct Reader{
        // Always exactly selected.v1, selected.pending, enrollment.pending.
        let markers:()->[Status]
        let slot:(Slot)->Status
    }
    struct Result:Equatable{
        let markers:[Status]
        let installationKey:Status
        let bearerSlots:[Status]
    }
    static func inspect(readiness:()->AxisCredentialReadinessQA.Snapshot,confirmed:Bool,reader:Reader)->Result?{
        guard confirmed else{return nil}
        let initial=readiness()
        guard initial.overall == .ready else{return nil}
        func gate()->Bool{
            let s=readiness()
            return s.overall == .ready && s.bundleID==initial.bundleID && s.accessGroup==initial.accessGroup
        }
        func pass()->Result?{
            guard gate() else{return nil}
            let m=reader.markers()
            guard gate(),m.count==3 else{return nil}
            var values=[Status]()
            for slot in Slot.all{
                guard gate() else{return nil}
                values.append(reader.slot(slot))
                guard gate() else{return nil}
            }
            return Result(markers:m,installationKey:values[0],bearerSlots:Array(values.dropFirst()))
        }
        guard let a=pass(),let b=pass(),gate() else{return nil}
        // Coarse stable observations do not claim an atomic cross-resource
        // snapshot or a previous execution stage. Any observed disagreement
        // withholds all status for that resource rather than picking latest.
        return Result(markers:a.markers==b.markers ? a.markers:Array(repeating:.unknown,count:3),
                      installationKey:a.installationKey==b.installationKey ? a.installationKey:.unknown,
                      bearerSlots:a.bearerSlots==b.bearerSlots ? a.bearerSlots:Array(repeating:.unknown,count:8))
    }
}
