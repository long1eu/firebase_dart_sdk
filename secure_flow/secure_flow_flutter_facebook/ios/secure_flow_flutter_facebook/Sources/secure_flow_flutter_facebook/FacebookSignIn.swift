import Foundation
import UIKit

#if canImport(FacebookLogin)
  import FacebookLogin
#else
  import FBSDKLoginKit
#endif

/// A failure of a Facebook Login request, as the Dart side reads it: a code from a fixed list and,
/// for an error of the SDK, its numeric code. Never a message of the SDK or any part of a token.
struct FacebookSignInFailure: Error, Equatable {
  let code: String
  let nativeCode: Int?

  init(_ code: String, nativeCode: Int? = nil) {
    self.code = code
    self.nativeCode = nativeCode
  }
}

/// The pure mappings of the Facebook presenter on iOS.
enum FacebookSignInMapping {
  /// Whether [nonce] is a SHA-256 hash in lowercase hex, the only nonce the Dart side sends:
  /// Facebook copies it into the `nonce` claim of the ID token, and Firebase checks that claim
  /// against the SHA-256 of the raw nonce. A raw nonce must never reach Facebook.
  static func isHashedNonce(_ nonce: String) -> Bool {
    nonce.utf8.count == 64
      && nonce.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }

  /// The permissions the Dart side sent, or nil when one is not lowercase letters and underscores.
  /// The Dart side checks them first; this is the second check.
  static func permissions(_ value: Any?) -> [String]? {
    guard let names = value as? [String] else {
      return nil
    }
    for name in names {
      let valid =
        !name.isEmpty && name.utf8.allSatisfy { (97...122).contains($0) || $0 == 95 }
      if !valid {
        return nil
      }
    }
    return names
  }

  /// Whether the SDK can run a login: an app id and a client token (`FacebookAppID` and
  /// `FacebookClientToken`), the URL scheme `fb<app id><suffix>` registered in `CFBundleURLTypes`
  /// (without it the SDK raises an Objective-C exception on login, which would end the app), and
  /// explicit `FacebookAutoLogAppEventsEnabled` and `FacebookAdvertiserIDCollectionEnabled`
  /// entries (true or false): the SDK turns both on when they are missing, so the plugin starts it
  /// only once the app has made that choice.
  static func isConfigured(info: [String: Any]) -> Bool {
    guard let appID = info["FacebookAppID"] as? String, !appID.isEmpty,
      let token = info["FacebookClientToken"] as? String, !token.isEmpty,
      info["FacebookAutoLogAppEventsEnabled"] is Bool,
      info["FacebookAdvertiserIDCollectionEnabled"] is Bool
    else {
      return false
    }
    let suffix = info["FacebookUrlSchemeSuffix"] as? String ?? ""
    let scheme = "fb\(appID)\(suffix)"
    guard let types = info["CFBundleURLTypes"] as? [[String: Any]] else {
      return false
    }
    return types.contains { ($0["CFBundleURLSchemes"] as? [String])?.contains(scheme) ?? false }
  }

  /// Whether [url] is a return URL for the SDK: its scheme is `fb<app id><suffix>` of [info]. Other
  /// URLs of the app are not the SDK's to see.
  static func isReturnURL(_ url: URL, info: [String: Any]) -> Bool {
    guard let appID = info["FacebookAppID"] as? String, !appID.isEmpty else {
      return false
    }
    let suffix = info["FacebookUrlSchemeSuffix"] as? String ?? ""
    return url.scheme?.lowercased() == "fb\(appID)\(suffix)".lowercased()
  }

  /// isConfigured for the app's own Info.plist.
  static func isConfiguredByInfoPlist() -> Bool {
    isConfigured(info: Bundle.main.infoDictionary ?? [:])
  }

  /// The view controller to show the login from: the topmost one presented over the Flutter view,
  /// when its window is in a foreground-active scene; otherwise over the key window of a
  /// foreground-active scene. Nil when there is none: a login on a background or hidden window
  /// might never show, so the sign-in fails with `noWindow` instead of a guess.
  static func presenter(flutterViewController: UIViewController?) -> UIViewController? {
    if let flutter = flutterViewController, let window = flutter.view.window,
      window.windowScene?.activationState == .foregroundActive
    {
      return topmost(flutter)
    }
    let window = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .filter { $0.activationState == .foregroundActive }
      .flatMap { $0.windows }
      .first { $0.isKeyWindow }
    return window?.rootViewController.map(topmost)
  }

  private static func topmost(_ viewController: UIViewController) -> UIViewController {
    var top = viewController
    while let presented = top.presentedViewController, !presented.isBeingDismissed {
      top = presented
    }
    return top
  }

  /// The failure for an error of the SDK. Reads only the domain and the code.
  static func failure(for error: Error) -> FacebookSignInFailure {
    let nsError = error as NSError
    guard nsError.domain.hasPrefix("com.facebook.sdk") else {
      return FacebookSignInFailure("unknown")
    }
    return FacebookSignInFailure("failed", nativeCode: nsError.code)
  }

  /// What the Dart side gets for the outcome of a Limited Login. [idToken] is read only on success
  /// (the SDK's current authentication token, which it sets before calling back).
  static func answer(for outcome: LoginResult, idToken: () -> String?) -> Result<
    [String: Any], FacebookSignInFailure
  > {
    switch outcome {
    case .success:
      guard let token = idToken(), !token.isEmpty else {
        return .failure(FacebookSignInFailure("invalidResponse"))
      }
      return .success(["idToken": token])
    case .cancelled:
      return .failure(FacebookSignInFailure("canceled"))
    case .failed(let error):
      return .failure(failure(for: error))
    }
  }
}
