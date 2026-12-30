// Isolated remote approver credential vault. No startup read, implicit save,
// credential logging, token refresh, or device revocation. Trusted Dart must
// first verify identity/actor and obtain explicit consent to save or forget.
import Foundation
import CoreFoundation
import Security
import LocalAuthentication
import Darwin
#if !AXIS_REMOTE_CREDENTIAL_TEST
import Flutter
#endif

// Presentation only: Apple's Xcode CoreSimulator DeviceTypes profile.plist
// modelIdentifier/representedModelIdentifiers map to their bundle name. The
// model is not an installation identity; no UDID, serial, user-defined device
// name or vendor identifier is read. Unknown/future hardware remains generic.
enum AxisDeviceModelLabel {
    private static let iPhones: [String: String] = [
        "iPhone8,1": "iPhone 6s", "iPhone8,2": "iPhone 6s Plus", "iPhone8,4": "iPhone SE (1st generation)",
        "iPhone9,1": "iPhone 7", "iPhone9,3": "iPhone 7", "iPhone9,2": "iPhone 7 Plus", "iPhone9,4": "iPhone 7 Plus",
        "iPhone10,1": "iPhone 8", "iPhone10,4": "iPhone 8", "iPhone10,2": "iPhone 8 Plus", "iPhone10,5": "iPhone 8 Plus",
        "iPhone10,3": "iPhone X", "iPhone10,6": "iPhone X",
        "iPhone11,2": "iPhone XS", "iPhone11,4": "iPhone XS Max", "iPhone11,6": "iPhone XS Max", "iPhone11,8": "iPhone XR",
        "iPhone12,1": "iPhone 11", "iPhone12,3": "iPhone 11 Pro", "iPhone12,5": "iPhone 11 Pro Max", "iPhone12,8": "iPhone SE (2nd generation)",
        "iPhone13,1": "iPhone 12 mini", "iPhone13,2": "iPhone 12", "iPhone13,3": "iPhone 12 Pro", "iPhone13,4": "iPhone 12 Pro Max",
        "iPhone14,2": "iPhone 13 Pro", "iPhone14,3": "iPhone 13 Pro Max", "iPhone14,4": "iPhone 13 mini", "iPhone14,5": "iPhone 13", "iPhone14,6": "iPhone SE (3rd generation)",
        "iPhone14,7": "iPhone 14", "iPhone14,8": "iPhone 14 Plus", "iPhone15,2": "iPhone 14 Pro", "iPhone15,3": "iPhone 14 Pro Max",
        "iPhone15,4": "iPhone 15", "iPhone15,5": "iPhone 15 Plus", "iPhone16,1": "iPhone 15 Pro", "iPhone16,2": "iPhone 15 Pro Max",
        "iPhone17,1": "iPhone 16 Pro", "iPhone17,2": "iPhone 16 Pro Max", "iPhone17,3": "iPhone 16", "iPhone17,4": "iPhone 16 Plus", "iPhone17,5": "iPhone 16e",
        "iPhone18,1": "iPhone 17 Pro", "iPhone18,2": "iPhone 17 Pro Max", "iPhone18,3": "iPhone 17", "iPhone18,4": "iPhone Air", "iPhone18,5": "iPhone 17e",
    ]

    static func label(machine: String) -> String {
        if machine.hasPrefix("iPad") { return "iPad" }
        return iPhones[machine] ?? "iPhone"
    }

    static func current() -> String {
        var info = utsname()
        guard uname(&info) == 0 else { return "iPhone" }
        let machine = withUnsafeBytes(of: &info.machine) { bytes in
            String(bytes: bytes.prefix(while: { $0 != 0 }), encoding: .utf8)
        }
        return label(machine: machine ?? "")
    }
}

enum AxisRemoteCredentialError: String, Error, Equatable {
    case invalidInput = "invalid_input"
    case expired, corrupt, conflict, locked, unavailable
    case storageDenied = "storage_denied"

    static func redacted(_ error: Error) -> Self {
        error as? Self ?? .storageDenied
    }
}

// Fixed stage codes only; never expose OSStatus, Keychain attributes, data,
// persistent references or native exception descriptions to the UI.
enum AxisRemoteCredentialStage: String {
    case metadataStatus = "metadata_status", metadataShape = "metadata_shape", metadataProfile = "metadata_profile"
    case singleStatus = "single_status", singleShape = "single_shape", singleProfile = "single_profile"
    case metadataChanged = "metadata_changed", recordDecode = "record_decode", recordTime = "record_time"
    case addStatus = "add_status"
    case syncMissing = "sync_missing", syncInvalid = "sync_invalid", syncUnexpected = "sync_unexpected"
    case accessibilityMismatch = "accessibility_mismatch"
    case syncUnsupportedType = "sync_unsupported_type", syncNonzero = "sync_nonzero"
}
struct AxisRemoteCredentialFailure: Error {
    let code: AxisRemoteCredentialError
    let stage: AxisRemoteCredentialStage?
    static func redacted(_ error: Error) -> Self {
        error as? Self ?? Self(code: AxisRemoteCredentialError.redacted(error), stage: nil)
    }
}

private func credentialStage<T>(_ stage: AxisRemoteCredentialStage, _ operation: () throws -> T) throws -> T {
    do { return try operation() }
    catch let failure as AxisRemoteCredentialFailure { throw failure }
    catch { throw AxisRemoteCredentialFailure(code: AxisRemoteCredentialError.redacted(error), stage: stage) }
}

private func credentialExact(_ value: Any?, _ keys: Set<String>) throws -> [String: Any] {
    guard let map = value as? [String: Any], Set(map.keys) == keys else {
        throw AxisRemoteCredentialError.invalidInput
    }
    return map
}

private func credentialInteger(_ value: Any?) -> Int64? {
    guard let number = value as? NSNumber,
          CFGetTypeID(number) != CFBooleanGetTypeID(),
          ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(String(cString: number.objCType)),
          (1...9_007_199_254_740_991).contains(number.int64Value)
    else { return nil }
    return number.int64Value
}

private func credentialBoolean(_ value: Any?) -> Bool? {
    guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID()
    else { return nil }
    return number.boolValue
}

private func credentialExactRegex(_ pattern: String, _ value: String) -> Bool {
    let range = NSRange(value.startIndex..., in: value)
    guard let regex = try? NSRegularExpression(pattern: pattern),
          let match = regex.firstMatch(in: value, range: range)
    else { return false }
    return match.range == range
}

struct AxisRemoteCredentialRecord: Equatable, Sendable {
    static let maxBytes = 2048
    static let lifetime: Int64 = 24 * 60 * 60 * 1000
    private static let keys: Set<String> = [
        "version", "endpoint", "tlsFingerprint", "runtimeId", "journalId",
        "actorId", "role", "createdAt", "expiresAt", "token",
    ]
    let scope: AxisPinnedRemoteScope
    let actorId: String
    let createdAt: Int64
    let expiresAt: Int64
    let token: String

    init(_ value: Any?) throws {
        let map = try credentialExact(value, Self.keys)
        guard credentialInteger(map["version"]) == 1,
              let endpoint = map["endpoint"] as? String,
              let tlsFingerprint = map["tlsFingerprint"] as? String,
              let runtimeId = map["runtimeId"] as? String,
              let journalId = map["journalId"] as? String,
              let actorId = map["actorId"] as? String,
              credentialExactRegex("remote-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}", actorId),
              map["role"] as? String == "approver",
              let createdAt = credentialInteger(map["createdAt"]),
              let expiresAt = credentialInteger(map["expiresAt"]),
              expiresAt - createdAt == Self.lifetime,
              let token = map["token"] as? String, token.utf8.count == 43,
              credentialExactRegex("[A-Za-z0-9_-]{43}", token),
              let bytes = Data(base64Encoded: token.replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/") + "="), bytes.count == 32,
              bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") == token
        else { throw AxisRemoteCredentialError.invalidInput }
        do {
            // No loopback or test option; certificate, runtime and journal
            // together identify one private-LAN enrollment.
            scope = try AxisPinnedRemoteScope(endpoint: endpoint, tlsFingerprint: tlsFingerprint,
                                              runtimeId: runtimeId, journalId: journalId)
        } catch { throw AxisRemoteCredentialError.invalidInput }
        self.actorId = actorId
        self.createdAt = createdAt
        self.expiresAt = expiresAt
        self.token = token
    }

    func checkLive(now: Int64, reading: Bool) throws {
        guard (1...9_007_199_254_740_991).contains(now) else { throw AxisRemoteCredentialError.unavailable }
        guard createdAt <= now else {
            // A rolled-back/unsynchronized device clock is not authorization.
            throw reading ? AxisRemoteCredentialError.corrupt : AxisRemoteCredentialError.invalidInput
        }
        guard now < expiresAt else { throw AxisRemoteCredentialError.expired }
    }

    var map: [String: Any] {
        ["version": 1, "endpoint": scope.endpoint, "tlsFingerprint": scope.tlsFingerprint,
         "runtimeId": scope.runtimeId, "journalId": scope.journalId, "actorId": actorId,
         "role": "approver", "createdAt": createdAt, "expiresAt": expiresAt, "token": token]
    }

    func encoded() throws -> Data {
        do {
            let encoded = try JSONSerialization.data(withJSONObject: map, options: [.sortedKeys, .withoutEscapingSlashes])
            guard !encoded.isEmpty, encoded.count <= Self.maxBytes else { throw AxisRemoteCredentialError.corrupt }
            return encoded
        } catch { throw AxisRemoteCredentialError.corrupt }
    }

    static func decode(_ data: Data) throws -> Self {
        guard !data.isEmpty, data.count <= maxBytes else { throw AxisRemoteCredentialError.corrupt }
        do {
            let json = try JSONSerialization.jsonObject(with: data)
            let record = try Self(json)
            // The vault only writes this canonical representation. Reject
            // duplicates coalesced by JSONSerialization, ambiguous numeric
            // forms, extra whitespace or untrusted/reformatted records.
            guard try record.encoded() == data else { throw AxisRemoteCredentialError.corrupt }
            return record
        } catch { throw AxisRemoteCredentialError.corrupt }
    }
}

enum AxisRemoteCredentialCommand {
    case load
    case save(AxisRemoteCredentialRecord)
    case forget

    init(method: String, arguments: Any?) throws {
        switch method {
        case "load":
            guard arguments == nil || arguments is NSNull else { throw AxisRemoteCredentialError.invalidInput }
            self = .load
        case "save":
            let map = try credentialExact(arguments, ["record"])
            self = .save(try AxisRemoteCredentialRecord(map["record"]))
        case "forget":
            let map = try credentialExact(arguments, ["confirm"])
            guard credentialBoolean(map["confirm"]) == true else { throw AxisRemoteCredentialError.invalidInput }
            self = .forget
        default:
            throw AxisRemoteCredentialError.invalidInput
        }
    }
}

/// Injectable lowest-level API. Tests compile out the actual system adapter
/// and use a fake that inspects the queries and models duplicate/race outcomes.
protocol AxisRemoteCredentialKeychainAPI: AnyObject {
    func copyMatching(_ query: [String: Any]) -> (OSStatus, Any?)
    func add(_ query: [String: Any]) -> OSStatus
    func delete(_ query: [String: Any]) -> OSStatus
}

#if !AXIS_REMOTE_CREDENTIAL_TEST
private final class AxisSystemRemoteCredentialKeychainAPI: AxisRemoteCredentialKeychainAPI {
    func copyMatching(_ query: [String: Any]) -> (OSStatus, Any?) {
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        return (status, result)
    }
    func add(_ query: [String: Any]) -> OSStatus { SecItemAdd(query as CFDictionary, nil) }
    func delete(_ query: [String: Any]) -> OSStatus { SecItemDelete(query as CFDictionary) }
}
#endif

final class AxisRemoteCredentialStore: @unchecked Sendable {
    static let service = "com.axis.local.axisClient.remote-credentials.v1"
    static let account = "remote-approver"

    private struct Metadata: Equatable {
        let accessGroup: String?
        let creationDate: Date?
        let modificationDate: Date?
        let numericSyncZero: Bool

        // The data and attributes-only Security calls may bridge a false
        // flag differently. Only the explicitly proved numeric-zero profile
        // can use this representation-independent identity comparison.
        func sameIdentity(as other: Metadata) -> Bool {
            accessGroup == other.accessGroup && creationDate == other.creationDate &&
                modificationDate == other.modificationDate
        }
    }
    private struct Item: Equatable {
        let data: Data
        let persistentRef: Data
        let metadata: Metadata
    }
    private let api: any AxisRemoteCredentialKeychainAPI
    private let clock: () -> Int64
    private let lock = NSLock()

    init(api: any AxisRemoteCredentialKeychainAPI, clock: @escaping () -> Int64 = {
        let millis = Date().timeIntervalSince1970 * 1000
        guard millis.isFinite, millis >= 1, millis <= 9_007_199_254_740_991 else { return 0 }
        return Int64(millis)
    }) { self.api = api; self.clock = clock }

    private func noninteractiveContext() -> LAContext {
        let context = LAContext()
        context.interactionNotAllowed = true
        return context
    }

    private func selector() -> [String: Any] {
        // Omitting kSecAttrSynchronizable selects only non-synchronizable
        // items (Security/SecItem.h). Use sync-any only on metadata searches.
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: Self.account,
         kSecUseAuthenticationContext as String: noninteractiveContext()]
    }

    private func statusError(_ status: OSStatus) -> AxisRemoteCredentialError {
        switch status {
        case errSecInteractionNotAllowed, errSecAuthFailed: return .locked
        case errSecNotAvailable, errSecMissingEntitlement: return .unavailable
        case errSecDecode: return .corrupt
        default: return .storageDenied
        }
    }

    private func validatedMetadata(_ item: [String: Any]) throws -> Metadata {
        if let resultClass = item[kSecClass as String] {
            guard resultClass as? String == kSecClassGenericPassword as String
            else { throw AxisRemoteCredentialError.corrupt }
        }
        guard item[kSecAttrService as String] as? String == Self.service,
              item[kSecAttrAccount as String] as? String == Self.account
        else { throw AxisRemoteCredentialError.corrupt }
        guard item[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String
        else { throw AxisRemoteCredentialFailure(code: .corrupt, stage: .accessibilityMismatch) }
        guard let flag = item[kSecAttrSynchronizable as String] else {
            throw AxisRemoteCredentialFailure(code: .corrupt, stage: .syncMissing)
        }
        let numericSyncZero: Bool
        if let sync = credentialBoolean(flag) {
            guard !sync else {
                throw AxisRemoteCredentialFailure(code: .corrupt, stage: .syncUnexpected)
            }
            numericSyncZero = false
        } else {
            // SecItem.h documents CFBoolean, not CFNumber. Some native
            // results bridge the stored flag as a number. Integral zero is
            // merely a candidate, NOT proof that the item is non-sync.
            guard let number = flag as? NSNumber,
                  CFGetTypeID(number) == CFNumberGetTypeID(),
                  ["c", "s", "i", "l", "q", "C", "S", "I", "L", "Q"].contains(String(cString: number.objCType))
            else { throw AxisRemoteCredentialFailure(code: .corrupt, stage: .syncUnsupportedType) }
            guard number.compare(NSNumber(value: 0)) == .orderedSame else {
                throw AxisRemoteCredentialFailure(code: .corrupt, stage: .syncNonzero)
            }
            numericSyncZero = true
        }
        if let group = item[kSecAttrAccessGroup as String] {
            guard let text = group as? String, !text.isEmpty, text.utf8.count <= 512
            else { throw AxisRemoteCredentialError.corrupt }
        }
        func dateAttribute(_ key: CFString) throws -> Date? {
            guard let value = item[key as String] else { return nil }
            guard let date = value as? Date, date.timeIntervalSince1970.isFinite
            else { throw AxisRemoteCredentialError.corrupt }
            return date
        }
        return Metadata(accessGroup: item[kSecAttrAccessGroup as String] as? String,
                        creationDate: try dateAttribute(kSecAttrCreationDate),
                        modificationDate: try dateAttribute(kSecAttrModificationDate),
                        numericSyncZero: numericSyncZero)
    }

    private func enumerateMetadata() throws -> Metadata? {
        // Apple SecItemCopyMatching does not support kSecReturnData with
        // kSecMatchLimitAll for password items. Detect duplicate or synced
        // entries with attributes alone; do not ask for their secret or ref.
        var query = selector()
        query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnAttributes as String] = true
        let (status, result) = api.copyMatching(query)
        if status == errSecItemNotFound {
            guard result == nil else {
                throw AxisRemoteCredentialFailure(code: .corrupt, stage: .metadataShape)
            }
            return nil
        }
        guard status == errSecSuccess else {
            throw AxisRemoteCredentialFailure(code: statusError(status), stage: .metadataStatus)
        }
        guard let items = result as? [[String: Any]], items.count == 1 else {
            throw AxisRemoteCredentialFailure(code: .corrupt, stage: .metadataShape)
        }
        let item = items[0]
        guard item[kSecValueData as String] == nil,
              item[kSecValuePersistentRef as String] == nil
        else { throw AxisRemoteCredentialFailure(code: .corrupt, stage: .metadataShape) }
        let profile = try credentialStage(.metadataProfile) { try validatedMetadata(item) }
        if profile.numericSyncZero { try proveLocalProfile(profile) }
        return profile
    }

    private func proveLocalProfile(_ expected: Metadata) throws {
        // Security/SecItem.h guarantees true selects synchronizable results,
        // while omitting this key returns *no* synchronizable results.
        // A group is required on this compatibility path to bind both queries
        // to the same exact service/account/group observed in the all-groups
        // inventory. Never return data based on numeric conversion alone.
        guard let group = expected.accessGroup else {
            throw AxisRemoteCredentialFailure(code: .corrupt, stage: .syncInvalid)
        }
        var query = selector()
        query[kSecAttrAccessGroup as String] = group
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnAttributes as String] = true
        query[kSecAttrSynchronizable as String] = true
        let (syncStatus, syncResult) = api.copyMatching(query)
        if syncStatus == errSecSuccess {
            throw AxisRemoteCredentialFailure(code: .corrupt, stage: .syncUnexpected)
        }
        guard syncStatus == errSecItemNotFound else {
            throw AxisRemoteCredentialFailure(code: statusError(syncStatus), stage: .metadataStatus)
        }
        guard syncResult == nil else {
            throw AxisRemoteCredentialFailure(code: .corrupt, stage: .metadataShape)
        }

        query.removeValue(forKey: kSecAttrSynchronizable as String)
        let (localStatus, localResult) = api.copyMatching(query)
        if localStatus == errSecItemNotFound {
            throw AxisRemoteCredentialFailure(code: .conflict, stage: .metadataChanged)
        }
        guard localStatus == errSecSuccess else {
            throw AxisRemoteCredentialFailure(code: statusError(localStatus), stage: .metadataStatus)
        }
        guard let local = localResult as? [[String: Any]], local.count == 1,
              local[0][kSecValueData as String] == nil,
              local[0][kSecValuePersistentRef as String] == nil else {
            throw AxisRemoteCredentialFailure(code: .corrupt, stage: .metadataShape)
        }
        let confirmed = try credentialStage(.metadataProfile) { try validatedMetadata(local[0]) }
        guard confirmed.sameIdentity(as: expected) else {
            throw AxisRemoteCredentialFailure(code: .conflict, stage: .metadataChanged)
        }
    }

    private func readItem() throws -> Item? {
        guard let expected = try enumerateMetadata() else { return nil }
        // A single, non-sync password may return attributes, data and a
        // persistent reference together. A read of all items never does.
        var query = selector()
        if expected.numericSyncZero { query[kSecAttrAccessGroup as String] = expected.accessGroup }
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnAttributes as String] = true
        query[kSecReturnData as String] = true
        query[kSecReturnPersistentRef as String] = true
        let (status, result) = api.copyMatching(query)
        if status == errSecItemNotFound { throw AxisRemoteCredentialFailure(code: .conflict, stage: .singleStatus) }
        guard status == errSecSuccess else {
            throw AxisRemoteCredentialFailure(code: statusError(status), stage: .singleStatus)
        }
        guard let item = result as? [String: Any],
              let data = item[kSecValueData as String] as? Data,
              let ref = item[kSecValuePersistentRef as String] as? Data,
              !ref.isEmpty, ref.count <= 4096
        else { throw AxisRemoteCredentialFailure(code: .corrupt, stage: .singleShape) }
        let observed = try credentialStage(.singleProfile) { try validatedMetadata(item) }
        guard observed.sameIdentity(as: expected),
              let final = try enumerateMetadata(), final.sameIdentity(as: observed)
        else { throw AxisRemoteCredentialFailure(code: .conflict, stage: .metadataChanged) }
        // If only the data-returning call uses the numeric representation,
        // independently prove the exact local profile before returning it.
        if observed.numericSyncZero && !final.numericSyncZero {
            try proveLocalProfile(observed)
        }
        return Item(data: data, persistentRef: ref, metadata: observed)
    }

    private func compare(_ existing: Item, record: AxisRemoteCredentialRecord) throws {
        // Expired records are not silently replaced, even when still
        // structurally valid. Do not delete corrupt records to make room.
        let stored = try credentialStage(.recordDecode) { try AxisRemoteCredentialRecord.decode(existing.data) }
        guard stored == record else { throw AxisRemoteCredentialError.conflict }
    }

    func load() throws -> AxisRemoteCredentialRecord? {
        lock.lock(); defer { lock.unlock() }
        guard let item = try readItem() else { return nil }
        let record = try credentialStage(.recordDecode) { try AxisRemoteCredentialRecord.decode(item.data) }
        try credentialStage(.recordTime) { try record.checkLive(now: clock(), reading: true) }
        return record
    }

    func save(_ record: AxisRemoteCredentialRecord) throws {
        lock.lock(); defer { lock.unlock() }
        try credentialStage(.recordTime) { try record.checkLive(now: clock(), reading: false) }
        if let existing = try readItem() {
            try compare(existing, record: record)
            try credentialStage(.recordTime) { try record.checkLive(now: clock(), reading: false) }
            return // idempotent exact record; never update in place
        }
        var query = selector()
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        query[kSecValueData as String] = try record.encoded()
        let status = api.add(query)
        guard status == errSecSuccess || status == errSecDuplicateItem else {
            throw AxisRemoteCredentialFailure(code: statusError(status), stage: .addStatus)
        }
        // Re-read and verify attributes + exact bytes. A concurrent duplicate
        // never authorizes replacement; if no item remains, fail closed.
        guard let actual = try readItem() else {
            throw status == errSecDuplicateItem ? AxisRemoteCredentialError.conflict : AxisRemoteCredentialError.storageDenied
        }
        try compare(actual, record: record)
        try credentialStage(.recordTime) { try record.checkLive(now: clock(), reading: false) }
    }

    func forget() throws {
        lock.lock(); defer { lock.unlock() }
        guard let first = try readItem() else { return }
        // Explicitly confirmed forget may remove an expired/corrupt DATA item
        // if verified security attributes/ref still match. Duplicates, wrong
        // data protection class or new item/race fail closed.
        guard let current = try readItem() else { return }
        guard current == first else { throw AxisRemoteCredentialError.conflict }
        var query = selector()
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        query[kSecValuePersistentRef as String] = current.persistentRef
        // Do not select a broad service/account-wide deletion. No sync-any,
        // update or overwrite. A persistent ref binds to the item read.
        let status = api.delete(query)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw statusError(status) }
        // Keychain provides no general cross-process compare-and-delete by
        // payload. This app serializes its own access; exact ref plus a
        // second read and post-delete confirmation conservatively detect
        // replacement, without deleting anything further.
        guard try readItem() == nil else { throw AxisRemoteCredentialError.conflict }
    }

    func execute(_ command: AxisRemoteCredentialCommand) throws -> [String: Any]? {
        switch command {
        case .load: return try load()?.map
        case .save(let record): try save(record); return nil
        case .forget: try forget(); return nil
        }
    }
}

#if !AXIS_REMOTE_CREDENTIAL_TEST
private final class AxisCredentialChannelLifetime: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true
    var isActive: Bool { lock.lock(); defer { lock.unlock() }; return active }
    func dispose() { lock.lock(); active = false; lock.unlock() }
}

@MainActor
final class AxisRemoteCredentialsChannel {
    private let channel: FlutterMethodChannel
    private let store = AxisRemoteCredentialStore(api: AxisSystemRemoteCredentialKeychainAPI())
    private let queue = DispatchQueue(label: "axis.remote-credentials.v1")
    private let lifetime = AxisCredentialChannelLifetime()

    init(messenger: FlutterBinaryMessenger) {
        channel = FlutterMethodChannel(name: "axis/remote-credentials", binaryMessenger: messenger)
        channel.setMethodCallHandler { [weak self] call, reply in
            DispatchQueue.main.async {
                guard let self, self.lifetime.isActive else {
                    reply(Self.error(.unavailable)); return
                }
                // A device-label request is independent of credential storage:
                // handle it directly and never touch the Keychain.
                if call.method == "modelLabel" {
                    guard call.arguments == nil || call.arguments is NSNull else {
                        reply(Self.error(.invalidInput)); return
                    }
                    reply(AxisDeviceModelLabel.current())
                    return
                }
                do {
                    let command = try AxisRemoteCredentialCommand(method: call.method, arguments: call.arguments)
                    let store = self.store, lifetime = self.lifetime
                    self.queue.async {
                        let result: Result<[String: Any]?, AxisRemoteCredentialFailure>
                        do {
                            guard lifetime.isActive else { throw AxisRemoteCredentialError.unavailable }
                            result = .success(try store.execute(command))
                        } catch { result = .failure(AxisRemoteCredentialFailure.redacted(error)) }
                        DispatchQueue.main.async {
                            // A retired engine must not receive bearer bytes.
                            guard lifetime.isActive else { reply(Self.error(.unavailable)); return }
                            switch result {
                            case .success(let map): reply(map)
                            case .failure(let error): reply(Self.error(error.code, stage: error.stage))
                            }
                        }
                    }
                } catch { reply(Self.error(AxisRemoteCredentialError.redacted(error))) }
            }
        }
    }

    private static func error(_ error: AxisRemoteCredentialError, stage: AxisRemoteCredentialStage? = nil) -> FlutterError {
        FlutterError(code: error.rawValue, message: nil, details: stage?.rawValue)
    }

    func dispose() {
        lifetime.dispose()
        channel.setMethodCallHandler(nil)
    }
}
#endif
