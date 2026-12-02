import Foundation

#if os(iOS)
  import Flutter
#elseif os(macOS)
  import FlutterMacOS
#endif

/// Answers `read` on the channel `firebase_app_identity` with the bundle ID of the running app, as
/// the native Firebase SDKs send it.
public class FirebaseAppIdentityPlugin: NSObject, FlutterPlugin {
  public static func register(with registrar: FlutterPluginRegistrar) {
    #if os(iOS)
      let messenger = registrar.messenger()
    #else
      let messenger = registrar.messenger
    #endif
    let channel = FlutterMethodChannel(name: "firebase_app_identity", binaryMessenger: messenger)
    registrar.addMethodCallDelegate(FirebaseAppIdentityPlugin(), channel: channel)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "read" else {
      result(FlutterMethodNotImplemented)
      return
    }
    result(["iosBundleId": Bundle.main.bundleIdentifier])
  }
}
