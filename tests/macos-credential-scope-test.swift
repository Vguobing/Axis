// Isolated synthetic fixtures only. Compile without Flutter using
// -D AXIS_CREDENTIAL_TEST; this does NOT test real PowerBox consent, ad-hoc
// app upgrades, nor security scope resolution inside a registered sandbox.
import Foundation
import AppKit
import Darwin

@main
struct AxisCredentialScopeTest {
  static func main() {
    do { try run() } catch {
      fputs("Credential fixture failed: \(error)\n", stderr)
      exit(1)
    }
  }
  static func run() throws {
    try check(AxisCredentialFileChoice.labels(english: false) == ["仅本次连接", "选择并记住文件", "取消"])
    try check(AxisCredentialFileChoice.labels(english: true) == ["This connection only", "Choose and remember file", "Cancel"])
    try check(AxisCredentialFileChoice.choice(.alertFirstButtonReturn) == .once)
    try check(AxisCredentialFileChoice.choice(.alertSecondButtonReturn) == .remember)
    try check(AxisCredentialFileChoice.choice(.alertThirdButtonReturn) == .cancel)
    try check(AxisCredentialFileChoice.choice(.cancel) == .cancel)
    print("Explicit native choice mapping: default once, separate remember, cancel: PASS")
    let root = AxisCredentialBookmarkStore.canonicalDirectory(FileManager.default.temporaryDirectory)!
      .appendingPathComponent("axis-credential-test-" + UUID().uuidString, isDirectory: true)
    let fm = FileManager.default
    try fm.createDirectory(at: root, withIntermediateDirectories: false,
                           attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: root) }
    let file = root.appendingPathComponent("admin-token")
    let symlink = root.appendingPathComponent("token-link")
    let hardlink = root.appendingPathComponent("token-hardlink")
    let token = String(repeating: "A", count: 43)
    func write(_ text: String, mode: Int = 0o600) throws {
      try Data(text.utf8).write(to: file)
      try fm.setAttributes([.posixPermissions: mode], ofItemAtPath: file.path)
    }
    func check(_ condition: Bool) throws {
      guard condition else { throw AxisCredentialFileError.unsafe }
    }
    func rejected(_ url: URL) throws {
      do {
        _ = try AxisCredentialBookmarkStore.readToken(url)
      } catch { return }
      throw AxisCredentialFileError.unsafe
    }
    for suffix in ["", "\n", "\r\n"] {
      print("Testing valid suffix length", suffix.utf8.count)
      try write(token + suffix)
      try check(try AxisCredentialBookmarkStore.readToken(file) == token)
    }
    print("Testing unsafe file modes, data, links")
    try write(token + "\n", mode: 0o644)
    try rejected(file)
    try write(token + "!\n")
    try rejected(file)
    try write(String(repeating: "A", count: 129))
    try rejected(file)
    try write(token + "\n")
    try fm.createSymbolicLink(at: symlink, withDestinationURL: file)
    try rejected(symlink)
    try fm.linkItem(at: file, to: hardlink)
    try rejected(file); try rejected(hardlink)
    try fm.removeItem(at: hardlink)
    try check(try AxisCredentialBookmarkStore.readToken(file) == token)
    print("Private token mode/format/no symlink/hardlink checks: PASS")
    print("Testing private capability file storage")
    let storeDir = root.appendingPathComponent("private-store", isDirectory: true)
    let store = AxisCredentialBookmarkStore(directory: storeDir)
    try check(!store.hasBookmark)
    let syntheticInvalidBookmark = Data([0,1,2,3,4])
    try store.save(syntheticInvalidBookmark)
    try check(store.hasBookmark)
    let bookmark = storeDir.appendingPathComponent("local-admin.bookmark")
    let fileMode = try fm.attributesOfItem(atPath: bookmark.path)[.posixPermissions] as? NSNumber
    try check(fileMode?.intValue == 0o600)
    do {
      _ = try store.restore(expected: file)
      throw AxisCredentialFileError.unsafe
    } catch let failure as AxisBookmarkFailure {
      try check(failure == .resolve || failure == .stale)
      try check(store.hasBookmark)
    }
    try check(store.forget())
    try check(try store.restore(expected: file) == nil)
    try store.save(syntheticInvalidBookmark)
    try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: bookmark.path)
    try check(store.hasBookmark)
    do {
      _ = try store.restore(expected: file)
      throw AxisCredentialFileError.unsafe
    } catch let failure as AxisBookmarkFailure {
      try check(failure == .storage)
      try check(store.hasBookmark)
    }
    try check(store.forget())
    try check(!store.hasBookmark && fm.fileExists(atPath: file.path))
    try check(try AxisCredentialBookmarkStore.readToken(file) == token)
    // A symlink occupying the final capability directory must never redirect
    // writes/deletes into a different private directory.
    let redirected = root.appendingPathComponent("redirected-store")
    try fm.createDirectory(at: redirected, withIntermediateDirectories: false,
                           attributes: [.posixPermissions: 0o700])
    let linkedStore = root.appendingPathComponent("store-link")
    try fm.createSymbolicLink(at: linkedStore, withDestinationURL: redirected)
    let unsafeStore = AxisCredentialBookmarkStore(directory: linkedStore)
    do {
      try unsafeStore.save(syntheticInvalidBookmark)
      throw AxisCredentialFileError.unsafe
    } catch {
      try check(!fm.fileExists(atPath: redirected.appendingPathComponent("local-admin.bookmark").path))
      try check(!unsafeStore.forget())
    }
    print("Capability storage private mode, invalid restore preserved for explicit forget, forget doesn't delete token, directory symlink rejected: PASS")
  }
}
