// Isolated private native host broker; not wired to Runner, host or any
// credential service. Only an explicitly authorized key reference may be
// resolved by the future native host store. Never pass a key through UI/IPC,
// discover CLI/env credentials, call inference/payment, or auto-refresh.
// https://api-docs.deepseek.com/api/get-user-balance/
// https://cdn.deepseek.com/policies/en-US/deepseek-open-platform-terms-of-service.html
import Foundation
import Security
import Network

enum AxisDeepSeekBalanceFailure:String,Error,Equatable {
    case invalidBinding, authorizationDenied, keyUnavailable, busy, expired
    case cancelled, deadline, trustDenied, redirectDenied, invalidResponse, transportUnavailable
}
private func balanceExact(_ pattern:String,_ value:String)->Bool {
    let r=NSRange(value.startIndex...,in:value)
    return (try? NSRegularExpression(pattern:pattern))?.firstMatch(in:value,range:r)?.range==r
}
private let balanceUUID="[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}"
struct AxisDeepSeekBalanceBinding:Equatable,Sendable {
    let accountRef:String,runtimeId:String,credentialRef:String
    let credentialEpoch:Int64,expiresAt:Int64
    init(accountRef:String,runtimeId:String,credentialRef:String,credentialEpoch:Int64,expiresAt:Int64)throws {
        guard balanceExact("account-"+balanceUUID,accountRef),balanceExact("[a-f0-9]{64}",runtimeId),
              balanceExact("nativecred-"+balanceUUID,credentialRef),
              (1...9_007_199_254_740_991).contains(credentialEpoch),
              (0...8_640_000_000_000_000).contains(expiresAt) else{throw AxisDeepSeekBalanceFailure.invalidBinding}
        self.accountRef=accountRef;self.runtimeId=runtimeId;self.credentialRef=credentialRef
        self.credentialEpoch=credentialEpoch;self.expiresAt=expiresAt
    }
}
struct AxisDeepSeekBalanceResponse:Sendable {
    let binding:AxisDeepSeekBalanceBinding
    let status:Int
    let body:Data
}
struct AxisDeepSeekBalanceHTTPResponse:Sendable {let status:Int;let body:Data}

// Trusted native code only; never expose this resolver or raw key to IPC.
protocol AxisDeepSeekBalanceKeyResolver:Sendable {
    func resolveExplicitlyGrantedBalanceKey(_ binding:AxisDeepSeekBalanceBinding)throws->String
}
protocol AxisDeepSeekBalanceRequesting:Sendable {
    func request(_ request:URLRequest,timeout:TimeInterval)async throws->AxisDeepSeekBalanceHTTPResponse
}
actor AxisDeepSeekPrivateBalanceBroker {
    static let endpoint=URL(string:"https://api.deepseek.com/user/balance")!
    static let maxBytes=16*1024
    private let resolver:any AxisDeepSeekBalanceKeyResolver
    private let authorize:@Sendable (AxisDeepSeekBalanceBinding)->Bool
    private let transport:any AxisDeepSeekBalanceRequesting
    private let clock:@Sendable ()->Int64
    private var busy=false,last:Int64 = -1,faulted=false

    init(resolver:any AxisDeepSeekBalanceKeyResolver,authorize:@escaping @Sendable (AxisDeepSeekBalanceBinding)->Bool){
        self.resolver=resolver;self.authorize=authorize
        self.transport=AxisDeepSeekHTTPSBalance()
        self.clock={Int64(Date().timeIntervalSince1970*1000)}
    }
    // Trusted isolated fixture seam; the actual network client stays private.
    init(resolver:any AxisDeepSeekBalanceKeyResolver,authorize:@escaping @Sendable (AxisDeepSeekBalanceBinding)->Bool,
         transport:any AxisDeepSeekBalanceRequesting,clock:@escaping @Sendable ()->Int64){
        self.resolver=resolver;self.authorize=authorize;self.transport=transport;self.clock=clock
    }
    private func validate(_ binding:AxisDeepSeekBalanceBinding)throws {
        guard !Task.isCancelled else{throw AxisDeepSeekBalanceFailure.cancelled}
        let now=clock()
        guard !faulted,(0...8_640_000_000_000_000).contains(now),now>=last else{
            faulted=true;throw AxisDeepSeekBalanceFailure.expired
        }
        last=now
        guard now<binding.expiresAt else{throw AxisDeepSeekBalanceFailure.expired}
        guard authorize(binding) else{throw AxisDeepSeekBalanceFailure.authorizationDenied}
    }
    func read(_ binding:AxisDeepSeekBalanceBinding,timeoutMs:Int=8000)async throws->AxisDeepSeekBalanceResponse {
        guard !busy else{throw AxisDeepSeekBalanceFailure.busy}
        guard (1...15000).contains(timeoutMs) else{throw AxisDeepSeekBalanceFailure.invalidBinding}
        busy=true;defer{busy=false}
        try validate(binding)
        let secret:String
        do{secret=try resolver.resolveExplicitlyGrantedBalanceKey(binding)}
        catch{throw AxisDeepSeekBalanceFailure.keyUnavailable}
        // No documented strict key grammar. Reject controls/whitespace and
        // oversized values before they could reach an HTTP header.
        guard (1...512).contains(secret.utf8.count),secret.utf8.allSatisfy({(33...126).contains($0)})
        else{throw AxisDeepSeekBalanceFailure.keyUnavailable}
        try validate(binding)
        let timeout=TimeInterval(timeoutMs)/1000
        var request=URLRequest(url:Self.endpoint,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:timeout)
        request.httpMethod="GET";request.httpShouldHandleCookies=false
        request.setValue("Bearer "+secret,forHTTPHeaderField:"Authorization")
        request.setValue("application/json",forHTTPHeaderField:"Accept")
        request.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        request.setValue("close",forHTTPHeaderField:"Connection")
        let response:AxisDeepSeekBalanceHTTPResponse
        do{response=try await transport.request(request,timeout:timeout)}
        catch let error as AxisDeepSeekBalanceFailure{throw error}
        catch{throw AxisDeepSeekBalanceFailure.transportUnavailable}
        try validate(binding)
        if (300..<400).contains(response.status){throw AxisDeepSeekBalanceFailure.redirectDenied}
        guard (200...599).contains(response.status),response.body.count<=Self.maxBytes
        else{throw AxisDeepSeekBalanceFailure.invalidResponse}
        // Status alone is enough on rejection. Never propagate provider error
        // text, headers or URLs beyond this trusted native broker.
        return AxisDeepSeekBalanceResponse(binding:binding,status:response.status,
            body:response.status==200 ? response.body : Data())
    }
}

private struct AxisDeepSeekHTTPSBalance:AxisDeepSeekBalanceRequesting {
    func request(_ request:URLRequest,timeout:TimeInterval)async throws->AxisDeepSeekBalanceHTTPResponse {
        // Independent fixed endpoint and method check. No generic HTTP client.
        guard request.url==AxisDeepSeekPrivateBalanceBroker.endpoint,request.httpMethod=="GET",
              request.httpBody==nil,request.httpBodyStream==nil,timeout.isFinite,timeout>0,timeout<=15
        else{throw AxisDeepSeekBalanceFailure.invalidBinding}
        let operation=AxisDeepSeekBalanceOperation(request:request,timeout:timeout)
        return try await withTaskCancellationHandler(operation:{
            try await withCheckedThrowingContinuation{operation.start($0)}
        },onCancel:{operation.finish(.failure(AxisDeepSeekBalanceFailure.cancelled))})
    }
}

private final class AxisDeepSeekBalanceOperation:NSObject,URLSessionDataDelegate,URLSessionTaskDelegate,@unchecked Sendable {
    private let request:URLRequest,timeout:TimeInterval
    private let lock=NSLock()
    private var continuation:CheckedContinuation<AxisDeepSeekBalanceHTTPResponse,Error>?
    private var outcome:Result<AxisDeepSeekBalanceHTTPResponse,Error>?
    private var session:URLSession?,task:URLSessionDataTask?,timer:DispatchSourceTimer?
    private var trusted=false,status:Int?,bytes=Data()
    init(request:URLRequest,timeout:TimeInterval){self.request=request;self.timeout=timeout}
    func start(_ continuation:CheckedContinuation<AxisDeepSeekBalanceHTTPResponse,Error>){
        lock.lock()
        if let outcome{lock.unlock();continuation.resume(with:outcome);return}
        self.continuation=continuation
        let config=URLSessionConfiguration.ephemeral
        config.urlCache=nil;config.urlCredentialStorage=nil;config.httpCookieStorage=nil
        config.httpShouldSetCookies=false;config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost=1;config.waitsForConnectivity=false
        config.timeoutIntervalForRequest=timeout;config.timeoutIntervalForResource=timeout
        config.tlsMinimumSupportedProtocolVersion = .TLSv12
        config.connectionProxyDictionary=["HTTPEnable":0,"HTTPSEnable":0,"SOCKSEnable":0,
            "ProxyAutoConfigEnable":0,"ProxyAutoDiscoveryEnable":0]
        if #available(macOS 14.0,*){config.proxyConfigurations=[]}
        let queue=OperationQueue();queue.maxConcurrentOperationCount=1
        let session=URLSession(configuration:config,delegate:self,delegateQueue:queue)
        let task=session.dataTask(with:request);self.session=session;self.task=task
        let timer=DispatchSource.makeTimerSource(queue:.global(qos:.utility));self.timer=timer
        timer.schedule(deadline:.now()+timeout)
        timer.setEventHandler{[weak self] in self?.finish(.failure(AxisDeepSeekBalanceFailure.deadline))}
        timer.resume();lock.unlock();task.resume()
    }
    func finish(_ result:Result<AxisDeepSeekBalanceHTTPResponse,Error>){
        lock.lock()
        guard outcome==nil else{lock.unlock();return}
        outcome=result
        let continuation=self.continuation,session=self.session,task=self.task,timer=self.timer
        self.continuation=nil;self.session=nil;self.task=nil;self.timer=nil;bytes=Data()
        lock.unlock()
        timer?.cancel();task?.cancel();session?.invalidateAndCancel()
        continuation?.resume(with:result)
    }
    private func challenge(_ challenge:URLAuthenticationChallenge,reply:@escaping (URLSession.AuthChallengeDisposition,URLCredential?)->Void){
        let protection=challenge.protectionSpace
        guard protection.authenticationMethod==NSURLAuthenticationMethodServerTrust,protection.host=="api.deepseek.com",
              protection.port==443,!protection.isProxy(),let trust=protection.serverTrust,
              SecTrustSetPolicies(trust,SecPolicyCreateSSL(true,"api.deepseek.com" as CFString))==errSecSuccess,
              SecTrustSetNetworkFetchAllowed(trust,false)==errSecSuccess,SecTrustEvaluateWithError(trust,nil)
        else{reply(.cancelAuthenticationChallenge,nil);finish(.failure(AxisDeepSeekBalanceFailure.trustDenied));return}
        lock.lock();let live=outcome==nil;if live{trusted=true};lock.unlock()
        reply(live ? .useCredential:.cancelAuthenticationChallenge,live ? URLCredential(trust:trust):nil)
    }
    func urlSession(_ session:URLSession,didReceive challenge:URLAuthenticationChallenge,completionHandler:@escaping (URLSession.AuthChallengeDisposition,URLCredential?)->Void){
        self.challenge(challenge,reply:completionHandler)
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,didReceive challenge:URLAuthenticationChallenge,completionHandler:@escaping (URLSession.AuthChallengeDisposition,URLCredential?)->Void){
        self.challenge(challenge,reply:completionHandler)
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping (URLRequest?)->Void){
        completionHandler(nil);finish(.failure(AxisDeepSeekBalanceFailure.redirectDenied))
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive response:URLResponse,completionHandler:@escaping (URLSession.ResponseDisposition)->Void){
        lock.lock();let live=outcome==nil&&trusted;lock.unlock()
        guard live,let r=response as? HTTPURLResponse,r.url==request.url,
              (200...599).contains(r.statusCode),!(300..<400).contains(r.statusCode),
              r.expectedContentLength<=AxisDeepSeekPrivateBalanceBroker.maxBytes,
              r.value(forHTTPHeaderField:"Content-Encoding").map({$0.lowercased()=="identity"}) ?? true,
              r.statusCode != 200 || r.mimeType?.lowercased()=="application/json"
        else{completionHandler(.cancel);finish(.failure(AxisDeepSeekBalanceFailure.invalidResponse));return}
        lock.lock();let stillLive=outcome==nil;if stillLive{status=r.statusCode};lock.unlock()
        completionHandler(stillLive ? .allow:.cancel)
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive data:Data){
        lock.lock()
        guard outcome==nil else{lock.unlock();return}
        guard data.count<=AxisDeepSeekPrivateBalanceBroker.maxBytes-bytes.count else{
            lock.unlock();finish(.failure(AxisDeepSeekBalanceFailure.invalidResponse));return}
        bytes.append(data);lock.unlock()
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,didFinishCollecting metrics:URLSessionTaskMetrics){
        // Detection, not proof OS never attempted a retry. No alternate
        // provider or second request is generated by this adapter.
        let network=metrics.transactionMetrics.filter{$0.resourceFetchType == .networkLoad}
        if network.count>1||network.contains(where:{$0.isProxyConnection||$0.isReusedConnection}){
            finish(.failure(AxisDeepSeekBalanceFailure.transportUnavailable))
        }
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError error:Error?){
        if error != nil{finish(.failure(AxisDeepSeekBalanceFailure.transportUnavailable));return}
        lock.lock();let status=self.status,body=bytes,live=outcome==nil&&trusted;lock.unlock()
        guard live,let status else{finish(.failure(AxisDeepSeekBalanceFailure.invalidResponse));return}
        finish(.success(AxisDeepSeekBalanceHTTPResponse(status:status,body:body)))
    }
}
