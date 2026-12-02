import 'package:firebase_app_dart/firebase_app_dart.dart';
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
  setUp(HostAuth.reset);
  tearDown(HostAuth.reset);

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
    HostAuth.reset();
    expect(HostAuth.isDefault(app), isFalse);
  });
}
