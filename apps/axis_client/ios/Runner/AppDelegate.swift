import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var remoteTransportChannel: AxisRemoteTransportChannel?
  private var remoteCredentialsChannel: AxisRemoteCredentialsChannel?
  private var remoteOutboxChannel: AxisRemoteOutboxChannel?
  private var remoteQRScanChannel: AxisRemoteQRScanChannel?
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    remoteTransportChannel?.dispose()
    remoteCredentialsChannel?.dispose()
    remoteOutboxChannel?.dispose()
    remoteQRScanChannel?.dispose()
    let messenger = engineBridge.applicationRegistrar.messenger()
    remoteTransportChannel = AxisRemoteTransportChannel(messenger: messenger)
    remoteCredentialsChannel = AxisRemoteCredentialsChannel(messenger: messenger)
    remoteOutboxChannel = AxisRemoteOutboxChannel(messenger: messenger)
    remoteQRScanChannel = AxisRemoteQRScanChannel(messenger: messenger)
  }
}
