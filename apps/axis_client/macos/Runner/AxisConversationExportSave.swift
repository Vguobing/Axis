// Native save boundary for an explicitly requested desktop conversation
// export. No registration, entitlement changes or automatic writes here.
// Integration requires com.apple.security.files.user-selected.read-write,
// explicit NSSavePanel consent, and Dart scope revalidation before commit.
import Cocoa
import CryptoKit
import Darwin
import UniformTypeIdentifiers

enum AxisConversationSaveError: String, Error {
    case invalid, cancelled, busy, expired, scopeChanged
    case destinationExists = "destination_exists"
    case unsafeDestination = "unsafe_destination"
    case storageDenied = "storage_denied"
    case publicationUncertain = "publication_uncertain"
    // Never forward NSError, errno, paths, digest, or transcript to UI/logs.
}

struct AxisConversationSaveIntent {
    static let maxBytes = 8 * 1024 * 1024
    let digest: String
    let count: Int
    let basename: String

    init(digest: String, count: Int, basename: String) throws {
        guard digest.utf8.count == 64,
              digest.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
              count > 0, count <= Self.maxBytes,
              Self.safeBasename(basename)
        else { throw AxisConversationSaveError.invalid }
        self.digest = digest
        self.count = count
        self.basename = basename
    }

    static func safeBasename(_ name: String) -> Bool {
        // Unicode letters, marks, and numbers allow a meaningful Chinese
        // filename. Permit only a small set of punctuation and no hidden,
        // dot-segment, separator, colon, bidirectional/control, or NUL names.
        guard name.utf8.count <= 180, name.hasSuffix(".json"),
              name.utf8.elementsEqual(name.precomposedStringWithCanonicalMapping.utf8),
              name.unicodeScalars.first.map({ CharacterSet.alphanumerics.contains($0) }) == true,
              name != ".json" else { return false }
        let prefix = name.dropLast(5)
        guard !prefix.isEmpty, prefix.last != " ", prefix.last != "." else { return false }
        let punctuation = CharacterSet(charactersIn: " ._-")
        return name.unicodeScalars.allSatisfy {
            CharacterSet.alphanumerics.contains($0) ||
            CharacterSet.nonBaseCharacters.contains($0) || punctuation.contains($0)
        }
    }

    static func hash(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    func verifies(_ data: Data) -> Bool {
        data.count == count && Self.hash(data) == digest
    }
}

/// An opened directory descriptor keeps the user-selected directory identity
/// pinned. Open every parent with O_NOFOLLOW (including ancestors); reject any
/// symbolic-link component rather than resolving to a different destination.
/// No bookmark, path persistence, string interpolation into shell, or fd leak.
private final class AxisSelectedExportDestination {
    let parentPath: String
    let basename: String
    let fd: Int32
    let device: dev_t
    let inode: ino_t

    init(_ url: URL) throws {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              url.query == nil, url.fragment == nil, url.user == nil, url.password == nil,
              url.path.hasPrefix("/"), url.path.utf8.count < 4096,
              !url.path.utf8.contains(0), !url.hasDirectoryPath
        else { throw AxisConversationSaveError.unsafeDestination }
        var parts = url.path.components(separatedBy: "/")
        guard parts.first == "" else { throw AxisConversationSaveError.unsafeDestination }
        parts.removeFirst()
        guard let basename = parts.popLast(),
              AxisConversationSaveIntent.safeBasename(basename),
              !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }),
              !parts.isEmpty
        else { throw AxisConversationSaveError.unsafeDestination }
        let parentPath = "/" + parts.joined(separator: "/")
        let opened = try Self.openDirectory(parentPath)
        var info = stat()
        guard fstat(opened, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
            close(opened)
            throw AxisConversationSaveError.unsafeDestination
        }
        do { try Self.requireAbsent(opened, basename) }
        catch { close(opened); throw error }
        self.parentPath = parentPath
        self.basename = basename
        self.fd = opened
        self.device = info.st_dev
        self.inode = info.st_ino
    }

    deinit { close(fd) }

    private static func openDirectory(_ path: String) throws -> Int32 {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        var current = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard current >= 0 else { throw AxisConversationSaveError.unsafeDestination }
        for part in parts {
            let child = String(part)
            guard child != "." && child != ".." else {
                close(current)
                throw AxisConversationSaveError.unsafeDestination
            }
            let next = openat(current, child, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            close(current)
            guard next >= 0 else { throw AxisConversationSaveError.unsafeDestination }
            current = next
        }
        return current
    }

    private static func requireAbsent(_ directory: Int32, _ name: String) throws {
        var info = stat()
        if fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 {
            throw AxisConversationSaveError.destinationExists
        }
        guard errno == ENOENT else { throw AxisConversationSaveError.unsafeDestination }
    }

    func validate() throws {
        // Check the original parent path still identifies the pinned directory,
        // then use the descriptor as the only publication authority.
        let reopened = try Self.openDirectory(parentPath)
        defer { close(reopened) }
        var info = stat()
        guard fstat(reopened, &info) == 0, info.st_dev == device, info.st_ino == inode else {
            throw AxisConversationSaveError.unsafeDestination
        }
        try Self.requireAbsent(fd, basename)
    }

    func verifyPublished(_ source: stat) throws {
        var info = stat()
        guard fstatat(fd, basename, &info, AT_SYMLINK_NOFOLLOW) == 0,
              (info.st_mode & S_IFMT) == S_IFREG,
              info.st_dev == source.st_dev, info.st_ino == source.st_ino,
              info.st_size == source.st_size
        else { throw AxisConversationSaveError.publicationUncertain }
    }
}

private enum AxisAtomicExportPublisher {
    /// Stage in a private app temporary directory. A hard link publishes
    /// a fully written regular file in one exclusive directory operation:
    /// EEXIST never overwrites; EXDEV/unsupported FS/sandbox denial aborts.
    /// Unlike a direct O_EXCL write, no partial destination ever appears.
    /// No fallback to rename-replace, copying, or writing the chosen URL.
    static func publish(_ bytes: Data, to destination: AxisSelectedExportDestination,
                        temporaryRoot: URL) throws {
        try destination.validate()
        let canonicalRoot = temporaryRoot.resolvingSymlinksInPath().path
        var template = Array((canonicalRoot + "/axis-export.XXXXXX").utf8CString)
        guard let stagePath = template.withUnsafeMutableBufferPointer({ buffer in
            mkdtemp(buffer.baseAddress!).map { String(cString: $0) }
        }) else { throw AxisConversationSaveError.storageDenied }
        let stage = open(stagePath, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard stage >= 0 else {
            _ = rmdir(stagePath)
            throw AxisConversationSaveError.storageDenied
        }
        var cleaned = false
        defer {
            if !cleaned {
                _ = unlinkat(stage, "payload", 0)
                _ = rmdir(stagePath)
            }
            _ = close(stage)
        }
        let source = openat(stage, "payload", O_RDWR | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard source >= 0 else { throw AxisConversationSaveError.storageDenied }
        defer { _ = close(source) }

        try bytes.withUnsafeBytes { raw in
            guard let start = raw.baseAddress else { throw AxisConversationSaveError.invalid }
            var offset = 0
            while offset < raw.count {
                let n = Darwin.write(source, start.advanced(by: offset), raw.count - offset)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw AxisConversationSaveError.storageDenied }
                offset += n
            }
        }
        guard fsync(source) == 0 else { throw AxisConversationSaveError.storageDenied }
        var info = stat()
        guard fstat(source, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_nlink == 1, info.st_size == bytes.count,
              info.st_mode & 0o777 == 0o600
        else { throw AxisConversationSaveError.storageDenied }
        // Read back from the exact private FD before publication. Never read
        // the user-selected destination or any pre-existing file's contents.
        var digest = SHA256()
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        var offset = 0
        while offset < bytes.count {
            let length = min(buffer.count, bytes.count - offset)
            let n = buffer.withUnsafeMutableBytes {
                pread(source, $0.baseAddress, length, off_t(offset))
            }
            if n < 0 && errno == EINTR { continue }
            guard n > 0 else { throw AxisConversationSaveError.storageDenied }
            digest.update(data: Data(buffer.prefix(n)))
            offset += n
        }
        guard digest.finalize() == SHA256.hash(data: bytes) else {
            throw AxisConversationSaveError.storageDenied
        }
        try destination.validate()
        guard linkat(stage, "payload", destination.fd, destination.basename, 0) == 0 else {
            let linkError = errno
            var observed = stat()
            if fstatat(destination.fd, destination.basename, &observed, AT_SYMLINK_NOFOLLOW) == 0 {
                if observed.st_dev == info.st_dev && observed.st_ino == info.st_ino {
                    // A filesystem may report a failure after committing.
                    throw AxisConversationSaveError.publicationUncertain
                }
                throw AxisConversationSaveError.destinationExists
            }
            guard errno == ENOENT else { throw AxisConversationSaveError.publicationUncertain }
            if linkError == EEXIST { throw AxisConversationSaveError.destinationExists }
            // The destination is absent; no fallback to a direct copy.
            throw AxisConversationSaveError.storageDenied
        }
        try destination.verifyPublished(info)
        // A failure after link means the exact publication is uncertain; the
        // chosen final file is never removed or modified to recover.
        guard fsync(destination.fd) == 0,
              unlinkat(stage, "payload", 0) == 0,
              rmdir(stagePath) == 0
        else { throw AxisConversationSaveError.publicationUncertain }
        cleaned = true
    }
}

/// One in-memory pending consent, one use, one minute. Native selection is
/// separated from commit so Dart can verify its captured scope is still
/// current after the panel returns. A new selection invalidates an older
/// handle; duplicates/expired handles never write. MainActor serializes
/// selection and commit, and a timer drops unused path/descriptor authority.
@MainActor
final class AxisConversationExportSave {
    private struct Pending {
        let handle: String
        let deadline: TimeInterval
        let destination: AxisSelectedExportDestination
        let intent: AxisConversationSaveIntent
    }

    private static let ttl: TimeInterval = 60
    private var pending: Pending?
    private var selecting = false
    private var generation = 0
    private var expiration: Task<Void, Never>?
    private let now: () -> TimeInterval
    private let temporaryRoot: URL

    init(now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         temporaryRoot: URL = FileManager.default.temporaryDirectory) {
        self.now = now
        self.temporaryRoot = temporaryRoot
    }

    private func clear() {
        pending = nil
        expiration?.cancel()
        expiration = nil
    }

    // The panel must be invoked only as a result of explicit UI user action.
    // Return only an opaque handle, never a selected path, file, or content.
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
        let destination = try AxisSelectedExportDestination(url)
        let time = now()
        guard time.isFinite, time >= 0, (time + Self.ttl).isFinite else {
            throw AxisConversationSaveError.expired
        }
        let handle = UUID().uuidString.lowercased()
        pending = Pending(handle: handle, deadline: time + Self.ttl,
                          destination: destination, intent: intent)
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

    /// Dart must revalidate the exact selected scope after panel completion
    /// immediately before making this call. This consumes the handle even on
    /// digest mismatch or failure. No automatic retry, overwrite, or fallback.
    func commit(_ handle: String, bytes: Data) throws {
        guard let selection = pending, selection.handle == handle else {
            throw AxisConversationSaveError.expired
        }
        clear()
        let time = now()
        guard time.isFinite, time >= 0, time < selection.deadline,
              time >= selection.deadline - Self.ttl else {
            throw AxisConversationSaveError.expired
        }
        guard selection.intent.verifies(bytes) else { throw AxisConversationSaveError.invalid }
        try AxisAtomicExportPublisher.publish(bytes, to: selection.destination, temporaryRoot: temporaryRoot)
    }
}

@MainActor
enum AxisConversationExportPanel {
    // NSSavePanel may show a replacement dialog for an existing file; the
    // native boundary still rejects every existing destination. A UI caption
    // should tell the user to pick an unused filename.
    static func choose(basename: String, english: Bool, window: NSWindow?) async -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = basename
        panel.allowedContentTypes = [.json]
        panel.allowsOtherFileTypes = false
        panel.canCreateDirectories = false
        panel.isExtensionHidden = false
        panel.title = english ? "Export conversation" : "导出会话"
        panel.message = english
            ? "Conversation text may contain sensitive content. Save only to a trusted location; choose a new filename. Existing files will never be replaced."
            : "会话原文可能含有敏感内容。仅保存到你信任的位置；使用新文件名，不会覆盖已有文件。"
        panel.prompt = english ? "Choose destination" : "选择保存位置"
        return await withCheckedContinuation { continuation in
            let completion: (NSApplication.ModalResponse) -> Void = { response in
                continuation.resume(returning: response == .OK ? panel.url : nil)
            }
            if let window {
                panel.beginSheetModal(for: window, completionHandler: completion)
            } else {
                panel.begin(completionHandler: completion)
            }
        }
    }
}
