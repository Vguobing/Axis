// Source-only model registration wire. No listener, XPC connection, OS peer
// proof, picker, host authority, registry, Flutter handler or runtime here.
// Wire integrity digests bind fields; they are NOT signatures/authorization.
import Foundation
import CryptoKit
import CoreFoundation
import Darwin

enum AxisLocalModelImportWireError: String, Error {
    case invalidWire, scopeMismatch, expired, replay, wrongPhase, fdMismatch
    case peerNotVerified, syntheticOnly
}

private let importAction = "register-local-gguf"
private let leaseSchema = "axis/model-import/lease/v1"
private let offerSchema = "axis/model-import/offer/v1"
private let cancelSchema = "axis/model-import/cancel/v1"
private let responseSchema = "axis/model-import/response/v1"
private let maxWireBytes = 4096
private let maxTime: Int64 = 8_640_000_000_000_000

private func requireWire(_ value: Bool) throws {
    guard value else { throw AxisLocalModelImportWireError.invalidWire }
}
private func hex(_ value: String) -> Bool {
    value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
}
private func string(_ value: Any) throws -> String {
    guard let s = value as? String, !s.isEmpty, s.utf8.count <= 128,
          s.utf8.allSatisfy({ (32...126).contains($0) }) else {
        throw AxisLocalModelImportWireError.invalidWire
    }
    return s
}
private func hexField(_ value: Any) throws -> String {
    let s = try string(value)
    try requireWire(hex(s))
    return s
}
private func integer(_ value: Any, _ max: Int64 = maxTime) throws -> Int64 {
    guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
          let i = Int64(n.stringValue), String(i) == n.stringValue,
          i >= 0, i <= max else { throw AxisLocalModelImportWireError.invalidWire }
    return i
}
private func signedDecimal(_ value: Any) throws -> Int64 {
    let s = try string(value)
    guard let i = Int64(s), String(i) == s else { throw AxisLocalModelImportWireError.invalidWire }
    return i
}
private func unsignedDecimal(_ value: Any) throws -> UInt64 {
    let s = try string(value)
    guard let i = UInt64(s), String(i) == s else { throw AxisLocalModelImportWireError.invalidWire }
    return i
}
private func canonical(_ value: [Any]) throws -> Data {
    do { return try JSONSerialization.data(withJSONObject: value, options: [.withoutEscapingSlashes]) }
    catch { throw AxisLocalModelImportWireError.invalidWire }
}
private func digest(_ value: [Any]) throws -> String {
    try SHA256.hash(data: canonical(value)).map { String(format: "%02x", $0) }.joined()
}
private func parseArray(_ raw: Data, count: Int) throws -> [Any] {
    guard !raw.isEmpty, raw.count <= maxWireBytes,
          raw.allSatisfy({ (32...126).contains($0) }) else { throw AxisLocalModelImportWireError.invalidWire }
    let decoded: Any
    do { decoded = try JSONSerialization.jsonObject(with: raw) }
    catch { throw AxisLocalModelImportWireError.invalidWire }
    guard let array = decoded as? [Any], array.count == count,
          try canonical(array) == raw else { throw AxisLocalModelImportWireError.invalidWire }
    return array
}

struct AxisLocalModelImportScope: Equatable {
    let actor: String
    let journalId: String
    let runtimeId: String
    let instanceId: String
    let registryId: String

    init(actor: String, journalId: String, runtimeId: String, instanceId: String, registryId: String) throws {
        try requireWire(actor == "host-admin" && [journalId,runtimeId,instanceId,registryId].allSatisfy(hex))
        self.actor = actor
        self.journalId = journalId
        self.runtimeId = runtimeId
        self.instanceId = instanceId
        self.registryId = registryId
    }
    fileprivate var fields: [Any] { [actor,journalId,runtimeId,instanceId,registryId] }
}

struct AxisLocalModelImportLease: Equatable {
    static let maxLifetimeMs: Int64 = 120_000
    let scope: AxisLocalModelImportScope
    let intent: String
    let nonce: String
    let issuedAtMs: Int64
    let expiresAtMs: Int64
    let leaseDigest: String

    init(scope: AxisLocalModelImportScope, intent: String, nonce: String, issuedAtMs: Int64, expiresAtMs: Int64) throws {
        try requireWire(hex(intent) && hex(nonce) && intent != nonce &&
                       issuedAtMs > 0 && expiresAtMs > issuedAtMs &&
                       expiresAtMs <= maxTime && expiresAtMs - issuedAtMs <= Self.maxLifetimeMs)
        self.scope = scope
        self.intent = intent
        self.nonce = nonce
        self.issuedAtMs = issuedAtMs
        self.expiresAtMs = expiresAtMs
        self.leaseDigest = try digest([leaseSchema,importAction] + scope.fields + [intent,nonce,issuedAtMs,expiresAtMs])
    }
    fileprivate var fields: [Any] {
        [leaseSchema,importAction] + scope.fields + [intent,nonce,issuedAtMs,expiresAtMs]
    }
    func encode() throws -> Data { try canonical(fields + [leaseDigest]) }
    static func decode(_ raw: Data) throws -> Self {
        let a = try parseArray(raw,count:12)
        try requireWire(string(a[0]) == leaseSchema && string(a[1]) == importAction)
        let scope = try AxisLocalModelImportScope(actor:string(a[2]),journalId:hexField(a[3]),
            runtimeId:hexField(a[4]),instanceId:hexField(a[5]),registryId:hexField(a[6]))
        let lease = try Self(scope:scope,intent:hexField(a[7]),nonce:hexField(a[8]),
            issuedAtMs:integer(a[9]),expiresAtMs:integer(a[10]))
        try requireWire(hexField(a[11]) == lease.leaseDigest)
        return lease
    }
    func check(scope expected: AxisLocalModelImportScope,nowMs: Int64) throws {
        guard scope == expected else { throw AxisLocalModelImportWireError.scopeMismatch }
        guard issuedAtMs <= nowMs && nowMs < expiresAtMs else { throw AxisLocalModelImportWireError.expired }
    }
}

/// FD identity metadata uses decimal strings for inode/dev/time, preserving
/// the native exact values without JSON/JavaScript floating point coercion.
/// No URL, filename, path, bookmark, token or raw descriptor number in wire.
struct AxisLocalModelImportFDMetadata: Equatable {
    let device: Int64
    let inode: UInt64
    let owner: UInt64
    let mode: UInt64
    let links: UInt64
    let sizeBytes: Int64
    let mtimeSec: Int64
    let mtimeNsec: Int64
    let ctimeSec: Int64
    let ctimeNsec: Int64

    init(device: Int64,inode: UInt64,owner: UInt64,mode: UInt64,links: UInt64,sizeBytes: Int64,
         mtimeSec: Int64,mtimeNsec: Int64,ctimeSec: Int64,ctimeNsec: Int64) throws {
        try requireWire(device >= Int64(Int32.min) && device <= Int64(Int32.max) &&
                        inode > 0 && owner <= UInt64(UInt32.max) && mode <= UInt64(UInt16.max) &&
                        (mode & UInt64(S_IFMT)) == UInt64(S_IFREG) && (mode & 0o022) == 0 &&
                        links == 1 && sizeBytes >= 24 && sizeBytes <= 8 * 1024 * 1024 * 1024 &&
                        (-maxTime...maxTime).contains(mtimeSec) && (-maxTime...maxTime).contains(ctimeSec) &&
                        (0..<1_000_000_000).contains(mtimeNsec) && (0..<1_000_000_000).contains(ctimeNsec))
        self.device = device
        self.inode = inode
        self.owner = owner
        self.mode = mode
        self.links = links
        self.sizeBytes = sizeBytes
        self.mtimeSec = mtimeSec
        self.mtimeNsec = mtimeNsec
        self.ctimeSec = ctimeSec
        self.ctimeNsec = ctimeNsec
    }
    fileprivate var fields: [Any] {
        [String(device),String(inode),String(owner),String(mode),String(links),String(sizeBytes),
         String(mtimeSec),String(mtimeNsec),String(ctimeSec),String(ctimeNsec)]
    }
    fileprivate static func decode(_ a: [Any]) throws -> Self {
        try requireWire(a.count == 10)
        return try Self(device:signedDecimal(a[0]),inode:unsignedDecimal(a[1]),owner:unsignedDecimal(a[2]),
            mode:unsignedDecimal(a[3]),links:unsignedDecimal(a[4]),sizeBytes:signedDecimal(a[5]),
            mtimeSec:signedDecimal(a[6]),mtimeNsec:signedDecimal(a[7]),
            ctimeSec:signedDecimal(a[8]),ctimeNsec:signedDecimal(a[9]))
    }

    /// Native sender/receiver each call independently on their own live
    /// descriptor. XPC recipient must ensure FD_CLOEXEC on its received copy
    /// before calling. Caller owns/retains/closes the actual FD.
    static func inspectReadOnlyFD(_ fd: Int32) throws -> Self {
        let flags = Darwin.fcntl(fd,F_GETFL)
        let fdFlags = Darwin.fcntl(fd,F_GETFD)
        var info = stat()
        guard fd >= 0, flags >= 0, (flags & O_ACCMODE) == O_RDONLY,
              fdFlags >= 0, (fdFlags & FD_CLOEXEC) != 0,
              Darwin.fstat(fd,&info) == 0, info.st_uid == Darwin.getuid() else {
            throw AxisLocalModelImportWireError.fdMismatch
        }
        do {
            func metadata(_ st: stat) throws -> Self {
                guard st.st_uid == Darwin.getuid() else { throw AxisLocalModelImportWireError.fdMismatch }
                return try Self(device:Int64(st.st_dev),inode:UInt64(st.st_ino),
                    owner:UInt64(st.st_uid),mode:UInt64(st.st_mode),links:UInt64(st.st_nlink),sizeBytes:Int64(st.st_size),
                    mtimeSec:Int64(st.st_mtimespec.tv_sec),mtimeNsec:Int64(st.st_mtimespec.tv_nsec),
                    ctimeSec:Int64(st.st_ctimespec.tv_sec),ctimeNsec:Int64(st.st_ctimespec.tv_nsec))
            }
            let before = try metadata(info)
            var header = Data(count:24)
            try header.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { throw AxisLocalModelImportWireError.fdMismatch }
                var offset = 0
                while offset < raw.count {
                    let n = Darwin.pread(fd,base.advanced(by:offset),raw.count-offset,off_t(offset))
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { throw AxisLocalModelImportWireError.fdMismatch }
                    offset += n
                }
            }
            // Receiver independently verifies the bounded header too; this
            // still is not a complete GGUF parser or a runtime test.
            guard header.prefix(4) == Data([0x47,0x47,0x55,0x46]),
                  header[5] == 0,header[6] == 0,header[7] == 0,
                  header[4] == 2 || header[4] == 3 else {
                throw AxisLocalModelImportWireError.fdMismatch
            }
            var after = stat()
            guard Darwin.fstat(fd,&after) == 0, try metadata(after) == before else {
                throw AxisLocalModelImportWireError.fdMismatch
            }
            return before
        } catch { throw AxisLocalModelImportWireError.fdMismatch }
    }
}

struct AxisLocalModelImportOffer: Equatable {
    let leaseDigest: String
    let intent: String
    let nonce: String
    let metadata: AxisLocalModelImportFDMetadata
    let offerDigest: String

    init(lease: AxisLocalModelImportLease, metadata: AxisLocalModelImportFDMetadata) throws {
        leaseDigest = lease.leaseDigest
        intent = lease.intent
        nonce = lease.nonce
        self.metadata = metadata
        offerDigest = try digest([offerSchema,importAction,lease.leaseDigest,lease.intent,lease.nonce] + metadata.fields)
    }
    fileprivate var fields: [Any] { [offerSchema,importAction,leaseDigest,intent,nonce] + metadata.fields }
    func encode() throws -> Data { try canonical(fields + [offerDigest]) }
    static func decode(_ raw: Data,lease: AxisLocalModelImportLease) throws -> Self {
        let a = try parseArray(raw,count:16)
        try requireWire(string(a[0]) == offerSchema && string(a[1]) == importAction &&
            hexField(a[2]) == lease.leaseDigest && hexField(a[3]) == lease.intent && hexField(a[4]) == lease.nonce)
        let offer = try Self(lease:lease,metadata:AxisLocalModelImportFDMetadata.decode(Array(a[5..<15])))
        try requireWire(hexField(a[15]) == offer.offerDigest)
        return offer
    }
    func verifyReceivedFD(_ fd: Int32,lease: AxisLocalModelImportLease,expectedScope: AxisLocalModelImportScope,nowMs: Int64) throws {
        try lease.check(scope:expectedScope,nowMs:nowMs)
        guard leaseDigest == lease.leaseDigest,intent == lease.intent,nonce == lease.nonce else {
            throw AxisLocalModelImportWireError.scopeMismatch
        }
        guard try AxisLocalModelImportFDMetadata.inspectReadOnlyFD(fd) == metadata else {
            throw AxisLocalModelImportWireError.fdMismatch
        }
    }
}

struct AxisLocalModelImportCancel: Equatable {
    let leaseDigest: String
    let intent: String
    let nonce: String
    let cancelDigest: String
    init(lease: AxisLocalModelImportLease) throws {
        leaseDigest = lease.leaseDigest
        intent = lease.intent
        nonce = lease.nonce
        cancelDigest = try digest([cancelSchema,importAction,lease.leaseDigest,lease.intent,lease.nonce])
    }
    fileprivate var fields: [Any] { [cancelSchema,importAction,leaseDigest,intent,nonce] }
    func encode() throws -> Data { try canonical(fields + [cancelDigest]) }
    static func decode(_ raw: Data,lease: AxisLocalModelImportLease) throws -> Self {
        let a = try parseArray(raw,count:6)
        let cancel = try Self(lease:lease)
        try requireWire(string(a[0]) == cancelSchema && string(a[1]) == importAction &&
            hexField(a[2]) == lease.leaseDigest && hexField(a[3]) == lease.intent &&
            hexField(a[4]) == lease.nonce && hexField(a[5]) == cancel.cancelDigest)
        return cancel
    }
}

enum AxisLocalModelImportResponseState: String {
    case accepted, committed, cancelled, rejected, unknown
}

/// Owner registry receipt content, not proof that a registration occurred.
/// Actual owner must compute the artifact digest independently and commit
/// its one authoritative ledger before returning a signed peer response.
struct AxisLocalModelImportReceipt: Equatable {
    let profileId: String
    let descriptorDigest: String
    let weightDigest: String
    let sizeBytes: Int64
    init(profileId: String,descriptorDigest: String,weightDigest: String,sizeBytes: Int64) throws {
        try requireWire([profileId,descriptorDigest,weightDigest].allSatisfy(hex) &&
                        sizeBytes >= 24 && sizeBytes <= 8 * 1024 * 1024 * 1024)
        self.profileId = profileId
        self.descriptorDigest = descriptorDigest
        self.weightDigest = weightDigest
        self.sizeBytes = sizeBytes
    }
    fileprivate var fields: [Any] { [profileId,descriptorDigest,weightDigest,String(sizeBytes)] }
    fileprivate static func decode(_ value: Any) throws -> Self {
        guard let a = value as? [Any], a.count == 4 else { throw AxisLocalModelImportWireError.invalidWire }
        return try Self(profileId:hexField(a[0]),descriptorDigest:hexField(a[1]),
            weightDigest:hexField(a[2]),sizeBytes:signedDecimal(a[3]))
    }
}

struct AxisLocalModelImportResponse: Equatable {
    let leaseDigest: String
    let intent: String
    let nonce: String
    let offerDigest: String?
    let state: AxisLocalModelImportResponseState
    let receipt: AxisLocalModelImportReceipt?
    let responseDigest: String
    init(lease: AxisLocalModelImportLease,offer: AxisLocalModelImportOffer?,
         state: AxisLocalModelImportResponseState,receipt: AxisLocalModelImportReceipt? = nil) throws {
        if let offer = offer {
            try requireWire(offer.leaseDigest == lease.leaseDigest && offer.intent == lease.intent && offer.nonce == lease.nonce)
        }
        if state == .accepted || state == .committed {
            try requireWire(offer != nil)
        }
        if state == .committed {
            try requireWire(receipt != nil && receipt?.sizeBytes == offer?.metadata.sizeBytes)
        } else {
            try requireWire(receipt == nil)
        }
        leaseDigest = lease.leaseDigest
        intent = lease.intent
        nonce = lease.nonce
        offerDigest = offer?.offerDigest
        self.state = state
        self.receipt = receipt
        responseDigest = try digest([responseSchema,importAction,lease.leaseDigest,lease.intent,lease.nonce,
            (offer?.offerDigest as Any?) ?? NSNull(),state.rawValue,(receipt?.fields as Any?) ?? NSNull()])
    }
    fileprivate var fields: [Any] {
        [responseSchema,importAction,leaseDigest,intent,nonce,(offerDigest as Any?) ?? NSNull(),
         state.rawValue,(receipt?.fields as Any?) ?? NSNull()]
    }
    func encode() throws -> Data { try canonical(fields + [responseDigest]) }
    static func decode(_ raw: Data,lease: AxisLocalModelImportLease,offer: AxisLocalModelImportOffer?) throws -> Self {
        let a = try parseArray(raw,count:9)
        try requireWire(string(a[0]) == responseSchema && string(a[1]) == importAction &&
            hexField(a[2]) == lease.leaseDigest && hexField(a[3]) == lease.intent && hexField(a[4]) == lease.nonce)
        if let offer = offer { try requireWire(hexField(a[5]) == offer.offerDigest) }
        else { try requireWire(a[5] is NSNull) }
        guard let state = AxisLocalModelImportResponseState(rawValue:try string(a[6])) else {
            throw AxisLocalModelImportWireError.invalidWire
        }
        let receipt = a[7] is NSNull ? nil : try AxisLocalModelImportReceipt.decode(a[7])
        let response = try Self(lease:lease,offer:offer,state:state,receipt:receipt)
        try requireWire(hexField(a[8]) == response.responseDigest)
        return response
    }
}

// The source-only native state machine must not mint a real picker grant.
// Future production adapter must first prove both peers via OS-backed code
// signing requirements from an authenticated sealed manifest; the loader,
// peer connection and real owner durable replay ledger do not exist here.
final class AxisLocalModelImportWireSession {
    private let lock = NSLock()
    private let lease: AxisLocalModelImportLease
    private var lastNowMs: Int64
    private var offer: AxisLocalModelImportOffer?
    private var accepted = false
    private var postTransferVerified = false
    private var cancelRequested = false
    private var terminal = false

    private init(lease: AxisLocalModelImportLease,nowMs: Int64) {
        self.lease = lease
        self.lastNowMs = nowMs
    }

    /// Fail closed deliberately. No caller-provided team, PID, raw manifest,
    /// ad-hoc signature or Boolean can authorize opening the native picker.
    static func beginProduction(lease: AxisLocalModelImportLease,
                                expectedScope: AxisLocalModelImportScope,
                                nowMs: Int64) throws -> AxisLocalModelImportWireSession {
        try lease.check(scope:expectedScope,nowMs:nowMs)
        throw AxisLocalModelImportWireError.peerNotVerified
    }

    /// Even a completely valid synthetic wire never creates an executable
    /// file grant or authorizing intent. Future peer adapter must own this gate.
    func authorizedFileIntent() throws -> AxisLocalModelFileIntent {
        throw AxisLocalModelImportWireError.syntheticOnly
    }

    var evidenceLabel: String { "synthetic_wire_validated_not_authorized" }

    #if AXIS_LOCAL_MODEL_IMPORT_WIRE_TEST
    /// Ephemeral synthetic anti-replay fixture, not an owner authority or
    /// durable replay journal. Uses separate intent/nonce sets, no replacement.
    final class SyntheticReplayLedger {
        private let lock = NSLock()
        private var intents = Set<String>()
        private var nonces = Set<String>()
        fileprivate func claim(_ lease: AxisLocalModelImportLease) throws {
            lock.lock()
            defer { lock.unlock() }
            guard intents.count < 128, !intents.contains(lease.intent), !nonces.contains(lease.nonce)
            else { throw AxisLocalModelImportWireError.replay }
            intents.insert(lease.intent)
            nonces.insert(lease.nonce)
        }
    }

    static func beginSynthetic(lease: AxisLocalModelImportLease,
                               expectedScope: AxisLocalModelImportScope,nowMs: Int64,
                               ledger: SyntheticReplayLedger) throws -> AxisLocalModelImportWireSession {
        try lease.check(scope:expectedScope,nowMs:nowMs)
        try ledger.claim(lease)
        return AxisLocalModelImportWireSession(lease:lease,nowMs:nowMs)
    }
    #endif

    // Every malformed/out-of-scope/expired/wrong-phase event fences this
    // one-time session. A later read-only owner journal lookup is separate.
    private func transition<T>(expectedScope: AxisLocalModelImportScope,nowMs: Int64,
                               _ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        guard !terminal else { throw AxisLocalModelImportWireError.wrongPhase }
        do {
            // Trusted future native peer supplies current time and a
            // monotonic deadline. Refuse backwards time within this wire.
            guard nowMs >= lastNowMs else { throw AxisLocalModelImportWireError.expired }
            try lease.check(scope:expectedScope,nowMs:nowMs)
            lastNowMs = nowMs
            return try body()
        } catch {
            terminal = true
            throw error
        }
    }

    /// Parsed metadata is not authority. Verify on receiver's *own* FD.
    /// Actual digest/copy/owner registry commit remains a separate operation.
    func observeOffer(_ raw: Data,receivedFD: Int32,expectedScope: AxisLocalModelImportScope,nowMs: Int64) throws {
        try transition(expectedScope:expectedScope,nowMs:nowMs) {
            guard offer == nil,!cancelRequested else { throw AxisLocalModelImportWireError.wrongPhase }
            let incoming = try AxisLocalModelImportOffer.decode(raw,lease:lease)
            try incoming.verifyReceivedFD(receivedFD,lease:lease,expectedScope:expectedScope,nowMs:nowMs)
            offer = incoming
        }
    }

    /// Recheck descriptor identity after transfer; no positive receipt if
    /// the caller's received descriptor changed. The owner must hash bytes and
    /// independently prove source/target consistency before actual commit.
    func recheckReceivedFD(_ fd: Int32,expectedScope: AxisLocalModelImportScope,nowMs: Int64) throws {
        try transition(expectedScope:expectedScope,nowMs:nowMs) {
            guard accepted,!cancelRequested,!postTransferVerified,let offer = offer else {
                throw AxisLocalModelImportWireError.wrongPhase
            }
            try offer.verifyReceivedFD(fd,lease:lease,expectedScope:expectedScope,nowMs:nowMs)
            postTransferVerified = true
        }
    }

    func observeCancel(_ raw: Data,expectedScope: AxisLocalModelImportScope,nowMs: Int64) throws {
        try transition(expectedScope:expectedScope,nowMs:nowMs) {
            guard !cancelRequested else { throw AxisLocalModelImportWireError.wrongPhase }
            _ = try AxisLocalModelImportCancel.decode(raw,lease:lease)
            cancelRequested = true
        }
    }

    func observeResponse(_ raw: Data,expectedScope: AxisLocalModelImportScope,nowMs: Int64) throws -> AxisLocalModelImportResponseState {
        try transition(expectedScope:expectedScope,nowMs:nowMs) {
            let response = try AxisLocalModelImportResponse.decode(raw,lease:lease,offer:offer)
            switch response.state {
            case .accepted:
                guard offer != nil,!accepted,!cancelRequested else { throw AxisLocalModelImportWireError.wrongPhase }
                accepted = true
            case .committed:
                // Cancellation can race an already accepted and postchecked
                // copy. A matching owner receipt can win, never a rerun.
                guard accepted,postTransferVerified,offer != nil else { throw AxisLocalModelImportWireError.wrongPhase }
                terminal = true
            case .cancelled:
                guard cancelRequested else { throw AxisLocalModelImportWireError.wrongPhase }
                terminal = true
            case .rejected:
                guard !accepted else { throw AxisLocalModelImportWireError.wrongPhase }
                terminal = true
            case .unknown:
                // Unknown is terminal for this one-time wire session; no replay,
                // retry, new key, or assumption that owner did not commit.
                terminal = true
            }
            return response.state
        }
    }
}
