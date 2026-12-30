// Native adapter for the directory-based, explicitly authorized export.
// Default off unless the signed product configuration AND running task
// entitlements explicitly enable it. No credentials or host identifiers,
// native paths, user text or platform exceptions are ever logged/returned.
import Cocoa
import CoreFoundation
import Security
#if !AXIS_EXPORT_CHANNEL_TEST
import FlutterMacOS
#endif

enum AxisConversationExportAvailability {
    private static let sandbox = "com.apple.security.app-sandbox"
    private static let readWrite = "com.apple.security.files.user-selected.read-write"

    static func exactTrue(_ value: Any?) -> Bool {
        guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return false }
        return n.boolValue
    }

    static func enabled(configuration: Any?, entitlement: (String) -> Any?) -> Bool {
        exactTrue(configuration) && exactTrue(entitlement(sandbox)) && exactTrue(entitlement(readWrite))
    }

    // Read only the two signed task entitlements. Never infer write access
    // from the existing read-only token bookmark, environment variables,
    // an Info.plist flag alone, or an unsigned/debug app configuration.
    static func runningTaskEnabled() -> Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        return enabled(configuration: Bundle.main.object(forInfoDictionaryKey: "AxisConversationExportEnabled")) { key in
            SecTaskCopyValueForEntitlement(task, key as CFString, nil)
        }
    }
}

enum AxisConversationExportChannelFailure: String, Error {
    case unavailable
    case invalid

    static func safeCode(_ error: AxisConversationSaveError) -> String {
        error == .scopeChanged ? "scope_changed" : error.rawValue
    }
}

enum AxisConversationExportCommand {
    case availability
    case select(AxisConversationSaveIntent, english: Bool)
    case commit(handle: String, bytes: Data)
    case cancel(handle: String)
    case cancelAll
    case unsupported

    static func validHandle(_ text: String) -> Bool {
        guard text.utf8.count == 36 else { return false }
        let regex = #"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"#
        guard let range = text.range(of: regex, options: .regularExpression) else { return false }
        return range == text.startIndex..<text.endIndex
    }

    private static func fields(_ args: Any?, keys: Set<String>) throws -> [String: Any] {
        guard let map = args as? [String: Any], Set(map.keys) == keys else {
            throw AxisConversationExportChannelFailure.invalid
        }
        return map
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let n = value as? NSNumber,
              CFGetTypeID(n) == CFNumberGetTypeID(),
              ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(String(cString: n.objCType)),
              (1...Int64(AxisConversationSaveIntent.maxBytes)).contains(n.int64Value),
              n.compare(NSNumber(value: n.int64Value)) == .orderedSame
        else { return nil }
        return Int(n.int64Value)
    }

    private static func boolean(_ value: Any?) -> Bool? {
        guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return nil }
        return n.boolValue
    }

    private static func handle(_ value: Any?) throws -> String {
        guard let text = value as? String, validHandle(text) else {
            throw AxisConversationExportChannelFailure.invalid
        }
        return text
    }

    /// The actual Flutter adapter accepts only FlutterStandardTypedData
    /// with type UInt8. For tests the decoder is a disposable typed fake.
    static func parse(method: String, args: Any?,
                      decodeBytes: (Any) -> Data?) throws -> Self {
        switch method {
        case "availability":
            guard args == nil else { throw AxisConversationExportChannelFailure.invalid }
            return .availability
        case "select":
            let map = try fields(args, keys: ["basename", "digest", "count", "english"])
            guard let basename = map["basename"] as? String,
                  let digest = map["digest"] as? String,
                  let count = integer(map["count"]),
                  let english = boolean(map["english"]) else {
                throw AxisConversationExportChannelFailure.invalid
            }
            return .select(try AxisConversationSaveIntent(digest: digest, count: count, basename: basename),
                           english: english)
        case "commit":
            let map = try fields(args, keys: ["handle", "bytes"])
            let id = try handle(map["handle"])
            guard let raw = map["bytes"], let bytes = decodeBytes(raw),
                  !bytes.isEmpty, bytes.count <= AxisConversationSaveIntent.maxBytes else {
                throw AxisConversationExportChannelFailure.invalid
            }
            return .commit(handle: id, bytes: bytes)
        case "cancel":
            let map = try fields(args, keys: ["handle"])
            return .cancel(handle: try handle(map["handle"]))
        case "cancelAll":
            guard args == nil else { throw AxisConversationExportChannelFailure.invalid }
            return .cancelAll
        default:
            return .unsupported
        }
    }
}

@MainActor
protocol AxisConversationExportSession: AnyObject {
    func select(_ intent: AxisConversationSaveIntent, english: Bool) async throws -> String?
    func commit(_ handle: String, bytes: Data) throws
    func cancel(_ handle: String)
    func cancelAll()
}

// Separate pure dispatch logic from Flutter codec/UI: fake-channel tests
// cannot launch a panel, touch a real user directory, or write a transcript.
@MainActor
final class AxisConversationExportChannelCore {
    private let session: any AxisConversationExportSession
    private let available: () -> Bool
    private let windowReady: () -> Bool
    private let canPresent: () -> Bool
    private var generation: UInt64 = 0

    init(session: any AxisConversationExportSession,
         available: @escaping () -> Bool,
         windowReady: @escaping () -> Bool,
         canPresent: @escaping () -> Bool) {
        self.session = session
        self.available = available
        self.windowReady = windowReady
        self.canPresent = canPresent
    }

    func invalidate() {
        generation &+= 1
        session.cancelAll()
    }

    /// A malformed commit must never leave a live one-use authorization
    /// available for another attempt, even if it cannot be decoded.
    func parse(method: String, args: Any?, decodeBytes: (Any) -> Data?) throws -> AxisConversationExportCommand {
        do { return try AxisConversationExportCommand.parse(method: method, args: args, decodeBytes: decodeBytes) }
        catch {
            if method == "commit" { invalidate() }
            throw error
        }
    }

    /// Returns only exact fixed-schema responses or nil. A possible write
    /// can never be reported as successful when commit throws.
    func execute(_ command: AxisConversationExportCommand) async throws -> [String: Any]? {
        switch command {
        case .availability:
            return ["available": available()]
        case .cancelAll:
            invalidate()
            return nil
        case .cancel(let handle):
            session.cancel(handle)
            return nil
        case .select(let intent, let english):
            guard available() else { throw AxisConversationExportChannelFailure.unavailable }
            guard windowReady(), canPresent() else { throw AxisConversationSaveError.busy }
            let stamp = generation
            let chosen: String?
            do { chosen = try await session.select(intent, english: english) }
            catch AxisConversationSaveError.cancelled {
                guard stamp == generation, available(), windowReady() else {
                    throw AxisConversationSaveError.scopeChanged
                }
                return nil
            }
            guard stamp == generation, available(), windowReady() else {
                if let chosen { session.cancel(chosen) }
                throw AxisConversationSaveError.scopeChanged
            }
            guard let chosen else { return nil }
            guard AxisConversationExportCommand.validHandle(chosen) else {
                invalidate()
                throw AxisConversationExportChannelFailure.invalid
            }
            return ["handle": chosen]
        case .commit(let handle, let bytes):
            guard available(), windowReady(), canPresent() else {
                session.cancel(handle)
                throw AxisConversationSaveError.scopeChanged
            }
            // Dart revalidates the managed host/journal/project/session
            // immediately before this call. No native method accepts scope
            // metadata or bypasses the one-time digest-bound handle.
            try session.commit(handle, bytes: bytes)
            return ["saved": true]
        case .unsupported:
            return nil
        }
    }
}

#if !AXIS_EXPORT_CHANNEL_TEST
@MainActor
private final class AxisConversationExportWindowSession: AxisConversationExportSession {
    private weak var window: NSWindow?
    private let saver = AxisConversationExportDirectorySave()

    init(window: NSWindow) { self.window = window }

    func select(_ intent: AxisConversationSaveIntent, english: Bool) async throws -> String? {
        guard let window else { throw AxisConversationSaveError.scopeChanged }
        return try await saver.select(intent) { name in
            await AxisConversationExportDirectoryPanel.choose(basename: name, english: english, window: window)
        }
    }
    func commit(_ handle: String, bytes: Data) throws { try saver.commit(handle, bytes: bytes) }
    func cancel(_ handle: String) { saver.cancel(handle) }
    func cancelAll() { saver.cancelAll() }
}

/// Owned by MainFlutterWindow. App lifecycle can invalidate a selection
/// even while the asynchronous PowerBox sheet is open; a late result will
/// not acquire a valid handle. No automatic native file activity on startup.
final class AxisConversationExportChannel: NSObject {
    private let channel: FlutterMethodChannel
    private let core: AxisConversationExportChannelCore

    @MainActor
    init(window: NSWindow, messenger: FlutterBinaryMessenger) {
        let session = AxisConversationExportWindowSession(window: window)
        let ready: () -> Bool = { [weak window] in
            guard let window else { return false }
            return NSApp.isActive && window.isVisible && !window.isMiniaturized
        }
        let core = AxisConversationExportChannelCore(
            session: session,
            available: AxisConversationExportAvailability.runningTaskEnabled,
            windowReady: ready,
            canPresent: { [weak window] in ready() && window?.attachedSheet == nil })
        self.core = core
        self.channel = FlutterMethodChannel(name: "axis/conversation-export-save", binaryMessenger: messenger)
        super.init()

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(invalidate(_:)),
                           name: NSWindow.willCloseNotification, object: window)
        center.addObserver(self, selector: #selector(invalidate(_:)),
                           name: NSWindow.didMiniaturizeNotification, object: window)
        center.addObserver(self, selector: #selector(invalidate(_:)),
                           name: NSApplication.didResignActiveNotification, object: NSApp)
        center.addObserver(self, selector: #selector(invalidate(_:)),
                           name: NSApplication.willTerminateNotification, object: NSApp)
        channel.setMethodCallHandler { [weak self] call, result in
            Task { @MainActor in
                guard let self else {
                    result(FlutterError(code: "unavailable", message: nil, details: nil))
                    return
                }
                do {
                    let command = try self.core.parse(
                        method: call.method, args: call.arguments) { raw in
                            guard let typed = raw as? FlutterStandardTypedData,
                                  typed.type == .uInt8, typed.elementSize == 1,
                                  Int(typed.elementCount) == typed.data.count
                            else { return nil }
                            return typed.data
                        }
                    if case .unsupported = command {
                        result(FlutterMethodNotImplemented)
                        return
                    }
                    result(try await self.core.execute(command))
                } catch let error as AxisDirectoryExportFailure {
                    result(FlutterError(code: AxisConversationExportChannelFailure.safeCode(error.code),
                                        message: nil, details: nil))
                } catch let error as AxisConversationSaveError {
                    result(FlutterError(code: AxisConversationExportChannelFailure.safeCode(error),
                                        message: nil, details: nil))
                } catch let error as AxisConversationExportChannelFailure {
                    result(FlutterError(code: error.rawValue, message: nil, details: nil))
                } catch {
                    result(FlutterError(code: "storage_denied", message: nil, details: nil))
                }
            }
        }
    }

    @objc private func invalidate(_ note: Notification) {
        // AppKit lifecycle notifications arrive on the main thread. Run
        // synchronously there so a queued late chooser cannot win the race.
        if Thread.isMainThread {
            MainActor.assumeIsolated { core.invalidate() }
        } else {
            Task { @MainActor [weak self] in self?.core.invalidate() }
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        channel.setMethodCallHandler(nil)
    }
}
#endif
