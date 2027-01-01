// Isolated pure schema and lifecycle test. Fake transport never opens a
// socket, reads a token or reaches an actual Flutter engine/user device.
import Foundation

enum ChannelFixtureError: Error { case failure(String), sensitiveSyntheticError }

private func check(_ condition: @autoclosure () -> Bool, _ label: String) throws {
    guard condition() else { throw ChannelFixtureError.failure(label) }
}
private func refused(_ expected: AxisRemoteChannelError, _ label: String,
                     _ body: () throws -> Void) throws {
    do { try body() }
    catch let error as AxisRemoteChannelError {
        try check(error == expected, label); return
    }
    throw ChannelFixtureError.failure(label)
}

private struct FakeTypedBytes { let bytes: Data }
private func decodeBytes(_ value: Any) -> Data? { (value as? FakeTypedBytes)?.bytes }

private let privateScope: [String: Any] = [
    "endpoint": "https://192.168.25.9:8789",
    "tlsFingerprint": String(repeating: "a", count: 64),
    "runtimeId": String(repeating: "b", count: 64),
    "journalId": String(repeating: "c", count: 64),
]
private let fixedHandle = "01234567-89ab-4cde-8fab-0123456789ab"
private let syntheticBearer = String(repeating: "A", count: 43)

private func publicRead(_ handle: String = fixedHandle) -> [String: Any] {
    ["handle": handle, "method": "GET", "path": "/api/remote/identity",
     "body": NSNull(), "bearer": NSNull(), "timeoutMs": NSNumber(value: Int32(1000))]
}

private func input(_ handle: String) throws -> AxisRemoteChannelSchema.Request {
    try AxisRemoteChannelSchema.request(publicRead(handle), bytes: decodeBytes)
}

private final class FakeTransport: AxisRemoteChannelTransporting, @unchecked Sendable {
    private let lock = NSLock()
    private var pending = [CheckedContinuation<AxisPinnedRemoteResponse, Error>]()
    private var sends = 0
    private var closes = 0
    var callCount: Int { lock.lock(); defer { lock.unlock() }; return sends }
    var closeCount: Int { lock.lock(); defer { lock.unlock() }; return closes }
    func request(method: String, path: String, body: Data?, bearer: String?,
                 timeout: TimeInterval) async throws -> AxisPinnedRemoteResponse {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock(); defer { lock.unlock() }
            sends += 1
            pending.append(continuation)
        }
    }
    func close() {
        lock.lock(); defer { lock.unlock() }
        closes += 1
        // Intentionally leave the fake continuation pending; the test will
        // resolve it late to model a callback racing cancellation.
    }
    func resolve(_ outcome: Result<AxisPinnedRemoteResponse, Error>) throws {
        lock.lock()
        guard !pending.isEmpty else {
            lock.unlock(); throw ChannelFixtureError.failure("fake pending")
        }
        let continuation = pending.removeFirst()
        lock.unlock()
        continuation.resume(with: outcome)
    }
}

@main
struct NativeRemoteChannelTest {
    static func schema() throws {
        let scope = try AxisRemoteChannelSchema.open(["scope": privateScope])
        try check(scope.endpoint == privateScope["endpoint"] as? String, "scope decoded")
        for endpoint in ["http://192.168.25.9:8789", "https://127.0.0.1:8789",
                         "https://8.8.8.8:8789", "https://192.168.025.9:8789",
                         "https://192.168.25.9:8789/", "https://192.168.25.9:8789#x"] {
            var bad = privateScope; bad["endpoint"] = endpoint
            try refused(.invalidInput, "endpoint restriction") {
                _ = try AxisRemoteChannelSchema.open(["scope": bad])
            }
        }
        for bad: Any in [NSNull(), ["scope": privateScope, "extra": 1],
                         ["scope": ["endpoint": "https://192.168.25.9:8789"]],
                         ["scope": privateScope.merging(["runtimeId": "UPPER"], uniquingKeysWith: { _, new in new })]] {
            try refused(.invalidInput, "scope shape") { _ = try AxisRemoteChannelSchema.open(bad) }
        }
        let checkedHandle = try AxisRemoteChannelSchema.close(["handle": fixedHandle])
        try check(checkedHandle == fixedHandle, "canonical handle")
        let badHandles: [[String: Any]] = [["handle": fixedHandle.uppercased()], ["handle": "x"],
                         ["handle": fixedHandle, "extra": 1], ["handle": NSNull()]]
        for bad in badHandles {
            try refused(.invalidInput, "bad handle") { _ = try AxisRemoteChannelSchema.close(bad) }
        }

        let valid = try input(fixedHandle)
        try check(valid.timeoutMs == 1000 && valid.body == nil && valid.bearer == nil, "public read")
        for timeout in [NSNumber(value: true), NSNumber(value: 0), NSNumber(value: -1),
                        NSNumber(value: 30001), NSNumber(value: 1000.0), NSNumber(value: 1.5),
                        NSNumber(value: Float(1.0)), NSNumber(value: UInt64.max), NSNumber(value: Double.nan)] {
            var bad = publicRead(); bad["timeoutMs"] = timeout
            try refused(.invalidInput, "integer exact timeout") {
                _ = try AxisRemoteChannelSchema.request(bad, bytes: decodeBytes)
            }
        }
        for timeout in [NSNumber(value: Int32(1)), NSNumber(value: Int64(30000))] {
            var good = publicRead(); good["timeoutMs"] = timeout
            let result = try AxisRemoteChannelSchema.request(good, bytes: decodeBytes)
            try check(result.timeoutMs == timeout.intValue, "timeout boundary")
        }
        for missing in ["handle", "method", "path", "body", "bearer", "timeoutMs"] {
            var bad = publicRead(); bad.removeValue(forKey: missing)
            try refused(.invalidInput, "all keys required including null") {
                _ = try AxisRemoteChannelSchema.request(bad, bytes: decodeBytes)
            }
        }
        var bad = publicRead(); bad["extra"] = 1
        try refused(.invalidInput, "unknown key") { _ = try AxisRemoteChannelSchema.request(bad, bytes: decodeBytes) }
        for path in ["https://192.168.25.9:8789/api/state", "/api/host/stop",
                     "/api/devices", "/api/state?sessionId=abc&other=1",
                     "/api/state?sessionId=%41", "/api/remote/identity\n"] {
            var bad = publicRead(); bad["path"] = path
            try refused(.invalidInput, "route restriction") {
                _ = try AxisRemoteChannelSchema.request(bad, bytes: decodeBytes)
            }
        }
        bad = publicRead(); bad["bearer"] = syntheticBearer
        try refused(.invalidInput, "no bearer public") { _ = try AxisRemoteChannelSchema.request(bad, bytes: decodeBytes) }
        var getState = publicRead(); getState["path"] = "/api/state?sessionId=a-1"; getState["bearer"] = syntheticBearer
        let state = try AxisRemoteChannelSchema.request(getState, bytes: decodeBytes)
        try check(state.bearer == syntheticBearer, "approver state allowed")
        for bearer: Any in [NSNull(), "", String(repeating: "A", count: 42) + "B", syntheticBearer + "="] {
            var bad = getState; bad["bearer"] = bearer
            try refused(.invalidInput, "canonical bearer only") {
                _ = try AxisRemoteChannelSchema.request(bad, bytes: decodeBytes)
            }
        }

        let firstHistory = "/api/sessions/a/history?beforeSeq=1&limit=1"
        let lastHistory = "/api/sessions/" + String(repeating: "a", count: 128) + "/history?beforeSeq=9007199254740991&limit=50"
        let validHistory = [firstHistory, lastHistory] + (1...50).map {
            "/api/sessions/a/history?beforeSeq=1&limit=\($0)"
        }
        for path in validHistory {
            var good = getState; good["path"] = path
            let history = try AxisRemoteChannelSchema.request(good, bytes: decodeBytes)
            try check(history.method == "GET" && history.path == path &&
                      history.body == nil && history.bearer == syntheticBearer, "history exact input")
        }
        let badHistory = [
            "/api/sessions/a/history",
            "/api/sessions/a/history?limit=1&beforeSeq=1",
            "/api/sessions/a/history?beforeSeq=0&limit=1",
            "/api/sessions/a/history?beforeSeq=01&limit=1",
            "/api/sessions/a/history?beforeSeq=9007199254740992&limit=1",
            "/api/sessions/a/history?beforeSeq=999999999999999999999&limit=1",
            "/api/sessions/a/history?beforeSeq=-1&limit=1",
            "/api/sessions/a/history?beforeSeq=1.0&limit=1",
            "/api/sessions/a/history?beforeSeq=1e1&limit=1",
            "/api/sessions/a/history?beforeSeq=%31&limit=1",
            "/api/sessions/a/history?beforeSeq=1&limit=0",
            "/api/sessions/a/history?beforeSeq=1&limit=01",
            "/api/sessions/a/history?beforeSeq=1&limit=51",
            firstHistory + "&limit=2", firstHistory + "&beforeSeq=2", firstHistory + "#x",
            firstHistory + "\n",
            "/api/sessions/%61/history?beforeSeq=1&limit=1",
            "/api/sessions/a_a/history?beforeSeq=1&limit=1",
            "/api/sessions//history?beforeSeq=1&limit=1",
            "/api/sessions/" + String(repeating: "a", count: 129) + "/history?beforeSeq=1&limit=1",
        ]
        for path in badHistory {
            var bad = getState; bad["path"] = path
            try refused(.invalidInput, "malformed history path") {
                _ = try AxisRemoteChannelSchema.request(bad, bytes: decodeBytes)
            }
        }
        var history = getState; history["path"] = firstHistory
        for value: Any in [NSNull(), "invalid"] {
            var bad = history; bad["bearer"] = value
            try refused(.invalidInput, "history requires canonical bearer") {
                _ = try AxisRemoteChannelSchema.request(bad, bytes: decodeBytes)
            }
        }
        history["body"] = FakeTypedBytes(bytes: Data("{}".utf8))
        try refused(.invalidInput, "history GET must not have body") {
            _ = try AxisRemoteChannelSchema.request(history, bytes: decodeBytes)
        }
        history["method"] = "POST"
        try refused(.invalidInput, "history POST denied") {
            _ = try AxisRemoteChannelSchema.request(history, bytes: decodeBytes)
        }

        let original = Data("{\"x\":1}".utf8)
        var post = publicRead()
        post["method"] = "POST"; post["path"] = "/api/remote/pair"
        post["body"] = FakeTypedBytes(bytes: original)
        let pair = try AxisRemoteChannelSchema.request(post, bytes: decodeBytes)
        try check(pair.body == original && pair.bearer == nil, "exact serialized bytes")
        for value: Any in [NSNull(), original, [1,2,3], "{}", FakeTypedBytes(bytes: Data()),
                           FakeTypedBytes(bytes: Data("[]".utf8)),
                           FakeTypedBytes(bytes: Data(repeating: 65, count: 16385))] {
            var bad = post; bad["body"] = value
            try refused(.invalidInput, "typed bounded JSON object only") {
                _ = try AxisRemoteChannelSchema.request(bad, bytes: decodeBytes)
            }
        }
        post["path"] = "/api/actions/a-1/decisions"; post["bearer"] = syntheticBearer
        let decision = try AxisRemoteChannelSchema.request(post, bytes: decodeBytes)
        try check(decision.body == original && decision.bearer == syntheticBearer, "decision route")

        // Treat externally backed NSData as mutable in the caller; accepted
        // intent must be an independent copy.
        let mutable = NSMutableData(data: original)
        post["body"] = FakeTypedBytes(bytes: Data(referencing: mutable))
        let frozen = try AxisRemoteChannelSchema.request(post, bytes: decodeBytes)
        mutable.replaceBytes(in: NSRange(location: 0, length: 1), withBytes: [UInt8(0)])
        try check(frozen.body == original, "frozen body")
        print("Exact native channel scope/handle/method/typed body/bearer/integer schema: PASS")
    }

    @MainActor
    static func wait(_ label: String, condition: () -> Bool) async throws {
        for _ in 0..<500 {
            if condition() { return }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        throw ChannelFixtureError.failure(label)
    }

    @MainActor
    static func lifecycle() async throws {
        let scope = try AxisRemoteChannelSchema.open(["scope": privateScope])
        var made = [FakeTransport]()
        let session = AxisRemoteChannelSession { _ in
            let fake = FakeTransport(); made.append(fake); return fake
        }
        let first = try session.open(scope)
        try check(UUID(uuidString: first)?.uuidString.lowercased() == first, "random canonical scope handle")
        try refused(.busy, "single active scope") { _ = try session.open(scope) }
        try check(made.count == 1 && made[0].callCount == 0, "open creates no requests")

        var firstResults = [Result<AxisPinnedRemoteResponse, AxisRemoteChannelError>]()
        session.request(try input(first)) { firstResults.append($0) }
        try await wait("first fake begins") { made[0].callCount == 1 }
        var busyResults = [AxisRemoteChannelError]()
        session.request(try input(first)) { if case .failure(let e) = $0 { busyResults.append(e) } }
        try check(busyResults == [.busy], "one flight")
        try refused(.staleHandle, "unrelated close") { try session.close(fixedHandle) }
        try session.close(first)
        try check(made[0].closeCount == 1 && firstResults.count == 1, "close cancels once")
        if case .failure(.closed) = firstResults[0] {} else { throw ChannelFixtureError.failure("closed response") }
        try refused(.staleHandle, "repeated close stale") { try session.close(first) }
        var stale = [AxisRemoteChannelError]()
        session.request(try input(first)) { if case .failure(let e) = $0 { stale.append(e) } }
        try check(stale == [.staleHandle], "old request stale")

        for code in [URLError.notConnectedToInternet, .networkConnectionLost, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed] {
            try check(AxisPinnedRemoteError.urlLoadingFailure(URLError(code)) == .networkDenied, "explicit connection error")
        }
        try check(AxisPinnedRemoteError.urlLoadingFailure(URLError(.timedOut)) == .deadline, "explicit timeout")
        for code in [URLError.secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
                     .clientCertificateRejected] {
            try check(AxisPinnedRemoteError.urlLoadingFailure(URLError(code)) == .trustDenied, "TLS errors never transient")
        }
        for code in [URLError.unknown, .badServerResponse, .httpTooManyRedirects, .userAuthenticationRequired] {
            try check(AxisPinnedRemoteError.urlLoadingFailure(URLError(code)) == .requestDenied, "unknown/protocol error not transient")
        }
        try check(AxisPinnedRemoteError.urlLoadingFailure(NSError(domain: "synthetic", code: URLError.networkConnectionLost.rawValue)) == .requestDenied, "wrong error domain")
        try check(AxisPinnedRemoteError.urlLoadingFailure(URLError(.cancelled)) == .cancelled, "cancellation not network loss")

        let second = try session.open(scope)
        try check(second != first && made.count == 2, "new scope unique")
        var secondResults = [Result<AxisPinnedRemoteResponse, AxisRemoteChannelError>]()
        session.request(try input(second)) { secondResults.append($0) }
        try await wait("second fake starts") { made[1].callCount == 1 }
        try made[0].resolve(.success(AxisPinnedRemoteResponse(status: 200, body: Data("{}".utf8))))
        try await Task.sleep(nanoseconds: 20_000_000)
        try check(firstResults.count == 1 && secondResults.isEmpty, "late old success ignored")
        let response = AxisPinnedRemoteResponse(status: 409, body: Data("{\"error\":\"unknown\"}".utf8))
        try made[1].resolve(.success(response))
        try await wait("response delivered") { secondResults.count == 1 }
        if case .success(let actual) = secondResults[0] {
            try check(actual.status == 409 && actual.body == response.body, "HTTP status and exact bytes")
        } else { throw ChannelFixtureError.failure("response success") }
        session.request(try input(second)) { secondResults.append($0) }
        try await wait("next flight") { made[1].callCount == 2 }
        try made[1].resolve(.failure(ChannelFixtureError.sensitiveSyntheticError))
        try await wait("redacted error") { secondResults.count == 2 }
        if case .failure(.requestDenied) = secondResults[1] {} else {
            throw ChannelFixtureError.failure("unknown error redacted")
        }

        session.request(try input(second)) { secondResults.append($0) }
        try await wait("shutdown pending") { made[1].callCount == 3 }
        session.shutdown()
        try check(made[1].closeCount == 1 && secondResults.count == 3, "shutdown cancels once")
        if case .failure(.closed) = secondResults[2] {} else { throw ChannelFixtureError.failure("shutdown result") }
        try made[1].resolve(.failure(AxisPinnedRemoteError.deadline))
        try await Task.sleep(nanoseconds: 20_000_000)
        try check(secondResults.count == 3, "late failure ignored")
        try refused(.closed, "disposed cannot reopen") { _ = try session.open(scope) }
        try refused(.closed, "disposed cannot close") { try session.close(second) }

        let earlyFake = FakeTransport()
        let early = AxisRemoteChannelSession { _ in earlyFake }
        let handle = try early.open(scope)
        var earlyResults = [AxisRemoteChannelError]()
        early.request(try input(handle)) { if case .failure(let e) = $0 { earlyResults.append(e) } }
        try early.close(handle) // close before the newly queued Task can run
        try await Task.sleep(nanoseconds: 20_000_000)
        try check(earlyFake.callCount == 0 && earlyFake.closeCount == 1 && earlyResults == [.closed],
                  "close before dispatch denies any start")
        print("Opaque handle, one-flight, cancellation, stale/late callback and shutdown exactly once: PASS")
    }

    @MainActor
    static func main() async throws {
        try schema()
        try await lifecycle()
    }
}
