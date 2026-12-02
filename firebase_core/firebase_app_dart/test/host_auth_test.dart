import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_app_dart/src/host_auth.dart' show resetHostAuth;
import 'package:test/test.dart';

const FirebaseOptions _options = FirebaseOptions(apiKey: 'k', appId: 'app');

class _Provider implements AuthTokenProvider {
  @override
  Future<GetTokenResult> getAccessToken({required bool forceRefresh}) =>
      Future<GetTokenResult>.error(
        FirebaseNoSignedInUserException('No user is signed in.'),
      );

  @override
  Stream<AuthTokenChange> get onTokenChanged =>
      const Stream<AuthTokenChange>.empty();

  @override
  String? get uid => null;
}

void main() {
  setUp(resetHostAuth);
  tearDown(resetHostAuth);

  test('nobody registered: null, and a later register throws', () {
    expect(HostAuth.resolve(Object()), isNull);
    expect(
      () => HostAuth.register((Object _) => _Provider()),
      throwsStateError,
    );
    // Still nobody.
    expect(HostAuth.resolve(Object()), isNull);
  });

  test('the last registration before the first resolve wins', () {
    final _Provider first = _Provider();
    final _Provider second = _Provider();
    HostAuth.register((Object _) => first);
    HostAuth.register((Object _) => second);
    expect(HostAuth.resolve(Object()), same(second));
    expect(() => HostAuth.register((Object _) => first), throwsStateError);
    expect(HostAuth.resolve(Object()), same(second));
  });

  test('the resolver gets the host app, and what it throws goes on', () {
    final Object host = Object();
    final List<Object> asked = <Object>[];
    HostAuth.register((Object hostApp) {
      asked.add(hostApp);
      throw StateError('not this app');
    });
    expect(() => HostAuth.resolve(host), throwsStateError);
    expect(asked, <Object>[host]);
    // The failed read fixed the resolver all the same.
    expect(() => HostAuth.register((Object _) => null), throwsStateError);
  });

  test('a resolver may answer null for an app (opt-out)', () {
    HostAuth.register((Object _) => null);
    expect(HostAuth.resolve(Object()), isNull);
  });

  test('isDefault holds only while the marked provider is in the slot', () {
    final FirebaseApp app = FirebaseApp.withOptions(_options, name: 'marks');
    addTearDown(app.delete);
    expect(HostAuth.isDefault(app), isFalse);
    final _Provider byDefault = _Provider();
    app.installAuthProvider(byDefault);
    // Control: installed, not marked.
    expect(HostAuth.isDefault(app), isFalse);
    HostAuth.markDefault(app);
    expect(HostAuth.isDefault(app), isTrue);
    app.authProvider = _Provider();
    expect(HostAuth.isDefault(app), isFalse);
    app.authProvider = byDefault;
    expect(HostAuth.isDefault(app), isTrue);
    resetHostAuth();
    expect(HostAuth.isDefault(app), isFalse);
  });

  group('the opt-outs add up while the resolver is replaced', () {
    final Object public = Object();
    final Object private = Object();
    bool notPublic(Object hostApp) => !identical(hostApp, public);

    test('share on the first registration, none on the second', () {
      final _Provider second = _Provider();
      final List<Object> asked = <Object>[];
      HostAuth.register((Object _) => _Provider(), share: notPublic);
      HostAuth.register((Object hostApp) {
        asked.add(hostApp);
        return second;
      });
      expect(HostAuth.resolve(public), isNull);
      // The resolver is not asked for an app that opted out.
      expect(asked, isEmpty);
      // Control: the second resolver won, and answers for another app.
      expect(HostAuth.resolve(private), same(second));
      expect(asked, <Object>[private]);
    });

    test('none on the first registration, share on the second', () {
      final _Provider second = _Provider();
      HostAuth.register((Object _) => _Provider());
      HostAuth.register((Object _) => second, share: notPublic);
      expect(HostAuth.resolve(public), isNull);
      expect(HostAuth.resolve(private), same(second));
    });

    test('each registration with its own: an app refused by one has no user', () {
      final Object other = Object();
      final _Provider second = _Provider();
      HostAuth.register((Object _) => _Provider(), share: notPublic);
      HostAuth.register(
        (Object _) => second,
        share: (Object hostApp) => !identical(hostApp, other),
      );
      expect(HostAuth.resolve(public), isNull);
      expect(HostAuth.resolve(other), isNull);
      expect(HostAuth.resolve(private), same(second));
    });

    test('reset forgets them', () {
      final _Provider provider = _Provider();
      HostAuth.register((Object _) => provider, share: notPublic);
      resetHostAuth();
      HostAuth.register((Object _) => provider);
      expect(HostAuth.resolve(public), same(provider));
    });
  });
}
