import AppKit
import Foundation

// An independent, narrow local helper: it only runs the bundled Axis host
// manager with a configured existing Node executable, loopback port, and
// canonical runtime. It accepts no arbitrary command or user-supplied path.
// No login item, no sudo, no background service installation.
@main
struct AxisHostLauncher {
  static func showFailure(_ message: String) {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = "天枢本地主机操作未完成"
    alert.informativeText = message
    alert.addButton(withTitle: "关闭")
    app.activate(ignoringOtherApps: true)
    alert.runModal()
  }

  static func main() {
    let bundle = Bundle.main
    let arguments = Array(CommandLine.arguments.dropFirst())
    guard (arguments.isEmpty || arguments == ["--stop"]),
          let node = bundle.object(forInfoDictionaryKey: "AxisNodePath") as? String,
          let runtime = bundle.object(forInfoDictionaryKey: "AxisRuntimePath") as? String,
          let port = bundle.object(forInfoDictionaryKey: "AxisPort") as? Int,
          (1024...65535).contains(port),
          node.hasPrefix("/"), runtime.hasPrefix("/"),
          FileManager.default.isExecutableFile(atPath: node),
          let resources = bundle.resourceURL else {
      showFailure("本地启动器配置无效，或 Node 已移动。请重新安装天枢本机调试版。")
      return
    }
    let script = resources.appendingPathComponent("host/host-manager.mjs")
    // The configured project/runtime must belong to the current installation.
    // It may not silently create a new project root if the project moved.
    let parent = URL(fileURLWithPath: runtime).deletingLastPathComponent()
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: parent.path, isDirectory: &isDir),
          isDir.boolValue, FileManager.default.fileExists(atPath: script.path) else {
      showFailure("天枢项目已移动或本机启动器资源不完整。不会创建一个新的项目数据库。")
      return
    }
    let stopping = arguments == ["--stop"]
    if stopping {
      let app = NSApplication.shared
      app.setActivationPolicy(.accessory)
      let alert = NSAlert()
      alert.messageText = "停止天枢本地主机？"
      alert.informativeText = "这将停止当前经身份验证的天枢主机，客户端暂时无法继续同步。其他程序不会被关闭。"
      alert.addButton(withTitle: "取消")
      alert.addButton(withTitle: "停止主机")
      app.activate(ignoringOtherApps: true)
      guard alert.runModal() == .alertSecondButtonReturn else { return }
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: node)
    process.arguments = [script.path, stopping ? "stop" : "ensure", "--runtime", runtime, "--port", String(port)]
    // The manager does not print credentials or pass them as process arguments.
    // Do not inherit arbitrary Node startup injection variables.
    process.environment = [
      "HOME": FileManager.default.homeDirectoryForCurrentUser.path,
      "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
      "LANG": "en_US.UTF-8"
    ]
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = FileHandle.nullDevice
    do {
      try process.run()
      let output = pipe.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      let result = (try? JSONSerialization.jsonObject(with: output)) as? [String: Any]
      let state = result?["state"] as? String
      if process.terminationStatus == 0 && (state == "ready" || state == "stopped") { return }
      if state == "unknown_listener" {
        showFailure("默认本机端口可能由其他程序占用，或旧版主机无法验证。天枢没有接管它，也没有发送令牌。请正常停止旧版主机再打开。")
      } else {
        showFailure("主机启动失败或状态未知。天枢没有强制停止其他进程，请检查本机状态后重试。")
      }
    } catch {
      showFailure("无法启动本机 Node 进程。不会自动安装依赖或启动其他程序。")
    }
  }
}
