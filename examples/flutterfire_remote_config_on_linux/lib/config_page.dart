import 'dart:async';
import 'dart:convert';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_remote_config/firebase_remote_config.dart';
import 'package:flutter/material.dart';

/// The page of the app: the values of the active template, the last fetch,
/// a "Fetch again" button and a log of realtime updates.
class ConfigPage extends StatefulWidget {
  const ConfigPage({super.key});

  @override
  State<ConfigPage> createState() => _ConfigPageState();
}

/// One line of the realtime log.
class _LogEntry {
  _LogEntry(this.text) : time = DateTime.now();

  final DateTime time;
  final String text;
}

class _ConfigPageState extends State<ConfigPage> {
  final FirebaseRemoteConfig _remoteConfig = FirebaseRemoteConfig.instance;
  final List<_LogEntry> _log = <_LogEntry>[];
  StreamSubscription<RemoteConfigUpdate>? _updates;
  bool _fetching = false;
  bool? _lastActivated;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_fetch());
    // Listening opens the realtime connection. A template published while the
    // app runs arrives here; activate() makes its values the active ones.
    _updates = _remoteConfig.onConfigUpdated.listen(
      (RemoteConfigUpdate update) async {
        final bool activated = await _remoteConfig.activate();
        if (!mounted) {
          return;
        }
        final List<String> keys = update.updatedKeys.toList()..sort();
        setState(() {
          _log.insert(
            0,
            _LogEntry('updated: ${keys.join(', ')} (activated: $activated)'),
          );
        });
      },
      onError: (Object error) {
        if (!mounted) {
          return;
        }
        setState(() => _log.insert(0, _LogEntry('error: ${_describe(error)}')));
      },
    );
  }

  @override
  void dispose() {
    unawaited(_updates?.cancel());
    super.dispose();
  }

  Future<void> _fetch() async {
    setState(() {
      _fetching = true;
      _error = null;
    });
    try {
      final bool activated = await _remoteConfig.fetchAndActivate();
      _lastActivated = activated;
    } on Object catch (error) {
      _error = _describe(error);
    }
    if (mounted) {
      setState(() => _fetching = false);
    }
  }

  static String _describe(Object error) {
    if (error is FirebaseException) {
      return '${error.code}: ${error.message}';
    }
    return '$error';
  }

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final String group = _remoteConfig.getString('ab_group');
    final bool newLayout = _remoteConfig.getBool('new_layout_enabled');
    final int maxItems = _remoteConfig.getInt('max_items').clamp(0, 12);
    final _Swatch swatch = _Swatch.parse(_remoteConfig.getString('theme_json'));
    return Scaffold(
      appBar: AppBar(
        title: const Text('Remote Config on Linux'),
        actions: <Widget>[
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton.icon(
              key: const ValueKey<String>('fetchButton'),
              onPressed: _fetching ? null : _fetch,
              icon: const Icon(Icons.refresh),
              label: const Text('Fetch again'),
            ),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          Text(
            _remoteConfig.getString('welcome_message'),
            key: const ValueKey<String>('welcomeMessage'),
            style: theme.textTheme.headlineSmall,
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              Chip(
                key: const ValueKey<String>('groupChip'),
                avatar: const Icon(Icons.call_split, size: 18),
                label: Text('Side $group of the percentile split'),
              ),
              Chip(
                avatar: CircleAvatar(backgroundColor: swatch.color),
                label: Text('theme_json: ${swatch.label}'),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _StatusLine(
            remoteConfig: _remoteConfig,
            fetching: _fetching,
            activated: _lastActivated,
            error: _error,
          ),
          const SizedBox(height: 16),
          Text('Values', style: theme.textTheme.titleMedium),
          _ValuesTable(remoteConfig: _remoteConfig),
          const SizedBox(height: 16),
          Text(
            newLayout
                ? 'Layout: new (grid of $maxItems)'
                : 'Layout: classic (list of $maxItems)',
            key: const ValueKey<String>('layoutLabel'),
            style: theme.textTheme.titleMedium,
          ),
          const SizedBox(height: 8),
          if (newLayout)
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                for (int i = 1; i <= maxItems; i++)
                  SizedBox(
                    width: 120,
                    height: 56,
                    child: Card(
                      color: swatch.color.withValues(alpha: 0.25),
                      child: Center(child: Text('Item $i')),
                    ),
                  ),
              ],
            )
          else
            Column(
              children: <Widget>[
                for (int i = 1; i <= maxItems; i++)
                  ListTile(
                    dense: true,
                    leading: Icon(Icons.circle, color: swatch.color, size: 12),
                    title: Text('Item $i'),
                  ),
              ],
            ),
          const SizedBox(height: 16),
          Text('Realtime updates', style: theme.textTheme.titleMedium),
          const SizedBox(height: 4),
          if (_log.isEmpty)
            const Text(
              'Listening; no update yet.',
              key: ValueKey<String>('realtimeEmpty'),
            )
          else
            for (final _LogEntry entry in _log)
              Text(
                '${_hms(entry.time)}  ${entry.text}',
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontFamily: 'monospace',
                ),
              ),
        ],
      ),
    );
  }
}

String _hms(DateTime time) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(time.hour)}:${two(time.minute)}:${two(time.second)}';
}

/// The last fetch status and time, and the result of the last call of this
/// page.
class _StatusLine extends StatelessWidget {
  const _StatusLine({
    required this.remoteConfig,
    required this.fetching,
    required this.activated,
    required this.error,
  });

  final FirebaseRemoteConfig remoteConfig;
  final bool fetching;
  final bool? activated;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final DateTime time = remoteConfig.lastFetchTime.toLocal();
    final String when = time.millisecondsSinceEpoch == 0
        ? 'never'
        : '${time.year}-${time.month.toString().padLeft(2, '0')}-'
              '${time.day.toString().padLeft(2, '0')} ${_hms(time)}';
    final String status = remoteConfig.lastFetchStatus.name;
    final String result = fetching
        ? 'fetching...'
        : error != null
        ? 'error: $error'
        : activated == null
        ? ''
        : 'fetchAndActivate: $activated';
    return Text(
      'lastFetchStatus: $status · lastFetchTime: $when'
      '${result.isEmpty ? '' : ' · $result'}',
      key: const ValueKey<String>('statusLine'),
      style: Theme.of(context).textTheme.bodySmall,
    );
  }
}

/// Every parameter of the app with its typed value and where it came from.
class _ValuesTable extends StatelessWidget {
  const _ValuesTable({required this.remoteConfig});

  final FirebaseRemoteConfig remoteConfig;

  @override
  Widget build(BuildContext context) {
    final List<(String, String)> rows = <(String, String)>[
      (
        'welcome_message',
        'getString: "${remoteConfig.getString('welcome_message')}"',
      ),
      (
        'new_layout_enabled',
        'getBool: ${remoteConfig.getBool('new_layout_enabled')}',
      ),
      ('max_items', 'getInt: ${remoteConfig.getInt('max_items')}'),
      (
        'theme_json',
        'getString, then jsonDecode: ${remoteConfig.getString('theme_json')}',
      ),
      ('ab_group', 'getString: "${remoteConfig.getString('ab_group')}"'),
    ];
    return Table(
      columnWidths: const <int, TableColumnWidth>{
        0: IntrinsicColumnWidth(),
        1: FlexColumnWidth(),
        2: IntrinsicColumnWidth(),
      },
      defaultVerticalAlignment: TableCellVerticalAlignment.middle,
      children: <TableRow>[
        for (final (String key, String value) in rows)
          TableRow(
            key: ValueKey<String>('row-$key'),
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.fromLTRB(0, 6, 16, 6),
                child: Text(
                  key,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              Text(value),
              Padding(
                padding: const EdgeInsets.only(left: 16),
                child: Text(
                  remoteConfig.getValue(key).source.name,
                  key: ValueKey<String>('source-$key'),
                ),
              ),
            ],
          ),
      ],
    );
  }
}

/// The colour and name of `theme_json`, or grey when it does not parse.
class _Swatch {
  const _Swatch(this.color, this.label);

  factory _Swatch.parse(String json) {
    try {
      final Object? decoded = jsonDecode(json);
      if (decoded is Map<String, dynamic>) {
        final String seed = '${decoded['seed']}';
        final int? rgb = int.tryParse(seed.replaceFirst('#', ''), radix: 16);
        if (rgb != null) {
          return _Swatch(Color(0xFF000000 | rgb), '${decoded['label']}');
        }
      }
    } on FormatException {
      // Falls through to the grey swatch.
    }
    return const _Swatch(Colors.grey, 'not valid JSON');
  }

  final Color color;
  final String label;
}
