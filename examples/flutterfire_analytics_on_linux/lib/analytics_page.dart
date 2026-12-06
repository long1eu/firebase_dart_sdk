import 'package:flutter/material.dart';

import 'example_run.dart';
import 'recording_client.dart';

/// Shows the run: its id, the stream, and each request with its events and
/// Google's answer.
class AnalyticsPage extends StatelessWidget {
  const AnalyticsPage({required this.run, super.key});

  final ExampleRun run;

  @override
  Widget build(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Analytics on Linux')),
      body: ListenableBuilder(
        listenable: Listenable.merge(<Listenable>[
          run.status,
          run.warnings,
          run.client.requests,
        ]),
        builder: (BuildContext context, _) {
          final List<SentRequest> requests = run.client.requests.value;
          return ListView(
            padding: const EdgeInsets.all(16),
            children: <Widget>[
              Text('Run ${run.settings.runId}', style: text.headlineSmall),
              Text(
                'Stream ${run.settings.measurementId}, transport gtag (no secret)',
              ),
              const SizedBox(height: 8),
              _StatusChip(run: run),
              if (run.error != null)
                Text(run.error!, key: const ValueKey<String>('error')),
              for (final String w in run.warnings.value) Text('Warning: $w'),
              const SizedBox(height: 16),
              Text('Requests sent', style: text.titleMedium),
              if (requests.isEmpty) const Text('none yet'),
              for (final SentRequest r in requests) _RequestCard(request: r),
            ],
          );
        },
      ),
    );
  }
}

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.run});

  final ExampleRun run;

  @override
  Widget build(BuildContext context) {
    final (String label, IconData icon) = switch (run.status.value) {
      RunStatus.sending => ('Sending...', Icons.hourglass_top),
      RunStatus.sent => ('Sent: every request accepted', Icons.check_circle),
      RunStatus.failed => ('Failed', Icons.error),
    };
    return Align(
      alignment: Alignment.centerLeft,
      child: Chip(
        key: const ValueKey<String>('status'),
        avatar: Icon(icon),
        label: Text(label),
      ),
    );
  }
}

class _RequestCard extends StatelessWidget {
  const _RequestCard({required this.request});

  final SentRequest request;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              'POST ${request.endpoint}: '
              '${request.statusCode ?? request.error}',
              style: Theme.of(context).textTheme.titleSmall,
            ),
            for (final SentEvent e in request.events)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '${e.name}  ${_describe(e.parameters)}'
                  '${e.userProperties.isEmpty ? '' : '  user: ${_describe(e.userProperties)}'}',
                ),
              ),
          ],
        ),
      ),
    );
  }

  static String _describe(Map<String, String> values) => values.entries
      .map((MapEntry<String, String> e) => '${e.key}=${e.value}')
      .join(', ');
}
