// Raw native transport bridge only. Registering/opening it does not start a
// network connection; identity/actor verification remains in the Dart session
// layer before it may submit any secret. No Keychain, outbox or UI access.
import Foundation
import CoreFoundation
#if !AXIS_REMOTE_CHANNEL_TEST
import Flutter
#endif

enum AxisRemoteChannelError: String, Error, Equatable {
    case invalidInput = "invalid_input"
    case busy
    case staleHandle = "stale_handle"
    case closed, cancelled, deadline
    case trustDenied = "trust_denied"
    case redirectDenied = "redirect_denied"
    case requestDenied = "request_denied"
    case responseDenied = "response_denied"
    case networkDenied = "network_denied"

    static func redacted(_ error: Error) -> Self {
        if let channel = error as? Self { return channel }
        guard let transport = error as? AxisPinnedRemoteError else { return .requestDenied }
        switch transport {
        case .invalidInput: return .invalidInput
        case .busy: return .busy
        case .closed: return .closed
        case .cancelled: return .cancelled
        case .deadline: return .deadline
        case .trustDenied: return .trustDenied
        case .redirectDenied: return .redirectDenied
        case .requestDenied: return .requestDenied
        case .responseDenied: return .responseDenied
        case .networkDenied: return .networkDenied
        }
    }
}

/// Exact platform-message schema, separately testable without Flutter or I/O.
/// The production adapter accepts only Flutter Uint8List (not an NSArray,
/// Int32List, generic Data, or arbitrary string) as the typed-byte argument.
enum AxisRemoteChannelSchema {
    struct Request: Sendable {
        let handle: String
        let method: String
        let path: String
        let body: Data?
        let bearer: String?
        let timeoutMs: Int
    }

    private static func exact(_ value: Any?, _ keys: Set<String>) throws -> [String: Any] {
        guard let map = value as? [String: Any], Set(map.keys) == keys else {
            throw AxisRemoteChannelError.invalidInput
        }
        return map
    }

    private static func match(_ pattern: String, _ value: String) -> Bool {
        let full = NSRange(value.startIndex..., in: value)
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: value, range: full)
        else { return false }
        return match.range == full
    }

    private static func canonicalHandle(_ value: Any?) throws -> String {
        guard let text = value as? String, text.utf8.count == 36,
              let uuid = UUID(uuidString: text), uuid.uuidString.lowercased() == text
        else { throw AxisRemoteChannelError.invalidInput }
        return text
    }

    private static func integer(_ value: Any?) throws -> Int {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(String(cString: number.objCType)),
              (1...30000).contains(number.int64Value)
        else { throw AxisRemoteChannelError.invalidInput }
        return number.intValue
    }

    private static func canonicalBearer(_ value: String) -> Bool {
        guard match("[A-Za-z0-9_-]{43}", value),
              let bytes = Data(base64Encoded: value.replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/") + "="),
              bytes.count == 32
        else { return false }
        return bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") == value
    }

    static func open(_ value: Any?) throws -> AxisPinnedRemoteScope {
        let map = try exact(value, ["scope"])
        let scope = try exact(map["scope"], ["endpoint", "tlsFingerprint", "runtimeId", "journalId"])
        guard let endpoint = scope["endpoint"] as? String,
              let tlsFingerprint = scope["tlsFingerprint"] as? String,
              let runtimeId = scope["runtimeId"] as? String,
              let journalId = scope["journalId"] as? String
        else { throw AxisRemoteChannelError.invalidInput }
        do {
            // No test-loopback option is exposed on this production channel.
            return try AxisPinnedRemoteScope(endpoint: endpoint, tlsFingerprint: tlsFingerprint,
                                             runtimeId: runtimeId, journalId: journalId)
        } catch { throw AxisRemoteChannelError.invalidInput }
    }

    static func close(_ value: Any?) throws -> String {
        try canonicalHandle(exact(value, ["handle"])["handle"])
    }

    static func request(_ value: Any?, bytes: (Any) -> Data?) throws -> Request {
        let map = try exact(value, ["handle", "method", "path", "body", "bearer", "timeoutMs"])
        let handle = try canonicalHandle(map["handle"])
        let timeoutMs = try integer(map["timeoutMs"])
        guard let method = map["method"] as? String, let path = map["path"] as? String,
              path.utf8.count <= 256, let rawBody = map["body"], let rawBearer = map["bearer"]
        else { throw AxisRemoteChannelError.invalidInput }

        let body: Data?
        if method == "GET" {
            guard rawBody is NSNull else { throw AxisRemoteChannelError.invalidInput }
            body = nil
        } else if method == "POST" {
            guard let typed = bytes(rawBody), !typed.isEmpty, typed.count <= 16 * 1024 else {
                throw AxisRemoteChannelError.invalidInput
            }
            let frozen = Data(Array(typed)) // not externally mutable after acceptance
            guard let json = try? JSONSerialization.jsonObject(with: frozen), json is [String: Any] else {
                throw AxisRemoteChannelError.invalidInput
            }
            body = frozen
        } else { throw AxisRemoteChannelError.invalidInput }

        let bearer: String?
        if (method == "GET" && ["/api/health", "/api/remote/identity"].contains(path)) ||
            (method == "POST" && path == "/api/remote/pair") {
            guard rawBearer is NSNull else { throw AxisRemoteChannelError.invalidInput }
            bearer = nil
        } else if (method == "GET" && (match(#"/api/state(?:\?sessionId=[a-zA-Z0-9-]{1,128})?"#, path) ||
            axisRemoteHistoryPath(path))) ||
            (method == "POST" &&
             (path == "/api/recovery/lookup" ||
              match("/api/sessions/[a-zA-Z0-9-]{1,128}/messages", path) ||
              match("/api/actions/[a-zA-Z0-9-]{1,128}/decisions", path))) {
            guard let token = rawBearer as? String, canonicalBearer(token) else {
                throw AxisRemoteChannelError.invalidInput
            }
            bearer = token
        } else { throw AxisRemoteChannelError.invalidInput }
        return Request(handle: handle, method: method, path: path, body: body, bearer: bearer, timeoutMs: timeoutMs)
    }
}

protocol AxisRemoteChannelTransporting: AnyObject, Sendable {
    func request(method: String, path: String, body: Data?, bearer: String?,
                 timeout: TimeInterval) async throws -> AxisPinnedRemoteResponse
    func close()
}
extension AxisPinnedRemoteTransport: AxisRemoteChannelTransporting {}

/// All handle and callback ownership is serialized on the main actor. Each
/// request is identified by both its current opaque scope handle and a unique
/// in-flight epoch. Cancellation detaches ownership BEFORE touching transport;
/// old handles and late native success/failure can never update a new scope.
@MainActor
final class AxisRemoteChannelSession {
    typealias Completion = (Result<AxisPinnedRemoteResponse, AxisRemoteChannelError>) -> Void
    private struct Flight {
        let epoch: UUID
        let completion: Completion
        var task: Task<Void, Never>?
    }
    private struct Active {
        let handle: String
        let transport: any AxisRemoteChannelTransporting
        var flight: Flight?
    }

    private let factory: (AxisPinnedRemoteScope) -> any AxisRemoteChannelTransporting
    private var active: Active?
    private var disposed = false

    init(factory: @escaping (AxisPinnedRemoteScope) -> any AxisRemoteChannelTransporting = {
        AxisPinnedRemoteTransport(scope: $0)
    }) { self.factory = factory }

    func open(_ scope: AxisPinnedRemoteScope) throws -> String {
        guard !disposed else { throw AxisRemoteChannelError.closed }
        guard active == nil else { throw AxisRemoteChannelError.busy }
        let handle = UUID().uuidString.lowercased()
        active = Active(handle: handle, transport: factory(scope), flight: nil)
        return handle
    }

    func request(_ input: AxisRemoteChannelSchema.Request, completion: @escaping Completion) {
        guard !disposed else { completion(.failure(.closed)); return }
        guard let current = active, current.handle == input.handle else {
            completion(.failure(.staleHandle)); return
        }
        guard current.flight == nil else { completion(.failure(.busy)); return }

        let epoch = UUID()
        active?.flight = Flight(epoch: epoch, completion: completion, task: nil)
        let task = Task { [self, transport = current.transport] in
            let result: Result<AxisPinnedRemoteResponse, AxisRemoteChannelError>
            do {
                try Task.checkCancellation()
                result = .success(try await transport.request(
                    method: input.method, path: input.path, body: input.body, bearer: input.bearer,
                    timeout: TimeInterval(input.timeoutMs) / 1000))
            } catch is CancellationError {
                result = .failure(.cancelled)
            } catch {
                result = .failure(AxisRemoteChannelError.redacted(error))
            }
            finish(handle: input.handle, epoch: epoch, result: result)
        }
        active?.flight?.task = task
    }

    private func finish(handle: String, epoch: UUID,
                        result: Result<AxisPinnedRemoteResponse, AxisRemoteChannelError>) {
        guard active?.handle == handle, let flight = active?.flight, flight.epoch == epoch else { return }
        active?.flight = nil
        flight.completion(result)
    }

    func close(_ handle: String) throws {
        guard !disposed else { throw AxisRemoteChannelError.closed }
        guard let current = active, current.handle == handle else { throw AxisRemoteChannelError.staleHandle }
        detach(current)
    }

    func shutdown() {
        disposed = true
        if let current = active { detach(current) }
    }

    private func detach(_ current: Active) {
        active = nil
        // Transport.close cancels the task/session immediately, including a
        // pending TLS handshake. If the Swift task has not yet run, its own
        // cancellation check and closed transport deny later dispatch.
        current.transport.close()
        current.flight?.task?.cancel()
        current.flight?.completion(.failure(.closed))
    }
}

#if !AXIS_REMOTE_CHANNEL_TEST
@MainActor
final class AxisRemoteTransportChannel {
    private let channel: FlutterMethodChannel
    private let session = AxisRemoteChannelSession()

    init(messenger: FlutterBinaryMessenger) {
        channel = FlutterMethodChannel(name: "axis/remote-transport", binaryMessenger: messenger)
        channel.setMethodCallHandler { [weak self] call, reply in
            // Flutter's default method channel runs on the platform thread.
            // Serialize explicitly to the main queue even if a future engine
            // hands this callback to a different thread.
            DispatchQueue.main.async {
                guard let self else {
                    reply(Self.error(.closed)); return
                }
                self.handle(call, reply: reply)
            }
        }
    }

    func dispose() {
        channel.setMethodCallHandler(nil)
        session.shutdown()
    }

    private static func error(_ error: AxisRemoteChannelError) -> FlutterError {
        FlutterError(code: error.rawValue, message: nil, details: nil)
    }

    private func handle(_ call: FlutterMethodCall, reply: @escaping FlutterResult) {
        do {
            switch call.method {
            case "open":
                let scope = try AxisRemoteChannelSchema.open(call.arguments)
                reply(["handle": try session.open(scope)])
            case "request":
                let input = try AxisRemoteChannelSchema.request(call.arguments) { value in
                    guard let typed = value as? FlutterStandardTypedData, typed.type == .uInt8 else { return nil }
                    return typed.data
                }
                session.request(input) { result in
                    switch result {
                    case .success(let response):
                        reply(["status": response.status, "body": FlutterStandardTypedData(bytes: response.body)])
                    case .failure(let error):
                        reply(Self.error(error))
                    }
                }
            case "close":
                try session.close(AxisRemoteChannelSchema.close(call.arguments))
                reply(nil)
            default:
                reply(Self.error(.invalidInput))
            }
        } catch {
            reply(Self.error(AxisRemoteChannelError.redacted(error)))
        }
    }
}
#endif
