// XCTest of the native side of secure_flow_flutter_facebook (iOS only): the configuration check,
// the error and outcome mappings, and the method channel's busy guard, noWindow, cancel and
// refusals, with a fake in place of Meta's LoginManager. Nothing reaches Facebook.

import Flutter
import UIKit
import XCTest

#if canImport(FacebookLogin)
  import FacebookLogin
#else
  import FBSDKLoginKit
#endif

@testable import secure_flow_flutter_facebook

/// Records each login (its nonce, tracking and permissions) and lets the test finish it.
final class FakeFacebookLogin: FacebookLoginRunning {
  var completions: [(LoginResult) -> Void] = []
  var nonces: [String] = []
  var trackings: [LoginTracking] = []
  var permissions: [Set<String>] = []
  var idToken: String?
  var logOuts = 0

  func logIn(
    from viewController: UIViewController, configuration: LoginConfiguration,
    completion: @escaping (LoginResult) -> Void
  ) {
    nonces.append(configuration.nonce)
    trackings.append(configuration.tracking)
    permissions.append(FBPermission.rawPermissions(from: configuration.requestedPermissions))
    completions.append(completion)
  }

  func currentIDToken() -> String? {
    idToken
  }

  /// Like the SDK, a logout ends its session: the current ID token is gone afterwards, so a plugin
  /// that logged out before reading the token would answer without one.
  func logOut() {
    logOuts += 1
    idToken = nil
  }
}

class FacebookRunnerTests: XCTestCase {
  private let hashedNonce = String(repeating: "ab", count: 32)
  /// How many times a plugin of this test started the SDK.
  private var sdkStarts = 0

  override func setUp() {
    super.setUp()
    sdkStarts = 0
  }

  private func plugin(
    configured: Bool = true, window: Bool = true, runner: FakeFacebookLogin
  ) -> SecureFlowFlutterFacebookPlugin {
    SecureFlowFlutterFacebookPlugin(
      isConfigured: { configured },
      presenter: { window ? UIViewController() : nil },
      runner: runner,
      startSDK: { [unowned self] in self.sdkStarts += 1 })
  }

  private func call(
    _ plugin: SecureFlowFlutterFacebookPlugin, _ method: String, _ arguments: Any?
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
    ["nonce": hashedNonce, "permissions": ["email", "public_profile"], "generation": generation]
  }

  func testIsConfiguredNeedsTheIdsTheSchemeAndAnExplicitAppEventsChoice() {
    let complete: [String: Any] = [
      "FacebookAppID": "000000000000000",
      "FacebookClientToken": "client-token",
      "FacebookAutoLogAppEventsEnabled": false,
      "FacebookAdvertiserIDCollectionEnabled": false,
      "CFBundleURLTypes": [["CFBundleURLSchemes": ["fb000000000000000"]]],
    ]
    XCTAssertTrue(FacebookSignInMapping.isConfigured(info: complete))
    for key in complete.keys {
      var info = complete
      info.removeValue(forKey: key)
      XCTAssertFalse(FacebookSignInMapping.isConfigured(info: info), key)
    }
    var empty = complete
    empty["FacebookClientToken"] = ""
    XCTAssertFalse(FacebookSignInMapping.isConfigured(info: empty))
    var otherScheme = complete
    otherScheme["CFBundleURLTypes"] = [["CFBundleURLSchemes": ["fb111"]]]
    XCTAssertFalse(FacebookSignInMapping.isConfigured(info: otherScheme))
    var suffix = complete
    suffix["FacebookUrlSchemeSuffix"] = "lite"
    XCTAssertFalse(FacebookSignInMapping.isConfigured(info: suffix))
    suffix["CFBundleURLTypes"] = [["CFBundleURLSchemes": ["fb000000000000000lite"]]]
    XCTAssertTrue(FacebookSignInMapping.isConfigured(info: suffix))
  }

  func testOnlyAHashedNonceAndPlainPermissionsAreAccepted() {
    XCTAssertTrue(FacebookSignInMapping.isHashedNonce(hashedNonce))
    XCTAssertFalse(FacebookSignInMapping.isHashedNonce(String(repeating: "AB", count: 32)))
    XCTAssertFalse(FacebookSignInMapping.isHashedNonce("raw-nonce-0123456789abcdefghijklmnopqrstuvwxyz"))
    XCTAssertEqual(FacebookSignInMapping.permissions(["email", "user_birthday"]), ["email", "user_birthday"])
    XCTAssertNil(FacebookSignInMapping.permissions(["email,public_profile"]))
    XCTAssertNil(FacebookSignInMapping.permissions([""]))
    XCTAssertNil(FacebookSignInMapping.permissions("email"))
  }

  func testTheFlutterErrorCarriesOnlyTheCodeAndAnInteger() {
    let error = NSError(
      domain: "com.facebook.sdk.login", code: 308,
      userInfo: [NSLocalizedDescriptionKey: "token eyJhbGciOi.secret.sig", "nonce": hashedNonce])
    let flutterError = SecureFlowFlutterFacebookPlugin.error(
      FacebookSignInMapping.failure(for: error))
    XCTAssertEqual(flutterError.code, "failed")
    XCTAssertEqual(flutterError.message, "Facebook Login failed.")
    XCTAssertEqual(flutterError.details as? [String: Int], ["nativeCode": 308])
    // Another domain: no code is forwarded.
    XCTAssertEqual(
      FacebookSignInMapping.failure(for: NSError(domain: NSURLErrorDomain, code: -1009)),
      FacebookSignInFailure("unknown"))
  }

  func testOutcomes() throws {
    let token = try FacebookSignInMapping.answer(for: .success(granted: [], declined: [], token: nil)) {
      "a.b.c"
    }.get()
    XCTAssertEqual(token as? [String: String], ["idToken": "a.b.c"])
    func code(_ result: Result<[String: Any], FacebookSignInFailure>) -> String? {
      if case .failure(let failure) = result { return failure.code }
      return nil
    }
    XCTAssertEqual(
      code(FacebookSignInMapping.answer(for: .success(granted: [], declined: [], token: nil)) { nil }),
      "invalidResponse")
    XCTAssertEqual(code(FacebookSignInMapping.answer(for: .cancelled) { "a.b.c" }), "canceled")
  }

  /// Every refusal is tested with all other arguments valid, so that each check is reached.
  func testRefusalsBeforeAnyLogin() {
    let runner = FakeFacebookLogin()
    XCTAssertEqual(
      (call(plugin(configured: false, runner: runner), "signIn", validSignIn(1)) as? FlutterError)?
        .code, "unavailable")
    XCTAssertEqual(
      (call(plugin(window: false, runner: runner), "signIn", validSignIn(1)) as? FlutterError)?
        .code, "noWindow")
    var cases: [String: [String: Any]] = [:]
    for key in ["generation", "nonce", "permissions"] {
      var arguments = validSignIn(1)
      arguments.removeValue(forKey: key)
      cases["missing \(key)"] = arguments
    }
    var raw = validSignIn(1)
    raw["nonce"] = "raw-nonce-0123456789abcdefghijklmnopqrstuvwxyz"
    cases["raw nonce"] = raw
    var upper = validSignIn(1)
    upper["nonce"] = String(repeating: "AB", count: 32)
    cases["uppercase nonce"] = upper
    var badPermission = validSignIn(1)
    badPermission["permissions"] = ["email public_profile"]
    cases["bad permission"] = badPermission
    var stringGeneration = validSignIn(1)
    stringGeneration["generation"] = "1"
    cases["generation not an int"] = stringGeneration
    for (name, arguments) in cases {
      XCTAssertEqual(
        (call(plugin(runner: runner), "signIn", arguments) as? FlutterError)?.code,
        "invalidRequest", name)
    }
    XCTAssertEqual(
      (call(plugin(runner: runner), "signIn", nil) as? FlutterError)?.code, "invalidRequest")
    XCTAssertTrue(runner.completions.isEmpty)
    // Neither the refusals nor the availability checks start the SDK.
    XCTAssertEqual(
      call(plugin(runner: runner), "availability", nil) as? [String: AnyHashable],
      ["platform": "ios", "configured": true])
    XCTAssertEqual(
      call(plugin(configured: false, runner: runner), "availability", nil) as? [String: AnyHashable],
      ["platform": "ios", "configured": false])
    XCTAssertEqual(sdkStarts, 0)
  }

  /// A started login that succeeds: Limited Login with the hashed nonce and the permissions, the
  /// SDK started once, the ID token of the SDK as the answer, and the SDK logged out after it.
  func testASuccessfulLoginAnswersTheIDTokenAndLogsOut() {
    let runner = FakeFacebookLogin()
    runner.idToken = "header.payload.signature"
    let plugin = plugin(runner: runner)
    var answers: [Any?] = []
    plugin.handle(FlutterMethodCall(methodName: "signIn", arguments: validSignIn(1))) {
      answers.append($0)
    }
    XCTAssertEqual(sdkStarts, 1)
    XCTAssertEqual(runner.trackings, [.limited])
    XCTAssertEqual(runner.nonces, [hashedNonce])
    XCTAssertTrue(runner.permissions[0].isSuperset(of: ["email", "public_profile"]))
    XCTAssertTrue(answers.isEmpty)
    XCTAssertEqual(runner.logOuts, 0)

    runner.completions[0](.success(granted: [], declined: [], token: nil))
    XCTAssertEqual(answers.count, 1)
    XCTAssertEqual(answers[0] as? [String: String], ["idToken": "header.payload.signature"])
    XCTAssertEqual(runner.logOuts, 1)
    XCTAssertNil(plugin.active)
  }

  /// A success without an ID token (never the access token in its place) is an invalid response.
  func testASuccessWithoutAnIDTokenIsAnInvalidResponse() {
    let runner = FakeFacebookLogin()
    let plugin = plugin(runner: runner)
    var answers: [Any?] = []
    plugin.handle(FlutterMethodCall(methodName: "signIn", arguments: validSignIn(1))) {
      answers.append($0)
    }
    runner.completions[0](.success(granted: [], declined: [], token: nil))
    XCTAssertEqual((answers.first as? FlutterError)?.code, "invalidResponse")
  }

  func testOnlyTheFacebookSchemeIsForwarded() {
    let info: [String: Any] = ["FacebookAppID": "000000000000000"]
    XCTAssertTrue(
      FacebookSignInMapping.isReturnURL(URL(string: "fb000000000000000://authorize?x=1")!, info: info))
    XCTAssertFalse(FacebookSignInMapping.isReturnURL(URL(string: "myapp://callback")!, info: info))
    XCTAssertFalse(FacebookSignInMapping.isReturnURL(URL(string: "fb111://authorize")!, info: info))
    XCTAssertFalse(FacebookSignInMapping.isReturnURL(URL(string: "fb000000000000000://x")!, info: [:]))
    var suffixed = info
    suffixed["FacebookUrlSchemeSuffix"] = "lite"
    XCTAssertTrue(
      FacebookSignInMapping.isReturnURL(URL(string: "fb000000000000000lite://x")!, info: suffixed))
    XCTAssertFalse(
      FacebookSignInMapping.isReturnURL(URL(string: "fb000000000000000://x")!, info: suffixed))
  }

  func testTheLoginGetsTheHashedNonceAndAnswersOnce() {
    let runner = FakeFacebookLogin()
    let plugin = plugin(runner: runner)
    var answers = 0
    plugin.handle(FlutterMethodCall(methodName: "signIn", arguments: validSignIn(1))) { _ in
      answers += 1
    }
    XCTAssertEqual(runner.nonces, [hashedNonce])
    runner.completions[0](.cancelled)
    runner.completions[0](.cancelled)
    XCTAssertEqual(answers, 1)
    XCTAssertNil(plugin.active)
  }

  func testBusyWhileASignInIsPending() {
    let runner = FakeFacebookLogin()
    let plugin = plugin(runner: runner)
    plugin.handle(FlutterMethodCall(methodName: "signIn", arguments: validSignIn(1))) { _ in }
    XCTAssertNotNil(plugin.active)
    XCTAssertEqual((call(plugin, "signIn", validSignIn(2)) as? FlutterError)?.code, "busy")
    XCTAssertEqual(runner.completions.count, 1)
  }

  /// A started login: a cancel answers `appCanceled` at once but keeps the plugin busy, because the
  /// SDK cannot close its screen; the SDK's callback (through the plugin's real completion) frees
  /// it, without a second answer.
  func testACancelledLoginStaysBusyUntilTheSDKCallsBack() {
    let runner = FakeFacebookLogin()
    let plugin = plugin(runner: runner)
    var first: [Any?] = []
    plugin.handle(FlutterMethodCall(methodName: "signIn", arguments: validSignIn(7))) {
      first.append($0)
    }
    XCTAssertEqual(runner.completions.count, 1)

    // Another generation: nothing happens.
    XCTAssertNil(call(plugin, "cancel", ["generation": 6]))
    XCTAssertTrue(first.isEmpty)

    // Its generation: answered `appCanceled` once; still busy while the SDK may show its screen.
    XCTAssertNil(call(plugin, "cancel", ["generation": 7]))
    XCTAssertEqual(first.count, 1)
    XCTAssertEqual((first[0] as? FlutterError)?.code, "appCanceled")
    XCTAssertNotNil(plugin.active)
    XCTAssertEqual((call(plugin, "signIn", validSignIn(8)) as? FlutterError)?.code, "busy")
    XCTAssertEqual(runner.completions.count, 1)

    // The SDK calls back with a success: no second answer, and the plugin is free. Nobody gets
    // that token, and the SDK must not keep it either: it is logged out all the same.
    XCTAssertEqual(runner.logOuts, 0)
    runner.completions[0](.success(granted: [], declined: [], token: nil))
    XCTAssertEqual(runner.logOuts, 1)
    XCTAssertEqual(first.count, 1)
    XCTAssertNil(plugin.active)

    var second: [Any?] = []
    plugin.handle(FlutterMethodCall(methodName: "signIn", arguments: validSignIn(9))) {
      second.append($0)
    }
    XCTAssertEqual(runner.completions.count, 2)
    runner.completions[1](.cancelled)
    XCTAssertEqual((second.first as? FlutterError)?.code, "canceled")
    XCTAssertNil(plugin.active)
  }

  /// A late callback of an older login never frees or answers a newer one.
  func testALateCallbackDoesNotTouchANewerLogin() {
    let runner = FakeFacebookLogin()
    let plugin = plugin(runner: runner)
    plugin.handle(FlutterMethodCall(methodName: "signIn", arguments: validSignIn(1))) { _ in }
    let older = plugin.active!
    runner.completions[0](.cancelled)
    var second: [Any?] = []
    plugin.handle(FlutterMethodCall(methodName: "signIn", arguments: validSignIn(2))) {
      second.append($0)
    }
    plugin.loginEnded(older)
    XCTAssertNotNil(plugin.active)
    XCTAssertTrue(second.isEmpty)
  }

  func testAnUnknownMethod() {
    let answer = call(plugin(runner: FakeFacebookLogin()), "nope", nil)
    XCTAssertTrue((answer as AnyObject) === (FlutterMethodNotImplemented as AnyObject))
  }
}
