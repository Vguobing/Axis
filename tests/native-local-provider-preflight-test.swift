// Pure metadata negative tests and actual self-only SecCode preflight.
// No actual signing identity/account/profile contents or Keychain access.
import Foundation
private enum Failure:Error{case failed}
private func check(_ x:Bool)throws{if !x{throw Failure.failed}}
private let team="FAKETEAM01",bundle=AxisNativeLocalProviderPreflight.expectedBundle,group=team+"."+bundle
private func facts(bundleId:String?=bundle,identifier:String?=bundle,teamId:String?=team,configuredTeam:String?=team,enabled:Bool=true,
                   valid:Bool=true,apple:Bool=true,adhoc:Bool=false,hardened:Bool=true,
                   signed:[String:Any]?=nil,task:[String:Any]?=nil,profile:Bool=true)->AxisLocalProviderSigningSnapshot{
    let ent:[String:Any]=["com.apple.application-identifier":group,"keychain-access-groups":[group],
        "com.apple.developer.team-identifier":team,"com.apple.security.app-sandbox":true,"com.apple.security.network.client":true]
    return AxisLocalProviderSigningSnapshot(bundleId:bundleId,identifier:identifier,teamId:teamId,configuredTeamId:configuredTeam,
        signedEnabled:enabled,validSignature:valid,appleIdentity:apple,adhoc:adhoc,hardened:hardened,signed:signed ?? ent,task:task ?? ent,hasEmbeddedProfile:profile)
}
@main private struct Test{
    static func main()throws{
        if CommandLine.arguments==[CommandLine.arguments[0],"--self"]{
            let result=AxisNativeLocalProviderPreflight.runningTaskReason()
            // Actual CLI in a fixture app does not have a valid signer/profile.
            try check(result == .unsigned || result == .signatureUnavailable || result == .wrongBundle)
            print("PASS: actual self process metadata denies ad-hoc/no identity; no profile/Keychain I/O");return
        }
        let assess=AxisNativeLocalProviderPreflight.assess
        try check(assess(facts()) == .profileUnverified) // even perfect fake metadata cannot enable
        try check(assess(facts(profile:false)) == .profileMissing)
        try check(assess(facts(enabled:false)) == .featureDisabled)
        try check(assess(facts(bundleId:"org.other")) == .wrongBundle)
        try check(assess(facts(identifier:"org.other")) == .wrongBundle)
        try check(assess(facts(valid:false)) == .signatureUnavailable)
        try check(assess(facts(apple:false)) == .unsigned)
        try check(assess(facts(adhoc:true)) == .unsigned)
        try check(assess(facts(teamId:nil)) == .unsigned)
        try check(assess(facts(configuredTeam:"FAKETEAM02")) == .signatureUnavailable)
        try check(assess(facts(hardened:false)) == .debugOrWeakRuntime)
        let good=facts().signed
        for key in ["get-task-allow","com.apple.security.get-task-allow","com.apple.security.cs.allow-jit","com.apple.security.cs.allow-unsigned-executable-memory",
                    "com.apple.security.cs.disable-library-validation","com.apple.security.cs.allow-dyld-environment-variables","com.apple.security.cs.debugger","com.apple.security.network.server"]{
            var bad=good;bad[key]=true
            try check(assess(facts(signed:bad)) == .debugOrWeakRuntime)
            try check(assess(facts(task:bad)) == .debugOrWeakRuntime)
            bad[key]=1;try check(assess(facts(task:bad)) == .debugOrWeakRuntime)
        }
        for (key,value) in [("com.apple.application-identifier","other"),("keychain-access-groups",["FAKETEAM01.*"]),
                            ("keychain-access-groups",[group,"FAKETEAM01.other"]),("com.apple.security.app-sandbox",false),
                            ("com.apple.security.network.client",1),("com.apple.developer.team-identifier","FAKETEAM02")] as [(String,Any)]{
            var bad=good;bad[key]=value
            try check(assess(facts(signed:bad)) == .entitlementMismatch)
            try check(assess(facts(task:bad)) == .entitlementMismatch)
        }
        var missing=good;missing.removeValue(forKey:"keychain-access-groups")
        try check(assess(facts(task:missing)) == .entitlementMismatch)
        print("PASS: pure signed metadata exact team/bundle/app group, debug/runtime/task mismatches denied, profile unresolved even valid fake")
    }
}
