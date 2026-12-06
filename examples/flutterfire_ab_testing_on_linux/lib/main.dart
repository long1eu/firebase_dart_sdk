import 'dart:io';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;

import 'ab_run.dart';
import 'recording_client.dart';
import 'settings.dart';

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final Settings settings = Settings.parse(args);
  final AbRun run = await AbRun.start(
    settings: settings,
    client: RecordingClient(http.Client()),
  );
  runApp(AbTestingOnLinuxApp(run: run));
  await run.run();
  if (settings.exitWhenDone) {
    exit(await run.finish());
  }
}

class AbTestingOnLinuxApp extends StatelessWidget {
  const AbTestingOnLinuxApp({required this.run, super.key});

  final AbRun run;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'A/B Testing on Linux',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: Colors.indigo),
      // Follows the system setting (themeMode defaults to ThemeMode.system).
      darkTheme: ThemeData(
        colorSchemeSeed: Colors.indigo,
        brightness: Brightness.dark,
      ),
      home: AbPage(run: run),
    );
  }
}

/// Shows the run: the variant and where it came from, the experiments handed
/// to Analytics, and each request with its answer.
class AbPage extends StatelessWidget {
  const AbPage({required this.run, super.key});

  final AbRun run;

  @override
  Widget build(BuildContext context) {
    final TextTheme text = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('A/B Testing on Linux')),
      body: ListenableBuilder(
        listenable: Listenable.merge(<Listenable>[
          run.status,
          run.warnings,
          run.client.requests,
        ]),
        builder: (BuildContext context, _) {
          final List<SentRequest> requests = run.client.requests.value;
          final String state = switch (run.status.value) {
            RunStatus.running => 'Running...',
            RunStatus.done => 'Done: in the experiment, every request accepted',
            RunStatus.failed => 'Failed',
          };
          return ListView(
            padding: const EdgeInsets.all(16),
            children: <Widget>[
              Text('Run ${run.settings.runId}', style: text.headlineSmall),
              Text(state, key: const ValueKey<String>('status')),
              if (run.error != null)
                Text(run.error!, key: const ValueKey<String>('error')),
              for (final String w in run.warnings.value) Text('Warning: $w'),
              const SizedBox(height: 16),
              Text(
                'Variant: ${run.variant} (${run.variantSource})',
                key: const ValueKey<String>('variant'),
                style: text.titleLarge,
              ),
              Text(
                'Experiments: ${run.connector?.experiments ?? const <String, String?>{}}',
              ),
              Text(
                'Goal: ${run.goalLogged ? 'logged' : 'not drawn'}'
                '${run.goalRate == null ? '' : ' (rate ${run.goalRate})'}',
              ),
              const SizedBox(height: 16),
              Text('Requests', style: text.titleMedium),
              for (final SentRequest r in requests)
                Text(
                  'POST ${r.endpoint}: ${r.statusCode ?? r.error}'
                  '${r.isAnalytics ? ' ${r.events.map((SentEvent e) => e.name).join(', ')}' : ''}',
                ),
            ],
          );
        },
      ),
    );
  }
}
