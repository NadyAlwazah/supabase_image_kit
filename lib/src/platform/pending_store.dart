// Platform seam: the default place where pending deletes are persisted.
//
// - With `dart:io`: a JSON file in the app support directory.
// - Without it (web, later): in memory for now. A persistent web store
//   (shared_preferences / localStorage) only needs to be added to
//   `pending_store_stub.dart`.
export 'pending_store_stub.dart' if (dart.library.io) 'pending_store_io.dart';
