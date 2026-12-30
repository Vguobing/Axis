// Alternative native export authority: explicit user-selected DIRECTORY.
// This is intentionally separate from the file-target PowerBox experiment.
// No registration, entitlement change, listing, bookmarks, path persistence,
// automatic fallback or real user data access in this module.
import Cocoa
import CryptoKit
import Darwin

enum AxisDirectoryExportStage: String {
    case selectedURL = "selected_url", directoryOpen = "directory_open"
    case directoryIdentity = "directory_identity", collision = "collision"
    case stageCreate = "stage_create", stageWrite = "stage_write"
    case stageVerify = "stage_verify", publication, cleanup
}

struct AxisDirectoryExportFailure: Error {
    let code: AxisConversationSaveError
    let stage: AxisDirectoryExportStage
}

private func directoryFailure(_ code: AxisConversationSaveError,
                              _ stage: AxisDirectoryExportStage) -> AxisDirectoryExportFailure {
    AxisDirectoryExportFailure(code: code, stage: stage)
}

private final class AxisDirectoryExportTarget {
    let name: String
    let fd: Int32
    private let url: URL
    private let scoped: Bool
    private let identity: stat

    init(url: URL, basename: String) throws {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              url.query == nil, url.fragment == nil, url.user == nil, url.password == nil,
              url.path.hasPrefix("/"), url.path != "/", url.path.utf8.count < 4096,
              !url.path.utf8.contains(0),
              AxisConversationSaveIntent.safeBasename(basename),
              !url.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
        else { throw directoryFailure(.unsafeDestination, .selectedURL) }
        // A PowerBox URL can already grant transient access. A false result
        // here is not proof of denial (a regular selected URL may need no
        // security-scope start). The exact open below is the authority check.
        let scoped = url.startAccessingSecurityScopedResource()
        do {
            let fd = try Self.openExactDirectory(url.path)
            do {
                var info = stat()
                guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
                    throw directoryFailure(.unsafeDestination, .directoryIdentity)
                }
                try Self.requireAbsent(fd, basename)
                self.identity = info
                self.fd = fd
                self.url = url
                self.scoped = scoped
                self.name = basename
            } catch { _ = close(fd); throw error }
        } catch {
            if scoped { url.stopAccessingSecurityScopedResource() }
            throw error
        }
    }

    deinit {
        _ = close(fd)
        if scoped { url.stopAccessingSecurityScopedResource() }
    }

    private static func openExactDirectory(_ path: String) throws -> Int32 {
        // Apple SDK sys/fcntl.h: O_NOFOLLOW_ANY means no symlinks in the
        // entire path. Single open avoids opening any ancestor separately:
        // PowerBox grants the selected directory, not its parents.
        // Unsupported flags or denied access fail closed; no fallback.
        let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        guard fd >= 0 else { throw directoryFailure(.unsafeDestination, .directoryOpen) }
        return fd
    }

    private static func requireAbsent(_ fd: Int32, _ name: String) throws {
        var info = stat()
        if fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            throw directoryFailure(.destinationExists, .collision)
        }
        guard errno == ENOENT else { throw directoryFailure(.unsafeDestination, .collision) }
    }

    func validate() throws {
        let reopened = try Self.openExactDirectory(url.path)
        defer { _ = close(reopened) }
        var info = stat()
        guard fstat(reopened, &info) == 0, info.st_dev == identity.st_dev,
              info.st_ino == identity.st_ino, (info.st_mode & S_IFMT) == S_IFDIR else {
            throw directoryFailure(.unsafeDestination, .directoryIdentity)
        }
        try Self.requireAbsent(fd, name)
    }

    func publish(_ bytes: Data, beforePublish: (() throws -> Void)? = nil) throws {
        try validate()
        // A randomly named private staging DIRECTORY isolates the payload
        // from other folder writers. It is created exclusively, opened with
        // O_NOFOLLOW and pinned by its inode. No unrelated names are read.
        let temporary = ".axis-export-" + UUID().uuidString.lowercased() + ".partial"
        guard mkdirat(fd, temporary, 0o700) == 0 else {
            throw directoryFailure(.storageDenied, .stageCreate)
        }
        var stagedDirectory = stat()
        guard fstatat(fd, temporary, &stagedDirectory, AT_SYMLINK_NOFOLLOW) == 0,
              (stagedDirectory.st_mode & S_IFMT) == S_IFDIR,
              stagedDirectory.st_mode & 0o777 == 0o700,
              stagedDirectory.st_uid == geteuid()
        else {
            // Cannot prove which directory the name refers to. No cleanup
            // by name, even if a private temp artifact may remain.
            throw directoryFailure(.publicationUncertain, .stageCreate)
        }

        func validateStageDirectory() throws {
            var observed = stat()
            guard fstatat(fd, temporary, &observed, AT_SYMLINK_NOFOLLOW) == 0,
                  observed.st_dev == stagedDirectory.st_dev,
                  observed.st_ino == stagedDirectory.st_ino,
                  (observed.st_mode & S_IFMT) == S_IFDIR,
                  observed.st_mode & 0o777 == 0o700,
                  observed.st_uid == geteuid()
            else { throw directoryFailure(.publicationUncertain, .cleanup) }
        }
        func removeStageDirectory() throws {
            try validateStageDirectory()
            // AT_REMOVEDIR only removes an empty directory. No recursive
            // removal, enumeration, or deletion of a replacement.
            guard unlinkat(fd, temporary, AT_REMOVEDIR) == 0 else {
                throw directoryFailure(.publicationUncertain, .cleanup)
            }
        }

        let directory = openat(fd, temporary, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else {
            try removeStageDirectory()
            throw directoryFailure(.storageDenied, .stageCreate)
        }
        defer { _ = close(directory) }
        var pinnedDirectory = stat()
        guard fstat(directory, &pinnedDirectory) == 0,
              pinnedDirectory.st_dev == stagedDirectory.st_dev,
              pinnedDirectory.st_ino == stagedDirectory.st_ino,
              (pinnedDirectory.st_mode & S_IFMT) == S_IFDIR,
              pinnedDirectory.st_mode & 0o777 == 0o700,
              pinnedDirectory.st_uid == geteuid()
        else { throw directoryFailure(.publicationUncertain, .stageCreate) }

        let stageFD = openat(directory, "payload", O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard stageFD >= 0 else {
            try removeStageDirectory()
            throw directoryFailure(.storageDenied, .stageCreate)
        }
        defer { _ = close(stageFD) }
        var stagedInfo = stat()
        guard fstat(stageFD, &stagedInfo) == 0,
              (stagedInfo.st_mode & S_IFMT) == S_IFREG,
              stagedInfo.st_mode & 0o777 == 0o600, stagedInfo.st_nlink == 1,
              stagedInfo.st_uid == geteuid()
        else {
            // Cannot prove exact payload identity. Leave the 0700 directory
            // intact rather than unlinking a possibly replaced payload.
            throw directoryFailure(.publicationUncertain, .stageVerify)
        }
        var moved = false
        var cleaned = false
        // Only remove the exact payload created by this operation using the
        // pinned staging descriptor. Never unlink the final name or an
        // unknown file in a directory whose identity has changed.
        func cleanStage() throws {
            guard !cleaned else { return }
            try validateStageDirectory()
            var observed = stat()
            if fstatat(directory, "payload", &observed, AT_SYMLINK_NOFOLLOW) == 0 {
                guard !moved, observed.st_dev == stagedInfo.st_dev,
                      observed.st_ino == stagedInfo.st_ino,
                      (observed.st_mode & S_IFMT) == S_IFREG,
                      observed.st_uid == geteuid(),
                      unlinkat(directory, "payload", 0) == 0
                else { throw directoryFailure(.publicationUncertain, .cleanup) }
            } else {
                guard errno == ENOENT else {
                    throw directoryFailure(.publicationUncertain, .cleanup)
                }
            }
            try removeStageDirectory()
            cleaned = true
        }

        do {
            try bytes.withUnsafeBytes { raw in
                guard let start = raw.baseAddress else { throw directoryFailure(.invalid, .stageWrite) }
                var offset = 0
                while offset < raw.count {
                    let n = Darwin.write(stageFD, start.advanced(by: offset), raw.count - offset)
                    if n < 0 && errno == EINTR { continue }
                    guard n > 0 else { throw directoryFailure(.storageDenied, .stageWrite) }
                    offset += n
                }
            }
            guard fsync(stageFD) == 0 else { throw directoryFailure(.storageDenied, .stageWrite) }
            var info = stat()
            guard fstat(stageFD, &info) == 0, info.st_size == bytes.count,
                  info.st_dev == stagedInfo.st_dev, info.st_ino == stagedInfo.st_ino,
                  (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1,
                  info.st_mode & 0o777 == 0o600, info.st_uid == geteuid()
            else { throw directoryFailure(.storageDenied, .stageVerify) }
            // Verify the exact staged bytes before publishing anything.
            var digest = SHA256()
            var buf = [UInt8](repeating: 0, count: 64 * 1024)
            var offset = 0
            while offset < bytes.count {
                let length = min(buf.count, bytes.count - offset)
                let n = buf.withUnsafeMutableBytes {
                    pread(stageFD, $0.baseAddress, length, off_t(offset))
                }
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw directoryFailure(.storageDenied, .stageVerify) }
                digest.update(data: Data(buf.prefix(n)))
                offset += n
            }
            guard digest.finalize() == SHA256.hash(data: bytes) else {
                throw directoryFailure(.storageDenied, .stageVerify)
            }
            // Optional private fixture callback is nil in production; only
            // compiled test-facing access can inject a concurrent mutation.
            try beforePublish?()
            try validate()
            try validateStageDirectory()
            var currentStage = stat()
            guard fstatat(directory, "payload", &currentStage, AT_SYMLINK_NOFOLLOW) == 0,
                  currentStage.st_dev == info.st_dev, currentStage.st_ino == info.st_ino,
                  currentStage.st_size == info.st_size, (currentStage.st_mode & S_IFMT) == S_IFREG,
                  currentStage.st_mode & 0o777 == 0o600, currentStage.st_uid == geteuid(),
                  currentStage.st_nlink == 1
            else { throw directoryFailure(.publicationUncertain, .stageVerify) }

            // Apple SDK rename(2): RENAME_EXCL returns EEXIST if the
            // destination exists. The pinned private stage and selected
            // directory are on the same volume. No direct write, copy,
            // replacing rename or fallback. Same-UID malicious processes
            // are outside the sandbox's file ownership trust boundary.
            guard renameatx_np(directory, "payload", fd, name, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0 else {
                let renameError = errno
                var exists = stat()
                if fstatat(fd, name, &exists, AT_SYMLINK_NOFOLLOW) == 0 {
                    if exists.st_dev == info.st_dev && exists.st_ino == info.st_ino {
                        moved = true
                        throw directoryFailure(.publicationUncertain, .publication)
                    }
                    throw directoryFailure(.destinationExists, .collision)
                }
                guard errno == ENOENT else { throw directoryFailure(.publicationUncertain, .publication) }
                if renameError == EEXIST { throw directoryFailure(.destinationExists, .collision) }
                throw directoryFailure(.storageDenied, .publication)
            }
            moved = true
            var final = stat()
            guard fstatat(fd, name, &final, AT_SYMLINK_NOFOLLOW) == 0,
                  final.st_dev == info.st_dev, final.st_ino == info.st_ino,
                  final.st_size == info.st_size, (final.st_mode & S_IFMT) == S_IFREG,
                  final.st_mode & 0o777 == 0o600, final.st_uid == geteuid()
            else { throw directoryFailure(.publicationUncertain, .publication) }
            try cleanStage()
            guard fsync(fd) == 0 else { throw directoryFailure(.publicationUncertain, .publication) }
        } catch {
            // A process crash can leave an owner-private hidden .partial
            // directory. Ordinary failures remove only this exact owned
            // payload/empty stage; no later scan or automatic deletion.
            try cleanStage()
            throw error
        }
    }
}

/// Same two-phase single-use semantics as file-target experiment. Handle
/// expiry does not attempt to revoke PowerBox's process sandbox authority;
/// this module simply drops its FD, access scope and permission to write.
@MainActor
final class AxisConversationExportDirectorySave {
    private struct Pending {
        let handle: String
        let deadline: TimeInterval
        let intent: AxisConversationSaveIntent
        let target: AxisDirectoryExportTarget
    }
    private static let ttl: TimeInterval = 60
    private var pending: Pending?
    private var selecting = false
    private var generation = 0
    private var expiration: Task<Void, Never>?
    private let now: () -> TimeInterval
#if AXIS_DIRECTORY_EXPORT_TEST
    var beforePublishForTest: (() throws -> Void)?
#endif

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
    }

    private func clear() {
        pending = nil
        expiration?.cancel()
        expiration = nil
    }

    /// The caller generates a safe unique JSON basename and shows it during
    /// the explicit folder chooser. User authorization covers that basename
    /// only; no alternative folder or name is silently selected.
    func select(_ intent: AxisConversationSaveIntent,
                choose: @MainActor (String) async -> URL?) async throws -> String {
        guard !selecting else { throw AxisConversationSaveError.busy }
        clear()
        generation &+= 1
        let stamp = generation
        selecting = true
        defer { selecting = false }
        let url = await choose(intent.basename)
        guard stamp == generation else { throw AxisConversationSaveError.scopeChanged }
        guard let url else { throw AxisConversationSaveError.cancelled }
        let target = try AxisDirectoryExportTarget(url: url, basename: intent.basename)
        let time = now()
        guard time.isFinite, time >= 0, (time + Self.ttl).isFinite else {
            throw AxisConversationSaveError.expired
        }
        let handle = UUID().uuidString.lowercased()
        pending = Pending(handle: handle, deadline: time + Self.ttl, intent: intent, target: target)
        expiration = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(Self.ttl * 1_000_000_000)) }
            catch { return }
            if self?.pending?.handle == handle { self?.clear() }
        }
        return handle
    }

    func cancelAll() {
        generation &+= 1
        clear()
    }

    func cancel(_ handle: String) {
        if pending?.handle == handle { clear() }
    }

    /// Immediately before invoking, caller must revalidate the same export
    /// scope after the user selected a folder. Consumes handle on all results.
    func commit(_ handle: String, bytes: Data) throws {
        guard let selected = pending, selected.handle == handle else { throw AxisConversationSaveError.expired }
        clear()
        let time = now()
        guard time.isFinite, time >= selected.deadline - Self.ttl,
              time < selected.deadline else { throw AxisConversationSaveError.expired }
        guard selected.intent.verifies(bytes) else { throw AxisConversationSaveError.invalid }
#if AXIS_DIRECTORY_EXPORT_TEST
        try selected.target.publish(bytes, beforePublish: beforePublishForTest)
#else
        try selected.target.publish(bytes)
#endif
    }
}

@MainActor
enum AxisConversationExportDirectoryPanel {
    static func choose(basename: String, english: Bool, window: NSWindow?) async -> URL? {
        guard AxisConversationSaveIntent.safeBasename(basename) else { return nil }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        panel.canCreateDirectories = false
        panel.title = english ? "Choose export folder" : "选择会话导出文件夹"
        panel.prompt = english ? "Allow this folder" : "授权此文件夹"
        panel.message = english
            ? "Conversation text may contain sensitive content. Allow access only to a folder you trust. One new JSON file will be created: " + basename + ". Existing files will not be replaced."
            : "会话原文可能含有敏感内容。仅授权你信任的文件夹，本次仅创建一个新 JSON 文件：" + basename + "。不会覆盖已有文件。"
        return await withCheckedContinuation { continuation in
            let completion: (NSApplication.ModalResponse) -> Void = { response in
                continuation.resume(returning: response == .OK && panel.urls.count == 1 ? panel.url : nil)
            }
            if let window { panel.beginSheetModal(for: window, completionHandler: completion) }
            else { panel.begin(completionHandler: completion) }
        }
    }
}
