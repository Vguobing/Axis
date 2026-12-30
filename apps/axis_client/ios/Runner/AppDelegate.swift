import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var buildInfoChannel: AxisBuildInfoChannel?
  private var remoteTransportChannel: AxisRemoteTransportChannel?
  private var remoteCredentialsChannel: AxisRemoteCredentialsChannel?
  private var remoteOutboxChannel: AxisRemoteOutboxChannel?
  private var remoteQRScanChannel: AxisRemoteQRScanChannel?
  private var remoteEnrollmentV2Channel: AxisRemoteEnrollmentV2Channel?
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
    remoteEnrollmentV2Channel?.dispose()
    let messenger = engineBridge.applicationRegistrar.messenger()
    buildInfoChannel?.dispose()
    buildInfoChannel = AxisBuildInfoChannel(messenger: messenger)
    remoteTransportChannel = AxisRemoteTransportChannel(messenger: messenger)
    remoteCredentialsChannel = AxisRemoteCredentialsChannel(messenger: messenger)
    remoteOutboxChannel = AxisRemoteOutboxChannel(messenger: messenger)
    remoteQRScanChannel = AxisRemoteQRScanChannel(messenger: messenger)
    remoteEnrollmentV2Channel = AxisRemoteEnrollmentV2Channel(messenger: messenger)
  }
}
