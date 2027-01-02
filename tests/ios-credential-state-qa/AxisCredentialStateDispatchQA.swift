// Pure process-owned one-shot dispatcher. Native UIKit calls this only on
// its main actor. No automatic dispatch on scene or readiness transitions.
final class AxisCredentialStateDispatchQA {
    private(set) var attempted=false
    private(set) var result:AxisCredentialStateQA.Result?
    func canDispatch(_ snapshot:AxisCredentialReadinessQA.Snapshot)->Bool{
        !attempted && snapshot.overall == .ready
    }
    @discardableResult
    func run(readiness:()->AxisCredentialReadinessQA.Snapshot,confirmed:Bool,reader:AxisCredentialStateQA.Reader)->Bool{
        guard confirmed,canDispatch(readiness()) else{return false}
        attempted=true // before ANY reader call, including a reentrant callback
        result=AxisCredentialStateQA.inspect(readiness:readiness,confirmed:true,reader:reader)
        return true
    }
}
