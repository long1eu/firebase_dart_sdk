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
    // No window: a request that passed every check would end in noWindow, not invalidRequest.
    let plugin = SecureFlowFlutterPlugin(anchorProvider: { nil })
    let requests: [Any?] = [
      nil,
      ["scopes": ["email"], "generation": 1],
      ["nonce": "raw-nonce-not-hashed", "scopes": ["email"], "generation": 1],
      ["nonce": String(repeating: "AB", count: 32), "scopes": ["email"], "generation": 1],
      ["nonce": hashedNonce, "scopes": ["profile"], "generation": 1],
      ["nonce": hashedNonce, "generation": 1],
      ["nonce": hashedNonce, "scopes": ["email"]],  // only the generation is missing
      ["nonce": hashedNonce, "scopes": ["email"], "generation": "1"],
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

    // Its generation: answered `appCanceled` once; never started, so it is finished too.
    XCTAssertNil(call(plugin, "cancel", ["generation": 7]))
    XCTAssertEqual(answers.count, 1)
    if case .failure(let failure) = answers[0] {
      XCTAssertEqual(failure.code, "appCanceled")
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

  /// A plugin whose requests get a controller that is never presented, closed by [close] (nil:
  /// the iOS 15 / macOS 12 path).
  private func pluginWithoutSheets(
    close: ((ASAuthorizationController) -> Void)?
  ) -> (SecureFlowFlutterPlugin, () -> [AppleSignInRequest]) {
    var started: [AppleSignInRequest] = []
    let window = anchor()
    let plugin = SecureFlowFlutterPlugin(
      anchorProvider: { window },
      startRequest: { request, _, _ in
        request.closeController = close
        request.attach(
          ASAuthorizationController(
            authorizationRequests: [ASAuthorizationAppleIDProvider().createRequest()]))
        started.append(request)
      })
    return (plugin, { started })
  }

  private func failDelegate(_ request: AppleSignInRequest, code: Int) {
    request.authorizationController(
      controller: ASAuthorizationController(
        authorizationRequests: [ASAuthorizationAppleIDProvider().createRequest()]),
      didCompleteWithError: NSError(domain: ASAuthorizationError.errorDomain, code: code))
  }

  func testOnIOS15ACancelKeepsThePluginBusyUntilTheDelegateFires() {
    let (plugin, started) = pluginWithoutSheets(close: nil)
    var signInAnswers: [Any?] = []
    plugin.handle(FlutterMethodCall(methodName: "signIn", arguments: validSignIn(1))) {
      signInAnswers.append($0)
    }
    XCTAssertEqual(started().count, 1)
    XCTAssertTrue(signInAnswers.isEmpty)

    // The cancel is answered at once, the sign-in gets appCanceled, but the sheet may still be up.
    XCTAssertNil(call(plugin, "cancel", ["generation": 1]))
    XCTAssertEqual(signInAnswers.count, 1)
    XCTAssertEqual((signInAnswers[0] as? FlutterError)?.code, "appCanceled")
    XCTAssertNotNil(plugin.active)
    XCTAssertFalse(started()[0].isFinished)

    // So a new sign-in is busy, and no second controller starts.
    XCTAssertEqual((call(plugin, "signIn", validSignIn(2)) as? FlutterError)?.code, "busy")
    XCTAssertEqual(started().count, 1)

    // The person closes the old sheet: its delegate releases the plugin through onFinished, and
    // the sign-in that was answered already is not answered again.
    failDelegate(started()[0], code: 1001)
    XCTAssertNil(plugin.active)
    XCTAssertEqual(signInAnswers.count, 1)

    plugin.handle(FlutterMethodCall(methodName: "signIn", arguments: validSignIn(3))) { _ in }
    XCTAssertEqual(started().count, 2)
    XCTAssertEqual(plugin.active?.generation, 3)
  }

  func testOnIOS16TheCancelIsAnsweredWhenTheSheetIsGone() {
    var closed = 0
    let (plugin, started) = pluginWithoutSheets(close: { _ in closed += 1 })
    var signInAnswers: [Any?] = []
    plugin.handle(FlutterMethodCall(methodName: "signIn", arguments: validSignIn(1))) {
      signInAnswers.append($0)
    }
    var cancelAnswered = false
    plugin.handle(FlutterMethodCall(methodName: "cancel", arguments: ["generation": 1])) { _ in
      cancelAnswered = true
    }
    XCTAssertEqual(closed, 1)
    XCTAssertEqual((signInAnswers.first as? FlutterError)?.code, "appCanceled")
    XCTAssertFalse(cancelAnswered)
    XCTAssertNotNil(plugin.active)

    failDelegate(started()[0], code: 1001)  // the controller reports its close
    XCTAssertTrue(cancelAnswered)
    XCTAssertNil(plugin.active)
    XCTAssertEqual(signInAnswers.count, 1)
  }

  func testACancelOfAnotherGenerationLeavesTheActiveSignInAlone() {
    var closed = 0
    let (plugin, started) = pluginWithoutSheets(close: { _ in closed += 1 })
    var signInAnswers: [Any?] = []
    plugin.handle(FlutterMethodCall(methodName: "signIn", arguments: validSignIn(5))) {
      signInAnswers.append($0)
    }
    XCTAssertNil(call(plugin, "cancel", ["generation": 4]))
    XCTAssertEqual(closed, 0)
    XCTAssertTrue(signInAnswers.isEmpty)
    XCTAssertFalse(started()[0].isAnswered)
  }

  func testTheDelegateAnswerReachesTheChannelOnce() {
    let (plugin, started) = pluginWithoutSheets(close: nil)
    var signInAnswers: [Any?] = []
    plugin.handle(FlutterMethodCall(methodName: "signIn", arguments: validSignIn(1))) {
      signInAnswers.append($0)
    }
    failDelegate(started()[0], code: 1004)
    XCTAssertNil(call(plugin, "cancel", ["generation": 1]))  // after the answer: nothing
    XCTAssertEqual(signInAnswers.count, 1)
    XCTAssertEqual((signInAnswers[0] as? FlutterError)?.code, "failed")
    XCTAssertNil(plugin.active)
  }

  func testARequestClosesItsSheetWithCancelWhereAppleHasIt() {
    if #available(iOS 16.0, macOS 13.0, *) {
      XCTAssertNotNil(AppleSignInRequest.systemClose)
    } else {
      XCTAssertNil(AppleSignInRequest.systemClose)
    }
    let request = AppleSignInRequest(generation: 1, anchor: anchor()) { _ in }
    XCTAssertEqual(request.closeController == nil, AppleSignInRequest.systemClose == nil)
  }

  func testTheAnchorPrefersAUsableFlutterWindow() {
    // Without the Flutter view's window, or with an unusable one, the fallback is used.
    let fallback = AppleSignInMapping.anchor()
    XCTAssertTrue(AppleSignInMapping.anchor(preferring: nil) === fallback)
    #if os(iOS)
      let detached = UIWindow()  // no scene
      XCTAssertFalse(AppleSignInMapping.anchor(preferring: detached) === detached)
      let active = UIApplication.shared.connectedScenes
        .compactMap { $0 as? UIWindowScene }
        .first { $0.activationState == .foregroundActive }
      if let scene = active {
        let window = UIWindow(windowScene: scene)
        XCTAssertTrue(AppleSignInMapping.anchor(preferring: window) === window)
      }
    #else
      let hidden = NSWindow()
      XCTAssertFalse(hidden.isVisible)
      XCTAssertFalse(AppleSignInMapping.anchor(preferring: hidden) === hidden)
      let shown = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.titled],
        backing: .buffered, defer: false)
      shown.orderFront(nil)
      defer { shown.orderOut(nil) }
      XCTAssertTrue(shown.isVisible)
      XCTAssertTrue(AppleSignInMapping.anchor(preferring: shown) === shown)
    #endif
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
