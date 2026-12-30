// Standalone sandbox PowerBox QA app. Synthetic content only; the chooser
// rejects every URL except the exact disposable directory beside this app.
// This source does not register any channels or touch the Axis application.
import Cocoa
import Foundation

@MainActor
final class AxisExportSandboxHarness: NSObject, NSApplicationDelegate {
    private let saver = AxisConversationExportSave()
    private var window: NSWindow!
    private var status: NSTextField!
    private var chooseButton: NSButton!

    private static let basename = "axis-conversation-synthetic.json"
    private static let payload = Data("""
    {
      "format": "axis-conversation",
      "version": 1,
      "title": "Disposable QA only",
      "messageCount": 1,
      "messages": [{"role":"user","body":"Synthetic sandbox export fixture","createdAtMillis":1700000000000}]
    }

    """.utf8)

    func applicationDidFinishLaunching(_ notification: Notification) {
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 630, height: 300),
                          styleMask: [.titled, .closable, .miniaturizable],
                          backing: .buffered, defer: false)
        window.title = "Axis Export — Disposable Sandbox QA"
        let heading = NSTextField(labelWithString: "Synthetic conversation export")
        heading.font = .systemFont(ofSize: 23, weight: .semibold)
        let guidance = NSTextField(wrappingLabelWithString:
            "This app can save only the disposable synthetic fixture. Select the exact destination folder supplied by the tester and keep the suggested filename. No Axis data is accessed.")
        guidance.font = .systemFont(ofSize: 14)
        chooseButton = NSButton(title: "Choose synthetic export destination…", target: self,
                                action: #selector(choose))
        chooseButton.bezelStyle = .rounded
        chooseButton.keyEquivalent = ""
        status = NSTextField(wrappingLabelWithString: "Ready — no save requested")
        status.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        status.lineBreakMode = .byWordWrapping
        let stack = NSStackView(views: [heading, guidance, chooseButton, status])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 19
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
            guidance.widthAnchor.constraint(equalToConstant: 582),
            status.widthAnchor.constraint(equalToConstant: 582),
        ])
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private var expectedDestination: URL {
        Bundle.main.bundleURL.deletingLastPathComponent()
            .appendingPathComponent("destination", isDirectory: true)
            .appendingPathComponent(Self.basename, isDirectory: false)
    }

    @objc private func choose() {
        guard chooseButton.isEnabled else { return }
        chooseButton.isEnabled = false
        status.stringValue = "Awaiting explicit save panel choice"
        Task { @MainActor in
            defer { chooseButton.isEnabled = true }
            do {
                let intent = try AxisConversationSaveIntent(
                    digest: AxisConversationSaveIntent.hash(Self.payload),
                    count: Self.payload.count, basename: Self.basename)
                let expected = expectedDestination
                let handle = try await saver.select(intent) { suggested in
                    guard let url = await AxisConversationExportPanel.choose(
                        basename: suggested, english: true, window: self.window),
                        url.isFileURL, url.path == expected.path
                    else { return nil }
                    return url
                }
                // Synthetic QA scope is immutable while this window is open.
                // Production Dart must revalidate its live journal scope here.
                guard window.isVisible else {
                    saver.cancel(handle)
                    status.stringValue = "Result: scope_changed"
                    return
                }
                try saver.commit(handle, bytes: Self.payload)
                status.stringValue = "Result: saved — complete synthetic fixture only"
            } catch let error as AxisConversationSaveError {
                status.stringValue = "Result: " + error.rawValue
            } catch {
                status.stringValue = "Result: storage_denied"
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
struct AxisExportSandboxQA {
    @MainActor
    static func main() {
        // A print-only expected fixture is useful for proving exact bytes
        // without an app launch, panel, or data access. This path exits first.
        if CommandLine.arguments == [CommandLine.arguments[0], "--expected-fixture"] {
            // Deliberately not implemented through this app process: build
            // script publishes the independently reproducible static JSON.
            return
        }
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let delegate = AxisExportSandboxHarness()
        app.delegate = delegate
        withExtendedLifetime(delegate) { app.run() }
    }
}
