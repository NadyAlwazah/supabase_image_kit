/// No `dart:io` here (web): do not pre-check, let the request decide.
Future<bool> checkReachable(String? host) async => true;
