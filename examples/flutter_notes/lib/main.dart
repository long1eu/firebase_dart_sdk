// A notes app on cloud_firestore_dart. See README.md.

import 'package:firebase_dart_flutter/firebase_dart_flutter.dart';
import 'package:firebase_dart_flutter/firestore.dart';
import 'package:flutter/material.dart';

import 'firestore_setup.dart';
import 'notes_page.dart';

Future<void> main() async {
  // The app identity, Auth, the SQLite cache in the application support
  // directory, disableNetwork/enableNetwork on pause and resume, and
  // terminate() when a desktop app quits.
  final FirebaseFlutter firebase = await FirebaseFlutter.initialize(options);
  final FirebaseFirestore firestore = firebase.firestore(
    settings: firestoreSettings(),
  );
  runApp(NotesApp(firestore: firestore));
}

class NotesApp extends StatelessWidget {
  const NotesApp({super.key, required this.firestore});

  final FirebaseFirestore firestore;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Notes',
      theme: ThemeData(colorSchemeSeed: Colors.indigo),
      darkTheme: ThemeData(
        colorSchemeSeed: Colors.indigo,
        brightness: Brightness.dark,
      ),
      home: NotesPage(firestore: firestore),
    );
  }
}
