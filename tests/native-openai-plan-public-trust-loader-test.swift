// Offline parser, request/response metadata, bounded stream and time fixtures.
import Foundation

private enum Failure:Error { case assertion }
private var checks=0
private func check(_ ok:Bool,_ label:String)throws {
    checks+=1
    if !ok { print("FAIL "+label);throw Failure.assertion }
}
private func reject(_ label:String,_ f:()throws->Void)throws {
    do { try f() } catch { try check(true,label);return }
    try check(false,label)
}
private func data(_ s:String)->Data { Data(s.utf8) }
private func json(_ x:Any)throws -> Data { try JSONSerialization.data(withJSONObject:x,options:.sortedKeys) }
private func b64(_ d:Data)->String { d.base64EncodedString().replacingOccurrences(of:"+",with:"-").replacingOccurrences(of:"/",with:"_").replacingOccurrences(of:"=",with:"") }

@main struct Test {
    static func main()async throws {
        typealias Loader=AxisOpenAIPlanPublicTrustLoader
        let issuer=AxisOpenAIPlanIDTokenVerifier.issuer
        let jwks=AxisOpenAIPlanIDTokenVerifier.jwksEndpoint
        let discovery:[String:Any]=["issuer":issuer,"jwks_uri":jwks,"id_token_signing_alg_values_supported":["RS256"],
            "authorization_endpoint":"https://ignored.invalid/","token_endpoint":"https://ignored.invalid/"]
        try Loader.validateDiscovery(json(discovery))
        try check(true,"valid discovery, unknown endpoints cannot choose route")
        for (key,value) in [("issuer",issuer+"/"),("issuer","http://auth.openai.com"),("jwks_uri",jwks+"?a=b"),
                             ("jwks_uri","https://auth.openai.com:443/.well-known/jwks.json"),
                             ("jwks_uri","https://other.invalid/.well-known/jwks.json"),
                             ("id_token_signing_alg_values_supported","RS256")] {
            var bad=discovery;bad[key]=value
            try reject("wrong "+key){ try Loader.validateDiscovery(json(bad)) }
        }
        for algorithms in [[],["RS256","none"],["RS256","RS256"],["ES256"]] {
            var bad=discovery;bad["id_token_signing_alg_values_supported"]=algorithms
            try reject("wrong algorithm array"){ try Loader.validateDiscovery(json(bad)) }
        }
        for key in ["issuer","jwks_uri","id_token_signing_alg_values_supported"] {
            var bad=discovery;bad.removeValue(forKey:key)
            try reject("missing "+key){ try Loader.validateDiscovery(json(bad)) }
        }
        try reject("duplicate escaped field"){ try Loader.validateDiscovery(data("""
          {"issuer":"\(issuer)","iss\\u0075er":"\(issuer)","jwks_uri":"\(jwks)","id_token_signing_alg_values_supported":["RS256"]}
          """)) }
        try reject("duplicate nested ignored field"){ try Loader.validateDiscovery(data("""
          {"issuer":"\(issuer)","jwks_uri":"\(jwks)","id_token_signing_alg_values_supported":["RS256"],"ignored":{"a":1,"a":2}}
          """)) }
        try reject("oversize discovery"){ try Loader.validateDiscovery(Data(repeating:32,count:65_537)) }
        try reject("invalid UTF8"){ try Loader.validateDiscovery(Data([0xff])) }

        // Structural RSA public key fixture: 2048-bit positive odd modulus.
        var modulus=Data(repeating:0xab,count:256)
        modulus[0]=0xcb
        let key:[String:Any]=["kid":"synthetic","kty":"RSA","alg":"RS256","use":"sig",
                              "key_ops":["verify"],"n":b64(modulus),"e":"AQAB"]
        func keys(_ entries:[[String:Any]])throws->Data { try json(["keys":entries]) }
        let count=try Loader.validateKeys(keys([key]))
        try check(count==1,"valid bounded RSA key structure")
        try reject("duplicate kid"){ _=try Loader.validateKeys(keys([key,key])) }
        try reject("empty keys"){ _=try Loader.validateKeys(keys([])) }
        for (k,v) in [("kty","EC"),("alg","none"),("use","enc"),("n","AA"),("e","Ag"),("d","private"),("jku","https://invalid/")] {
            var bad=key;bad[k]=v
            try reject("invalid key "+k){ _=try Loader.validateKeys(keys([bad])) }
        }
        try reject("duplicate document keys"){ _=try Loader.validateKeys(data(#"{"keys":[],"keys":[]}"#)) }
        try reject("oversize JWKS"){ _=try Loader.validateKeys(Data(repeating:32,count:1_048_577)) }

        for endpoint in AxisOpenAIPlanPublicTrustEndpoint.allCases {
            let request=endpoint.request()
            try check(request.url==endpoint.url && request.url?.scheme=="https" && request.url?.host=="auth.openai.com" &&
                      request.url?.port==nil && request.httpMethod=="GET" && request.httpBody==nil &&
                      request.httpShouldHandleCookies==false &&
                      request.value(forHTTPHeaderField:"Authorization")==nil &&
                      request.value(forHTTPHeaderField:"Cookie")==nil &&
                      request.value(forHTTPHeaderField:"Accept-Encoding")=="identity","fixed GET request")
            func response(_ headers:[String:String],status:Int=200,url:URL?=nil)->HTTPURLResponse {
                HTTPURLResponse(url:url ?? endpoint.url,statusCode:status,httpVersion:"HTTP/1.1",headerFields:headers)!
            }
            let length=try endpoint.declaredLength(response(["Content-Type":"application/json; charset=utf-8","Content-Length":"42"]))
            try check(length==42,"valid length")
            let unknown=try endpoint.declaredLength(response(["Content-Type":"application/json"]))
            try check(unknown==nil,"valid unknown length")
            for bad in ["text/html","application/json, text/html","application/json; charset=iso-8859-1","application/json; charset=utf-8; x=y"] {
                try reject("bad MIME"){ _=try endpoint.declaredLength(response(["Content-Type":bad])) }
            }
            for bad in ["0","-1","0042","42,42",String(endpoint.limit+1),"Infinity"] {
                try reject("bad length"){ _=try endpoint.declaredLength(response(["Content-Type":"application/json","Content-Length":bad])) }
            }
            try reject("gzip"){ _=try endpoint.declaredLength(response(["Content-Type":"application/json","Content-Encoding":"gzip"])) }
            try reject("conflicting framing"){ _=try endpoint.declaredLength(response(["Content-Type":"application/json","Content-Length":"42","Transfer-Encoding":"chunked"])) }
            try reject("redirect"){ _=try endpoint.declaredLength(response(["Content-Type":"application/json"],status:302)) }
            try reject("alternate URL"){ _=try endpoint.declaredLength(response(["Content-Type":"application/json"],url:URL(string:endpoint.url.absoluteString+"?x=1")!)) }
        }
        var bounded=AxisOpenAIPlanTrustBodyBuffer(limit:4,expected:3)
        try bounded.append(data("ab"))
        try reject("truncated"){ _=try bounded.complete() }
        try reject("overflow known"){ try bounded.append(data("cd")) }
        try bounded.append(data("c"))
        let result=try bounded.complete()
        try check(result==data("abc"),"exact streamed frame")
        var unlimitedHeader=AxisOpenAIPlanTrustBodyBuffer(limit:3,expected:nil)
        try reject("empty"){ _=try unlimitedHeader.complete() }
        try unlimitedHeader.append(data("abc"))
        try reject("overflow unknown"){ try unlimitedHeader.append(data("d")) }
        let result2=try unlimitedHeader.complete()
        try check(result2==data("abc"),"bounded unknown length")
        func fresh(_ w:Double,_ m:Double)->Bool {
            Loader.syntheticFreshness(wall:100,uptime:50,laterWall:w,laterUptime:m)
        }
        try check(fresh(100,50) && fresh(159,109) && !fresh(160,110) && !fresh(99,51) &&
                  !fresh(101,49) && !fresh(130,52) && !fresh(.infinity,51) && !fresh(.nan,51),"clock freshness and rollback")
        // Deterministic self-canceled task: the check precedes URLSession
        // construction, so the automatic suite cannot make a network request.
        let canceledBeforeRead = await Task { () -> Bool in
            withUnsafeCurrentTask { $0?.cancel() }
            do { _ = try await Loader.loadOfficialPublicMetadata(); return false }
            catch is CancellationError { return true }
            catch { return false }
        }.value
        try check(canceledBeforeRead,"pre-cancel rejects before creating URLSession")
        print("PASS offline SIWC public trust checks=\(checks), network=0, account=0, production_identity=false")
    }
}
