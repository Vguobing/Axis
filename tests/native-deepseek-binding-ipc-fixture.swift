// Actual SDK-compiled and ad-hoc signed disposable test executable. No native
// app/UI, system vault, real credentials or provider connection; only its
// private inherited stdin/stdout and in-memory fake item API are used.
import Foundation
import CoreFoundation
import Security
private enum Denied:Error{case failed}
private final class Items:AxisDeepSeekVaultItems,@unchecked Sendable{
    var rows:[String:[String:Any]]=[:],adds=0
    func copy(_ q:[String:Any])->(OSStatus,Any?){
        guard let tag=q[kSecAttrAccount as String] as? String,var row=rows[tag] else{return(errSecItemNotFound,nil)}
        if q[kSecMatchLimit as String] as? String==kSecMatchLimitAll as String{
            row.removeValue(forKey:kSecValueData as String);row.removeValue(forKey:kSecValuePersistentRef as String)
            return(errSecSuccess,[row])
        }
        return(errSecSuccess,row)
    }
    func add(_ q:[String:Any])->OSStatus{
        adds+=1
        guard let tag=q[kSecAttrAccount as String] as? String,rows[tag]==nil else{return errSecDuplicateItem}
        var row=q;row[kSecAttrSynchronizable as String]=kCFBooleanFalse;row[kSecValuePersistentRef as String]=Data(UUID().uuidString.utf8)
        rows[tag]=row;return errSecSuccess
    }
}
@main private struct Helper{
    @MainActor static func main()async{
        do{try await run()}catch{exit(1)}
    }
    static func now()->Int64{Int64(Date().timeIntervalSince1970*1000)}
    @MainActor static func run()async throws{
        guard CommandLine.arguments.count==1 else{throw Denied.failed}
        var input=Data()
        while let chunk=try FileHandle.standardInput.read(upToCount:4096),!chunk.isEmpty{
            guard input.count+chunk.count<=AxisDeepSeekBindingIPCRequest.maxBytes else{throw Denied.failed}
            input.append(chunk)
        }
        let request=try AxisDeepSeekBindingIPCRequest.parse(input,now:now())
        let a=request.attempt,items=Items(),profile=try AxisDeepSeekVaultProfile(trustedAppPrivateGroup:"FAKETEAM01.org.axis.binding.fixture",bundleIdentifier:"org.axis.binding.fixture")
        let vault=try AxisDeepSeekCredentialVault(profile:profile,runtimeId:a.runtimeId,journalId:a.journalId,items:items,
            pendingPolicy:{$0.attempt==a&&request.valid(now:now())},currentPolicy:{_ in nil},clock:{now()})
        defer{vault.close()}
        // Fake explicit confirmation, no actual UI or user-entered material.
        // The host fixture's separately approved exact intent is prerequisite.
        let coordinator=AxisDeepSeekSecureEntryCoordinator(attempt:a,vault:vault)
        let stream=AsyncStream<AxisDeepSeekEntryResult>.makeStream()
        let p=try coordinator.begin(completion:{stream.continuation.yield($0)})
        guard items.adds==0,request.valid(now:now()),
              coordinator.submit(handle:p.handle,manuallyEnteredKey:"synthetic-ipc-fixture-key",confirmed:true)
        else{throw Denied.failed}
        var iterator=stream.stream.makeAsyncIterator()
        guard let result=await iterator.next(),case .verified(let m)=result,m==p.metadata,items.adds==1,
              request.valid(now:now()) else{throw Denied.failed}
        let reply=try request.reply(m,now:now())
        try FileHandle.standardOutput.write(contentsOf:reply)
    }
}
