// Offline synthetic protocol tests; all code exchange material is generated
// locally or synthetic. No browser, listener, HTTP, real token or provider.
import Foundation

private enum Failure: Error { case assertion }
private func check(_ value: @autoclosure () -> Bool, _ label: String) throws {
    guard value() else { print("FAIL: \(label)"); throw Failure.assertion }
}
private func denied(_ expected: AxisOpenAIPlanSignInError, _ label: String, _ operation: () throws -> Void) throws {
    do { try operation() }
    catch let error as AxisOpenAIPlanSignInError { try check(error == expected, label); return }
    throw Failure.assertion
}
private func query(_ url: URL) -> [String: String] {
    Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) })
}
private let host = "urn:uuid:550e8400-e29b-41d4-a716-446655440000"
private let start: UInt64 = 1000

@main struct Main {
    @MainActor static func main() throws {
        let c = AxisOpenAIPlanSignInContract.self
        func fresh(_ registration: AxisOpenAIPlanRegistration = .initial) throws -> (AxisOpenAIPlanSignInAttempt, [String: String]) {
            let a = try AxisOpenAIPlanSignInAttempt(hostID: host, registration: registration, port: 14555, nowMs: start)
            return (a, query(try a.takeAuthorizationURL(nowMs: start)))
        }
        func callback(_ a: AxisOpenAIPlanSignInAttempt, _ pairs: [(String, String)]) -> String {
            a.redirectURI + "?" + c.encodeForm(pairs)
        }
        let expectedChallenge = "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
        let challenge = try c.pkceChallenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        try check(challenge == expectedChallenge, "RFC 7636 S256 vector")
        try check(c.validHostID(host) && c.validHostID(c.newHostID()) && c.newHostID() != c.newHostID(), "host UUIDv4")
        try check(!c.validHostID("person@example.invalid") && !c.validHostID("urn:uuid:550e8400-e29b-11d4-a716-446655440000"), "reject bad host")
        try denied(.invalidHost, "invalid host") { _ = try AxisOpenAIPlanSignInAttempt(hostID: "bad", registration: .initial, port: 14555, nowMs: start) }
        try denied(.invalidRegistration, "dynamic client cannot return") {
            _ = try AxisOpenAIPlanSignInAttempt(hostID: host, registration: .returning(issuedClientID: c.firstRegistrationClient, expectedSubject: "fake-subject"), port: 14555, nowMs: start)
        }
        try denied(.invalidPort, "bad port") { _ = try AxisOpenAIPlanSignInAttempt(hostID: host, registration: .initial, port: 0, nowMs: start) }
        print("PASS: stable opaque host format and RFC S256; bad registration rejected")

        let (a, params) = try fresh()
        try check(Set(params.keys) == Set(["client_id","agent_name_hint","ext_agent_host_id","response_type","redirect_uri","scope","resource","state","nonce","code_challenge_method","code_challenge"]), "initial exact authorization keys")
        try check(params["client_id"] == "dynamic_agent_client" && params["agent_name_hint"] == "Axis" &&
                  params["ext_agent_host_id"] == host && params["response_type"] == "code" && params["resource"] == c.resource &&
                  params["redirect_uri"] == "http://127.0.0.1:14555/auth/callback" && params["scope"] == c.requestedScopes.joined(separator:" ") &&
                  params["code_challenge_method"] == "S256", "initial exact values")
        try check(params["state"] != params["nonce"] && params["state"]!.count == 43 && params["code_challenge"]!.count == 43, "separate fresh random proof materials")
        let (_, second) = try fresh()
        try check(second["state"] != params["state"] && second["nonce"] != params["nonce"] && second["code_challenge"] != params["code_challenge"], "fresh attempt randomness")
        try denied(.invalidPhase, "authorization URL once") { _ = try a.takeAuthorizationURL(nowMs: start) }
        try a.acceptCallback(callback(a,[("state",params["state"]!),("code","synthetic+code/="),("client_id","oaiapp_fixture")]),nowMs:start+1)
        try denied(.invalidPhase, "duplicate callback") { try a.acceptCallback(callback(a,[("state",params["state"]!),("code","new"),("client_id","oaiapp_fixture")]),nowMs:start+1) }
        let exchange = try a.takeCodeExchange(nowMs:start+2)
        let exchangeChallenge = exchange.pkceS256Challenge
        try check(exchange.issuedClientID == "oaiapp_fixture" && exchange.expectedPreviousSubject == nil &&
                  exchange.expectedNonce == params["nonce"] && exchange.hostID == host && exchange.redirectURI == params["redirect_uri"] &&
                  exchangeChallenge == params["code_challenge"] && exchange.endpoint == c.tokenEndpoint &&
                  exchange.contentType == "application/x-www-form-urlencoded", "bound exchange")
        let wire = String(decoding:try exchange.takeFormBody(nowMs:start+2),as:UTF8.self)
        try check(wire.contains("code=synthetic%2Bcode%2F%3D") && wire.contains("client_id=oaiapp_fixture") &&
                  !wire.contains("client_secret") && !wire.contains("dynamic_agent_client") && !wire.contains("scope="), "token exchange encoding/fields")
        try denied(.invalidPhase, "exchange once") { _ = try a.takeCodeExchange(nowMs:start+3) }
        try denied(.invalidPhase, "form bytes once") { _ = try exchange.takeFormBody(nowMs:start+3) }
        print("PASS: exact dynamic authorization -> one code exchange; callback scope optional")

        let (returned,rp) = try fresh(.returning(issuedClientID:"oaiapp_saved",expectedSubject:"synthetic-sub"))
        try check(rp["client_id"] == "oaiapp_saved" && rp["agent_name_hint"] == nil && rp["ext_agent_host_id"] == host, "returning registration")
        try returned.acceptCallback(callback(returned,[("state",rp["state"]!),("code","synthetic"),("scope","openid")]),nowMs:start+1)
        let re = try returned.takeCodeExchange(nowMs:start+2)
        try check(re.issuedClientID == "oaiapp_saved" && re.expectedPreviousSubject == "synthetic-sub", "missing callback client ID retains exact prior")
        let (mismatched,mp) = try fresh(.returning(issuedClientID:"oaiapp_saved",expectedSubject:"synthetic-sub"))
        try denied(.invalidCallback, "return must not replace client ID") {
            try mismatched.acceptCallback(callback(mismatched,[("state",mp["state"]!),("code","synthetic"),("client_id","oaiapp_wrong")]),nowMs:start+1)
        }
        try denied(.cancelled, "mismatch consumes lease") { _ = try mismatched.takeCodeExchange(nowMs:start+2) }
        let (missing,miss) = try fresh()
        try denied(.invalidCallback, "new registration requires issued client") { try missing.acceptCallback(callback(missing,[("state",miss["state"]!),("code","synthetic")]),nowMs:start+1) }
        print("PASS: returning exact client/previous subject, missing/new client mismatch denied")

        let (strict,sp) = try fresh()
        let raw = callback(strict,[("state",sp["state"]!),("code","synthetic"),("client_id","oaiapp_fixture")])
        for alias in [
            raw.replacingOccurrences(of:"127.0.0.1",with:"localhost"),
            raw.replacingOccurrences(of:":14555",with:":14556"),
            raw.replacingOccurrences(of:"/auth/callback",with:"/callback"),
            raw.replacingOccurrences(of:"/auth/callback",with:"/auth/%63allback"),
            raw+"#fragment", raw+"&%63ode=duplicate",raw+"&code=duplicate",raw+"&bad=%GG",raw+"&bad=%FF",
            raw+"&bad=%0A",raw+"&",raw.replacingOccurrences(of:"?",with:"/?")
        ] {
            try denied(.invalidCallback, "strict raw callback alias/duplicate/malformed encoding") { try strict.acceptCallback(alias,nowMs:start+1) }
        }
        try denied(.stateMismatch, "wrong state") {
            try strict.acceptCallback(callback(strict,[("state","different"),("code","synthetic"),("client_id","oaiapp_fixture")]),nowMs:start+1)
        }
        try strict.acceptCallback(raw,nowMs:start+1)
        _ = try strict.takeCodeExchange(nowMs:start+2)
        let (extra,ep) = try fresh()
        try denied(.invalidCallback, "unknown callback key never confers authority") {
            try extra.acceptCallback(callback(extra,[("state",ep["state"]!),("code","synthetic"),("client_id","oaiapp_fixture"),("access_token","synthetic-not-a-token")]),nowMs:start+1)
        }
        try denied(.cancelled, "matching invalid callback terminal") { _ = try extra.takeCodeExchange(nowMs:start+2) }
        print("PASS: exact loopback URI, malformed/decoded duplicate/state/extra-field rejection")

        let (declined,dp) = try fresh()
        try denied(.stateMismatch, "unrelated denial cannot cancel attempt") {
            try declined.acceptCallback(callback(declined,[("state","wrong"),("error","access_denied")]),nowMs:start+1)
        }
        try denied(.accessDenied, "matching provider denial") {
            try declined.acceptCallback(callback(declined,[("state",dp["state"]!),("error","access_denied"),("error_description","synthetic description")]),nowMs:start+1)
        }
        try denied(.cancelled, "denied attempt cannot exchange") { _ = try declined.takeCodeExchange(nowMs:start+2) }
        let (expired,xp) = try fresh()
        try denied(.expired, "deadline") {
            try expired.acceptCallback(callback(expired,[("state",xp["state"]!),("code","synthetic"),("client_id","oaiapp_fixture")]),nowMs:start+c.attemptLifetimeMs)
        }
        let (rollback,_) = try fresh()
        try denied(.clockChanged, "monotonic regression") { _ = try rollback.takeCodeExchange(nowMs:start-1) }
        let (deferred,fp) = try fresh()
        try deferred.acceptCallback(callback(deferred,[("state",fp["state"]!),("code","synthetic"),("client_id","oaiapp_fixture")]),nowMs:start+1)
        let deferredLease = try deferred.takeCodeExchange(nowMs:start+2)
        try denied(.expired, "issued exchange still has deadline") { _ = try deferredLease.takeFormBody(nowMs:start+c.attemptLifetimeMs) }
        let (lateCancel,lp) = try fresh()
        try lateCancel.acceptCallback(callback(lateCancel,[("state",lp["state"]!),("code","synthetic"),("client_id","oaiapp_fixture")]),nowMs:start+1)
        let lateLease=try lateCancel.takeCodeExchange(nowMs:start+2)
        lateCancel.cancel()
        try denied(.cancelled, "cancel after issuing lease still denies bytes") { _ = try lateLease.takeFormBody(nowMs:start+3) }
        let (cancelled,_) = try fresh();cancelled.cancel()
        try denied(.cancelled, "explicit cancellation") { _ = try cancelled.takeCodeExchange(nowMs:start+1) }
        print("PASS: denial, cancellation, clock regression, deadline")

        let full = try c.assessGrantedTokenScopes(c.requestedScopes.reversed().joined(separator:" "))
        let partial = try c.assessGrantedTokenScopes("openid profile email")
        try check(full == .requiresVerifiedIDTokenAndIdentity && partial == .missingRequiredScope, "no scope-only authorization")
        for scope in ["","openid openid","openid profile email resource.invoke chatgpt.tokens.use.direct offline_access extra","openid  profile","openid\nprofile"] {
            try denied(.invalidScope, "invalid granted scope set") { _ = try c.assessGrantedTokenScopes(scope) }
        }
        try check(c.modelsEndpoint == "https://api.openai.com/v1/models" && c.responsesEndpoint == "https://api.openai.com/v1/responses" &&
                  !c.responseStore && c.responseStream && c.inferenceAutomaticRetries == 0 && c.completionEvent == "response.completed" &&
                  c.unsupportedResponseFields.contains("max_output_tokens"),"public model/inference protocol constants")
        print("PASS: requested/granted scopes remain identity-unverified; public streaming/no-store contract")
    }
}
