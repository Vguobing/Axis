// One explicitly requested in-memory QR scan. The Dart invitation parser and
// user-confirmed pairing remain authoritative; this channel never connects.
import Foundation

struct AxisQRScanGate {
  private(set) var active: UUID?
  mutating func begin() -> UUID? {
    guard active == nil else { return nil }
    let id = UUID()
    active = id
    return id
  }
  func accepts(_ id: UUID) -> Bool { active == id }
  mutating func finish(_ id: UUID) -> Bool {
    guard accepts(id) else { return false }
    active = nil
    return true
  }
}

enum AxisQRScanVisibility {
  static func allowsPreview(operation: Bool, appActive: Bool, sceneActive: Bool) -> Bool {
    operation && appActive && sceneActive
  }
}

enum AxisQRScanText {
  static func valid(_ text: String?) -> String? {
    guard let text = text, !text.isEmpty,
          text.utf8.count <= 2048,
          text.utf8.allSatisfy({ $0 >= 32 && $0 != 127 })
    else { return nil }
    return text
  }
}

#if !AXIS_REMOTE_QR_SCAN_TEST
import AVFoundation
import CoreFoundation
import Flutter
import UIKit

// Queue owns all capture configuration/start/stop. Cancellation is latched
// synchronously so a delayed configuration cannot start a new capture.
private final class AxisQRScanCamera {
  let session = AVCaptureSession()
  private let queue = DispatchQueue(label: "axis.remote.qr.camera")
  private let lock = NSLock()
  private var cancelled = false

  private var isCancelled: Bool {
    lock.lock(); defer { lock.unlock() }
    return cancelled
  }

  func start(delegate: AVCaptureMetadataOutputObjectsDelegate,
             completion: @escaping (Bool) -> Void) {
    queue.async { [self, weak delegate] in
      guard !isCancelled, let delegate = delegate else { return }
      var configured = false
      session.beginConfiguration()
      defer {
        session.commitConfiguration()
        if !isCancelled {
          if configured {
            session.startRunning()
            if isCancelled, session.isRunning { session.stopRunning() }
          }
          let ready = configured && session.isRunning
          DispatchQueue.main.async { [weak self] in
            guard let self = self, !self.isCancelled else { return }
            completion(ready)
          }
        }
      }
      guard let device = AVCaptureDevice.default(.builtInWideAngleCamera,
                                                   for: .video, position: .back),
            let input = try? AVCaptureDeviceInput(device: device),
            session.canAddInput(input) else { return }
      session.addInput(input)
      let output = AVCaptureMetadataOutput()
      guard session.canAddOutput(output) else { return }
      session.addOutput(output)
      guard output.availableMetadataObjectTypes.contains(.qr) else { return }
      output.setMetadataObjectsDelegate(delegate, queue: .main)
      output.metadataObjectTypes = [.qr]
      configured = true
    }
  }

  func stop() {
    lock.lock()
    let already = cancelled
    cancelled = true
    lock.unlock()
    guard !already else { return }
    queue.async { [self] in
      if session.isRunning { session.stopRunning() }
      for output in session.outputs {
        (output as? AVCaptureMetadataOutput)?.setMetadataObjectsDelegate(nil, queue: nil)
      }
    }
  }
}

private enum AxisQRScanOutcome {
  case value(String)
  case cancelled
  case failed(String)
}

// Native, full-screen scanner; only video preview and QR metadata, no photo,
// audio, frame retention, clipboard, logging, or network.
private final class AxisQRScanViewController: UIViewController,
    AVCaptureMetadataOutputObjectsDelegate {
  private let english: Bool
  private let camera = AxisQRScanCamera()
  private let preview: AVCaptureVideoPreviewLayer
  private var onFinish: ((AxisQRScanOutcome) -> Void)?
  private var started = false
  private var ready = false
  private var observers: [NSObjectProtocol] = []

  init(english: Bool, finish: @escaping (AxisQRScanOutcome) -> Void) {
    self.english = english
    preview = AVCaptureVideoPreviewLayer(session: camera.session)
    onFinish = finish
    super.init(nibName: nil, bundle: nil)
    // Keep the presenting FlutterViewController in the hierarchy. A regular
    // fullScreen presentation sends viewDidDisappear -> Flutter paused, which
    // is deliberately treated as departure and cancels this very scan.
    // overFullScreen is still visually opaque (black scanner view), and true
    // app/scene background continues to cancel via the existing observers.
    modalPresentationStyle = .overFullScreen
  }
  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError() }
  deinit {
    observers.forEach(NotificationCenter.default.removeObserver)
    camera.stop()
  }

  private func tr(_ zh: String, _ en: String) -> String { english ? en : zh }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .black
    preview.videoGravity = .resizeAspectFill
    preview.isHidden = true
    view.layer.insertSublayer(preview, at: 0)

    let top = UIView()
    top.backgroundColor = UIColor.black.withAlphaComponent(0.72)
    top.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(top)
    let title = UILabel()
    title.text = tr("扫描配对二维码", "Scan pairing QR")
    title.font = UIFont.preferredFont(forTextStyle: .headline)
    title.adjustsFontForContentSizeCategory = true
    title.textColor = .white
    title.numberOfLines = 2
    title.translatesAutoresizingMaskIntoConstraints = false
    let cancel = UIButton(type: .system)
    cancel.setTitle(tr("取消", "Cancel"), for: .normal)
    cancel.titleLabel?.font = UIFont.preferredFont(forTextStyle: .body)
    cancel.titleLabel?.adjustsFontForContentSizeCategory = true
    cancel.tintColor = .white
    cancel.translatesAutoresizingMaskIntoConstraints = false
    cancel.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
    top.addSubview(title)
    top.addSubview(cancel)
    let guide = UIView()
    guide.isUserInteractionEnabled = false
    guide.backgroundColor = .clear
    guide.layer.borderColor = UIColor.white.cgColor
    guide.layer.borderWidth = 2
    guide.layer.cornerRadius = 18
    guide.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(guide)
    let hint = UILabel()
    hint.text = tr("对准你信任的 Mac 上的 Axis 二维码。扫描后仍需确认配对。",
                   "Aim at the Axis QR code on your trusted Mac. Pairing still requires your confirmation.")
    hint.textColor = .white
    hint.backgroundColor = UIColor.black.withAlphaComponent(0.78)
    hint.font = UIFont.preferredFont(forTextStyle: .body)
    hint.adjustsFontForContentSizeCategory = true
    hint.textAlignment = .center
    hint.numberOfLines = 0
    hint.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(hint)
    let safe = view.safeAreaLayoutGuide
    // Prefer a 260pt square, but accommodate landscape and dynamic text.
    let preferredSize = guide.widthAnchor.constraint(equalToConstant: 260)
    preferredSize.priority = .defaultHigh
    NSLayoutConstraint.activate([
      top.topAnchor.constraint(equalTo: safe.topAnchor),
      top.leadingAnchor.constraint(equalTo: safe.leadingAnchor),
      top.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
      title.leadingAnchor.constraint(equalTo: top.leadingAnchor, constant: 18),
      title.topAnchor.constraint(equalTo: top.topAnchor, constant: 12),
      title.bottomAnchor.constraint(equalTo: top.bottomAnchor, constant: -12),
      cancel.leadingAnchor.constraint(greaterThanOrEqualTo: title.trailingAnchor, constant: 8),
      cancel.trailingAnchor.constraint(equalTo: top.trailingAnchor, constant: -18),
      cancel.centerYAnchor.constraint(equalTo: top.centerYAnchor),
      cancel.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      guide.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
      guide.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
      guide.widthAnchor.constraint(equalTo: guide.heightAnchor),
      guide.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor, multiplier: 0.72),
      guide.widthAnchor.constraint(lessThanOrEqualTo: safe.heightAnchor, multiplier: 0.42),
      preferredSize,
      hint.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 18),
      hint.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -18),
      hint.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -12),
    ])
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    preview.frame = view.bounds
    if let connection = preview.connection, connection.isVideoOrientationSupported {
      switch view.window?.windowScene?.interfaceOrientation {
      case .landscapeLeft: connection.videoOrientation = .landscapeLeft
      case .landscapeRight: connection.videoOrientation = .landscapeRight
      case .portraitUpsideDown: connection.videoOrientation = .portraitUpsideDown
      default: connection.videoOrientation = .portrait
      }
    }
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    guard onFinish != nil else { dismiss(animated: false); return }
    guard !started else { return }
    started = true
    // Hide synchronously before app/scene deactivation (including permission
    // sheets). Do not cancel an owned permission alert. True background
    // separately cancels the operation in the channel.
    for name in [UIApplication.willResignActiveNotification, UIScene.willDeactivateNotification] {
      observers.append(NotificationCenter.default.addObserver(forName: name,
        object: nil, queue: .main) { [weak self] _ in self?.maskPreview() })
    }
    for name in [UIApplication.didBecomeActiveNotification, UIScene.didActivateNotification] {
      observers.append(NotificationCenter.default.addObserver(forName: name,
        object: nil, queue: .main) { [weak self] _ in self?.syncPreview() })
    }
    syncPreview()
    for name in [AVCaptureSession.runtimeErrorNotification, AVCaptureSession.wasInterruptedNotification] {
      observers.append(NotificationCenter.default.addObserver(forName: name,
        object: camera.session, queue: .main) { [weak self] _ in
          self?.complete(.failed("camera_unavailable"))
      })
    }
    switch AVCaptureDevice.authorizationStatus(for: .video) {
    case .authorized: beginCapture()
    case .notDetermined:
      AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
        DispatchQueue.main.async {
          guard let self = self, self.onFinish != nil else { return }
          if granted { self.beginCapture() }
          else { self.complete(.failed("camera_denied")) }
        }
      }
    default: complete(.failed("camera_denied"))
    }
  }

  private var canShowPreview: Bool {
    AxisQRScanVisibility.allowsPreview(
      operation: onFinish != nil,
      appActive: UIApplication.shared.applicationState == .active,
      sceneActive: viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive)
  }

  private func maskPreview() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    preview.isHidden = true
    CATransaction.commit()
  }

  private func syncPreview() {
    if !canShowPreview { maskPreview(); return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    preview.isHidden = false
    CATransaction.commit()
  }

  private func beginCapture() {
    guard onFinish != nil,
          UIApplication.shared.applicationState != .background else {
      complete(.cancelled); return
    }
    camera.start(delegate: self) { [weak self] started in
      guard let self = self, self.onFinish != nil else { return }
      if started { self.ready = true; self.syncPreview() }
      else { self.complete(.failed("camera_unavailable")) }
    }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    complete(.cancelled)
  }

  @objc private func cancelTapped() { complete(.cancelled) }

  func stopCapture() {
    onFinish = nil
    ready = false
    maskPreview()
    observers.forEach(NotificationCenter.default.removeObserver)
    observers.removeAll()
    camera.stop()
  }

  private func complete(_ outcome: AxisQRScanOutcome) {
    guard let callback = onFinish else { return }
    stopCapture()
    callback(outcome)
  }

  func metadataOutput(_ output: AVCaptureMetadataOutput,
                      didOutput metadataObjects: [AVMetadataObject],
                      from connection: AVCaptureConnection) {
    guard ready, canShowPreview, !preview.isHidden else { return }
    // Don't silently choose between two visible QR codes.
    let codes = metadataObjects.compactMap { $0 as? AVMetadataMachineReadableCodeObject }
      .filter { $0.type == .qr }
    guard codes.count == 1 else { return }
    guard let text = AxisQRScanText.valid(codes[0].stringValue) else {
      complete(.failed("invalid_qr")); return
    }
    complete(.value(text))
  }
}

final class AxisRemoteQRScanChannel {
  private let channel: FlutterMethodChannel
  private var gate = AxisQRScanGate()
  private var result: FlutterResult?
  private var controller: AxisQRScanViewController?
  private var timeout: DispatchWorkItem?
  private var observers: [NSObjectProtocol] = []
  private var disposed = false

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "axis/remote-qr-scan", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      DispatchQueue.main.async {
        guard let self = self, !self.disposed else {
          result(FlutterError(code: "unavailable", message: nil, details: nil)); return
        }
        self.handle(call, result: result)
      }
    }
    for name in [UIApplication.didEnterBackgroundNotification, UIScene.didEnterBackgroundNotification] {
      observers.append(NotificationCenter.default.addObserver(forName: name,
        object: nil, queue: .main) { [weak self] _ in self?.cancel() })
    }
  }

  deinit {
    observers.forEach(NotificationCenter.default.removeObserver)
    timeout?.cancel()
    // AppDelegate explicitly disposes on engine replacement; this fallback
    // still stops a retained presented scanner if the owner is torn down.
    if let controller = controller {
      DispatchQueue.main.async {
        controller.stopCapture()
        controller.dismiss(animated: false)
      }
    }
  }

  func dispose() {
    guard !disposed else { return }
    disposed = true
    channel.setMethodCallHandler(nil)
    observers.forEach(NotificationCenter.default.removeObserver)
    observers.removeAll()
    cancel()
  }

  private func cancel() {
    if let id = gate.active { finish(id, .cancelled) }
  }

  private func presenter() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .filter { $0.activationState == .foregroundActive }
    guard scenes.count == 1,
          let root = scenes[0].windows.first(where: { $0.isKeyWindow })?.rootViewController,
          root.viewIfLoaded?.window != nil,
          root.presentedViewController == nil,
          !root.isBeingDismissed, !root.isBeingPresented else { return nil }
    return root
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "scan":
      guard let args = call.arguments as? [String: Any], args.count == 1,
            let number = args["english"] as? NSNumber,
            CFGetTypeID(number) == CFBooleanGetTypeID() else {
        result(FlutterError(code: "invalid_input", message: nil, details: nil)); return
      }
      guard gate.active == nil, let presenter = presenter(),
            let id = gate.begin() else {
        result(FlutterError(code: "unavailable", message: nil, details: nil)); return
      }
      self.result = result
      let scanner = AxisQRScanViewController(english: number.boolValue) {
        [weak self] outcome in self?.finish(id, outcome)
      }
      controller = scanner
      let timeout = DispatchWorkItem { [weak self] in self?.finish(id, .cancelled) }
      self.timeout = timeout
      DispatchQueue.main.asyncAfter(deadline: .now() + 90, execute: timeout)
      presenter.present(scanner, animated: false)
    case "cancel":
      guard call.arguments == nil || call.arguments is NSNull else {
        result(FlutterError(code: "invalid_input", message: nil, details: nil)); return
      }
      cancel()
      result(nil)
    default: result(FlutterMethodNotImplemented)
    }
  }

  private func finish(_ id: UUID, _ outcome: AxisQRScanOutcome) {
    guard gate.finish(id) else { return }
    timeout?.cancel()
    timeout = nil
    let callback = result
    result = nil
    let scanner = controller
    controller = nil
    scanner?.stopCapture()
    scanner?.dismiss(animated: false)
    switch outcome {
    case .value(let text): callback?(text)
    case .cancelled: callback?(nil)
    case .failed(let code): callback?(FlutterError(code: code, message: nil, details: nil))
    }
  }
}
#endif
