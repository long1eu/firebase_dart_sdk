import 'dart:convert';

import 'package:firebase_error_reporting_dart/firebase_error_reporting_dart.dart';
import 'package:firebase_error_reporting_dart/src/format.dart';
import 'package:test/test.dart';

import 'fakes.dart';

FormattedError _format(
  StackTrace? stack, {
  MessageFormat format = MessageFormat.v8,
  String type = 'StateError',
  String description = 'Bad state: no element',
  String? reason,
  bool fatal = false,
  int maxBytes = 32 * 1024,
  Set<String> prefixes = defaultLibraryFramePrefixes,
}) => formatError(
  typeName: type,
  description: description,
  stack: stack,
  format: format,
  reason: reason,
  fatal: fatal,
  maxBytes: maxBytes,
  libraryFramePrefixes: prefixes,
);

void main() {
  group('V8 format', () {
    test('rewrites each frame as V8 prints error.stack', () {
      final FormattedError result = _format(appStack, prefixes: const {});
      expect(
        result.message,
        'StateError: Bad state: no element\n'
        '    at ListBase.first (dart:collection/list.dart:79:5)\n'
        '    at NoteRepository.load (package:notes/src/repository.dart:42:7)\n'
        '    at NoteListModel.refresh (package:notes/src/model.dart:88:12)\n'
        '    at main (package:notes/main.dart:12:3)',
      );
    });

    group('leading library frames', () {
      final StackTrace flutterOnTop = StackTrace.fromString('''
#0      List.[] (dart:core-patch/growable_array.dart:264:36)
#1      ChangeNotifier.notifyListeners (package:flutter/src/foundation/change_notifier.dart:433:24)
#2      NoteRepository.load (package:notes/src/repository.dart:42:7)
#3      State.setState (package:flutter/src/widgets/framework.dart:1192:30)
#4      main (package:notes/main.dart:12:3)
''');

      test('are left out up to the first app frame, and the header says how many', () {
        expect(
          _format(flutterOnTop).message,
          'StateError: Bad state: no element [2 library frames omitted above]\n'
          '    at NoteRepository.load (package:notes/src/repository.dart:42:7)\n'
          // Below the first app frame, library frames stay: the order and the rest of the trace are kept.
          '    at State.setState (package:flutter/src/widgets/framework.dart:1192:30)\n'
          '    at main (package:notes/main.dart:12:3)',
        );
        expect(
          _format(appStack).message.split('\n').first,
          'StateError: Bad state: no element [1 library frame omitted above]',
        );
      });

      test('the fingerprint uses the first frame sent', () {
        expect(
          _format(flutterOnTop).fingerprint,
          'StateError|Bad state: no element|package:notes/src/repository.dart:42',
        );
      });

      test('an empty set of prefixes keeps every frame', () {
        final String message = _format(
          flutterOnTop,
          prefixes: const {},
        ).message;
        expect(message.split('\n').first, 'StateError: Bad state: no element');
        expect(message.split('\n'), hasLength(6));
        expect(message.split('\n')[1], startsWith('    at List.[]'));
      });

      test('other prefixes can be added', () {
        final StackTrace bloc = StackTrace.fromString('''
#0      Bloc.add (package:bloc/src/bloc.dart:97:7)
#1      List.[] (dart:core-patch/growable_array.dart:264:36)
#2      Page.tap (package:notes/page.dart:9:3)
''');
        expect(
          _format(bloc).message.split('\n')[1],
          startsWith('    at Bloc.add'),
        );
        expect(
          _format(
            bloc,
            prefixes: const {...defaultLibraryFramePrefixes, 'package:bloc/'},
          ).message.split('\n').skip(1),
          <String>['    at Page.tap (package:notes/page.dart:9:3)'],
        );
      });

      test('a prefix matches whole package names only as written', () {
        final StackTrace other = StackTrace.fromString('''
#0      Cubit.emit (package:flutter_bloc/src/cubit.dart:5:3)
#1      Page.tap (package:notes/page.dart:9:3)
''');
        expect(
          _format(other).message.split('\n')[1],
          startsWith('    at Cubit.emit'),
        );
      });

      test('when every frame is a library frame, all are sent', () {
        final StackTrace library = StackTrace.fromString('''
#0      List.[] (dart:core-patch/growable_array.dart:264:36)
#1      State.setState (package:flutter/src/widgets/framework.dart:1192:30)
''');
        final String message = _format(library).message;
        expect(message.split('\n').first, 'StateError: Bad state: no element');
        expect(message.split('\n'), hasLength(3));
      });

      test('the Dart format is sent as printed, without omitting frames', () {
        final String message = _format(
          flutterOnTop,
          format: MessageFormat.dart,
        ).message;
        expect(message, isNot(contains('omitted')));
        expect(message, contains('List.[]'));
      });

      test('the header with the note stays within the cap', () {
        final String header = _format(
          flutterOnTop,
          description: 'x' * 10000,
        ).message.split('\n').first;
        expect(header.length, lessThanOrEqualTo(maxHeaderLength + 1));
        expect(header, endsWith('… [2 library frames omitted above]'));
      });
    });

    test(
      'the location is the first frame outside dart: and package:flutter',
      () {
        expect(
          _format(appStack).reportLocation,
          const SourceLocation(
            filePath: 'package:notes/src/repository.dart',
            lineNumber: 42,
            functionName: 'NoteRepository.load',
          ),
        );
        final StackTrace flutter = StackTrace.fromString('''
#0      State.setState (package:flutter/src/widgets/framework.dart:1192:30)
#1      Page.tap (package:notes/page.dart:9:3)
''');
        expect(_format(flutter).reportLocation!.functionName, 'Page.tap');
      },
    );

    test('the reporter\'s own leading frames are skipped', () {
      final StackTrace own = StackTrace.fromString('''
#0      ErrorReporter._record (package:firebase_error_reporting_dart/src/reporter.dart:300:7)
#1      ErrorReporter.recordError (package:firebase_error_reporting_dart/src/reporter.dart:200:12)
#2      main (package:notes/main.dart:5:3)
''');
      final FormattedError result = _format(own);
      expect(result.message.split('\n').skip(1), <String>[
        '    at main (package:notes/main.dart:5:3)',
      ]);
      expect(
        result.fingerprint,
        'StateError|Bad state: no element|package:notes/main.dart:5',
      );
    });

    test('a browser stack trace is rewritten too', () {
      final StackTrace chrome = StackTrace.fromString('''
Error: boom
    at Object.load (http://localhost:8080/main.dart.js:120:15)
    at main (http://localhost:8080/main.dart.js:9:3)
''');
      final FormattedError result = _format(chrome);
      expect(
        result.message,
        contains(
          '    at Object.load (http://localhost:8080/main.dart.js:120:15)',
        ),
      );
    });
  });

  group('Dart format', () {
    test('keeps the trace as Dart printed it, with the location', () {
      final FormattedError result = _format(
        appStack,
        format: MessageFormat.dart,
      );
      expect(
        result.message,
        'StateError: Bad state: no element\n${appStack.toString().trimRight()}',
      );
      expect(result.reportLocation!.lineNumber, 42);
    });
  });

  group('header', () {
    test('a description that starts with its type is not repeated', () {
      expect(
        _format(
          appStack,
          prefixes: const {},
          type: 'FormatException',
          description: 'FormatException: bad input',
        ).message.split('\n').first,
        'FormatException: bad input',
      );
    });

    test(
      'fatal goes after the colon, the first line of the reason at the end',
      () {
        expect(
          _format(
            appStack,
            prefixes: const {},
            fatal: true,
            reason: 'while syncing\nmore detail',
          ).message.split('\n').first,
          'StateError: [fatal] Bad state: no element (while syncing)',
        );
      },
    );

    test('a long reason and a long description are cut', () {
      final String header = _format(
        appStack,
        description: 'x' * 10000,
        reason: 'r' * 1000,
      ).message.split('\n').first;
      expect(header.length, lessThanOrEqualTo(maxHeaderLength + 1));
      final String withReason = _format(
        appStack,
        prefixes: const {},
        reason: 'r' * 1000,
      ).message.split('\n').first;
      expect(withReason, endsWith('${'r' * 200}…)'));
    });
  });

  test('the message is cut to the size, dropping frames from the bottom', () {
    final String frames = List<String>.generate(
      400,
      (int i) => '#$i      f$i (package:notes/f.dart:${i + 1}:1)',
    ).join('\n');
    final FormattedError result = _format(
      StackTrace.fromString(frames),
      maxBytes: 4096,
    );
    expect(utf8.encode(result.message).length, lessThanOrEqualTo(4096));
    final List<String> lines = result.message.split('\n');
    expect(
      lines.first,
      matches(
        RegExp(r'^StateError: Bad state: no element \[\d+ frames dropped\]$'),
      ),
    );
    final int dropped = int.parse(
      RegExp(r'\[(\d+) frames').firstMatch(lines.first)!.group(1)!,
    );
    expect(lines.length - 1 + dropped, 400);
    expect(lines[1], '    at f0 (package:notes/f.dart:1:1)');
  });

  test('an obfuscated trace is sent as printed, with the build id', () {
    final StackTrace obfuscated = StackTrace.fromString('''
*** *** *** *** *** *** *** *** *** *** *** *** *** *** *** ***
build_id: '8deece9b0e5bf1aa541b5a91e171282e'
#00 abs 00007f1c2b0d1e2f virt 000000000002de2f _kDartIsolateSnapshotInstructions+0x28e2f
#01 abs 00007f1c2b0c0a11 virt 000000000001ca11 _kDartIsolateSnapshotInstructions+0x17a11
''');
    final FormattedError result = _format(obfuscated);
    expect(
      result.message,
      contains("build_id: '8deece9b0e5bf1aa541b5a91e171282e'"),
    );
    expect(result.message, contains('#00 abs 00007f1c2b0d1e2f'));
    expect(result.reportLocation!.functionName, '<obfuscated>');
  });

  for (final String? stack in <String?>[null, '', 'not a stack trace']) {
    test(
      'no frames (${stack == null ? 'no stack' : '"$stack"'}): a placeholder location',
      () {
        for (final MessageFormat format in MessageFormat.values) {
          final FormattedError result = formatError(
            typeName: 'StateError',
            description: 'Bad state: no element',
            stack: stack == null ? null : StackTrace.fromString(stack),
            format: format,
          );
          expect(
            result.message,
            startsWith('StateError: Bad state: no element'),
          );
          // Without it the API refuses the event (400, the probe's case B3).
          expect(result.reportLocation, isNotNull);
          expect(result.reportLocation!.functionName, '<unknown>');
          expect(result.reportLocation!.filePath, 'unknown');
        }
      },
    );
  }

  test('the fingerprint is the type, the description and the top frame', () {
    expect(
      _format(appStack).fingerprint,
      'StateError|Bad state: no element|package:notes/src/repository.dart:42',
    );
  });
}
