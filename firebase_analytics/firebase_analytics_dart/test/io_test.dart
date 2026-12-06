@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:firebase_analytics_dart/firebase_analytics_dart.dart';
import 'package:firebase_analytics_dart/io.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

int _n = 0;

FirebaseApp _app(String name) => FirebaseApp.withOptions(
  const FirebaseOptions(apiKey: 'k', appId: '1:1:web:a', projectId: 'p'),
  name: name,
);

FirebaseAnalytics _make(
  FirebaseApp app,
  AnalyticsStore store,
  Future<http.Response> Function(http.Request) answer,
) => FirebaseAnalytics.test(
  app,
  measurementId: 'G-TEST1234',
  transport: AnalyticsTransport.relay(Uri.parse('https://r.example/c')),
  store: store,
  onWarning: (_) {},
  options: const AnalyticsOptions(batchDelay: Duration(hours: 1)),
  httpClient: MockClient(answer),
);

/// Longer than the delay after which a client saves its queue.
const Duration _saved = Duration(milliseconds: 1300);

final Matcher _inUse = throwsA(
  isA<FirebaseAnalyticsException>().having(
    (FirebaseAnalyticsException e) => e.code,
    'code',
    'client-in-use',
  ),
);

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('analytics_store_');
  });

  /// Everything stored under [root].
  String disk() => root
      .listSync(recursive: true)
      .whereType<File>()
      .where((File f) => f.path.endsWith('.json'))
      .map((File f) => f.readAsStringSync())
      .join('\n');

  tearDown(() async {
    await root.delete(recursive: true);
  });

  test('reads back what it wrote, and null removes the key', () async {
    final FileAnalyticsStore store = FileAnalyticsStore(
      Directory('${root.path}/nested/dir'),
    );
    expect(await store.read('a/b:c'), isNull);
    await store.write('a/b:c', '{"x":1}');
    expect(await store.read('a/b:c'), '{"x":1}');
    await store.write('a/b:c', '{"x":2}');
    expect(await store.read('a/b:c'), '{"x":2}');
    await store.write('a/b:c', null);
    expect(await store.read('a/b:c'), isNull);
    await store.write('a/b:c', null);
  });

  test(
    'keys that differ only in characters a file name cannot hold get different files',
    () async {
      final FileAnalyticsStore store = FileAnalyticsStore(root);
      await store.write('app/G-1/state', 'one');
      await store.write('app:G-1:state', 'two');
      expect(await store.read('app/G-1/state'), 'one');
      expect(await store.read('app:G-1:state'), 'two');
      final List<String> names = root
          .listSync()
          .map((FileSystemEntity e) => e.uri.pathSegments.last)
          .toList();
      expect(names, hasLength(2));
      expect(names.every((String n) => !n.endsWith('.tmp')), isTrue);
    },
  );

  test('a client on the file store keeps its client id across runs', () async {
    final FirebaseApp app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: 'key',
        appId: '1:123:web:abc',
        projectId: 'demo-test',
      ),
      name: 'analytics-io-test',
    );
    FirebaseAnalytics open() => FirebaseAnalytics.test(
      app,
      measurementId: 'G-TEST1234',
      transport: AnalyticsTransport.direct(apiSecret: 'secret'),
      store: FileAnalyticsStore(root),
      onWarning: (_) {},
      httpClient: MockClient(
        (http.Request request) async => http.Response('', 204),
      ),
    );
    final FirebaseAnalytics first = open();
    final String? id = await first.appInstanceId;
    await first.close();
    final FirebaseAnalytics second = open();
    expect(await second.appInstanceId, id);
    await second.close();
  });

  group('one store per directory:', () {
    test('the same directory is the same store, whatever the spelling of its '
        'path', () {
      final FileAnalyticsStore a = FileAnalyticsStore(root);
      expect(a, same(FileAnalyticsStore(Directory('${root.path}/'))));
      expect(a, same(FileAnalyticsStore(Directory('${root.path}/.'))));
      expect(a, same(FileAnalyticsStore(Directory('${root.path}/x/..'))));
      expect(a, same(FileAnalyticsStore(Directory('${root.path}/x/./../'))));
      final Link link = Link('${root.path}_link')..createSync(root.path);
      addTearDown(link.deleteSync);
      expect(a, same(FileAnalyticsStore(Directory(link.path))));
      // A tail that does not exist yet, straight and through the link.
      final FileAnalyticsStore later = FileAnalyticsStore(
        Directory('${root.path}/not/yet'),
      );
      expect(
        later,
        same(FileAnalyticsStore(Directory('${link.path}/not/yet/'))),
      );
      expect(
        later,
        same(FileAnalyticsStore(Directory('${link.path}/not/there/../yet'))),
      );
      expect(later, isNot(same(a)));
      expect(
        FileAnalyticsStore(Directory('${root.path}/other')),
        isNot(same(later)),
      );
    });

    test('a link followed by "..": the store is where the operating system '
        'goes, the directory beside the link is another one', () async {
      Directory('${root.path}/real/deep').createSync(recursive: true);
      Directory('${root.path}/home').createSync();
      Link('${root.path}/home/link').createSync('${root.path}/real/deep');
      for (final String tail in <String>['store', 'not/yet']) {
        // The operating system resolves home/link/../x to real/x.
        final FileAnalyticsStore viaLink = FileAnalyticsStore(
          Directory('${root.path}/home/link/../$tail'),
        );
        final FileAnalyticsStore direct = FileAnalyticsStore(
          Directory('${root.path}/real/$tail'),
        );
        final FileAnalyticsStore beside = FileAnalyticsStore(
          Directory('${root.path}/home/$tail'),
        );
        expect(viaLink, same(direct), reason: 'one directory, one object');
        expect(viaLink, isNot(same(beside)), reason: 'two directories');
        await viaLink.write('k', 'via-link');
        await beside.write('k', 'beside');
        expect(await direct.read('k'), 'via-link');
        expect(Directory('${root.path}/real/$tail').existsSync(), isTrue);
        expect(await beside.read('k'), 'beside');
        expect(Directory('${root.path}/home/$tail').existsSync(), isTrue);
      }
    });

    test('two clients on two spellings of one directory, through a link and '
        '"..": the second is refused', () async {
      Directory('${root.path}/real/deep').createSync(recursive: true);
      Directory('${root.path}/home').createSync();
      Link('${root.path}/home/link').createSync('${root.path}/real/deep');
      final FirebaseApp app = _app('io-link-${_n++}');
      addTearDown(app.delete);
      Future<http.Response> down(http.Request _) async =>
          http.Response('', 503);
      final FirebaseAnalytics x = _make(
        app,
        FileAnalyticsStore(Directory('${root.path}/home/link/../store')),
        down,
      );
      await x.logEvent(name: 'x1');
      final FirebaseAnalytics y = _make(
        app,
        FileAnalyticsStore(Directory('${root.path}/real/store')),
        down,
      );
      await expectLater(y.logEvent(name: 'y1'), _inUse);
      // The directory beside the link is another store: its client is not refused.
      final FirebaseAnalytics z = _make(
        app,
        FileAnalyticsStore(Directory('${root.path}/home/store')),
        down,
      );
      await z.logEvent(name: 'z1');
      await z.close();
      await x.close();
      await y.close();
    });

    test('a relative path is read when the store is made', () async {
      final Directory before = Directory.current;
      addTearDown(() => Directory.current = before);
      Directory('${root.path}/a').createSync();
      Directory('${root.path}/b').createSync();
      Directory.current = '${root.path}/a';
      final FileAnalyticsStore first = FileAnalyticsStore(Directory('store'));
      expect(first, same(FileAnalyticsStore(Directory('./store'))));
      Directory.current = '${root.path}/b';
      final FileAnalyticsStore second = FileAnalyticsStore(Directory('store'));
      expect(first, isNot(same(second)));
      expect(first.directory.isAbsolute, isTrue);
      await first.write('k', 'through-first');
      expect(
        Directory(
          '${root.path}/a/store',
        ).listSync().whereType<File>().single.readAsStringSync(),
        'through-first',
      );
      expect(Directory('${root.path}/b/store').existsSync(), isFalse);
      expect(await second.read('k'), isNull);
    });

    test('a directory removed while the process runs is made again', () async {
      final FileAnalyticsStore store = FileAnalyticsStore(
        Directory('${root.path}/gone'),
      );
      await store.write('k', '1');
      store.directory.deleteSync(recursive: true);
      expect(await store.read('k'), isNull);
      await store.write('k', '2');
      expect(await store.read('k'), '2');
      expect(store, same(FileAnalyticsStore(Directory('${root.path}/gone'))));
    });

    test('limit: two spellings that differ in case, before the directory '
        'exists, are two stores on one directory', () async {
      final FileAnalyticsStore upper = FileAnalyticsStore(
        Directory('${root.path}/Store'),
      );
      final FileAnalyticsStore lower = FileAnalyticsStore(
        Directory('${root.path}/store'),
      );
      await upper.write('k', 'v');
      if (await lower.read('k') != 'v') {
        markTestSkipped('This volume tells the two names apart.');
        return;
      }
      expect(upper, isNot(same(lower)));
      // Once the directory exists, the operating system names it one way.
      expect(
        FileAnalyticsStore(Directory('${root.path}/STORE')),
        same(FileAnalyticsStore(Directory('${root.path}/sTORE'))),
      );
    });

    // The app of the first client is deleted while its request is in the air; the next app's client is made
    // on another spelling of the directory. The answer to the first comes at different times.
    for (final bool awaited in <bool>[true, false]) {
      for (final int late in <int>[0, 300, 1500]) {
        test('a second FileAnalyticsStore on the directory: the client that '
            'is over (delete awaited: $awaited, answered after $late ms) '
            'does not write over the queue of the next', () async {
          final String name = 'io-two-${_n++}';
          final Completer<http.Response> net = Completer<http.Response>();
          final FirebaseApp one = _app(name);
          final FirebaseAnalytics x = _make(
            one,
            FileAnalyticsStore(root),
            (_) => net.future,
          );
          await x.logEvent(name: 'a1');
          await Future<void>.delayed(_saved);
          unawaited(x.flush());
          final Future<void> deleted = one.delete();
          if (awaited) {
            await deleted;
          }
          final FirebaseApp two = _app(name);
          addTearDown(two.delete);
          final FirebaseAnalytics y = _make(
            two,
            FileAnalyticsStore(Directory('${root.path}/sub/..')),
            (_) async => http.Response('', 503),
          );
          await y.logEvent(name: 'b1');
          await Future<void>.delayed(_saved);
          expect(disk(), contains('b1'));
          await Future<void>.delayed(Duration(milliseconds: late));
          net.complete(http.Response('', 204));
          await Future<void>.delayed(const Duration(milliseconds: 500));
          expect(disk(), contains('b1'));
          await y.close();
          expect(disk(), contains('b1'));
        });
      }
    }
  });
}
