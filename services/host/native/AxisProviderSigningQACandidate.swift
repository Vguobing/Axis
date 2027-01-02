// This file is inert unless deliberately compiled as a separate QA app.
// No Runner/PBX target includes it. Do not enable for production bundle.
#if AXIS_PROVIDER_SIGNING_QA_CANDIDATE
import AppKit
import Foundation
import CoreFoundation
import Darwin
import Security
import LocalAuthentication
import OSLog

private enum AxisSigningQACandidatePreflight{
    private static let feature="AxisProviderSigningQAEnabled",teamKey="AxisProviderSigningQATeamID"
    // Exact identity compiled only in the disposable, prepared source copy.
    // A macro build of the repository template remains inert.
    private static let bundle="com.axis.qa.providerSigning.unconfigured"
    private static let preparedTeam="UNCONFIGURED"
    private static let preparedRevision="UNCONFIGURED_REVISION"
    private static let revisionKey="AxisSourceRevision"
    private static func flag(_ x:Any?)->Bool?{
        guard let n=x as? NSNumber,CFGetTypeID(n)==CFBooleanGetTypeID() else{return nil};return n.boolValue
    }
    static func selfScope()->AxisProviderSigningQAScope?{
        guard AxisProviderSigningQAScope.isCandidateBundle(bundle),getuid()>0,getuid()==geteuid(),
              preparedRevision.count==40,preparedRevision.allSatisfy({"0123456789abcdef".contains($0)}),
              Bundle.main.bundleIdentifier==bundle,flag(Bundle.main.object(forInfoDictionaryKey:feature))==true,
              Bundle.main.object(forInfoDictionaryKey:revisionKey) as? String==preparedRevision else{return nil}
        var code:SecCode?,staticCode:SecStaticCode?,info:CFDictionary?
        guard SecCodeCopySelf([],&code)==errSecSuccess,let code,
              SecCodeCheckValidity(code,[],nil)==errSecSuccess,
              SecCodeCopyStaticCode(code,[],&staticCode)==errSecSuccess,let staticCode,
              SecCodeCopySigningInformation(staticCode,SecCSFlags(rawValue:kSecCSSigningInformation),&info)==errSecSuccess,
              let dict=info as? [String:Any],dict[kSecCodeInfoIdentifier as String] as? String==bundle,
              let team=dict[kSecCodeInfoTeamIdentifier as String] as? String,team==preparedTeam,
              let unique=dict[kSecCodeInfoUnique as String] as? Data,
              let scope=try? AxisProviderSigningQAScope(bundle:bundle,team:team,codeHash:unique,uid:getuid()),
              let n=dict[kSecCodeInfoFlags as String] as? NSNumber,
              CFGetTypeID(n)==CFNumberGetTypeID(),!CFNumberIsFloatType(n),
              let plist=dict[kSecCodeInfoPList as String] as? [String:Any],
              plist["CFBundleIdentifier"] as? String==bundle,flag(plist[feature])==true,
              plist[teamKey] as? String==team,Bundle.main.object(forInfoDictionaryKey:teamKey) as? String==team,
              plist[revisionKey] as? String==preparedRevision
        else{return nil}
        let flags=SecCodeSignatureFlags(rawValue:n.uint32Value)
        guard flags.contains(.runtime),!flags.contains(.adhoc) else{return nil}
        var req:SecRequirement?
        let requirement="anchor apple generic and identifier \""+bundle+"\" and certificate leaf[subject.OU] = \""+team+"\""
        guard SecRequirementCreateWithString(requirement as CFString,[],&req)==errSecSuccess,let req,
              SecCodeCheckValidity(code,[],req)==errSecSuccess,
              SecStaticCodeCheckValidity(staticCode,SecCSFlags(rawValue:kSecCSStrictValidate|kSecCSCheckNestedCode|kSecCSCheckAllArchitectures),req)==errSecSuccess,
              let ent=dict[kSecCodeInfoEntitlementsDict as String] as? [String:Any],let task=SecTaskCreateFromSelf(nil)
        else{return nil}
        let app="com.apple.application-identifier",groups="keychain-access-groups",teamEnt="com.apple.developer.team-identifier"
        let sandbox="com.apple.security.app-sandbox"
        let forbidden=["get-task-allow","com.apple.security.get-task-allow","com.apple.security.cs.allow-jit",
            "com.apple.security.cs.allow-unsigned-executable-memory","com.apple.security.cs.disable-library-validation",
            "com.apple.security.cs.allow-dyld-environment-variables","com.apple.security.cs.debugger","com.apple.security.network.server",
            "com.apple.security.network.client","com.apple.security.files.user-selected.read-only","com.apple.security.files.user-selected.read-write",
            "com.apple.security.application-groups","com.apple.security.files.bookmarks.app-scope"]
        let allowed:Set<String>=[app,groups,teamEnt,sandbox]
        // No other entitlements at all; this QA app has no network or file
        // chooser capability. Only the dedicated sandbox and explicit group.
        guard Set(ent.keys).isSubset(of:allowed) else{return nil}
        var effective=[String:Any]()
        for key in [app,groups,teamEnt,sandbox]+forbidden{
            var error:Unmanaged<CFError>?
            if let v=SecTaskCopyValueForEntitlement(task,key as CFString,&error){effective[key]=v}
            if let error{_ = error.takeRetainedValue();return nil}
        }
        guard ent[app] as? String==scope.group,effective[app] as? String==scope.group,
              ent[groups] as? [String]==[scope.group],effective[groups] as? [String]==[scope.group],
              flag(ent[sandbox])==true,flag(effective[sandbox])==true,
              (ent[teamEnt]==nil&&effective[teamEnt]==nil)||(ent[teamEnt] as? String==team&&effective[teamEnt] as? String==team),
              forbidden.allSatisfy({effective[$0]==nil||flag(effective[$0])==false}),
              FileManager.default.fileExists(atPath:Bundle.main.bundleURL.appendingPathComponent("Contents/embedded.provisionprofile").path)
        else{return nil}
        // Structural eligibility for a *single synthetic test*, not actual
        // profile authorization and not a production owner or ready factory.
        return scope
    }
}
private struct AxisSigningQASystemItems:AxisProviderSigningQAItems{
    private func quiet(_ q:[String:Any])->[String:Any]{
        var query=q;let context=LAContext();context.interactionNotAllowed=true
        query[kSecUseAuthenticationContext as String]=context
        return query
    }
    func add(_ attributes:[String:Any])->OSStatus{SecItemAdd(quiet(attributes) as CFDictionary,nil)}
    func copy(_ query:[String:Any])->(OSStatus,Any?){
        var result:CFTypeRef?;let status=SecItemCopyMatching(quiet(query) as CFDictionary,&result)
        return(status,result)
    }
    func delete(_ query:[String:Any])->OSStatus{SecItemDelete(quiet(query) as CFDictionary)}
}
@main @MainActor private struct AxisSigningQACandidate{
    static func main(){
        // No arbitrary argv, env, profile or group choice. No app UI,
        // marker or SecItem call unless self metadata exact QA gate passes.
        guard CommandLine.arguments.count==1,let scope=AxisSigningQACandidatePreflight.selfScope(),
              let bundle=Bundle.main.bundleIdentifier else{return}
        let app=NSApplication.shared;app.setActivationPolicy(.regular);app.activate(ignoringOtherApps:true)
        // Diagnostic only: fixed vocabulary is useful even if a modal
        // cannot be observed. It conveys no authority, identity or secrets.
        // No log before exact self preflight and no operation based on logs.
        let logger=Logger(subsystem:bundle,category:"observation")
        func observe(_ receipt:AxisProviderSigningQAReceipt){
            logger.notice("\(receipt.text,privacy:.public)")
        }
        func show(_ receipt:AxisProviderSigningQAReceipt){
            observe(receipt)
            let alert=NSAlert();alert.messageText="Axis 签名 QA · 结果"
            alert.informativeText=receipt.text;alert.addButton(withTitle:"关闭");_ = alert.runModal()
        }
        // Only distinct QA sandbox's fixed native Application Support leaf.
        guard let support=FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask).first else{show(.unavailable);return}
        guard support.path.hasSuffix("/Library/Containers/"+bundle+"/Data/Library/Application Support") else{show(.unavailable);return}
        let directory=support.appendingPathComponent("Axis-Provider-Signing-QA-v1-"+bundle,isDirectory:true)
        func canonicalDirectory()->String?{
            guard let p=Darwin.realpath(support.path,nil) else{return nil};defer{free(p)}
            let physical=String(cString:p)
            guard physical.hasSuffix("/Library/Containers/"+bundle+"/Data/Library/Application Support") else{return nil}
            return physical+"/"+directory.lastPathComponent
        }
        func ask(_ action:AxisProviderSigningQAAction)->Bool{
            observe(.awaitingConsent(action))
            let text:String
            switch action{
            case .add:text="创建一条随机测试数据（非密码），仅用于本隔离程序；之后退出并重新打开。"
            case .readAfterRelaunch:text="只读取之前创建的那一条测试数据；不读取其他钥匙串项目。"
            case .delete:text="删除之前已经精确验证的那一条测试数据；不会删除其他项目。"
            case .verifyAbsent:text="只确认之前的唯一测试项目已不存在；不会再次删除。"
            }
            let alert=NSAlert();alert.messageText="Axis 签名 QA · 单步授权";alert.informativeText=text
            alert.addButton(withTitle:"取消");alert.addButton(withTitle:"确认本步骤")
            alert.buttons[1].keyEquivalent=""
            return alert.runModal() == .alertSecondButtonReturn && app.isActive
        }
        let run=UUID().uuidString.lowercased()
        do{
            // No create fallback on an existing or damaged private marker.
            var existing=stat()
            let found=Darwin.lstat(directory.path,&existing)==0
            if !found && errno != ENOENT{show(.unavailable);return}
            if found{
                guard let path=canonicalDirectory() else{show(.unavailable);return}
                let store=try AxisProviderSigningQAMarkerStore(path:path,mode:.open,scope:scope)
                let qa=try AxisProviderSigningQA(scope:scope,store:store,items:AxisSigningQASystemItems(),run:run)
                switch qa.nextStep{
                case .consent(let action) where action != .add:
                    guard ask(action) else{show(.notConfirmed(action));return}
                    show(.result(action,qa.perform(action,confirmed:true)))
                case .storedTerminal(let terminal):
                    show(.storedTerminal(terminal))
                default:show(.unavailable)
                }
                return
            }
            guard ask(.add) else{show(.notConfirmed(.add));return}
            // Create the standard dedicated QA container support directory
            // only after explicit first-stage consent. No production path.
            _=try FileManager.default.url(for:.applicationSupportDirectory,in:.userDomainMask,appropriateFor:nil,create:true)
            guard let path=canonicalDirectory(),app.isActive else{show(.unavailable);return}
            let store=try AxisProviderSigningQAMarkerStore(path:path,mode:.create,scope:scope)
            let qa=try AxisProviderSigningQA(scope:scope,store:store,items:AxisSigningQASystemItems(),run:run)
            var rng=SystemRandomNumberGenerator()
            let data=Data((0..<32).map{_ in UInt8.random(in:0...255,using:&rng)})
            guard app.isActive else{show(.unavailable);return}
            show(.result(.add,qa.perform(.add,confirmed:true,syntheticData:data)))
        }catch{show(.unavailable)}
    }
}
#endif
