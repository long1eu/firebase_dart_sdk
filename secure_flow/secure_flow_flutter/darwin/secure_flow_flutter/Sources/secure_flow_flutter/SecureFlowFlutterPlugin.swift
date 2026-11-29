import AuthenticationServices
import Foundation

#if os(iOS)
  import Flutter
  import UIKit
#elseif os(macOS)
  import AppKit
  import FlutterMacOS
#endif

/// The native side of secure_flow_flutter. Each provider has its own method channel
/// (`secure_flow_flutter/<provider>`); this version has Apple's only.
///
/// Nothing here logs: no print, NSLog or os_log, so no token, code, nonce or name reaches the
/// system log. The channel's calls and the controller's delegate run on the main thread.
///
/// Known limits, none of which can deliver a credential to the wrong sign-in:
///
/// - No cancel when the Dart side goes away. A hot restart keeps the engine and this plugin, and
///   tells the plugin nothing; the plugin does not implement `detachFromEngine` either (iOS only,
///   and not called on a hot restart). `active` then stays set and its sheet stays up: every new
///   sign-in is `busy` until the person closes the sheet. Its answer goes to a reply nobody reads.
/// - A `cancel` may never be answered. On iOS 16 and macOS 13 and later the reply waits for the
///   delegate to fire after `controller.cancel()`. If Apple never fires it, the `FlutterResult` is
///   never called and `active` stays set until the app restarts. No timer answers it instead: a
///   freed slot could start a second controller beside a sheet that is still on screen. The Dart
///   side stops waiting after `ProviderAppChannel.cancelWait`.
public class SecureFlowFlutterPlugin: NSObject, FlutterPlugin {
  /// The request whose controller may still be on screen. Kept until its delegate fires, even
  /// after its answer went (a cancel), so that no second controller starts alongside it.
  var active: AppleSignInRequest?

  private let anchorProvider: () -> ASPresentationAnchor?
  private let startRequest: (AppleSignInRequest, String, [ASAuthorization.Scope]) -> Void

  /// [anchorProvider] gives the window of the sheet; [startRequest] presents a request (its
  /// default calls `start`). Both are seams for tests.
  init(
    anchorProvider: @escaping () -> ASPresentationAnchor? = { AppleSignInMapping.anchor() },
    startRequest: @escaping (AppleSignInRequest, String, [ASAuthorization.Scope]) -> Void = {
      $0.start(hashedNonce: $1, scopes: $2)
    }
  ) {
    self.anchorProvider = anchorProvider
    self.startRequest = startRequest
  }

  public static func register(with registrar: FlutterPluginRegistrar) {
    #if os(iOS)
      let messenger = registrar.messenger()
      let anchor: () -> ASPresentationAnchor? = { [weak registrar] in
        AppleSignInMapping.anchor(preferring: registrar?.viewController?.view.window)
      }
    #else
      let messenger = registrar.messenger
      let anchor: () -> ASPresentationAnchor? = { [weak registrar] in
        AppleSignInMapping.anchor(preferring: registrar?.view?.window)
      }
    #endif
    let apple = FlutterMethodChannel(name: "secure_flow_flutter/apple", binaryMessenger: messenger)
    registrar.addMethodCallDelegate(
      SecureFlowFlutterPlugin(anchorProvider: anchor), channel: apple)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "availability":
      result(AppleSignInMapping.availability())
    case "signIn":
      signIn(call.arguments, result: result)
    case "cancel":
      // Answered once nothing of that sign-in is on screen (see AppleSignInRequest.cancel), or at
      // once for a generation that is not the active one.
      if let args = call.arguments as? [String: Any], let generation = args["generation"] as? Int,
        let request = active, request.generation == generation
      {
        request.cancel { result(nil) }
      } else {
        result(nil)
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func signIn(_ arguments: Any?, result: @escaping FlutterResult) {
    guard active == nil else {
      result(Self.error(AppleSignInFailure("busy")))
      return
    }
    guard let args = arguments as? [String: Any],
      let generation = args["generation"] as? Int,
      let nonce = args["nonce"] as? String, AppleSignInMapping.isHashedNonce(nonce),
      let names = args["scopes"] as? [String], let scopes = AppleSignInMapping.scopes(names)
    else {
      result(Self.error(AppleSignInFailure("invalidRequest")))
      return
    }
    guard let anchor = anchorProvider() else {
      result(Self.error(AppleSignInFailure("noWindow")))
      return
    }
    let request = AppleSignInRequest(generation: generation, anchor: anchor) { outcome in
      switch outcome {
      case .success(let answer): result(answer)
      case .failure(let failure): result(Self.error(failure))
      }
    }
    // `active` is the only strong reference to the request, and this closure runs from inside
    // the request's `finish()`: clearing `active` here may release the request while `finish()` is
    // still on the stack. That holds only by convention: `finish()` must not touch `self` after it
    // calls `onFinished` (see the note there). `unowned` is safe for the same reason: the request
    // is alive whenever it calls this.
    request.onFinished = { [weak self, unowned request] in
      if self?.active === request {
        self?.active = nil
      }
    }
    active = request
    startRequest(request, nonce, scopes)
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
