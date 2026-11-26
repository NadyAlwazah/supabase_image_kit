import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_image_kit/src/file_pending_delete_store.dart';
import 'package:supabase_image_kit/src/pending_delete.dart';

// Runs against the real file system, so on Windows it checks that replacing an
// existing file (temp file + rename) really works there.
void main() {
  const a = PendingDelete(bucket: 'images', url: 'https://x/a.png');
  const b = PendingDelete(
    bucket: 'images',
    url: 'https://x/b.png',
    documentPath: 'users/1',
    field: 'avatarUrl',
  );

  late Directory dir;
  late FilePendingDeleteStore store;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('pending_store_test_');
    store = FilePendingDeleteStore(directory: dir);
  });

  tearDown(() async {
    if (await dir.exists()) await dir.delete(recursive: true);
  });

  test('no file yet: reads as empty', () async {
    expect(await store.load(), isEmpty);
  });

  test('save then load round trip', () async {
    await store.save([a, b]);

    expect(await store.load(), [a, b]);
  });

  test('saving again REPLACES the existing file and leaves no temp file',
      () async {
    await store.save([a]);
    await store.save([a, b]); // target already exists: rename must replace it
    await store.save([b]);

    expect(await store.load(), [b]);
    final names = dir.listSync().map((e) => e.uri.pathSegments.last).toList();
    expect(names.where((n) => n.endsWith('.tmp')), isEmpty);
  });

  test('a corrupt file reads as empty instead of throwing', () async {
    await File('${dir.path}/${store.fileName}').writeAsString('not json{');

    expect(await store.load(), isEmpty);
  });

  test('an unwritable location THROWS (so the queue can report it)', () async {
    final missing = Directory('${dir.path}/does_not_exist');

    expect(
      FilePendingDeleteStore(directory: missing).save([a]),
      throwsA(isA<FileSystemException>()),
    );
  });
}
