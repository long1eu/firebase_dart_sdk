// Retained heap of the 100k answer, by stage and by class. Run on the VM (JIT) with the service on:
//   dart run --enable-vm-service=0 bin/heap_100k.dart ../build/dataset_flat_100k_100000.json
import 'dart:convert';
import 'dart:developer' as dev;
import 'dart:io';
import 'dart:isolate' as iso;

import 'package:firebase_database_dart/src/core/snap/node.dart';
import 'package:firebase_database_dart/src/core/snap/node_from_json.dart';
import 'package:vm_service/vm_service.dart';
import 'package:vm_service/vm_service_io.dart';

Future<void> main(List<String> args) async {
  final dev.ServiceProtocolInfo info = await dev.Service.getInfo();
  final Uri ws = info.serverWebSocketUri!;
  final VmService service = await vmServiceConnectUri('$ws');
  final String isolate = dev.Service.getIsolateId(iso.Isolate.current)!;

  Future<Map<String, int>> profile(String label, int base) async {
    final AllocationProfile p = await service.getAllocationProfile(
      isolate,
      gc: true,
    );
    final Map<String, int> by = <String, int>{};
    int total = 0;
    for (final ClassHeapStats m in p.members!) {
      final int b = m.bytesCurrent ?? 0;
      total += b;
      if (b > 0) {
        by[m.classRef!.name!] = (by[m.classRef!.name!] ?? 0) + b;
      }
    }
    stdout.writeln(
      '$label: heap ${(total / 1048576).toStringAsFixed(1)} MB '
      '(+${((total - base) / 1048576).toStringAsFixed(1)} MB over the start)',
    );
    by['#total'] = total;
    return by;
  }

  void top(Map<String, int> now, Map<String, int> before) {
    final List<MapEntry<String, int>> d =
        <MapEntry<String, int>>[
          for (final MapEntry<String, int> e in now.entries)
            if (e.key != '#total')
              MapEntry<String, int>(e.key, e.value - (before[e.key] ?? 0)),
        ]..sort(
          (MapEntry<String, int> a, MapEntry<String, int> b) =>
              b.value.compareTo(a.value),
        );
    for (final MapEntry<String, int> e in d.take(9)) {
      stdout.writeln(
        '    ${e.key.padRight(34)} ${(e.value / 1048576).toStringAsFixed(1).padLeft(7)} MB',
      );
    }
  }

  final Map<String, int> p0 = await profile('start', 0);
  final int base = p0['#total']!;
  String? text = '{"d":${File(args[0]).readAsStringSync()}}';
  final Map<String, int> p1 = await profile('message text held', base);
  top(p1, p0);
  Object? decoded = jsonDecode(text);
  text = null;
  final Map<String, int> p2 = await profile(
    'decoded JSON held (text dropped)',
    base,
  );
  top(p2, p0);
  final Node node = nodeFromJson((decoded! as Map<String, Object?>)['d']);
  decoded = null;
  final Map<String, int> p3 = await profile('node held (JSON dropped)', base);
  top(p3, p0);
  final Object? value = node.value;
  final Map<String, int> p4 = await profile('node + value() held', base);
  top(p4, p3);
  stdout.writeln(
    '${node.numChildren} ${(value! as Map<Object?, Object?>).length}',
  );
  await service.dispose();
  exit(0);
}
