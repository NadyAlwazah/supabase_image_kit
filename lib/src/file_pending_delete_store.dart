import 'dart:convert';
import 'dart:developer';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'pending_delete.dart';

/// Keeps the list in a small JSON file in the app's support directory,
/// so it survives app restarts.
///
/// Native only (uses `dart:io` and `path_provider`). Internal: not exported
/// from the package.
///
/// - A missing file, or one that is not valid JSON, reads as an empty list.
/// - Real I/O problems (disk error, no permission) are **thrown**, so the
///   queue never overwrites a list it could not read and never pretends that
///   an entry was saved.
/// - Writes go to a temporary file first, then replace the real one, so a
///   crash mid-write cannot leave a half-written list.
class FilePendingDeleteStore implements PendingDeleteStore {
  /// Uses [fileName] inside [directory], or inside the application support
  /// directory when [directory] is omitted (what you want in an app).
  FilePendingDeleteStore({
    this.fileName = 'supabase_image_kit_pending.json',
    this.directory,
  });

  /// Name of the JSON file.
  final String fileName;

  /// Where the file lives; `null` = the application support directory.
  final Directory? directory;

  Future<File> _file() async {
    final dir = directory ?? await getApplicationSupportDirectory();
    return File(p.join(dir.path, fileName));
  }

  @override
  Future<List<PendingDelete>> load() async {
    final file = await _file();
    if (!await file.exists()) return [];
    final text = await file.readAsString();

    try {
      final data = jsonDecode(text) as List;
      return [
        for (final e in data)
          PendingDelete.fromJson(Map<String, dynamic>.from(e as Map)),
      ];
    } catch (e) {
      log('Pending-delete file is corrupt, starting empty: $e');
      return [];
    }
  }

  @override
  Future<void> save(List<PendingDelete> items) async {
    final file = await _file();
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(
      jsonEncode([for (final i in items) i.toJson()]),
      flush: true,
    );
    await temp.rename(file.path);
  }
}
