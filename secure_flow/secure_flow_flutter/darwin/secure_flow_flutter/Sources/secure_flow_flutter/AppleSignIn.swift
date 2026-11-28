import AuthenticationServices
import Foundation

#if os(iOS)
  import UIKit
#elseif os(macOS)
  import AppKit
#endif

/// A failure of a Sign in with Apple request, as the Dart side reads it: a code from a fixed list
/// and, for an ASAuthorizationError, its numeric code. Never a message of the system or any part of
/// a credential.
struct AppleSignInFailure: Error, Equatable {
  let code: String
  let nativeCode: Int?

  init(_ code: String, nativeCode: Int? = nil) {
    self.code = code
    self.nativeCode = nativeCode
  }
}

/// The pure mappings of the Apple presenter, tested by RunnerTests.
enum AppleSignInMapping {
  /// The native scopes for the names the Dart side sends (`email`, `fullName`), or nil when one is
  /// unknown. The Dart side maps the OAuth scopes first; this is the second check.
  static func scopes(_ names: [String]) -> [ASAuthorization.Scope]? {
    var scopes: [ASAuthorization.Scope] = []
    for name in names {
      let scope: ASAuthorization.Scope
      switch name {
      case "email": scope = .email
      case "fullName": scope = .fullName
      default: return nil
      }
      if !scopes.contains(scope) {
        scopes.append(scope)
      }
    }
    return scopes
  }

  /// Whether [nonce] is a SHA-256 hash in lowercase hex, the only nonce the Dart side sends: a raw
  /// nonce must never reach Apple.
  static func isHashedNonce(_ nonce: String) -> Bool {
    nonce.utf8.count == 64
      && nonce.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
  }

  /// The failure for an error of ASAuthorizationController. Reads only the domain and the code.
  static func failure(for error: Error) -> AppleSignInFailure {
    let nsError = error as NSError
    guard nsError.domain == ASAuthorizationError.errorDomain else {
      return AppleSignInFailure("unknown")
    }
    // Raw values, so that codes added in later SDKs need no availability checks.
    switch nsError.code {
    case 1001: return AppleSignInFailure("canceled", nativeCode: 1001)
    case 1002: return AppleSignInFailure("invalidResponse", nativeCode: 1002)
    case 1003: return AppleSignInFailure("notHandled", nativeCode: 1003)
    case 1004: return AppleSignInFailure("failed", nativeCode: 1004)
    case 1005: return AppleSignInFailure("notInteractive", nativeCode: 1005)
    default: return AppleSignInFailure("unknown", nativeCode: nsError.code)
    }
  }

  /// What the Dart side gets for a credential, or a failure when it has no identity token.
  static func answer(
    identityToken: Data?, authorizationCode: Data?, user: String, email: String?,
    fullName: PersonNameComponents?
  ) -> Result<[String: Any], AppleSignInFailure> {
    guard let data = identityToken, let token = String(data: data, encoding: .utf8),
      !token.isEmpty
    else {
      return .failure(AppleSignInFailure("invalidResponse"))
    }
    var answer: [String: Any] = ["identityToken": token, "user": user]
    if let data = authorizationCode, let code = String(data: data, encoding: .utf8) {
      answer["authorizationCode"] = code
    }
    if let email = email {
      answer["email"] = email
    }
    if let name = fullName {
      var parts: [String: String] = [:]
      parts["givenName"] = name.givenName
      parts["familyName"] = name.familyName
      parts["middleName"] = name.middleName
      parts["nickname"] = name.nickname
      parts["namePrefix"] = name.namePrefix
      parts["nameSuffix"] = name.nameSuffix
      if !parts.isEmpty {
        answer["fullName"] = parts
      }
    }
    return .success(answer)
  }

  /// The platform and version the Dart side checks, and the result of the `#available` check.
  static func availability() -> [String: Any] {
    let version = ProcessInfo.processInfo.operatingSystemVersion
    #if os(iOS)
      let platform = "ios"
    #else
      let platform = "macos"
    #endif
    var available = false
    if #available(iOS 13.0, macOS 10.15, *) {
      available = true
    }
    return [
      "platform": platform,
      "major": version.majorVersion,
      "minor": version.minorVersion,
      "patch": version.patchVersion,
      "available": available,
    ]
  }

  /// The window to show the sheet on: the key window of the app (iOS), its main window (macOS).
  static func anchor() -> ASPresentationAnchor? {
    #if os(iOS)
      let windows = UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .flatMap { $0.windows }
      return windows.first { $0.isKeyWindow } ?? windows.first
    #else
      return NSApplication.shared.mainWindow ?? NSApplication.shared.keyWindow
        ?? NSApplication.shared.windows.first
    #endif
  }
}

/// One Sign in with Apple request: its controller's delegate and presentation context. Calls
/// [completion] exactly once. Logs nothing.
final class AppleSignInRequest: NSObject, ASAuthorizationControllerDelegate,
  ASAuthorizationControllerPresentationContextProviding
{
  private let anchor: ASPresentationAnchor
  private var completion: ((Result<[String: Any], AppleSignInFailure>) -> Void)?
  private var controller: ASAuthorizationController?

  init(
    anchor: ASPresentationAnchor,
    completion: @escaping (Result<[String: Any], AppleSignInFailure>) -> Void
  ) {
    self.anchor = anchor
    self.completion = completion
  }

  func start(hashedNonce: String, scopes: [ASAuthorization.Scope]) {
    let request = ASAuthorizationAppleIDProvider().createRequest()
    request.requestedScopes = scopes
    request.nonce = hashedNonce
    let controller = ASAuthorizationController(authorizationRequests: [request])
    controller.delegate = self
    controller.presentationContextProvider = self
    self.controller = controller
    controller.performRequests()
  }

  func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
    anchor
  }

  func authorizationController(
    controller: ASAuthorizationController,
    didCompleteWithAuthorization authorization: ASAuthorization
  ) {
    guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential else {
      finish(.failure(AppleSignInFailure("invalidResponse")))
      return
    }
    finish(
      AppleSignInMapping.answer(
        identityToken: credential.identityToken,
        authorizationCode: credential.authorizationCode,
        user: credential.user,
        email: credential.email,
        fullName: credential.fullName))
  }

  func authorizationController(
    controller: ASAuthorizationController, didCompleteWithError error: Error
  ) {
    finish(.failure(AppleSignInMapping.failure(for: error)))
  }

  private func finish(_ result: Result<[String: Any], AppleSignInFailure>) {
    let completion = self.completion
    self.completion = nil
    controller = nil
    completion?(result)
  }
}
