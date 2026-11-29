// The built-in presenters: what each shows and where, without opening a browser.

@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:secure_flow/secure_flow.dart';
import 'package:secure_flow/src/browser_command.dart';
import 'package:secure_flow/src/browser_open_io.dart';
import 'package:test/test.dart' hide test;

import 'at_once.dart';
import 'browser.dart';

const String _siteKey = '6LcTestSiteKey-for_the_loopback_page_0001';

void main() {
  group('ConsolePresenter', () {
    test('writes only the URL, one line, to its sink', () async {
      final StringBuffer sink = StringBuffer();
      final ConsolePresenter presenter = ConsolePresenter(sink: sink);
      final Future<String> result = presenter.run(
        RecaptchaFlow(siteKey: _siteKey),
        timeout: const Duration(seconds: 10),
      );
      // The person opens the printed URL in a browser on this machine.
      while (sink.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final Uri shown = Uri.parse(sink.toString().trim());
      final Uri url = await launch(shown);
      await postForm(url, <String, String>{
        'state': url.queryParameters['state']!,
        'token': 'secret-token',
      });
      expect(await result, 'secret-token');
      // Only the launch address: the URL of the flow, with its state, is not printed.
      expect(sink.toString(), '$shown\n');
      expect(shown.query, isEmpty);
      expect(sink.toString(), isNot(contains(url.queryParameters['state']!)));
      expect(sink.toString(), isNot(contains(_siteKey)));
      expect(sink.toString(), isNot(contains('secret-token')));
    });

    test(
      'a timeout tells to forward the port of the next run, not the closed one, and no secret',
      () async {
        final StringBuffer sink = StringBuffer();
        final Object error = await ConsolePresenter(sink: sink)
            .run(
              OAuthFlow.authorization(
                providerId: 'oidc.fake',
                authorizationUrl: (String redirectUri) =>
                    Uri.parse('$redirectUri/?state=secret-state'),
                state: 'secret-state',
              ),
              timeout: const Duration(milliseconds: 200),
            )
            .then<Object>((_) => fail('no timeout'), onError: (Object e) => e);
        final Uri url = Uri.parse(sink.toString().trim());
        expect(
          error,
          isA<SecureFlowTimeout>().having(
            (SecureFlowTimeout e) => e.hint,
            'hint',
            allOf(
              contains('run the flow again'),
              contains('while it waits'),
              contains('ssh -L <port>:127.0.0.1:<port>'),
              contains('the next run listens on a new port'),
              isNot(contains('${url.port}')),
              isNot(contains('open the URL again')),
            ),
          ),
        );
        expect(error.toString(), contains('ssh -L <port>'));
        expect(error.toString(), isNot(contains('secret-state')));
        expect(sink.toString(), isNot(contains('secret-state')));
      },
    );

    test('the hint follows the host of the flow', () async {
      final StringBuffer sink = StringBuffer();
      final Object error = await ConsolePresenter(sink: sink)
          .run(
            RecaptchaFlow(siteKey: _siteKey),
            timeout: const Duration(milliseconds: 100),
          )
          .then<Object>((_) => fail('no timeout'), onError: (Object e) => e);
      final Uri url = Uri.parse(sink.toString().trim());
      expect(
        (error as SecureFlowTimeout).hint,
        allOf(
          contains('ssh -L <port>:localhost:<port>'),
          isNot(contains('${url.port}')),
        ),
      );
    });
  });

  group('SystemBrowserPresenter', () {
    test('opens the URL with its opener and takes the answer', () async {
      final List<Uri> opened = <Uri>[];
      final String code = await SystemBrowserPresenter(
        open: (Uri url) async {
          url = await launch(url);
          opened.add(url);
          await postForm(url, <String, String>{
            'state': url.queryParameters['state']!,
            'code': '42',
          });
        },
      ).run(const CodeEntryFlow(prompt: 'code'));
      expect(code, '42');
      expect(opened.single.host, '127.0.0.1');
    });

    test('an opener that fails ends the run with its error', () async {
      await expectLater(
        SystemBrowserPresenter(
          open: (_) => throw StateError('no browser'),
        ).run(const CodeEntryFlow(prompt: 'code')),
        throwsStateError,
      );
    });

    test('runs OAuth (it is not embedded)', () async {
      final OAuthRedirect redirect =
          await SystemBrowserPresenter(
            open: (Uri url) async {
              url = await launch(url);
              final Uri redirectUri = Uri.parse(url.queryParameters['to']!);
              await send(
                'GET',
                redirectUri.replace(
                  path: '/',
                  queryParameters: <String, String>{'code': 'c', 'state': 's'},
                ),
              );
            },
          ).run(
            OAuthFlow.authorization(
              providerId: 'oidc.fake',
              authorizationUrl: (String redirectUri) => Uri.https(
                'idp.example',
                '/authorize',
                <String, String>{'to': redirectUri},
              ),
              state: 's',
            ).map((OAuthResult r) => r as OAuthRedirect),
          );
      expect(redirect.parameters['code'], 'c');
    });
  });

  group('browserCommand', () {
    final Uri url = Uri.parse('https://idp.example/a?b=c&d=e');

    test('macOS: /usr/bin/open, the URL as one argument', () {
      final ({String executable, List<String> arguments}) command =
          browserCommand('macos', url)!;
      expect(command.executable, '/usr/bin/open');
      expect(command.arguments, <String>['$url']);
    });

    test('Windows: rundll32.exe of System32 under SystemRoot', () {
      const List<String> arguments = <String>[
        'url.dll,FileProtocolHandler',
        'https://idp.example/a?b=c&d=e',
      ];
      final ({String executable, List<String> arguments}) command =
          browserCommand(
            'windows',
            url,
            environment: <String, String>{'SystemRoot': r'D:\WinNT'},
          )!;
      expect(command.executable, r'D:\WinNT\System32\rundll32.exe');
      expect(command.arguments, arguments);
      // The name of the variable in another case, and a trailing separator.
      expect(
        browserCommand(
          'windows',
          url,
          environment: <String, String>{'SYSTEMROOT': r'C:\Windows\'},
        )!.executable,
        r'C:\Windows\System32\rundll32.exe',
      );
      // Without the variable, or with one that is not an absolute path on a drive: C:\Windows,
      // never a bare name or a relative path.
      for (final Map<String, String> environment in <Map<String, String>>[
        <String, String>{},
        <String, String>{'SystemRoot': ''},
        <String, String>{'SystemRoot': 'Windows'},
        <String, String>{'SystemRoot': r'.\here'},
        <String, String>{'SystemRoot': r'\\server\share'},
        <String, String>{'SystemRoot': r'C:\a\..\b'},
      ]) {
        expect(
          browserCommand('windows', url, environment: environment)!.executable,
          r'C:\Windows\System32\rundll32.exe',
          reason: '$environment',
        );
      }
    });

    test('Linux: xdg-open by its absolute path where it is found', () {
      String? found(Set<String> files, {String? path}) => browserCommand(
        'linux',
        url,
        environment: <String, String>{'PATH': ?path},
        exists: files.contains,
      )!.executable;

      expect(found(<String>{'/usr/bin/xdg-open'}), '/usr/bin/xdg-open');
      expect(found(<String>{'/bin/xdg-open'}), '/bin/xdg-open');
      // The system folders come before PATH.
      expect(
        found(<String>{
          '/usr/bin/xdg-open',
          '/home/me/bin/xdg-open',
        }, path: '/home/me/bin:/usr/bin'),
        '/usr/bin/xdg-open',
      );
      // An absolute folder of PATH; never a relative one (the current folder).
      expect(
        found(<String>{
          '/run/current-system/sw/bin/xdg-open',
          './xdg-open',
          'bin/xdg-open',
          '/xdg-open',
        }, path: '.::bin:/run/current-system/sw/bin'),
        '/run/current-system/sw/bin/xdg-open',
      );
      expect(
        browserCommand(
          'linux',
          url,
          exists: (String path) => path == '/usr/bin/xdg-open',
        )!.arguments,
        <String>['$url'],
      );
    });

    test('Linux: xdg-open found nowhere is an error, never the bare name', () {
      for (final String? path in <String?>[
        null,
        '/opt/bin',
        // Relative folders of PATH and the current folder, where one exists.
        '.::bin',
      ]) {
        expect(
          () => browserCommand(
            'linux',
            url,
            environment: <String, String>{'PATH': ?path},
            exists: (String candidate) => !candidate.startsWith('/'),
          ),
          throwsA(
            isStateError
                .having(
                  (StateError e) => e.message,
                  'message',
                  contains('xdg-open'),
                )
                .having(
                  (StateError e) => e.message,
                  'message',
                  isNot(contains(url.host)),
                ),
          ),
          reason: '$path',
        );
      }
    });

    test('none on systems without a desktop browser command', () {
      for (final String os in <String>['android', 'ios', 'fuchsia', 'web']) {
        expect(browserCommand(os, url), isNull, reason: os);
      }
    });
  });

  group('openInSystemBrowser', () {
    final Uri secret = Uri.parse(
      'https://idp.example/authorize?state=SECRET-STATE&nonce=SECRET-NONCE',
    );

    Future<Object> errorOf(
      Uri url, {
      String operatingSystem = 'linux',
      Future<ProcessResult> Function(String, List<String>)? run,
      bool Function(String path)? exists,
    }) => openWithBrowserCommand(
      url,
      operatingSystem: operatingSystem,
      environment: const <String, String>{},
      exists: exists ?? (String path) => path == '/usr/bin/xdg-open',
      run: run ?? (String _, List<String> _) => fail('nothing should run'),
    ).then<Object>((_) => fail('no error'), onError: (Object e) => e);

    void expectNoUrl(Object error) {
      for (final String part in <String>[
        'SECRET',
        'idp.example',
        'authorize',
      ]) {
        expect('$error', isNot(contains(part)));
      }
    }

    test('a command that cannot start: a StateError without the URL', () async {
      final Object error = await errorOf(
        secret,
        run: (String executable, List<String> arguments) =>
            throw ProcessException(executable, arguments, 'No such file', 2),
      );
      expect(error, isStateError);
      expect('$error', contains('xdg-open'));
      expect('$error', contains('No such file'));
      expectNoUrl(error);
    });

    test(
      'Linux without xdg-open: a StateError without the URL, and nothing is started',
      () async {
        final Object error = await errorOf(secret, exists: (String _) => false);
        expect(error, isStateError);
        expect('$error', contains('no xdg-open'));
        expectNoUrl(error);
      },
    );

    test('a command that fails: a StateError without the URL', () async {
      final Object error = await errorOf(
        secret,
        run: (String _, List<String> arguments) async =>
            ProcessResult(1, 3, '', 'cannot open ${arguments.last}'),
      );
      expect(error, isStateError);
      expect('$error', contains('exited with 3'));
      expectNoUrl(error);
    });

    test('another system: an UnsupportedError without the URL', () async {
      final Object error = await errorOf(secret, operatingSystem: 'android');
      expect(error, isUnsupportedError);
      expectNoUrl(error);
    });

    test('only http and https, before anything runs', () async {
      for (final String url in <String>[
        'file:///etc/SECRET',
        'ms-settings:SECRET',
        'javascript:SECRET',
        'SECRET.example/path',
        'http:///SECRET',
      ]) {
        final Object error = await errorOf(Uri.parse(url));
        expect(error, isArgumentError, reason: url);
        expect('$error', isNot(contains('SECRET')), reason: url);
      }
      // The public function checks before it looks at the system.
      await expectLater(
        openInSystemBrowser(Uri.parse('file:///etc/SECRET')),
        throwsArgumentError,
      );
    });

    test(
      'runs the command of the system with the URL as its argument',
      () async {
        final List<String> ran = <String>[];
        await openWithBrowserCommand(
          secret,
          operatingSystem: 'macos',
          environment: const <String, String>{},
          exists: (String _) => false,
          run: (String executable, List<String> arguments) async {
            ran.add('$executable ${arguments.join(' ')}');
            return ProcessResult(1, 0, '', '');
          },
        );
        expect(ran, <String>['/usr/bin/open $secret']);
      },
    );
  });
}
