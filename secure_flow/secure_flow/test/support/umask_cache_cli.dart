// Run by discovery_test.dart as a process of its own, under `umask 000` or `umask 002`: writes the
// cache file at the path given (whose directory is missing, so the write creates it), makes a new
// private file next to it, and prints the modes it finds as JSON.

import 'dart:convert';
import 'dart:io';

import 'package:secure_flow/secure_flow.dart';
import 'package:secure_flow/src/oidc_file_store_io.dart' show createPrivateFile;

Future<void> main(List<String> arguments) async {
  final String path = arguments.single;
  final Uri issuer = Uri.parse('https://accounts.example.com');
  await FileOidcConfigurationCache(path).write(
    OidcCacheEntry(
      issuer: issuer,
      document: jsonEncode(<String, Object?>{'issuer': issuer.toString()}),
      receivedAt: DateTime.utc(2026, 11, 29),
      headers: const <String, String>{},
    ),
  );
  final File created = await createPrivateFile('$path.other');
  final File plain = File('$path.plain')..createSync();
  stdout.writeln(
    jsonEncode(<String, int>{
      'directory': File(path).parent.statSync().mode & 0x1ff,
      'cache': File(path).statSync().mode & 0x1ff,
      'created': created.statSync().mode & 0x1ff,
      'createdLength': created.lengthSync(),
      'createdDirectory': created.parent.statSync().mode & 0x1ff,
      'plain': plain.statSync().mode & 0x1ff,
    }),
  );
  created.parent.deleteSync(recursive: true);
  plain.deleteSync();
}
