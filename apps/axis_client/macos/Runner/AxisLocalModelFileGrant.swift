// Source-only native grant for an explicitly user-selected GGUF. No Flutter
// handler, XPC service, registry, model runtime or production activation.
// Trusted native picker supplies the exact NSOpenPanel URL and independently
// authorized owner intent. An app-scoped URL/bookmark does not authorize AxisHost.
import Foundation
import Darwin

enum AxisLocalModelFileGrantError: String, Error {
    case invalidIntent, expired, cancelled, alreadyUsed
    case invalidSelection, scopeUnavailable, identity, size, format, changed, io
    case transferFailed
}

/// A value from a future authenticated owner lease. Construction alone is
/// not authentication or authorization.
struct AxisLocalModelFileIntent: Equatable {
    static let maxDurationMs: Int64 = 120_000
    let id: String
    let issuedAtMs: Int64
    let expiresAtMs: Int64

    init(id: String, issuedAtMs: Int64, expiresAtMs: Int64) throws {
        guard id.utf8.count == 64,
              id.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              issuedAtMs > 0, expiresAtMs > issuedAtMs,
              expiresAtMs <= 8_640_000_000_000_000,
              expiresAtMs - issuedAtMs <= Self.maxDurationMs else {
            throw AxisLocalModelFileGrantError.invalidIntent
        }
        self.id = id
        self.issuedAtMs = issuedAtMs
        self.expiresAtMs = expiresAtMs
    }

    func valid(at nowMs: Int64) -> Bool {
        issuedAtMs <= nowMs && nowMs < expiresAtMs
    }
}

/// Only display projection. Header preflight is not a complete GGUF parse,
/// successful import, usable model or runtime proof.
struct AxisLocalModelFileGrantPresentation: Equatable {
    let sizeBytes: Int64
    var safeResponse: [String: Any] {
        ["label": "GGUF", "sizeBytes": sizeBytes, "status": "header_checked_only"]
    }
}

/// Single-use native descriptor grant. The original URL and descriptor stay
/// private. A future peer-authenticated XPC receiver may duplicate the borrowed
/// FD but must enforce its own matching lease and return transfer evidence.
/// Never send a file path/bookmark or bearer via HTTP/Flutter.
final class AxisLocalModelFileGrant {
    static let minSize: Int64 = 24
    static let maxSize: Int64 = 8 * 1024 * 1024 * 1024
    let presentation: AxisLocalModelFileGrantPresentation

    private enum State { case available, borrowed, terminal }
    private let lock = NSLock()
    private var state: State = .available
    private var revoked: AxisLocalModelFileGrantError?
    private let selectedURL: URL
    private let original: stat
    private let header: Data
    private let intent: AxisLocalModelFileIntent
    private let wallClock: () -> Int64
    private let monotonicClock: () -> UInt64
    private let deadlineUptime: UInt64
    private var sourceFD: Int32
    private var releaseScope: (() -> Void)?
    private var expiryTask: DispatchWorkItem?

    private static func nowMs() -> Int64 {
        Int64(Date().timeIntervalSince1970 * 1_000)
    }

    // Production acquisition has no injected scope bypass. Future caller
    // must invoke from explicit native picker completion.
    static func openSelectedURL(_ url: URL, intent: AxisLocalModelFileIntent) throws -> AxisLocalModelFileGrant {
        try acquire(url, intent: intent, wallClock: Self.nowMs,
                    monotonicClock: { DispatchTime.now().uptimeNanoseconds },
                    startScope: { url.startAccessingSecurityScopedResource() },
                    stopScope: { url.stopAccessingSecurityScopedResource() }, armExpiry: true)
    }

    #if AXIS_LOCAL_MODEL_FILE_GRANT_TEST
    // Compile-time synthetic fixture seam only; absent in production.
    static func fixtureSelectedURL(_ url: URL, intent: AxisLocalModelFileIntent,
                                   wallClock: @escaping () -> Int64,
                                   monotonicClock: @escaping () -> UInt64,
                                   startScope: () -> Bool,
                                   stopScope: @escaping () -> Void,
                                   autoExpire: Bool = false) throws -> AxisLocalModelFileGrant {
        try acquire(url, intent: intent, wallClock: wallClock,
                    monotonicClock: monotonicClock, startScope: startScope, stopScope: stopScope,
                    armExpiry: autoExpire)
    }
    #endif

    private init(url: URL, fd: Int32, identity: stat, header: Data, intent: AxisLocalModelFileIntent,
                 wallClock: @escaping () -> Int64, monotonicClock: @escaping () -> UInt64,
                 deadlineUptime: UInt64, releaseScope: @escaping () -> Void) {
        selectedURL = url
        sourceFD = fd
        original = identity
        self.header = header
        self.intent = intent
        self.wallClock = wallClock
        self.monotonicClock = monotonicClock
        self.deadlineUptime = deadlineUptime
        self.releaseScope = releaseScope
        presentation = AxisLocalModelFileGrantPresentation(sizeBytes: Int64(identity.st_size))
    }

    private static func acquire(_ url: URL, intent: AxisLocalModelFileIntent,
                                wallClock: @escaping () -> Int64,
                                monotonicClock: @escaping () -> UInt64,
                                startScope: () -> Bool,
                                stopScope: @escaping () -> Void,
                                armExpiry: Bool) throws -> AxisLocalModelFileGrant {
        let now = wallClock()
        guard intent.valid(at: now) else { throw AxisLocalModelFileGrantError.expired }
        let remaining = UInt64(intent.expiresAtMs - now) * 1_000_000
        let (deadline, overflow) = monotonicClock().addingReportingOverflow(remaining)
        guard !overflow else { throw AxisLocalModelFileGrantError.invalidIntent }
        guard url.isFileURL, (url.host ?? "").isEmpty,
              url.query == nil, url.fragment == nil, url.user == nil, url.password == nil,
              !url.hasDirectoryPath, url.path.hasPrefix("/"),
              !url.path.utf8.contains(0) else {
            throw AxisLocalModelFileGrantError.invalidSelection
        }
        guard startScope() else { throw AxisLocalModelFileGrantError.scopeUnavailable }
        var fd: Int32 = -1
        var transferred = false
        defer {
            if !transferred {
                if fd >= 0 { Darwin.close(fd) }
                stopScope()
            }
        }

        // lstat first; final O_NOFOLLOW covers replacement, NONBLOCK avoids
        // hanging if a FIFO is substituted between lstat and open.
        let before = try pathStat(url)
        try validateIdentity(before)
        fd = try url.withUnsafeFileSystemRepresentation { ptr in
            guard let ptr = ptr else { throw AxisLocalModelFileGrantError.invalidSelection }
            return Darwin.open(ptr, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        }
        guard fd >= 0 else { throw AxisLocalModelFileGrantError.io }
        let current = try fdStat(fd)
        try validateIdentity(current)
        try validateReadOnlyFD(fd)
        guard sameIdentity(before,current), sameIdentity(current,try pathStat(url)) else {
            throw AxisLocalModelFileGrantError.changed
        }
        let bytes = try readHeader(fd)
        let final = try fdStat(fd)
        guard sameIdentity(current,final), sameIdentity(final,try pathStat(url)) else {
            throw AxisLocalModelFileGrantError.changed
        }
        guard intent.valid(at: wallClock()), monotonicClock() < deadline else {
            throw AxisLocalModelFileGrantError.expired
        }
        transferred = true
        let grant = AxisLocalModelFileGrant(url: url, fd: fd, identity: current, header: bytes,
                                           intent: intent, wallClock: wallClock, monotonicClock: monotonicClock,
                                           deadlineUptime: deadline, releaseScope: stopScope)
        if armExpiry { grant.armIdleExpiry() }
        return grant
    }

    private static func pathStat(_ url: URL) throws -> stat {
        var info = stat()
        let result = try url.withUnsafeFileSystemRepresentation { ptr in
            guard let ptr = ptr else { throw AxisLocalModelFileGrantError.invalidSelection }
            return Darwin.lstat(ptr, &info)
        }
        guard result == 0 else { throw AxisLocalModelFileGrantError.io }
        return info
    }

    private static func fdStat(_ fd: Int32) throws -> stat {
        var info = stat()
        guard Darwin.fstat(fd, &info) == 0 else { throw AxisLocalModelFileGrantError.io }
        return info
    }

    private static func validateIdentity(_ info: stat) throws {
        guard (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == Darwin.getuid(),
              info.st_nlink == 1, (info.st_mode & 0o022) == 0 else {
            throw AxisLocalModelFileGrantError.identity
        }
        guard info.st_size >= minSize, info.st_size <= maxSize else {
            throw AxisLocalModelFileGrantError.size
        }
    }

    private static func validateReadOnlyFD(_ fd: Int32) throws {
        let mode = Darwin.fcntl(fd, F_GETFL)
        let status = Darwin.fcntl(fd, F_GETFD)
        guard mode >= 0, (mode & O_ACCMODE) == O_RDONLY,
              status >= 0, (status & FD_CLOEXEC) != 0 else {
            throw AxisLocalModelFileGrantError.identity
        }
    }

    private static func sameIdentity(_ a: stat, _ b: stat) -> Bool {
        a.st_dev == b.st_dev && a.st_ino == b.st_ino &&
        a.st_uid == b.st_uid && a.st_gid == b.st_gid &&
        a.st_mode == b.st_mode && a.st_nlink == b.st_nlink &&
        a.st_size == b.st_size &&
        a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec &&
        a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec &&
        a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec &&
        a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec
    }

    private static func readHeader(_ fd: Int32) throws -> Data {
        var data = Data(count: Int(minSize))
        let count = try data.withUnsafeMutableBytes { raw -> Int in
            guard let base = raw.baseAddress else { throw AxisLocalModelFileGrantError.io }
            var offset = 0
            while offset < raw.count {
                let n = Darwin.pread(fd, base.advanced(by: offset), raw.count - offset, off_t(offset))
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw AxisLocalModelFileGrantError.format }
                offset += n
            }
            return offset
        }
        // Magic and supported little-endian version only, not tensor parsing.
        guard count == Int(minSize), data.prefix(4) == Data([0x47,0x47,0x55,0x46]),
              data[5] == 0, data[6] == 0, data[7] == 0,
              data[4] == 2 || data[4] == 3 else {
            throw AxisLocalModelFileGrantError.format
        }
        return data
    }

    private func leaseValid() -> Bool {
        intent.valid(at: wallClock()) && monotonicClock() < deadlineUptime
    }

    private func revalidate(_ fd: Int32) throws {
        let current = try Self.fdStat(fd)
        let selected = try Self.pathStat(selectedURL)
        try Self.validateIdentity(current)
        try Self.validateIdentity(selected)
        try Self.validateReadOnlyFD(fd)
        guard Self.sameIdentity(original,current), Self.sameIdentity(original,selected),
              try Self.readHeader(fd) == header else {
            throw AxisLocalModelFileGrantError.changed
        }
    }

    /// Synchronous one-time native borrow, off main thread. The callback must
    /// not close/reassign this duplicate and must not return until the future
    /// authenticated peer has safely completed transfer evidence. No owner
    /// commit before the caller also sees successful post-transfer validation.
    func withReadOnlyDescriptor<T>(intentID: String, _ transfer: (Int32) throws -> T) throws -> T {
        lock.lock()
        if let revoked = revoked {
            lock.unlock()
            throw revoked
        }
        guard state == .available else {
            lock.unlock()
            throw AxisLocalModelFileGrantError.alreadyUsed
        }
        if intentID != intent.id || !leaseValid() {
            let error: AxisLocalModelFileGrantError = intentID != intent.id ? .invalidIntent : .expired
            revoked = error == .expired ? .expired : .cancelled
            state = .terminal
            let cleanup = detachLocked()
            lock.unlock()
            Self.cleanup(cleanup)
            throw error
        }
        state = .borrowed
        let fd = sourceFD
        lock.unlock()
        defer { finishBorrow() }

        try revalidate(fd)
        try checkBorrow()
        let duplicate = Darwin.fcntl(fd, F_DUPFD_CLOEXEC, 0)
        guard duplicate >= 0 else { throw AxisLocalModelFileGrantError.io }
        defer { Darwin.close(duplicate) }
        try Self.validateReadOnlyFD(duplicate)
        let value: T
        do { value = try transfer(duplicate) }
        catch {
            try checkBorrow()
            throw AxisLocalModelFileGrantError.transferFailed
        }
        try checkBorrow()
        try revalidate(fd)
        try revalidate(duplicate)
        // Linearize success versus cancellation under the same state lock.
        // A cancellation that won before this point suppresses the result;
        // a later cancellation cannot retroactively revoke a finished borrow.
        try completeBorrow()
        return value
    }

    private func checkBorrow() throws {
        lock.lock()
        defer { lock.unlock() }
        if let revoked = revoked { throw revoked }
        guard state == .borrowed, leaseValid() else { throw AxisLocalModelFileGrantError.expired }
    }

    private func completeBorrow() throws {
        lock.lock()
        defer { lock.unlock() }
        if let revoked = revoked { throw revoked }
        guard state == .borrowed, leaseValid() else { throw AxisLocalModelFileGrantError.expired }
        state = .terminal
    }

    /// Revocation during borrow invalidates the result without closing an fd
    /// used by the callback. Transfer must stop cooperatively; the local
    /// descriptor and scope are released on unwind.
    func cancel() { revoke(.cancelled) }

    private func armIdleExpiry() {
        let task = DispatchWorkItem { [weak self] in self?.revoke(.expired) }
        lock.lock()
        guard state != .terminal else { lock.unlock(); return }
        expiryTask = task
        lock.unlock()
        DispatchQueue.global(qos: .utility).asyncAfter(
            deadline: DispatchTime(uptimeNanoseconds: deadlineUptime), execute: task)
    }

    private func revoke(_ reason: AxisLocalModelFileGrantError) {
        lock.lock()
        guard state != .terminal else { lock.unlock(); return }
        if revoked == nil { revoked = reason }
        if state == .borrowed {
            lock.unlock()
            return
        }
        state = .terminal
        let cleanup = detachLocked()
        lock.unlock()
        Self.cleanup(cleanup)
    }

    private typealias Cleanup = (fd: Int32, scope: (() -> Void)?)
    private func detachLocked() -> Cleanup {
        expiryTask?.cancel()
        expiryTask = nil
        let cleanup = (sourceFD, releaseScope)
        sourceFD = -1
        releaseScope = nil
        return cleanup
    }
    private static func cleanup(_ cleanup: Cleanup) {
        if cleanup.fd >= 0 { Darwin.close(cleanup.fd) }
        cleanup.scope?()
    }
    private func finishBorrow() {
        lock.lock()
        state = .terminal
        let cleanup = detachLocked()
        lock.unlock()
        Self.cleanup(cleanup)
    }
    deinit { cancel() }
}
