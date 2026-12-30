// Read-only self signing preflight. No credential/profile content/Keychain,
// native ledger, signing changes, user Apple account, or provider operation.
// A valid signature/entitlement snapshot is NOT proof of profile group access.
import Foundation
import CoreFoundation
import Security

enum AxisLocalProviderPreflightReason:String,Equatable,Sendable{
    case featureDisabled,wrongBundle,signatureUnavailable,unsigned,debugOrWeakRuntime,entitlementMismatch,profileMissing,profileUnverified
}
struct AxisLocalProviderSigningSnapshot{
    let bundleId:String?,identifier:String?,teamId:String?,configuredTeamId:String?
    let signedEnabled:Bool,validSignature:Bool,appleIdentity:Bool,adhoc:Bool,hardened:Bool
    let signed:[String:Any],task:[String:Any]
    let hasEmbeddedProfile:Bool
}
enum AxisNativeLocalProviderPreflight{
    static let expectedBundle="com.axis.local.axisClient"
    static let featureKey="AxisNativeLocalProviderEnabled"
    static let teamKey="AxisNativeLocalProviderTeamID"
    private static let appId="com.apple.application-identifier",groups="keychain-access-groups"
    private static let teamEntitlement="com.apple.developer.team-identifier"
    private static let sandbox="com.apple.security.app-sandbox",client="com.apple.security.network.client"
    private static let forbidden=["get-task-allow","com.apple.security.get-task-allow",
        "com.apple.security.cs.allow-jit","com.apple.security.cs.allow-unsigned-executable-memory",
        "com.apple.security.cs.disable-library-validation","com.apple.security.cs.allow-dyld-environment-variables",
        "com.apple.security.cs.debugger","com.apple.security.network.server"]
    private static let keys=[appId,groups,teamEntitlement,sandbox,client]+forbidden
    private static func bool(_ x:Any?)->Bool?{
        guard let n=x as? NSNumber,CFGetTypeID(n)==CFBooleanGetTypeID() else{return nil};return n.boolValue
    }
    private static func team(_ x:String)->Bool{
        let r=NSRange(x.startIndex...,in:x)
        return (try? NSRegularExpression(pattern:"[A-Z0-9]{10}"))?.firstMatch(in:x,range:r)?.range==r
    }
    private static func absentOrFalse(_ x:Any?)->Bool{x==nil || bool(x)==false}
    /// Pure fixture metadata test seam. It can never produce enabled or an
    /// AxisLocalProviderOwner—even entirely valid metadata still awaits the
    /// separate actual authorized profile/OS private group preflight.
    static func assess(_ s:AxisLocalProviderSigningSnapshot)->AxisLocalProviderPreflightReason{
        guard s.bundleId==expectedBundle,s.identifier==expectedBundle else{return .wrongBundle}
        guard s.validSignature else{return .signatureUnavailable}
        guard !s.adhoc,s.appleIdentity,let t=s.teamId,team(t) else{return .unsigned}
        guard s.signedEnabled else{return .featureDisabled}
        guard s.configuredTeamId==t else{return .signatureUnavailable}
        guard s.hardened,forbidden.allSatisfy({absentOrFalse(s.signed[$0])&&absentOrFalse(s.task[$0])}) else{return .debugOrWeakRuntime}
        let group=t+"."+expectedBundle
        guard s.signed[appId] as? String==group,s.task[appId] as? String==group,
              s.signed[groups] as? [String]==[group],s.task[groups] as? [String]==[group],
              bool(s.signed[sandbox])==true,bool(s.task[sandbox])==true,
              bool(s.signed[client])==true,bool(s.task[client])==true,
              (s.signed[teamEntitlement]==nil&&s.task[teamEntitlement]==nil) ||
                (s.signed[teamEntitlement] as? String==t&&s.task[teamEntitlement] as? String==t)
        else{return .entitlementMismatch}
        return s.hasEmbeddedProfile ? .profileUnverified:.profileMissing
    }
    /// Actual running task only. No arbitrary bundle/path/Team from caller,
    /// no profile CMS/DER parsing, no keychain lookup or entitlement probing
    /// via SecItem. Supported Security APIs supply metadata; encrypted group
    /// authorization still requires separate audited signed-candidate gate.
    static func runningTaskReason()->AxisLocalProviderPreflightReason{
        let bundle=Bundle.main
        guard bundle.bundleIdentifier==expectedBundle else{return .wrongBundle}
        var code:SecCode?,staticCode:SecStaticCode?,info:CFDictionary?
        guard SecCodeCopySelf([], &code)==errSecSuccess,let code,
              SecCodeCheckValidity(code,[],nil)==errSecSuccess,
              SecCodeCopyStaticCode(code,[],&staticCode)==errSecSuccess,let staticCode,
              SecCodeCopySigningInformation(staticCode,SecCSFlags(rawValue:kSecCSSigningInformation),&info)==errSecSuccess,
              let signed=info as? [String:Any],let identifier=signed[kSecCodeInfoIdentifier as String] as? String,
              let flags=signed[kSecCodeInfoFlags as String] as? NSNumber,
              CFGetTypeID(flags)==CFNumberGetTypeID(),!CFNumberIsFloatType(flags)
        else{return .signatureUnavailable}
        let flag=SecCodeSignatureFlags(rawValue:flags.uint32Value)
        if flag.contains(.adhoc){return .unsigned}
        guard let t=signed[kSecCodeInfoTeamIdentifier as String] as? String,team(t),identifier==expectedBundle else{return .unsigned}
        // Fixed identifier and exact leaf Team ID under Apple's anchor; do
        // not trust merely the unverified metadata returned by SecCode.
        var requirement:SecRequirement?
        let text="anchor apple generic and identifier \""+expectedBundle+"\" and certificate leaf[subject.OU] = \""+t+"\""
        guard SecRequirementCreateWithString(text as CFString,[],&requirement)==errSecSuccess,let requirement,
              SecCodeCheckValidity(code,[],requirement)==errSecSuccess,
              SecStaticCodeCheckValidity(staticCode,SecCSFlags(rawValue:kSecCSStrictValidate|kSecCSCheckNestedCode|kSecCSCheckAllArchitectures),requirement)==errSecSuccess
        else{return .signatureUnavailable}
        guard let plist=signed[kSecCodeInfoPList as String] as? [String:Any],
              plist["CFBundleIdentifier"] as? String==expectedBundle,
              bool(plist[featureKey])==true,bool(bundle.object(forInfoDictionaryKey:featureKey))==true
        else{return .featureDisabled}
        guard let ent=signed[kSecCodeInfoEntitlementsDict as String] as? [String:Any],let task=SecTaskCreateFromSelf(nil) else{return .entitlementMismatch}
        var effective=[String:Any]()
        for key in keys{
            var error:Unmanaged<CFError>?
            if let v=SecTaskCopyValueForEntitlement(task,key as CFString,&error){effective[key]=v}
            if let error{_ = error.takeRetainedValue();return .entitlementMismatch}
        }
        return assess(AxisLocalProviderSigningSnapshot(bundleId:bundle.bundleIdentifier,identifier:identifier,teamId:t,
            configuredTeamId:plist[teamKey] as? String,signedEnabled:true,validSignature:true,appleIdentity:true,adhoc:false,
            hardened:flag.contains(.runtime),signed:ent,task:effective,
            hasEmbeddedProfile:FileManager.default.fileExists(atPath:bundle.bundleURL.appendingPathComponent("Contents/embedded.provisionprofile").path)))
    }
}
