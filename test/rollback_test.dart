import 'dart:async';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart' show FirebaseException;
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_image_kit/supabase_image_kit.dart';

const _base = 'https://abc.supabase.co/storage/v1/object/public/images';

class FakeStorage extends SupabaseImageService {
  FakeStorage({this.failUpload = false, this.failDelete = false});

  final bool failUpload;
  bool failDelete; // mutable: simulate the connection coming back
  final deleted = <String>[];

  @override
  Future<ImageResult<String>> uploadImage({
    required File file,
    required String bucket,
    String? path,
    String folder = '',
    bool upsert = false,
  }) async =>
      failUpload
          ? const ImageErr(StorageFailure('denied'))
          : const ImageOk('$_base/new.png');

  @override
  Future<ImageResult<String>> uploadXFile({
    required XFile file,
    required String bucket,
    String? path,
    String folder = '',
    bool upsert = false,
  }) =>
      uploadImage(file: File(file.path), bucket: bucket);

  @override
  Future<ImageResult<void>> deleteImageByUrl({
    required String bucket,
    required String url,
  }) async {
    if (failDelete) return const ImageErr(NoInternetFailure());
    deleted.add(url);
    return const ImageOk<void>(null);
  }
}

class MemoryPendingStore implements PendingDeleteStore {
  List<PendingDelete> items = [];

  @override
  Future<List<PendingDelete>> load() async => List.of(items);

  @override
  Future<void> save(List<PendingDelete> i) async => items = List.of(i);
}

class FailingSaveStore implements PendingDeleteStore {
  @override
  Future<List<PendingDelete>> load() async => [];

  @override
  Future<void> save(List<PendingDelete> items) async =>
      throw Exception('disk full');
}

class FakeStore implements ImageDocumentStore, VerifiableDocumentStore {
  FakeStore({this.oldUrl, this.writeBehavior, this.verifyBehavior});

  String? oldUrl;
  Future<void> Function()? writeBehavior; // null = succeed

  /// What the *server* holds when asked. null = the same as [oldUrl].
  Future<String?> Function()? verifyBehavior;
  Object? removeError;
  Future<void> Function()? removeBehavior; // e.g. never completes
  var writes = 0;
  var verifyCalls = 0;
  var removed = false;

  @override
  Future<String?> readStringFieldFromServer(
    String documentPath,
    String field,
  ) async {
    verifyCalls++;
    return verifyBehavior != null ? await verifyBehavior!() : oldUrl;
  }

  @override
  Future<String?> readStringField(String documentPath, String field) async =>
      oldUrl;

  @override
  Future<void> mergeFields(
      String documentPath, Map<String, dynamic> data) async {
    writes++;
    await writeBehavior?.call();
  }

  @override
  Future<void> removeField(String documentPath, String field) async {
    await removeBehavior?.call();
    if (removeError != null) throw removeError!;
    removed = true;
  }
}

FirestoreImageService _service(
  FakeStorage s,
  FakeStore st, [
  MemoryPendingStore? pending,
]) =>
    FirestoreImageService(
      storage: s,
      store: st,
      orphanQueue: OrphanCleanupQueue(store: pending ?? MemoryPendingStore()),
      writeTimeout: const Duration(milliseconds: 50),
    );

Future<ImageResult<String>> _save(FirestoreImageService svc) =>
    svc.uploadAndSave(
      file: File('x.png'),
      bucket: 'images',
      documentPath: 'users/1',
    );

FirebaseException _denied() =>
    FirebaseException(plugin: 'cloud_firestore', code: 'permission-denied');

void main() {
  const oldUrl = '$_base/old.png';
  const newUrl = '$_base/new.png';

  test('success: saves and deletes the old image', () async {
    final storage = FakeStorage();
    final result = await _save(_service(storage, FakeStore(oldUrl: oldUrl)));

    expect(result.valueOrNull, newUrl);
    expect(storage.deleted, [oldUrl]);
  });

  test('Firestore error: new image is rolled back, old one kept', () async {
    final storage = FakeStorage();
    final store = FakeStore(
      oldUrl: oldUrl,
      writeBehavior: () async => throw FirebaseException(
          plugin: 'cloud_firestore', code: 'permission-denied'),
    );

    final failure = (await _save(_service(storage, store))).failureOrNull;

    expect(failure, isA<FirestoreFailure>());
    expect((failure as FirestoreFailure).code, 'permission-denied');
    expect(failure.orphanedImageUrl, isNull);
    expect(storage.deleted, [newUrl]); // only the new one
    expect(store.verifyCalls, 0); // definitive error: no need to ask
  });

  test('Firestore write hangs: nothing is deleted, image is queued', () async {
    final pending = MemoryPendingStore();
    final storage = FakeStorage();
    final store = FakeStore(
      oldUrl: oldUrl,
      writeBehavior: () => Completer<void>().future, // never completes
    );

    final failure =
        (await _save(_service(storage, store, pending))).failureOrNull;

    expect((failure as FirestoreFailure).code, 'timeout');
    expect(failure.uncertainImageUrl, newUrl);
    expect(failure.cleanupQueued, isTrue);
    expect(storage.deleted, isEmpty); // the write may still land: keep it
    // The new image and the old one: whichever the document ends up without.
    expect(pending.items.map((e) => e.url), [newUrl, oldUrl]);
    expect(pending.items.every((e) => e.notBefore != null), isTrue);
  });

  test('rollback fails: orphaned URL is reported', () async {
    final storage = FakeStorage(failDelete: true);
    final store = FakeStore(writeBehavior: () async => throw _denied());

    final failure = (await _save(_service(storage, store))).failureOrNull;

    expect((failure as FirestoreFailure).orphanedImageUrl, newUrl);
    expect(failure.cleanupQueued, isTrue);
  });

  test('upload fails: Firestore is never written', () async {
    final store = FakeStore();
    final result = await _save(_service(FakeStorage(failUpload: true), store));

    expect(result.failureOrNull, isA<StorageFailure>());
    expect(store.writes, 0);
  });

  group('unknown write outcome', () {
    FirebaseException unavailable() =>
        FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');

    test('server says the write WAS applied: image kept, success', () async {
      final storage = FakeStorage();
      final store = FakeStore(
        oldUrl: oldUrl,
        writeBehavior: () async => throw unavailable(),
        verifyBehavior: () async => newUrl, // document points to the new image
      );

      final result = await _save(_service(storage, store));

      expect(result.valueOrNull, newUrl);
      expect(storage.deleted, [oldUrl]); // new one is NOT deleted
      expect(store.verifyCalls, 1);
    });

    test('server shows the OLD value: still not deleted (write may land)',
        () async {
      final pending = MemoryPendingStore();
      final storage = FakeStorage();
      final store = FakeStore(
        oldUrl: oldUrl,
        writeBehavior: () async => throw unavailable(),
        verifyBehavior: () async => oldUrl, // one read is not proof
      );

      final failure =
          (await _save(_service(storage, store, pending))).failureOrNull;

      expect(failure, isA<FirestoreFailure>());
      expect((failure as FirestoreFailure).uncertainImageUrl, newUrl);
      expect(storage.deleted, isEmpty);
      expect(pending.items.map((e) => e.url), [newUrl, oldUrl]);
    });

    test('the write lands LATE: after the grace period the image is kept',
        () async {
      var now = DateTime(2026, 1, 1, 12);
      final pending = MemoryPendingStore();
      final storage = FakeStorage();
      final store = FakeStore(
        oldUrl: oldUrl,
        writeBehavior: () => Completer<void>().future, // times out
        verifyBehavior: () async => oldUrl, // read right after: old value
      );
      final svc = FirestoreImageService(
        storage: storage,
        store: store,
        orphanQueue: OrphanCleanupQueue(store: pending, clock: () => now),
        writeTimeout: const Duration(milliseconds: 50),
      );

      await _save(svc); // times out; the image is queued, nothing deleted
      expect(storage.deleted, isEmpty);

      // Inside the grace period: not even looked at.
      now = now.add(const Duration(minutes: 1));
      await svc.flushPendingDeletes();
      expect(storage.deleted, isEmpty);
      expect(pending.items, hasLength(2));

      // The original request reached Firestore in the meantime.
      store.verifyBehavior = () async => newUrl;
      now = now.add(const Duration(minutes: 5));
      await svc.flushPendingDeletes();

      // The document uses the new image; only the replaced one is deleted.
      expect(storage.deleted, [oldUrl]);
      expect(pending.items, isEmpty);
    });

    test('the write never lands: after the grace period the image is deleted',
        () async {
      var now = DateTime(2026, 1, 1, 12);
      final pending = MemoryPendingStore();
      final storage = FakeStorage();
      final store = FakeStore(
        oldUrl: oldUrl,
        writeBehavior: () => Completer<void>().future,
      );
      final svc = FirestoreImageService(
        storage: storage,
        store: store,
        orphanQueue: OrphanCleanupQueue(store: pending, clock: () => now),
        writeTimeout: const Duration(milliseconds: 50),
      );

      await _save(svc);
      now = now.add(const Duration(minutes: 5));
      await svc.flushPendingDeletes();

      expect(storage.deleted, [newUrl]);
      expect(pending.items, isEmpty);
    });

    test('server unreachable: nothing deleted, image queued for checking',
        () async {
      final pending = MemoryPendingStore();
      final storage = FakeStorage();
      final store = FakeStore(
        oldUrl: oldUrl,
        writeBehavior: () => Completer<void>().future, // hangs
        verifyBehavior: () async => throw unavailable(),
      );

      final failure =
          (await _save(_service(storage, store, pending))).failureOrNull;

      expect(failure, isA<FirestoreFailure>());
      expect((failure as FirestoreFailure).code, 'timeout');
      expect(failure.uncertainImageUrl, newUrl);
      expect(failure.orphanedImageUrl, isNull);
      expect(failure.cleanupQueued, isTrue);
      expect(storage.deleted, isEmpty); // neither the new nor the old one
      expect(pending.items, [
        const PendingDelete(
          bucket: 'images',
          url: newUrl,
          documentPath: 'users/1',
          field: 'imageUrl',
        ),
        const PendingDelete(
          bucket: 'images',
          url: oldUrl,
          documentPath: 'users/1',
          field: 'imageUrl',
        ),
      ]);
    });

    test('later flush keeps the image if the document points to it', () async {
      final pending = MemoryPendingStore()
        ..items = [
          const PendingDelete(
            bucket: 'images',
            url: newUrl,
            documentPath: 'users/1',
            field: 'imageUrl',
          ),
        ];
      final storage = FakeStorage();
      final svc = _service(storage, FakeStore(oldUrl: newUrl), pending);

      await svc.flushPendingDeletes();

      expect(storage.deleted, isEmpty); // in use: NOT deleted
      expect(pending.items, isEmpty); // and no longer queued
    });

    test('later flush deletes the image if the document does not use it',
        () async {
      final pending = MemoryPendingStore()
        ..items = [
          const PendingDelete(
            bucket: 'images',
            url: newUrl,
            documentPath: 'users/1',
            field: 'imageUrl',
          ),
        ];
      final storage = FakeStorage();
      final svc = _service(storage, FakeStore(oldUrl: oldUrl), pending);

      await svc.flushPendingDeletes();

      expect(storage.deleted, [newUrl]);
      expect(pending.items, isEmpty);
    });

    test('later flush keeps the entry while the server is unreachable',
        () async {
      final pending = MemoryPendingStore()
        ..items = [
          const PendingDelete(
            bucket: 'images',
            url: newUrl,
            documentPath: 'users/1',
            field: 'imageUrl',
          ),
        ];
      final storage = FakeStorage();
      final store = FakeStore(verifyBehavior: () async => throw unavailable());
      final svc = _service(storage, store, pending);

      await svc.flushPendingDeletes();

      expect(storage.deleted, isEmpty);
      expect(pending.items, hasLength(1));
    });
  });

  group('deleteAndClear', () {
    test('clears Firestore first, then deletes the image', () async {
      final storage = FakeStorage();
      final store = FakeStore(oldUrl: oldUrl);

      final result = await _service(storage, store)
          .deleteAndClear(bucket: 'images', documentPath: 'users/1');

      expect(result.isOk, isTrue);
      expect(store.removed, isTrue);
      expect(storage.deleted, [oldUrl]);
    });

    test('Firestore fails: image is NOT deleted', () async {
      final storage = FakeStorage();
      final store = FakeStore(oldUrl: oldUrl)
        ..removeError =
            FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');

      final result = await _service(storage, store)
          .deleteAndClear(bucket: 'images', documentPath: 'users/1');

      expect(result.failureOrNull, isA<FirestoreFailure>());
      expect(storage.deleted, isEmpty);
    });

    test('Supabase delete fails: orphaned URL is reported', () async {
      final result = await _service(
        FakeStorage(failDelete: true),
        FakeStore(oldUrl: oldUrl),
      ).deleteAndClear(bucket: 'images', documentPath: 'users/1');

      expect((result.failureOrNull as StorageFailure).orphanedImageUrl, oldUrl);
    });
  });

  group('unknown write outcome: queue cannot save', () {
    test('the failure says the image was NOT queued', () async {
      final storage = FakeStorage();
      final store = FakeStore(
        writeBehavior: () => Completer<void>().future, // hangs
        verifyBehavior: () async => throw Exception('server unreachable'),
      );
      final svc = FirestoreImageService(
        storage: storage,
        store: store,
        orphanQueue: OrphanCleanupQueue(store: FailingSaveStore()),
        writeTimeout: const Duration(milliseconds: 50),
      );

      final failure = (await _save(svc)).failureOrNull as FirestoreFailure;

      expect(failure.uncertainImageUrl, newUrl);
      expect(failure.cleanupQueued, isFalse); // keep the URL yourself
      expect(storage.deleted, isEmpty);
    });
  });

  group('deleteAndClear: unclear result', () {
    FirebaseException unavailable() =>
        FirebaseException(plugin: 'cloud_firestore', code: 'unavailable');

    test('server says the field is gone: the image is deleted', () async {
      final storage = FakeStorage();
      final store = FakeStore(
        oldUrl: oldUrl,
        verifyBehavior: () async => null, // field no longer there
      )..removeError = unavailable();

      final result = await _service(storage, store)
          .deleteAndClear(bucket: 'images', documentPath: 'users/1');

      expect(result.isOk, isTrue);
      expect(storage.deleted, [oldUrl]);
    });

    test('server says the field is still there: nothing is deleted', () async {
      final storage = FakeStorage();
      final store = FakeStore(oldUrl: oldUrl)..removeError = unavailable();

      final result = await _service(storage, store)
          .deleteAndClear(bucket: 'images', documentPath: 'users/1');

      expect(result.failureOrNull, isA<FirestoreFailure>());
      expect(storage.deleted, isEmpty);
    });

    test('server unreachable: image kept and queued for checking', () async {
      final pending = MemoryPendingStore();
      final storage = FakeStorage();
      final store = FakeStore(
        oldUrl: oldUrl,
        verifyBehavior: () async => throw unavailable(),
      )..removeError = unavailable();

      final result = await _service(storage, store, pending)
          .deleteAndClear(bucket: 'images', documentPath: 'users/1');

      final failure = result.failureOrNull as FirestoreFailure;
      expect(failure.uncertainImageUrl, oldUrl);
      expect(failure.cleanupQueued, isTrue);
      expect(storage.deleted, isEmpty);
      expect(pending.items, [
        const PendingDelete(
          bucket: 'images',
          url: oldUrl,
          documentPath: 'users/1',
          field: 'imageUrl',
        ),
      ]);
    });

    test('clear HANGS (real timeout), server says field is gone: deleted',
        () async {
      final storage = FakeStorage();
      final store = FakeStore(
        oldUrl: oldUrl,
        verifyBehavior: () async => null, // the clear was applied
      )..removeBehavior = () => Completer<void>().future; // never completes

      final result = await _service(storage, store)
          .deleteAndClear(bucket: 'images', documentPath: 'users/1');

      expect(result.isOk, isTrue);
      expect(storage.deleted, [oldUrl]);
    });

    test('clear HANGS (real timeout), server unreachable: kept and queued',
        () async {
      final pending = MemoryPendingStore();
      final storage = FakeStorage();
      final store = FakeStore(
        oldUrl: oldUrl,
        verifyBehavior: () async => throw Exception('unreachable'),
      )..removeBehavior = () => Completer<void>().future;

      final result = await _service(storage, store, pending)
          .deleteAndClear(bucket: 'images', documentPath: 'users/1');

      final failure = result.failureOrNull as FirestoreFailure;
      expect(failure.code, 'timeout');
      expect(failure.uncertainImageUrl, oldUrl);
      expect(storage.deleted, isEmpty);
      expect(pending.items.single.needsVerification, isTrue);
    });

    test('refused (permission-denied): no verification, nothing deleted',
        () async {
      final storage = FakeStorage();
      final store = FakeStore(oldUrl: oldUrl)
        ..removeError = FirebaseException(
          plugin: 'cloud_firestore',
          code: 'permission-denied',
        );

      final result = await _service(storage, store)
          .deleteAndClear(bucket: 'images', documentPath: 'users/1');

      expect(result.failureOrNull, isA<FirestoreFailure>());
      expect(store.verifyCalls, 0);
      expect(storage.deleted, isEmpty);
    });

    test('Supabase delete fails: failure says the image was queued', () async {
      final result = await _service(
        FakeStorage(failDelete: true),
        FakeStore(oldUrl: oldUrl),
      ).deleteAndClear(bucket: 'images', documentPath: 'users/1');

      expect((result.failureOrNull as StorageFailure).cleanupQueued, isTrue);
    });
  });

  group('orphan cleanup queue', () {
    test('failed rollback is queued, then deleted after the next success',
        () async {
      final pending = MemoryPendingStore();
      final storage = FakeStorage(failDelete: true);
      final failing = FakeStore(writeBehavior: () async => throw _denied());

      await _save(_service(storage, failing, pending));
      expect(
          pending.items, [const PendingDelete(bucket: 'images', url: newUrl)]);

      storage.failDelete = false; // connection is back
      final ok = await _save(_service(storage, FakeStore(), pending));

      expect(ok.isOk, isTrue);
      expect(storage.deleted, contains(newUrl)); // the orphan was removed
      expect(pending.items, isEmpty);
    });

    test('flush keeps entries while still offline', () async {
      final pending = MemoryPendingStore()
        ..items = [const PendingDelete(bucket: 'images', url: oldUrl)];
      final svc = _service(FakeStorage(failDelete: true), FakeStore(), pending);

      expect(await svc.flushPendingDeletes(), 0);
      expect(pending.items, hasLength(1));
    });

    test('deleteAndClear: leftover image is queued', () async {
      final pending = MemoryPendingStore();
      await _service(
        FakeStorage(failDelete: true),
        FakeStore(oldUrl: oldUrl),
        pending,
      ).deleteAndClear(bucket: 'images', documentPath: 'users/1');

      expect(
          pending.items, [const PendingDelete(bucket: 'images', url: oldUrl)]);
    });

    test('add reports whether the entry was really saved', () async {
      final ok = OrphanCleanupQueue(store: MemoryPendingStore());
      final broken = OrphanCleanupQueue(store: FailingSaveStore());

      expect(await ok.add(bucket: 'images', url: oldUrl), isTrue);
      expect(await broken.add(bucket: 'images', url: oldUrl), isFalse);
    });

    test('same URL is not queued twice', () async {
      final q = OrphanCleanupQueue(store: MemoryPendingStore());
      await q.add(bucket: 'images', url: oldUrl);
      await q.add(bucket: 'images', url: oldUrl);

      expect(await q.pending, hasLength(1));
    });
  });

  test('uploadXFileAndSave: same rollback as the File version', () async {
    final storage = FakeStorage();
    final store = FakeStore(
      oldUrl: oldUrl,
      writeBehavior: () async => throw _denied(),
    );

    final result = await _service(storage, store).uploadXFileAndSave(
      file: XFile('x.png'),
      bucket: 'images',
      documentPath: 'users/1',
    );

    expect(result.failureOrNull, isA<FirestoreFailure>());
    expect(storage.deleted, [newUrl]);
  });
}
