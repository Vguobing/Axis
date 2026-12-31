// Pure, disconnected local/OSS Sign in with ChatGPT protocol shape.
// Official references (reviewed 2026-12):
// https://developers.openai.com/siwc/token-sharing-open-source/sign-in
// https://developers.openai.com/siwc/token-sharing-open-source/profiles-and-sessions
// https://developers.openai.com/siwc/token-sharing-open-source/models-and-inference
// https://developers.openai.com/siwc/token-sharing-open-source/preview-limitations
// No listener/browser/network, JWT verification, credential storage or
// production channel. This contract cannot establish an authenticated account.
import Foundation
import CryptoKit
import Security

enum AxisOpenAIPlanSignInError: Error, Equatable {
    case invalidHost, invalidRegistration, invalidPort, entropyUnavailable
    case invalidCallback, stateMismatch, accessDenied, providerError
    case expired, cancelled, clockChanged, invalidPhase, invalidScope
}

enum AxisOpenAIPlanSignInContract {
    static let authorizeEndpoint = "https://auth.openai.com/api/accounts/authorize"
    static let tokenEndpoint = "https://auth.openai.com/api/accounts/oauth/token"
    static let discoveryEndpoint = "https://auth.openai.com/.well-known/openid-configuration"
    static let resource = "https://api.openai.com/v1"
    static let callbackPath = "/auth/callback"
    static let appName = "Axis"
    static let firstRegistrationClient = "dynamic_agent_client"
    static let identityScopes = ["openid", "profile", "email"]
    static let planScopes = ["offline_access", "resource.invoke", "chatgpt.tokens.use.direct"]
    static var requestedScopes: [String] { identityScopes + planScopes }
    // Local policy, not a provider token/authorization-code expiry claim.
    static let attemptLifetimeMs: UInt64 = 300_000

    // Public model and inference contract only; not a request builder or
    // execution capability. A subsequent verified account/consent is required.
    static let modelsEndpoint = "https://api.openai.com/v1/models"
    static let responsesEndpoint = "https://api.openai.com/v1/responses"
    static let responseStore = false
    static let responseStream = true
    static let inferenceAutomaticRetries = 0
    static let completionEvent = "response.completed"
    // HTTP sends necessary history in input array. No previous_response_id
    // or hosted tools; max_output_tokens also unsupported on this route.
    static let unsupportedResponseFields = Set([
        "background", "conversation", "max_output_tokens", "max_tool_calls",
        "metadata", "moderation", "multi_agent", "prompt", "prompt_cache_retention",
        "safety_identifier", "temperature", "top_logprobs", "top_p", "truncation",
        "user", "previous_response_id"
    ])

    // Supported official UUIDv4 alternative. This is only an opaque host
    // identifier, NOT a credential; owner must persist once per installation,
    // reuse across restarts/sign-ins, never derive from email/subject.
    static func newHostID() -> String { "urn:uuid:" + UUID().uuidString.lowercased() }
    static func validHostID(_ value: String) -> Bool {
        exactPattern("urn:uuid:[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}", value)
    }
    static func validIssuedClientID(_ value: String) -> Bool {
        // Opaque identifiers are not inferred from email or model IDs. The
        // documented dynamic registration entrypoint is never an issued ID.
        value != firstRegistrationClient && exactPattern("[A-Za-z0-9._~-]{1,256}", value)
    }
    static func validSubject(_ value: String) -> Bool {
        // Validated ID-token subject is opaque. This only checks shape, not
        // identity or token authenticity; returning flow assumes future store
        // supplies previously verified identity and will verify the new token.
        visibleASCII(value, maximum: 512)
    }
    static func exactPattern(_ pattern: String, _ value: String) -> Bool {
        let all = NSRange(value.startIndex..., in: value)
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        return regex.firstMatch(in: value, range: all)?.range == all
    }
    static func visibleASCII(_ value: String, maximum: Int) -> Bool {
        !value.isEmpty && value.utf8.count <= maximum && value.utf8.allSatisfy { (33...126).contains($0) }
    }
    static func base64URL(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func pkceChallenge(_ verifier: String) throws -> String {
        guard exactPattern("[A-Za-z0-9._~-]{43,128}", verifier) else { throw AxisOpenAIPlanSignInError.invalidRegistration }
        return base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }
    static func encodeForm(_ fields: [(String, String)]) -> String {
        func escape(_ value: String) -> String {
            value.utf8.map { byte in
                switch byte {
                case 65...90, 97...122, 48...57, 45, 46, 95, 126:
                    return String(UnicodeScalar(byte))
                default: return String(format: "%%%02X", byte)
                }
            }.joined()
        }
        return fields.map { escape($0.0) + "=" + escape($0.1) }.joined(separator: "&")
    }

    enum ScopeAssessment: Equatable {
        case missingRequiredScope
        // Scope text alone proves nothing about token signature, issuer, nonce,
        // subject or grant authenticity. No authorized/ready state exists.
        case requiresVerifiedIDTokenAndIdentity
    }
    static func assessGrantedTokenScopes(_ scope: String) throws -> ScopeAssessment {
        guard scope.utf8.count <= 512, !scope.isEmpty else { throw AxisOpenAIPlanSignInError.invalidScope }
        let parts = scope.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard parts.allSatisfy({ visibleASCII($0, maximum: 100) }), Set(parts).count == parts.count,
              Set(parts).isSubset(of: Set(requestedScopes)) else { throw AxisOpenAIPlanSignInError.invalidScope }
        return Set(parts) == Set(requestedScopes) ? .requiresVerifiedIDTokenAndIdentity : .missingRequiredScope
    }
}

enum AxisOpenAIPlanRegistration {
    case initial
    // Omit optional login_hint/id_token_hint in this first slice. Only a
    // future verified native credential store may supply this binding. Fresh
    // token subject/issuer/audience must be checked before replacement.
    case returning(issuedClientID: String, expectedSubject: String)
}

// Owned native memory only. Must never expose auth URL, code, verifier, state,
// nonce or exchange body to Flutter, logs, support transcripts or analytics.
@MainActor final class AxisOpenAIPlanCodeExchange {
    let issuedClientID: String
    let expectedPreviousSubject: String?
    let expectedNonce: String
    let redirectURI: String
    let hostID: String
    let pkceS256Challenge: String
    private var code: String?
    private var verifier: String?
    private let deadline: UInt64
    private var lastClock: UInt64
    private var cancelled = false
    var endpoint: String { AxisOpenAIPlanSignInContract.tokenEndpoint }
    var contentType: String { "application/x-www-form-urlencoded" }

    fileprivate init(issuedClientID: String, expectedPreviousSubject: String?, expectedNonce: String,
                     redirectURI: String, code: String, verifier: String, hostID: String,
                     deadline: UInt64, nowMs: UInt64) throws {
        self.issuedClientID = issuedClientID; self.expectedPreviousSubject = expectedPreviousSubject
        self.expectedNonce = expectedNonce; self.redirectURI = redirectURI; self.hostID = hostID
        self.code = code; self.verifier = verifier
        self.deadline = deadline; self.lastClock = nowMs
        pkceS256Challenge = try AxisOpenAIPlanSignInContract.pkceChallenge(verifier)
    }
    fileprivate func cancel() { cancelled = true; code = nil; verifier = nil }
    func takeFormBody(nowMs: UInt64) throws -> Data {
        guard !cancelled else { throw AxisOpenAIPlanSignInError.cancelled }
        guard nowMs >= lastClock else { cancel(); throw AxisOpenAIPlanSignInError.clockChanged }
        lastClock = nowMs
        guard nowMs < deadline else { cancel(); throw AxisOpenAIPlanSignInError.expired }
        guard let code, let verifier else { throw AxisOpenAIPlanSignInError.invalidPhase }
        // Consume before releasing bytes; future private native transport
        // must not copy/replay the returned body or retry a lost exchange.
        self.code = nil; self.verifier = nil
        return Data(AxisOpenAIPlanSignInContract.encodeForm([
            ("grant_type", "authorization_code"),
            ("client_id", issuedClientID), ("code", code),
            ("code_verifier", verifier), ("redirect_uri", redirectURI),
            ("resource", AxisOpenAIPlanSignInContract.resource)
        ]).utf8)
    }
}

@MainActor final class AxisOpenAIPlanSignInAttempt {
    private enum Phase { case prepared, awaitingCallback, exchangeReady, spent, cancelled }
    private var phase = Phase.prepared
    private let registration: AxisOpenAIPlanRegistration
    private let hostID: String
    let redirectURI: String
    private var state: String
    private var nonce: String
    private var verifier: String
    private let deadline: UInt64
    private var lastClock: UInt64
    private var issuedID: String?
    private var authorizationCode: String?
    private var exchangeLease: AxisOpenAIPlanCodeExchange?

    // Caller must bind the exact loopback listener before preparing the
    // authorization URL, and supply a trusted monotonic millisecond clock.
    // The actual listener/entitlement and persistence are deliberately absent.
    init(hostID: String, registration: AxisOpenAIPlanRegistration, port: Int, nowMs: UInt64) throws {
        let valid = AxisOpenAIPlanSignInContract.self
        guard valid.validHostID(hostID) else { throw AxisOpenAIPlanSignInError.invalidHost }
        if case let .returning(client, subject) = registration {
            guard valid.validIssuedClientID(client), valid.validSubject(subject) else { throw AxisOpenAIPlanSignInError.invalidRegistration }
        }
        guard (1024...65535).contains(port), nowMs <= UInt64.max - valid.attemptLifetimeMs else { throw AxisOpenAIPlanSignInError.invalidPort }
        self.registration = registration
        self.hostID = hostID
        redirectURI = "http://127.0.0.1:\(port)" + valid.callbackPath
        state = try Self.secret()
        nonce = try Self.secret()
        verifier = try Self.secret()
        deadline = nowMs + valid.attemptLifetimeMs
        lastClock = nowMs
    }
    private static func secret() throws -> String {
        var bytes = Data(count: 32)
        let status = bytes.withUnsafeMutableBytes { buffer -> OSStatus in
            guard let start = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, buffer.count, start)
        }
        guard status == errSecSuccess else { throw AxisOpenAIPlanSignInError.entropyUnavailable }
        return AxisOpenAIPlanSignInContract.base64URL(bytes)
    }
    private func clear() {
        // Release values from this object; Swift does not guarantee memory
        // zeroization. Actual credential persistence remains a separate gate.
        state = ""; nonce = ""; verifier = ""; authorizationCode = nil; issuedID = nil
    }
    func cancel() { phase = .cancelled; exchangeLease?.cancel(); clear() }

    private func time(_ now: UInt64) throws {
        guard phase != .cancelled else { throw AxisOpenAIPlanSignInError.cancelled }
        guard now >= lastClock else { cancel(); throw AxisOpenAIPlanSignInError.clockChanged }
        lastClock = now
        guard now < deadline else { cancel(); throw AxisOpenAIPlanSignInError.expired }
    }
    func takeAuthorizationURL(nowMs: UInt64) throws -> URL {
        try time(nowMs)
        guard phase == .prepared else { throw AxisOpenAIPlanSignInError.invalidPhase }
        let c = AxisOpenAIPlanSignInContract.self
        var fields: [(String, String)]
        switch registration {
        case .initial:
            fields = [("client_id", c.firstRegistrationClient), ("agent_name_hint", c.appName)]
        case .returning(let issuedID, _):
            fields = [("client_id", issuedID)]
        }
        fields += [
            ("ext_agent_host_id", hostID), ("response_type", "code"), ("redirect_uri", redirectURI),
            ("scope", c.requestedScopes.joined(separator: " ")), ("resource", c.resource),
            ("state", state), ("nonce", nonce), ("code_challenge_method", "S256"),
            ("code_challenge", try c.pkceChallenge(verifier))
        ]
        guard let url = URL(string: c.authorizeEndpoint + "?" + c.encodeForm(fields)) else {
            cancel(); throw AxisOpenAIPlanSignInError.invalidRegistration
        }
        phase = .awaitingCallback
        return url
    }

    // Own callback parser uses the raw full URI reconstructed only by the
    // exact loopback listener (no Host header authority, no URL normalization).
    // Reject decoded duplicate fields, malformed % encoding, extra path,
    // fragments, noncanonical host and control/invalid UTF-8.
    private static func decoded(_ raw: Substring) throws -> String {
        let input = Array(raw.utf8); var result: [UInt8] = []; var i = 0
        func hex(_ b: UInt8) -> UInt8? {
            switch b { case 48...57: return b-48; case 65...70: return b-55; case 97...102: return b-87; default: return nil }
        }
        while i < input.count {
            let b = input[i]
            if b == 37 {
                guard i+2 < input.count, let a = hex(input[i+1]), let c = hex(input[i+2]) else { throw AxisOpenAIPlanSignInError.invalidCallback }
                result.append(a*16+c); i += 3
            } else {
                guard (33...126).contains(b), b != 35 else { throw AxisOpenAIPlanSignInError.invalidCallback }
                result.append(b == 43 ? 32 : b); i += 1
            }
        }
        guard let value = String(bytes: result, encoding: .utf8), value.utf8.allSatisfy({ (32...126).contains($0) })
        else { throw AxisOpenAIPlanSignInError.invalidCallback }
        return value
    }
    private func query(_ raw: String) throws -> [String: String] {
        let prefix = redirectURI + "?"
        guard raw.utf8.count <= 8192, raw.hasPrefix(prefix), !raw.contains("#") else { throw AxisOpenAIPlanSignInError.invalidCallback }
        let tail = raw.dropFirst(prefix.count)
        let components = tail.split(separator: "&", omittingEmptySubsequences: false)
        guard (1...8).contains(components.count) else { throw AxisOpenAIPlanSignInError.invalidCallback }
        var fields: [String: String] = [:]
        for item in components {
            guard let boundary = item.firstIndex(of: "="), boundary != item.startIndex else { throw AxisOpenAIPlanSignInError.invalidCallback }
            let k = try Self.decoded(item[..<boundary]), v = try Self.decoded(item[item.index(after: boundary)...])
            guard fields[k] == nil, !k.isEmpty, k.utf8.count <= 32, v.utf8.count <= 4096 else { throw AxisOpenAIPlanSignInError.invalidCallback }
            fields[k] = v
        }
        return fields
    }
    private static func sameState(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var diff: UInt8 = 0
        for i in x.indices { diff |= x[i] ^ y[i] }
        return diff == 0
    }

    func acceptCallback(_ rawURI: String, nowMs: UInt64) throws {
        try time(nowMs)
        guard phase == .awaitingCallback else { throw AxisOpenAIPlanSignInError.invalidPhase }
        let args = try query(rawURI)
        guard let returnedState = args["state"], Self.sameState(returnedState, state) else {
            // Unrelated/wrong-state browser request cannot consume this lease.
            throw AxisOpenAIPlanSignInError.stateMismatch
        }
        // Once exact state returns, a matching malformed/error response is a
        // terminal failure: no exchange, no second callback.
        let keys = Set(args.keys)
        if let error = args["error"] {
            cancel()
            guard keys.isSubset(of: ["state", "error", "error_description", "error_uri"]),
                  AxisOpenAIPlanSignInContract.visibleASCII(error, maximum: 128) else { throw AxisOpenAIPlanSignInError.invalidCallback }
            throw error == "access_denied" ? AxisOpenAIPlanSignInError.accessDenied : AxisOpenAIPlanSignInError.providerError
        }
        guard keys.isSubset(of: ["state", "code", "client_id", "scope"]),
              let code = args["code"], AxisOpenAIPlanSignInContract.visibleASCII(code, maximum: 4096) else {
            cancel(); throw AxisOpenAIPlanSignInError.invalidCallback
        }
        // Callback scope may be absent and never authorizes plan use. Only an
        // authenticated token exchange's returned granted scopes are assessed.
        if let callbackScope = args["scope"], callbackScope.isEmpty || callbackScope.utf8.count > 512 {
            cancel(); throw AxisOpenAIPlanSignInError.invalidCallback
        }
        let client: String
        switch registration {
        case .initial:
            guard let issued = args["client_id"], AxisOpenAIPlanSignInContract.validIssuedClientID(issued) else {
                cancel(); throw AxisOpenAIPlanSignInError.invalidCallback
            }
            client = issued
        case .returning(let expected, _):
            guard args["client_id"] == nil || args["client_id"] == expected else {
                cancel(); throw AxisOpenAIPlanSignInError.invalidCallback
            }
            client = expected
        }
        issue(client: client, code: code)
    }
    private func issue(client: String, code: String) {
        // No duplicate callback or code exchange can acquire a second lease.
        issuedID = client; authorizationCode = code; state = ""; phase = .exchangeReady
    }
    func takeCodeExchange(nowMs: UInt64) throws -> AxisOpenAIPlanCodeExchange {
        try time(nowMs)
        guard phase == .exchangeReady, let client = issuedID, let code = authorizationCode else { throw AxisOpenAIPlanSignInError.invalidPhase }
        let subject: String?
        switch registration { case .initial: subject = nil; case .returning(_, let expected): subject = expected }
        let request = try AxisOpenAIPlanCodeExchange(issuedClientID: client, expectedPreviousSubject: subject, expectedNonce: nonce,
                                                redirectURI: redirectURI, code: code, verifier: verifier, hostID: hostID, deadline: deadline, nowMs: nowMs)
        exchangeLease = request; phase = .spent; clear()
        // This is only a consumed protocol lease, not proof of network exchange
        // or authorization. Future transport must dispatch once, no implicit retry.
        return request
    }
}
