// Pure synthetic readiness classification: no UIKit, hardware, filesystem or Security calls.
import Foundation
private enum TestFailure:Error{case failed}
private func check(_ ok:Bool,_ label:String)throws{guard ok else{print("FAIL: \(label)");throw TestFailure.failed}}
@main private struct Tests{
    static func main()throws{
        let group="FAKETEAM01."+AxisCredentialReadinessQA.bundleID
        func state(scene:Bool?=true,app:Bool?=true,data:Bool?=true,hardware:Bool?=true,bundle:String?=AxisCredentialReadinessQA.bundleID,group:String?=group)->AxisCredentialReadinessQA.Snapshot{
            .init(sceneForeground:scene,appActive:app,protectedData:data,hardwareAvailable:hardware,bundleID:bundle,accessGroup:group)
        }
        try check(state().overall == .ready,"all five ready")
        try check(state(scene:false).overall == .blocked,"scene inactive")
        try check(state(app:false).overall == .blocked,"app inactive")
        try check(state(data:false).overall == .blocked,"protected data unavailable")
        try check(state(hardware:false).overall == .blocked,"hardware unavailable")
        try check(state(bundle:"com.axis.local.axisClient").overall == .blocked,"foreign bundle")
        for bad in ["", "$(AXIS_QA_ACCESS_GROUP)","FAKETEAM01.com.axis.local.axisClient","FAKETEAM01.extra."+AxisCredentialReadinessQA.bundleID,group+".other","fakeTEAM01."+AxisCredentialReadinessQA.bundleID]{
            try check(state(group:bad).group == .blocked,"malformed/foreign group")
        }
        try check(state(group:nil).group == .unknown,"missing group is unknown")
        try check(state(bundle:nil).group == .unknown,"missing bundle is unknown")
        try check(state(scene:nil).overall == .unknown,"unobserved scene")
        try check(state(app:nil).overall == .unknown,"unobserved application")
        try check(state(data:nil).overall == .unknown,"unobserved protection")
        try check(state(hardware:nil).overall == .unknown,"unobserved hardware")
        try check(state(scene:false,data:nil).overall == .blocked,"positive block dominates unknown")
        let redacted=state(group:"DO_NOT_SHOW_FAKE_SECRET")
        try check(redacted.rows.count==5 && redacted.rows.allSatisfy{!$0.0.contains("DO_NOT_SHOW") && !$0.1.rawValue.contains("DO_NOT_SHOW")},"fixed categorical rows only")
        print("PASS: synthetic readiness classifications, unknown/blocked precedence, exact identity, fixed redacted rows")
    }
}
