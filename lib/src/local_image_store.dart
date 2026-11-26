import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Copies [image] (usually a temp file from the picker) into the app's
/// documents directory so it survives cache cleanups.
Future<File> persistImage(File image, {String prefix = 'image'}) async {
  final dir = await getApplicationDocumentsDirectory();

  final ext = p.extension(image.path);

  final fileName = '${prefix}_${DateTime.now().millisecondsSinceEpoch}$ext';

  return image.copy(p.join(dir.path, fileName));
}

/// Deletes a local file if it exists. Never throws.
Future<void> deleteLocalImage(File image) async {
  try {
    if (await image.exists()) await image.delete();
  } catch (_) {}
}
