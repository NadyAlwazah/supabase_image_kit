import 'dart:async';
import 'dart:developer';

import 'document_store.dart';
import 'failure.dart';
import 'pending_delete.dart';
import 'platform/pending_store.dart';
import 'supabase_image_service.dart';

/// Remembers images that could not be deleted (usually because the device was
/// offline, or because it is not yet known whether Firestore still points to
/// them) and deletes them on a later [flush].
///
/// Pure Dart: where the list is persisted is decided by the [PendingDeleteStore]
/// (a file on native platforms, memory elsewhere).
class OrphanCleanupQueue {
  OrphanCleanupQueue({PendingDeleteStore? store, DateTime Function()? clock})
      : _store = store ?? createDefaultPendingStore(),
        _clock = clock ?? DateTime.now;

  final PendingDeleteStore _store;
  final DateTime Function() _clock;
  Future<void> _lock = Future.value();

  // Serializes access so concurrent calls can't overwrite each other.
  Future<T> _synchronized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _lock = _lock.then((_) async {
      try {
        completer.complete(await action());
      } catch (e, s) {
        completer.completeError(e, s);
      }
    });
    return completer.future;
  }

  /// Images still waiting to be deleted. Throws if the list cannot be read.
  Future<List<PendingDelete>> get pending =>
      _synchronized(() => _store.load());

  /// Adds an image to delete later. Never throws.
  ///
  /// Returns `true` only once the entry is really saved; `false` if saving
  /// failed (e.g. disk error), in which case the caller still holds the only
  /// record of the image.
  ///
  /// Pass [documentPath] and [field] when the image may still be referenced by
  /// that Firestore field: it is then only deleted if the document does not
  /// point to it.
  ///
  /// With [delay] the entry is left alone until that much time has passed (a
  /// grace period for a request that may still be in flight).
  Future<bool> add({
    required String bucket,
    required String url,
    String? documentPath,
    String? field,
    Duration? delay,
  }) async {
    try {
      await _synchronized(() async {
        final items = await _store.load();
        final item = PendingDelete(
          bucket: bucket,
          url: url,
          documentPath: documentPath,
          field: field,
          notBefore: delay == null ? null : _clock().add(delay),
        );
        if (!items.contains(item)) {
          await _store.save([...items, item]);
        }
      });
      return true;
    } catch (e) {
      log('Could not queue $url: $e');
      return false;
    }
  }

  /// Tries to delete every queued image; returns how many were removed from
  /// the queue.
  ///
  /// - Stops at the first [NoInternetFailure].
  /// - Entries still inside their grace period ([PendingDelete.notBefore]) are
  ///   skipped.
  /// - Entries that fail stay queued; entries whose URL is invalid are dropped
  ///   (they can never succeed).
  /// - Entries that carry a document reference are checked against [documents]
  ///   first: if the document still points to the image it is **not** deleted
  ///   (the earlier write did succeed) and the entry is dropped. If the check
  ///   is not possible (no [documents], or the server is unreachable) the
  ///   entry stays queued.
  ///
  /// Never throws.
  Future<int> flush(
    SupabaseImageService storage, {
    ImageDocumentStore? documents,
  }) async {
    try {
      final items = await pending;
      if (items.isEmpty) return 0;

      final now = _clock();
      final done = <PendingDelete>[];
      for (final item in items) {
        final notBefore = item.notBefore;
        if (notBefore != null && now.isBefore(notBefore)) continue; // too soon

        if (item.needsVerification) {
          final inUse = await _isReferenced(item, documents);
          if (inUse == null) continue; // cannot tell: keep it queued
          if (inUse) {
            done.add(item); // the document uses it: not an orphan
            continue;
          }
        }

        final result =
            await storage.deleteImageByUrl(bucket: item.bucket, url: item.url);
        final failure = result.failureOrNull;
        if (failure == null || failure is InvalidUrlFailure) {
          done.add(item);
        } else if (failure is NoInternetFailure ||
            failure is NotInitializedFailure) {
          break;
        }
      }

      if (done.isNotEmpty) {
        await _synchronized(() async {
          final current = await _store.load();
          await _store.save(current.where((i) => !done.contains(i)).toList());
        });
      }
      return done.length;
    } catch (e) {
      log('Cleanup of pending images failed: $e');
      return 0;
    }
  }

  /// `true` if the document still points to the image, `false` if it does
  /// not, `null` if that could not be determined.
  Future<bool?> _isReferenced(
    PendingDelete item,
    ImageDocumentStore? documents,
  ) async {
    if (documents == null) return null;
    try {
      final current = await readFieldForVerification(
        documents,
        item.documentPath!,
        item.field!,
      ).timeout(const Duration(seconds: 10));
      return current == item.url;
    } catch (e) {
      log('Could not verify ${item.url}: $e');
      return null;
    }
  }
}
