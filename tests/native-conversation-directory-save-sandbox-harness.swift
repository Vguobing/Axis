// Disposable QA only; two explicit buttons. The original file-target probe
// reads attributes of the exact synthetic selected destination only; directory
// mode permits only the supplied disposable folder and exact basename.
import Cocoa
import Darwin
import Foundation

private enum FileTargetProbe {
    static func diagnose(_ file: URL) -> String {
        let parent = file.deletingLastPathComponent().path
        let name = file.lastPathComponent
        let root = open("/", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        let walk: String
        if root < 0 {
            walk = "walk_root_denied"
        } else {
            var current = root
            var denied = false
            for part in parent.split(separator: "/") {
                let next = openat(current, String(part), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                _ = close(current)
                if next < 0 {
                    denied = true
                    break
                }
                current = next
            }
            if denied { walk = "walk_component_denied" }
            else {
                walk = probeTarget(current, name, prefix: "walk")
                _ = close(current)
            }
        }
        let direct = open(parent, O_RDONLY | O_DIRECTORY | O_NOFOLLOW_ANY | O_CLOEXEC)
        let directResult: String
        if direct < 0 { directResult = "direct_parent_denied" }
        else {
            directResult = probeTarget(direct, name, prefix: "direct")
            _ = close(direct)
        }
        return walk + "; " + directResult
    }

    private static func probeTarget(_ directory: Int32, _ name: String, prefix: String) -> String {
        var info = stat()
        if fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) == 0 { return prefix + "_target_exists" }
        return errno == ENOENT ? prefix + "_target_absent" : prefix + "_target_probe_denied"
    }
}

@MainActor
final class AxisDirectorySandboxHarness: NSObject, NSApplicationDelegate {
    private let saver = AxisConversationExportDirectorySave()
    private var window: NSWindow!
    private var status: NSTextField!
    private var folderButton: NSButton!
    private var diagnosticButton: NSButton!
    private static let basename = "axis-conversation-synthetic.json"
    private static let probeName = "synthetic-file-target-probe.json"
    private static let payload = Data("""
    {
      "format": "axis-conversation",
      "version": 1,
      "title": "Disposable QA only",
      "messageCount": 1,
      "messages": [{"role":"user","body":"Synthetic sandbox export fixture","createdAtMillis":1700000000000}]
    }

    """.utf8)

    private var root: URL { Bundle.main.bundleURL.deletingLastPathComponent() }
    private var folder: URL { root.appendingPathComponent("directory", isDirectory: true) }
    private var probeFile: URL {
        root.appendingPathComponent("file-diagnostic", isDirectory: true)
            .appendingPathComponent(Self.probeName)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 680, height: 330),
                          styleMask: [.titled, .closable, .miniaturizable],
                          backing: .buffered, defer: false)
        window.title = "Axis Export — Disposable Directory QA"
        let heading = NSTextField(labelWithString: "User-selected folder export QA")
        heading.font = .systemFont(ofSize: 23, weight: .semibold)
        let guidance = NSTextField(wrappingLabelWithString:
            "Synthetic disposable fixture only. The diagnostic button uses a read-only probe of the original file-target grant. The folder button creates one synthetic JSON only in the exact disposable folder supplied by the tester. No Axis data is accessed.")
        guidance.font = .systemFont(ofSize: 14)
        diagnosticButton = NSButton(title: "Diagnose file-target grant (no write)…", target: self,
                                    action: #selector(diagnoseFile))
        diagnosticButton.bezelStyle = .rounded
        folderButton = NSButton(title: "Choose disposable export folder…", target: self,
                                action: #selector(chooseFolder))
        folderButton.bezelStyle = .rounded
        status = NSTextField(wrappingLabelWithString: "Ready — no file or folder access requested")
        status.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        status.lineBreakMode = .byWordWrapping
        let stack = NSStackView(views: [heading, guidance, diagnosticButton, folderButton, status])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 17
        stack.edgeInsets = NSEdgeInsets(top: 24, left: 24, bottom: 24, right: 24)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        window.contentView = content
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: content.bottomAnchor),
            guidance.widthAnchor.constraint(equalToConstant: 632),
            status.widthAnchor.constraint(equalToConstant: 632),
        ])
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func enabled(_ value: Bool) {
        diagnosticButton.isEnabled = value
        folderButton.isEnabled = value
    }

    @objc private func diagnoseFile() {
        enabled(false)
        status.stringValue = "Awaiting file-target selection; no write"
        Task { @MainActor in
            defer { enabled(true) }
            guard let selected = await AxisConversationExportPanel.choose(
                basename: Self.probeName, english: true, window: window),
                  selected.isFileURL, selected.path == probeFile.path else {
                status.stringValue = "File probe: cancelled"
                return
            }
            status.stringValue = "File probe: " + FileTargetProbe.diagnose(selected)
        }
    }

    @objc private func chooseFolder() {
        enabled(false)
        status.stringValue = "Awaiting explicit folder selection"
        Task { @MainActor in
            defer { enabled(true) }
            do {
                let intent = try AxisConversationSaveIntent(
                    digest: AxisConversationSaveIntent.hash(Self.payload),
                    count: Self.payload.count, basename: Self.basename)
                let expected = folder
                let handle = try await saver.select(intent) { shown in
                    guard let selected = await AxisConversationExportDirectoryPanel.choose(
                        basename: shown, english: true, window: self.window),
                          selected.isFileURL, selected.path == expected.path
                    else { return nil }
                    return selected
                }
                guard window.isVisible else {
                    saver.cancel(handle)
                    status.stringValue = "Directory result: scope_changed"
                    return
                }
                try saver.commit(handle, bytes: Self.payload)
                status.stringValue = "Directory result: saved — complete synthetic fixture only"
            } catch let failure as AxisDirectoryExportFailure {
                status.stringValue = "Directory result: " + failure.code.rawValue + " / " + failure.stage.rawValue
            } catch let error as AxisConversationSaveError {
                status.stringValue = "Directory result: " + error.rawValue
            } catch {
                status.stringValue = "Directory result: storage_denied"
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        saver.cancelAll()
        return true
    }
    func applicationWillTerminate(_ notification: Notification) {
        saver.cancelAll()
    }
}

@main
struct AxisDirectorySandboxQA {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = AxisDirectorySandboxHarness()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
