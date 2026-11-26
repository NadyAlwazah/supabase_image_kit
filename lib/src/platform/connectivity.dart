// Platform seam: picks the implementation at compile time.
//
// - With `dart:io` (Android, iOS, desktop): a DNS lookup of the Supabase host.
// - Without it (web, later): always "reachable"; the request itself fails if
//   the device is offline.
export 'connectivity_stub.dart' if (dart.library.io) 'connectivity_io.dart';
