import 'dart:async';
import 'dart:developer';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:image_picker/image_picker.dart';

import 'document_store.dart';
import 'failure.dart';
import 'image_picker_helper.dart';
import 'orphan_cleanup_queue.dart';
import 'result.dart';
import 'supabase_image_service.dart';

/// Firestore errors that mean "the server refused the write", so it was
/// certainly not applied. Anything else (timeout, `unavailable`, lost
/// connection...) may have been applied even though the call failed.
const _definitiveFirestoreCodes = {
  'permission-denied',
  'unauthenticated',
  'invalid-argument',
  'not-found',
  'already-exists',
  'failed-precondition',
  'out-of-range',
  'unimplemented',
  'resource-exhausted',
};

bool _isDefinitiveFailure(Object e) =>
    e is FirebaseException && _definitiveFirestoreCodes.contains(e.code);

/// Stores the image in a Supabase [bucket] and its URL in a Firestore
/// document at [documentPath] — both chosen by the developer.
class FirestoreImageService {
  FirestoreImageService({
    SupabaseImageService? storage,
    FirebaseFirestore? firestore,
    ImageDocumentStore? store,
    OrphanCleanupQueue? orphanQueue,
    this.writeTimeout = const Duration(seconds: 15),
    this.unsettledGracePeriod = const Duration(minutes: 2),
  })  : _storage = storage ?? SupabaseImageService(),
        _store = store ?? FirestoreDocumentStore(firestore),
        _orphans = orphanQueue ?? OrphanCleanupQueue();

  final SupabaseImageService _storage;
  final ImageDocumentStore _store;
  final OrphanCleanupQueue _orphans;

  /// Deletes images left over by earlier failed operations (queued while
  /// offline). Runs automatically after every successful operation; call it
  /// yourself (e.g. at app start) if you want. Returns how many entries were
  /// cleared from the queue.
  ///
  /// An image whose Firestore write had an unknown outcome is only deleted if
  /// the document does not point to it.
  Future<int> flushPendingDeletes() =>
      _orphans.flush(_storage, documents: _store);

  // Cleanup after a successful operation must not make the caller wait long.
  // It keeps running in the background if it takes more than a few seconds.
  Future<void> _flushWithoutBlocking() => flushPendingDeletes()
      .timeout(const Duration(seconds: 5), onTimeout: () => 0)
      .then<void>((_) {}, onError: (Object _) {});

  /// How long an image whose write is **not settled** is left alone before the
  /// cleanup may judge it.
  ///
  /// `Future.timeout` does not cancel the Firestore request: after a timeout
  /// the write may still reach the server, so a single read that shows the old
  /// value is not proof that it never will. Such an image is only deleted when
  /// this period has passed *and* the document still does not point to it.
  final Duration unsettledGracePeriod;

  /// How long to wait for Firestore to confirm a write.
  ///
  /// Offline, Firestore queues the write and its Future never completes
  /// (it neither succeeds nor throws). Without this timeout the rollback
  /// would never be reported. On timeout the server is asked whether the
  /// write was applied; nothing is deleted until that is settled.
  final Duration writeTimeout;

  /// Uploads [file] to Supabase [bucket] and writes the public URL into
  /// the document at [documentPath] (e.g. `users/abc123`) under [field].
  ///
  /// - Other fields of the document are preserved (merge write); the
  ///   document is created if it doesn't exist.
  /// - [extraData] is written in the same operation (name, price, ...).
  /// - If the document already had an image URL in [field], that old image
  ///   is deleted from Supabase after the new one is saved
  ///   (disable with [deleteOldImage]).
  /// - If Firestore refuses the write, the freshly uploaded image is removed
  ///   from Supabase and the old image is left untouched. If that rollback
  ///   also fails, the returned [FirestoreFailure.orphanedImageUrl] tells you
  ///   which file to clean up later.
  /// - If the write fails in a way that does not tell whether it was applied
  ///   (timeout, lost connection), the server is asked. If the document
  ///   already points to the new image the call succeeds. Otherwise nothing is
  ///   deleted yet, because the request may still reach Firestore: the image is
  ///   kept, queued, and judged after [unsettledGracePeriod]
  ///   ([FirestoreFailure.uncertainImageUrl]).
  Future<ImageResult<String>> uploadAndSave({
    required File file,
    required String bucket,
    required String documentPath,
    String field = 'imageUrl',
    String folder = '',
    Map<String, dynamic>? extraData,
    bool deleteOldImage = true,
  }) =>
      _uploadAndSave(
        upload: () => _storage.uploadImage(
          file: file,
          bucket: bucket,
          folder: folder,
        ),
        bucket: bucket,
        documentPath: documentPath,
        field: field,
        extraData: extraData,
        deleteOldImage: deleteOldImage,
      );

  /// Same as [uploadAndSave] but takes an [XFile] (what `image_picker`
  /// returns), which does not need a `dart:io` file. The image is read as
  /// bytes.
  Future<ImageResult<String>> uploadXFileAndSave({
    required XFile file,
    required String bucket,
    required String documentPath,
    String field = 'imageUrl',
    String folder = '',
    Map<String, dynamic>? extraData,
    bool deleteOldImage = true,
  }) =>
      _uploadAndSave(
        upload: () => _storage.uploadXFile(
          file: file,
          bucket: bucket,
          folder: folder,
        ),
        bucket: bucket,
        documentPath: documentPath,
        field: field,
        extraData: extraData,
        deleteOldImage: deleteOldImage,
      );

  // Shared flow behind [uploadAndSave] and [uploadXFileAndSave].
  Future<ImageResult<String>> _uploadAndSave({
    required Future<ImageResult<String>> Function() upload,
    required String bucket,
    required String documentPath,
    required String field,
    required Map<String, dynamic>? extraData,
    required bool deleteOldImage,
  }) async {
    // 1) Remember the old URL (if any).
    String? oldUrl;
    if (deleteOldImage) {
      try {
        oldUrl = await _store
            .readStringField(documentPath, field)
            .timeout(writeTimeout);
      } on FirebaseException catch (e) {
        return ImageErr(FirestoreFailure(e.message ?? e.code, code: e.code));
      } on TimeoutException {
        return const ImageErr(
          FirestoreFailure('Firestore read timed out', code: 'timeout'),
        );
      } catch (e) {
        return ImageErr(UnknownFailure(e.toString()));
      }
    }

    // 2) Upload to Supabase.
    final uploaded = await upload();
    final url = uploaded.valueOrNull;
    if (url == null) return uploaded;

    // 3) Save the URL (+ extra data) in Firestore. When the store can, the
    //    old URL is read again in the same transaction, so a concurrent upload
    //    cannot slip in between.
    try {
      final data = <String, dynamic>{...?extraData, field: url};
      final store = _store;
      if (deleteOldImage && store is AtomicImageDocumentStore) {
        await (store as AtomicImageDocumentStore)
            .mergeFieldsAndReadPrevious(
              documentPath,
              data,
              field,
              onRead: (previous) => oldUrl = previous,
            )
            .timeout(writeTimeout);
      } else {
        await store.mergeFields(documentPath, data).timeout(writeTimeout);
      }
    } catch (e) {
      // The write failed. Only an explicit refusal proves it did not happen.
      // Anything else (timeout, `unavailable`, lost connection) may still be
      // applied: the request is not cancelled, and its reply may just have
      // been lost.
      final definitive = _isDefinitiveFailure(e);
      final holds =
          definitive ? false : await _fieldHolds(documentPath, field, url);

      if (holds == true) {
        // A read from the server shows the new URL: the write did go through.
        log('Firestore write confirmed by the server despite: $e');
      } else if (!definitive) {
        // Not settled. A read that shows the OLD value now is not conclusive
        // (the write may still land), so nothing is deleted yet. The image is
        // queued and judged after a grace period.
        log('Firestore write not settled, image kept: $url; '
            'it will be checked after $unsettledGracePeriod');
        final queued = await _orphans.add(
          bucket: bucket,
          url: url,
          documentPath: documentPath,
          field: field,
          delay: unsettledGracePeriod,
        );
        // If the write does land, the old image becomes an orphan. Queue it
        // too: it is only deleted if the document no longer points to it.
        final previous = oldUrl;
        if (previous != null && previous != url) {
          await _orphans.add(
            bucket: bucket,
            url: previous,
            documentPath: documentPath,
            field: field,
            delay: unsettledGracePeriod,
          );
        }
        return ImageErr(_toFirestoreFailure(
          e,
          uncertainImageUrl: url,
          cleanupQueued: queued,
        ));
      } else {
        // Refused by the server: it certainly did not happen. Roll back now.
        final rollback =
            await _storage.deleteImageByUrl(bucket: bucket, url: url);
        final orphan = rollback.isOk ? null : url;
        var queued = false;
        if (orphan != null) {
          log('Rollback failed, orphaned image: $url '
              '(${rollback.failureOrNull?.message}); queued for later cleanup');
          queued = await _orphans.add(bucket: bucket, url: url);
        }
        return ImageErr(_toFirestoreFailure(
          e,
          orphanedImageUrl: orphan,
          cleanupQueued: queued,
        ));
      }
    }

    // 4) Clean up the previous image (best effort).
    final previous = oldUrl;
    if (previous != null && previous != url) {
      final cleanup = await _storage.deleteImageByUrl(
        bucket: bucket,
        url: previous,
      );
      if (!cleanup.isOk) {
        log('Could not delete old image $previous: '
            '${cleanup.failureOrNull?.message}; queued for later cleanup');
        await _orphans.add(bucket: bucket, url: previous);
      }
    }

    await _flushWithoutBlocking();
    return ImageOk(url);
  }

  /// Asks the server whether [field] currently holds [url]: `true` / `false`,
  /// or `null` if the server could not be reached in time.
  Future<bool?> _fieldHolds(
    String documentPath,
    String field,
    String url,
  ) async {
    try {
      final current = await readFieldForVerification(
        _store,
        documentPath,
        field,
      ).timeout(writeTimeout);
      return current == url;
    } catch (_) {
      return null;
    }
  }

  ImageKitFailure _toFirestoreFailure(
    Object e, {
    String? orphanedImageUrl,
    String? uncertainImageUrl,
    bool cleanupQueued = false,
  }) {
    if (e is TimeoutException) {
      return FirestoreFailure(
        'Firestore operation timed out',
        code: 'timeout',
        orphanedImageUrl: orphanedImageUrl,
        uncertainImageUrl: uncertainImageUrl,
        cleanupQueued: cleanupQueued,
      );
    }
    if (e is FirebaseException) {
      return FirestoreFailure(
        e.message ?? e.code,
        code: e.code,
        orphanedImageUrl: orphanedImageUrl,
        uncertainImageUrl: uncertainImageUrl,
        cleanupQueued: cleanupQueued,
      );
    }
    return FirestoreFailure(
      e.toString(),
      orphanedImageUrl: orphanedImageUrl,
      uncertainImageUrl: uncertainImageUrl,
      cleanupQueued: cleanupQueued,
    );
  }

  /// Pick an image from [source], then [uploadAndSave] it.
  ///
  /// Returns [CancelledFailure] if the user closed the picker.
  Future<ImageResult<String>> pickUploadAndSave({
    required ImageSource source,
    required String bucket,
    required String documentPath,
    String field = 'imageUrl',
    String folder = '',
    Map<String, dynamic>? extraData,
    bool deleteOldImage = true,
    int imageQuality = 85,
    double? maxWidth,
    double? maxHeight,
  }) async {
    try {
      final picked = await pickXFile(
        source,
        imageQuality: imageQuality,
        maxWidth: maxWidth,
        maxHeight: maxHeight,
      );
      if (picked == null) return const ImageErr(CancelledFailure());

      // No file system on web: send the bytes. Native keeps the File path.
      if (kIsWeb) {
        return await uploadXFileAndSave(
          file: picked,
          bucket: bucket,
          documentPath: documentPath,
          field: field,
          folder: folder,
          extraData: extraData,
          deleteOldImage: deleteOldImage,
        );
      }
      return await uploadAndSave(
        file: File(picked.path),
        bucket: bucket,
        documentPath: documentPath,
        field: field,
        folder: folder,
        extraData: extraData,
        deleteOldImage: deleteOldImage,
      );
    } catch (e) {
      return ImageErr(UnknownFailure(e.toString()));
    }
  }

  /// Removes the image reference from the document, then deletes the image
  /// from Supabase.
  ///
  /// The order matters: Firestore is cleared first so the document never
  /// points to a deleted file.
  ///
  /// - If clearing Firestore is **refused**, nothing is deleted.
  /// - If its result is **unclear** (timeout, lost connection), the server is
  ///   asked: field gone -> the image is deleted; field still there -> nothing
  ///   is deleted; server unreachable -> the image is kept and checked later
  ///   ([FirestoreFailure.uncertainImageUrl]).
  /// - If the Supabase delete fails, [StorageFailure.orphanedImageUrl] tells
  ///   you which file is left over, and it is queued for automatic cleanup.
  Future<ImageResult<void>> deleteAndClear({
    required String bucket,
    required String documentPath,
    String field = 'imageUrl',
  }) async {
    String? current;
    try {
      current = await _store
          .readStringField(documentPath, field)
          .timeout(writeTimeout);
    } catch (e) {
      return ImageErr(_failureOf(e));
    }

    try {
      final store = _store;
      if (store is AtomicImageDocumentStore) {
        // Delete exactly what was removed, not what was read earlier.
        await (store as AtomicImageDocumentStore)
            .removeFieldAndReadPrevious(
              documentPath,
              field,
              onRead: (previous) => current = previous,
            )
            .timeout(writeTimeout);
      } else {
        await store.removeField(documentPath, field).timeout(writeTimeout);
      }
    } catch (e) {
      log('deleteAndClear: clearing the field failed: $e');
      final url = current;
      // Nothing to delete, or the server clearly refused: simply fail.
      if (url == null || _isDefinitiveFailure(e)) {
        return ImageErr(_failureOf(e));
      }

      // Unclear result: ask the server before touching the image.
      final stillThere = await _fieldHolds(documentPath, field, url);
      if (stillThere == true) return ImageErr(_failureOf(e));
      if (stillThere == null) {
        final queued = await _orphans.add(
          bucket: bucket,
          url: url,
          documentPath: documentPath,
          field: field,
          // The clear may still be on its way: do not judge it too early.
          delay: unsettledGracePeriod,
        );
        return ImageErr(_toFirestoreFailure(
          e,
          uncertainImageUrl: url,
          cleanupQueued: queued,
        ));
      }
      // The field is gone: the clear was applied, carry on with the image.
    }

    final url = current;
    if (url != null) {
      final deleted = await _storage.deleteImageByUrl(bucket: bucket, url: url);
      final failure = deleted.failureOrNull;
      if (failure != null) {
        log('deleteAndClear: orphaned image $url (${failure.message}); '
            'queued for later cleanup');
        final queued = await _orphans.add(bucket: bucket, url: url);
        return ImageErr(StorageFailure(
          failure.message,
          statusCode: failure is StorageFailure ? failure.statusCode : null,
          orphanedImageUrl: url,
          cleanupQueued: queued,
        ));
      }
    }
    await _flushWithoutBlocking();
    return const ImageOk<void>(null);
  }

  ImageKitFailure _failureOf(Object e) {
    if (e is TimeoutException || e is FirebaseException) {
      return _toFirestoreFailure(e);
    }
    return UnknownFailure(e.toString());
  }
}
