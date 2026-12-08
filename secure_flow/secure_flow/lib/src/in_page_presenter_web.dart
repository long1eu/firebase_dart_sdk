import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:secure_flow/src/dom_web.dart' as web;
import 'package:secure_flow/src/errors.dart';
import 'package:secure_flow/src/flows/recaptcha_flow.dart';
import 'package:secure_flow/src/presenter.dart';
import 'package:secure_flow/src/recaptcha_scripts.dart';

/// `window.grecaptcha`, once Google's script (or a page of the app) defined it.
@JS('grecaptcha')
external _Grecaptcha? get _grecaptcha;

/// The parts of `grecaptcha` this presenter calls: the v2 widget API and `enterprise`.
extension type _Grecaptcha._(JSObject _) implements JSObject {
  /// `grecaptcha.render` as a value, to see whether the v2 API is there.
  @JS('render')
  external JSAny? get renderFunction;

  /// `grecaptcha.execute` as a value.
  @JS('execute')
  external JSAny? get executeFunction;

  /// Renders a v2 widget into [container]; returns its id.
  @JS('render')
  external JSNumber renderWidget(web.Element container, JSObject parameters);

  /// Starts the invisible widget [id].
  external void execute(JSNumber id);

  /// The token of widget [id], empty when there is none.
  external JSString getResponse(JSNumber id);

  /// Clears widget [id] (its token too).
  external void reset(JSNumber id);

  /// The reCAPTCHA Enterprise API, or null.
  external _Enterprise? get enterprise;
}

/// `grecaptcha.enterprise`.
extension type _Enterprise._(JSObject _) implements JSObject {
  /// `grecaptcha.enterprise.ready` as a value.
  @JS('ready')
  external JSAny? get readyFunction;

  /// `grecaptcha.enterprise.execute` as a value.
  @JS('execute')
  external JSAny? get executeFunction;

  /// Calls [callback] once the API is ready.
  external void ready(JSFunction callback);

  /// A token for [siteKey] and `{action}`. The page defines the function, so what the promise
  /// resolves with is checked before it is used as a string.
  @JS('execute')
  external JSPromise<JSAny?> executeAction(JSString siteKey, JSObject options);
}

/// The loads of Google's scripts, shared by every presenter of the page: one v2 script per page,
/// one Enterprise script per site key (`render=<site key>`, like the JS SDK's Enterprise verifier).
/// A failed load is forgotten, so that the next check loads again. The v2 load is kept only while
/// it runs.
Future<void>? _v2Load;
final Map<String, Future<void>> _enterpriseLoads = <String, Future<void>>{};

/// The Enterprise site keys whose script has loaded in this page through a presenter.
final Set<String> _enterpriseKeys = <String>{};

/// The script element of the last load of each Enterprise site key, and of the v2 script. It is
/// removed when the key is forgotten, before the next check adds a new one: a key whose checks
/// keep failing has at most one element of a presenter in the page, however often it is retried.
final Map<String, web.HTMLScriptElement> _enterpriseScripts =
    <String, web.HTMLScriptElement>{};
web.HTMLScriptElement? _v2Script;
int _callbacks = 0;

/// Forgets the Enterprise script of [siteKey] and takes its element out of the page, so that the
/// next check loads it again.
void _forgetEnterprise(String siteKey) {
  _enterpriseKeys.remove(siteKey);
  unawaited(_enterpriseLoads.remove(siteKey));
  _enterpriseScripts.remove(siteKey)?.remove();
}

/// Whether [value] is a JavaScript function. A page global can be something else under the same
/// name: an element with the id `grecaptcha` and a child named `render` is an object whose
/// `render` is not null.
bool _isFunction(JSAny? value) =>
    value != null && value.typeofEquals('function');

/// The v2 API of the page, when `grecaptcha.render` and `grecaptcha.execute` are functions.
_Grecaptcha? get _v2Api {
  final _Grecaptcha? grecaptcha = _grecaptcha;
  return grecaptcha != null &&
          _isFunction(grecaptcha.renderFunction) &&
          _isFunction(grecaptcha.executeFunction)
      ? grecaptcha
      : null;
}

/// The Enterprise API of the page, when `grecaptcha.enterprise.ready` and
/// `grecaptcha.enterprise.execute` are functions.
_Enterprise? get _enterpriseApi {
  final _Enterprise? enterprise = _grecaptcha?.enterprise;
  return enterprise != null &&
          _isFunction(enterprise.readyFunction) &&
          _isFunction(enterprise.executeFunction)
      ? enterprise
      : null;
}

/// Renders a reCAPTCHA into the page the app runs in (a web build of the app) and returns its
/// token, without the loopback server: the presenter of kind [SecurePresenterKind.inPage] that
/// `SecureEnvironment.current()` offers on the web, which `RecaptchaFlow` takes first.
///
/// * reCAPTCHA v2: the widget goes into a new element inside the element whose id is
///   [containerId], in the size and theme of the request (the system's light or dark scheme
///   without a theme). Without a [containerId] the widget is invisible, in a new element at the
///   end of the document (as the `RecaptchaVerifier` of FlutterFire's web plugin does). A visible
///   widget waits for the person to check the box; an invisible one starts at once. The widget is
///   reset after each token, so that the next check needs a new one.
/// * reCAPTCHA Enterprise: `grecaptcha.enterprise.execute(siteKey, {action})`, as the JS SDK's
///   Enterprise verifier does; no widget is rendered (Google shows its badge) and [containerId] is
///   not used.
///
/// Google's v2 script (`api.js`) is loaded once per page, unless the page already has the
/// functions `grecaptcha.render` and `grecaptcha.execute` (a value of another type under those
/// names does not count, and a script that loads without the functions it is for is
/// [RecaptchaFailureReason.scriptLoad]). The Enterprise script (`enterprise.js?render=<site key>`) is loaded once
/// for each site key, also when the page has `grecaptcha.enterprise` already (App Check's
/// reCAPTCHA Enterprise provider loads it for its own key); after a failed Enterprise execute the
/// next check loads it again, as the JS SDK's `verify(forceRefresh)` does. A script must load
/// within [scriptTimeout] ([RecaptchaFailureReason.loadTimeout]); one that fails to load (a
/// content security policy of the page that does not allow `https://www.google.com/recaptcha/` and
/// `https://www.gstatic.com/recaptcha/`, no network) is [RecaptchaFailureReason.scriptLoad]. Its
/// `<script>` element is removed after either failure. A page that enforces Trusted Types
/// (`require-trusted-types-for 'script'`) is not supported: the address of the script cannot be
/// set there, which is [RecaptchaFailureReason.scriptLoad] too, with nothing added to the page.
///
/// Enterprise checks are independent: each call is its own `execute`, and checks that overlap each
/// get their own token.
///
/// Without a [containerId], the element of the v2 widget is removed again after each check, so
/// that repeated checks leave nothing in the page. One v2 check runs at a time: a new check fails the one
/// still waiting with [RecaptchaFailureReason.superseded] (it may have been given up after a
/// timeout, and must not block the next one).
class InPageRecaptchaPresenter implements RecaptchaPresenter {
  /// A presenter that renders into the element [containerId] (null: a new invisible one) and
  /// tells [onVerified] when the person passed the check, [onExpired] when a v2 token expired
  /// unused, and [onError] when the widget reports an error (the pending check fails with that
  /// [RecaptchaFailure] too).
  InPageRecaptchaPresenter({
    this.containerId,
    this.onVerified,
    this.onExpired,
    this.onError,
    this.scriptTimeout = const Duration(seconds: 30),
    this.scriptAddress,
  });

  /// The id of the element the widget goes into, or null for a new invisible one.
  final String? containerId;

  /// Called when the person passed the check.
  final void Function()? onVerified;

  /// Called when a token of the v2 widget expired before it was used.
  final void Function()? onExpired;

  /// Called when the widget reports an error.
  final void Function(RecaptchaFailure failure)? onError;

  /// How long Google's script may take to load.
  final Duration scriptTimeout;

  /// Maps the address of Google's script (with its `onload` callback) to the address loaded
  /// instead, or null to load Google's: for a mirror, or for tests that must not reach Google.
  final Uri Function(Uri googleScript)? scriptAddress;

  /// Whether the program is a web page that this presenter can render into: true in a page with
  /// a `document`, false in a web worker (and in a program that is not a web build).
  static bool get isSupported {
    final JSAny? document = globalContext['document'];
    return document != null && document.typeofEquals('object');
  }

  Future<JSNumber>? _rendering;
  web.Element? _element;
  RecaptchaSize _size = RecaptchaSize.invisible;
  Completer<String>? _pending;

  @override
  SecurePresenterKind get kind => SecurePresenterKind.inPage;

  @override
  Future<String> recaptcha(RecaptchaRequest request) => switch (request.kind) {
    RecaptchaKind.v2 => _v2Token(request),
    RecaptchaKind.enterprise => _enterpriseToken(request),
  };

  /// Renders the v2 widget of [request] once (later calls return the same widget until [clear])
  /// and returns its id. Throws an [ArgumentError] for an Enterprise request, which has no widget,
  /// and a [StateError] when the page has no element [containerId].
  Future<int> render(RecaptchaRequest request) async {
    if (request.kind != RecaptchaKind.v2) {
      throw ArgumentError.value(
        request,
        'request',
        'is a reCAPTCHA Enterprise check, which has no widget to render',
      );
    }
    return (await (_rendering ??= _render(request))).toDartInt;
  }

  /// Removes the widget and the element it was rendered into; a check that is still waiting fails
  /// with a [StateError]. The next check renders a new widget.
  void clear() {
    final Completer<String>? pending = _pending;
    _pending = null;
    _rendering = null;
    _element?.remove();
    _element = null;
    pending?.completeError(
      StateError('The reCAPTCHA presenter was cleared before the check ended.'),
    );
  }

  Future<String> _v2Token(RecaptchaRequest request) async {
    final Completer<String> pending = Completer<String>();
    // Its error (superseded, cleared) may come while this check still waits for the render.
    pending.future.ignore();
    _supersede(pending);
    final Future<JSNumber> rendering = _rendering ??= _render(request);
    JSNumber? widget;
    try {
      final JSNumber id = widget = await rendering;
      final String solved = _grecaptcha!.getResponse(id).toDart;
      if (solved.isNotEmpty) {
        return solved;
      }
      if (_size == RecaptchaSize.invisible) {
        _grecaptcha!.execute(id);
      }
      return await pending.future;
    } finally {
      if (identical(_pending, pending)) {
        _pending = null;
      }
      _afterCheck(rendering, widget);
    }
  }

  /// Makes [pending] the check that waits for the widget; the one waiting before fails with
  /// [RecaptchaFailureReason.superseded].
  void _supersede(Completer<String> pending) {
    final Completer<String>? earlier = _pending;
    _pending = pending;
    earlier?.completeError(
      const RecaptchaFailure(
        RecaptchaFailureReason.superseded,
        'A newer reCAPTCHA check of this presenter replaced this one.',
      ),
    );
  }

  /// After a check on [widget] (null when it did not render) of [rendering]: its element is
  /// removed when the presenter made it (no [containerId]), else the widget is reset, unless a
  /// newer check uses it now or it was cleared.
  void _afterCheck(Future<JSNumber> rendering, JSNumber? widget) {
    if (_pending != null || !identical(_rendering, rendering)) {
      return;
    }
    if (containerId == null) {
      _rendering = null;
      _element?.remove();
      _element = null;
      return;
    }
    if (widget != null) {
      _grecaptcha?.reset(widget);
    }
  }

  Future<JSNumber> _render(RecaptchaRequest request) async {
    try {
      await _loadV2(request.languageCode);
      final _Grecaptcha? grecaptcha = _v2Api;
      if (grecaptcha == null) {
        throw const RecaptchaFailure(
          RecaptchaFailureReason.scriptLoad,
          'The reCAPTCHA script loaded without the functions grecaptcha.render and '
          'grecaptcha.execute.',
        );
      }
      final web.Element element = web.HTMLDivElement();
      _container().appendChild(element);
      _element = element;
      _size = containerId == null ? RecaptchaSize.invisible : request.size;
      return grecaptcha.renderWidget(element, _parameters(request));
    } on Object {
      _rendering = null;
      rethrow;
    }
  }

  /// The element [containerId], or the document element without one.
  web.Element _container() {
    final String? id = containerId;
    if (id == null) {
      return web.document.documentElement!;
    }
    final web.Element? element = web.document.getElementById(id);
    if (element == null) {
      throw StateError('The page has no element with the id "$id".');
    }
    return element;
  }

  JSObject _parameters(RecaptchaRequest request) {
    final bool dark = web.mediaMatches('(prefers-color-scheme: dark)');
    return JSObject()
      ..['sitekey'] = request.siteKey.toJS
      ..['size'] = _size.value.toJS
      ..['theme'] = (request.theme?.value ?? (dark ? 'dark' : 'light')).toJS
      ..['callback'] = _onToken.toJS
      ..['expired-callback'] = _onExpired.toJS
      ..['error-callback'] = _onError.toJS;
  }

  void _onToken([JSAny? answer]) {
    final String? token = _stringOrNull(answer);
    final Completer<String>? pending = _pending;
    _pending = null;
    if (token == null) {
      onError?.call(_notAString);
      pending?.completeError(_notAString);
      return;
    }
    onVerified?.call();
    pending?.complete(token);
  }

  void _onExpired() => onExpired?.call();

  void _onError() {
    const RecaptchaFailure failure = RecaptchaFailure(
      RecaptchaFailureReason.widget,
      'The reCAPTCHA widget reported an error (usually the network).',
    );
    onError?.call(failure);
    final Completer<String>? pending = _pending;
    _pending = null;
    pending?.completeError(failure);
  }

  Future<String> _enterpriseToken(RecaptchaRequest request) async {
    await _loadEnterprise(request.siteKey, request.languageCode);
    final _Enterprise? enterprise = _enterpriseApi;
    if (enterprise == null) {
      // The next check loads the script of this key again.
      _forgetEnterprise(request.siteKey);
      throw const RecaptchaFailure(
        RecaptchaFailureReason.scriptLoad,
        'The reCAPTCHA Enterprise script loaded without the functions '
        'grecaptcha.enterprise.ready and grecaptcha.enterprise.execute.',
      );
    }
    final Completer<void> ready = Completer<void>();
    enterprise.ready((() => ready.complete()).toJS);
    await ready.future;
    final JSAny? answer;
    try {
      answer = await enterprise
          .executeAction(
            request.siteKey.toJS,
            JSObject()..['action'] = request.action!.toJS,
          )
          .toDart;
    } on Object {
      // The next check loads the script of this key again (the JS SDK's forceRefresh).
      _forgetEnterprise(request.siteKey);
      const RecaptchaFailure failure = RecaptchaFailure(
        RecaptchaFailureReason.widget,
        'reCAPTCHA Enterprise could not make a token.',
      );
      onError?.call(failure);
      throw failure;
    }
    final String? token = _stringOrNull(answer);
    if (token == null) {
      onError?.call(_notAString);
      throw _notAString;
    }
    onVerified?.call();
    return token;
  }

  static const RecaptchaFailure _notAString = RecaptchaFailure(
    RecaptchaFailureReason.noToken,
    'reCAPTCHA answered with something that is not a string.',
  );

  /// [value] as a Dart string when it is a JavaScript string, else null. A compiler to JavaScript
  /// does not check the type of what a page function hands over; one to WebAssembly throws on it.
  static String? _stringOrNull(JSAny? value) =>
      value != null && value.typeofEquals('string')
      ? (value as JSString).toDart
      : null;

  Future<void> _loadV2(String? languageCode) {
    if (_v2Api != null) {
      return Future<void>.value();
    }
    // Kept only while it runs: afterwards the functions of the page say whether it is loaded, so
    // that a page that lost them (or a script that never defined them) gets the script again.
    final Future<void>? running = _v2Load;
    if (running != null) {
      return running;
    }
    return _v2Load = _load(
      (String onload) =>
          recaptchaV2ScriptUrl(onload: onload, languageCode: languageCode),
      added: (web.HTMLScriptElement script) {
        // The element of an earlier load whose functions are gone.
        _v2Script?.remove();
        _v2Script = script;
      },
    ).whenComplete(() => _v2Load = null);
  }

  Future<void> _loadEnterprise(String siteKey, String? languageCode) {
    if (_enterpriseKeys.contains(siteKey)) {
      if (_enterpriseApi != null) {
        return Future<void>.value();
      }
      // The functions the key's script defined are gone: load it again.
      _forgetEnterprise(siteKey);
    }
    return _enterpriseLoads[siteKey] ??=
        _load(
          (String onload) => recaptchaEnterpriseScriptUrl(
            siteKey: siteKey,
            onload: onload,
            languageCode: languageCode,
          ),
          added: (web.HTMLScriptElement script) =>
              _enterpriseScripts[siteKey] = script,
        ).then(
          (_) => _enterpriseKeys.add(siteKey),
          onError: (Object error, StackTrace stackTrace) {
            _forgetEnterprise(siteKey);
            Error.throwWithStackTrace(error, stackTrace);
          },
        );
  }

  /// Adds the script at the address [url] makes for a new global onload callback, and completes
  /// when Google's script calls it. [added] gets the element once it is in the page.
  Future<void> _load(
    Uri Function(String onload) url, {
    required void Function(web.HTMLScriptElement script) added,
  }) {
    final String callback = '__secureFlowRecaptchaLoaded${_callbacks++}';
    // Before the timer and the callback exist: a throw here leaves nothing behind.
    final Uri google = url(callback);
    final String address = (scriptAddress?.call(google) ?? google).toString();
    final Completer<void> loaded = Completer<void>();
    late final Timer timer;
    web.HTMLScriptElement? script;
    void finish([RecaptchaFailure? failure]) {
      timer.cancel();
      globalContext.delete(callback.toJS);
      if (loaded.isCompleted) {
        return;
      }
      if (failure == null) {
        loaded.complete();
        return;
      }
      // A slow script must not run next to the one a retry adds.
      script?.remove();
      loaded.completeError(failure);
    }

    timer = Timer(
      scriptTimeout,
      () => finish(
        RecaptchaFailure(
          RecaptchaFailureReason.loadTimeout,
          'The reCAPTCHA script did not load within ${scriptTimeout.inSeconds} seconds.',
        ),
      ),
    );
    globalContext[callback] = (() => finish()).toJS;
    const RecaptchaFailure notLoaded = RecaptchaFailure(
      RecaptchaFailureReason.scriptLoad,
      'The reCAPTCHA script could not load (offline, blocked, or refused by the page).',
    );
    final web.HTMLScriptElement element;
    try {
      // Setting `src` to a string throws on a page that enforces Trusted Types.
      element = web.HTMLScriptElement()
        ..src = address
        ..async = true;
    } on Object {
      // Nothing was appended; the timer and the callback go, and the caller forgets the load.
      finish(notLoaded);
      return loaded.future;
    }
    script = element;
    element.onerror = ((web.Event _) => finish(notLoaded)).toJS;
    (web.document.head ?? web.document.documentElement!).appendChild(element);
    added(element);
    return loaded.future;
  }
}
