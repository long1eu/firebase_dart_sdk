import 'package:flutter/widgets.dart';

/// The tests live in `integration_test/`; this page only gives them a Flutter web app to run in.
void main() {
  runApp(
    const Directionality(
      textDirection: TextDirection.ltr,
      child: Center(child: Text('Run integration_test/provider_test.dart')),
    ),
  );
}
