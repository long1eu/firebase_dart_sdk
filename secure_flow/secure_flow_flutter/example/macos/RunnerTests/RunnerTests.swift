// XCTest of the native side of secure_flow_flutter: the scope and error mappings, the nonce check,
// the answer for a credential, and the method channel's refusals that happen before any sheet is
// shown. The same file is in ios/RunnerTests and macos/RunnerTests.

import AuthenticationServices
import XCTest

#if os(iOS)
  import Flutter
  import UIKit
#else
  import AppKit
  import FlutterMacOS
#endif

@testable import secure_flow_flutter

class RunnerTests: XCTestCase {
  private let hashedNonce = String(repeating: "ab", count: 32)

  func testScopes() {
    XCTAssertEqual(AppleSignInMapping.scopes(["email", "fullName"]), [.email, .fullName])
    XCTAssertEqual(AppleSignInMapping.scopes(["fullName", "fullName"]), [.fullName])
    XCTAssertEqual(AppleSignInMapping.scopes([]), [])
    XCTAssertNil(AppleSignInMapping.scopes(["email", "name"]))
    XCTAssertNil(AppleSignInMapping.scopes(["openid"]))
  }

  func testOnlyAHashedNonceIsAccepted() {
    XCTAssertTrue(AppleSignInMapping.isHashedNonce(hashedNonce))
    XCTAssertTrue(AppleSignInMapping.isHashedNonce(String(repeating: "0123456789abcdef", count: 4)))
    XCTAssertFalse(AppleSignInMapping.isHashedNonce(String(repeating: "AB", count: 32)))
    XCTAssertFalse(AppleSignInMapping.isHashedNonce(String(repeating: "ab", count: 31)))
    XCTAssertFalse(AppleSignInMapping.isHashedNonce("raw-nonce-0123456789abcdefghijklmnopqrstuvwxyz"))
    XCTAssertFalse(AppleSignInMapping.isHashedNonce(""))
  }

  func testErrors() {
    func failure(_ code: Int) -> AppleSignInFailure {
      AppleSignInMapping.failure(
        for: NSError(domain: ASAuthorizationError.errorDomain, code: code))
    }
    XCTAssertEqual(failure(ASAuthorizationError.canceled.rawValue), AppleSignInFailure("canceled", nativeCode: 1001))
    XCTAssertEqual(failure(ASAuthorizationError.invalidResponse.rawValue).code, "invalidResponse")
    XCTAssertEqual(failure(ASAuthorizationError.notHandled.rawValue).code, "notHandled")
    XCTAssertEqual(failure(ASAuthorizationError.failed.rawValue).code, "failed")
    XCTAssertEqual(failure(1005).code, "notInteractive")
    XCTAssertEqual(failure(ASAuthorizationError.unknown.rawValue), AppleSignInFailure("unknown", nativeCode: 1000))
    XCTAssertEqual(failure(1010), AppleSignInFailure("unknown", nativeCode: 1010))
    // Another domain: no code is forwarded.
    XCTAssertEqual(
      AppleSignInMapping.failure(for: NSError(domain: NSURLErrorDomain, code: 1001)),
      AppleSignInFailure("unknown"))
  }

  func testTheFlutterErrorCarriesNoSystemText() {
    let error = NSError(
      domain: ASAuthorizationError.errorDomain, code: 1004,
      userInfo: [NSLocalizedDescriptionKey: "token eyJhbGciOi.secret.sig"])
    let flutterError = SecureFlowFlutterPlugin.error(AppleSignInMapping.failure(for: error))
    XCTAssertEqual(flutterError.code, "failed")
    XCTAssertEqual(flutterError.message, "Sign in with Apple failed.")
    XCTAssertEqual(flutterError.details as? [String: Int], ["nativeCode": 1004])
  }

  func testAnswer() throws {
    var name = PersonNameComponents()
    name.givenName = "Given"
    name.familyName = "Family"
    let answer = try AppleSignInMapping.answer(
      identityToken: Data("a.b.c".utf8), authorizationCode: Data("code".utf8), user: "user-1",
      email: "person@example.com", fullName: name
    ).get()
    XCTAssertEqual(answer["identityToken"] as? String, "a.b.c")
    XCTAssertEqual(answer["authorizationCode"] as? String, "code")
    XCTAssertEqual(answer["user"] as? String, "user-1")
    XCTAssertEqual(answer["email"] as? String, "person@example.com")
    XCTAssertEqual(
      answer["fullName"] as? [String: String], ["givenName": "Given", "familyName": "Family"])
  }

  func testALaterSignInHasNoNameAndNoEmail() throws {
    let answer = try AppleSignInMapping.answer(
      identityToken: Data("a.b.c".utf8), authorizationCode: nil, user: "user-1", email: nil,
      fullName: PersonNameComponents()
    ).get()
    XCTAssertNil(answer["fullName"])
    XCTAssertNil(answer["email"])
    XCTAssertNil(answer["authorizationCode"])
  }

  func testNoIdentityTokenIsAnInvalidResponse() {
    for token in [nil, Data()] {
      let result = AppleSignInMapping.answer(
        identityToken: token, authorizationCode: nil, user: "u", email: nil, fullName: nil)
      guard case .failure(let failure) = result else {
        return XCTFail("expected a failure")
      }
      XCTAssertEqual(failure.code, "invalidResponse")
    }
  }

  func testAvailability() {
    let answer = AppleSignInMapping.availability()
    #if os(iOS)
      XCTAssertEqual(answer["platform"] as? String, "ios")
    #else
      XCTAssertEqual(answer["platform"] as? String, "macos")
    #endif
    XCTAssertEqual(answer["available"] as? Bool, true)  // guaranteed by the deployment targets
    XCTAssertNotNil(answer["major"] as? Int)
  }

  func testTheChannelRefusesABadRequestBeforeAnySheet() {
    let plugin = SecureFlowFlutterPlugin()
    let requests: [Any?] = [
      nil,
      ["scopes": ["email"]],
      ["nonce": "raw-nonce-not-hashed", "scopes": ["email"]],
      ["nonce": hashedNonce, "scopes": ["profile"]],
      ["nonce": hashedNonce],
    ]
    for arguments in requests {
      let done = expectation(description: "result")
      plugin.handle(FlutterMethodCall(methodName: "signIn", arguments: arguments)) { result in
        XCTAssertEqual((result as? FlutterError)?.code, "invalidRequest")
        done.fulfill()
      }
      wait(for: [done], timeout: 1)
    }
  }

  private func call(
    _ plugin: SecureFlowFlutterPlugin, _ method: String, _ arguments: Any?
  ) -> Any? {
    var answer: Any?
    let done = expectation(description: method)
    plugin.handle(FlutterMethodCall(methodName: method, arguments: arguments)) { result in
      answer = result
      done.fulfill()
    }
    wait(for: [done], timeout: 1)
    return answer
  }

  private func validSignIn(_ generation: Int) -> [String: Any] {
    ["nonce": hashedNonce, "scopes": ["email"], "generation": generation]
  }

  private func anchor() -> ASPresentationAnchor {
    #if os(iOS)
      return UIWindow()
    #else
      return NSWindow()
    #endif
  }

  func testNoWindowIsReportedInsteadOfAGuess() {
    let plugin = SecureFlowFlutterPlugin(anchorProvider: { nil })
    let answer = call(plugin, "signIn", validSignIn(1))
    XCTAssertEqual((answer as? FlutterError)?.code, "noWindow")
    XCTAssertNil(plugin.active)
  }

  func testBusyWhileAControllerMayBeOnScreen() {
    let plugin = SecureFlowFlutterPlugin(anchorProvider: { nil })
    plugin.active = AppleSignInRequest(generation: 1, anchor: anchor()) { _ in }
    let answer = call(plugin, "signIn", validSignIn(2))
    XCTAssertEqual((answer as? FlutterError)?.code, "busy")
  }

  func testCancelAnswersOnceAndOnlyForItsGeneration() {
    let plugin = SecureFlowFlutterPlugin(anchorProvider: { nil })
    var answers: [Result<[String: Any], AppleSignInFailure>] = []
    let request = AppleSignInRequest(generation: 7, anchor: anchor()) { answers.append($0) }
    request.onFinished = { [unowned plugin] in plugin.active = nil }
    plugin.active = request

    // Another generation: nothing happens.
    XCTAssertNil(call(plugin, "cancel", ["generation": 6]))
    XCTAssertTrue(answers.isEmpty)
    XCTAssertNotNil(plugin.active)

    // Its generation: answered `canceled` once; never started, so it is finished too.
    XCTAssertNil(call(plugin, "cancel", ["generation": 7]))
    XCTAssertEqual(answers.count, 1)
    if case .failure(let failure) = answers[0] {
      XCTAssertEqual(failure.code, "canceled")
    } else {
      XCTFail("expected canceled")
    }
    XCTAssertNil(plugin.active)
    request.cancel()
    XCTAssertEqual(answers.count, 1)
  }

  func testALateDelegateCallbackAfterACancelIsDropped() {
    var answers = 0
    var finished = 0
    let request = AppleSignInRequest(generation: 1, anchor: anchor()) { _ in answers += 1 }
    request.onFinished = { finished += 1 }
    let controller = ASAuthorizationController(
      authorizationRequests: [ASAuthorizationAppleIDProvider().createRequest()])
    request.cancel()
    XCTAssertEqual(answers, 1)
    XCTAssertTrue(request.isAnswered)
    // The old sheet's delegate fires later (iOS 15 / macOS 12): no second answer.
    request.authorizationController(
      controller: controller,
      didCompleteWithError: NSError(domain: ASAuthorizationError.errorDomain, code: 1001))
    XCTAssertEqual(answers, 1)
    XCTAssertEqual(finished, 1)
  }

  func testTheDelegateAnswerComesFirstAndACancelAfterItChangesNothing() {
    var answers: [Result<[String: Any], AppleSignInFailure>] = []
    let request = AppleSignInRequest(generation: 1, anchor: anchor()) { answers.append($0) }
    let controller = ASAuthorizationController(
      authorizationRequests: [ASAuthorizationAppleIDProvider().createRequest()])
    request.authorizationController(
      controller: controller,
      didCompleteWithError: NSError(domain: ASAuthorizationError.errorDomain, code: 1004))
    request.cancel()
    XCTAssertEqual(answers.count, 1)
    if case .failure(let failure) = answers[0] {
      XCTAssertEqual(failure.code, "failed")
    } else {
      XCTFail("expected failed")
    }
  }

  func testAnUnknownMethod() {
    let done = expectation(description: "result")
    SecureFlowFlutterPlugin().handle(FlutterMethodCall(methodName: "nope", arguments: nil)) {
      result in
      XCTAssertTrue((result as AnyObject) === (FlutterMethodNotImplemented as AnyObject))
      done.fulfill()
    }
    wait(for: [done], timeout: 1)
  }
}
