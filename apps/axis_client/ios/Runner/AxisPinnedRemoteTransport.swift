// Native pinned transport used by the isolated iOS method channel. The app
// has no remote UI/connection entry point yet. Higher layers must separately
// verify public runtime/journal identity and bind approver actor/token.
import Foundation
import Security
import CryptoKit
import Network

enum AxisPinnedRemoteError: String, Error {
    case invalidInput, busy, closed, cancelled, deadline
    case trustDenied, redirectDenied, requestDenied, responseDenied, networkDenied

    // Only explicit URL loading connection failures are transient. A TLS,
    // proxy, malformed-response or unknown error cannot authorize recovery.
    static func urlLoadingFailure(_ error: Error) -> Self {
        let value = error as NSError
        guard value.domain == NSURLErrorDomain else { return .requestDenied }
        switch URLError.Code(rawValue: value.code) {
        case .timedOut: return .deadline
        case .notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost,
             .cannotFindHost, .dnsLookupFailed: return .networkDenied
        case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid,
             .clientCertificateRejected, .clientCertificateRequired: return .trustDenied
        case .cancelled: return .cancelled
        default: return .requestDenied
        }
    }
}

private func axisExactMatch(_ pattern: String, _ value: String) -> Bool {
    guard let expression = try? NSRegularExpression(pattern: pattern),
          let match = expression.firstMatch(in: value, range: NSRange(value.startIndex..., in: value))
    else { return false }
    return match.range == NSRange(value.startIndex..., in: value)
}

// Exact remote read-only history capability. Both the bridge and pinned
// transport enforce this spelling before any I/O. No URI normalization,
// percent-decoding, alternate queries, or integer coercion is allowed.
func axisRemoteHistoryPath(_ path: String) -> Bool {
    let full = NSRange(path.startIndex..., in: path)
    let pattern = #"/api/sessions/[a-zA-Z0-9-]{1,128}/history\?beforeSeq=([1-9][0-9]{0,15})&limit=(?:50|[1-4][0-9]|[1-9])"#
    guard path.utf8.count <= 256,
          let expression = try? NSRegularExpression(pattern: pattern),
          let match = expression.firstMatch(in: path, range: full),
          match.range == full,
          let cursorRange = Range(match.range(at: 1), in: path),
          let cursor = Int64(path[cursorRange]),
          cursor <= 9007199254740991
    else { return false }
    return true
}

private func axisIPv4(_ host: String) -> [UInt8]? {
    let parts = host.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 4 else { return nil }
    let octets = parts.compactMap { UInt8($0) }
    guard octets.count == 4, octets.map(String.init).joined(separator: ".") == host else { return nil }
    return octets
}

struct AxisPinnedRemoteScope: Equatable, Sendable {
    let endpoint: String
    let tlsFingerprint: String
    let runtimeId: String
    let journalId: String
    let host: String
    let port: Int

    init(endpoint: String, tlsFingerprint: String, runtimeId: String, journalId: String,
         allowTestLoopback: Bool = false) throws {
        let pattern = #"https://((?:0|[1-9][0-9]{0,2})(?:\.(?:0|[1-9][0-9]{0,2})){3}):([1-9][0-9]{3,4})"#
        guard endpoint.utf8.count <= 128, axisExactMatch(pattern, endpoint),
              [tlsFingerprint, runtimeId, journalId].allSatisfy({ axisExactMatch("[0-9a-f]{64}", $0) }),
              let url = URLComponents(string: endpoint), let host = url.host, let port = url.port,
              let ip = axisIPv4(host), (1024...65535).contains(port),
              endpoint == "https://\(host):\(port)"
        else { throw AxisPinnedRemoteError.invalidInput }
        let privateIP = ip[0] == 10 || (ip[0] == 172 && (16...31).contains(ip[1])) ||
            (ip[0] == 192 && ip[1] == 168)
        guard privateIP || (allowTestLoopback && host == "127.0.0.1")
        else { throw AxisPinnedRemoteError.invalidInput }
        self.endpoint = endpoint
        self.tlsFingerprint = tlsFingerprint
        self.runtimeId = runtimeId
        self.journalId = journalId
        self.host = host
        self.port = port
    }
}

struct AxisPinnedRemoteResponse: Sendable {
    let status: Int
    let body: Data
}

// Narrow bounded X.509 DER structure walk. This does NOT independently
// authenticate certificates; Security.framework does that after pin and
// explicit iPAddress SAN/lifetime checks. No CN or textual DNSName fallback.
enum AxisPinnedRemoteDER {
    private enum Invalid: Error { case der }
    private struct Value {
        let data: [UInt8]
        let tag: UInt8
        let start: Int
        let stop: Int
        var bytes: ArraySlice<UInt8> { data[start..<stop] }
        var reader: Reader { Reader(data: data, offset: start, stop: stop) }
        func matches(_ expected: [UInt8]) -> Bool { bytes.elementsEqual(expected) }
    }

    private struct Reader {
        let data: [UInt8]
        var offset: Int
        let stop: Int
        var done: Bool { offset == stop }
        var peek: UInt8? { done ? nil : data[offset] }
        func end() throws { guard done else { throw Invalid.der } }
        mutating func byte() throws -> UInt8 {
            guard offset < stop else { throw Invalid.der }
            defer { offset += 1 }
            return data[offset]
        }
        mutating func read(_ expected: UInt8? = nil) throws -> Value {
            let tag = try byte()
            guard tag & 0x1f != 0x1f, expected == nil || tag == expected
            else { throw Invalid.der }
            var length = Int(try byte())
            if length >= 128 {
                let count = length & 0x7f
                guard (1...3).contains(count) else { throw Invalid.der }
                length = Int(try byte())
                guard length != 0 else { throw Invalid.der }
                for _ in 1..<count { length = (length << 8) | Int(try byte()) }
                guard length >= 128 else { throw Invalid.der }
            }
            guard length <= stop - offset else { throw Invalid.der }
            let result = Value(data: data, tag: tag, start: offset, stop: offset + length)
            offset += length
            return result
        }
    }

    // RFC 5280 validity values have exact UTC seconds and Z, no fractional
    // seconds/timezone offset. Explicit check also covers a pinned trust
    // anchor whose own lifetime might be skipped by platform chain policy.
    private static func date(_ value: Value) throws -> Date {
        let b = Array(value.bytes)
        guard (value.tag == 0x17 && b.count == 13) || (value.tag == 0x18 && b.count == 15),
              b.last == 0x5a, b.dropLast().allSatisfy({ (48...57).contains($0) })
        else { throw Invalid.der }
        func number(_ start: Int, _ count: Int) -> Int {
            b[start..<(start + count)].reduce(0) { $0 * 10 + Int($1 - 48) }
        }
        let short = value.tag == 0x17
        let digits = short ? 2 : 4
        let y = number(0, digits)
        let year = short ? (y >= 50 ? 1900 + y : 2000 + y) : y
        // RFC canonical encoding uses UTCTime up to 2049.
        guard short || year >= 2050 || year < 1950 else { throw Invalid.der }
        let month = number(digits, 2), day = number(digits + 2, 2)
        let hour = number(digits + 4, 2), minute = number(digits + 6, 2), second = number(digits + 8, 2)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let components = DateComponents(year: year, month: month, day: day,
                                        hour: hour, minute: minute, second: second)
        guard let result = calendar.date(from: components) else { throw Invalid.der }
        let check = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: result)
        guard check.year == year, check.month == month, check.day == day, check.hour == hour,
              check.minute == minute, check.second == second
        else { throw Invalid.der }
        return result
    }

    private static func canonicalOID(_ value: Value) -> Bool {
        guard !value.bytes.isEmpty else { return false }
        var atStart = true
        for byte in value.bytes {
            // A base-128 component must not have a leading zero group.
            if atStart && byte == 0x80 { return false }
            atStart = byte & 0x80 == 0
        }
        return atStart // each component must terminate
    }

    static func allows(_ der: Data, host: String, now: Date = Date()) -> Bool {
        do {
            guard !der.isEmpty, der.count <= 64 * 1024, let ip = axisIPv4(host) else { return false }
            var root = Reader(data: Array(der), offset: 0, stop: der.count)
            var cert = try root.read(0x30).reader
            try root.end()
            var tbs = try cert.read(0x30).reader
            _ = try cert.read(0x30); _ = try cert.read(0x03); try cert.end()
            var version = try tbs.read(0xa0).reader
            guard try version.read(0x02).matches([2]) else { return false }
            try version.end()
            _ = try tbs.read(0x02); _ = try tbs.read(0x30); _ = try tbs.read(0x30)
            var validity = try tbs.read(0x30).reader
            let start = try date(validity.read()), stop = try date(validity.read())
            try validity.end()
            guard start <= now, now < stop, start < stop else { return false }
            _ = try tbs.read(0x30); _ = try tbs.read(0x30)
            if tbs.peek == 0x81 { _ = try tbs.read(0x81) }
            if tbs.peek == 0x82 { _ = try tbs.read(0x82) }
            var explicitExtensions = try tbs.read(0xa3).reader
            try tbs.end()
            var extensions = try explicitExtensions.read(0x30).reader
            try explicitExtensions.end()
            var sawSAN = false, sawIP = false, sawServerAuth = false
            var oids = Set<Data>()
            while !extensions.done {
                var ext = try extensions.read(0x30).reader
                let oid = try ext.read(0x06)
                guard canonicalOID(oid), oids.insert(Data(oid.bytes)).inserted else { return false }
                if ext.peek == 0x01, try !ext.read(0x01).matches([0xff]) { return false }
                let value = try ext.read(0x04)
                try ext.end()
                // Explicitly require extendedKeyUsage serverAuth; a pinned
                // leaf is also our private anchor and platform trust policies
                // must not accidentally waive its intended purpose.
                if oid.matches([0x55, 0x1d, 0x25]) {
                    var encoded = value.reader
                    var usages = try encoded.read(0x30).reader
                    try encoded.end()
                    var seen = Set<Data>()
                    guard !usages.done else { return false }
                    while !usages.done {
                        let usage = try usages.read(0x06)
                        guard canonicalOID(usage), seen.insert(Data(usage.bytes)).inserted else { return false }
                        if usage.matches([0x2b, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x01]) {
                            sawServerAuth = true
                        }
                    }
                    continue
                }
                guard oid.matches([0x55, 0x1d, 0x11]) else { continue }
                guard !sawSAN else { return false }
                sawSAN = true
                var generalNames = value.reader
                var names = try generalNames.read(0x30).reader
                try generalNames.end()
                while !names.done {
                    let name = try names.read()
                    guard [0xa0, 0x81, 0x82, 0xa3, 0xa4, 0xa5, 0x86, 0x87, 0x88].contains(name.tag)
                    else { return false }
                    if name.tag == 0x87 {
                        guard name.bytes.count == 4 || name.bytes.count == 16 else { return false }
                        if name.matches(ip) {
                            guard !sawIP else { return false }
                            sawIP = true
                        }
                    }
                }
            }
            return sawSAN && sawIP && sawServerAuth
        } catch { return false }
    }
}

// Each request owns a fresh session, one task and one deadline. The higher
// layer must establish that runtime/journal/actor are authoritative before
// supplying the invitation or bearer; this transport only establishes the
// fixed, exact certificate identity and denies every unrelated route.
final class AxisPinnedRemoteTransport: @unchecked Sendable {
    // The existing Flutter bridge unconditionally constructs the default lane.
    // V2 is currently only for the isolated native enrollment session; it
    // has no general authenticated workspace route or legacy fallback.
    // V2 read-only is a separate lane, with no enrollment or mutation route.
    enum Lane: Sendable { case legacyV1, enrollmentV2, authenticatedReadV2, credentialRenewalV1, workbenchReadV2 }
    let scope: AxisPinnedRemoteScope
    private let lane: Lane
    private let lock = NSLock()
    private var closed = false
    private var active: AxisPinnedRemoteOperation?

    init(scope: AxisPinnedRemoteScope, lane: Lane = .legacyV1) { self.scope = scope; self.lane = lane }

    private enum Route { case publicRead, pair, approver, pairV2, bindLegacyV2, renewalProof }
    private func route(_ method: String, _ path: String) -> Route? {
        if method == "GET" && ["/api/health", "/api/remote/identity"].contains(path) { return .publicRead }
        if lane == .credentialRenewalV1 {
            if method == "POST" && ["/api/remote/renewal/challenge-v1", "/api/remote/renewal/complete-v1"].contains(path) { return .renewalProof }
            if method == "GET" && path == "/api/remote/credential-v1" { return .approver }
            return nil
        }
        if lane == .workbenchReadV2 {
            if method == "GET" && (path == "/api/remote/credential-v1" ||
               axisExactMatch(#"/api/state(?:\?sessionId=[a-zA-Z0-9-]{1,128})?"#, path) || axisRemoteHistoryPath(path)) {return .approver}
            return nil
        }
        if lane == .authenticatedReadV2 {
            if method == "GET" && axisExactMatch(#"/api/state(?:\?sessionId=[a-zA-Z0-9-]{1,128})?"#, path) { return .approver }
            return nil
        }
        if lane == .enrollmentV2 {
            if method == "POST" && path == "/api/remote/pair-v2" { return .pairV2 }
            if method == "POST" && path == "/api/remote/bind-legacy-v2" { return .bindLegacyV2 }
            return nil
        }
        if method == "POST" && path == "/api/remote/pair" { return .pair }
        if method == "GET" && (axisExactMatch(#"/api/state(?:\?sessionId=[a-zA-Z0-9-]{1,128})?"#, path) ||
            axisRemoteHistoryPath(path)) {
            return .approver
        }
        if method == "POST" && (path == "/api/recovery/lookup" ||
            axisExactMatch("/api/sessions/[a-zA-Z0-9-]{1,128}/messages", path) ||
            axisExactMatch("/api/actions/[a-zA-Z0-9-]{1,128}/decisions", path)) {
            return .approver
        }
        return nil
    }

    private func canonicalBearer(_ value: String) -> Bool {
        guard axisExactMatch("[A-Za-z0-9_-]{43}", value),
              let bytes = Data(base64Encoded: value.replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/") + "="), bytes.count == 32
        else { return false }
        return bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") == value
    }

    private func makeRequest(method: String, path: String, body: Data?, bearer: String?,
                             timeout: TimeInterval) throws -> URLRequest {
        guard timeout.isFinite, timeout > 0, timeout <= 30, let route = route(method, path),
              let url = URL(string: scope.endpoint + path), url.scheme == "https",
              url.host == scope.host, url.port == scope.port,
              url.absoluteString == scope.endpoint + path
        else { throw AxisPinnedRemoteError.invalidInput }
        switch route {
        case .publicRead, .pair, .pairV2, .renewalProof:
            guard bearer == nil else { throw AxisPinnedRemoteError.invalidInput }
        case .approver, .bindLegacyV2:
            guard let bearer, canonicalBearer(bearer) else { throw AxisPinnedRemoteError.invalidInput }
        }
        // Keep the exact serialized bytes; do not re-encode or allow caller
        // mutation during the trust challenge. Copy even externally-backed Data.
        let frozen: Data?
        if method == "POST" {
            guard let body, !body.isEmpty, body.count <= 16 * 1024 else {
                throw AxisPinnedRemoteError.invalidInput
            }
            let copy = Data(Array(body))
            guard let decoded = try? JSONSerialization.jsonObject(with: copy),
                  decoded is [String: Any]
            else { throw AxisPinnedRemoteError.invalidInput }
            frozen = copy
        } else {
            guard body == nil else { throw AxisPinnedRemoteError.invalidInput }
            frozen = nil
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        request.setValue("close", forHTTPHeaderField: "Connection")
        if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        if bearer != nil || route == .pairV2 || route == .renewalProof {
            request.setValue(scope.journalId, forHTTPHeaderField: "X-Axis-Journal-Id")
        }
        if let frozen {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue(String(frozen.count), forHTTPHeaderField: "Content-Length")
            request.httpBodyStream = InputStream(data: frozen)
        }
        return request
    }

    private func reserve(_ operation: AxisPinnedRemoteOperation) throws {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { throw AxisPinnedRemoteError.closed }
        guard active == nil else { throw AxisPinnedRemoteError.busy }
        active = operation
    }

    private func release(_ operation: AxisPinnedRemoteOperation) {
        lock.lock(); defer { lock.unlock() }
        if active === operation { active = nil }
    }

    func request(method: String, path: String, body: Data? = nil, bearer: String? = nil,
                 timeout: TimeInterval = 7) async throws -> AxisPinnedRemoteResponse {
        let request = try makeRequest(method: method, path: path, body: body, bearer: bearer, timeout: timeout)
        let operation = AxisPinnedRemoteOperation(scope: scope, request: request, timeout: timeout)
        try reserve(operation)
        defer { release(operation) }
        return try await withTaskCancellationHandler(operation: {
            try await withCheckedThrowingContinuation { operation.start($0) }
        }, onCancel: { operation.cancel(.cancelled) })
    }

    func close() {
        lock.lock()
        closed = true
        let operation = active
        lock.unlock()
        operation?.cancel(.closed)
    }
}

private final class AxisPinnedRemoteOperation: NSObject, URLSessionDataDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private let scope: AxisPinnedRemoteScope
    private let request: URLRequest
    private let timeout: TimeInterval
    private let lock = NSLock()
    private var outcome: Result<AxisPinnedRemoteResponse, Error>?
    private var continuation: CheckedContinuation<AxisPinnedRemoteResponse, Error>?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var timer: DispatchSourceTimer?
    private var trusted = false
    private var status: Int?
    private var bytes = Data()
    private static let maxResponse = 1024 * 1024

    init(scope: AxisPinnedRemoteScope, request: URLRequest, timeout: TimeInterval) {
        self.scope = scope; self.request = request; self.timeout = timeout
    }

    func start(_ continuation: CheckedContinuation<AxisPinnedRemoteResponse, Error>) {
        lock.lock()
        if let outcome {
            lock.unlock()
            continuation.resume(with: outcome)
            return
        }
        // All mutable configuration is scoped to this one task/session.
        self.continuation = continuation
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.httpMaximumConnectionsPerHost = 1
        // A first iOS local-network permission prompt can precede usable
        // connectivity. Only public, side-effect-free identity/health GETs
        // may wait for it, within the existing operation deadline. Never
        // wait/replay a pairing or other mutation for connectivity.
        config.waitsForConnectivity = request.httpMethod == "GET" &&
            ["/api/remote/identity", "/api/health"].contains(request.url?.path ?? "")
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout
        config.tlsMinimumSupportedProtocolVersion = .TLSv12
        // Explicit direct configuration, including no PAC or discovery.
        // Test actual proxy routing independently; never change system settings.
        config.connectionProxyDictionary = [
            "HTTPEnable": 0, "HTTPSEnable": 0, "SOCKSEnable": 0,
            "ProxyAutoConfigEnable": 0, "ProxyAutoDiscoveryEnable": 0,
        ]
        if #available(macOS 14.0, iOS 17.0, *) { config.proxyConfigurations = [] }
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        let session = URLSession(configuration: config, delegate: self, delegateQueue: queue)
        let task = session.dataTask(with: request)
        self.session = session; self.task = task
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + timeout)
        timer.setEventHandler { [weak self] in self?.cancel(.deadline) }
        self.timer = timer
        timer.resume()
        lock.unlock()
        task.resume() // cancel-before-resume on a suspended task cannot dispatch
    }

    func cancel(_ error: AxisPinnedRemoteError) { finish(.failure(error)) }

    private func finish(_ result: Result<AxisPinnedRemoteResponse, Error>) {
        lock.lock()
        guard outcome == nil else { lock.unlock(); return }
        outcome = result
        let continuation = self.continuation
        let timer = self.timer
        let task = self.task
        let session = self.session
        self.continuation = nil; self.timer = nil; self.task = nil; self.session = nil
        bytes.removeAll(keepingCapacity: false)
        lock.unlock()
        timer?.cancel()
        task?.cancel()
        session?.invalidateAndCancel()
        continuation?.resume(with: result)
    }

    private func validateTrust(_ space: URLProtectionSpace) -> SecTrust? {
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              !space.isProxy(), space.host == scope.host, space.port == scope.port,
              space.protocol == "https", let trust = space.serverTrust
        else { return nil }
        // Trust chain construction is not allowed to contact another server.
        guard SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess,
              let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first
        else { return nil }
        let der = SecCertificateCopyData(leaf) as Data
        let digest = SHA256.hash(data: der)
        let pin = digest.map { String(format: "%02x", $0) }.joined()
        let difference = zip(pin.utf8, scope.tlsFingerprint.utf8)
            .reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) }
        let now = Date()
        guard pin.count == scope.tlsFingerprint.count, difference == 0,
              AxisPinnedRemoteDER.allows(der, host: scope.host, now: now)
        else { return nil }
        let policy = SecPolicyCreateSSL(true, scope.host as CFString)
        // Clear any trust exception cookie inherited from the challenge.
        // The nil-clearing API's return is not a trust result.
        _ = SecTrustSetExceptions(trust, nil)
        guard SecTrustSetVerifyDate(trust, now as CFDate) == errSecSuccess,
              SecTrustSetPolicies(trust, policy) == errSecSuccess,
              SecTrustSetAnchorCertificates(trust, [leaf] as CFArray) == errSecSuccess,
              SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess,
              SecTrustEvaluateWithError(trust, nil)
        else { return nil }
        return trust
    }

    private func challenge(_ challenge: URLAuthenticationChallenge,
                           completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        lock.lock()
        let allowed = outcome == nil && !trusted
        lock.unlock()
        guard allowed, challenge.previousFailureCount == 0,
              let trust = validateTrust(challenge.protectionSpace)
        else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            cancel(.trustDenied)
            return
        }
        lock.lock()
        let live = outcome == nil && !trusted
        if live { trusted = true }
        lock.unlock()
        guard live else { completionHandler(.cancelAuthenticationChallenge, nil); return }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        self.challenge(challenge, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        self.challenge(challenge, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
        cancel(.redirectDenied)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    needNewBodyStream completionHandler: @escaping (InputStream?) -> Void) {
        completionHandler(nil)
        cancel(.requestDenied)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.lock()
        let live = outcome == nil, verified = trusted
        lock.unlock()
        guard live, verified, let response = response as? HTTPURLResponse,
              response.url == request.url, !(300..<400).contains(response.statusCode),
              response.mimeType?.lowercased() == "application/json",
              response.expectedContentLength <= Int64(Self.maxResponse),
              response.value(forHTTPHeaderField: "Content-Encoding").map({ $0.lowercased() == "identity" }) ?? true
        else {
            completionHandler(.cancel)
            cancel(verified ? .responseDenied : .trustDenied)
            return
        }
        lock.lock()
        let stillLive = outcome == nil
        if stillLive { status = response.statusCode }
        lock.unlock()
        completionHandler(stillLive ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        guard outcome == nil else { lock.unlock(); return }
        guard bytes.count <= Self.maxResponse - data.count else {
            lock.unlock(); cancel(.responseDenied); return
        }
        bytes.append(data)
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        // A proxy or additional network transaction is never silently treated
        // as a successful remote operation. This is detection, not proof that
        // CFNetwork disabled proxy/retry before sending; fixture tests are the gate.
        let network = metrics.transactionMetrics.filter { $0.resourceFetchType == .networkLoad }
        if network.count > 1 || network.contains(where: { $0.isProxyConnection || $0.isReusedConnection }) {
            cancel(.requestDenied)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { cancel(.urlLoadingFailure(error)); return }
        lock.lock()
        let status = self.status
        let data = bytes
        let verified = trusted
        lock.unlock()
        guard verified, let status else { cancel(.responseDenied); return }
        guard let decoded = try? JSONSerialization.jsonObject(with: data), decoded is [String: Any]
        else { cancel(.responseDenied); return }
        finish(.success(AxisPinnedRemoteResponse(status: status, body: data)))
    }
}
