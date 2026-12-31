// Fixed official SIWC public metadata only. No token, account, OAuth callback,
// Keychain, credentials, or identity authorization. Not wired to app/controller.
import Foundation

enum AxisOpenAIPlanPublicTrustError: Error {
    case responseRejected, bodyRejected, transportFailed, discoveryRejected, keysRejected, expired
}

enum AxisOpenAIPlanPublicTrustEndpoint: CaseIterable {
    case discovery, jwks
    var url: URL {
        URL(string: self == .discovery ? AxisOpenAIPlanIDTokenVerifier.discoveryEndpoint :
            AxisOpenAIPlanIDTokenVerifier.jwksEndpoint)!
    }
    var limit: Int { self == .discovery ? 65_536 : AxisOpenAIPlanIDTokenVerifier.maxJWKSBytes }
    func request() -> URLRequest {
        var request = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:8)
        request.httpMethod="GET"
        request.httpShouldHandleCookies=false
        request.setValue(self == .discovery ? "application/json" : "application/jwk-set+json, application/json",
                         forHTTPHeaderField:"Accept")
        request.setValue("identity",forHTTPHeaderField:"Accept-Encoding")
        return request
    }

    // URLSession handles HTTP framing and OS TLS trust. Validate the effective
    // response URL, allowed representation, status, and exposed length again.
    // Unknown-length HTTP/2 or chunked HTTP/1.1 are bounded as they stream.
    func declaredLength(_ response: HTTPURLResponse) throws -> Int? {
        guard response.url?.absoluteString==url.absoluteString,
              response.statusCode==200,
              let raw=response.value(forHTTPHeaderField:"Content-Type"),raw.utf8.count<=128
        else { throw AxisOpenAIPlanPublicTrustError.responseRejected }
        let parts=raw.lowercased().split(separator:";",omittingEmptySubsequences:false)
            .map { $0.trimmingCharacters(in:.whitespaces) }
        let mime=parts.first ?? ""
        guard (mime=="application/json" || (self == .jwks && mime=="application/jwk-set+json")),
              parts.count==1 || (parts.count==2 && (parts[1]=="charset=utf-8" || parts[1]=="charset=\"utf-8\""))
        else { throw AxisOpenAIPlanPublicTrustError.responseRejected }
        if let encoding=response.value(forHTTPHeaderField:"Content-Encoding") {
            guard encoding.lowercased()=="identity" else { throw AxisOpenAIPlanPublicTrustError.responseRejected }
        }
        let rawLength=response.value(forHTTPHeaderField:"Content-Length")
        if let length=rawLength {
            guard length.utf8.count<=10,let count=Int(length),String(count)==length,
                  count>0,count<=limit,
                  response.expectedContentLength == -1 || response.expectedContentLength == Int64(count),
                  response.value(forHTTPHeaderField:"Transfer-Encoding")==nil
            else { throw AxisOpenAIPlanPublicTrustError.responseRejected }
            return count
        }
        guard response.expectedContentLength == -1 ||
            (response.expectedContentLength>0 && response.expectedContentLength<=Int64(limit))
        else { throw AxisOpenAIPlanPublicTrustError.responseRejected }
        return response.expectedContentLength == -1 ? nil : Int(response.expectedContentLength)
    }
}

struct AxisOpenAIPlanTrustBodyBuffer {
    let limit:Int
    let expected:Int?
    private var body=Data()
    init(limit:Int,expected:Int?) {
        self.limit=limit;self.expected=expected
    }
    mutating func append(_ data:Data) throws {
        guard data.count<=(expected ?? limit)-body.count,
              data.count<=limit-body.count else { throw AxisOpenAIPlanPublicTrustError.bodyRejected }
        body.append(data)
    }
    func complete() throws -> Data {
        guard !body.isEmpty,expected==nil || expected==body.count else {
            throw AxisOpenAIPlanPublicTrustError.bodyRejected
        }
        return body
    }
}
private final class AxisPublicTrustTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let endpoint:AxisOpenAIPlanPublicTrustEndpoint
    private let result:CheckedContinuation<Data, Error>
    // Only URLSession's explicitly serial delegate queue mutates state.
    private var buffer:AxisOpenAIPlanTrustBodyBuffer?
    private var accepted=false
    private var rejected=false
    private var finished=false
    init(_ endpoint:AxisOpenAIPlanPublicTrustEndpoint, _ result:CheckedContinuation<Data,Error>) {
        self.endpoint=endpoint;self.result=result
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,
                    willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,
                    completionHandler:@escaping @Sendable (URLRequest?)->Void) {
        rejected=true
        completionHandler(nil)
    }
    private func challenge(_ challenge:URLAuthenticationChallenge,
                           _ completion:@escaping @Sendable (URLSession.AuthChallengeDisposition,URLCredential?)->Void) {
        let p=challenge.protectionSpace
        guard p.authenticationMethod==NSURLAuthenticationMethodServerTrust,
              !p.isProxy(),p.host=="auth.openai.com",p.port==443,p.protocol=="https",
              challenge.previousFailureCount==0
        else { rejected=true;completion(.cancelAuthenticationChallenge,nil);return }
        // System default trust only; no custom SSL trust, SPKI, bypass, or client cert.
        completion(.performDefaultHandling,nil)
    }
    func urlSession(_ session:URLSession,didReceive challenge:URLAuthenticationChallenge,
                    completionHandler:@escaping @Sendable (URLSession.AuthChallengeDisposition,URLCredential?)->Void) {
        self.challenge(challenge,completionHandler)
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,didReceive challenge:URLAuthenticationChallenge,
                    completionHandler:@escaping @Sendable (URLSession.AuthChallengeDisposition,URLCredential?)->Void) {
        self.challenge(challenge,completionHandler)
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive response:URLResponse,
                    completionHandler:@escaping @Sendable (URLSession.ResponseDisposition)->Void) {
        do {
            guard !rejected,!accepted,let http=response as? HTTPURLResponse else {
                throw AxisOpenAIPlanPublicTrustError.responseRejected
            }
            buffer=AxisOpenAIPlanTrustBodyBuffer(limit:endpoint.limit,expected:try endpoint.declaredLength(http))
            accepted=true;completionHandler(.allow)
        } catch { rejected=true;completionHandler(.cancel) }
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive data:Data) {
        do {
            guard !rejected,accepted,buffer != nil else { throw AxisOpenAIPlanPublicTrustError.bodyRejected }
            try buffer?.append(data)
        } catch { rejected=true;dataTask.cancel() }
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,willCacheResponse proposedResponse:CachedURLResponse,
                    completionHandler:@escaping @Sendable (CachedURLResponse?)->Void) { completionHandler(nil) }
    func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError error:Error?) {
        guard !finished else { return }
        finished=true
        defer { session.finishTasksAndInvalidate() }
        guard !rejected,error==nil,accepted else {
            result.resume(throwing:AxisOpenAIPlanPublicTrustError.transportFailed);return
        }
        do {
            guard let buffer=buffer else { throw AxisOpenAIPlanPublicTrustError.bodyRejected }
            result.resume(returning:try buffer.complete())
        } catch { result.resume(throwing:error) }
    }
}

private struct AxisPublicTrustClock {
    let wall:TimeInterval
    let monotonic:TimeInterval
    static func now()->Self { .init(wall:Date().timeIntervalSince1970,monotonic:ProcessInfo.processInfo.systemUptime) }
    func precedes(_ later:Self, within seconds:Double)->Bool {
        let m=later.monotonic-monotonic,w=later.wall-wall
        return m.isFinite && w.isFinite && m>=0 && w>=0 && m<seconds && w<seconds && abs(m-w)<=2
    }
}

// Cannot be constructed from caller-supplied HTTP metadata or key material.
// No API exposes key bytes, and no identity has been verified. Future native
// verifier integration needs an explicit reviewed bridge, not a caller trust flag.
final class AxisOpenAIPlanPublicTrustSnapshot {
    private let jwks:Data
    private let fetched:AxisPublicTrustClock
    let keyCount:Int
    fileprivate init(jwks:Data,keyCount:Int,fetched:AxisPublicTrustClock) {
        self.jwks=jwks;self.keyCount=keyCount;self.fetched=fetched
    }
    var isFresh:Bool { fetched.precedes(.now(),within:60) }
}

enum AxisOpenAIPlanPublicTrustLoader {
    // Any discovery metadata beyond these fields is ignored, never used to
    // choose an endpoint, credentials, algorithm, redirect or request policy.
    static func validateDiscovery(_ bytes:Data) throws {
        var reader=try AxisOpenAIPlanStrictJSONReader(bytes,maximum:AxisOpenAIPlanPublicTrustEndpoint.discovery.limit)
        let doc=try reader.object()
        guard doc["issuer"]?.string==AxisOpenAIPlanIDTokenVerifier.issuer,
              doc["jwks_uri"]?.string==AxisOpenAIPlanIDTokenVerifier.jwksEndpoint,
              let algorithms=doc["id_token_signing_alg_values_supported"]?.array,
              algorithms.count==1,algorithms[0].string==AxisOpenAIPlanIDTokenVerifier.signingAlgorithm
        else { throw AxisOpenAIPlanPublicTrustError.discoveryRejected }
    }
    static func validateKeys(_ bytes:Data) throws -> Int {
        do { return try AxisOpenAIPlanIDTokenVerifier.validateOfficialJWKSStructure(bytes) }
        catch { throw AxisOpenAIPlanPublicTrustError.keysRejected }
    }
    private static func fetch(_ endpoint:AxisOpenAIPlanPublicTrustEndpoint) async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            let config=URLSessionConfiguration.ephemeral
            config.urlCache=nil
            config.httpCookieStorage=nil
            config.httpShouldSetCookies=false
            config.urlCredentialStorage=nil
            config.requestCachePolicy = .reloadIgnoringLocalCacheData
            config.timeoutIntervalForRequest=8
            config.timeoutIntervalForResource=10
            config.waitsForConnectivity=false
            let queue=OperationQueue()
            queue.maxConcurrentOperationCount=1
            let delegate=AxisPublicTrustTransfer(endpoint,continuation)
            let session=URLSession(configuration:config,delegate:delegate,delegateQueue:queue)
            session.dataTask(with:endpoint.request()).resume()
        }
    }
    // Explicit opt-in call only. No retries, parallel mirrors, cache fallback
    // or automatic refresh. Production controller does not call this method.
    static func loadOfficialPublicMetadata() async throws -> AxisOpenAIPlanPublicTrustSnapshot {
        // An in-flight public read is bounded by URLSession deadlines. A
        // canceled owner attempt may not start the second read or yield trust.
        try Task.checkCancellation()
        let start=AxisPublicTrustClock.now()
        let discovery=try await fetch(.discovery)
        try Task.checkCancellation()
        try validateDiscovery(discovery)
        try Task.checkCancellation()
        let keys=try await fetch(.jwks)
        try Task.checkCancellation()
        let count=try validateKeys(keys)
        try Task.checkCancellation()
        let end=AxisPublicTrustClock.now()
        guard start.precedes(end,within:22) else { throw AxisOpenAIPlanPublicTrustError.expired }
        return AxisOpenAIPlanPublicTrustSnapshot(jwks:keys,keyCount:count,fetched:end)
    }
    #if AXIS_OPENAI_PUBLIC_TRUST_TEST
    static func syntheticFreshness(wall:Double,uptime:Double,laterWall:Double,laterUptime:Double)->Bool {
        AxisPublicTrustClock(wall:wall,monotonic:uptime).precedes(
            .init(wall:laterWall,monotonic:laterUptime),within:60)
    }
    #endif
}
