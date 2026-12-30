// Isolated adapter: not registered with Runner or any method channel.
// Apple: Storing CryptoKit Keys in the Keychain; SecureEnclave.P256.Signing.PrivateKey;
// kSecClassGenericPassword; SecItem.h. CryptoKit's opaque encrypted representation
// can only be reconstructed by the same Secure Enclave; it is not raw key export.
// Generic-password primary-key uniqueness gives atomic insert for one journal,
// unlike permanent key applicationTag (which is not itself a unique primary key).
import Foundation
import CoreFoundation
import CryptoKit
import Security
import LocalAuthentication

// These fixed stage values are suitable for eventual redacted diagnostics only.
// Never forward OSStatus, error messages, Keychain blobs, or public-key bytes.
enum AxisSecureInstallationFailure: String, Error, Equatable {
    case unavailable, locked, configuration, queryStatus, inventoryShape, profile
    case syncMissing, syncInvalid, syncUnexpected, conflict, recordShape, recordDecode
    case keyMismatch, changed, creationFailed, addUnknown, readbackFailed
}

protocol AxisInstallationItemAPI: AnyObject {
    // Must query the data-protection Keychain without interactive authentication.
    func copy(_ query: [String: Any]) -> (OSStatus, Any?)
    func add(_ attributes: [String: Any]) -> OSStatus
}

private final class AxisSystemInstallationItems: AxisInstallationItemAPI {
    private func secured(_ values: [String: Any]) -> [String: Any] {
        let context = LAContext(); context.interactionNotAllowed = true
        var result = values; result[kSecUseAuthenticationContext as String] = context
        #if os(macOS)
        result[kSecUseDataProtectionKeychain as String] = true
        #endif
        return result
    }
    func copy(_ query: [String: Any]) -> (OSStatus, Any?) {
        var value: CFTypeRef?
        let status = SecItemCopyMatching(secured(query) as CFDictionary, &value)
        return (status, value)
    }
    func add(_ attributes: [String: Any]) -> OSStatus {
        SecItemAdd(secured(attributes) as CFDictionary, nil)
    }
}

// Only the trusted native adapter may hold this opaque wrapping blob. No Dart,
// network, logs, key export method, or persisted raw software signing key.
struct AxisWrappedInstallationKey {
    let signer: any AxisInstallationSigningKey
    let wrapped: Data
}
protocol AxisInstallationEnclaveAPI: AnyObject {
    var isAvailable: Bool { get }
    func create() throws -> AxisWrappedInstallationKey
    func restore(_ wrapped: Data) throws -> any AxisInstallationSigningKey
}

private final class AxisNativeEnclaveSigner: AxisInstallationSigningKey {
    let protection = AxisInstallationKeyProtection.secureEnclaveThisDeviceOnly
    private let key: SecureEnclave.P256.Signing.PrivateKey
    init(_ key: SecureEnclave.P256.Signing.PrivateKey) { self.key = key }
    func publicKeyX963() throws -> Data { key.publicKey.x963Representation }
    func signSHA256P1363(_ transcript: Data) throws -> Data {
        do { return try key.signature(for: transcript).rawRepresentation }
        catch { throw AxisSecureInstallationFailure.unavailable }
    }
}

private final class AxisNativeInstallationEnclave: AxisInstallationEnclaveAPI {
    var isAvailable: Bool { SecureEnclave.isAvailable }
    private func context() -> LAContext {
        let result = LAContext(); result.interactionNotAllowed = true; return result
    }
    func create() throws -> AxisWrappedInstallationKey {
        guard isAvailable else { throw AxisSecureInstallationFailure.unavailable }
        var error: Unmanaged<CFError>?
        guard let acl = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                                                        [.privateKeyUsage], &error) else {
            _ = error?.takeRetainedValue(); throw AxisSecureInstallationFailure.creationFailed
        }
        do {
            let key = try SecureEnclave.P256.Signing.PrivateKey(compactRepresentable: false,
                                                                accessControl: acl, authenticationContext: context())
            return AxisWrappedInstallationKey(signer: AxisNativeEnclaveSigner(key), wrapped: key.dataRepresentation)
        } catch { throw AxisSecureInstallationFailure.creationFailed }
    }
    func restore(_ wrapped: Data) throws -> any AxisInstallationSigningKey {
        guard isAvailable else { throw AxisSecureInstallationFailure.unavailable }
        do {
            let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: wrapped, authenticationContext: context())
            return AxisNativeEnclaveSigner(key)
        } catch { throw AxisSecureInstallationFailure.recordDecode }
    }
}

final class AxisSecureInstallationKeyStorage: AxisInstallationKeyStorage {
    static let service = "org.axis.remote-installation-enclave.v2"
    private static let magic = Data("axis/enclave-opaque/v2\n".utf8)
    private static let maxWrapped = 8192
    private let accessGroup: String
    private let protectedDataAvailable: () -> Bool
    private let items: any AxisInstallationItemAPI
    private let enclave: any AxisInstallationEnclaveAPI
    private let lock = NSLock()

    // Group must come from trusted native signing configuration (app's private
    // application-identifier entitlement), never invitation/Dart/user input.
    // Availability callback must reflect UIKit protected-data state, on a safe
    // queue. No group guessing, simulator fallback, or implicit entitlement probe.
    convenience init(appPrivateAccessGroup: String, protectedDataAvailable: @escaping () -> Bool) throws {
        try self.init(appPrivateAccessGroup: appPrivateAccessGroup, protectedDataAvailable: protectedDataAvailable,
                      items: AxisSystemInstallationItems(), enclave: AxisNativeInstallationEnclave())
    }
    // Injected API initializer is internal for isolated synthetic tests only.
    init(appPrivateAccessGroup: String, protectedDataAvailable: @escaping () -> Bool,
         items: any AxisInstallationItemAPI, enclave: any AxisInstallationEnclaveAPI) throws {
        guard (1...255).contains(appPrivateAccessGroup.utf8.count), appPrivateAccessGroup.contains("."),
              appPrivateAccessGroup.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46].contains($0) })
        else { throw AxisSecureInstallationFailure.configuration }
        self.accessGroup = appPrivateAccessGroup; self.protectedDataAvailable = protectedDataAvailable
        self.items = items; self.enclave = enclave
    }
    var creationProtection: AxisInstallationKeyProtection {
        protectedDataAvailable() && enclave.isAvailable ? .secureEnclaveThisDeviceOnly : .unsupported
    }
    static func applicationTag(_ namespace: AxisInstallationJournal) -> String {
        axisEnrollmentSHA256(Data("axis/installation-key-slot/v2\n\(namespace.runtimeId)\n\(namespace.journalId)".utf8))
    }
    private func ready() throws {
        guard protectedDataAvailable() else { throw AxisSecureInstallationFailure.locked }
        guard enclave.isAvailable else { throw AxisSecureInstallationFailure.unavailable }
    }
    private func base(_ tag: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service,
         kSecAttrAccount as String: tag, kSecAttrAccessGroup as String: accessGroup]
    }
    private func status(_ value: OSStatus) throws {
        if value == errSecInteractionNotAllowed || value == errSecAuthFailed { throw AxisSecureInstallationFailure.locked }
        guard value == errSecSuccess else { throw AxisSecureInstallationFailure.queryStatus }
    }
    private struct Metadata: Equatable {
        let created: Date?
        let changed: Date?
    }
    private func profile(_ value: [String: Any], tag: String, withData: Bool) throws -> Metadata {
        // Class is fixed by both exact query selectors. Security may omit it
        // in an attribute result; an explicitly different class is rejected.
        if let resultClass = value[kSecClass as String] {
            guard resultClass as? String == kSecClassGenericPassword as String else { throw AxisSecureInstallationFailure.profile }
        }
        guard value[kSecAttrService as String] as? String == Self.service,
              value[kSecAttrAccount as String] as? String == tag,
              value[kSecAttrAccessGroup as String] as? String == accessGroup,
              value[kSecAttrAccessible as String] as? String == kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String,
              value[kSecAttrGeneric as String] as? Data == Self.magic,
              value[kSecValueRef as String] == nil,
              value[kSecAttrAccessControl as String] == nil,
              withData == (value[kSecValueData as String] != nil),
              withData == (value[kSecValuePersistentRef as String] != nil) else {
            throw AxisSecureInstallationFailure.profile
        }
        let rawSync = value[kSecAttrSynchronizable as String]
        guard let rawSync else { throw AxisSecureInstallationFailure.syncMissing }
        guard let sync = rawSync as? NSNumber, CFGetTypeID(sync) == CFBooleanGetTypeID() else {
            throw AxisSecureInstallationFailure.syncInvalid
        }
        guard !sync.boolValue else { throw AxisSecureInstallationFailure.syncUnexpected }
        let created = value[kSecAttrCreationDate as String], changed = value[kSecAttrModificationDate as String]
        guard created == nil || (created as? Date)?.timeIntervalSince1970.isFinite == true,
              changed == nil || (changed as? Date)?.timeIntervalSince1970.isFinite == true else {
            throw AxisSecureInstallationFailure.profile
        }
        return Metadata(created: created as? Date, changed: changed as? Date)
    }
    private func inventory(_ tag: String) throws -> Metadata? {
        try ready()
        var query = base(tag)
        query[kSecAttrSynchronizable as String] = kSecAttrSynchronizableAny
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnAttributes as String] = true
        let (code, value) = items.copy(query)
        try ready()
        if code == errSecItemNotFound && value == nil { return nil }
        try status(code)
        guard let rows = value as? [[String: Any]], !rows.isEmpty else { throw AxisSecureInstallationFailure.inventoryShape }
        guard rows.count == 1 else { throw AxisSecureInstallationFailure.conflict }
        return try profile(rows[0], tag: tag, withData: false)
    }
    private struct Slot: Equatable {
        let metadata: Metadata
        let reference: Data
        let envelope: Data
    }
    private func local(_ tag: String) throws -> Slot? {
        try ready()
        var query = base(tag)
        // Apple SecItem.h: omitting synchronizable excludes synchronized items.
        // All+returnData is invalid for password records, so single query only.
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnAttributes as String] = true
        query[kSecReturnData as String] = true
        query[kSecReturnPersistentRef as String] = true
        let (code, value) = items.copy(query)
        try ready()
        if code == errSecItemNotFound && value == nil { return nil }
        try status(code)
        guard let map = value as? [String: Any],
              let envelope = map[kSecValueData as String] as? Data,
              (1...(Self.magic.count + 64 + 65 + Self.maxWrapped)).contains(envelope.count),
              let reference = map[kSecValuePersistentRef as String] as? Data, (1...4096).contains(reference.count)
        else { throw AxisSecureInstallationFailure.recordShape }
        return Slot(metadata: try profile(map, tag: tag, withData: true), reference: reference, envelope: envelope)
    }
    private func consistentSlot(_ tag: String) throws -> Slot? {
        let a = try inventory(tag), b = try local(tag)
        let c = try inventory(tag), d = try local(tag)
        try ready()
        guard a == c, b == d, a == b?.metadata else { throw AxisSecureInstallationFailure.changed }
        return b
    }
    private func checkedPublic(_ signer: any AxisInstallationSigningKey) throws -> Data {
        guard signer.protection == .secureEnclaveThisDeviceOnly else { throw AxisSecureInstallationFailure.profile }
        let bytes = try signer.publicKeyX963()
        do { _ = try AxisEnrollmentTranscript.publicKey(axisEnrollmentBase64URL(bytes)) }
        catch { throw AxisSecureInstallationFailure.keyMismatch }
        return bytes
    }
    private func encode(tag: String, value: AxisWrappedInstallationKey, expected: Data) throws -> Data {
        guard (1...Self.maxWrapped).contains(value.wrapped.count) else { throw AxisSecureInstallationFailure.recordShape }
        return Self.magic + Data(tag.utf8) + expected + value.wrapped
    }
    private func decode(_ envelope: Data, tag: String) throws -> any AxisInstallationSigningKey {
        let prefix = Self.magic + Data(tag.utf8)
        guard envelope.starts(with: prefix), envelope.count > prefix.count + 65 else { throw AxisSecureInstallationFailure.recordDecode }
        let publicBytes = Data(envelope.dropFirst(prefix.count).prefix(65))
        let wrapped = Data(envelope.dropFirst(prefix.count + 65))
        guard (1...Self.maxWrapped).contains(wrapped.count) else { throw AxisSecureInstallationFailure.recordDecode }
        let signer = try enclave.restore(wrapped)
        guard try checkedPublic(signer) == publicBytes else { throw AxisSecureInstallationFailure.keyMismatch }
        return signer
    }
    private func readLocked(_ namespace: AxisInstallationJournal) throws -> AxisInstallationKeyLookup {
        let tag = Self.applicationTag(namespace)
        guard let row = try consistentSlot(tag) else { return .absent }
        let signer = try decode(row.envelope, tag: tag)
        guard try consistentSlot(tag) == row else { throw AxisSecureInstallationFailure.changed }
        try ready()
        return .present(AxisStoredInstallationKey(namespace: namespace, signer: signer))
    }
    func read(_ namespace: AxisInstallationJournal) throws -> AxisInstallationKeyLookup {
        lock.lock(); defer { lock.unlock() }
        return try readLocked(namespace)
    }
    func createIfAbsent(_ namespace: AxisInstallationJournal) throws -> AxisInstallationKeyCreation {
        lock.lock(); defer { lock.unlock() }
        let tag = Self.applicationTag(namespace)
        // Don't even generate an enclave key if prior storage is unreadable.
        guard case .absent = try readLocked(namespace) else { return .alreadyPresent }
        try ready()
        let generated = try enclave.create(), expected = try checkedPublic(generated.signer)
        let envelope = try encode(tag: tag, value: generated, expected: expected)
        // Race between check and insert: only atomic SecItemAdd can arbitrate.
        // Never update/delete/retry, and no use of a generated, unpersisted key.
        guard case .absent = try readLocked(namespace) else { return .alreadyPresent }
        try ready()
        var attrs = base(tag)
        attrs[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        attrs[kSecAttrGeneric as String] = Self.magic
        attrs[kSecValueData as String] = envelope
        // No sync attribute: documented default local-only. ThisDeviceOnly
        // is incompatible with synchronizing. Never mark add as sync-any.
        let code = items.add(attrs)
        if code == errSecDuplicateItem { return .alreadyPresent }
        guard code == errSecSuccess else { throw AxisSecureInstallationFailure.addUnknown }
        // Any uncertainty is a hard stop; leave the item untouched for recovery.
        guard case .present(let saved) = try readLocked(namespace),
              try checkedPublic(saved.signer) == expected,
              let row = try consistentSlot(tag), row.envelope == envelope
        else { throw AxisSecureInstallationFailure.readbackFailed }
        return .created(publicKeyX963: expected)
    }
}
