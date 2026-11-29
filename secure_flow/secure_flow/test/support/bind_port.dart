// Run by abandoned_port_test.dart as a process of its own, standing in for another program on the
// machine: tries a bind of <address> <port> and prints BOUND or TAKEN. With a third argument
// `shared` it binds as the loopback server does (`shared: true`), which must change nothing for
// another process.

import 'dart:io';

Future<void> main(List<String> arguments) async {
  final InternetAddress address = InternetAddress(arguments[0]);
  try {
    final ServerSocket socket = await ServerSocket.bind(
      address,
      int.parse(arguments[1]),
      v6Only: address.type == InternetAddressType.IPv6,
      shared: arguments.length > 2 && arguments[2] == 'shared',
    );
    stdout.writeln('BOUND');
    await socket.close();
  } on SocketException catch (e) {
    stdout.writeln('TAKEN ${e.osError?.message ?? e.message}');
  }
}
