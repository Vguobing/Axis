private enum Failure:Error{case failed}
private func check(_ value:Bool,_ label:String)throws{guard value else{print("FAIL: \(label)");throw Failure.failed}}
@main private struct Tests{
    static func main()throws{
        func readiness(_ ready:Bool)->AxisCredentialReadinessQA.Snapshot{
            .init(sceneForeground:true,appActive:true,protectedData:ready,hardwareAvailable:true,bundleID:AxisCredentialReadinessQA.bundleID,accessGroup:"FAKETEAM01."+AxisCredentialReadinessQA.bundleID)
        }
        let dispatch=AxisCredentialStateDispatchQA()
        var current=readiness(false),calls=0
        let reader=AxisCredentialStateQA.Reader(markers:{calls+=1;return [.absent,.present,.unknown]},slot:{_ in calls+=1;return .absent})
        try check(!dispatch.canDispatch(current),"blocked button")
        try check(!dispatch.run(readiness:{current},confirmed:true,reader:reader) && calls==0,"blocked attempt no I/O")
        current=readiness(true)
        try check(dispatch.canDispatch(current) && calls==0,"readiness changes never automatically read")
        try check(!dispatch.run(readiness:{current},confirmed:false,reader:reader) && calls==0,"explicit tap required")
        let reentrant=AxisCredentialStateQA.Reader(markers:{
            calls+=1
            if dispatch.canDispatch(current){calls+=1000}
            return [.absent,.present,.unknown]
        },slot:{_ in calls+=1;return .absent})
        try check(dispatch.run(readiness:{current},confirmed:true,reader:reentrant),"explicit one-shot dispatch")
        try check(dispatch.attempted && !dispatch.canDispatch(current) && calls==20,"lock precedes any read")
        try check(dispatch.result?.markers == [.absent,.present,.unknown],"retain current-state result")
        current=readiness(false);current=readiness(true)
        try check(!dispatch.run(readiness:{current},confirmed:true,reader:reader) && calls==20,"reconnect never repeats or erases result")
        let lost=AxisCredentialStateDispatchQA()
        let changing=AxisCredentialStateQA.Reader(markers:{current=readiness(false);return [.absent,.absent,.absent]},slot:{_ in calls+=1;return .absent})
        try check(lost.run(readiness:{current},confirmed:true,reader:changing) && lost.attempted && lost.result==nil,"lost readiness consumes attempt with unknown")
        current=readiness(true)
        try check(!lost.canDispatch(current) && !lost.run(readiness:{current},confirmed:true,reader:reader),"unknown not retryable")
        print("PASS: one-shot explicit dispatch, blocked/declined zero I/O, lock before read, reconnect/unknown no repeat")
    }
}
