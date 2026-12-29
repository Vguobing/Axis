import Cocoa

@main struct AxisWindowChromeTest {
  @MainActor static func main() {
    let app = NSApplication.shared
    _ = app.setActivationPolicy(.prohibited)
    // Construct an isolated, never-ordered-front NSWindow: no real app UI.
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 520),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    AxisWindowChrome.configure(window, theme: "dark")
    precondition(window.styleMask.contains(.fullSizeContentView))
    precondition(window.styleMask.contains(.titled) && window.styleMask.contains(.closable) && window.styleMask.contains(.miniaturizable) && window.styleMask.contains(.resizable))
    precondition(window.titleVisibility == .hidden && window.titlebarAppearsTransparent)
    if #available(macOS 11.0, *) { precondition(window.titlebarSeparatorStyle == .none) }
    for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
      guard let control = window.standardWindowButton(button) else { fatalError("native traffic light missing") }
      precondition(!control.isHidden)
      let rect = control.convert(control.bounds, to: nil)
      precondition(rect.maxX <= 78, "native traffic lights no longer fit integrated Flutter spacer")
      let distanceFromTop = window.frame.height - rect.midY
      precondition(distanceFromTop >= 0 && distanceFromTop <= 44, "traffic lights outside the single toolbar row")
    }
    let dark = window.backgroundColor.usingColorSpace(.sRGB)!
    precondition(abs(dark.redComponent - 29.0/255) < 0.005 && abs(dark.greenComponent - 32.0/255) < 0.005 && abs(dark.blueComponent - 34.0/255) < 0.005)
    AxisWindowChrome.updateTheme(window, theme: "light")
    let light = window.backgroundColor.usingColorSpace(.sRGB)!
    precondition(abs(light.redComponent - 244.0/255) < 0.005 && abs(light.greenComponent - 245.0/255) < 0.005 && abs(light.blueComponent - 247.0/255) < 0.005)
    AxisWindowChrome.updateTheme(window, theme: "system")
    precondition(window.appearance == nil)
    precondition(!window.isVisible)
    window.close()
    print("Isolated native transparent titlebar, system controls, reserved width and matching dark/light colors: PASS")
  }
}
