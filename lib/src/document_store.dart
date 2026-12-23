import 'package:cloud_firestore/cloud_firestore.dart';

/// The few Firestore operations [FirestoreImageService] needs.
///
/// The default implementation is [FirestoreDocumentStore]; having it as an
/// interface keeps the rollback logic testable without Firebase.
abstract class ImageDocumentStore {
  /// Returns the string stored in [field], or `null` if missing/not a string.
  Future<String?> readStringField(String documentPath, String field);

  /// Merge-writes [data] (document is created if missing).
  ///
  /// Must fail when offline instead of queueing the write.
  Future<void> mergeFields(String documentPath, Map<String, dynamic> data);

  /// Removes [field] from the document (no-op if the document is missing).
  Future<void> removeField(String documentPath, String field);
}

/// Optional extension of [ImageDocumentStore]: a read that must come from the
/// server, never from the local cache.
///
/// Used to find out whether a write whose result was lost (timeout, dropped
/// connection) was actually applied. Stores that do not implement it are
/// checked with [ImageDocumentStore.readStringField] instead.
abstract class VerifiableDocumentStore {
  /// Like [ImageDocumentStore.readStringField], but throws if the server
  /// cannot be reached.
  Future<String?> readStringFieldFromServer(String documentPath, String field);
}

/// Optional extension of [ImageDocumentStore]: change a document and return
/// the value [field] held just before, as **one atomic operation**.
///
/// This is what stops two concurrent replacements from both believing they
/// replaced the same old image, which would leave one file behind forever.
/// Stores that do not implement it keep the read-then-write behaviour.
///
/// `onRead` receives the previous value as soon as it is read, so the caller
/// still knows it when the result of the write is lost. It may be called more
/// than once if the operation is retried; the last value wins.
abstract class AtomicImageDocumentStore {
  /// Like [ImageDocumentStore.mergeFields]; returns the previous [field].
  Future<String?> mergeFieldsAndReadPrevious(
    String documentPath,
    Map<String, dynamic> data,
    String field, {
    void Function(String? previous)? onRead,
  });

  /// Like [ImageDocumentStore.removeField]; returns the previous [field].
  Future<String?> removeFieldAndReadPrevious(
    String documentPath,
    String field, {
    void Function(String? previous)? onRead,
  });
}

/// Reads [field] as fresh as the [store] allows (server when supported).
Future<String?> readFieldForVerification(
  ImageDocumentStore store,
  String documentPath,
  String field,
) =>
    store is VerifiableDocumentStore
        ? (store as VerifiableDocumentStore)
            .readStringFieldFromServer(documentPath, field)
        : store.readStringField(documentPath, field);

/// The default [ImageDocumentStore], backed by Cloud Firestore.
class FirestoreDocumentStore
    implements
        ImageDocumentStore,
        VerifiableDocumentStore,
        AtomicImageDocumentStore {
  /// Uses [firestore], or `FirebaseFirestore.instance` when omitted.
  FirestoreDocumentStore([FirebaseFirestore? firestore])
      : _injected = firestore;

  final FirebaseFirestore? _injected;

  // Lazy, so the service can be created before Firebase is initialized.
  FirebaseFirestore get _db => _injected ?? FirebaseFirestore.instance;

  static String? _stringOf(
    DocumentSnapshot<Map<String, dynamic>> snap,
    String field,
  ) {
    final value = snap.data()?[field];
    return value is String && value.isNotEmpty ? value : null;
  }

  @override
  Future<String?> readStringField(String documentPath, String field) async =>
      _stringOf(await _db.doc(documentPath).get(), field);

  @override
  Future<String?> readStringFieldFromServer(
    String documentPath,
    String field,
  ) async =>
      _stringOf(
        await _db
            .doc(documentPath)
            .get(const GetOptions(source: Source.server)),
        field,
      );

  @override
  Future<void> mergeFields(String documentPath, Map<String, dynamic> data) {
    // A transaction is NOT queued while offline: it fails right away. A plain
    // set() would stay in Firestore's offline queue and could be applied
    // later, after the caller already rolled back and reported a failure.
    final ref = _db.doc(documentPath);
    return _db.runTransaction((tx) async {
      tx.set(ref, data, SetOptions(merge: true));
    }, maxAttempts: 1);
  }

  @override
  Future<void> removeField(String documentPath, String field) async {
    final ref = _db.doc(documentPath);
    await _db.runTransaction((tx) async {
      final snap = await tx.get(ref);
      if (snap.exists) tx.update(ref, {field: FieldValue.delete()});
    }, maxAttempts: 1);
  }

  // More than one attempt: when another client changes the document between
  // the read and the commit, Firestore must run the transaction again.
  static const _swapAttempts = 5;

  @override
  Future<String?> mergeFieldsAndReadPrevious(
    String documentPath,
    Map<String, dynamic> data,
    String field, {
    void Function(String? previous)? onRead,
  }) {
    final ref = _db.doc(documentPath);
    return _db.runTransaction<String?>((tx) async {
      final previous = _stringOf(await tx.get(ref), field);
      onRead?.call(previous);
      tx.set(ref, data, SetOptions(merge: true));
      return previous;
    }, maxAttempts: _swapAttempts);
  }

  @override
  Future<String?> removeFieldAndReadPrevious(
    String documentPath,
    String field, {
    void Function(String? previous)? onRead,
  }) {
    final ref = _db.doc(documentPath);
    return _db.runTransaction<String?>((tx) async {
      final snap = await tx.get(ref);
      final previous = _stringOf(snap, field);
      onRead?.call(previous);
      if (snap.exists) tx.update(ref, {field: FieldValue.delete()});
      return previous;
    }, maxAttempts: _swapAttempts);
  }
}
