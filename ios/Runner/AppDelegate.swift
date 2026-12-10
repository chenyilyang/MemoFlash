import Flutter
import Network
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let pathMonitor = NWPathMonitor()
  private let monitorQueue = DispatchQueue(label: "memojourney.network.monitor")
  private var latestConnectionType: String = "unknown"

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    pathMonitor.pathUpdateHandler = { [weak self] path in
      let next: String
      if path.status != .satisfied {
        next = "none"
      } else if path.usesInterfaceType(.wifi) || path.usesInterfaceType(.wiredEthernet) {
        next = "wifi"
      } else if path.usesInterfaceType(.cellular) {
        next = "cellular"
      } else {
        next = "other"
      }
      self?.latestConnectionType = next
    }
    pathMonitor.start(queue: monitorQueue)
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "MemoJourneyNetworkChannel") {
      let channel = FlutterMethodChannel(
        name: "memojourney/network",
        binaryMessenger: registrar.messenger()
      )
      channel.setMethodCallHandler { [weak self] call, result in
        if call.method == "getConnectionType" {
          result(self?.latestConnectionType ?? "unknown")
        } else {
          result(FlutterMethodNotImplemented)
        }
      }
    }
  }
}
