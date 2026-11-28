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

  /// The platform and version the Dart side checks. `available` is always true: the plugin only
  /// builds for iOS 13 and macOS 10.15 or later (Package.swift and the podspec), where
  /// ASAuthorizationAppleIDProvider exists.
  static func availability() -> [String: Any] {
    let version = ProcessInfo.processInfo.operatingSystemVersion
    #if os(iOS)
      let platform = "ios"
    #else
      let platform = "macos"
    #endif
    return [
      "platform": platform,
      "major": version.majorVersion,
      "minor": version.minorVersion,
      "patch": version.patchVersion,
      "available": true,
    ]
  }

  /// The window to show the sheet on: the key window of a foreground-active scene (iOS), the main
  /// or key window (macOS). Nil when there is none: a sheet on a background or hidden window might
  /// never show, so the sign-in fails with `noWindow` instead.
  static func anchor() -> ASPresentationAnchor? {
    #if os(iOS)
      return UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .filter { $0.activationState == .foregroundActive }
        .flatMap { $0.windows }
        .first { $0.isKeyWindow }
    #else
      return NSApplication.shared.mainWindow ?? NSApplication.shared.keyWindow
    #endif
  }
}

/// One Sign in with Apple request: its controller's delegate and presentation context.
///
/// [completion] is called at most once: with the delegate's answer, or with `canceled` by
/// [cancel], whichever comes first; a later delegate callback is dropped. [onFinished] is called
/// once the controller is done with this request (its delegate fired, or it never started), so the
/// plugin starts no second controller alongside one that may still be on screen. Logs nothing.
final class AppleSignInRequest: NSObject, ASAuthorizationControllerDelegate,
  ASAuthorizationControllerPresentationContextProviding
{
  /// The number the Dart side gave this sign-in; a `cancel` names it.
  let generation: Int
  var onFinished: (() -> Void)?
  private let anchor: ASPresentationAnchor
  private var completion: ((Result<[String: Any], AppleSignInFailure>) -> Void)?
  private var controller: ASAuthorizationController?
  private var finished = false

  init(
    generation: Int,
    anchor: ASPresentationAnchor,
    completion: @escaping (Result<[String: Any], AppleSignInFailure>) -> Void
  ) {
    self.generation = generation
    self.anchor = anchor
    self.completion = completion
  }

  /// Whether the Dart side has had its answer.
  var isAnswered: Bool { completion == nil }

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

  /// Answers `canceled` now (unless the answer already went), and closes the sheet where Apple
  /// allows it (iOS 16, macOS 13). Before that the sheet stays until the person closes it, and
  /// [onFinished] waits for its delegate.
  func cancel() {
    answer(.failure(AppleSignInFailure("canceled")))
    guard let controller = controller else {
      finish()
      return
    }
    if #available(iOS 16.0, macOS 13.0, *) {
      controller.cancel()
    }
  }

  func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
    anchor
  }

  func authorizationController(
    controller: ASAuthorizationController,
    didCompleteWithAuthorization authorization: ASAuthorization
  ) {
    if let credential = authorization.credential as? ASAuthorizationAppleIDCredential {
      answer(
        AppleSignInMapping.answer(
          identityToken: credential.identityToken,
          authorizationCode: credential.authorizationCode,
          user: credential.user,
          email: credential.email,
          fullName: credential.fullName))
    } else {
      answer(.failure(AppleSignInFailure("invalidResponse")))
    }
    finish()
  }

  func authorizationController(
    controller: ASAuthorizationController, didCompleteWithError error: Error
  ) {
    answer(.failure(AppleSignInMapping.failure(for: error)))
    finish()
  }

  private func answer(_ result: Result<[String: Any], AppleSignInFailure>) {
    let completion = self.completion
    self.completion = nil
    completion?(result)
  }

  private func finish() {
    guard !finished else { return }
    finished = true
    controller = nil
    let onFinished = self.onFinished
    self.onFinished = nil
    onFinished?()
  }
}
