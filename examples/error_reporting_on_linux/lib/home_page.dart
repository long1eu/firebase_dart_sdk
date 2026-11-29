import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:firebase_error_reporting_dart/firebase_error_reporting_dart.dart';
import 'package:flutter/material.dart';

import 'reporting.dart';

/// Buttons that cause each kind of error the app reports, the size of the queue, and what the reporter said.
class HomePage extends StatefulWidget {
  const HomePage({super.key, required this.reporter});

  final ErrorReporter reporter;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  late final AppLifecycleListener _lifecycle;
  Timer? _refresh;

  ErrorReporter get _reporter => widget.reporter;

  @override
  void initState() {
    super.initState();
    // Before the window closes, send what is queued (for up to 10 seconds); the rest stays on disk for the next
    // start.
    _lifecycle = AppLifecycleListener(
      onExitRequested: () async {
        await _reporter.close();
        return AppExitResponse.exit;
      },
    );
    // The queue changes as reports are sent; the page shows its size.
    _refresh = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) {
        setState(() {});
      }
    });
  }

  @override
  void dispose() {
    _refresh?.cancel();
    _lifecycle.dispose();
    super.dispose();
  }

  /// An error in a gesture callback: Flutter catches it and hands it to `FlutterError.onError`.
  void _throwInCallback() {
    throw StateError('the note list is empty');
  }

  /// An error of a future nobody awaits: it reaches `PlatformDispatcher.instance.onError`.
  void _failUnawaited() {
    unawaited(
      Future<void>.delayed(Duration.zero, () {
        throw const FileSystemException(
          'cannot open the notes file',
          'notes.json',
        );
      }),
    );
  }

  /// An error the app handles, recorded with a reason.
  Future<void> _recordHandled() async {
    try {
      int.parse('forty-two');
    } on FormatException catch (error, stack) {
      await _reporter.recordError(
        error,
        stack,
        reason: 'while reading the settings',
      );
    }
    _changed();
  }

  /// An error that ends the program: sent at once, with `[fatal]` in its header.
  Future<void> _recordFatal() async {
    await _reporter.recordError(
      StateError('the database is corrupt'),
      StackTrace.current,
      fatal: true,
    );
    _changed();
  }

  Future<void> _sendNow() async {
    await _reporter.flush();
    _changed();
  }

  Future<void> _setCollection(bool enabled) async {
    await _reporter.setCollectionEnabled(enabled);
    _changed();
  }

  void _changed() {
    if (mounted) {
      setState(() {});
    }
  }

  @override
  Widget build(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Error Reporting on Linux')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          SwitchListTile(
            key: const Key('collect'),
            title: const Text('Report errors'),
            subtitle: const Text(
              'Off: nothing is recorded, the queue is dropped, and the choice is saved.',
            ),
            value: _reporter.isCollectionEnabled,
            onChanged: _setCollection,
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              FilledButton.tonal(
                key: const Key('callback'),
                onPressed: _throwInCallback,
                child: const Text('Throw in a button'),
              ),
              FilledButton.tonal(
                key: const Key('unawaited'),
                onPressed: _failUnawaited,
                child: const Text('Fail a future nobody awaits'),
              ),
              FilledButton.tonal(
                key: const Key('handled'),
                onPressed: _recordHandled,
                child: const Text('Record a handled error'),
              ),
              FilledButton.tonal(
                key: const Key('fatal'),
                onPressed: _recordFatal,
                child: const Text('Record a fatal error'),
              ),
              FilledButton(
                key: const Key('send'),
                onPressed: _sendNow,
                child: const Text('Send now'),
              ),
            ],
          ),
          const SizedBox(height: 16),
          Text(
            'Waiting to be sent: ${_reporter.pendingCount}',
            key: const Key('pending'),
            style: text.titleMedium,
          ),
          const SizedBox(height: 16),
          Text('What the reporter said', style: text.titleSmall),
          ValueListenableBuilder<List<String>>(
            valueListenable: diagnostics,
            builder: (BuildContext context, List<String> lines, _) =>
                lines.isEmpty
                ? const Text('Nothing yet.')
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      for (final String line in lines.reversed)
                        Text(line, style: text.bodySmall),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}
