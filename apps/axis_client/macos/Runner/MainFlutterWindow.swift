import Cocoa
import FlutterMacOS
import Security

class MainFlutterWindow: NSWindow {
  private var credentialChannel: FlutterMethodChannel?
  private var hostChannel: FlutterMethodChannel?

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

    // Keep credential entry in native AppKit, avoiding the FlutterMacOS
    // accessibility bridge's text-field update crash. No persistence/logging.
    let channel = FlutterMethodChannel(name: "axis/credential",
                                       binaryMessenger: flutterViewController.engine.binaryMessenger)
    credentialChannel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard call.method == "prompt" else { result(FlutterMethodNotImplemented); return }
      guard let self = self else { result(nil); return }
      let args = call.arguments as? [String: Any] ?? [:]
      let pairing = args["pairing"] as? Bool ?? false
      let english = args["english"] as? Bool ?? false
      DispatchQueue.main.async {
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
        let bundledHelper = Bundle(url: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/AxisHost.app"))
        let configuredRuntime = bundledHelper?.object(forInfoDictionaryKey: "AxisRuntimePath") as? String
        if !pairing && configuredRuntime != nil {
          alert.addButton(withTitle: english ? "Choose local token file…" : "选择本机令牌文件…")
        }
        alert.window.initialFirstResponder = entry
        alert.beginSheetModal(for: self) { response in
          let value: String? = response == .alertFirstButtonReturn ? entry.stringValue : nil
          entry.stringValue = ""
          if !pairing, response == .alertThirdButtonReturn, let runtime = configuredRuntime {
            // PowerBox: the user explicitly selects just this one local token
            // file. No automatic access, stored bookmark, clipboard or logging.
            let expected = URL(fileURLWithPath: runtime).appendingPathComponent("admin-token").standardizedFileURL
            DispatchQueue.main.async {
              let panel = NSOpenPanel()
              panel.directoryURL = expected.deletingLastPathComponent()
              panel.canChooseFiles = true
              panel.canChooseDirectories = false
              panel.allowsMultipleSelection = false
              panel.showsHiddenFiles = true
              panel.message = english
                ? "Select this Axis installation's admin-token file. Access is for this connection only."
                : "请选择本安装目录中的 admin-token 文件，仅用于本次本地连接。"
              panel.prompt = english ? "Choose token" : "选择令牌"
              panel.beginSheetModal(for: self) { choice in
                guard choice == .OK, let chosen = panel.url else { result(nil); return }
                guard chosen.standardizedFileURL == expected else {
                  result(FlutterError(code: "token_file", message: english ? "Please choose this Axis host's admin-token file." : "请选择本天枢主机的 admin-token 文件。", details: nil))
                  return
                }
                let didAccess = chosen.startAccessingSecurityScopedResource()
                defer { if didAccess { chosen.stopAccessingSecurityScopedResource() } }
                do {
                  let attributes = try FileManager.default.attributesOfItem(atPath: chosen.path)
                  guard attributes[.type] as? FileAttributeType == .typeRegular,
                        let size = attributes[.size] as? NSNumber, size.intValue <= 128 else {
                    throw CocoaError(.fileReadUnknown)
                  }
                  let raw = try String(contentsOf: chosen, encoding: .utf8)
                  result(raw.trimmingCharacters(in: .whitespacesAndNewlines))
                } catch {
                  result(FlutterError(code: "token_file", message: english ? "Local token could not be read." : "无法读取本机令牌。", details: nil))
                }
              }
            }
          } else {
            result(value)
          }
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
}
