// One-time, native-only PowerBox folder preview. No registration, bookmark,
// engine, network, host API, file writes, path arguments or content callbacks.
import Cocoa
import CoreFoundation
import Security
import Darwin
#if !AXIS_LOCAL_PROJECT_PREVIEW_TEST
import FlutterMacOS
#endif

enum AxisLocalPreviewFailure: Error { case denied, changed, unreadable, limited }

private func previewSameObject(_ a: stat, _ b: stat) -> Bool {
    a.st_dev == b.st_dev && a.st_ino == b.st_ino &&
    a.st_birthtimespec.tv_sec == b.st_birthtimespec.tv_sec &&
    a.st_birthtimespec.tv_nsec == b.st_birthtimespec.tv_nsec
}
private func previewSameFile(_ a: stat, _ b: stat) -> Bool {
    previewSameObject(a, b) && a.st_mode == b.st_mode && a.st_uid == b.st_uid &&
    a.st_nlink == b.st_nlink && a.st_size == b.st_size &&
    a.st_mtimespec.tv_sec == b.st_mtimespec.tv_sec && a.st_mtimespec.tv_nsec == b.st_mtimespec.tv_nsec &&
    a.st_ctimespec.tv_sec == b.st_ctimespec.tv_sec && a.st_ctimespec.tv_nsec == b.st_ctimespec.tv_nsec
}

struct AxisLocalPreviewRow {
    let name: String
    let folder: Bool
    let readable: Bool
    fileprivate let evidence: stat
}
struct AxisLocalPreviewListing {
    let rows: [AxisLocalPreviewRow]
    let limited: Bool
}

/// FD is retained for the native-only preview lifetime. Revocation takes
/// effect immediately at every boundary; an already executing OS syscall
/// may finish before the worker releases its last reference.
final class AxisLocalPreviewLease: @unchecked Sendable {
    static let maxRows = 100, maxScanned = 512, maxBytes = 64 * 1024
    let displayPath: String
    private let fd: Int32
    private let root: stat
    private let url: URL
    private let scoped: Bool
    private let lock = NSLock()
    private var revoked = false
    private let expires = ProcessInfo.processInfo.systemUptime + 300

    init(selectedURL: URL) throws {
        let path = selectedURL.path
        let realHome = getpwuid(getuid()).flatMap { $0.pointee.pw_dir }.map { String(cString: $0) }
        guard selectedURL.isFileURL, (selectedURL.host ?? "") == "" || selectedURL.host == "localhost",
              selectedURL.user == nil, selectedURL.password == nil, selectedURL.query == nil, selectedURL.fragment == nil,
              path.hasPrefix("/"), path != "/", path != "/Users", path != NSHomeDirectory(), path != realHome,
              path.utf8.count <= 4096, !path.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }),
              !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { throw AxisLocalPreviewFailure.denied }
        let scoped = selectedURL.startAccessingSecurityScopedResource()
        do {
            var before = stat()
            guard lstat(path, &before) == 0, (before.st_mode & S_IFMT) == S_IFDIR else { throw AxisLocalPreviewFailure.denied }
            let opened = try Self.openRoot(path)
            do {
                var info = stat(), after = stat(), mount = statfs()
                guard fstat(opened, &info) == 0, lstat(path, &after) == 0,
                      previewSameObject(before, info), previewSameObject(info, after),
                      fstatfs(opened, &mount) == 0,
                      (info.st_mode & S_IFMT) == S_IFDIR, info.st_uid == getuid(),
                      (info.st_mode & 0o022) == 0,
                      (mount.f_flags & UInt32(MNT_LOCAL)) != 0 else { throw AxisLocalPreviewFailure.denied }
                self.fd = opened; self.root = info
                self.url = selectedURL; self.scoped = scoped; self.displayPath = path
            } catch { Darwin.close(opened); throw error }
        } catch {
            if scoped { selectedURL.stopAccessingSecurityScopedResource() }
            throw error
        }
    }
    deinit {
        Darwin.close(fd)
        if scoped { url.stopAccessingSecurityScopedResource() }
    }
    func revoke() { lock.lock(); revoked = true; lock.unlock() }
    private func current() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return !revoked && ProcessInfo.processInfo.systemUptime < expires
    }
    private static func openRoot(_ path: String) throws -> Int32 {
        // Darwin's O_NOFOLLOW_ANY rejects symbolic links at any component.
        // No fallback to realpath or the weaker final-component O_NOFOLLOW.
        let result = Darwin.open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard result >= 0 else { throw AxisLocalPreviewFailure.denied }
        return result
    }
    private func validateRoot() throws {
        do {
            guard current() else { throw AxisLocalPreviewFailure.changed }
            let check = try Self.openRoot(displayPath)
            defer { Darwin.close(check) }
            var a = stat(), b = stat()
            guard fstat(check, &a) == 0, fstat(fd, &b) == 0,
                  previewSameObject(root, a), previewSameObject(root, b),
                  (a.st_mode & S_IFMT) == S_IFDIR, a.st_uid == getuid(), (a.st_mode & 0o022) == 0,
                  current() else { throw AxisLocalPreviewFailure.changed }
        } catch {
            // A renamed/replaced root does not regain this grant if it comes back.
            revoke()
            throw AxisLocalPreviewFailure.changed
        }
    }
    private static func safeName(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." && !value.hasPrefix(".") &&
        value.utf8.count <= 255 && !value.contains("/") && !value.contains("\\") &&
        !value.unicodeScalars.contains { $0.value < 32 || $0.value == 127 || [0x061c,0x200b,0x200e,0x200f,0xfeff].contains($0.value) ||
            (0x202a...0x202e).contains($0.value) || (0x2066...0x2069).contains($0.value) }
    }
    private static func textName(_ value: String) -> Bool {
        let name = value.lowercased()
        if ["readme", "license", "makefile"].contains(name) { return true }
        let suffix = (name as NSString).pathExtension
        return ["txt","md","json","yaml","yml","toml","swift","dart","js","ts","mjs",
                "c","h","py","rs","go","css","html","xml","csv"].contains(suffix)
    }
    func listing() throws -> AxisLocalPreviewListing {
        try validateRoot()
        // Open a separate descriptor relative to the authorized FD; dup would
        // share a directory stream offset with the original across refreshes.
        let streamFD = openat(fd, ".", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard streamFD >= 0 else { throw AxisLocalPreviewFailure.unreadable }
        guard let stream = fdopendir(streamFD) else { Darwin.close(streamFD); throw AxisLocalPreviewFailure.unreadable }
        defer { closedir(stream) }
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        var rows: [AxisLocalPreviewRow] = [], scanned = 0, limited = false
        while true {
            guard current() else { throw AxisLocalPreviewFailure.changed }
            if scanned >= Self.maxScanned || rows.count >= Self.maxRows || ProcessInfo.processInfo.systemUptime >= deadline {
                limited = true; break
            }
            errno = 0
            guard let entry = readdir(stream) else {
                if errno != 0 { throw AxisLocalPreviewFailure.unreadable }; break
            }
            scanned += 1
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(validatingUTF8: $0) }
            }
            guard let name, Self.safeName(name) else { continue }
            var info = stat()
            guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0, info.st_dev == root.st_dev else { continue }
            let kind = info.st_mode & S_IFMT
            guard kind == S_IFDIR || kind == S_IFREG else { continue }
            let folder = kind == S_IFDIR
            let readable = !folder && info.st_uid == getuid() && info.st_nlink == 1 && (info.st_mode & 0o022) == 0 &&
                info.st_size >= 0 && info.st_size <= Self.maxBytes && Self.textName(name)
            rows.append(AxisLocalPreviewRow(name: name, folder: folder, readable: readable, evidence: info))
        }
        try validateRoot()
        rows.sort { $0.folder != $1.folder ? $0.folder : $0.name < $1.name }
        return AxisLocalPreviewListing(rows: rows, limited: limited)
    }
    func read(_ row: AxisLocalPreviewRow) throws -> String {
        try validateRoot()
        guard row.readable, !row.folder, Self.safeName(row.name), Self.textName(row.name) else { throw AxisLocalPreviewFailure.denied }
        var entry = stat()
        guard fstatat(fd, row.name, &entry, AT_SYMLINK_NOFOLLOW) == 0,
              previewSameFile(entry, row.evidence) else { throw AxisLocalPreviewFailure.changed }
        let file = openat(fd, row.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { throw AxisLocalPreviewFailure.unreadable }
        defer { Darwin.close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG,
              info.st_dev == root.st_dev, info.st_nlink == 1, info.st_uid == getuid(), (info.st_mode & 0o022) == 0,
              info.st_size >= 0, info.st_size <= Self.maxBytes, previewSameFile(entry, info) else { throw AxisLocalPreviewFailure.changed }
        let size = Int(info.st_size)
        var data = Data(count: size), offset = 0, failed = false
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        data.withUnsafeMutableBytes { buffer in
            while offset < size {
                if !current() || ProcessInfo.processInfo.systemUptime >= deadline { failed = true; break }
                let n = Darwin.read(file, buffer.baseAddress!.advanced(by: offset), size - offset)
                if n <= 0 { failed = true; break }; offset += n
            }
        }
        var extra: UInt8 = 0, after = stat(), currentEntry = stat()
        guard current(), !failed, offset == size, Darwin.read(file, &extra, 1) == 0,
              fstat(file, &after) == 0, fstatat(fd, row.name, &currentEntry, AT_SYMLINK_NOFOLLOW) == 0,
              previewSameFile(info, after), previewSameFile(after, currentEntry) else { throw AxisLocalPreviewFailure.changed }
        try validateRoot()
        guard let text = String(data: data, encoding: .utf8),
              !text.unicodeScalars.contains(where: { ($0.value < 32 && ![9,10,13].contains($0.value)) || $0.value == 127 })
        else { throw AxisLocalPreviewFailure.unreadable }
        return text
    }
}

enum AxisLocalPreviewCommand {
    case availability, choose(english: Bool), show(String), cancelAll
    static func validHandle(_ value: String) -> Bool {
        value.count == 36 && UUID(uuidString: value)?.uuidString.lowercased() == value
    }
    static func parse(_ method: String, _ raw: Any?) throws -> Self {
        switch method {
        case "availability": guard raw == nil else { throw AxisLocalPreviewFailure.denied }; return .availability
        case "cancelAll": guard raw == nil else { throw AxisLocalPreviewFailure.denied }; return .cancelAll
        case "choose":
            guard let args = raw as? [String:Any], Set(args.keys) == ["english"],
                  let value = args["english"] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { throw AxisLocalPreviewFailure.denied }
            return .choose(english: value.boolValue)
        case "show":
            guard let args = raw as? [String:Any], Set(args.keys) == ["handle"],
                  let handle = args["handle"] as? String, validHandle(handle) else { throw AxisLocalPreviewFailure.denied }
            return .show(handle)
        default: throw AxisLocalPreviewFailure.denied
        }
    }
}

// Normal product only; no alternate/QA identifier in this source channel.
// Development builds remain closed unless an independently reviewed,
/// Apple-issued Team signature and the signed explicit policy both match.
enum AxisLocalPreviewAvailability {
    static let identifier = "com.axis.local.axisClient"
    static func requirement(configuration: Any?, team: Any?, bundle: String?,
                            entitlement: (String) -> Any?) -> String? {
        func exactTrue(_ value: Any?) -> Bool {
            guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return false }
            return n.boolValue
        }
        guard bundle == identifier, exactTrue(configuration),
              let team = team as? String, team.utf8.count == 10,
              team.utf8.allSatisfy({ (65...90).contains($0) || (48...57).contains($0) }) else { return nil }
        for key in ["com.apple.security.app-sandbox", "com.apple.security.files.user-selected.read-only"] {
            guard exactTrue(entitlement(key)) else { return nil }
        }
        return "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
    }
}

#if !AXIS_LOCAL_PROJECT_PREVIEW_TEST
@MainActor
final class AxisLocalProjectPreviewChannel: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    private weak var window: NSWindow?
    private let channel: FlutterMethodChannel
    private var picker: NSOpenPanel?, sheet: NSPanel?, lease: AxisLocalPreviewLease?
    private var handle: String?, generation: UInt64 = 0
    private var english = false
    private var rows: [AxisLocalPreviewRow] = []
    private var table: NSTableView?, output: NSTextView?, status: NSTextField?, openButton: NSButton?
    private var operation = false
    private var showReply: FlutterResult?
    private var expiry: DispatchWorkItem?
    private var observer: NSObjectProtocol?
    private func tr(_ zh: String, _ en: String) -> String { english ? en : zh }

    init(window: NSWindow, messenger: FlutterBinaryMessenger) {
        self.window = window
        channel = FlutterMethodChannel(name: "axis/local-project-preview-v1", binaryMessenger: messenger)
        super.init()
        channel.setMethodCallHandler { [weak self] call, reply in
            DispatchQueue.main.async { self?.receive(call, reply) ?? reply(FlutterError(code: "unavailable", message: nil, details: nil)) }
        }
        observer = NotificationCenter.default.addObserver(forName: NSApplication.willResignActiveNotification, object: NSApp, queue: .main) { [weak self] _ in
            DispatchQueue.main.async { self?.finish("changed") }
        }
    }
    private static func available() -> Bool {
        guard let task = SecTaskCreateFromSelf(nil),
              let check = AxisLocalPreviewAvailability.requirement(
                configuration: Bundle.main.object(forInfoDictionaryKey: "AxisLocalProjectPreviewEnabled"),
                team: Bundle.main.object(forInfoDictionaryKey: "AxisLocalProjectPreviewTeamIdentifier"),
                bundle: Bundle.main.bundleIdentifier,
                entitlement: { SecTaskCopyValueForEntitlement(task, $0 as CFString, nil) }
              ) else { return false }
        var code: SecCode?, requirement: SecRequirement?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(check as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecCodeCheckValidity(code, [], requirement) == errSecSuccess
    }
    private func current(_ stamp: UInt64) -> Bool { generation == stamp && Self.available() && window?.isVisible == true && NSApp.isActive }
    private func finish(_ outcome: String) {
        generation &+= 1
        expiry?.cancel(); expiry = nil
        lease?.revoke(); lease = nil; handle = nil; operation = false; rows = []
        if let picker { self.picker = nil; picker.cancel(nil) }
        if let sheet { self.sheet = nil; window?.endSheet(sheet); sheet.orderOut(nil) }
        output?.string = ""; table = nil; output = nil; status = nil; openButton = nil
        let reply = showReply; showReply = nil; reply?(["state": outcome])
    }
    private func receive(_ call: FlutterMethodCall, _ reply: @escaping FlutterResult) {
        do {
            switch try AxisLocalPreviewCommand.parse(call.method, call.arguments) {
            case .availability: reply(["available": Self.available()])
            case .cancelAll: finish("changed"); reply(nil)
            case .choose(let english):
                guard Self.available(), let window, window.isVisible, NSApp.isActive,
                      window.attachedSheet == nil, picker == nil, sheet == nil, lease == nil else { throw AxisLocalPreviewFailure.denied }
                self.english = english
                generation &+= 1; let stamp = generation
                let panel = NSOpenPanel(); picker = panel
                panel.canChooseDirectories = true; panel.canChooseFiles = false
                panel.allowsMultipleSelection = false; panel.resolvesAliases = false
                panel.prompt = tr("仅本次选择", "Choose once")
                panel.message = tr("选择目录，仅在本机预览第一层文件。不会绑定项目、上传或记住授权。", "Choose a folder for a local, one-level preview. No project binding, upload or remembered access.")
                panel.beginSheetModal(for: window) { [weak self] response in
                    guard let self else { reply(nil); return }
                    guard self.generation == stamp else { reply(nil); return }
                    self.picker = nil
                    guard response == .OK, panel.urls.count == 1, let url = panel.url, self.current(stamp) else { reply(nil); return }
                    do {
                        let lease = try AxisLocalPreviewLease(selectedURL: url)
                        let id = UUID().uuidString.lowercased()
                        self.lease = lease; self.handle = id
                        let expiry = DispatchWorkItem { [weak self] in self?.finish("changed") }
                        self.expiry = expiry; DispatchQueue.main.asyncAfter(deadline: .now() + 300, execute: expiry)
                        reply(["handle": id])
                    } catch { self.finish("failed"); reply(FlutterError(code: "unavailable", message: nil, details: nil)) }
                }
            case .show(let id):
                guard Self.available(), let window, window.attachedSheet == nil, NSApp.isActive,
                      handle == id, let lease, sheet == nil, showReply == nil else { throw AxisLocalPreviewFailure.denied }
                showReply = reply
                buildSheet(window, lease)
                loadListing(lease)
            }
        } catch { finish("failed"); reply(FlutterError(code: "unavailable", message: nil, details: nil)) }
    }
    private func verify(_ stamp: UInt64, completion: @escaping (Bool) -> Void) {
        guard current(stamp), let id = handle else { completion(false); return }
        var done = false
        func settle(_ ok: Bool) { guard !done else { return }; done = true; completion(ok && current(stamp) && handle == id) }
        channel.invokeMethod("verifyCurrent", arguments: ["handle":id]) { value in
            DispatchQueue.main.async {
                let ok = value as? NSNumber
                settle(ok.map { CFGetTypeID($0) == CFBooleanGetTypeID() && $0.boolValue } ?? false)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now()+8) { settle(false) }
    }
    private func loadListing(_ lease: AxisLocalPreviewLease) {
        let stamp = generation; operation = true
        status?.stringValue = tr("正在核对并读取目录…", "Verifying and listing folder…")
        verify(stamp) { [weak self] ok in
            guard let self, self.current(stamp), ok else { if self?.generation == stamp { self?.finish("changed") }; return }
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result { try lease.listing() }
                DispatchQueue.main.async {
                    guard self.current(stamp) else { return }
                    self.verify(stamp) { ok in
                        guard self.current(stamp), ok else { if self.generation == stamp { self.finish("changed") }; return }
                        self.operation = false
                        switch result {
                        case .success(let listing):
                            self.rows = listing.rows; self.table?.reloadData()
                            self.status?.stringValue = listing.rows.isEmpty
                                ? self.tr("没有符合条件的可见文件。", "No eligible visible entries.")
                                : self.tr("已列出 \(listing.rows.count) 项，仅第一层。", "Listed \(listing.rows.count) entries, first level only.")
                            if listing.limited { self.status?.stringValue += self.tr(" 已达到读取上限，列表不完整。", " Limit reached; listing is incomplete.") }
                        case .failure: self.status?.stringValue = self.tr("目录无法读取或已变更，请关闭后重新选择。", "Folder unavailable or changed. Close and choose again.")
                        }
                    }
                }
            }
        }
    }
    @objc private func openSelected() {
        guard !operation, let lease, let selected = table?.selectedRow, rows.indices.contains(selected), rows[selected].readable else { return }
        let row = rows[selected], stamp = generation; operation = true; openButton?.isEnabled = false; table?.isEnabled = false; output?.string = ""
        status?.stringValue = tr("正在核对并读取所选文本…", "Verifying and reading the selected text…")
        verify(stamp) { [weak self] ok in
            guard let self, self.current(stamp), ok else { if self?.generation == stamp { self?.finish("changed") }; return }
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result { try lease.read(row) }
                DispatchQueue.main.async {
                    guard self.current(stamp) else { return }
                    self.verify(stamp) { ok in
                        guard self.current(stamp), ok else { if self.generation == stamp { self.finish("changed") }; return }
                        self.operation = false; self.table?.isEnabled = true
                        guard self.table?.selectedRow == selected else { self.updateOpen(); return }
                        switch result {
                        case .success(let text): self.output?.string = text
                            self.status?.stringValue = self.tr("只读文本 · \(row.name)", "Read-only text · \(row.name)")
                        case .failure: self.status?.stringValue = self.tr("文件已变更、不可读或不是受支持文本；没有显示内容。", "File changed, unreadable or not supported text; no content shown.")
                        }
                        self.updateOpen()
                    }
                }
            }
        }
    }
    @objc private func closePreview() { finish("closed") }
    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }
    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        let entry = rows[row]
        let text = tableColumn?.identifier.rawValue == "name" ? entry.name :
            entry.folder ? tr("目录（不展开）","Folder (not expanded)") :
            entry.readable ? tr("可预览文本","Text preview") : tr("未支持","Not supported")
        let label = NSTextField(labelWithString: text); label.lineBreakMode = .byTruncatingMiddle
        label.toolTip = text; return label
    }
    func tableViewSelectionDidChange(_ notification: Notification) {
        output?.string = ""
        if !operation { status?.stringValue = tr("选择支持的文本，再点查看。", "Choose a supported text file, then View.") }
        updateOpen()
    }
    private func updateOpen() {
        let selected = table?.selectedRow ?? -1
        openButton?.isEnabled = !operation && rows.indices.contains(selected) && rows[selected].readable
    }
    private func buildSheet(_ window: NSWindow, _ lease: AxisLocalPreviewLease) {
        let panel = NSPanel(contentRect: NSRect(x:0,y:0,width:620,height:470), styleMask:[.titled], backing:.buffered, defer:false)
        panel.title = tr("本机文件预览 · 只读","Local file preview · Read-only")
        sheet = panel
        let content = NSView(); panel.contentView = content
        let title = NSTextField(labelWithString: tr("本机文件预览","Local file preview")); title.font = .systemFont(ofSize:20,weight:.semibold)
        let path = NSTextField(wrappingLabelWithString: lease.displayPath); path.font = .systemFont(ofSize:12); path.isSelectable = true; path.maximumNumberOfLines = 2; path.toolTip = lease.displayPath
        let note = NSTextField(wrappingLabelWithString: tr("仅本次、仅第一层。内容不会发送给模型、主机或手机，不会绑定项目。","This visit, first level only. Content never leaves this window for the model, host or phone; no project binding."))
        note.textColor = .secondaryLabelColor
        let status = NSTextField(wrappingLabelWithString: ""); self.status = status
        let table = NSTableView(); self.table = table; table.dataSource = self; table.delegate = self
        table.allowsMultipleSelection = false; table.rowHeight = 24; table.usesAlternatingRowBackgroundColors = true
        let name = NSTableColumn(identifier:NSUserInterfaceItemIdentifier("name")); name.title = tr("名称","Name"); name.width=340
        let kind = NSTableColumn(identifier:NSUserInterfaceItemIdentifier("kind")); kind.title = tr("类型","Kind"); kind.width=180
        table.addTableColumn(name); table.addTableColumn(kind)
        let list = NSScrollView(); list.documentView = table; list.hasVerticalScroller = true; list.borderType = .bezelBorder
        let output = NSTextView(frame: NSRect(x:0,y:0,width:500,height:120)); self.output = output
        output.isEditable = false; output.isSelectable = true; output.isRichText = false; output.importsGraphics = false
        output.isAutomaticLinkDetectionEnabled = false; output.font = .monospacedSystemFont(ofSize:12,weight:.regular)
        output.textContainer?.widthTracksTextView = true; output.isVerticallyResizable = true; output.autoresizingMask = [.width]
        let preview = NSScrollView(); preview.documentView = output; preview.hasVerticalScroller = true; preview.borderType = .bezelBorder
        let open = NSButton(title:tr("查看所选文本","View selected text"),target:self,action:#selector(openSelected)); open.isEnabled=false; self.openButton=open
        let close = NSButton(title:tr("关闭并撤销授权","Close & revoke"),target:self,action:#selector(closePreview)); close.keyEquivalent = "\u{1b}"
        let buttons = NSStackView(views:[open,close]); buttons.orientation = .horizontal; buttons.spacing=8
        let stack = NSStackView(views:[title,path,note,status,list,preview,buttons]); stack.orientation = .vertical; stack.alignment = .leading; stack.spacing=8
        stack.translatesAutoresizingMaskIntoConstraints=false; content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo:content.leadingAnchor,constant:18),stack.trailingAnchor.constraint(equalTo:content.trailingAnchor,constant:-18),
            stack.topAnchor.constraint(equalTo:content.topAnchor,constant:16),stack.bottomAnchor.constraint(equalTo:content.bottomAnchor,constant:-16),
            path.widthAnchor.constraint(equalTo:stack.widthAnchor),note.widthAnchor.constraint(equalTo:stack.widthAnchor),status.widthAnchor.constraint(equalTo:stack.widthAnchor),
            list.widthAnchor.constraint(equalTo:stack.widthAnchor),list.heightAnchor.constraint(equalToConstant:140),
            preview.widthAnchor.constraint(equalTo:stack.widthAnchor),preview.heightAnchor.constraint(greaterThanOrEqualToConstant:95)
        ])
        window.beginSheet(panel) { [weak self] _ in if self?.sheet === panel { self?.finish("closed") } }
        panel.makeFirstResponder(table)
    }
}
#endif
