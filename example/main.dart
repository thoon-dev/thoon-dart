import 'dart:io';

import 'package:thoon/thoon.dart';

Future<void> main() async {
  final client = ThoonClient(const ThoonOptions(
    org: 'acme',
    project: 'desktop',
    channel: 'stable',
    currentVersion: '1.0.0',
  ));
  try {
    stdout.writeln('Generic feed: ${client.urls().genericJson}');
    stdout.writeln('Appcast URL: ${client.appcastUrl()}');
  } finally {
    client.close();
  }
}
