import Cocoa
import Darwin
#if !AXIS_CREDENTIAL_TEST
import FlutterMacOS
#endif
import Security

/// Owns only a read-only, app-scoped bookmark chosen by the user. Never
/// persists token text, never touches a runtime during launch, nor logs URLs.
enum AxisCredentialFileError: Error { case unsafe }

struct AxisCredentialBookmarkStore {
  private let directory: URL
  private var bookmarkURL: URL { directory.appendingPathComponent("local-admin.bookmark") }
  private static let maxBookmarkSize = 64 * 1024

  init(directory: URL? = nil) {
    let target = directory ?? FileManager.default.urls(for: .applicationSupportDirectory,
                                                       in: .userDomainMask)[0]
      .appendingPathComponent("Axis-Credentials-v1", isDirectory: true)
    // Standard system temporary/container aliases may canonically resolve
    // elsewhere; canonicalize the directory once, not chosen token files.
    self.directory = Self.canonicalFileParent(target) ?? target.standardizedFileURL
  }

  /// realpath preserves the physical macOS path (unlike Foundation's
  /// sometimes user-facing /var spelling). For not-yet-created container
  /// directories, resolve the nearest existing ancestor. Never canonicalize
  /// a selected file itself: final symlinks are rejected by O_NOFOLLOW.
  static func canonicalDirectory(_ url: URL) -> URL? {
    let path = url.path
    if let resolved = Darwin.realpath(path, nil) {
      defer { free(resolved) }
      return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
    }
    guard errno == ENOENT, path != "/" else { return nil }
    guard let parent = canonicalDirectory(url.deletingLastPathComponent()) else { return nil }
    return parent.appendingPathComponent(url.lastPathComponent, isDirectory: true)
  }

  static func canonicalFileParent(_ url: URL) -> URL? {
    canonicalDirectory(url.deletingLastPathComponent())?.appendingPathComponent(url.lastPathComponent)
  }

  // The descriptor checks apply before reading any bytes. O_NOFOLLOW and
  // fstat reject aliases, links and special files; F_GETPATH also rejects
  // traversal to a different canonical path after the user's selection.
  static func readPrivateFile(_ url: URL, maxSize: Int) throws -> Data {
    let fd = Darwin.open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
    guard fd >= 0 else { throw AxisCredentialFileError.unsafe }
    defer { _ = Darwin.close(fd) }
    var info = stat()
    guard Darwin.fstat(fd, &info) == 0,
          (info.st_mode & S_IFMT) == S_IFREG,
          (info.st_mode & 0o777) == 0o600,
          info.st_uid == geteuid(), info.st_nlink == 1,
          info.st_size > 0, info.st_size <= maxSize else {
      throw AxisCredentialFileError.unsafe
    }
    var path = [CChar](repeating: 0, count: Int(PATH_MAX))
    guard Darwin.fcntl(fd, F_GETPATH, &path) == 0 else { throw AxisCredentialFileError.unsafe }
    let actualPath = path.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    guard actualPath == url.path else { throw AxisCredentialFileError.unsafe }
    // Bounded reads even if the file grows after the metadata check.
    var data = Data()
    var chunk = [UInt8](repeating: 0, count: 4096)
    while true {
      let limit = min(chunk.count, maxSize + 1 - data.count)
      if limit <= 0 { throw AxisCredentialFileError.unsafe }
      let count = chunk.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, limit) }
      if count < 0 {
        if errno == EINTR { continue }
        throw AxisCredentialFileError.unsafe
      }
      if count == 0 { break }
      data.append(contentsOf: chunk.prefix(count))
    }
    guard !data.isEmpty, data.count <= maxSize else { throw AxisCredentialFileError.unsafe }
    return data
  }

  static func readToken(_ url: URL) throws -> String {
    var data = try readPrivateFile(url, maxSize: 128)
    // Host-generated 32-byte base64url secret (43 ASCII characters) plus
    // optional line ending. Reject other formats rather than reading a
    // different kind of chosen file as a credential.
    if data.last == 10 {
      data.removeLast()
      if data.last == 13 { data.removeLast() }
    }
    guard data.count == 43,
          data.allSatisfy({ (65...90).contains($0) || (97...122).contains($0) ||
                            (48...57).contains($0) || $0 == 45 || $0 == 95 }),
          let token = String(data: data, encoding: .utf8) else {
      throw AxisCredentialFileError.unsafe
    }
    return token
  }

  private func checkDirectory(create: Bool) throws {
    let fm = FileManager.default
    if create && !fm.fileExists(atPath: directory.path) {
      try fm.createDirectory(at: directory, withIntermediateDirectories: true,
                             attributes: [.posixPermissions: 0o700])
    }
    var info = stat()
    // Do not chmod or replace anything unexpected in the container.
    guard Darwin.lstat(directory.path, &info) == 0,
          (info.st_mode & S_IFMT) == S_IFDIR,
          (info.st_mode & 0o777) == 0o700, info.st_uid == geteuid() else {
      throw AxisCredentialFileError.unsafe
    }
  }

  var hasBookmark: Bool {
    do {
      try checkDirectory(create: false)
      return !(try Self.readPrivateFile(bookmarkURL, maxSize: Self.maxBookmarkSize)).isEmpty
    } catch { return false }
  }

  func save(_ bookmark: Data) throws {
    guard !bookmark.isEmpty, bookmark.count <= Self.maxBookmarkSize else { throw AxisCredentialFileError.unsafe }
    try checkDirectory(create: true)
    // Never write through a link or overwrite an unrelated/special file.
    // Stage the capability with mode 0600 from creation, then atomically
    // replace a capability previously written by this app.
    var info = stat()
    if Darwin.lstat(bookmarkURL.path, &info) == 0 {
      _ = try Self.readPrivateFile(bookmarkURL, maxSize: Self.maxBookmarkSize)
    } else if errno != ENOENT { throw AxisCredentialFileError.unsafe }
    let staged = directory.appendingPathComponent(".stage-" + UUID().uuidString)
    let fd = Darwin.open(staged.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw AxisCredentialFileError.unsafe }
    defer {
      _ = Darwin.close(fd)
      _ = Darwin.unlink(staged.path)
    }
    var offset = 0
    while offset < bookmark.count {
      let wrote = bookmark.withUnsafeBytes { bytes in
        Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bookmark.count - offset)
      }
      if wrote < 0 && errno == EINTR { continue }
      guard wrote > 0 else { throw AxisCredentialFileError.unsafe }
      offset += wrote
    }
    guard Darwin.fsync(fd) == 0,
          try Self.readPrivateFile(staged, maxSize: Self.maxBookmarkSize) == bookmark,
          Darwin.rename(staged.path, bookmarkURL.path) == 0 else { throw AxisCredentialFileError.unsafe }
  }

  func forget() -> Bool {
    var info = stat()
    if Darwin.lstat(directory.path, &info) != 0 { return errno == ENOENT }
    guard (info.st_mode & S_IFMT) == S_IFDIR,
          (info.st_mode & 0o777) == 0o700, info.st_uid == geteuid() else { return false }
    // unlink only the single capability file, never the user token,
    // and never recursively remove a directory.
    if Darwin.unlink(bookmarkURL.path) == 0 { return true }
    return errno == ENOENT
  }

  static func makeReadOnlyBookmark(_ chosen: URL) throws -> Data {
    try chosen.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                            includingResourceValuesForKeys: nil, relativeTo: nil)
  }

  private static func resolveBookmark(_ data: Data, expected: URL) throws -> URL {
    var stale = false
    let url = try URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                      relativeTo: nil, bookmarkDataIsStale: &stale)
    guard !stale, url.lastPathComponent == expected.lastPathComponent else { throw AxisCredentialFileError.unsafe }
    return url
  }

  // Prove a bookmark can be resolved and scoped before persisting it.
  static func validate(_ data: Data, expected: URL) throws {
    let url = try resolveBookmark(data, expected: expected)
    guard url.startAccessingSecurityScopedResource() else { throw AxisCredentialFileError.unsafe }
    defer { url.stopAccessingSecurityScopedResource() }
    guard canonicalFileParent(url)?.path == expected.path else { throw AxisCredentialFileError.unsafe }
    _ = try readToken(expected)
  }

  func restore(expected: URL) -> String? {
    do {
      try checkDirectory(create: false)
      let data = try Self.readPrivateFile(bookmarkURL, maxSize: Self.maxBookmarkSize)
      let url = try Self.resolveBookmark(data, expected: expected)
      guard url.startAccessingSecurityScopedResource() else { throw AxisCredentialFileError.unsafe }
      defer { url.stopAccessingSecurityScopedResource() }
      guard Self.canonicalFileParent(url)?.path == expected.path else { throw AxisCredentialFileError.unsafe }
      return try Self.readToken(expected)
    } catch {
      _ = forget()
      return nil
    }
  }
}

#if !AXIS_CREDENTIAL_TEST
class MainFlutterWindow: NSWindow {
  private var credentialChannel: FlutterMethodChannel?
  private var hostChannel: FlutterMethodChannel?
  private let rememberedCredential = AxisCredentialBookmarkStore()
  private var pendingBookmark: (data: Data, expected: URL)?
  private var pendingRememberRequested = false

  private func discardPendingBookmark() {
    pendingBookmark = nil
    pendingRememberRequested = false
  }

  /// The credential file and port are sourced only from the signed,
  /// embedded host configuration, never from a Flutter-supplied path.
  private func managedTokenURL(arguments: [String: Any]) -> URL? {
    guard arguments["managed"] as? Bool == true,
          arguments["pairing"] as? Bool != true else { return nil }
    let helperURL = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/AxisHost.app", isDirectory: true)
    let expectedID = Bundle.main.bundleIdentifier == "com.axis.local.axisClient"
      ? "com.axis.local.hostHelper"
      : (Bundle.main.bundleIdentifier == "com.axis.local.hostLifecycleQA" ? "com.axis.local.hostHelperQA" : nil)
    guard let expectedID = expectedID, let helper = Bundle(url: helperURL),
          helper.bundleIdentifier == expectedID,
          let root = helper.object(forInfoDictionaryKey: "AxisRuntimePath") as? String,
          root.hasPrefix("/"),
          let port = helper.object(forInfoDictionaryKey: "AxisPort") as? Int,
          (1024...65535).contains(port),
          let endpoint = arguments["endpoint"] as? String,
          endpoint == "http://127.0.0.1:\(port)" || endpoint == "http://127.0.0.1:\(port)/"
    else { return nil }
    var outerCode: SecStaticCode?
    var innerCode: SecStaticCode?
    guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &outerCode) == errSecSuccess,
          SecStaticCodeCreateWithPath(helperURL as CFURL, [], &innerCode) == errSecSuccess,
          let outerCode = outerCode, let innerCode = innerCode,
          SecStaticCodeCheckValidity(outerCode, SecCSFlags(rawValue: kSecCSCheckNestedCode), nil) == errSecSuccess,
          SecStaticCodeCheckValidity(innerCode, [], nil) == errSecSuccess else { return nil }
    // Canonicalize only the configured directory's parent. The final
    // runtime leaf and token must not be followed through a symlink.
    let directory = URL(fileURLWithPath: root, isDirectory: true).standardizedFileURL
    return (AxisCredentialBookmarkStore.canonicalFileParent(directory) ?? directory).appendingPathComponent("admin-token")
  }

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    // Prefer a roomy three-column workspace; adapt to the current display.
    let visible = (self.screen ?? NSScreen.main)?.visibleFrame ?? windowFrame
    let w = min(CGFloat(1250), max(CGFloat(680), visible.width - 40))
    let h = min(CGFloat(820), max(CGFloat(500), visible.height - 60))
    let frame = NSRect(x: visible.midX - w / 2, y: visible.midY - h / 2, width: w, height: h)
    self.setFrame(frame, display: true)
    RegisterGeneratedPlugins(registry: flutterViewController)

    // Native secure prompt avoids the FlutterMacOS accessibility bridge's
    // text-editing crash. Bookmark persistence is opt-in and exact-file only.
    let channel = FlutterMethodChannel(name: "axis/credential",
                                       binaryMessenger: flutterViewController.engine.binaryMessenger)
    credentialChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { result(nil); return }
      let args = call.arguments as? [String: Any] ?? [:]
      DispatchQueue.main.async {
        switch call.method {
        case "rememberedStatus":
          // Status reads only the private bookmark file, not the runtime.
          result(self.rememberedCredential.hasBookmark)
        case "restoreRemembered":
          self.discardPendingBookmark()
          guard let expected = self.managedTokenURL(arguments: args) else { result(nil); return }
          result(self.rememberedCredential.restore(expected: expected))
        case "discardRemembered":
          self.discardPendingBookmark()
          result(nil)
        case "forgetRemembered":
          self.discardPendingBookmark()
          result(self.rememberedCredential.forget())
        case "commitRemembered":
          // Called by the Flutter connection flow only after host proof and
          // authenticated snapshot succeed. No selection => no new storage.
          guard self.pendingRememberRequested else { result(true); return }
          defer { self.discardPendingBookmark() }
          guard let staged = self.pendingBookmark else { result(false); return }
          do {
            try AxisCredentialBookmarkStore.validate(staged.data, expected: staged.expected)
            try self.rememberedCredential.save(staged.data)
            result(true)
          } catch { result(false) }
        case "prompt":
          self.discardPendingBookmark()
          guard self.attachedSheet == nil else { result(nil); return }
          self.promptCredential(args: args, result: result)
        default:
          result(FlutterMethodNotImplemented)
        }
      }
    }
    // The sandboxed GUI requests launch of a separately packaged, fixed
    // local host app. It never runs node/shell itself or reads project tokens.
    let host = FlutterMethodChannel(name: "axis/local-host",
                                    binaryMessenger: flutterViewController.engine.binaryMessenger)
    hostChannel = host
    host.setMethodCallHandler { call, result in
      guard call.method == "launch" || call.method == "stop" else { result(FlutterMethodNotImplemented); return }
      let helperURL = Bundle.main.bundleURL
        .appendingPathComponent("Contents/Helpers/AxisHost.app", isDirectory: true)
      let expectedID = Bundle.main.bundleIdentifier == "com.axis.local.axisClient"
        ? "com.axis.local.hostHelper"
        : (Bundle.main.bundleIdentifier == "com.axis.local.hostLifecycleQA" ? "com.axis.local.hostHelperQA" : nil)
      guard let expectedID = expectedID,
            let helper = Bundle(url: helperURL),
            helper.bundleIdentifier == expectedID else {
        result(["state": "unavailable"]); return
      }
      // Validate the sealed app and nested helper. Local ad-hoc debug signatures
      // guard accidental changes, not a malicious same-user app replacement.
      var outerCode: SecStaticCode?
      var innerCode: SecStaticCode?
      guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &outerCode) == errSecSuccess,
            SecStaticCodeCreateWithPath(helperURL as CFURL, [], &innerCode) == errSecSuccess,
            let outerCode = outerCode, let innerCode = innerCode,
            SecStaticCodeCheckValidity(outerCode, SecCSFlags(rawValue: kSecCSCheckNestedCode), nil) == errSecSuccess,
            SecStaticCodeCheckValidity(innerCode, [], nil) == errSecSuccess else {
        result(["state": "invalid_helper"]); return
      }
      let configuration = NSWorkspace.OpenConfiguration()
      configuration.activates = call.method == "stop"
      configuration.arguments = call.method == "stop" ? ["--stop"] : []
      configuration.allowsRunningApplicationSubstitution = false
      configuration.createsNewApplicationInstance = false
      NSWorkspace.shared.openApplication(at: helperURL, configuration: configuration) { _, error in
        DispatchQueue.main.async {
          // Launch request completion is not proof that the host is ready.
          result(["state": error == nil ? "requested" : "launch_failed"])
        }
      }
    }
    super.awakeFromNib()
  }

  private func promptCredential(args: [String: Any], result: @escaping FlutterResult) {
    let pairing = args["pairing"] as? Bool ?? false
    let english = args["english"] as? Bool ?? false
    let expected = managedTokenURL(arguments: args)
    let alert = NSAlert()
    alert.messageText = pairing
      ? (english ? "One-time pairing code" : "输入一次性配对码")
      : (english ? "Local admin token" : "输入本机管理员令牌")
    alert.informativeText = english
      ? "For the local Axis host only. Not an OpenAI key or computer password."
      : "仅用于本机天枢主机，不是 OpenAI API Key 或电脑密码。"
    let entry = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 330, height: 28))
    entry.placeholderString = english ? "Credential" : "令牌 / 配对码"
    alert.accessoryView = entry
    alert.addButton(withTitle: english ? "Connect" : "连接")
    alert.addButton(withTitle: english ? "Cancel" : "取消")
    if expected != nil { alert.addButton(withTitle: english ? "Choose local token file…" : "选择本机令牌文件…") }
    alert.window.initialFirstResponder = entry
    alert.beginSheetModal(for: self) { response in
      let value: String? = response == .alertFirstButtonReturn ? entry.stringValue : nil
      entry.stringValue = ""
      if response == .alertThirdButtonReturn, let expected = expected {
        DispatchQueue.main.async {
          let panel = NSOpenPanel()
          panel.directoryURL = expected.deletingLastPathComponent()
          panel.canChooseFiles = true
          panel.canChooseDirectories = false
          panel.allowsMultipleSelection = false
          panel.resolvesAliases = false
          panel.showsHiddenFiles = true
          panel.message = english
            ? "Choose this installation’s admin-token file. Saving access allows Axis to read only this file when connecting again. Axis does not store the token text."
            : "选择本安装的 admin-token 文件。若保存访问权限，天枢在以后连接时只读取此文件，不保存令牌文本。"
          panel.prompt = english ? "Choose token" : "选择令牌"
          let remember = NSButton(checkboxWithTitle: english ? "Remember this file for future local connections" : "记住此文件，供以后本机连接使用", target: nil, action: nil)
          remember.state = .off
          remember.sizeToFit()
          panel.accessoryView = remember
          panel.isAccessoryViewDisclosed = true
          panel.beginSheetModal(for: self) { choice in
            guard choice == .OK, let chosen = panel.url else { result(nil); return }
            let didAccess = chosen.startAccessingSecurityScopedResource()
            defer { if didAccess { chosen.stopAccessingSecurityScopedResource() } }
            // Re-derive after PowerBox grants access to this one file in
            // case its parent metadata was restricted before selection.
            guard let expected = self.managedTokenURL(arguments: args),
                  AxisCredentialBookmarkStore.canonicalFileParent(chosen)?.path == expected.path else {
              result(FlutterError(code: "token_file", message: english ? "Please choose this Axis host’s admin-token file." : "请选择本天枢主机的 admin-token 文件。", details: nil))
              return
            }
            do {
              let token = try AxisCredentialBookmarkStore.readToken(expected)
              if remember.state == .on {
                // Capture only a capability; commit only after the host has
                // proved itself and the frontend confirms the session.
                self.pendingRememberRequested = true
                if let bookmark = try? AxisCredentialBookmarkStore.makeReadOnlyBookmark(chosen) {
                  self.pendingBookmark = (data: bookmark, expected: expected)
                }
              }
              result(token)
            } catch {
              result(FlutterError(code: "token_file", message: english ? "Local token could not be read safely." : "无法安全读取本机令牌。", details: nil))
            }
          }
        }
      } else { result(value) }
    }
  }

}

#endif
