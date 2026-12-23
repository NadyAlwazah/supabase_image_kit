import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_image_kit/supabase_image_kit.dart';

const _base = 'https://abc.supabase.co/storage/v1/object/public/images';
const _old = '$_base/old.png';

/// Gives every upload its own URL and records what gets deleted.
class CountingStorage extends SupabaseImageService {
  var _uploads = 0;
  final deleted = <String>[];

  @override
  Future<ImageResult<String>> uploadImage({
    required File file,
    required String bucket,
    String? path,
    String folder = '',
    bool upsert = false,
  }) async =>
      ImageOk('$_base/new${++_uploads}.png');

  @override
  Future<ImageResult<void>> deleteImageByUrl({
    required String bucket,
    required String url,
  }) async {
    deleted.add(url);
    return const ImageOk<void>(null);
  }
}

/// One document field, changed atomically like a Firestore transaction.
class AtomicFakeStore implements ImageDocumentStore, AtomicImageDocumentStore {
  String? value = _old;
  bool hangAfterRead = false;

  @override
  Future<String?> readStringField(String documentPath, String field) async =>
      value;

  @override
  Future<void> mergeFields(String documentPath, Map<String, dynamic> data) =>
      mergeFieldsAndReadPrevious(documentPath, data, 'imageUrl');

  @override
  Future<void> removeField(String documentPath, String field) =>
      removeFieldAndReadPrevious(documentPath, field);

  @override
  Future<String?> mergeFieldsAndReadPrevious(
    String documentPath,
    Map<String, dynamic> data,
    String field, {
    void Function(String? previous)? onRead,
  }) async {
    final previous = value;
    onRead?.call(previous);
    if (hangAfterRead) await Completer<void>().future;
    value = data[field] as String;
    return previous;
  }

  @override
  Future<String?> removeFieldAndReadPrevious(
    String documentPath,
    String field, {
    void Function(String? previous)? onRead,
  }) async {
    final previous = value;
    onRead?.call(previous);
    value = null;
    return previous;
  }
}

void main() {
  late CountingStorage storage;
  late AtomicFakeStore store;
  late MemoryPendingDeleteStore pending;
  late FirestoreImageService service;

  setUp(() {
    storage = CountingStorage();
    store = AtomicFakeStore();
    pending = MemoryPendingDeleteStore();
    service = FirestoreImageService(
      storage: storage,
      store: store,
      orphanQueue: OrphanCleanupQueue(store: pending),
      writeTimeout: const Duration(milliseconds: 50),
    );
  });

  Future<ImageResult<String>> save() => service.uploadAndSave(
        file: File('x.png'),
        bucket: 'images',
        documentPath: 'users/1',
      );

  test('two concurrent uploads leave no orphan', () async {
    final results = await Future.wait([save(), save()]);

    expect(results.every((r) => r.isOk), isTrue);
    final uploaded = results.map((r) => r.valueOrNull!).toSet();
    final loser = uploaded.difference({store.value}).single;
    expect(storage.deleted, unorderedEquals([_old, loser]));
  });

  test('upload racing deleteAndClear leaves no orphan', () async {
    final upload = save();
    final clear = service.deleteAndClear(
      bucket: 'images',
      documentPath: 'users/1',
    );
    final url = (await upload).valueOrNull!;
    await clear;

    // Whatever the order, every file is either referenced or deleted.
    expect(storage.deleted, contains(_old));
    expect(store.value == url || storage.deleted.contains(url), isTrue);
  });

  test('unsettled write: old and new images are both queued', () async {
    store.hangAfterRead = true;

    final result = await save();

    expect(result.isOk, isFalse);
    expect(storage.deleted, isEmpty);
    final queued = await pending.load();
    expect(queued.map((e) => e.url), containsAll([_old, '$_base/new1.png']));
    expect(queued.every((e) => e.notBefore != null), isTrue);
  });
}
