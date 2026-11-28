import AuthenticationServices
import Foundation

#if os(iOS)
  import Flutter
#elseif os(macOS)
  import FlutterMacOS
#endif

/// The native side of secure_flow_flutter. Each provider has its own method channel
/// (`secure_flow_flutter/<provider>`); this version has Apple's only.
///
/// Nothing here logs: no print, NSLog or os_log, so no token, code, nonce or name reaches the
/// system log.
public class SecureFlowFlutterPlugin: NSObject, FlutterPlugin {
  /// The request on screen, kept alive until its delegate answers. One at a time.
  private var pending: AppleSignInRequest?

  public static func register(with registrar: FlutterPluginRegistrar) {
    #if os(iOS)
      let messenger = registrar.messenger()
    #else
      let messenger = registrar.messenger
    #endif
    let apple = FlutterMethodChannel(name: "secure_flow_flutter/apple", binaryMessenger: messenger)
    registrar.addMethodCallDelegate(SecureFlowFlutterPlugin(), channel: apple)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "availability":
      result(AppleSignInMapping.availability())
    case "signIn":
      signIn(call.arguments, result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func signIn(_ arguments: Any?, result: @escaping FlutterResult) {
    guard #available(iOS 13.0, macOS 10.15, *) else {
      result(Self.error(AppleSignInFailure("unavailable")))
      return
    }
    guard pending == nil else {
      result(Self.error(AppleSignInFailure("busy")))
      return
    }
    guard let args = arguments as? [String: Any],
      let nonce = args["nonce"] as? String, AppleSignInMapping.isHashedNonce(nonce),
      let names = args["scopes"] as? [String], let scopes = AppleSignInMapping.scopes(names)
    else {
      result(Self.error(AppleSignInFailure("invalidRequest")))
      return
    }
    guard let anchor = AppleSignInMapping.anchor() else {
      result(Self.error(AppleSignInFailure("noWindow")))
      return
    }
    let request = AppleSignInRequest(anchor: anchor) { [weak self] outcome in
      self?.pending = nil
      switch outcome {
      case .success(let answer): result(answer)
      case .failure(let failure): result(Self.error(failure))
      }
    }
    pending = request
    request.start(hashedNonce: nonce, scopes: scopes)
  }

  /// A FlutterError with a fixed message: the Dart side writes its own from the code.
  static func error(_ failure: AppleSignInFailure) -> FlutterError {
    var details: [String: Any]?
    if let nativeCode = failure.nativeCode {
      details = ["nativeCode": nativeCode]
    }
    return FlutterError(code: failure.code, message: "Sign in with Apple failed.", details: details)
  }
}
