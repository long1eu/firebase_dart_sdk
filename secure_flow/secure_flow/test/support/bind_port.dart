// Run by abandoned_port_test.dart as a process of its own, standing in for another program on the
// machine: tries a plain bind of <address> <port> and prints BOUND or TAKEN.

import 'dart:io';

Future<void> main(List<String> arguments) async {
  final InternetAddress address = InternetAddress(arguments[0]);
  try {
    final ServerSocket socket = await ServerSocket.bind(
      address,
      int.parse(arguments[1]),
      v6Only: address.type == InternetAddressType.IPv6,
    );
    stdout.writeln('BOUND');
    await socket.close();
  } on SocketException catch (e) {
    stdout.writeln('TAKEN ${e.osError?.message ?? e.message}');
  }
}
